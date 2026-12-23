import Foundation

extension CostUsageStore {
    struct DecodedCodexUsageRows {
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
        /// Sessions that the next save writes again in the current form.
        var outdatedPaths: Set<String> = []
        /// Sessions whose request ledger the next save moves out of their details.
        var embeddedLedgerPaths: Set<String> = []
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

    struct RetainedSaveAccumulator {
        var filesByPath: [String: CostUsageStoreFile]
        var decodedFiles: [String: CostUsageFileUsage]
        var snapshotCounts: [String: Int]
        var rowCounts: [String: Int]
        var unloadedPaths: Set<String>
        var mutatedFiles: Bool

        init(
            baseline: CodexDecodedBaseline,
            previousFilesByPath: [String: CostUsageStoreFile],
            removedPaths: [String])
        {
            self.filesByPath = previousFilesByPath
            self.decodedFiles = baseline.decoded.files
            self.snapshotCounts = baseline.persistence.snapshotCounts
            self.rowCounts = baseline.persistence.rowCounts
            self.unloadedPaths = baseline.unloadedTokenSnapshotPaths
            self.mutatedFiles = !removedPaths.isEmpty
            for path in removedPaths {
                self.filesByPath.removeValue(forKey: path)
                self.decodedFiles.removeValue(forKey: path)
                self.snapshotCounts.removeValue(forKey: path)
                self.rowCounts.removeValue(forKey: path)
                self.unloadedPaths.remove(path)
            }
        }

        mutating func record(_ update: PersistedFileUpdate, path: String) {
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
        var decodedUsage = input.usage
        decodedUsage.codexArchived = nil
        // Match the SQLite decoder's canonical fields.
        decodedUsage.codexPrioritySurchargeNanos = nil
        decodedUsage.codexStandardCostNanos = nil
        decodedUsage.codexPriorityCostNanos = nil
        decodedUsage.claudeRows = nil
        decodedUsage.days = Self.days(from: input.fileAggregates)
        decodedUsage.codexCostNanos = Self.authoritativeCosts(from: input.fileAggregates)
        decodedUsage.codexStandardTokens = Self.modeTokens(from: input.fileAggregates, priority: false)
        decodedUsage.codexPriorityTokens = Self.modeTokens(from: input.fileAggregates, priority: true)
        decodedUsage.codexTurnIDs = input.hasTurnIDs
            ? CostUsageScanner.codexTurnIDs(rows: input.sourceRows) ?? [] : nil
        decodedUsage.codexRows = input.hasRows ? restoredRows : nil
        decodedUsage.codexNextUsageRowIndex = input.hasExactUsageRowIndex
            ? input.file.scanState.nextUsageRowIndex : nil
        decodedUsage.codexTokenSnapshots = nil
        decodedUsage.codexTokenCheckpoints = nil
        decodedUsage.codexScanComplete = input.file.scanState.isComplete
        decodedUsage.codexBufferedSubagentLines = (input.usage.codexBufferedSubagentLines?.isEmpty == false)
            ? input.usage.codexBufferedSubagentLines : nil
        decodedUsage.codexBufferedUnresolvedForkLines = (input.usage.codexBufferedUnresolvedForkLines?.isEmpty == false)
            ? input.usage.codexBufferedUnresolvedForkLines : nil
        decodedUsage.codexReadRetryBufferPresence = nil
        if decodedUsage.codexRequestLedger != nil { decodedUsage.codexRequestLedger = .stored }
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
            unloadedTokenSnapshotPaths: compatible ? baseline.unloadedTokenSnapshotPaths : [])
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
