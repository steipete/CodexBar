import Foundation

extension CostUsageStore {
    static let defaultRowBudget = 25000
    static let defaultFileBudgetBytes: Int64 = 256 * 1024 * 1024

    /// Loads the persisted Codex cache. `token_snapshots` is the largest table in the store,
    /// so callers that only price rows and read daily aggregates opt out of materializing it.
    func loadCodexCache(calendar: Calendar, loadTokenSnapshots: Bool = true) -> CostUsageCache {
        self.retainedCodexBaseline = nil
        _ = self.removeLegacyCodexArtifactIfPresent()
        let recorder = self.scopedReadWorkRecorderForTesting
        let loaded: (snapshot: CostUsageStoreSnapshot, rows: DecodedCodexUsageRows)? = self
            .withDatabase(default: nil) { database in
                try Self.inReadTransaction(database) {
                    let loaded = try self.readDecodedCodexSnapshot(database, loadTokenSnapshots: loadTokenSnapshots)
                    #if DEBUG
                    if let checkpoint = CostUsageStoreTestHooks.current.codexCacheReadCheckpoint,
                       checkpoint.databaseURL == self.databaseURL
                    {
                        try checkpoint.checkpoint()
                    }
                    #endif
                    return loaded
                }
            }
        guard let loaded,
              loaded.snapshot.metadata.timeZoneIdentifier == nil
              || loaded.snapshot.metadata.timeZoneIdentifier == calendar.timeZone.identifier
        else { return CostUsageCache() }
        // Release the SQLite snapshot before file-identity and anchor reconciliation.
        return Self.reconciledCodexCache(
            Self.decodeCodexCache(
                from: loaded.snapshot,
                recorder: recorder,
                tokenSnapshotsLoaded: loadTokenSnapshots,
                decodedUsageRows: loaded.rows.rowsByPath),
            persistence: CodexPersistenceState(snapshot: loaded.snapshot, rowCounts: loaded.rows.rowCounts))
    }

    /// Decodes usage rows as SQLite returns them, so raw payloads never accumulate alongside decoded rows.
    static func readDecodedCodexUsageRows(
        _ database: OpaquePointer,
        home: String,
        recorder: CostUsageStoreReadWorkRecorder?) throws -> DecodedCodexUsageRows
    {
        var decoded = DecodedCodexUsageRows()
        let decoder = JSONDecoder()
        let strings = CostUsageRowStringPool()
        var decodeAttempts = 0
        defer { recorder?.recordUsageRowDecodes(count: decodeAttempts) }
        // Rows arrive one session after another. One buffer grows for all of them; each session keeps an exact copy.
        var rows: [CostUsageScanner.CodexUsageRow] = []
        var session: (path: String, count: Int, isOutdated: Bool)?
        func finishSession() {
            guard let session else { return }
            decoded.rowCounts[session.path] = session.count
            if session.isOutdated { decoded.outdatedPaths.insert(session.path) }
            if !rows.isEmpty { decoded.rowsByPath[session.path] = rows.withUnsafeBufferPointer(Array.init) }
            rows.removeAll(keepingCapacity: true)
        }
        try self.forEachUsageRow(
            database, path: nil, home: home, recorder: recorder, nativeOnly: true)
        { path, _, payload in
            if session?.path != path {
                finishSession()
                session = (path, 0, false)
            }
            session?.count += 1
            decodeAttempts += 1
            if !CostUsageScanner.CodexUsageRow.isPacked(payload) { session?.isOutdated = true }
            if let row = try? CostUsageScanner.CodexUsageRow(payload: payload, decoder: decoder, strings: strings) {
                rows.append(row)
            }
        }
        finishSession()
        return decoded
    }

    private static func decodeUsageRows(
        _ rows: [CostUsageStoreUsageRow],
        decoder: JSONDecoder,
        strings: CostUsageRowStringPool) -> [CostUsageScanner.CodexUsageRow]
    {
        rows.compactMap { row in
            row.payload.withUnsafeBytes {
                try? CostUsageScanner.CodexUsageRow(payload: $0, decoder: decoder, strings: strings)
            }
        }
    }

    @discardableResult
    func saveCodexCache(
        _ cache: CostUsageCache,
        calendar: Calendar,
        requestedScanWindow: (sinceKey: String, untilKey: String),
        reportWindow: (sinceKey: String, untilKey: String)? = nil,
        rowBudget: Int = CostUsageStore.defaultRowBudget,
        fileBudgetBytes: Int64 = CostUsageStore.defaultFileBudgetBytes,
        unloadedTokenSnapshotPaths: Set<String> = [],
        skipIdenticalContent: Bool = false,
        receipt: CodexBaselineReceipt? = nil) -> CostUsageStoreBudgetResult
    {
        guard let baseline = self.takeCodexBaseline(receipt), self.codexBaselineIsCurrent(baseline) else {
            return Self.rescanRequired()
        }
        var cache = cache
        Self.reconcileCompletedCodexCatchUp(cache: &cache)
        let previous = baseline.persistence
        let budgetProtectionWindow = Self.budgetProtectionWindow(
            cache: cache,
            requestedScanWindow: requestedScanWindow)
        if skipIdenticalContent, baseline.outdatedPaths.isEmpty,
           Self.persistedContentMatches(baseline: baseline, cache: cache, calendar: calendar)
        {
            // Retention owns the safety boundary even when the scanner's content is unchanged.
            let result = self.enforceBudgets(
                maxRows: rowBudget,
                maxFileBytes: fileBudgetBytes,
                requestedSinceDay: budgetProtectionWindow.sinceKey,
                requestedUntilDay: budgetProtectionWindow.untilKey,
                calendar: calendar,
                forceCheckpoint: false)
            guard !result.catchUpRequired else { return result }
            self.codexSavePreLockCheckpoint()
            guard self.beginSaveTransaction() else { return Self.rescanRequired(result) }

            // Revalidate after retention and under the writer lock. External changes must never
            // authorize a comparison or rewrite against this scanner's stale decoded baseline.
            guard let locked = self.codexBaselineAfterRetention(baseline),
                  Self.persistedContentMatches(baseline: locked, cache: cache, calendar: calendar),
                  self.codexBaselineIsCurrent(locked),
                  let retained = self.persistScanMetadata(previous: locked, cache: cache)
            else {
                _ = self.rollbackSaveTransaction()
                return Self.rescanRequired(result)
            }
            guard self.endSaveTransaction() else { return Self.rescanRequired(result) }
            #if DEBUG
            if let checkpoint = CostUsageStoreTestHooks.current.identicalContentPostCommitCheckpoint,
               checkpoint.databaseURL == self.databaseURL
            {
                checkpoint.checkpoint()
            }
            #endif
            // Keep the stamp established under the writer lock. The next load revalidates
            // it, including external commits or database replacement after COMMIT.
            if !retained.tokenSnapshotsLoaded {
                self.retainedCodexScan = retained
            }
            return result
        }
        let canReuseStoredRows = previous.metadata.timeZoneIdentifier == calendar.timeZone.identifier
        let hasOpenCodeLocalHistory = previous.files.contains(where: \.belongsToOpenCodeLocalHistory)
        let previousFilesByPath = Dictionary(uniqueKeysWithValues: previous.files.map { ($0.path, $0) })
        let retry = CostUsageStoreBudgetResult(
            deletedRows: 0, rowCount: previous.files.count, fileBytes: 0, catchUpRequired: true)
        // No transaction spans the JSONL scan. Changed saves must validate their original
        // baseline under the lock too, before deleting files or reusing persisted row prefixes.
        self.codexSavePreLockCheckpoint()
        guard self.beginSaveTransaction() else { return retry }
        guard self.codexBaselineIsCurrent(baseline) else {
            _ = self.rollbackSaveTransaction()
            return retry
        }
        let removedPaths = self.deleteRemovedFiles(previous: previous, cache: cache)
        var retainedSave = RetainedSaveAccumulator(
            baseline: baseline,
            previousFilesByPath: previousFilesByPath,
            removedPaths: removedPaths)
        for (index, (path, usage)) in cache.files.sorted(by: { $0.key < $1.key }).enumerated() {
            if let update = self.persistFile(
                path: path,
                usage: usage,
                baseline: PersistedFileBaseline(
                    file: previousFilesByPath[path],
                    snapshotCount: previous.snapshotCounts[path] ?? 0,
                    rowCount: previous.rowCounts[path] ?? 0,
                    tokenSnapshotsLoaded: !unloadedTokenSnapshotPaths.contains(path),
                    snapshots: baseline.hydratedTokenSnapshots[path]
                        ?? baseline.decoded.files[path]?.codexTokenSnapshots ?? [],
                    canReuseRows: canReuseStoredRows,
                    isOutdated: baseline.outdatedPaths.contains(path),
                    usage: baseline.decoded.files[path]),
                calendar: calendar)
            {
                retainedSave.record(update, path: path)
            }
            #if DEBUG
            CostUsageStoreTestHooks.current.saveCycleCheckpoint?(index + 1)
            #endif
        }
        guard let savedDayAggregates = self.persistDayAggregates(
            cache: cache,
            baseline: baseline,
            previous: previous,
            hasOpenCodeLocalHistory: hasOpenCodeLocalHistory)
        else {
            _ = self.rollbackSaveTransaction()
            return retry
        }
        let savedMetadata = Self.metadata(cache: cache, calendar: calendar)
        let canReuseStoredState = self.changedCodexSaveCanRetainBaseline()
        self.persistSaveSingletons(
            metadata: savedMetadata,
            cache: cache,
            baseline: baseline,
            skipUnchanged: canReuseStoredState)
        let committedStamp = canReuseStoredState ? self.currentDatabaseStamp() : nil
        guard self.endSaveTransaction() else { return retry }
        // Checkpointing and vacuuming must remain outside the save transaction.
        let result = self.enforceBudgets(
            maxRows: rowBudget,
            maxFileBytes: fileBudgetBytes,
            requestedSinceDay: budgetProtectionWindow.sinceKey,
            requestedUntilDay: budgetProtectionWindow.untilKey,
            calendar: calendar)
        if result.catchUpRequired, self.fetchMetadata().previousReportPayload == nil,
           let previous = Self.previousReport(cache: cache, calendar: calendar, reportWindow: reportWindow)
        {
            var metadata = self.fetchMetadata()
            metadata.previousReportPayload = try? JSONEncoder().encode(previous)
            _ = self.setMetadata(metadata)
        }
        if !baseline.tokenSnapshotsLoaded,
           !hasOpenCodeLocalHistory,
           result.deletedRows == 0,
           !result.catchUpRequired,
           let committedStamp,
           self.currentDatabaseStamp() == committedStamp
        {
            self.retainedCodexScan = retainedSave.makeBaseline(
                cache: cache,
                previousFiles: previous.files,
                metadata: savedMetadata,
                dayAggregates: savedDayAggregates,
                stamp: committedStamp)
        }
        return result
    }

    private static func rescanRequired(
        _ result: CostUsageStoreBudgetResult = .init(deletedRows: 0, rowCount: 0, fileBytes: 0))
        -> CostUsageStoreBudgetResult
    {
        var result = result
        result.catchUpRequired = true
        return result
    }

    private func codexSavePreLockCheckpoint() {
        #if DEBUG
        if let checkpoint = CostUsageStoreTestHooks.current.identicalContentPreLockCheckpoint,
           checkpoint.databaseURL == self.databaseURL
        {
            checkpoint.checkpoint()
        }
        #endif
    }

    /// True when persisting `cache` would leave every content table semantically unchanged.
    /// This remains O(persisted cache rows), but reuses typed decoding and reruns current
    /// filesystem/anchor reconciliation. The
    /// persisted spellings of a few optional fields differ from their in-memory forms
    /// (`catchUpPending` and `codexScanComplete` store nil as false/true, `timeZoneIdentifier`
    /// is fixed by the caller's calendar, and `lastScanUnixMs` is a wall-clock stamp), so
    /// those are normalized before the comparison. The priority sqlite cursor is also ignored
    /// here: it advances independently of usage content and is written as a metadata-only
    /// update on the skip path.
    private static func persistedContentMatches(
        baseline: CodexDecodedBaseline,
        cache: CostUsageCache,
        calendar: Calendar) -> Bool
    {
        var restored = Self.reconciledCodexCache(baseline.decoded, persistence: baseline.persistence)
        guard restored.timeZoneIdentifier == nil
            || restored.timeZoneIdentifier == calendar.timeZone.identifier,
            (cache.codexScanCatchUpPending ?? false) == restored.codexScanCatchUpPending
        else { return false }
        // Freshness and the sqlite cursor are ignored semantic fields. The time zone is a
        // persistence-derived spelling: metadata(cache:calendar:) always writes the caller's
        // calendar identifier.
        restored.lastScanUnixMs = cache.lastScanUnixMs
        restored.timeZoneIdentifier = calendar.timeZone.identifier
        restored.codexScanCatchUpPending = cache.codexScanCatchUpPending
        var incoming = cache
        incoming.timeZoneIdentifier = calendar.timeZone.identifier
        incoming.files = incoming.files.mapValues(Self.normalizingScanComplete)
        // Hydrated empty histories and unloaded histories are equivalent only when no
        // snapshot rows exist. Clearing an actual history must still take the write path.
        for (path, usage) in incoming.files where (baseline.persistence.snapshotCounts[path] ?? 0) == 0 {
            guard let stored = restored.files[path] else { continue }
            if usage.codexTokenSnapshots?.isEmpty == true, stored.codexTokenSnapshots == nil {
                incoming.files[path]?.codexTokenSnapshots = nil
            }
            if usage.codexTokenCheckpoints?.isEmpty == true, stored.codexTokenCheckpoints == nil {
                incoming.files[path]?.codexTokenCheckpoints = nil
            }
        }
        restored.codexPriorityTurnsCursor = incoming.codexPriorityTurnsCursor
        return restored == incoming
    }

    /// Only this metadata row may change under the save's writer lock. An unexpected
    /// own write must request a rescan instead of giving stale content a newer stamp.
    private func persistScanMetadata(
        previous: CodexDecodedBaseline,
        cache: CostUsageCache) -> CodexDecodedBaseline?
    {
        var retained = previous
        var metadata = previous.persistence.metadata
        if previous.decoded.codexPriorityTurnsCursor != cache.codexPriorityTurnsCursor {
            guard let payload = Self.priorityTurnStatePayload(cache: cache) else { return nil }
            metadata.priorityTurnStatePayload = payload
        }
        // Pending catch-up must not be disguised by a newer freshness stamp.
        if !metadata.catchUpPending {
            metadata.lastScanUnixMs = max(metadata.lastScanUnixMs, cache.lastScanUnixMs)
        }
        if metadata != previous.persistence.metadata {
            guard self.setMetadata(metadata) else { return nil }
            retained.stamp.totalChanges += 1
        }
        guard self.codexBaselineIsCurrent(retained) else { return nil }
        retained.decoded.lastScanUnixMs = metadata.lastScanUnixMs
        retained.decoded.codexPriorityTurnsCursor = cache.codexPriorityTurnsCursor
        retained.persistence.metadata = metadata
        retained.hydratedTokenSnapshots = [:]
        return retained
    }

    private static func normalizingScanComplete(_ usage: CostUsageFileUsage) -> CostUsageFileUsage {
        #if DEBUG
        CostUsageStoreTestHooks.current.codexScanCompleteNormalizationVisit?()
        #endif
        var usage = usage
        usage.codexScanComplete = usage.codexScanComplete ?? true
        return usage
    }

    private static func budgetProtectionWindow(
        cache: CostUsageCache,
        requestedScanWindow: (sinceKey: String, untilKey: String)) -> (sinceKey: String, untilKey: String)
    {
        // Report and dashboard windows are projections, not retention boundaries. Preserve the
        // cache's retained coverage while still protecting any newly requested extension.
        guard let retainedSinceKey = cache.scanSinceKey,
              let retainedUntilKey = cache.scanUntilKey,
              retainedSinceKey <= retainedUntilKey
        else { return requestedScanWindow }
        return (
            sinceKey: min(retainedSinceKey, requestedScanWindow.sinceKey),
            untilKey: max(retainedUntilKey, requestedScanWindow.untilKey))
    }
}

// MARK: - Cache conversion

extension CostUsageStore {
    private struct StoredPriorityState: Codable {
        var turnKeys: [String: String]?
        var turnIDsByDay: [String: [String]]?
        var turnsCursor: CostUsageScanner.CodexPriorityTurnsPersistedCursor?
        var resolvedTurns: [String: CostUsageScanner.CodexPriorityTurnMetadata]?

        init(cache: CostUsageCache) {
            self.turnKeys = cache.codexPriorityTurnKeys
            self.turnIDsByDay = cache.codexPriorityTurnIDsByDay
            self.turnsCursor = cache.codexPriorityTurnsCursor
            self.resolvedTurns = cache.codexResolvedPriorityTurns
        }

        /// Cursor decode is best-effort so a malformed `turnsCursor` cannot drop load-bearing
        /// `turnKeys` / `turnIDsByDay`. `encode(to:)` stays synthesized.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.turnKeys = try container.decodeIfPresent([String: String].self, forKey: .turnKeys)
            self.turnIDsByDay = try container.decodeIfPresent([String: [String]].self, forKey: .turnIDsByDay)
            // Invalid optional evidence falls back to row pricing and hash-validated cursor days.
            self.resolvedTurns = try? container.decodeIfPresent(
                [String: CostUsageScanner.CodexPriorityTurnMetadata].self,
                forKey: .resolvedTurns)
            self.turnsCursor = try? container.decodeIfPresent(
                CostUsageScanner.CodexPriorityTurnsPersistedCursor.self,
                forKey: .turnsCursor)
        }
    }

    private struct DayModelKey: Hashable {
        var day: String
        var model: String
    }

    private struct PersistedFileBaseline {
        var file: CostUsageStoreFile?
        var snapshotCount: Int
        var rowCount: Int
        var tokenSnapshotsLoaded: Bool
        var snapshots: [CostUsageCodexTokenSnapshot]
        var canReuseRows: Bool
        /// The stored rows or identities still have the form of an earlier version.
        var isOutdated: Bool
        var usage: CostUsageFileUsage?
    }

    struct CurrentCodexRootDevice {
        var path: String
        var device: String
    }

    private struct RestoredCodexScanState {
        var identity: String?
        var isComplete: Bool
        var validatedCurrentSnapshot = false
    }

    static func decodeCodexCache(
        from snapshot: CostUsageStoreSnapshot,
        recorder: CostUsageStoreReadWorkRecorder?,
        retryPresence: [String: CostUsageCodexRetryBufferPresence]? = nil,
        tokenSnapshotsLoaded: Bool = true,
        unloadedTokenSnapshotPathRecorder: ((String) -> Void)? = nil,
        outdatedPathRecorder: ((String) -> Void)? = nil,
        decodedUsageRows: [String: [CostUsageScanner.CodexUsageRow]]? = nil,
        requestLedgerDecodeMode: CodexRequestLedgerDecodeMode = .full,
        makeDecoder: () -> JSONDecoder = JSONDecoder.init) -> CostUsageCache
    {
        recorder?.recordCacheConversion()
        let decoder = makeDecoder()
        decoder.userInfo[StoredFileDetails.requestLedgerDecodeModeKey] = requestLedgerDecodeMode
        if let recorder {
            decoder.userInfo[StoredFileDetails.readWorkRecorderKey] = recorder
        }
        let rowStrings = CostUsageRowStringPool()
        var cache = CostUsageCache()
        cache.files.reserveCapacity(snapshot.files.count)
        let metadata = snapshot.metadata
        cache.lastScanUnixMs = metadata.lastScanUnixMs
        cache.scanSinceKey = metadata.scanSinceDay
        cache.scanUntilKey = metadata.scanUntilDay
        cache.timeZoneIdentifier = metadata.timeZoneIdentifier
        cache.codexPricingKey = metadata.pricingKey
        cache.codexPriorityMetadataKey = metadata.priorityMetadataKey
        cache.codexScanCatchUpPending = metadata.catchUpPending
        cache.codexScanProcessedBytes = metadata.processedBytes
        cache.codexScanTotalBytes = metadata.totalBytes
        cache.codexScanCompletedFiles = metadata.completedFiles
        cache.codexScanTotalFiles = metadata.totalFiles
        cache.codexScanInventoryPaths = metadata.scanInventoryPaths
        cache.roots = metadata.rootMtimes
        cache.codexProjectMetadataVersion = metadata.projectMetadataVersion
        cache.codexPreviousReport = metadata.previousReportPayload.flatMap {
            try? decoder.decode(CostUsageCodexPreviousReport.self, from: $0)
        }
        if let priority = metadata.priorityTurnStatePayload.flatMap({
            try? decoder.decode(StoredPriorityState.self, from: $0)
        }) {
            cache.codexPriorityTurnKeys = priority.turnKeys
            cache.codexPriorityTurnIDsByDay = priority.turnIDsByDay
            cache.codexPriorityTurnsCursor = priority.turnsCursor
            cache.codexResolvedPriorityTurns = priority.resolvedTurns
        }
        cache.codexSessionDiscovery = snapshot.discoveryState?.payload.flatMap {
            try? decoder.decode(CostUsageCodexSessionDiscovery.self, from: $0)
        }
        cache.codexActiveLookbackState = snapshot.lookbackState.map(Self.lookback(from:))

        let snapshotsByPath = Dictionary(grouping: snapshot.tokenSnapshots, by: \.path)
        let rowsByPath = Dictionary(grouping: snapshot.usageRows, by: \.path)
        let aggregatesByPath = Dictionary(grouping: snapshot.fileDayAggregates, by: \.path)
        let lineageByPath = Dictionary(uniqueKeysWithValues: snapshot.forkLineage.map { ($0.path, $0) })
        let buffersByPath = Dictionary(grouping: snapshot.bufferedLines, by: \.path)
        let accumulatorByPath = Dictionary(uniqueKeysWithValues: snapshot.accumulators.map { ($0.path, $0) })

        for file in snapshot.files {
            // Source-aware dispatch (#4752 point 1): OpenCode adapter records are not
            // Codex JSONL — they restore through the adapter's own checkpoint payload,
            // never through the Codex details/resume decoders.
            guard !file.belongsToOpenCodeLocalHistory,
                  let detailsData = file.scanState.detailsPayload
            else { continue }
            recorder?.recordFileDetailsDecode()
            guard let details = try? decoder.decode(StoredFileDetails.self, from: detailsData) else { continue }
            let aggregates = (aggregatesByPath[file.path] ?? []).map(\.aggregate)
            let rows: [CostUsageScanner.CodexUsageRow]
            if let decodedUsageRows {
                rows = decodedUsageRows[file.path] ?? []
            } else {
                recorder?.recordUsageRowDecodes(count: rowsByPath[file.path]?.count ?? 0)
                rows = Self.decodeUsageRows(rowsByPath[file.path] ?? [], decoder: decoder, strings: rowStrings)
            }
            if details.storesFullIdentities { outdatedPathRecorder?(file.path) }
            let restoredRows = rows.isEmpty ? Self.aggregateRows(from: aggregates) : rows
            if details.hasTokenSnapshots, !tokenSnapshotsLoaded {
                unloadedTokenSnapshotPathRecorder?(file.path)
            }
            let tokenSnapshots = (snapshotsByPath[file.path] ?? []).map(Self.tokenSnapshot(from:))
            let lineage = lineageByPath[file.path]
            let accumulator = accumulatorByPath[file.path]
            let buffers = buffersByPath[file.path] ?? []
            let usage = CostUsageFileUsage(
                mtimeUnixMs: file.mtimeUnixMs,
                size: file.size,
                days: Self.days(from: aggregates),
                parsedBytes: file.parsedBytes,
                lastModel: file.scanState.lastModel,
                lastTotals: details.lastTotals,
                lastCountedTotals: Self.totals(from: accumulator?.countedTotals),
                lastRawTotalsBaseline: Self.totals(from: accumulator?.rawTotalsBaseline),
                lastRawTotalsWatermark: Self.totals(from: accumulator?.rawTotalsWatermark),
                seenRawTotals: details.hasSeenRawTotals
                    ? accumulator?.seenRawTotals.compactMap(Self.totals(from:)) ?? []
                    : nil,
                hasDivergentTotals: details.divergentTotals,
                hasInterleavedTotals: details.interleavedTotals,
                lastCodexTurnID: file.scanState.lastTurnID,
                sessionId: file.sessionID,
                forkedFromId: lineage?.forkedFromID,
                forkBaselineDependencyKey: lineage?.dependencyKey,
                projectPath: details.projectPath,
                canonicalProjectPath: details.canonicalProjectPath,
                codexCostCacheComplete: details.costCacheComplete,
                codexSession: details.session,
                codexCostNanos: Self.authoritativeCosts(from: aggregates),
                codexStandardTokens: Self.modeTokens(from: aggregates, priority: false),
                codexPriorityTokens: Self.modeTokens(from: aggregates, priority: true),
                codexTurnIDs: details.hasTurnIDs ? CostUsageScanner.codexTurnIDs(rows: rows) ?? [] : nil,
                codexWorkspaceContentFingerprint: details.workspaceFingerprint,
                codexRows: details.hasRows ? restoredRows : nil,
                codexNextUsageRowIndex: details.hasExactUsageRowIndex == true ? file.scanState.nextUsageRowIndex : nil,
                codexPendingPricing: buffers.first { $0.kind == .pricingEvidence }.flatMap {
                    try? decoder.decode([String: CostUsageScanner.CodexPricingEvidence].self, from: $0.payload)
                },
                codexPendingSourcePricing: buffers.first { $0.kind == .sourcePricingEvidence }.map {
                    (try? decoder.decode(
                        [CostUsageScanner.CodexSourcePricingKey: CostUsageScanner.CodexPricingEvidence].self,
                        from: $0.payload)) ?? [:]
                },
                codexPendingSourcePricingAnchor: buffers.first { $0.kind == .sourcePricingAnchor }.flatMap {
                    try? decoder.decode(CostUsageCodexTokenIndexAnchor.self, from: $0.payload)
                },
                codexTokenSnapshots: details.hasTokenSnapshots && tokenSnapshotsLoaded ? tokenSnapshots : nil,
                codexTokenCheckpoints: details.hasTokenSnapshots && tokenSnapshotsLoaded
                    ? CostUsageScanner.codexTokenCheckpoints(for: tokenSnapshots) : nil,
                codexTokenTimestampsMonotonic: file.scanState.tokenTimestampsMonotonic,
                codexTokenIndexAnchor: file.anchor.map {
                    CostUsageCodexTokenIndexAnchor(
                        indexedBytes: $0.indexedBytes,
                        windowStart: $0.windowStart,
                        sha256: $0.sha256)
                },
                claudeRows: nil,
                codexScanFileId: file.scanState.fileIdentity,
                codexScanTargetSize: file.scanState.targetSize,
                codexScanComplete: file.scanState.isComplete,
                codexJSONLResumeState: file.scanState.resumePayload.flatMap {
                    try? decoder.decode(CostUsageJsonl.ResumeState.self, from: $0)
                },
                codexForkAccountingState: details.forkAccountingState,
                codexRequestLedgerState: requestLedgerDecodeMode == .omit ? nil : details.requestLedgerState,
                codexBufferedSubagentLines: Self.bufferedLines(buffers, kind: .subagent, decoder: decoder),
                codexBufferedUnresolvedForkLines: Self.bufferedLines(buffers, kind: .unresolvedFork, decoder: decoder),
                codexReadRetryBufferPresence: retryPresence.map { $0[file.path] ?? .init() },
                codexParserRevision: details.parserRevision)
            cache.files[file.path] = usage
        }
        if snapshot.files.contains(where: \.belongsToOpenCodeLocalHistory) {
            cache.days = [:]
            for usage in cache.files.values {
                for (day, models) in usage.days {
                    for (model, packed) in models {
                        cache.days[day, default: [:]][model] = CostUsageScanner.addPacked(
                            a: cache.days[day]?[model] ?? [], b: packed, sign: 1)
                    }
                }
            }
        } else {
            cache.days = Self.days(from: snapshot.dayAggregates)
        }
        return cache
    }

    static func reconciledCodexCache(
        _ decoded: CostUsageCache,
        persistence: CodexPersistenceState) -> CostUsageCache
    {
        var cache = decoded
        let metadata = persistence.metadata
        let currentRootDevices = Self.currentCodexRootDevices(rootMtimes: metadata.rootMtimes)
        var remainingIdentityValidationVisits = CostUsageScanner.codexCatchUpScanCandidateLimit
        var deferredIdentityValidationPaths: [String] = []
        var completedIdentityValidationPaths: [String] = []
        var invalidatedIdentityValidationPaths: [String] = []
        var linkedDevices = LinkedCodexDevices()

        for file in persistence.files where !file.belongsToOpenCodeLocalHistory {
            guard var usage = cache.files[file.path] else { continue }
            let archived: Bool? = CostUsageScanner.isArchivedCodexRollout(file.path) ? true : nil
            if usage.codexArchived != archived {
                usage.codexArchived = archived
                cache.files[file.path] = usage
            }
            if archived == true { continue }
            var normalizedIdentity = Self.normalizedCodexFileIdentity(
                file: file,
                currentRootDevices: currentRootDevices)
            if normalizedIdentity != file.scanState.fileIdentity, linkedDevices.confirms(file) {
                normalizedIdentity = file.scanState.fileIdentity
            }
            var restoredScanState = RestoredCodexScanState(
                identity: file.scanState.fileIdentity, isComplete: file.scanState.isComplete)
            if normalizedIdentity != file.scanState.fileIdentity, remainingIdentityValidationVisits > 0 {
                #if DEBUG
                CostUsageStoreTestHooks.current.codexCatchUpReconciliationVisit?()
                #endif
                remainingIdentityValidationVisits -= 1
                restoredScanState = Self.restoredCodexScanState(
                    file: file,
                    identity: normalizedIdentity)
                if restoredScanState.isComplete, restoredScanState.validatedCurrentSnapshot {
                    completedIdentityValidationPaths.append(file.path)
                } else {
                    invalidatedIdentityValidationPaths.append(file.path)
                }
            } else if normalizedIdentity != file.scanState.fileIdentity {
                deferredIdentityValidationPaths.append(file.path)
            }
            guard usage.codexScanFileId != restoredScanState.identity
                || usage.codexScanComplete != restoredScanState.isComplete
            else { continue }
            usage.codexScanFileId = restoredScanState.identity
            usage.codexScanComplete = restoredScanState.isComplete
            cache.files[file.path] = usage
        }
        Self.enqueueDeferredCodexIdentityValidation(
            deferredIdentityValidationPaths + invalidatedIdentityValidationPaths,
            metadata: metadata,
            cache: &cache)
        Self.removeCompletedCodexIdentityValidation(
            completedIdentityValidationPaths,
            cache: &cache)
        Self.reconcileCompletedCodexCatchUp(
            cache: &cache,
            visitLimit: remainingIdentityValidationVisits)
        return cache
    }

    private static func enqueueDeferredCodexIdentityValidation(
        _ paths: [String],
        metadata: CostUsageStoreMetadata,
        cache: inout CostUsageCache)
    {
        guard !paths.isEmpty, let scanSinceKey = metadata.scanSinceDay else { return }
        let rootPaths = (metadata.rootMtimes ?? [:]).keys.map { path in
            Self.normalizedCodexPath(
                URL(fileURLWithPath: path, isDirectory: true)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL.path)
        }.sorted()
        guard !rootPaths.isEmpty else { return }
        var lookback = cache.codexActiveLookbackState ?? CostUsageCodexActiveLookbackState(
            scanSinceKey: scanSinceKey,
            rootPaths: rootPaths,
            completedRootPaths: rootPaths,
            currentWindowNextDayKeyByRoot: [:],
            currentWindowDirectoryOffsetByRoot: [:],
            completedCurrentWindowRootPaths: rootPaths,
            currentWindowFlatDirectoryOffsetByRoot: [:],
            completedCurrentWindowFlatRootPaths: rootPaths)
        var pendingPaths = Set(lookback.pendingFilePaths)
        lookback.pendingFilePaths.append(contentsOf: paths.filter { pendingPaths.insert($0).inserted })
        cache.codexActiveLookbackState = lookback
        cache.codexScanCatchUpPending = true
    }

    private static func removeCompletedCodexIdentityValidation(
        _ paths: [String],
        cache: inout CostUsageCache)
    {
        guard !paths.isEmpty, var lookback = cache.codexActiveLookbackState else { return }
        let completedPathKeys = Set(paths.map(Self.normalizedCodexPath))
        lookback.pendingFilePaths.removeAll { path in
            completedPathKeys.contains(Self.normalizedCodexPath(path))
        }
        cache.codexActiveLookbackState = lookback
    }

    private static func currentCodexRootDevices(
        rootMtimes: [String: Int64]?) -> [CurrentCodexRootDevice]
    {
        (rootMtimes ?? [:]).keys.compactMap { path in
            let rootURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: rootURL)
            guard let device = Self.device(from: metadata.fileId) else { return nil }
            return CurrentCodexRootDevice(path: Self.normalizedCodexPath(rootURL.path), device: device)
        }.sorted { $0.path.count > $1.path.count }
    }

    /// A linked session can live on another disk than the folder that lists it. One file whose stored identity is
    /// still current vouches for its disk; a few misses mean the disk really has a new device number.
    struct LinkedCodexDevices {
        private static let maximumMisses = 8
        private var confirmed: Set<String> = []
        private var misses: [String: Int] = [:]

        mutating func confirms(
            _ file: CostUsageStoreFile,
            currentIdentity: (String) -> String? = {
                CostUsageScanner.codexFileMetadata(fileURL: URL(fileURLWithPath: $0, isDirectory: false)).fileId
            }) -> Bool
        {
            guard let device = CostUsageStore.device(from: file.scanState.fileIdentity) else { return false }
            if self.confirmed.contains(device) { return true }
            guard self.misses[device, default: 0] < Self.maximumMisses else { return false }
            guard currentIdentity(file.path) == file.scanState.fileIdentity else {
                self.misses[device, default: 0] += 1
                return false
            }
            self.confirmed.insert(device)
            return true
        }
    }

    static func normalizedCodexFileIdentity(
        file: CostUsageStoreFile,
        currentRootDevices: [CurrentCodexRootDevice],
        normalizePath: (String) -> String = CostUsageStore.normalizedCodexPath) -> String?
    {
        guard let identity = file.scanState.fileIdentity,
              let inode = Self.inode(from: identity)
        else { return file.scanState.fileIdentity }
        if let persistedInode = file.inode, persistedInode != inode {
            return identity
        }
        // A root lookup cannot change an identity that every current device would reproduce.
        guard !currentRootDevices.allSatisfy({ identity == "\($0.device):\(inode)" }) else { return identity }
        let filePath = normalizePath(file.path)
        guard let root = currentRootDevices.first(where: { root in
            if filePath == root.path {
                return true
            }
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            return filePath.hasPrefix(prefix)
        }) else { return identity }
        return "\(root.device):\(inode)"
    }

    private static func restoredCodexScanState(
        file: CostUsageStoreFile,
        identity: String?) -> RestoredCodexScanState
    {
        let fileURL = URL(fileURLWithPath: file.path, isDirectory: false)
        let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
        guard let currentIdentity = metadata.fileId else {
            return RestoredCodexScanState(identity: identity, isComplete: file.scanState.isComplete)
        }
        let metadataIsUnchanged = identity == currentIdentity
            && file.mtimeUnixMs == metadata.mtimeUnixMs
            && file.size == metadata.size
        if metadataIsUnchanged {
            return RestoredCodexScanState(
                identity: identity,
                isComplete: file.scanState.isComplete,
                validatedCurrentSnapshot: true)
        }

        let isAppend = identity == currentIdentity && metadata.size > file.size
        return RestoredCodexScanState(
            identity: isAppend ? identity : nil,
            isComplete: false)
    }

    static func normalizedCodexPath(_ path: String) -> String {
        let path = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL.path
        if path.hasPrefix("/private/var/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    private static func reconcileCompletedCodexCatchUp(
        cache: inout CostUsageCache,
        visitLimit: Int = CostUsageScanner.codexCatchUpScanCandidateLimit)
    {
        if var lookback = cache.codexActiveLookbackState {
            let reconciliationLimit = max(0, min(
                visitLimit,
                CostUsageScanner.codexCatchUpScanCandidateLimit))
            let candidatePaths = lookback.pendingFilePaths.prefix(reconciliationLimit)
            var completedIdentityValidationPathKeys: Set<String> = []
            for path in candidatePaths {
                #if DEBUG
                CostUsageStoreTestHooks.current.codexCatchUpReconciliationVisit?()
                #endif
                let fileURL = URL(fileURLWithPath: path, isDirectory: false)
                let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
                guard let fileId = metadata.fileId,
                      let cachedEntry = Self.cachedCodexUsageEntry(for: path, cache: cache),
                      !cachedEntry.usage.hasPendingCodexScanWork,
                      Self.matchesCompletedCodexFileSnapshot(
                          usage: cachedEntry.usage,
                          metadata: metadata,
                          fileURL: fileURL)
                else {
                    continue
                }

                // APFS can expose the same volume with a different st_dev value after relaunch.
                // Retain the inode and validate the indexed content before adopting the current identity.
                if cachedEntry.usage.codexScanFileId != fileId {
                    cache.files[cachedEntry.path]?.codexScanFileId = fileId
                    completedIdentityValidationPathKeys.insert(Self.normalizedCodexPath(path))
                }
            }
            if !completedIdentityValidationPathKeys.isEmpty {
                lookback.pendingFilePaths.removeAll { path in
                    completedIdentityValidationPathKeys.contains(Self.normalizedCodexPath(path))
                }
            }
            let rootPaths = Set(lookback.rootPaths)
            let lookbackIsComplete = Set(lookback.completedRootPaths) == rootPaths
                && Set(lookback.completedCurrentWindowRootPaths ?? []) == rootPaths
                && Set(lookback.completedCurrentWindowFlatRootPaths ?? []) == rootPaths
                && lookback.pendingFilePaths.isEmpty
                && lookback.legacyRecursivePendingRootPaths.isEmpty
            let awaitingExactValidation = cache.codexScanCatchUpPending == true
                && cache.codexScanInventoryPaths == nil
            cache.codexActiveLookbackState = lookbackIsComplete && !awaitingExactValidation ? nil : lookback
        }

        guard cache.codexScanCatchUpPending == true,
              cache.codexActiveLookbackState == nil
        else { return }
        let discoveryHasPendingWork = cache.codexSessionDiscovery.map {
            !$0.isComplete && (!$0.pendingSessionIds.isEmpty || $0.headScan != nil)
        } ?? false
        guard !discoveryHasPendingWork else { return }
        let filesHavePendingWork = cache.files.values.contains(where: \.hasPendingCodexScanWork)
        guard !filesHavePendingWork else { return }
        let expectedTotalFiles = max(0, cache.codexScanTotalFiles ?? 0)
        let reconciliationLimit = CostUsageScanner.codexCatchUpScanCandidateLimit
        guard expectedTotalFiles <= reconciliationLimit,
              (cache.codexScanInventoryPaths?.count ?? 0) <= reconciliationLimit,
              let completedInventory = Self.completedCodexScanInventory(
                  cache: cache,
                  expectedTotalFiles: expectedTotalFiles)
        else { return }

        cache.codexScanCatchUpPending = false
        cache.codexScanProcessedBytes = completedInventory.totalBytes
        cache.codexScanTotalBytes = completedInventory.totalBytes
        cache.codexScanCompletedFiles = completedInventory.fileCount
        cache.codexScanTotalFiles = completedInventory.fileCount
        cache.codexPreviousReport = nil
    }

    private static func cachedCodexUsageEntry(
        for path: String,
        cache: CostUsageCache) -> (path: String, usage: CostUsageFileUsage)?
    {
        if let usage = cache.files[path] { return (path, usage) }
        let normalized = Self.normalizedCodexPath(path)
        if let usage = cache.files[normalized] { return (normalized, usage) }
        guard normalized.hasPrefix("/var/") else { return nil }
        let alias = "/private" + normalized
        return cache.files[alias].map { (alias, $0) }
    }

    private static func completedCodexScanInventory(
        cache: CostUsageCache,
        expectedTotalFiles: Int) -> (fileCount: Int, totalBytes: Int64)?
    {
        guard expectedTotalFiles > 0,
              let inventoryPaths = cache.codexScanInventoryPaths,
              !inventoryPaths.isEmpty
        else { return nil }

        var pathsByIdentity: [String: String] = [:]
        var pathsByNormalizedPath: [String: String] = [:]
        for (path, usage) in cache.files {
            if let identity = usage.codexScanFileId { pathsByIdentity[identity] = path }
            pathsByNormalizedPath[Self.normalizedCodexPath(path)] = path
        }

        var seenIdentities: Set<String> = []
        var totalBytes: Int64 = 0
        for path in inventoryPaths {
            let fileURL = URL(fileURLWithPath: path, isDirectory: false)
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
            guard let fileId = metadata.fileId else { return nil }
            guard seenIdentities.insert(fileId).inserted else { continue }
            guard let usage = cache.files[path]
                ?? pathsByNormalizedPath[Self.normalizedCodexPath(path)].flatMap({ cache.files[$0] })
                ?? pathsByIdentity[fileId].flatMap({ cache.files[$0] }),
                !usage.hasPendingCodexScanWork,
                Self.matchesCompletedCodexFileSnapshot(
                    usage: usage,
                    metadata: metadata,
                    fileURL: fileURL)
            else { return nil }
            totalBytes += max(0, metadata.size)
        }

        guard seenIdentities.count == expectedTotalFiles else { return nil }
        return (seenIdentities.count, totalBytes)
    }

    private static func matchesCompletedCodexFileSnapshot(
        usage: CostUsageFileUsage,
        metadata: CostUsageScanner.CodexFileMetadata,
        fileURL: URL) -> Bool
    {
        guard usage.mtimeUnixMs == metadata.mtimeUnixMs,
              usage.size == metadata.size,
              let cachedIdentity = usage.codexScanFileId,
              let currentIdentity = metadata.fileId
        else { return false }
        if cachedIdentity == currentIdentity {
            return true
        }
        guard Self.inode(from: cachedIdentity) == Self.inode(from: currentIdentity) else {
            return false
        }
        if metadata.size == 0 {
            return true
        }
        guard let anchor = usage.codexTokenIndexAnchor else { return false }
        return CostUsageScanner.codexTokenIndexAnchorMatches(
            anchor,
            fileURL: fileURL,
            metadata: metadata)
    }

    private func persistFile(
        path: String,
        usage: CostUsageFileUsage,
        baseline: PersistedFileBaseline,
        calendar: Calendar) -> PersistedFileUpdate?
    {
        // Persistence strips detailed payloads; the decoded baseline retains the trusted parser marker.
        let parserStateChanged = baseline.usage?.codexParserRevision != usage.codexParserRevision
        let canReuseRows = baseline.canReuseRows && !parserStateChanged
        let tokenSnapshotsLoaded = baseline.tokenSnapshotsLoaded || parserStateChanged
        let sourceSnapshots = usage.codexTokenSnapshots ?? []
        let sourceRows = usage.codexRows ?? []
        // Archive state is filesystem-derived, not persisted; compare it at the same baseline.
        var persistedUsage = usage
        persistedUsage.codexArchived = baseline.usage?.codexArchived
        // The caller revalidates this baseline under the transaction's writer lock.
        if canReuseRows, !baseline.isOutdated, baseline.usage == persistedUsage,
           sourceRows.count == baseline.rowCount,
           !tokenSnapshotsLoaded || sourceSnapshots.count == baseline.snapshotCount
        {
            return nil
        }
        let details = StoredFileDetails(
            lastTotals: usage.lastTotals,
            projectPath: usage.projectPath,
            canonicalProjectPath: usage.canonicalProjectPath,
            costCacheComplete: usage.codexCostCacheComplete,
            session: usage.codexSession,
            workspaceFingerprint: usage.codexWorkspaceContentFingerprint,
            hasRows: usage.codexRows != nil,
            hasTurnIDs: usage.codexTurnIDs != nil,
            hasTokenSnapshots: !tokenSnapshotsLoaded || usage.codexTokenSnapshots != nil,
            hasSeenRawTotals: usage.seenRawTotals != nil,
            divergentTotals: usage.hasDivergentTotals,
            interleavedTotals: usage.hasInterleavedTotals,
            parserRevision: usage.codexParserRevision,
            hasExactUsageRowIndex: usage.codexNextUsageRowIndex != nil,
            forkAccountingState: usage.codexForkAccountingState,
            requestLedgerState: usage.codexRequestLedgerState)
        let file = CostUsageStoreFile(
            path: path,
            inode: Self.inode(from: usage.codexScanFileId),
            mtimeUnixMs: usage.mtimeUnixMs,
            size: usage.size,
            parsedBytes: usage.parsedBytes,
            anchor: usage.codexTokenIndexAnchor.map {
                CostUsageStoreValidationAnchor(
                    indexedBytes: $0.indexedBytes,
                    windowStart: $0.windowStart,
                    sha256: $0.sha256)
            },
            scanState: CostUsageStoreScanState(
                targetSize: usage.codexScanTargetSize,
                isComplete: usage.codexScanComplete != false,
                resumePayload: usage.codexJSONLResumeState.flatMap { try? JSONEncoder().encode($0) },
                tokenTimestampsMonotonic: usage.codexTokenTimestampsMonotonic,
                nextUsageRowIndex: usage.codexNextUsageRowIndex ?? CostUsageScanner
                    .nextCodexUsageRowIndex(usage.codexRows),
                lastModel: usage.lastModel,
                lastTurnID: usage.lastCodexTurnID,
                fileIdentity: usage.codexScanFileId,
                detailsPayload: try? JSONEncoder().encode(details)),
            sessionID: usage.sessionId,
            coverageSinceDay: usage.days.keys.min(),
            coverageUntilDay: usage.days.keys.max(),
            updatedAtUnixMs: max(usage.mtimeUnixMs, usage.codexSession?.latestActivityUnixMs ?? 0))
        _ = self.upsertFile(file)

        let appendSafe = canReuseRows
            && baseline.file?.scanState.fileIdentity == file.scanState.fileIdentity
            && (baseline.file?.parsedBytes ?? 0) < (file.parsedBytes ?? 0)
        let snapshotAction: CostUsagePersistenceAction = if tokenSnapshotsLoaded {
            CostUsagePersistencePlanner.action(
                canReuse: canReuseRows,
                appendSafe: appendSafe,
                persistedCount: baseline.snapshotCount,
                baseline: baseline.snapshots,
                source: sourceSnapshots)
        } else {
            .reuse
        }
        let snapshots = snapshotAction.materialize(sourceSnapshots) { index, snapshot in
            Self.tokenSnapshot(path: path, eventIndex: index, snapshot: snapshot, calendar: calendar)
        }
        switch snapshotAction {
        case .reuse:
            break
        case .append:
            _ = self.appendTokenSnapshots(snapshots)
        case .replace:
            _ = self.replaceTokenSnapshots(path: path, snapshots: snapshots)
        }

        // Rewriting whole sessions keeps both forms apart; an earlier version then falls back to the daily totals.
        let rowAction = CostUsagePersistencePlanner.action(
            canReuse: canReuseRows && !baseline.isOutdated,
            appendSafe: appendSafe,
            persistedCount: baseline.rowCount,
            baseline: baseline.usage?.codexRows ?? [],
            source: sourceRows)
        let rows: [CostUsageStoreUsageRow] = rowAction.materialize(sourceRows) { index, row in
            CostUsageStoreUsageRow(path: path, rowIndex: index, payload: row.packedPayload)
        }
        switch rowAction {
        case .reuse:
            break
        case .append:
            _ = self.appendUsageRows(rows)
        case .replace:
            _ = self.replaceUsageRows(path: path, rows: rows)
        }
        let fileAggregates = Self.fileAggregates(usage, recorder: self.scopedReadWorkRecorderForTesting)
            .sorted { ($0.day, $0.model) < ($1.day, $1.model) }
        _ = self.replaceFileDayAggregates(path: path, aggregates: fileAggregates)
        _ = self.upsertForkLineage(CostUsageStoreForkLineage(
            path: path,
            sessionID: usage.sessionId,
            forkedFromID: usage.forkedFromId,
            forkTimestamp: nil,
            dependencyKey: usage.forkBaselineDependencyKey,
            subagentState: nil,
            accountingState: nil))
        self.persistBuffers(path: path, usage: usage)
        let snapshotCount = tokenSnapshotsLoaded ? sourceSnapshots.count : baseline.snapshotCount
        _ = self.upsertAccumulator(CostUsageStoreAccumulator(
            path: path,
            eventCount: snapshotCount,
            nextUsageRowIndex: file.scanState.nextUsageRowIndex,
            countedTotals: usage.lastCountedTotals.map(Self.totals),
            rawTotalsBaseline: usage.lastRawTotalsBaseline.map(Self.totals),
            rawTotalsWatermark: usage.lastRawTotalsWatermark.map(Self.totals),
            sawDivergentTotals: usage.hasDivergentTotals ?? false,
            sawInterleavedTotals: usage.hasInterleavedTotals ?? false,
            seenRawTotals: (usage.seenRawTotals ?? []).map(Self.totals),
            updatedAtUnixMs: file.updatedAtUnixMs))
        return Self.makePersistedFileUpdate(PersistedFileUpdateInput(
            file: file,
            usage: usage,
            sourceRows: sourceRows,
            fileAggregates: fileAggregates,
            snapshotCount: snapshotCount,
            hasRows: details.hasRows,
            hasTurnIDs: details.hasTurnIDs,
            hasTokenSnapshots: details.hasTokenSnapshots,
            hasExactUsageRowIndex: details.hasExactUsageRowIndex == true))
    }
}

// MARK: - Aggregate and metadata conversion

extension CostUsageStore {
    private static func metadata(cache: CostUsageCache, calendar: Calendar) -> CostUsageStoreMetadata {
        CostUsageStoreMetadata(
            lastScanUnixMs: cache.lastScanUnixMs,
            scanSinceDay: cache.scanSinceKey,
            scanUntilDay: cache.scanUntilKey,
            timeZoneIdentifier: calendar.timeZone.identifier,
            pricingKey: cache.codexPricingKey,
            priorityMetadataKey: cache.codexPriorityMetadataKey,
            catchUpPending: cache.codexScanCatchUpPending == true,
            processedBytes: cache.codexScanProcessedBytes,
            totalBytes: cache.codexScanTotalBytes,
            completedFiles: cache.codexScanCompletedFiles,
            totalFiles: cache.codexScanTotalFiles,
            scanInventoryPaths: cache.codexScanInventoryPaths,
            rootMtimes: cache.roots,
            previousReportPayload: cache.codexPreviousReport.flatMap { try? JSONEncoder().encode($0) },
            priorityTurnStatePayload: self.priorityTurnStatePayload(cache: cache),
            projectMetadataVersion: cache.codexProjectMetadataVersion)
    }

    private static func priorityTurnStatePayload(cache: CostUsageCache) -> Data? {
        try? JSONEncoder().encode(StoredPriorityState(cache: cache))
    }

    private static func previousReport(
        cache: CostUsageCache,
        calendar: Calendar,
        reportWindow: (sinceKey: String, untilKey: String)?) -> CostUsageCodexPreviousReport?
    {
        guard let sinceKey = reportWindow?.sinceKey ?? cache.scanSinceKey,
              let untilKey = reportWindow?.untilKey ?? cache.scanUntilKey,
              let since = CostUsageScanner.parseDayKey(sinceKey, calendar: calendar),
              let until = CostUsageScanner.parseDayKey(untilKey, calendar: calendar)
        else { return nil }
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: until, calendar: calendar)
        let report = CostUsageScanner.buildCodexReportFromCache(cache: cache, range: range)
        return CostUsageCodexPreviousReport(
            report: report,
            cache: cache,
            reportSinceKey: sinceKey,
            reportUntilKey: untilKey,
            calendar: calendar)
    }

    private static func fileAggregates(
        _ usage: CostUsageFileUsage,
        recorder: CostUsageStoreReadWorkRecorder?) -> Dictionary<DayModelKey, CostUsageStoreDayAggregate>.Values
    {
        var values = self.packedAggregates(usage.days)
        func addKeys(_ map: [String: [String: some Any]]?) {
            for (day, models) in map ?? [:] {
                for model in models.keys {
                    let key = DayModelKey(day: day, model: model)
                    if values[key] == nil { values[key] = .zero(day: day, model: model) }
                }
            }
        }
        addKeys(usage.codexCostNanos)
        addKeys(usage.codexPrioritySurchargeNanos)
        addKeys(usage.codexStandardCostNanos)
        addKeys(usage.codexPriorityCostNanos)
        addKeys(usage.codexStandardTokens)
        addKeys(usage.codexPriorityTokens)
        for row in usage.codexRows ?? [] {
            recorder?.recordAggregateGroupingRowVisit()
            let key = DayModelKey(day: row.day, model: row.model)
            var aggregate = values[key] ?? .zero(day: row.day, model: row.model)
            if aggregate.requestCount == 0 {
                // Keep the first row's spelling even when a packed key is Unicode-equivalent.
                aggregate.day = row.day
                aggregate.model = row.model
            }
            aggregate.reasoningTokens += Int64(row.reasoning ?? 0)
            aggregate.requestCount += 1
            let isPriority = row.pricingMode == "priority"
            let total = Int64(max(0, row.input) + max(0, row.output))
            let isUltrafast = row.pricingMode == "ultrafast"
            if isUltrafast {
                aggregate.ultrafastTokens += total
            } else if isPriority {
                aggregate.priorityTokens += total
            } else {
                aggregate.standardTokens += total
            }
            if let cost = row.knownCostNanos {
                aggregate.authoritativeCostNanos += cost
            } else if isUltrafast {
                aggregate.ultrafastInputTokens += Int64(row.input)
                aggregate.ultrafastCachedTokens += Int64(row.cached)
                aggregate.ultrafastOutputTokens += Int64(row.output)
            } else if isPriority {
                aggregate.priorityInputTokens += Int64(row.input)
                aggregate.priorityCachedTokens += Int64(row.cached)
                aggregate.priorityOutputTokens += Int64(row.output)
            } else {
                aggregate.standardInputTokens += Int64(row.input)
                aggregate.standardCachedTokens += Int64(row.cached)
                aggregate.standardOutputTokens += Int64(row.output)
            }
            values[key] = aggregate
        }
        return values.values
    }

    /// Packed totals remain authoritative; rows supply pricing and request detail only.
    private static func packedAggregates(
        _ days: [String: [String: [Int]]]) -> [DayModelKey: CostUsageStoreDayAggregate]
    {
        var values: [DayModelKey: CostUsageStoreDayAggregate] = [:]
        for (day, models) in days {
            for (model, packed) in models {
                var aggregate = CostUsageStoreDayAggregate.zero(day: day, model: model)
                aggregate.inputTokens = Int64(packed[safe: 0] ?? 0)
                aggregate.cachedTokens = Int64(packed[safe: 1] ?? 0)
                aggregate.outputTokens = Int64(packed[safe: 2] ?? 0)
                values[DayModelKey(day: day, model: model)] = aggregate
            }
        }
        return values
    }

    static func globalAggregates(
        cache: CostUsageCache,
        recorder: CostUsageStoreReadWorkRecorder?) -> [CostUsageStoreDayAggregate]
    {
        var values = self.packedAggregates(cache.days)
        for usage in cache.files.values {
            for aggregate in self.fileAggregates(usage, recorder: recorder) {
                let key = DayModelKey(day: aggregate.day, model: aggregate.model)
                guard var value = values[key] else { continue }
                value.reasoningTokens += aggregate.reasoningTokens
                value.requestCount += aggregate.requestCount
                value.authoritativeCostNanos += aggregate.authoritativeCostNanos
                value.standardInputTokens += aggregate.standardInputTokens
                value.standardCachedTokens += aggregate.standardCachedTokens
                value.standardOutputTokens += aggregate.standardOutputTokens
                value.priorityInputTokens += aggregate.priorityInputTokens
                value.priorityCachedTokens += aggregate.priorityCachedTokens
                value.priorityOutputTokens += aggregate.priorityOutputTokens
                value.standardTokens += aggregate.standardTokens
                value.priorityTokens += aggregate.priorityTokens
                value.ultrafastInputTokens += aggregate.ultrafastInputTokens
                value.ultrafastCachedTokens += aggregate.ultrafastCachedTokens
                value.ultrafastOutputTokens += aggregate.ultrafastOutputTokens
                value.ultrafastTokens += aggregate.ultrafastTokens
                values[key] = value
            }
        }
        return values.values.sorted { ($0.day, $0.model) < ($1.day, $1.model) }
    }

    static func authoritativeCosts(
        from aggregates: [CostUsageStoreDayAggregate]) -> [String: [String: Int64]]?
    {
        var values: [String: [String: Int64]] = [:]
        for aggregate in aggregates where aggregate.authoritativeCostNanos != 0 {
            values[aggregate.day, default: [:]][aggregate.model] = aggregate.authoritativeCostNanos
        }
        return values.isEmpty ? nil : values
    }

    static func aggregateRows(
        from aggregates: [CostUsageStoreDayAggregate]) -> [CostUsageScanner.CodexUsageRow]
    {
        var rows: [CostUsageScanner.CodexUsageRow] = []
        for aggregate in aggregates {
            func append(input: Int64, cached: Int64, output: Int64, mode: String, cost: Int64? = nil) {
                guard input != 0 || cached != 0 || output != 0 || cost != nil else { return }
                rows.append(CostUsageScanner.CodexUsageRow(
                    day: aggregate.day,
                    model: aggregate.model,
                    turnID: nil,
                    eventIndex: nil,
                    input: Self.int(input),
                    cached: Self.int(cached),
                    output: Self.int(output),
                    knownCostNanos: cost,
                    pricingModel: aggregate.model,
                    pricingMode: mode))
            }
            append(
                input: aggregate.standardInputTokens,
                cached: aggregate.standardCachedTokens,
                output: aggregate.standardOutputTokens,
                mode: "standard")
            append(
                input: aggregate.priorityInputTokens,
                cached: aggregate.priorityCachedTokens,
                output: aggregate.priorityOutputTokens,
                mode: "priority")
            append(
                input: aggregate.ultrafastInputTokens,
                cached: aggregate.ultrafastCachedTokens,
                output: aggregate.ultrafastOutputTokens,
                mode: "ultrafast")
            if aggregate.authoritativeCostNanos != 0 {
                append(input: 0, cached: 0, output: 0, mode: "standard", cost: aggregate.authoritativeCostNanos)
            }
        }
        return rows
    }

    static func modeTokens(
        from aggregates: [CostUsageStoreDayAggregate],
        priority: Bool) -> [String: [String: Int]]?
    {
        var values: [String: [String: Int]] = [:]
        for aggregate in aggregates {
            let count = priority ? aggregate.priorityTokens : aggregate.standardTokens
            guard count > 0 else { continue }
            values[aggregate.day, default: [:]][aggregate.model] = Self.int(count)
        }
        return values.isEmpty ? nil : values
    }

    static func days(from aggregates: [CostUsageStoreDayAggregate]) -> [String: [String: [Int]]] {
        var values: [String: [String: [Int]]] = [:]
        for aggregate in aggregates {
            values[aggregate.day, default: [:]][aggregate.model] = [
                Self.int(aggregate.inputTokens),
                Self.int(aggregate.cachedTokens),
                Self.int(aggregate.outputTokens),
            ]
        }
        return values
    }
}

// MARK: - Opaque state conversion

extension CostUsageStore {
    static func discoveryState(_ value: CostUsageCodexSessionDiscovery?) -> CostUsageStoreDiscoveryState? {
        value.map {
            CostUsageStoreDiscoveryState(
                roots: $0.roots,
                generation: $0.generation,
                directoryPaths: $0.directoryPaths,
                nextDirectoryIndex: $0.nextDirectoryIndex,
                filePaths: $0.filePaths,
                nextFileIndex: $0.nextFileIndex,
                filePathBySessionID: $0.filePathBySessionId,
                missingSessionIDs: $0.missingSessionIds,
                pendingSessionIDs: $0.pendingSessionIds,
                validationDirectoryIndex: $0.validationDirectoryIndex,
                isComplete: $0.isComplete,
                payload: try? JSONEncoder().encode($0))
        }
    }

    static func lookbackState(_ value: CostUsageCodexActiveLookbackState?) -> CostUsageStoreLookbackState? {
        value.map {
            CostUsageStoreLookbackState(
                scanSinceDay: $0.scanSinceKey,
                rootPaths: $0.rootPaths,
                nextDayByRoot: $0.nextDayKeyByRoot,
                nextDirectoryOffsetByRoot: $0.nextDirectoryOffsetByRoot,
                completedRootPaths: $0.completedRootPaths,
                pendingFilePaths: $0.pendingFilePaths,
                legacyRecursivePendingRootPaths: $0.legacyRecursivePendingRootPaths,
                currentWindowNextDayKeyByRoot: $0.currentWindowNextDayKeyByRoot,
                currentWindowDirectoryOffsetByRoot: $0.currentWindowDirectoryOffsetByRoot,
                completedCurrentWindowRootPaths: $0.completedCurrentWindowRootPaths,
                currentWindowFlatDirectoryOffsetByRoot: $0.currentWindowFlatDirectoryOffsetByRoot,
                completedCurrentWindowFlatRootPaths: $0.completedCurrentWindowFlatRootPaths,
                cacheWideMigrationQueueActive: $0.cacheWideMigrationQueueActive,
                nextLiveFileIndex: $0.nextLiveFileIndex,
                liveDiscovery: $0.liveDiscovery)
        }
    }

    private static func lookback(from value: CostUsageStoreLookbackState) -> CostUsageCodexActiveLookbackState {
        CostUsageCodexActiveLookbackState(
            scanSinceKey: value.scanSinceDay,
            rootPaths: value.rootPaths,
            nextDayKeyByRoot: value.nextDayByRoot,
            nextDirectoryOffsetByRoot: value.nextDirectoryOffsetByRoot,
            completedRootPaths: value.completedRootPaths,
            pendingFilePaths: value.pendingFilePaths,
            legacyRecursivePendingRootPaths: value.legacyRecursivePendingRootPaths,
            currentWindowNextDayKeyByRoot: value.currentWindowNextDayKeyByRoot,
            currentWindowDirectoryOffsetByRoot: value.currentWindowDirectoryOffsetByRoot,
            completedCurrentWindowRootPaths: value.completedCurrentWindowRootPaths,
            currentWindowFlatDirectoryOffsetByRoot: value.currentWindowFlatDirectoryOffsetByRoot,
            completedCurrentWindowFlatRootPaths: value.completedCurrentWindowFlatRootPaths,
            cacheWideMigrationQueueActive: value.cacheWideMigrationQueueActive,
            nextLiveFileIndex: value.nextLiveFileIndex,
            liveDiscovery: value.liveDiscovery)
    }

    private static func tokenSnapshot(
        path: String,
        eventIndex: Int,
        snapshot: CostUsageCodexTokenSnapshot,
        calendar: Calendar) -> CostUsageStoreTokenSnapshot
    {
        let date = CostUsageScanner.dateFromTimestamp(snapshot.timestamp)
        return CostUsageStoreTokenSnapshot(
            path: path,
            eventIndex: eventIndex,
            timestamp: snapshot.timestamp,
            timestampUnixMs: date.map { Int64($0.timeIntervalSince1970 * 1000) },
            day: date.map { CostUsageScanner.CostUsageDayRange.dayKey(from: $0, calendar: calendar) },
            last: snapshot.last.map(Self.totals),
            total: snapshot.total.map(Self.totals),
            endOffset: snapshot.endOffset)
    }

    static func tokenSnapshot(from value: CostUsageStoreTokenSnapshot) -> CostUsageCodexTokenSnapshot {
        CostUsageCodexTokenSnapshot(
            timestamp: value.timestamp,
            last: self.totals(from: value.last),
            total: self.totals(from: value.total),
            endOffset: value.endOffset)
    }

    private func persistBuffers(path: String, usage: CostUsageFileUsage) {
        let evidence: [(CostUsageStoreBufferedLineKind, Data?)] = [
            (.sourcePricingEvidence, usage.codexPendingSourcePricing.flatMap { try? JSONEncoder().encode($0) }),
            (.sourcePricingAnchor, usage.codexPendingSourcePricingAnchor.flatMap { try? JSONEncoder().encode($0) }),
            (.pricingEvidence, usage.codexPendingPricing.flatMap { try? JSONEncoder().encode($0) }),
        ]
        for (kind, payload) in evidence {
            _ = self.replaceBufferedLines(path: path, kind: kind, lines: payload.map {
                [CostUsageStoreBufferedLine(path: path, kind: kind, lineIndex: 0, payload: $0)]
            } ?? [])
        }
        let pairs: [(CostUsageStoreBufferedLineKind, [CostUsageScanner.CodexBufferedFastLine]?)] = [
            (.subagent, usage.codexBufferedSubagentLines),
            (.unresolvedFork, usage.codexBufferedUnresolvedForkLines),
        ]
        for (kind, source) in pairs {
            let lines = (source ?? []).enumerated().compactMap { index, line -> CostUsageStoreBufferedLine? in
                guard let payload = try? JSONEncoder().encode(line) else { return nil }
                return CostUsageStoreBufferedLine(path: path, kind: kind, lineIndex: index, payload: payload)
            }
            _ = self.replaceBufferedLines(path: path, kind: kind, lines: lines)
        }
    }

    private static func bufferedLines(
        _ values: [CostUsageStoreBufferedLine],
        kind: CostUsageStoreBufferedLineKind,
        decoder: JSONDecoder) -> [CostUsageScanner.CodexBufferedFastLine]?
    {
        let lines: [CostUsageScanner.CodexBufferedFastLine] = values.lazy.filter { $0.kind == kind }.compactMap {
            try? decoder.decode(CostUsageScanner.CodexBufferedFastLine.self, from: $0.payload)
        }
        return lines.isEmpty ? nil : lines
    }

    private func deleteRemovedFiles(
        previous: CodexPersistenceState,
        cache: CostUsageCache) -> [String]
    {
        var removed: [String] = []
        for file in previous.files where !file.belongsToOpenCodeLocalHistory && cache.files[file.path] == nil {
            _ = self.deleteFile(path: file.path)
            removed.append(file.path)
        }
        return removed
    }

    private static func inode(from identity: String?) -> Int64? {
        identity?.split(separator: ":").last.flatMap { Int64($0) }
    }

    private static func device(from identity: String?) -> String? {
        identity?.split(separator: ":", maxSplits: 1).first.map(String.init)
    }

    private static func totals(_ value: CostUsageCodexTotals) -> CostUsageStoreTotals {
        CostUsageStoreTotals(
            input: Int64(value.input),
            cached: Int64(value.cached),
            output: Int64(value.output),
            reasoning: value.reasoning.map(Int64.init))
    }

    private static func totals(from value: CostUsageStoreTotals?) -> CostUsageCodexTotals? {
        value.map { CostUsageCodexTotals(
            input: Self.int($0.input),
            cached: Self.int($0.cached),
            output: Self.int($0.output),
            reasoning: $0.reasoning.map(Self.int)) }
    }

    private static func int(_ value: Int64) -> Int {
        Int(clamping: value)
    }
}

// MARK: - Synchronous scanner bridge

struct CostUsageStoreLoad: @unchecked Sendable {
    var store: CostUsageStore
    var cache: CostUsageCache
    var receipt: CostUsageStore.CodexBaselineReceipt
    var unloadedTokenSnapshotPaths: Set<String> = []

    func release() {
        self.store.syncReleaseCodexBaseline(self.receipt)
    }
}

package enum CostUsageStoreAccess {
    private final class SharedStoreRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(path: String, home: String, store: CostUsageStore)] = []
        /// The app normally owns one cache root. Keep a small bound for managed/test roots so
        /// decoded scan/read state and idle SQLite connections cannot grow with every path seen.
        private let capacity = 4

        var stores: [CostUsageStore] {
            self.lock.withLock { self.entries.map(\.store) }
        }

        func store(cacheRoot: URL?, home: String) -> CostUsageStore {
            let candidate = CostUsageStore(cacheRoot: cacheRoot, home: home)
            let key = candidate.databaseURL.standardizedFileURL.path
            return self.lock.withLock {
                let store: CostUsageStore = if let index = self.entries
                    .firstIndex(where: { $0.path == key && $0.home == home })
                {
                    self.entries.remove(at: index).store
                } else {
                    candidate
                }
                self.entries.append((key, home, store))
                if self.entries.count > self.capacity { self.entries.removeFirst() }
                return store
            }
        }
    }

    private static let sharedReadStores = SharedStoreRegistry()
    /// Separate stores prevent report reads from superseding an in-flight scanner receipt.
    private static let sharedScanStores = SharedStoreRegistry()

    static func releaseIdleScanState(cacheRoot: URL?) {
        for store in self.scanStores(cacheRoot: cacheRoot) {
            store.syncReleaseIdleCodexScan()
        }
    }

    private static func scanStores(cacheRoot: URL?) -> [CostUsageStore] {
        var stores = self.sharedScanStores.stores
        #if DEBUG
        if let store = CostUsageStoreTestHooks.current.scanStoreOverride { stores = [store] }
        #endif
        let url = CostUsageStore.databaseURL(cacheRoot: cacheRoot).standardizedFileURL
        return stores.filter { $0.databaseURL.standardizedFileURL == url }
    }

    /// Discards warm rows after their scanner releases its receipt; SQLite stays authoritative. Waits for a busy store
    /// without blocking a cooperative thread.
    package static func releaseIdleScans() async {
        #if DEBUG
        if let store = CostUsageStoreTestHooks.current.scanStoreOverride {
            await store.releaseIdleCodexScan()
            return
        }
        #endif
        for store in self.sharedScanStores.stores {
            await store.releaseIdleCodexScan()
        }
    }

    static func readView(
        cacheRoot: URL?,
        home: String = CodexHomeCostStoreScope.key(),
        calendar: Calendar,
        purpose: CostUsageStoreReadPurpose,
        sourceScope: OpenCodeLocalHistoryAdapter.ReadScope? = nil) -> CostUsageStoreReadView
    {
        self.sharedReadStores.store(cacheRoot: cacheRoot, home: home)
            .syncLoadCodexReadView(calendar: calendar, purpose: purpose, sourceScope: sourceScope)
    }

    static func reportView(
        cacheRoot: URL?,
        home: String = CodexHomeCostStoreScope.key(),
        request: CodexReportViewRequest) -> CostUsageStoreReadView
    {
        // While a scan is warm, its committed rows are the database's rows. Decoding them again would double both
        // the work and the memory. The view itself answers whether the history is complete enough to publish.
        if let view = self.scanStores(cacheRoot: cacheRoot).first(where: { $0.home == home })?
            .syncRetainedCodexReportView(calendar: request.calendar, sourceScope: request.sourceScope)
        {
            return view.scoped(to: request.roots)
        }
        return self.sharedReadStores.store(cacheRoot: cacheRoot, home: home)
            .syncLoadCodexReportView(request)
    }

    /// The scanner's shared store actor, for sibling writers that must commit through the
    /// same persistence owner (e.g. the OpenCode local history adapter, #4752). Do not
    /// construct a separate store against the same database: this registry is the writer.
    static func sharedScanStore(cacheRoot: URL?) -> CostUsageStore {
        self.sharedScanStores.store(cacheRoot: cacheRoot, home: CodexHomeCostStoreScope.key())
    }

    static func load(
        cacheRoot: URL?,
        home: String = CodexHomeCostStoreScope.key(),
        calendar: Calendar) -> CostUsageStoreLoad
    {
        #if DEBUG
        if let store = CostUsageStoreTestHooks.current.scanStoreOverride,
           store.databaseURL == CostUsageStore.databaseURL(cacheRoot: cacheRoot),
           store.home == home
        {
            return store.syncLoadCodexScan(calendar: calendar)
        }
        #endif
        return self.sharedScanStores.store(cacheRoot: cacheRoot, home: home).syncLoadCodexScan(calendar: calendar)
    }

    static func read(
        cacheRoot: URL?,
        home: String = CodexHomeCostStoreScope.key(),
        calendar: Calendar = .current) -> CostUsageCache
    {
        CostUsageStore(cacheRoot: cacheRoot, home: home).syncLoadCodexCache(calendar: calendar)
    }

    /// Cache read for callers whose work is row pricing and daily aggregates. Skipping the token
    /// snapshot table keeps large local histories from being materialized in full.
    static func readWithoutTokenSnapshots(
        cacheRoot: URL?,
        home: String = CodexHomeCostStoreScope.key(),
        calendar: Calendar = .current) -> CostUsageCache
    {
        CostUsageStore(cacheRoot: cacheRoot, home: home).syncLoadCodexCache(
            calendar: calendar,
            loadTokenSnapshots: false)
    }

    #if DEBUG
    /// Metadata-only test edits must use the same receipt as the original load.
    @discardableResult
    static func replace(
        cacheRoot: URL?,
        home: String = CodexHomeCostStoreScope.key(),
        cache: CostUsageCache,
        calendar: Calendar = .current) -> CostUsageStoreBudgetResult
    {
        let loaded = self.load(cacheRoot: cacheRoot, home: home, calendar: calendar)
        defer { loaded.release() }
        let since = cache.scanSinceKey ?? "0000-01-01"
        let until = cache.scanUntilKey ?? "9999-12-31"
        return self.save(
            store: loaded.store,
            cache: cache,
            calendar: calendar,
            requestedScanWindow: (sinceKey: since, untilKey: until),
            receipt: loaded.receipt)
    }
    #endif

    @discardableResult
    static func save(
        store: CostUsageStore,
        cache: CostUsageCache,
        calendar: Calendar,
        requestedScanWindow: (sinceKey: String, untilKey: String),
        reportWindow: (sinceKey: String, untilKey: String)? = nil,
        unloadedTokenSnapshotPaths: Set<String> = [],
        skipIdenticalContent: Bool = false,
        receipt: CostUsageStore.CodexBaselineReceipt? = nil) -> CostUsageStoreBudgetResult
    {
        store.syncSaveCodexCache(
            cache,
            calendar: calendar,
            requestedScanWindow: requestedScanWindow,
            reportWindow: reportWindow,
            unloadedTokenSnapshotPaths: unloadedTokenSnapshotPaths,
            skipIdenticalContent: skipIdenticalContent,
            receipt: receipt)
    }
}
