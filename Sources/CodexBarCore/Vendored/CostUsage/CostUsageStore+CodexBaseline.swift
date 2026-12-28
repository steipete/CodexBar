import Foundation

extension CostUsageStoreDayAggregate {
    var needsRowInspection: Bool {
        /// Authoritative costs are excluded from the three estimated token buckets. They
        /// already rule out source recovery, but missing mode evidence may need migration.
        func exceeds(_ total: Int64, _ standard: Int64, _ priority: Int64, _ fast: Int64) -> Bool {
            guard let sum = CheckedSum.integers([Int(standard), Int(priority), Int(fast)]) else { return true }
            return sum > total
        }
        return (self.standardTokens == 0 && self.priorityTokens == 0 && self.ultrafastTokens == 0 && self
            .requestCount > 0)
            || exceeds(self.inputTokens, self.standardInputTokens, self.priorityInputTokens, self.ultrafastInputTokens)
            || exceeds(
                self.cachedTokens,
                self.standardCachedTokens,
                self.priorityCachedTokens,
                self.ultrafastCachedTokens)
            || exceeds(
                self.outputTokens,
                self.standardOutputTokens,
                self.priorityOutputTokens,
                self.ultrafastOutputTokens)
    }
}

extension CostUsageStore {
    static func readDecodedCodexUsageRows(
        _ database: OpaquePointer,
        home: String,
        recorder: CostUsageStoreReadWorkRecorder?) throws -> DecodedCodexUsageRows
    {
        var decoded = DecodedCodexUsageRows()
        try self.forEachCodexSession(database, home: home, recorder: recorder) { session, rows in
            decoded.rowCounts[session.path] = session.storedRowCount
            if session.isOutdated { decoded.outdatedPaths.insert(session.path) }
            // The buffer grows for all sessions; each one keeps an exact copy.
            if !rows.isEmpty { decoded.rowsByPath[session.path] = rows.withUnsafeBufferPointer(Array.init) }
        }
        return decoded
    }

    struct CodexSessionRows {
        let path: String
        var storedRowCount = 0
        var isOutdated = false
    }

    /// Decodes usage rows as SQLite returns them, so raw payloads never accumulate alongside decoded rows.
    static func forEachCodexSession(
        _ database: OpaquePointer,
        home: String,
        recorder: CostUsageStoreReadWorkRecorder?,
        path: String? = nil,
        strings: CostUsageScanner.CodexUsageRow.Strings = .init(),
        visit: (_ session: CodexSessionRows, _ rows: [CostUsageScanner.CodexUsageRow]) -> Void) throws
    {
        let decoder = JSONDecoder()
        var strings = strings
        var decodeAttempts = 0
        defer { recorder?.recordUsageRowDecodes(count: decodeAttempts) }
        var rows: [CostUsageScanner.CodexUsageRow] = []
        var session: CodexSessionRows?
        try self.forEachUsageRow(
            database, path: path, home: home, recorder: recorder, nativeOnly: true)
        { path, _, payload in
            if session?.path != path {
                if let session { visit(session, rows) }
                rows.removeAll(keepingCapacity: true)
                session = CodexSessionRows(path: path)
            }
            session?.storedRowCount += 1
            decodeAttempts += 1
            if !CostUsageScanner.CodexUsageRow.isPacked(payload) { session?.isOutdated = true }
            if let row = try? CostUsageScanner.CodexUsageRow(payload: payload, decoder: decoder, strings: &strings) {
                rows.append(row)
            }
        }
        if let session { visit(session, rows) }
    }

    struct DecodedCodexUsageRows {
        var unindexedPaths: Set<String> = []
        var rowsByPath: [String: [CostUsageScanner.CodexUsageRow]] = [:]
        var rowCounts: [String: Int] = [:]
        var outdatedPaths: Set<String> = []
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
        var dayAggregates: [CostUsageStoreDayAggregate]
        var snapshotCounts: [String: Int]
        var rowCounts: [String: Int]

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
        /// Sessions that the next save writes again in the current form.
        var outdatedPaths: Set<String> = []
        /// Sessions whose request ledger the next save moves out of their details.
        var embeddedLedgerPaths: Set<String> = []
        var hydratedRows: [String: [CostUsageScanner.CodexUsageRow]] = [:]
        var hydratedTokenSnapshots: [String: [CostUsageCodexTokenSnapshot]] = [:]

        mutating func apply(_ update: PersistedFileUpdate, path: String) {
            self.decoded.files[path] = update.decodedUsage
            self.persistence.snapshotCounts[path] = update.snapshotCount
            self.persistence.rowCounts[path] = update.rowCount
            if update.hasTokenSnapshots {
                self.unloadedTokenSnapshotPaths.insert(path)
            } else {
                self.unloadedTokenSnapshotPaths.remove(path)
            }
        }

        mutating func finishSave(
            cache: CostUsageCache,
            files: [String: CostUsageStoreFile],
            dayAggregates: [CostUsageStoreDayAggregate],
            metadata: CostUsageStoreMetadata,
            stamp: DatabaseStamp)
        {
            let decodedFiles = self.decoded.files
            self.decoded = cache
            self.decoded.files = decodedFiles
            self.decoded.days = CostUsageStore.days(from: dayAggregates)
            self.decoded.timeZoneIdentifier = metadata.timeZoneIdentifier
            self.decoded.codexScanCatchUpPending = metadata.catchUpPending
            self.persistence.files = files.values.sorted { $0.path < $1.path }
            self.persistence.dayAggregates = dayAggregates
            self.persistence.metadata = metadata
            self.outdatedPaths = []
            self.embeddedLedgerPaths = []
            self.hydratedRows = [:]
            self.hydratedTokenSnapshots = [:]
            self.stamp = stamp
        }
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

    static func makePersistedFileUpdate(
        file: CostUsageStoreFile,
        usage: CostUsageFileUsage,
        aggregates: [CostUsageStoreDayAggregate],
        snapshotCount: Int,
        hasTokenSnapshots: Bool) -> PersistedFileUpdate
    {
        var strippedFile = file
        strippedFile.scanState.resumePayload = nil
        strippedFile.scanState.detailsPayload = nil
        var decodedUsage = usage
        decodedUsage.codexArchived = usage.isRetainedCodexHistory ? true : nil
        // Match the SQLite decoder's canonical fields.
        decodedUsage.codexPrioritySurchargeNanos = nil
        decodedUsage.codexStandardCostNanos = nil
        decodedUsage.codexPriorityCostNanos = nil
        decodedUsage.claudeRows = nil
        decodedUsage.days = Self.days(from: aggregates)
        decodedUsage.codexCostNanos = Self.authoritativeCosts(from: aggregates)
        decodedUsage.codexStandardTokens = Self.modeTokens(from: aggregates, priority: false)
        decodedUsage.codexPriorityTokens = Self.modeTokens(from: aggregates, priority: true)
        decodedUsage.codexTurnIDs = usage.codexTurnIDs != nil ? [] : nil
        if let rows = usage.codexRequests?.requiredRows {
            decodedUsage.codexRequests = rows.isEmpty
                ? .loaded(Self.aggregateRows(from: aggregates)) : .stored(aggregates, count: rows.count)
        }
        decodedUsage.codexTokenSnapshots = nil
        decodedUsage.codexTokenCheckpoints = nil
        decodedUsage.codexScanComplete = file.scanState.isComplete
        decodedUsage.codexBufferedSubagentLines = (usage.codexBufferedSubagentLines?.isEmpty == false)
            ? usage.codexBufferedSubagentLines : nil
        decodedUsage.codexBufferedUnresolvedForkLines = (usage.codexBufferedUnresolvedForkLines?.isEmpty == false)
            ? usage.codexBufferedUnresolvedForkLines : nil
        decodedUsage.codexReadRetryBufferPresence = nil
        if decodedUsage.codexRequestLedger != nil { decodedUsage.codexRequestLedger = .stored }
        return PersistedFileUpdate(
            file: strippedFile,
            decodedUsage: decodedUsage,
            snapshotCount: snapshotCount,
            rowCount: usage.codexRequests?.requiredRows.count ?? 0,
            hasTokenSnapshots: hasTokenSnapshots)
    }

    /// Only changed metadata or a migration can require a rewrite of a still-deferred session.
    func prepareStoredRows(cache: inout CostUsageCache, baseline: inout CodexDecodedBaseline, canReuse: Bool) -> Bool {
        self.withDatabase(default: false) { database in
            for (path, var usage) in cache.files where usage.storedAggregates != nil {
                guard var old = baseline.decoded.files[path], old.codexRequests == usage.codexRequests else {
                    return false
                }
                old.codexArchived = usage.codexArchived
                if canReuse, old == usage, !baseline.outdatedPaths.contains(path),
                   !baseline.embeddedLedgerPaths.contains(path) { continue }
                try Self.forEachCodexSession(
                    database, home: self.home, recorder: self.scopedReadWorkRecorderForTesting, path: path)
                { _, rows in
                    usage.loadRequests(rows)
                    baseline.hydratedRows[path] = rows
                }
                guard usage.storedAggregates == nil else { return false }
                cache.files[path] = usage
            }
            return true
        }
    }

    func loadRowsBeforeEviction(
        _ database: OpaquePointer,
        cache: inout CostUsageCache,
        files: [String: CostUsageStoreFile],
        window: (sinceKey: String, untilKey: String),
        committedStamp: DatabaseStamp?) throws
    {
        // Eviction can require a previous report from the complete, pre-prune cache.
        guard let committedStamp,
              self.currentDatabaseStamp() == committedStamp,
              cache.files.values.contains(where: { $0.storedAggregates != nil }),
              files.values.contains(where: { file in
                  guard let start = file.coverageSinceDay, let end = file.coverageUntilDay else { return true }
                  return end < window.sinceKey || start > window.untilKey
              }) else { return }
        var complete = cache
        try Self.forEachCodexSession(database, home: self.home, recorder: self.scopedReadWorkRecorderForTesting)
            { session, rows in
                complete.files[session.path]?.loadRequests(rows)
            }
        if self.currentDatabaseStamp() == committedStamp { cache = complete }
    }

    func persistDayAggregates(
        cache: CostUsageCache,
        baseline: CodexDecodedBaseline,
        previous: CodexPersistenceState,
        hasOpenCodeLocalHistory: Bool) -> [CostUsageStoreDayAggregate]?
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
            return ok ? after : nil
        }
        let ok = self.withDatabase(default: false) { database in
            try Self.updateDayAggregates(
                database,
                previous: previous.dayAggregates,
                current: after,
                home: self.home)
            return true
        }
        return ok ? after : nil
    }

    func persistSaveSingletons(
        metadata: CostUsageStoreMetadata,
        cache: CostUsageCache,
        baseline: CodexDecodedBaseline,
        skipUnchanged: Bool)
    {
        _ = self.setMetadata(metadata)
        // Triggers may have changed these rows since the baseline was read.
        if !skipUnchanged || cache.codexSessionDiscovery == nil
            || cache.codexSessionDiscovery != baseline.decoded.codexSessionDiscovery
        {
            _ = self.setDiscoveryState(Self.discoveryState(cache.codexSessionDiscovery))
        }
        if !skipUnchanged || cache.codexActiveLookbackState == nil
            || cache.codexActiveLookbackState != baseline.decoded.codexActiveLookbackState
        {
            _ = self.setLookbackState(Self.lookbackState(cache.codexActiveLookbackState))
        }
    }

    func changedCodexSaveCanRetainBaseline() -> Bool {
        // The native schema has no triggers. Custom triggers can change other cached tables
        // during an otherwise successful write, so those stores need a fresh decoded read.
        self.withDatabase(default: false) { database in
            try Self.scalarInt(database, """
            SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'trigger')
                OR EXISTS(SELECT 1 FROM sqlite_temp_master WHERE type = 'trigger')
            """) == 0
        }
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
            unloadedTokenSnapshotPaths: compatible ? baseline.unloadedTokenSnapshotPaths : [],
            rowMigrationPaths: compatible ? baseline.outdatedPaths : [])
    }

    func releaseCodexBaseline(_ receipt: CodexBaselineReceipt) {
        self.releaseCodexBaseline(id: receipt.id)
    }

    func releaseIdleCodexScan() {
        self.retainedCodexRead = nil
        guard self.retainedCodexBaseline == nil else { return }
        self.retainedCodexScan = nil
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
                let read = try self.readDecodedCodexSnapshot(
                    database, loadTokenSnapshots: loadTokenSnapshots, deferRows: !loadTokenSnapshots)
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
        loadTokenSnapshots: Bool,
        deferRows: Bool = false) throws -> (snapshot: CostUsageStoreSnapshot, rows: DecodedCodexUsageRows)
    {
        let recorder = self.scopedReadWorkRecorderForTesting
        let snapshot = try Self.readSnapshot(
            database,
            home: self.home,
            loadTokenSnapshots: loadTokenSnapshots,
            loadUsageRows: false,
            nativeOnly: true,
            recorder: recorder)
        let rows = try deferRows
            ? Self.codexRowInventory(database, home: self.home)
            : Self.readDecodedCodexUsageRows(database, home: self.home, recorder: recorder)
        return (snapshot, rows)
    }

    private func makeCodexBaseline(
        snapshot: CostUsageStoreSnapshot,
        usageRows: DecodedCodexUsageRows,
        stamp: DatabaseStamp,
        tokenSnapshotsLoaded: Bool) -> CodexDecodedBaseline
    {
        var unloadedTokenSnapshotPaths: Set<String> = []
        var outdatedPaths = usageRows.outdatedPaths
        var embeddedLedgerPaths: Set<String> = []
        return CodexDecodedBaseline(
            decoded: Self.decodeCodexCache(
                from: snapshot,
                recorder: self.scopedReadWorkRecorderForTesting,
                tokenSnapshotsLoaded: tokenSnapshotsLoaded,
                unloadedTokenSnapshotPathRecorder: { unloadedTokenSnapshotPaths.insert($0) },
                outdatedPathRecorder: { outdatedPaths.insert($0) },
                embeddedLedgerPathRecorder: { embeddedLedgerPaths.insert($0) },
                storedRows: tokenSnapshotsLoaded ? nil : usageRows,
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
            tokenSnapshotsLoaded: tokenSnapshotsLoaded,
            outdatedPaths: outdatedPaths,
            embeddedLedgerPaths: embeddedLedgerPaths)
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
                loadTokenSnapshots: baseline.tokenSnapshotsLoaded,
                deferRows: !baseline.tokenSnapshotsLoaded)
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
