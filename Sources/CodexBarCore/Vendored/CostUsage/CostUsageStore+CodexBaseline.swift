import Foundation

extension CostUsageStore {
    struct DecodedCodexUsageRows {
        var rowsByPath: [String: [CostUsageScanner.CodexUsageRow]] = [:]
        var rowCounts: [String: Int] = [:]
    }

    /// Only the actor can resolve this receipt. It carries no decoded state or SQLite handle.
    final class CodexBaselineReceipt: Sendable {
        fileprivate let id = UUID()
        private let store: CostUsageStore

        fileprivate init(store: CostUsageStore) {
            self.store = store
        }

        deinit {
            let store = self.store
            let id = self.id
            Task { await store.releaseCodexBaseline(id: id) }
        }
    }

    struct CodexPersistenceState {
        var metadata: CostUsageStoreMetadata
        var files: [CostUsageStoreFile]
        let dayAggregates: [CostUsageStoreDayAggregate]
        var snapshotCounts: [String: Int]
        var rowCounts: [String: Int]

        init(
            metadata: CostUsageStoreMetadata,
            files: [CostUsageStoreFile],
            dayAggregates: [CostUsageStoreDayAggregate],
            snapshotCounts: [String: Int],
            rowCounts: [String: Int])
        {
            self.metadata = metadata
            self.files = files
            self.dayAggregates = dayAggregates
            self.snapshotCounts = snapshotCounts
            self.rowCounts = rowCounts
        }

        init(
            snapshot: CostUsageStoreSnapshot,
            snapshotCounts: [String: Int]? = nil,
            rowCounts: [String: Int]? = nil)
        {
            self.metadata = snapshot.metadata
            self.dayAggregates = snapshot.dayAggregates
            self.files = snapshot.files.map { file in
                var file = file
                // Detailed payloads already belong to the typed cache; unloaded snapshot
                // presence is carried separately from a genuinely absent history.
                file.scanState.resumePayload = nil
                file.scanState.detailsPayload = nil
                return file
            }
            self.snapshotCounts = snapshotCounts
                ?? snapshot.tokenSnapshots.reduce(into: [:]) { $0[$1.path, default: 0] += 1 }
            self.rowCounts = rowCounts ?? snapshot.usageRows.reduce(into: [:]) { $0[$1.path, default: 0] += 1 }
        }
    }

    struct CodexDecodedBaseline {
        var decoded: CostUsageCache
        var persistence: CodexPersistenceState
        var stamp: DatabaseStamp
        var unloadedTokenSnapshotPaths: Set<String>
        var tokenSnapshotsLoaded: Bool
        var hydratedTokenSnapshots: [String: [CostUsageCodexTokenSnapshot]] = [:]
    }

    struct RetainedCodexBaseline {
        var id: UUID
        var baseline: CodexDecodedBaseline
    }

    struct RetainedCodexRead {
        var decoded: CostUsageCache
        var persistence: CodexPersistenceState
        var stamp: DatabaseStamp
        var purpose: CostUsageStoreReadPurpose
        var source: OpenCodeLocalHistoryAdapter.StoredSummary?
    }

    struct PersistedFileUpdate {
        let file: CostUsageStoreFile
        let decodedUsage: CostUsageFileUsage
        let snapshotCount: Int
        let rowCount: Int
        let hasTokenSnapshots: Bool
    }

    enum PersistedFileResult {
        case unchanged
        case written(PersistedFileUpdate, expectedChanges: Int64?)
        case failed
    }

    struct SingletonWriteOutcome {
        let expectedChanges: Int64?
    }

    struct RetainedSaveAccumulator {
        var filesByPath: [String: CostUsageStoreFile]
        var decodedFiles: [String: CostUsageFileUsage]
        var snapshotCounts: [String: Int]
        var rowCounts: [String: Int]
        var unloadedPaths: Set<String>
        var mutatedFiles: Bool
        var expectedStamp: DatabaseStamp?

        init(
            baseline: CodexDecodedBaseline,
            previousFilesByPath: [String: CostUsageStoreFile],
            removedPaths: [String],
            hasOpenCodeLocalHistory: Bool)
        {
            self.filesByPath = previousFilesByPath
            self.decodedFiles = baseline.decoded.files
            self.snapshotCounts = baseline.persistence.snapshotCounts
            self.rowCounts = baseline.persistence.rowCounts
            self.unloadedPaths = baseline.unloadedTokenSnapshotPaths
            self.mutatedFiles = !removedPaths.isEmpty
            // Certify retained state only when every SQLite row change in this transaction
            // has an exact expected count (no ON DELETE CASCADE from removed files and no
            // OpenCode delta merges).
            self.expectedStamp = (!baseline.tokenSnapshotsLoaded && !hasOpenCodeLocalHistory && removedPaths.isEmpty)
                ? baseline.stamp : nil
            for path in removedPaths {
                self.filesByPath.removeValue(forKey: path)
                self.decodedFiles.removeValue(forKey: path)
                self.snapshotCounts.removeValue(forKey: path)
                self.rowCounts.removeValue(forKey: path)
                self.unloadedPaths.remove(path)
            }
        }

        mutating func recordExpectedChanges(_ delta: Int64?) {
            if let delta {
                self.expectedStamp?.totalChanges += delta
            } else {
                self.expectedStamp = nil
            }
        }

        mutating func record(_ update: PersistedFileUpdate, path: String, expectedChanges: Int64?) {
            self.mutatedFiles = true
            self.filesByPath[path] = update.file
            self.decodedFiles[path] = update.decodedUsage
            self.snapshotCounts[path] = update.snapshotCount
            self.rowCounts[path] = update.rowCount
            if update.hasTokenSnapshots {
                self.unloadedPaths.insert(path)
            } else {
                self.unloadedPaths.remove(path)
            }
            self.recordExpectedChanges(expectedChanges)
        }

        func makeBaseline(
            cache: CostUsageCache,
            previousFiles: [CostUsageStoreFile],
            metadata: CostUsageStoreMetadata,
            dayAggregates: [CostUsageStoreDayAggregate],
            stamp: DatabaseStamp) -> CodexDecodedBaseline
        {
            var retainedDecoded = cache
            retainedDecoded.files = self.decodedFiles
            retainedDecoded.days = CostUsageStore.days(from: dayAggregates)
            retainedDecoded.lastScanUnixMs = metadata.lastScanUnixMs
            retainedDecoded.scanSinceKey = metadata.scanSinceDay
            retainedDecoded.scanUntilKey = metadata.scanUntilDay
            retainedDecoded.timeZoneIdentifier = metadata.timeZoneIdentifier
            retainedDecoded.codexPricingKey = metadata.pricingKey
            retainedDecoded.codexPriorityMetadataKey = metadata.priorityMetadataKey
            retainedDecoded.codexScanCatchUpPending = metadata.catchUpPending
            retainedDecoded.codexScanProcessedBytes = metadata.processedBytes
            retainedDecoded.codexScanTotalBytes = metadata.totalBytes
            retainedDecoded.codexScanCompletedFiles = metadata.completedFiles
            retainedDecoded.codexScanTotalFiles = metadata.totalFiles
            retainedDecoded.codexScanInventoryPaths = metadata.scanInventoryPaths
            retainedDecoded.roots = metadata.rootMtimes
            retainedDecoded.codexProjectMetadataVersion = metadata.projectMetadataVersion
            let retainedFiles = self.mutatedFiles
                ? self.filesByPath.values.sorted { $0.path < $1.path }
                : previousFiles
            return CodexDecodedBaseline(
                decoded: retainedDecoded,
                persistence: CodexPersistenceState(
                    metadata: metadata,
                    files: retainedFiles,
                    dayAggregates: dayAggregates,
                    snapshotCounts: self.snapshotCounts,
                    rowCounts: self.rowCounts),
                stamp: stamp,
                unloadedTokenSnapshotPaths: self.unloadedPaths,
                tokenSnapshotsLoaded: false)
        }
    }

    struct PersistedFileUpdateInput {
        let file: CostUsageStoreFile
        let usage: CostUsageFileUsage
        let sourceRows: [CostUsageScanner.CodexUsageRow]
        let fileAggregates: [CostUsageStoreDayAggregate]
        let snapshotCount: Int
        let hasRows: Bool
        let hasTurnIDs: Bool
        let hasTokenSnapshots: Bool
        let hasExactUsageRowIndex: Bool
    }

    static func makePersistedFileUpdate(_ input: PersistedFileUpdateInput) -> PersistedFileUpdate {
        var strippedFile = input.file
        strippedFile.scanState.resumePayload = nil
        strippedFile.scanState.detailsPayload = nil
        let restoredRows = input.sourceRows.isEmpty
            ? Self.aggregateRows(from: input.fileAggregates)
            : input.sourceRows
        let decodedUsage = CostUsageFileUsage(
            mtimeUnixMs: input.file.mtimeUnixMs,
            size: input.file.size,
            days: Self.days(from: input.fileAggregates),
            parsedBytes: input.file.parsedBytes,
            lastModel: input.file.scanState.lastModel,
            lastTotals: input.usage.lastTotals,
            lastCountedTotals: input.usage.lastCountedTotals,
            lastRawTotalsBaseline: input.usage.lastRawTotalsBaseline,
            lastRawTotalsWatermark: input.usage.lastRawTotalsWatermark,
            seenRawTotals: input.usage.seenRawTotals,
            hasDivergentTotals: input.usage.hasDivergentTotals,
            hasInterleavedTotals: input.usage.hasInterleavedTotals,
            lastCodexTurnID: input.file.scanState.lastTurnID,
            sessionId: input.file.sessionID,
            forkedFromId: input.usage.forkedFromId,
            forkBaselineDependencyKey: input.usage.forkBaselineDependencyKey,
            projectPath: input.usage.projectPath,
            canonicalProjectPath: input.usage.canonicalProjectPath,
            codexCostCacheComplete: input.usage.codexCostCacheComplete,
            codexSession: input.usage.codexSession,
            codexCostNanos: Self.authoritativeCosts(from: input.fileAggregates),
            codexStandardTokens: Self.modeTokens(from: input.fileAggregates, priority: false),
            codexPriorityTokens: Self.modeTokens(from: input.fileAggregates, priority: true),
            codexTurnIDs: input.hasTurnIDs ? CostUsageScanner.codexTurnIDs(rows: input.sourceRows) ?? [] : nil,
            codexWorkspaceContentFingerprint: input.usage.codexWorkspaceContentFingerprint,
            codexRows: input.hasRows ? restoredRows : nil,
            codexNextUsageRowIndex: input.hasExactUsageRowIndex ? input.file.scanState.nextUsageRowIndex : nil,
            codexPendingPricing: input.usage.codexPendingPricing,
            codexPendingSourcePricing: input.usage.codexPendingSourcePricing,
            codexPendingSourcePricingAnchor: input.usage.codexPendingSourcePricingAnchor,
            codexTokenSnapshots: nil,
            codexTokenCheckpoints: nil,
            codexTokenTimestampsMonotonic: input.file.scanState.tokenTimestampsMonotonic,
            codexTokenIndexAnchor: input.usage.codexTokenIndexAnchor,
            claudeRows: nil,
            codexScanFileId: input.file.scanState.fileIdentity,
            codexScanTargetSize: input.file.scanState.targetSize,
            codexScanComplete: input.file.scanState.isComplete,
            codexJSONLResumeState: input.usage.codexJSONLResumeState,
            codexForkAccountingState: input.usage.codexForkAccountingState,
            codexRequestLedgerState: input.usage.codexRequestLedgerState,
            codexBufferedSubagentLines: (input.usage.codexBufferedSubagentLines?.isEmpty == false)
                ? input.usage.codexBufferedSubagentLines : nil,
            codexBufferedUnresolvedForkLines: (input.usage.codexBufferedUnresolvedForkLines?.isEmpty == false)
                ? input.usage.codexBufferedUnresolvedForkLines : nil,
            codexReadRetryBufferPresence: nil,
            codexParserRevision: input.usage.codexParserRevision)
        return PersistedFileUpdate(
            file: strippedFile,
            decodedUsage: decodedUsage,
            snapshotCount: input.snapshotCount,
            rowCount: input.sourceRows.count,
            hasTokenSnapshots: input.hasTokenSnapshots)
    }

    func persistDayAggregates(
        cache: CostUsageCache,
        baseline: CodexDecodedBaseline,
        previous: CodexPersistenceState,
        hasOpenCodeLocalHistory: Bool) -> (aggregates: [CostUsageStoreDayAggregate], expectedChanges: Int64?)?
    {
        let after = Self.globalAggregates(cache: cache, recorder: self.scopedReadWorkRecorderForTesting)
        if hasOpenCodeLocalHistory {
            let before = Self.globalAggregates(cache: baseline.decoded, recorder: nil)
            let ok = self.withDatabase(default: false) { database in
                if before != after {
                    try Self.mergeDayAggregatesIn(
                        database,
                        deltas: before.map(Self.negatedAggregate) + after,
                        home: self.home)
                }
                return true
            }
            return ok ? (after, nil) : nil
        }
        let result: (ok: Bool, expectedChanges: Int64) = self.withDatabase(default: (false, 0)) { database in
            let changes = try Self.updateDayAggregates(
                database,
                previous: previous.dayAggregates,
                current: after,
                home: self.home)
            return (true, changes)
        }
        return result.ok ? (after, result.expectedChanges) : nil
    }

    func persistSaveSingletons(
        metadata: CostUsageStoreMetadata,
        cache: CostUsageCache,
        baseline: CodexDecodedBaseline) -> SingletonWriteOutcome?
    {
        let metadataResult = self.setSingletonCountingChanges(metadata, table: "scan_metadata")
        guard metadataResult.ok else { return nil }
        var expectedChanges = metadataResult.expectedChanges
        if cache.codexSessionDiscovery == nil
            || cache.codexSessionDiscovery != baseline.decoded.codexSessionDiscovery
        {
            let discoveryResult = self.setSingletonCountingChanges(
                Self.discoveryState(cache.codexSessionDiscovery),
                table: "discovery_state")
            guard discoveryResult.ok else { return nil }
            expectedChanges = Self.combineExpectedChanges(expectedChanges, discoveryResult.expectedChanges)
        }
        if cache.codexActiveLookbackState == nil
            || cache.codexActiveLookbackState != baseline.decoded.codexActiveLookbackState
        {
            let lookbackResult = self.setSingletonCountingChanges(
                Self.lookbackState(cache.codexActiveLookbackState),
                table: "lookback_state")
            guard lookbackResult.ok else { return nil }
            expectedChanges = Self.combineExpectedChanges(expectedChanges, lookbackResult.expectedChanges)
        }
        return SingletonWriteOutcome(expectedChanges: expectedChanges)
    }

    static func combineExpectedChanges(_ lhs: Int64?, _ rhs: Int64?) -> Int64? {
        guard let lhs, let rhs else { return nil }
        return lhs + rhs
    }

    func persistBuffers(path: String, usage: CostUsageFileUsage) -> (ok: Bool, expectedChanges: Int64?) {
        var expectedChanges: Int64? = 0
        let evidence: [(CostUsageStoreBufferedLineKind, Data?)] = [
            (.sourcePricingEvidence, usage.codexPendingSourcePricing.flatMap { try? JSONEncoder().encode($0) }),
            (.sourcePricingAnchor, usage.codexPendingSourcePricingAnchor.flatMap { try? JSONEncoder().encode($0) }),
            (.pricingEvidence, usage.codexPendingPricing.flatMap { try? JSONEncoder().encode($0) }),
        ]
        for (kind, payload) in evidence {
            let result = self.replaceBufferedLinesCountingChanges(path: path, kind: kind, lines: payload.map {
                [CostUsageStoreBufferedLine(path: path, kind: kind, lineIndex: 0, payload: $0)]
            } ?? [])
            guard result.ok else { return (false, nil) }
            expectedChanges = Self.combineExpectedChanges(expectedChanges, result.expectedChanges)
        }
        let pairs: [(CostUsageStoreBufferedLineKind, [CostUsageScanner.CodexBufferedFastLine]?)] = [
            (.subagent, usage.codexBufferedSubagentLines),
            (.unresolvedFork, usage.codexBufferedUnresolvedForkLines),
        ]
        for (kind, source) in pairs {
            let lines = (source ?? []).enumerated().compactMap { index, line -> CostUsageStoreBufferedLine? in
                guard let payload = try? JSONEncoder().encode(line) else { return nil }
                return CostUsageStoreBufferedLine(
                    path: path,
                    kind: kind,
                    lineIndex: index,
                    ordinal: nil,
                    endOffset: nil,
                    payload: payload)
            }
            let result = self.replaceBufferedLinesCountingChanges(path: path, kind: kind, lines: lines)
            guard result.ok else { return (false, nil) }
            expectedChanges = Self.combineExpectedChanges(expectedChanges, result.expectedChanges)
        }
        return (true, expectedChanges)
    }

    func loadCodexScan(calendar: Calendar) -> CostUsageStoreLoad {
        self.retainedCodexBaseline = nil
        _ = self.removeLegacyCodexArtifactIfPresent()
        let receipt = CodexBaselineReceipt(store: self)
        if self.retainedCodexScan?.stamp != self.currentDatabaseStamp() {
            self.retainedCodexScan = nil
        }
        guard let baseline = self.retainedCodexScan ?? self.readCodexBaseline() else {
            // Keep a receipt even on failure so save cannot fall back to accepting unbased content.
            return CostUsageStoreLoad(store: self, cache: CostUsageCache(), receipt: receipt)
        }
        self.retainedCodexScan = baseline
        self.retainedCodexBaseline = RetainedCodexBaseline(id: receipt.id, baseline: baseline)
        let compatible = baseline.decoded.timeZoneIdentifier == nil
            || baseline.decoded.timeZoneIdentifier == calendar.timeZone.identifier
        let cache = compatible ? Self.reconciledCodexCache(
            baseline.decoded, persistence: baseline.persistence) : CostUsageCache()
        return CostUsageStoreLoad(
            store: self,
            cache: cache,
            receipt: receipt,
            unloadedTokenSnapshotPaths: compatible ? baseline.unloadedTokenSnapshotPaths : [])
    }

    func releaseCodexBaseline(_ receipt: CodexBaselineReceipt) {
        self.releaseCodexBaseline(id: receipt.id)
    }

    private func releaseCodexBaseline(id: UUID) {
        if self.retainedCodexBaseline?.id == id {
            self.retainedCodexBaseline = nil
            #if DEBUG
            let observer = self.codexBaselineReleaseObserverForTesting
            self.codexBaselineReleaseObserverForTesting = nil
            observer?()
            #endif
        }
    }

    func codexBaselineStamp(for receipt: CodexBaselineReceipt) -> DatabaseStamp? {
        guard self.retainedCodexBaseline?.id == receipt.id else { return nil }
        return self.retainedCodexBaseline?.baseline.stamp
    }

    func takeCodexBaseline(_ receipt: CodexBaselineReceipt?) -> CodexDecodedBaseline? {
        guard let receipt else {
            self.retainedCodexBaseline = nil
            return self.readCodexBaseline(loadTokenSnapshots: true)
        }
        guard self.retainedCodexBaseline?.id == receipt.id else { return nil }
        defer { self.retainedCodexBaseline = nil }
        return self.retainedCodexBaseline?.baseline
    }

    func readCodexBaseline(loadTokenSnapshots: Bool = false) -> CodexDecodedBaseline? {
        let baseline: CodexDecodedBaseline? = self.withDatabase(default: nil) { database in
            guard let before = try? self.databaseStamp(database) else {
                self.requiresReadReopen = true
                return nil
            }
            let read = try? Self.inReadTransaction(database) {
                let read = try self.readDecodedCodexSnapshot(database, loadTokenSnapshots: loadTokenSnapshots)
                #if DEBUG
                try self.runCodexReadCheckpointForTesting()
                #endif
                return read
            }
            // data_version inside the read transaction can still describe its pinned snapshot.
            // Compare after COMMIT; never attach a newer version to the old decoded rows.
            guard let read, let after = try? self.databaseStamp(database), before == after else { return nil }
            return self.makeCodexBaseline(
                snapshot: read.snapshot,
                usageRows: read.rows,
                stamp: after,
                tokenSnapshotsLoaded: loadTokenSnapshots)
        }
        if baseline == nil {
            // Uncertain reads may be racing schema changes. Preserve the database and drain any
            // failed read transaction; a fresh open still owns normal integrity/recovery checks.
            self.recoverConnectionAfterFailure()
        }
        return baseline
    }

    func readDecodedCodexSnapshot(
        _ database: OpaquePointer,
        loadTokenSnapshots: Bool) throws -> (snapshot: CostUsageStoreSnapshot, rows: DecodedCodexUsageRows)
    {
        let recorder = self.scopedReadWorkRecorderForTesting
        let snapshot = try Self.readSnapshot(
            database,
            home: self.home,
            loadTokenSnapshots: loadTokenSnapshots,
            loadUsageRows: false,
            nativeOnly: true,
            recorder: recorder)
        let rows = try Self.readDecodedCodexUsageRows(
            database,
            home: self.home,
            recorder: recorder)
        return (snapshot, rows)
    }

    private func makeCodexBaseline(
        snapshot: CostUsageStoreSnapshot,
        usageRows: DecodedCodexUsageRows,
        stamp: DatabaseStamp,
        tokenSnapshotsLoaded: Bool) -> CodexDecodedBaseline
    {
        var unloadedTokenSnapshotPaths: Set<String> = []
        return CodexDecodedBaseline(
            decoded: Self.decodeCodexCache(
                from: snapshot,
                recorder: self.scopedReadWorkRecorderForTesting,
                tokenSnapshotsLoaded: tokenSnapshotsLoaded,
                unloadedTokenSnapshotPathRecorder: { unloadedTokenSnapshotPaths.insert($0) },
                decodedUsageRows: usageRows.rowsByPath),
            persistence: CodexPersistenceState(
                snapshot: snapshot,
                snapshotCounts: tokenSnapshotsLoaded ? nil :
                    Dictionary(uniqueKeysWithValues: snapshot.accumulators.map {
                        ($0.path, $0.eventCount)
                    }),
                rowCounts: usageRows.rowCounts),
            stamp: stamp,
            unloadedTokenSnapshotPaths: unloadedTokenSnapshotPaths,
            tokenSnapshotsLoaded: tokenSnapshotsLoaded)
    }

    func codexBaselineIsCurrent(_ baseline: CodexDecodedBaseline) -> Bool {
        self.currentDatabaseStamp() == baseline.stamp
    }

    /// Retention may prune history or change its window bounds.
    /// Only those own writes permit a fresh locked semantic comparison; external changes retry.
    func codexBaselineAfterRetention(_ baseline: CodexDecodedBaseline) -> CodexDecodedBaseline? {
        self.withDatabase(default: nil) { database in
            guard let current = self.currentDatabaseStamp() else { return nil }
            if current == baseline.stamp {
                return baseline
            }
            var original = baseline.stamp
            original.totalChanges = current.totalChanges
            guard original == current else { return nil }
            let read = try self.readDecodedCodexSnapshot(
                database,
                loadTokenSnapshots: baseline.tokenSnapshotsLoaded)
            return self.makeCodexBaseline(
                snapshot: read.snapshot,
                usageRows: read.rows,
                stamp: current,
                tokenSnapshotsLoaded: baseline.tokenSnapshotsLoaded)
        }
    }

    #if DEBUG
    func runCodexReadCheckpointForTesting() throws {
        if let checkpoint = CostUsageStoreTestHooks.current.codexBaselineReadCheckpoint,
           checkpoint.databaseURL == self.databaseURL
        {
            try checkpoint.checkpoint()
        }
    }

    var retainedCodexBaselineCountForTesting: Int {
        self.retainedCodexBaseline == nil ? 0 : 1
    }
    #endif
}
