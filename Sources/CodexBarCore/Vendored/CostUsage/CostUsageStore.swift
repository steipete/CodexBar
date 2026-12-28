import Dispatch
import Foundation

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

package enum CostUsageStoreExecutorTestControl {
    package static let suppressCurrentContextArgument = "--cost-store-suppress-current-context-for-testing"
    package static let suppressCurrentContextAnswer = CommandLine.arguments.contains(
        Self.suppressCurrentContextArgument)
}

/// Single-writer persistence for Codex cost scanning. The actor owns the only writable
/// connection; Phase 2 can keep its existing scan-queue serialization while independent
/// app and CLI readers use WAL snapshots through separate read-only connections.
actor CostUsageStore {
    private final class StoreSerialExecutor: SerialExecutor, @unchecked Sendable {
        private let queue: DispatchQueue
        private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
        private static let registryLock = NSLock()
        private nonisolated(unsafe) static var registry: [String: WeakExecutor] = [:]

        private struct WeakExecutor {
            weak var value: StoreSerialExecutor?
        }

        static func shared(for databaseURL: URL) -> StoreSerialExecutor {
            var location = databaseURL
            var visited: Set<String> = []
            while true {
                let directory = location.deletingLastPathComponent()
                // Resolve existing parents and follow file links even when their target is missing.
                // Open retries directory creation and reports errors through the normal store path.
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                location = directory.resolvingSymlinksInPath().standardizedFileURL
                    .appendingPathComponent(location.lastPathComponent)
                guard visited.insert(location.path).inserted,
                      let target = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path)
                else { break }
                location = URL(fileURLWithPath: target, relativeTo: location.deletingLastPathComponent())
            }
            let caseSensitive = try? location.deletingLastPathComponent()
                .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
            let key = caseSensitive == false
                ? location.path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                : location.path
            return Self.registryLock.withLock {
                if let executor = Self.registry[key]?.value { return executor }
                Self.registry = Self.registry.filter { $0.value.value != nil }
                let suffix = String(UInt(bitPattern: key.hashValue), radix: 16).suffix(8)
                let executor = StoreSerialExecutor(label: "com.steipete.codexbar.cost-usage-store.\(suffix)")
                Self.registry[key] = WeakExecutor(value: executor)
                return executor
            }
        }

        init(label: String) {
            self.queue = DispatchQueue(label: label, qos: .utility)
            self.queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
        }

        func enqueue(_ job: consuming ExecutorJob) {
            let unownedJob = UnownedJob(job)
            self.queue.async { [self] in
                unownedJob.runSynchronously(on: self.asUnownedSerialExecutor())
            }
        }

        func checkIsolated() {
            dispatchPrecondition(condition: .onQueue(self.queue))
        }

        /// macOS 26+ runtimes ask this before `checkIsolated()`; the queue-specific token
        /// sees through `DispatchQueue.sync` accurately.
        @available(macOS 26.0, *)
        func isIsolatingCurrentContext() -> Bool? {
            guard !CostUsageStoreExecutorTestControl.suppressCurrentContextAnswer else { return nil }
            return DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self)
        }

        func sync<T>(_ operation: () throws -> T) rethrows -> T {
            #if DEBUG
            let hooks = CostUsageStoreTestHooks.current
            return try self.queue.sync {
                try CostUsageStoreTestHooks.$current.withValue(hooks, operation: operation)
            }
            #else
            return try self.queue.sync(execute: operation)
            #endif
        }
    }

    private final class SQLiteConnection: @unchecked Sendable {
        private(set) var handle: OpaquePointer?
        let identity: DatabaseIdentity?
        let generation = UUID()

        init(handle: OpaquePointer, identity: DatabaseIdentity?) {
            self.handle = handle
            self.identity = identity
        }

        func close() {
            guard let handle else { return }
            sqlite3_close_v2(handle)
            self.handle = nil
        }

        deinit {
            self.close()
        }
    }

    static let log = CodexBarLog.logger(LogCategories.tokenCost)
    static let databaseFilename = CostUsageStoreLocation.filename
    static let baseSchemaVersion = 5
    static let schemaVersion = CostUsageStore.combinedSchemaVersion(
        base: CostUsageStore.baseSchemaVersion,
        parserHash: CodexParserHash.value)
    static let cacheGeneration = "sqlite:\(CostUsageStore.schemaVersion)"
    static let compatiblePredecessorParserHashes: Set<String> = [
        "b29c97211aca8d49",
        "249e94195990b546",
        "95029708477b4aab",
        "5e4a7bdf052638ae",
        "dfe84ab5a7150ece", // Replay rounded vendor charges and older hourly history.
        "af2d40d27487f437", // Verify long runs and reordered charges in retained reports.
        "a6e039c17642a340", // Recheck grouped charges and days with newly unpriced requests.
        "1fad2ab4b93e4045", // Earlier adoption could miss tokens already in the ledger.
        "44e91865a734cc24",
        "9f227640dd9e5692",
        "51c1ffae8e10465f",
        "f73e4ddd891a7e1f", // More stable subtotal sums and comparisons can reuse existing rows and reports.
        "000d57e92ab78515", // Loads stored requests only when a scan needs them; the ledger stays the same.
        "1365854c5b67ffb9", // Reports keep exact request times only for quota weeks; the ledger stays the same.
        "3c556c3058ee3a4d", // Reads the same rows with fewer copies.
        "51b6e86bcd8ce341", // 0.88.3: deleted sessions leave in one scan; stored rows stay the same.
        "3feb38a3e8e73de7", // Adding up one session at a time leaves the ledger unchanged.
        "8ddc35063ca79d1d", // Archives join the plain sessions; rows read before stay the same.
        "c79d9650918af0b8", // Remembers what the last scan read; its rows are unchanged.
        "9555b053616a03da", // Same prices, one lookup for each request.
        "e7d635ac726c3ccd", // Compares model names faster; reports are unchanged.
        "50aa29fde120323d", // Asking for a changed price list leaves the ledger unchanged.
        "1b9ccaf22ce7f6e0", // Request ledgers move out of the file details with the next save.
        "687a4700cf3ac68f", // Resolving prices and folders once leaves the ledger unchanged.
        "8a193b3aa39bac52", // Leaving empty sessions out of the queue changes when a scan ends, not its rows.
        "8f0b529415c14241", // Sessions linked from other disks are named after the folder that lists them.
        "c691a29608ce5462", // Sharing the price lookup memo leaves the ledger unchanged.
        "43b2792388791835", // Rows and identities written as JSON are read as before and packed by the next save.
        "8731babb9b71b705", // Compact identities are derived from the stored full text on read.
        "2fc46f9d7e550265", // 0.88.1: packing Claude rows leaves the Codex ledger unchanged.
        "d5968757e14c0c1c", // Reading new sessions first keeps existing requests, queues and reports.
        "793ac719ff9f42b9", // Sharing the decoded price catalog leaves the ledger unchanged.
        "0b6b97f655230b83", // Report projection changes leave persisted requests and checkpoints intact.
        "7457803cf546683f", // Shared scanner accounting preserves native rows and retained reports.
        "119fd7ab8773d0c9", // The main branch before ledger relocation used the same parsed rows.
        "f3b3b3fcfc6a655f", // The original migration build differs only in scanner comments.
        "fdcd97c9a8fb5f9d", // Migrated file identities and pricing paths preserve parsed rows and reports.
        "75836f2d20628d25", // Missing-parent coverage preserves revision 16 native rows and retained reports.
        "e64dded73fdd3d8f", // 0.87.0: proxy routing preserves parser output and retained report totals.
        "08c0f6e34497a122", // Retain native history while revision 16 reparses bare usage.
        "822b2792490a7205", // Missing-source scheduling preserves current rows and checkpoints.
        "8d78f6fd21825c2c", // Native Codex rows survive the xAI-only pricing change.
        "11344871927afaa0", // Retain native rows and checkpoints from the pre-merge Cursor pricing head.
        "4248b8b3f0f14d2d", // Protected-folder grouping leaves native token rows and checkpoints unchanged.
        "0c3e9fb1ee09ae07", // Cache savings and provider dedupe preserve native rows and checkpoints.
        "cdd260221e806a7a", // Main before cache savings; native rows and checkpoints are unchanged.
        "ec1741e7e7d7a118", // Released in 0.85.0; native rows and checkpoints remain compatible.
        "697b988ae1344634", // The merged main changes preserve the Cursor pricing branch's native rows.
        "0e253ad335df6daa", // Preserve released rows and checkpoints while native tier evidence is reparsed.
        "51f8655d53d65b3d", // Current main before Terra and Luna Fast repricing.
        "ad011f05e9ab733a", // 0.84.0 rows and checkpoints survive Terra and Luna Fast repricing.
        "2dc85fe95af0aa95", // Preserve project-accumulation caches when combined with linked-root discovery.
        "5454415c8ea2ce7b", // Linked-root discovery preserves native rows, checkpoints, and report totals.
        "6b42e42bafad1922", // In-place project accumulation preserves native rows, checkpoints, and report totals.
        "f98b2d0afc00443c", // Identified pricing export preserves revision-14 rows and corrected report totals.
        "0ef5e15cc00e8e25", // Revision 14 refreshes resumed tiers without changing stored token rows.
        "5a57546c60494379", // Home-scoped main before archived-row retention; rows and checkpoints are unchanged.
        "e5909f60274b2c47", // Home scoping preserves the released rows and scan checkpoints.
        "4e1358d00a4a47b5", // Optional source ownership preserves existing native Codex rows and checkpoints.
        "54a95e8fe7bd6ee9", // Validating inspection checkpoints leaves persisted rows and scan progress unchanged.
        "455876ace937d42a", // Selected-session detail reads leave current-main native rows and checkpoints unchanged.
        "4feea9e203d85529", // Replacing eager inspection with bounded reads preserves saved rows and checkpoints.
        "d9542d1ef3ce1875", // Claude-only Mythos prices leave native Codex rows, checkpoints, and reports unchanged.
        "a47b70abaf8ad86c", // Immutable trace-database reads leave native rows, checkpoints, and reports unchanged.
        "3f88178bf03ad704", // Exact byte-marker searches preserve native rows, checkpoints, and reports.
        "fc698834d6329beb", // Opt-in request observation defaults to nil; saved rows and cursors are unchanged.
        "f406dae284de4a55", // Revision 13 reparses rows to record the session creator account for Auto-review.
        "379b799bb4b91683", // Current main before tool inspection; stored rows and checkpoints are unchanged.
        "7ce21041b7a36242", // Prior tool inspection stores survive upstream process cleanup.
        "0d8f9504f8e63d0f", // On-demand tool inspection leaves current-main rows and checkpoints unchanged.
        "c0f8e9be04d824c2", // Revision 11 billing survives stricter completion timing validation.
        "89c0662767e633ea", // Current main row-string sharing survives bounded timing backfill.
        "e1088fb29c221187", // Revision 11 timing survives value-preserving row-string sharing.
        "7ff985e81e281a11", // Current main accounting survives bounded timing backfill.
        "865cef15206ea5c0", // Revision 10 timing survives upstream accounting correction.
        "d35c9fb00bee059b", // Revision 9 timing survives upstream accounting correction.
        "99d920977063318a", // Preserve the saved-pricing migration before revision 9 reparses mirrors.
        "ed735dc27ffa70d9", // 0.72.0 rows and checkpoints are kept; revision 9 reparses duplicate ledger mirrors.
        "029fe80aa98f27e8", // Revision 7 caches retain history during bounded JSON-fallback reparsing.
        "c61aebb9cf043a72", // Revision 6 ledger caches reparse through the shared ownership router.
        "4a4c4ef34ce6f037", // Request-ledger accounting uses bounded native parser-revision migration.
        "04a6361469a4ff77", // Settled orphan scheduling preserves rows, replay buffers, and checkpoints.
        "98de5f52231e524e", // 0.68.0 rows and checkpoints survive sparse priority-day reconciliation.
        "9972dad7f7aeff21", // Direct-fork baseline corrections use bounded parser-revision migration.
        "4dd9e5769818370a", // Linux Priority trace support preserves native rows and checkpoints.
        "03e43d1217789d16", // Fork baseline corrections use bounded native parser-revision migration.
        "50813ce2a3edfdc7", // 0.63.0 native history is unchanged by Claude-only numeric guards.
        "865a444e01b818f1", // 0.62.0 history survives bounded parser-revision migration.
        "6a4df886696f4ab5", // Temporal reports preserve native rows and scan checkpoints.
        "6d48baf0ed980828", // Source-backed row recovery preserves native history and scan checkpoints.
        "c2ac37e84074d2b2", // Native rows are unchanged by Claude completion metadata.
        "710f475c3d1cfb61", // 0.60.4 native rows and checkpoints are unchanged by Claude pricing corrections.
        "aa57b010b3c0bee4", // Provider-aware pricing preserves native rows and scan checkpoints.
        "aef0df6c73f8052c", // 0.60.1 rows and checkpoints survive routine rescan repairs.
        "4969a789db679c93", // 0.58.0 native rows, checkpoints, and reports survive queue reordering.
        "c4fa7db2cf54bc41", // Parser revisions reparse older native files while preserving stored rows and checkpoints.
        "ca4bc3875600536f", // Reserve pricing stores retain compatible rows and checkpoints.
        "7f00691fa96c78d1", // Current-main row and checkpoint formats remain compatible.
        "9ca89383b9957b07", // Warm refresh cursor retention preserves native rows, checkpoints, and reports.
        "9547dc9d7b7675f6", // Report lookup memos preserve native usage rows and checkpoints.
        "ba2eca901de4c53d", // Shared report accumulation preserves native usage rows and checkpoints.
        "2590d36e1cc4a2ea", // Lazy token history reads preserve persisted rows and scan checkpoints.
        "edd0a6ad56c0e4e7", // Astra pricing changes report costs without changing native rows or scan checkpoints.
        "f043ae98075c8e4d", // Retained scan-range scheduling preserves native rows, checkpoints, and reports.
        "e3fca1e6d81137d6", // Empty-fragment retention preserves native rows, checkpoints, and retained reports.
        "e0b0319de43e22d7", // LF-span scanning preserves exact bytes, persisted checkpoints, rows, and reports.
        "7e293e8fc9e25700", // Optional priority validation metadata preserves native usage rows.
        "494eee446bb2e5f9", // Removing unused Claude parser days leaves native Codex semantics unchanged.
        "6366caa15c925349", // Claude invocation pricing memos leave native Codex parsing and pricing unchanged.
        "4a593b5d59c7bcf3", // Scan receipt wiring preserves parsing and persisted rows.
        "b77d4ec72e14ea63", // Timestamp and append validation optimization preserves native rows and checkpoints.
        "7b1b44d62a411215", // Test-only trace isolation leaves production parsing and stored history unchanged.
        "d9a91f31d0addc15", // Drain abandoned discovery without changing parsed rows or stored history.
        "f8577be489f4c13d", // Claude-only pricing aliases leave native Codex rows, cursors, and reports unchanged.
        "21f10143afe00c55", // Read-view retry presence leaves parsed rows and persisted scanner state unchanged.
        "55f640e6bb0ccba4", // Cursor's optional coverage field leaves native rows and retained reports unchanged.
        "c6c46a376ba16304", // 0.55.1 scheduler transition; rows and scoped retained reports are unchanged.
        "dd19ffa2dcfa8d47", // Current main before report-window scoping; persisted rows unchanged.
        "8050a4faf4fddb96", // PR base before retained-report persistence; parsed rows unchanged.
        "cfd84d13ad7d4cfa", // 0.55.x scan scheduling and progress bookkeeping; persisted rows unchanged.
        "98da5914d2f6a9cd", // Pushed PR producer before retry signaling; persisted rows unchanged.
        "43609cc56f76a003", // 0.49.3 request-tier pricing; persisted row shape unchanged.
        "b975eb705f905b9a", // 0.49.0-0.49.2 SQLite producer with compatible rows.
        "47144baa8daccf52", // This branch changes only scan scheduling, discovery, and persistence bookkeeping.
        "2d17f4981b78d07f", // Persisted priority-turn cursor; parser and persisted row shape unchanged.
        "3c984b655688593f", // 0.54.x row-ownership evidence fix; parser and persisted row shape unchanged.
        "5f8507161b23757c", // 0.54.2 tokscale parity + priority evidence; persisted row shape unchanged.
    ]
    /// Keep corrected report totals; earlier predecessors still need Fast repricing.
    static let incompatibleRetainedReportPredecessorParserHashes = CostUsageStore.compatiblePredecessorParserHashes
        .subtracting([
            "b29c97211aca8d49",
            "249e94195990b546",
            "95029708477b4aab",
            "5e4a7bdf052638ae",
            "dfe84ab5a7150ece",
            "af2d40d27487f437",
            "a6e039c17642a340",
            "1fad2ab4b93e4045",
            "44e91865a734cc24",
            "9f227640dd9e5692",
            "51c1ffae8e10465f",
            "f73e4ddd891a7e1f",
            "000d57e92ab78515",
            "1365854c5b67ffb9",
            "3c556c3058ee3a4d",
            "51b6e86bcd8ce341",
            "3feb38a3e8e73de7",
            "8ddc35063ca79d1d",
            "c79d9650918af0b8",
            "9555b053616a03da",
            "e7d635ac726c3ccd",
            "50aa29fde120323d",
            "1b9ccaf22ce7f6e0",
            "687a4700cf3ac68f",
            "8a193b3aa39bac52",
            "26e8ae5433c93adc",
            "8f0b529415c14241",
            "c691a29608ce5462",
            "43b2792388791835",
            "8731babb9b71b705",
            "2fc46f9d7e550265",
            "d5968757e14c0c1c",
            "793ac719ff9f42b9",
            "0b6b97f655230b83",
            "7457803cf546683f",
            "119fd7ab8773d0c9",
            "f3b3b3fcfc6a655f",
            "fdcd97c9a8fb5f9d",
            "75836f2d20628d25",
            "e64dded73fdd3d8f",
            "822b2792490a7205",
            "8d78f6fd21825c2c",
        ])

    /// Connections to one canonical database share a serial queue, preserving the single-writer
    /// contract without letting a busy database stall independent account stores.
    private nonisolated let executor: StoreSerialExecutor
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        self.executor.asUnownedSerialExecutor()
    }

    #if DEBUG
    nonisolated var executorForTesting: AnyObject {
        self.executor
    }
    #endif

    private let location: CostUsageStoreLocation
    nonisolated let databaseURL: URL
    nonisolated let home: String
    private let expectedSchemaVersion: Int32
    private let expectedParserHash: String
    private let busyTimeoutMilliseconds: Int32
    private var connection: SQLiteConnection?
    var requiresReadReopen = false
    private var failureGeneration = UUID()
    var retainedCodexBaseline: RetainedCodexBaseline?
    var retainedCodexRead: RetainedCodexRead?
    var retainedCodexScan: CodexDecodedBaseline?
    var keptCodexHistories: [KeptCodexHistory] = []
    #if DEBUG
    var codexBaselineReleaseObserverForTesting: (@Sendable () -> Void)?
    #endif
    private(set) var rebuildCount = 0
    /// While a save cycle's enclosing transaction is open, nested `withDatabase` calls join
    /// it instead of opening their own connection scope, and the first failure aborts the
    /// remainder of the cycle so the outer transaction rolls back as a unit.
    private var activeTransactionDatabase: OpaquePointer?
    private var activeTransactionError: Error?

    init(
        cacheRoot: URL? = nil,
        home: String = CodexHomeCostStoreScope.key(),
        schemaVersion: Int32 = CostUsageStore.schemaVersion,
        parserHash: String = CodexParserHash.value,
        busyTimeoutMilliseconds: Int32 = 5000)
    {
        self.init(
            location: CostUsageStoreLocation(cacheRoot: cacheRoot),
            home: home,
            schemaVersion: schemaVersion,
            parserHash: parserHash,
            busyTimeoutMilliseconds: busyTimeoutMilliseconds)
    }

    init(
        location: CostUsageStoreLocation,
        home: String,
        schemaVersion: Int32 = CostUsageStore.schemaVersion,
        parserHash: String = CodexParserHash.value,
        busyTimeoutMilliseconds: Int32 = 5000)
    {
        self.location = location
        self.databaseURL = location.databaseURL
        self.home = home
        self.executor = StoreSerialExecutor.shared(for: self.databaseURL)
        self.expectedSchemaVersion = schemaVersion
        self.expectedParserHash = parserHash
        self.busyTimeoutMilliseconds = busyTimeoutMilliseconds
    }

    static func databaseURL(cacheRoot: URL?) -> URL {
        CostUsageStoreLocation(cacheRoot: cacheRoot).databaseURL
    }

    static func combinedSchemaVersion(base: Int, parserHash: String) -> Int32 {
        var hash: UInt32 = 2_166_136_261
        for byte in parserHash.utf8 {
            hash ^= UInt32(byte)
            hash &*= 16_777_619
        }
        let combined = (UInt32(truncatingIfNeeded: base) & 0x7F) << 24 | (hash & 0x00FF_FFFF)
        return Int32(combined)
    }
}

extension CostUsageStore {
    /// The database queue establishes isolation; runtime checks are unreliable for SDK-14 binaries on macOS 15.
    private nonisolated func syncWithStoreIsolation<T: Sendable>(
        _ operation: (isolated CostUsageStore) throws -> T) rethrows -> T
    {
        try self.executor.sync {
            self.executor.checkIsolated()
            typealias Isolated = (isolated CostUsageStore) throws -> T
            typealias Unisolated = (CostUsageStore) throws -> T
            return try withoutActuallyEscaping(operation) { (operation: @escaping Isolated) throws -> T in
                try unsafeBitCast(operation, to: Unisolated.self)(self)
            }
        }
    }

    nonisolated func syncLoadCodexScan(calendar: Calendar) -> CostUsageStoreLoad {
        self.syncWithStoreIsolation { $0.loadCodexScan(calendar: calendar) }
    }

    nonisolated func syncReleaseCodexBaseline(_ receipt: CodexBaselineReceipt) {
        self.syncWithStoreIsolation { $0.releaseCodexBaseline(receipt) }
    }

    nonisolated func syncReleaseIdleCodexScan() {
        self.syncWithStoreIsolation { $0.releaseIdleCodexScan() }
    }

    nonisolated func syncLoadCodexCache(
        calendar: Calendar,
        loadTokenSnapshots: Bool = true) -> CostUsageCache
    {
        self.syncWithStoreIsolation { store in
            store.loadCodexCache(calendar: calendar, loadTokenSnapshots: loadTokenSnapshots)
        }
    }

    nonisolated func syncLoadCodexTokenSnapshotsIfAvailable(
        paths: Set<String>,
        receipt: CodexBaselineReceipt) -> [String: [CostUsageCodexTokenSnapshot]]?
    {
        self.syncWithStoreIsolation { store in
            guard let stamp = store.codexBaselineStamp(for: receipt),
                  store.currentDatabaseStamp() == stamp,
                  let database = store.connection?.handle
            else { return nil }
            do {
                // Reuse the loaded connection: reopening could rebuild a concurrent replacement.
                let persisted = try Self.inReadTransaction(database) {
                    var snapshots: [String: [CostUsageStoreTokenSnapshot]] = [:]
                    for path in paths.sorted() {
                        #if DEBUG
                        if CostUsageStoreTestHooks.current
                            .codexTokenSnapshotReadFailure?(store.databaseURL, path) == true
                        {
                            throw StoreError.sqlite(SQLITE_IOERR)
                        }
                        #endif
                        snapshots[path] = try Self.readTokenSnapshots(
                            database, path: path, home: store.home, recorder: store.scopedReadWorkRecorderForTesting)
                        #if DEBUG
                        if let checkpoint = CostUsageStoreTestHooks.current.codexTokenHydrationCheckpoint,
                           checkpoint.databaseURL == store.databaseURL
                        {
                            try checkpoint.checkpoint()
                        }
                        #endif
                    }
                    return snapshots
                }
                let snapshots = persisted.mapValues { $0.map(Self.tokenSnapshot) }
                // A read transaction pins data_version; validate again only after COMMIT.
                guard store.currentDatabaseStamp() == stamp else { return nil }
                for (path, rows) in snapshots {
                    store.retainedCodexBaseline?.baseline.hydratedTokenSnapshots[path] = rows
                }
                return snapshots
            } catch {
                store.recoverConnectionAfterFailure()
                return nil
            }
        }
    }

    nonisolated func syncLoadCodexRows(
        paths: Set<String>, receipt: CodexBaselineReceipt) -> [String: [CostUsageScanner.CodexUsageRow]]?
    {
        self.syncWithStoreIsolation { store in
            guard let stamp = store.codexBaselineStamp(for: receipt),
                  store.currentDatabaseStamp() == stamp, let db = store.connection?.handle else { return nil }
            do {
                let result = try Self.inReadTransaction(db) {
                    var result: [String: [CostUsageScanner.CodexUsageRow]] = [:]
                    let strings = CostUsageScanner.CodexUsageRow.Strings()
                    for path in paths {
                        if let rows = store.retainedCodexBaseline?.baseline.hydratedRows[path] {
                            result[path] = rows
                            continue
                        }
                        try Self.forEachCodexSession(
                            db,
                            home: store.home,
                            recorder: store.scopedReadWorkRecorderForTesting,
                            path: path,
                            strings: strings)
                        { session, rows in
                            result[path] = rows
                            if session.isOutdated { store.retainedCodexBaseline?.baseline.outdatedPaths.insert(path) }
                        }
                    }
                    return result
                }
                guard store.currentDatabaseStamp() == stamp, result.count == paths.count else { return nil }
                store.retainedCodexBaseline?.baseline.hydratedRows.merge(result) { old, _ in old }
                return result
            } catch {
                store.recoverConnectionAfterFailure()
                return nil
            }
        }
    }

    /// The stored request ledgers of `paths`, or nil if the store has changed since `receipt`.
    nonisolated func syncLoadCodexRequestLedgers(
        paths: Set<String>,
        receipt: CodexBaselineReceipt) -> [String: CostUsageScanner.CodexRequestLedgerState]?
    {
        self.syncWithStoreIsolation { store in
            guard let stamp = store.codexBaselineStamp(for: receipt),
                  store.currentDatabaseStamp() == stamp,
                  let database = store.connection?.handle
            else { return nil }
            do {
                let payloads = try Self.inReadTransaction(database) {
                    try paths.sorted().reduce(into: [String: Data]()) { payloads, path in
                        try payloads.merge(Self.readRequestLedgers(
                            database, path: path, home: store.home, recorder: store.scopedReadWorkRecorderForTesting))
                        { $1 }
                    }
                }
                // A read transaction pins data_version; validate again only after COMMIT.
                guard store.currentDatabaseStamp() == stamp else { return nil }
                let decoder = JSONDecoder()
                return payloads.compactMapValues {
                    try? decoder.decode(CostUsageScanner.CodexRequestLedgerState.self, from: $0)
                }
            } catch {
                store.recoverConnectionAfterFailure()
                return nil
            }
        }
    }

    nonisolated func syncLoadCodexReadView(
        calendar: Calendar,
        purpose: CostUsageStoreReadPurpose,
        sourceScope: OpenCodeLocalHistoryAdapter.ReadScope? = nil,
        report: CodexReportViewRequest? = nil) -> CostUsageStoreReadView
    {
        self.syncWithStoreIsolation { store in
            store.loadCodexReadView(calendar: calendar, purpose: purpose, sourceScope: sourceScope, report: report)
        }
    }

    nonisolated func syncDatabaseStamp() -> DatabaseStamp? {
        self.syncWithStoreIsolation { $0.currentDatabaseStamp() }
    }

    /// Opens the ledger, so a stamp taken afterwards describes what is read next.
    nonisolated func syncScannedSources() -> CodexHistorySources? {
        self.syncWithStoreIsolation { $0.fetchMetadata().scannedSources }
    }

    nonisolated func syncKeptCodexHistories() -> [KeptCodexHistory] {
        self.syncWithStoreIsolation { $0.currentKeptCodexHistories() }
    }

    nonisolated func syncKeep(_ history: KeptCodexHistory) {
        self.syncWithStoreIsolation { $0.keep(history) }
    }

    nonisolated func syncForgetKeptCodexHistories() {
        self.syncWithStoreIsolation { $0.forgetKeptCodexHistories() }
    }

    nonisolated func syncLoadCodexReportViewIfIdle(_ request: CodexReportViewRequest) -> CostUsageStoreReadView? {
        self.syncWithStoreIsolation { store in
            store.retainedCodexBaseline == nil ? store.loadCodexReportView(request) : nil
        }
    }

    nonisolated func syncLoadCodexReportView(_ request: CodexReportViewRequest) -> CostUsageStoreReadView {
        self.syncWithStoreIsolation { store in
            store.loadCodexReportView(request)
        }
    }

    nonisolated func syncSaveCodexCache(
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
        self.syncWithStoreIsolation { store in
            store.saveCodexCache(
                cache,
                calendar: calendar,
                requestedScanWindow: requestedScanWindow,
                reportWindow: reportWindow,
                rowBudget: rowBudget,
                fileBudgetBytes: fileBudgetBytes,
                unloadedTokenSnapshotPaths: unloadedTokenSnapshotPaths,
                skipIdenticalContent: skipIdenticalContent,
                receipt: receipt)
        }
    }
}

// MARK: - Connection lifecycle

extension CostUsageStore {
    enum StoreError: Error {
        case sqlite(Int32)
        case invalidData
        case incompatibleSchema
    }

    func withDatabase<T>(default fallback: T, _ operation: (OpaquePointer) throws -> T) -> T {
        if let database = self.activeTransactionDatabase {
            // A failed statement may have aborted the enclosing transaction; running the
            // remaining writes would commit them individually in autocommit mode, which is
            // exactly the partial-save state the transaction exists to prevent. Skip them.
            guard self.activeTransactionError == nil else { return fallback }
            do {
                return try self.performDatabaseOperation(database, operation)
            } catch {
                self.activeTransactionError = error
                return fallback
            }
        }
        for attempt in 0...1 {
            do {
                let database = try self.ensureDatabase()
                return try self.performDatabaseOperation(database, operation)
            } catch {
                let stage = attempt == 0 ? "operation" : "retry"
                guard Self.shouldRebuild(after: error) else {
                    self.recoverConnectionAfterFailure()
                    Self.log.warning("cost-usage store \(stage) failed; keeping database: \(error)")
                    return fallback
                }
                self.rebuildDatabase(reason: "\(stage) failed: \(error)")
            }
        }
        return fallback
    }

    /// Opens the save cycle's all-or-nothing transaction: a single BEGIN IMMEDIATE spanning
    /// every store call made until `endSaveTransaction()`. Nested `withDatabase` calls join
    /// the open transaction and the first inner failure aborts the cycle, so a crash or
    /// error midway leaves the previous on-disk state fully intact. Use only the loaded connection;
    /// a replaced database must request a rescan rather than reopen/recover during this save.
    @discardableResult
    func beginSaveTransaction() -> Bool {
        guard self.activeTransactionDatabase == nil, let database = self.connection?.handle else { return false }
        do {
            guard try self.connectionMatchesPath(database) else { return false }
            try Self.execute(database, "BEGIN IMMEDIATE")
            self.activeTransactionDatabase = database
            return true
        } catch {
            self.recoverConnectionAfterFailure()
            return false
        }
    }

    /// Commits the open save transaction, or rolls it back when a nested write failed. The
    /// stored failure is rethrown through `withDatabase` so the usual rebuild-vs-preserve
    /// classification still applies to it.
    @discardableResult
    func endSaveTransaction() -> Bool {
        guard self.activeTransactionDatabase != nil else { return false }
        let failure = self.activeTransactionError
        self.activeTransactionDatabase = nil
        self.activeTransactionError = nil
        return self.withDatabase(default: false) { database in
            if let failure {
                try? Self.execute(database, "ROLLBACK")
                throw failure
            }
            try Self.execute(database, "COMMIT")
            return true
        }
    }

    @discardableResult
    func rollbackSaveTransaction() -> Bool {
        guard self.activeTransactionDatabase != nil else { return false }
        self.activeTransactionDatabase = nil
        self.activeTransactionError = nil
        return self.withDatabase(default: false) { database in
            try Self.execute(database, "ROLLBACK")
            return true
        }
    }

    /// Destroying the database is only the right recovery for corruption or schema drift.
    /// Transient and data-shape failures (lock contention from a second process, disk full,
    /// out of memory, a constraint violation from bad input) must not delete user history:
    /// the old JSON path kept the previous artifact on a failed write, and so do we.
    static func shouldRebuild(after error: Error) -> Bool {
        guard case let StoreError.sqlite(code) = error else { return true }
        switch code & 0xFF {
        case SQLITE_PERM, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_NOMEM, SQLITE_READONLY,
             SQLITE_INTERRUPT, SQLITE_IOERR, SQLITE_FULL, SQLITE_TOOBIG, SQLITE_CONSTRAINT,
             SQLITE_MISUSE, SQLITE_AUTH, SQLITE_RANGE:
            return false
        default:
            return true
        }
    }

    private func invalidateRetainedHistory() {
        self.retainedCodexBaseline = nil
        self.retainedCodexRead = nil
        self.retainedCodexScan = nil
        self.keptCodexHistories = []
    }

    /// After a preserved (non-rebuild) failure the connection may still hold an open
    /// transaction if ROLLBACK itself failed. Roll back, or drop the connection so the
    /// next access reopens the intact file.
    func recoverConnectionAfterFailure() {
        self.invalidateRetainedHistory()
        self.failureGeneration = UUID()
        guard let handle = self.connection?.handle else { return }
        if sqlite3_get_autocommit(handle) == 0,
           sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) != SQLITE_OK
        {
            self.connection?.close()
            self.connection = nil
        }
    }

    struct DatabaseIdentity: Equatable {
        var device: UInt64
        var inode: UInt64
    }

    struct DatabaseStamp: Equatable {
        var generation: UUID
        var failureGeneration: UUID
        var identity: DatabaseIdentity
        var dataVersion: Int64
        var totalChanges: Int64
        var schemaVersion: Int64
        var userVersion: Int64
        var parserHash: String?
    }

    private static func databaseIdentity(at url: URL) -> DatabaseIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return DatabaseIdentity(device: device.uint64Value, inode: inode.uint64Value)
    }

    private func connectionMatchesPath(_ database: OpaquePointer) throws -> Bool {
        var moved: Int32 = 0
        // Path attributes alone cannot identify the file held by SQLite after replacement.
        guard sqlite3_file_control(database, "main", SQLITE_FCNTL_HAS_MOVED, &moved) == SQLITE_OK else {
            throw StoreError.sqlite(SQLITE_IOERR)
        }
        guard moved == 0, let identity = self.connection?.identity else { return false }
        return identity == Self.databaseIdentity(at: self.databaseURL)
    }

    func databaseStamp(_ database: OpaquePointer) throws -> DatabaseStamp? {
        guard self.connection?.handle == database,
              let connection = self.connection,
              let identity = connection.identity,
              try self.connectionMatchesPath(database)
        else { return nil }
        let stamp = try DatabaseStamp(
            generation: connection.generation,
            failureGeneration: self.failureGeneration,
            identity: identity,
            dataVersion: Self.scalarInt(database, "PRAGMA data_version"),
            totalChanges: sqlite3_total_changes64(database),
            schemaVersion: Self.scalarInt(database, "PRAGMA schema_version"),
            userVersion: Self.scalarInt(database, "PRAGMA user_version"),
            parserHash: Self.scalarText(database, "SELECT value FROM meta WHERE key = 'parser_hash'"))
        guard stamp.userVersion == Int64(self.expectedSchemaVersion), stamp.parserHash == self.expectedParserHash else {
            return nil
        }
        return stamp
    }

    func currentDatabaseStamp() -> DatabaseStamp? {
        guard self.activeTransactionError == nil, let database = self.connection?.handle else { return nil }
        // A failed reuse check is a rescan, not permission to recover/rebuild a concurrent writer's database.
        return try? self.databaseStamp(database)
    }

    private func performDatabaseOperation<T>(
        _ database: OpaquePointer,
        _ operation: (OpaquePointer) throws -> T) throws -> T
    {
        let changes = sqlite3_total_changes64(database)
        defer {
            if sqlite3_total_changes64(database) != changes {
                self.invalidateRetainedHistory()
            } else if let retained = self.retainedCodexBaseline,
                      (try? Self.scalarInt(database, "PRAGMA schema_version")) != retained.baseline.stamp.schemaVersion
                      || (try? Self.scalarInt(database, "PRAGMA user_version")) != retained.baseline.stamp.userVersion
            {
                self.retainedCodexBaseline = nil
            }
        }
        do {
            return try operation(database)
        } catch {
            self.invalidateRetainedHistory()
            self.failureGeneration = UUID()
            throw error
        }
    }

    #if DEBUG
    func closeConnectionForTesting() {
        self.invalidateRetainedHistory()
        self.connection?.close()
        self.connection = nil
    }
    #endif

    func ensureDatabase() throws -> OpaquePointer {
        if let database = self.connection?.handle {
            // A deleted parent can make the identity probe itself fail; that connection cannot be reused.
            if !self.requiresReadReopen, (try? self.connectionMatchesPath(database)) == true {
                return database
            }
            self.invalidateRetainedHistory()
            // Never reopen underneath a transaction (including its COMMIT/ROLLBACK).
            guard sqlite3_get_autocommit(database) != 0 else { throw StoreError.sqlite(SQLITE_IOERR) }
            self.connection?.close()
            self.connection = nil
        }
        self.requiresReadReopen = false
        do {
            let opened = try self.openDatabase()
            self.connection = SQLiteConnection(handle: opened, identity: Self.databaseIdentity(at: self.databaseURL))
            return opened
        } catch {
            guard Self.shouldRebuild(after: error) else { throw error }
            self.rebuildDatabase(reason: "open failed: \(error)")
            guard let database = self.connection?.handle else { throw error }
            return database
        }
    }

    private func openDatabase() throws -> OpaquePointer {
        let directory = self.databaseURL.deletingLastPathComponent()
        let existingType: FileAttributeType?
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(macOS)
            if self.rebuildCount == 0 {
                try self.location.importLegacyStoreIfNeeded()
            }
            #endif
            existingType = try CostUsageStoreLocation.fileType(at: self.databaseURL, followLinks: true)
            // Rebuilding over a blocked Application Support path would delete it and mask the legacy ledger.
            if self.databaseURL != self.location.cacheURL, let existingType, existingType != .typeRegular {
                throw CocoaError(.fileWriteFileExists)
            }
        } catch {
            // Preserve both stores and allow the same instance to retry a failed first open.
            throw StoreError.sqlite(SQLITE_IOERR)
        }
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(self.databaseURL.path, &opened, flags, nil)
        guard result == SQLITE_OK, let opened else {
            if let opened {
                sqlite3_close_v2(opened)
            }
            if result == SQLITE_CANTOPEN, existingType == .typeRegular {
                throw StoreError.sqlite(SQLITE_IOERR)
            }
            throw StoreError.sqlite(result)
        }
        do {
            try Self.configure(opened, busyTimeoutMilliseconds: self.busyTimeoutMilliseconds)
            if existingType != nil {
                try self.validateExistingDatabase(opened)
            } else {
                try Self.execute(opened, "PRAGMA auto_vacuum=INCREMENTAL")
                try Self.execute(opened, "VACUUM")
                try self.createSchema(opened)
            }
            return opened
        } catch {
            sqlite3_close_v2(opened)
            throw error
        }
    }

    private func validateExistingDatabase(_ database: OpaquePointer) throws {
        let state: (storedHash: String, isCurrent: Bool, canAdoptPredecessor: Bool)
        let integrityChecked: Bool
        try Self.execute(database, "BEGIN")
        do {
            state = try self.databaseCompatibilityState(database)
            guard state.isCurrent || state.canAdoptPredecessor else {
                throw StoreError.incompatibleSchema
            }
            integrityChecked = try self.validateDatabaseIntegrity(database)
            try Self.execute(database, "COMMIT")
        } catch {
            try? Self.execute(database, "ROLLBACK")
            throw error
        }
        if integrityChecked {
            // Another process may hold the writer lock. Then the next open checks once more.
            try? Self.execute(
                database,
                "INSERT OR REPLACE INTO meta(key, value) "
                    + "VALUES ('integrity_checked_at', '\(Int64(Date().timeIntervalSince1970))')")
        }
        if state.isCurrent, try Self.hasCurrentIndexes(database) {
            return
        }

        try Self.execute(database, "BEGIN IMMEDIATE")
        do {
            // Another process may have adopted the predecessor while this connection waited
            // for the writer lock. Re-read the compatibility state before changing metadata.
            let lockedState = try self.databaseCompatibilityState(database)
            guard lockedState.isCurrent || lockedState.canAdoptPredecessor else {
                throw StoreError.incompatibleSchema
            }
            if !lockedState.isCurrent {
                try self.adoptCompatiblePredecessor(database, storedHash: lockedState.storedHash)
            }
            // Older readers work with either set of indexes; keep the persisted schema version unchanged.
            if try !Self.hasCurrentIndexes(database) {
                try Self.execute(database, "DROP INDEX IF EXISTS files_home_path_idx")
                try Self.execute(database, "CREATE UNIQUE INDEX files_home_path_idx ON files(home, path)")
                for index in Self.obsoleteIndexes {
                    try Self.execute(database, "DROP INDEX IF EXISTS \(index)")
                }
            }
            try Self.execute(database, "COMMIT")
        } catch {
            try? Self.execute(database, "ROLLBACK")
            throw error
        }
    }

    /// Two served no query, the others repeat a primary key or a unique column. They were almost a fifth of the file.
    private static let obsoleteIndexes = [
        "token_snapshots_day_idx", "token_snapshots_timestamp_idx",
        "usage_rows_file_idx", "buffered_lines_file_idx", "files_path_idx",
    ]

    private static func hasCurrentIndexes(_ database: OpaquePointer) throws -> Bool {
        let obsolete = self.obsoleteIndexes.map { "'\($0)'" }.joined(separator: ", ")
        return try self.scalarInt(
            database,
            "SELECT count(*) FROM pragma_index_list('files') "
                + "WHERE name = 'files_home_path_idx' AND \"unique\" = 1") == 1
            && self.scalarInt(
                database,
                "SELECT count(*) FROM sqlite_master WHERE type = 'index' AND name IN (\(obsolete))") == 0
    }

    private func databaseCompatibilityState(_ database: OpaquePointer) throws -> (
        storedHash: String,
        isCurrent: Bool,
        canAdoptPredecessor: Bool)
    {
        let actualVersion = try Self.scalarInt(database, "PRAGMA user_version")
        guard let storedHash = try Self.scalarText(
            database,
            "SELECT value FROM meta WHERE key = 'parser_hash'")
        else { throw StoreError.incompatibleSchema }
        let isCurrent = actualVersion == Int64(self.expectedSchemaVersion)
            && storedHash == self.expectedParserHash
        let predecessorVersion = Self.combinedSchemaVersion(
            base: Self.baseSchemaVersion,
            parserHash: storedHash)
        let versionMatches = actualVersion == Int64(predecessorVersion)
            || actualVersion == Int64(Self.combinedSchemaVersion(base: 4, parserHash: storedHash))
            || actualVersion == Int64(Self.combinedSchemaVersion(base: 3, parserHash: storedHash))
        let knownParser = Self.compatiblePredecessorParserHashes.contains(storedHash)
            || storedHash == self.expectedParserHash
        let preservesArchives = try !isCurrent && versionMatches && !knownParser
            && Self.readFiles(database).contains { CostUsageScanner.isArchivedCodexRollout($0.path) }
        let canAdoptPredecessor = self.expectedParserHash == CodexParserHash.value
            && self.expectedSchemaVersion == Self.schemaVersion
            && versionMatches && (knownParser || preservesArchives)
        return (storedHash, isCurrent, canAdoptPredecessor)
    }

    /// The full check reads every page of the file, so it runs once a day. In between, a damaged page is found
    /// when it is read, which rebuilds the store just the same.
    private func validateDatabaseIntegrity(_ database: OpaquePointer) throws -> Bool {
        guard try Self.scalarInt(database, "PRAGMA auto_vacuum") == 2 else {
            throw StoreError.incompatibleSchema
        }
        let checkedAt = try Self.scalarText(
            database, "SELECT max(value) FROM meta WHERE key = 'integrity_checked_at'").flatMap(Int64.init)
        if let checkedAt, (0..<86400).contains(Int64(Date().timeIntervalSince1970) - checkedAt) { return false }
        self.scopedReadWorkRecorderForTesting?.recordIntegrityCheck()
        guard try Self.scalarText(database, "PRAGMA quick_check") == "ok" else {
            throw StoreError.invalidData
        }
        return true
    }

    private func adoptCompatiblePredecessor(_ database: OpaquePointer, storedHash: String) throws {
        // Older stores retain every row and checkpoint; the parser's bounded revision upgrade owns rereading.
        if try Self.scalarInt(
            database,
            "SELECT count(*) FROM pragma_table_info('file_day_aggregates') "
                + "WHERE name = 'ultrafast_tokens'") == 0
        {
            for table in ["file_day_aggregates", "day_aggregates"] {
                for column in [
                    "ultrafast_input_tokens",
                    "ultrafast_cached_tokens",
                    "ultrafast_output_tokens",
                    "ultrafast_tokens",
                ] {
                    try Self.execute(database, "ALTER TABLE \(table) ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 0")
                }
            }
        }
        if try Self.scalarInt(database, "PRAGMA user_version")
            == Int64(Self.combinedSchemaVersion(base: 3, parserHash: storedHash))
        {
            try self.migrateHomeScope(database)
        }
        try Self.execute(database, Self.requestLedgersTableSQL)
        if storedHash != self.expectedParserHash {
            if Self.compatiblePredecessorParserHashes.contains(storedHash) {
                try self.migrateRetainedReports(database, storedHash: storedHash)
            } else {
                try self.preserveArchivedRowsAfterParserChange(database)
            }
        }
        let statement = try Self.prepare(database, "UPDATE meta SET value = ? WHERE key = 'parser_hash'")
        defer { sqlite3_finalize(statement) }
        Self.bind(self.expectedParserHash, to: statement, at: 1)
        try Self.stepDone(statement, database: database)
        guard sqlite3_changes(database) == 1 else { throw StoreError.incompatibleSchema }
        try Self.execute(database, "PRAGMA user_version = \(self.expectedSchemaVersion)")
    }

    private func migrateRetainedReports(_ database: OpaquePointer, storedHash: String) throws {
        let discard = Self.incompatibleRetainedReportPredecessorParserHashes.contains(storedHash)
        let rows = try Self.prepare(database, "SELECT home, payload FROM scan_metadata")
        defer { sqlite3_finalize(rows) }
        var result = sqlite3_step(rows)
        while result == SQLITE_ROW {
            defer { result = sqlite3_step(rows) }
            // Failure to decode one home's optional report must not trigger a rebuild for all homes.
            guard let home = Self.columnText(rows, at: 0), let payload = Self.columnData(rows, at: 1),
                  var metadata = try? JSONDecoder().decode(CostUsageStoreMetadata.self, from: payload),
                  let previous = metadata.previousReportPayload else { continue }
            if discard {
                metadata.previousReportPayload = nil
            } else {
                guard var report = try? JSONDecoder().decode(CostUsageCodexPreviousReport.self, from: previous),
                      report.quotaSlices?.isEmpty == false || report.hourly?.isEmpty == false else { continue }
                guard let aggregates = try? Self.readDayAggregates(
                    database,
                    home: home,
                    sinceDay: report.scanSinceKey,
                    untilDay: report.scanUntilKey,
                    nativeOnly: true) else { continue }
                let pending = metadata.catchUpPending && metadata.timeZoneIdentifier == report.timeZoneIdentifier &&
                    metadata.rootMtimes == report.roots
                let changed = report.reconcileLegacyCosts(
                    aggregates: aggregates,
                    pendingScanAt: pending ? metadata.lastScanUnixMs : nil,
                    pricingKey: metadata.pricingKey)
                { targets, calendar in
                    let catalog = ModelsDevCatalog(providers: [:])
                    let pricing = CostUsageScanner.CodexReportPricing(
                        priorityTurns: Self.retainedPriorityTurns(metadata, calendar: calendar),
                        modelsDevCatalog: catalog,
                        modelsDevCacheRoot: nil,
                        customPricing: .empty,
                        pricingResolver: CostUsagePricing.CodexResolver(catalog: catalog))
                    return (try? self.readRetainedCharges(
                        database,
                        home: home,
                        calendar: calendar,
                        targets: targets,
                        pricing: pricing)) ?? [:]
                }
                guard changed else { continue }
                metadata.previousReportPayload = try JSONEncoder().encode(report)
            }
            try Self.writeSingleton(metadata, database: database, table: "scan_metadata", home: home)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
    }

    /// A file can cover many candidate days. Collect the union before decoding any requests.
    private func readRetainedCharges(
        _ database: OpaquePointer,
        home: String,
        calendar: Calendar,
        targets: [String: CostUsageScanner.RetainedBuckets],
        pricing: CostUsageScanner.CodexReportPricing) throws -> [String: CostUsageScanner.CodexRetainedCharges]
    {
        guard let first = targets.keys.min(), let last = targets.keys.max(),
              let since = CostUsageScanner.parseDayKey(first, calendar: calendar),
              let until = CostUsageScanner.parseDayKey(last, calendar: calendar) else { return [:] }
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: until, calendar: calendar)
        let files = try Self.retainedFileTotals(database, home: home, days: Set(targets.keys))
        let daysByPath = files.mapValues { Set($0.days.keys) }
        var charges = targets.mapValues {
            CostUsageScanner.CodexRetainedCharges(saved: $0.timestamps, pricing: pricing, hourly: $0.hourTokens != nil)
        }
        let growing = targets.filter(\.value.needsHourlyPrefix)
        if !growing.isEmpty {
            let cutoffs = try self.retainedHourCutoffs(
                database, home: home, calendar: calendar, targets: growing, daysByPath: daysByPath)
            for day in growing.keys {
                if let times = cutoffs[day] {
                    charges[day]?.cutoffs = times
                } else {
                    charges[day] = nil
                }
            }
        }
        var keys = CostUsageLocalDayKeyMemo(calendar: calendar)
        for (source, path) in daysByPath.keys.sorted().enumerated() {
            guard let days = daysByPath[path], var usage = files[path] else { continue }
            try Self.forEachCodexSession(
                database,
                home: home,
                recorder: self.scopedReadWorkRecorderForTesting,
                path: path,
                strings: .init(includesMirrorKeys: false))
            { session, rows in
                guard session.storedRowCount == rows.count else {
                    for day in days {
                        charges[day] = nil
                    }
                    return
                }
                // A home-wide match can hide a copied prefix or an impossible pricing split in one file.
                usage.codexRequests = .loaded(rows)
                let canonical = CostUsageScanner.codexCanonicalPricingRows(usage)
                let modes = CostUsageScanner.codexPricingModeEvidence(
                    usage: usage, reconciledRows: canonical.rows, range: range, priorityTurns: pricing.priorityTurns)
                for key in canonical.unresolvedGroups.union(modes.mismatchGroups)
                    where OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: key.model)
                {
                    charges[key.day] = nil
                }
                let creator = rows.contains(where: { days.contains($0.day) && pricing.includesAutoReview($0) })
                    ? self.retainedCreatorAccount(database, path: path) : nil
                for row in rows where days.contains(row.day) &&
                    OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: row.model)
                {
                    guard canonical.acceptedGroups.contains(.init(day: row.day, model: row.model)),
                          let date = CostUsageScanner.date(fromUnixMs: row.timestampUnixMs),
                          keys.key(for: date, calendar: calendar) == row.day,
                          charges[row.day]?
                              .add(row, source: source, calendar: calendar, hasCreatorAccount: creator) == true
                    else {
                        charges[row.day] = nil
                        continue
                    }
                }
            }
        }
        let replacements = Set(charges.filter(\.value.hasAppend).keys)
        if !replacements.isEmpty {
            // Unknown coverage can defer an append but must not discard verified baseline repairs.
            let counts = try? self.retainedForkCoverage(database, home: home, calendar: calendar, days: replacements)
            for day in replacements {
                charges[day]?.unmetered = counts?[day]
            }
        }
        return charges
    }

    /// Missing-parent sessions without a day aggregate are invisible to the billed-row query.
    private func retainedForkCoverage(
        _ database: OpaquePointer, home: String, calendar: Calendar, days: Set<String>) throws -> [String: Int]
    {
        let query = try Self.prepare(database, """
        SELECT f.path, l.dependency_key FROM fork_lineage l JOIN files f ON f.id = l.file_id
        WHERE f.home = ? AND l.forked_from_id IS NOT NULL
          AND NOT EXISTS (
            SELECT 1 FROM file_day_aggregates a WHERE a.file_id = f.id
              AND (a.input_tokens > 0 OR a.cached_tokens > 0 OR a.output_tokens > 0)
          )
        """)
        defer { sqlite3_finalize(query) }
        Self.bind(home, to: query, at: 1)
        var counts = Dictionary(uniqueKeysWithValues: days.map { ($0, 0) })
        var result = sqlite3_step(query)
        while result == SQLITE_ROW {
            defer { result = sqlite3_step(query) }
            guard Self.columnText(query, at: 1).map(CostUsageScanner.codexDependencyIsMissing) ?? true,
                  let path = Self.columnText(query, at: 0), let file = try Self.readFile(database, path: path),
                  !file.belongsToOpenCodeLocalHistory, let payload = file.scanState.detailsPayload
            else { continue }
            self.scopedReadWorkRecorderForTesting?.recordFileDetailsDecode()
            guard let details = try? JSONDecoder().decode(StoredFileDetails.self, from: payload),
                  let day = CostUsageScanner.codexForkDay(
                      session: details.session, mtimeUnixMs: file.mtimeUnixMs, calendar: calendar),
                  counts[day] != nil else { continue }
            guard details.hasRows else {
                counts[day]? += 1
                continue
            }
            var billed: Bool? = false
            try Self.forEachCodexSession(
                database,
                home: home,
                recorder: self.scopedReadWorkRecorderForTesting,
                path: path,
                strings: .init(includesMirrorKeys: false))
            { session, rows in
                billed = session.storedRowCount == rows.count
                    ? rows.contains { $0.input > 0 || $0.output > 0 || $0.cached > 0 } : nil
            }
            guard let billed else {
                counts[day] = nil
                continue
            }
            if !billed { counts[day]? += 1 }
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return counts
    }

    private func retainedCreatorAccount(_ database: OpaquePointer, path: String) -> Bool? {
        guard let payload = try? Self.readFile(database, path: path)?.scanState.detailsPayload else { return nil }
        self.scopedReadWorkRecorderForTesting?.recordFileDetailsDecode()
        return (try? JSONDecoder().decode(StoredFileDetails.self, from: payload))?.session?.hasCreatorAccount
    }

    /// Only an older day with a committed append needs an ordering pass. Keep just
    /// token counts per millisecond, then price each session in its original order.
    private func retainedHourCutoffs(
        _ database: OpaquePointer,
        home: String,
        calendar: Calendar,
        targets: [String: CostUsageScanner.RetainedBuckets],
        daysByPath: [String: Set<String>]) throws
        -> [String: [Int64: Int64]]
    {
        var counts: [String: [Int64: Int]] = [:]
        let growing = Set(targets.keys)
        for (path, days) in daysByPath where !days.isDisjoint(with: growing) {
            try Self.forEachCodexSession(
                database,
                home: home,
                recorder: self.scopedReadWorkRecorderForTesting,
                path: path,
                strings: .init(includesMirrorKeys: false))
            { _, rows in
                for row in rows where growing.contains(row.day) && days.contains(row.day)
                    && OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: row.model)
                {
                    guard let time = row.timestampUnixMs, row.input >= 0, row.output >= 0 else { continue }
                    let prior = counts[row.day]?[time] ?? 0
                    counts[row.day, default: [:]][time] = CheckedSum.integers([prior, row.input, row.output]) ?? .max
                }
            }
        }

        var cutoffs: [String: [Int64: Int64]] = [:]
        for (day, counts) in counts {
            guard var remaining = targets[day]?.hourTokens else { continue }
            var ends: [Int64: Int64] = [:]
            var interval: DateInterval?
            for time in counts.keys.sorted() {
                let date = Date(timeIntervalSince1970: Double(time) / 1000)
                if interval.map({ date < $0.start || date >= $0.end }) ?? true {
                    interval = calendar.dateInterval(of: .hour, for: date)
                }
                guard let hour = interval?.start else { continue }
                let stamp = Int64((hour.timeIntervalSince1970 * 1000).rounded())
                guard let needed = remaining[stamp], needed > 0, let tokens = counts[time] else { continue }
                // An overshoot would split requests sharing a timestamp. Reject the day.
                remaining[stamp] = needed - tokens
                ends[stamp] = time
            }
            if remaining.values.allSatisfy({ $0 == 0 }) { cutoffs[day] = ends }
        }
        return cutoffs
    }

    private func preserveArchivedRowsAfterParserChange(_ database: OpaquePointer) throws {
        let owner = try Self.prepare(database, "SELECT home FROM files WHERE path = ?")
        let delete = try Self.prepare(database, "DELETE FROM files WHERE path = ?")
        defer { sqlite3_finalize(owner); sqlite3_finalize(delete) }
        var changedHomes: Set<String> = []
        for file in try Self.readFiles(database)
            where !file.belongsToOpenCodeLocalHistory && !CostUsageScanner.isArchivedCodexRollout(file.path)
        {
            sqlite3_reset(owner)
            Self.bind(file.path, to: owner, at: 1)
            guard sqlite3_step(owner) == SQLITE_ROW, let home = Self.columnText(owner, at: 0) else {
                throw StoreError.invalidData
            }
            changedHomes.insert(home)
            sqlite3_reset(delete)
            Self.bind(file.path, to: delete, at: 1)
            try Self.stepDone(delete, database: database)
        }
        for home in changedHomes {
            var metadata = try Self.readSingleton(
                CostUsageStoreMetadata.self, database: database, table: "scan_metadata", home: home) ?? .empty
            metadata.lastScanUnixMs = 0
            metadata.catchUpPending = true
            metadata.scanInventoryPaths = nil
            metadata.previousReportPayload = nil
            try Self.writeSingleton(metadata, database: database, table: "scan_metadata", home: home)
            try Self.rebuildDayAggregates(database, home: home)
            try Self.deleteHomeRows(database, table: "discovery_state", home: home)
            try Self.deleteHomeRows(database, table: "lookback_state", home: home)
        }
    }

    private func createSchema(_ database: OpaquePointer) throws {
        try Self.execute(database, Self.schemaSQL)
        try Self.execute(database, "PRAGMA user_version = \(self.expectedSchemaVersion)")
        let statement = try Self.prepare(database, "INSERT INTO meta(key, value) VALUES ('parser_hash', ?)")
        defer { sqlite3_finalize(statement) }
        Self.bind(self.expectedParserHash, to: statement, at: 1)
        try Self.stepDone(statement, database: database)
    }

    private func rebuildDatabase(reason: String) {
        self.invalidateRetainedHistory()
        self.connection?.close()
        self.connection = nil
        for suffix in ["", "-wal", "-shm"] {
            let path = self.databaseURL.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        self.rebuildCount += 1
        Self.log.warning("cost-usage store rebuilt (count \(self.rebuildCount)): \(reason)")
        if let database = try? self.openDatabase() {
            self.connection = SQLiteConnection(handle: database, identity: Self.databaseIdentity(at: self.databaseURL))
        }
    }

    /// Discard the legacy JSON snapshot rather than importing it. Existing SQLite history
    /// remains authoritative, including homes other than the one starting this scan.
    func removeLegacyCodexArtifactIfPresent() -> Bool {
        let directory = self.location.cacheURL.deletingLastPathComponent()
        let legacyFilename = "codex-v11.json"
        let legacyURL = directory.appendingPathComponent(legacyFilename)
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return false }

        let temporaryNames = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil))?.filter { url in
            let name = url.lastPathComponent
            return name == legacyFilename
                || name.hasPrefix(".\(legacyFilename).")
                || name.hasPrefix("\(legacyFilename).")
                || name.hasPrefix("\(legacyFilename)-")
        } ?? [legacyURL]
        for url in temporaryNames {
            try? FileManager.default.removeItem(at: url)
        }
        return true
    }
}

// MARK: - Schema

extension CostUsageStore {
    static let dayAggregatesSchemaSQL = """
    CREATE TABLE day_aggregates (
        home TEXT NOT NULL,
        day TEXT NOT NULL,
        model TEXT NOT NULL,
        input_tokens INTEGER NOT NULL,
        cached_tokens INTEGER NOT NULL,
        output_tokens INTEGER NOT NULL,
        reasoning_tokens INTEGER NOT NULL,
        request_count INTEGER NOT NULL,
        authoritative_cost_nanos INTEGER NOT NULL,
        standard_input_tokens INTEGER NOT NULL,
        standard_cached_tokens INTEGER NOT NULL,
        standard_output_tokens INTEGER NOT NULL,
        priority_input_tokens INTEGER NOT NULL,
        priority_cached_tokens INTEGER NOT NULL,
        priority_output_tokens INTEGER NOT NULL,
        standard_tokens INTEGER NOT NULL,
        priority_tokens INTEGER NOT NULL,
        ultrafast_input_tokens INTEGER NOT NULL DEFAULT 0,
        ultrafast_cached_tokens INTEGER NOT NULL DEFAULT 0,
        ultrafast_output_tokens INTEGER NOT NULL DEFAULT 0,
        ultrafast_tokens INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(home, day, model)
    );
    CREATE INDEX day_aggregates_home_model_idx ON day_aggregates(home, model, day);
    """

    /// Kept apart from the files: it is most of what the store knows, and only a file that grew needs its own.
    private static let requestLedgersTableSQL = """
    CREATE TABLE IF NOT EXISTS request_ledgers (
        file_id INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
        payload BLOB NOT NULL
    )
    """

    private static let schemaSQL = """
    CREATE TABLE meta (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
    );
    CREATE TABLE scan_metadata (
        home TEXT NOT NULL,
        id INTEGER NOT NULL CHECK (id = 1),
        payload BLOB NOT NULL,
        PRIMARY KEY(home, id)
    );
    CREATE TABLE files (
        id INTEGER PRIMARY KEY,
        home TEXT NOT NULL,
        path TEXT NOT NULL UNIQUE,
        inode INTEGER,
        mtime_ms INTEGER NOT NULL,
        size INTEGER NOT NULL,
        parsed_bytes INTEGER,
        anchor_indexed_bytes INTEGER,
        anchor_window_start INTEGER,
        anchor_sha256 TEXT,
        scan_state BLOB NOT NULL,
        scan_target_size INTEGER,
        scan_complete INTEGER NOT NULL,
        session_id TEXT,
        coverage_since_day TEXT,
        coverage_until_day TEXT,
        updated_at_ms INTEGER NOT NULL
    );
    CREATE UNIQUE INDEX files_home_path_idx ON files(home, path);
    CREATE INDEX files_session_idx ON files(session_id);
    CREATE INDEX files_coverage_idx ON files(coverage_since_day, coverage_until_day);
    CREATE INDEX files_updated_idx ON files(updated_at_ms);
    CREATE TABLE token_snapshots (
        file_id INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
        event_index INTEGER NOT NULL,
        timestamp TEXT NOT NULL,
        timestamp_ms INTEGER,
        day TEXT,
        last_input INTEGER,
        last_cached INTEGER,
        last_output INTEGER,
        last_reasoning INTEGER,
        total_input INTEGER,
        total_cached INTEGER,
        total_output INTEGER,
        total_reasoning INTEGER,
        end_offset INTEGER,
        PRIMARY KEY(file_id, event_index)
    );
    CREATE TABLE usage_rows (
        file_id INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
        row_index INTEGER NOT NULL,
        payload BLOB NOT NULL,
        PRIMARY KEY(file_id, row_index)
    );
    CREATE TABLE file_day_aggregates (
        file_id INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
        day TEXT NOT NULL,
        model TEXT NOT NULL,
        input_tokens INTEGER NOT NULL,
        cached_tokens INTEGER NOT NULL,
        output_tokens INTEGER NOT NULL,
        reasoning_tokens INTEGER NOT NULL,
        request_count INTEGER NOT NULL,
        authoritative_cost_nanos INTEGER NOT NULL,
        standard_input_tokens INTEGER NOT NULL,
        standard_cached_tokens INTEGER NOT NULL,
        standard_output_tokens INTEGER NOT NULL,
        priority_input_tokens INTEGER NOT NULL,
        priority_cached_tokens INTEGER NOT NULL,
        priority_output_tokens INTEGER NOT NULL,
        standard_tokens INTEGER NOT NULL,
        priority_tokens INTEGER NOT NULL,
        ultrafast_input_tokens INTEGER NOT NULL DEFAULT 0,
        ultrafast_cached_tokens INTEGER NOT NULL DEFAULT 0,
        ultrafast_output_tokens INTEGER NOT NULL DEFAULT 0,
        ultrafast_tokens INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(file_id, day, model)
    );
    CREATE INDEX file_day_aggregates_day_idx ON file_day_aggregates(day);
    CREATE INDEX file_day_aggregates_model_day_idx ON file_day_aggregates(model, day);
    \(CostUsageStore.dayAggregatesSchemaSQL)
    CREATE TABLE fork_lineage (
        file_id INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
        session_id TEXT,
        forked_from_id TEXT,
        fork_timestamp TEXT,
        dependency_key TEXT,
        subagent_state BLOB,
        accounting_state BLOB
    );
    CREATE INDEX fork_lineage_parent_idx ON fork_lineage(forked_from_id);
    CREATE TABLE buffered_lines (
        file_id INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        line_index INTEGER NOT NULL,
        ordinal INTEGER,
        end_offset INTEGER,
        payload BLOB NOT NULL,
        PRIMARY KEY(file_id, kind, line_index)
    );
    \(requestLedgersTableSQL);
    CREATE TABLE discovery_state (
        home TEXT NOT NULL,
        id INTEGER NOT NULL CHECK (id = 1),
        payload BLOB NOT NULL,
        PRIMARY KEY(home, id)
    );
    CREATE TABLE lookback_state (
        home TEXT NOT NULL,
        id INTEGER NOT NULL CHECK (id = 1),
        payload BLOB NOT NULL,
        PRIMARY KEY(home, id)
    );
    CREATE TABLE accumulators (
        file_id INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE,
        event_count INTEGER NOT NULL,
        next_usage_row_index INTEGER,
        counted_input INTEGER,
        counted_cached INTEGER,
        counted_output INTEGER,
        counted_reasoning INTEGER,
        baseline_input INTEGER,
        baseline_cached INTEGER,
        baseline_output INTEGER,
        baseline_reasoning INTEGER,
        watermark_input INTEGER,
        watermark_cached INTEGER,
        watermark_output INTEGER,
        watermark_reasoning INTEGER,
        saw_divergent INTEGER NOT NULL,
        saw_interleaved INTEGER NOT NULL,
        seen_raw_totals BLOB NOT NULL,
        updated_at_ms INTEGER NOT NULL
    );
    CREATE INDEX accumulators_updated_idx ON accumulators(updated_at_ms);
    """
}

// MARK: - SQLite primitives

extension CostUsageStore {
    static func configure(_ database: OpaquePointer, busyTimeoutMilliseconds: Int32) throws {
        guard sqlite3_busy_timeout(database, busyTimeoutMilliseconds) == SQLITE_OK else {
            throw self.sqliteError(database)
        }
        try self.execute(database, "PRAGMA foreign_keys=ON")
        try self.execute(database, "PRAGMA journal_mode=WAL")
    }

    static func execute(_ database: OpaquePointer, _ sql: String) throws {
        let result = sqlite3_exec(database, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw StoreError.sqlite(result) }
    }

    static func prepare(_ database: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw StoreError.sqlite(result) }
        return statement
    }

    static func stepDone(_ statement: OpaquePointer, database: OpaquePointer) throws {
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
    }

    static func scalarInt(_ database: OpaquePointer, _ sql: String) throws -> Int64 {
        let statement = try self.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else { throw StoreError.sqlite(result) }
        return sqlite3_column_int64(statement, 0)
    }

    static func scalarText(_ database: OpaquePointer, _ sql: String) throws -> String? {
        let statement = try self.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else { throw StoreError.sqlite(result) }
        return self.columnText(statement, at: 0)
    }

    static func bind(_ value: String?, to statement: OpaquePointer, at index: Int32) {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        sqlite3_bind_text(statement, index, value, -1, self.transientDestructor)
    }

    static func bind(_ value: Int64?, to statement: OpaquePointer, at index: Int32) {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        sqlite3_bind_int64(statement, index, value)
    }

    static func bind(_ value: Int?, to statement: OpaquePointer, at index: Int32) {
        self.bind(value.map(Int64.init), to: statement, at: index)
    }

    static func bind(_ value: Data?, to statement: OpaquePointer, at index: Int32) {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        _ = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), self.transientDestructor)
        }
    }

    static func columnText(_ statement: OpaquePointer, at index: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: value)
    }

    static func columnInt64(_ statement: OpaquePointer, at index: Int32) -> Int64? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, index)
    }

    static func columnData(_ statement: OpaquePointer, at index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(statement, index) else {
            return sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : Data()
        }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }

    static func sqliteError(_ database: OpaquePointer) -> StoreError {
        StoreError.sqlite(sqlite3_extended_errcode(database))
    }

    static var transientDestructor: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
}
