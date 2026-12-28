import Foundation
import Testing
@testable import CodexBarCore

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

// Store invariants share one fixture/helper vocabulary across focused extensions.
// swiftlint:disable file_length

struct CostUsageStoreTests {
    /// The store actor runs on a custom DispatchQueue-backed `SerialExecutor`, and its
    /// `sync*` bridges hand work to the actor from inside `queue.sync`. Getting that handoff
    /// wrong takes the app down on launch with "Incorrect actor executor assumption", so the
    /// bridges have to stay callable from an ordinary non-actor thread.
    ///
    /// The subprocess coverage in `CostUsageStoreExecutorIsolationTests` exercises the legacy
    /// runtime path that an in-process test cannot select.
    @Test
    func `sync bridges are callable from a plain thread`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)

        // Keep fixture cleanup behind worker completion without blocking the cooperative pool.
        let (loadedScanStamp, savedRowCount): (Int64, Int) = await withCheckedContinuation { continuation in
            Thread {
                let loaded = store.syncLoadCodexCache(calendar: .current)
                let saved = store.syncSaveCodexCache(
                    loaded,
                    calendar: .current,
                    requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-03"))
                continuation.resume(returning: (loaded.lastScanUnixMs, saved.rowCount))
            }.start()
        }

        #expect(loadedScanStamp == 0)
        #expect(savedRowCount >= 0)
    }

    @Test
    func `database lives beside the legacy artifact directory`() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)

        #expect(store.databaseURL.lastPathComponent == "cost-usage.sqlite")
        #expect(store.databaseURL.deletingLastPathComponent().lastPathComponent == "cost-usage")
    }

    @Test
    func `new database uses WAL`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let configuration = await CostUsageStore(cacheRoot: fixture.root).configuration()

        #expect(configuration?.journalMode.lowercased() == "wal")
    }

    @Test
    func `new database configures busy timeout`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let configuration = await CostUsageStore(cacheRoot: fixture.root).configuration()

        #expect(configuration?.busyTimeoutMilliseconds == 5000)
    }

    @Test
    func `new database accepts a fixture busy timeout`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let configuration = await CostUsageStore(
            cacheRoot: fixture.root,
            busyTimeoutMilliseconds: 25).configuration()

        #expect(configuration?.busyTimeoutMilliseconds == 25)
    }

    @Test
    func `new database enables foreign keys`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let configuration = await CostUsageStore(cacheRoot: fixture.root).configuration()

        #expect(configuration?.foreignKeysEnabled == true)
    }

    @Test
    func `new database uses incremental auto vacuum`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let configuration = await CostUsageStore(cacheRoot: fixture.root).configuration()

        #expect(configuration?.autoVacuumMode == 2)
    }

    @Test
    func `user version combines schema and parser hash`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let configuration = await CostUsageStore(cacheRoot: fixture.root).configuration()

        #expect(configuration?.userVersion == Int(CostUsageStore.schemaVersion))
        #expect(CostUsageStore.combinedSchemaVersion(base: 1, parserHash: "a") !=
            CostUsageStore.combinedSchemaVersion(base: 1, parserHash: "b"))
    }

    @Test
    func `schema contains phase two query indexes`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        _ = await store.configuration()

        let indexes = try SQLiteTestConnection.indexNames(at: store.databaseURL)
        #expect(indexes.contains("file_day_aggregates_day_idx"))
        #expect(indexes.contains("file_day_aggregates_model_day_idx"))
        #expect(indexes.contains("files_home_path_idx"))
        #expect(indexes.contains("day_aggregates_home_model_idx"))
    }

    @Test
    func `a store of an earlier version loses the indexes no query uses`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let created = CostUsageStore(cacheRoot: fixture.root)
        #expect(await created.upsertFile(Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")))
        let current = try SQLiteTestConnection.indexNames(at: created.databaseURL)
        await created.closeConnectionForTesting()
        try SQLiteTestConnection(url: created.databaseURL).execute("""
        CREATE INDEX files_path_idx ON files(path);
        CREATE INDEX token_snapshots_day_idx ON token_snapshots(day);
        CREATE INDEX token_snapshots_timestamp_idx ON token_snapshots(file_id, timestamp_ms, event_index);
        CREATE INDEX usage_rows_file_idx ON usage_rows(file_id, row_index);
        CREATE INDEX buffered_lines_file_idx ON buffered_lines(file_id, kind, line_index);
        """)

        let reopened = CostUsageStore(cacheRoot: fixture.root)
        #expect(await reopened.readSnapshot().files.count == 1)
        #expect(await reopened.rebuildCount == 0)
        #expect(try SQLiteTestConnection.indexNames(at: reopened.databaseURL) == current)
    }
}

extension CostUsageStoreTests {
    @Test
    func `file state round trips all validation fields`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")

        #expect(await store.upsertFile(file))
        #expect(await store.fetchFile(path: file.path) == file)
    }

    @Test
    func `file upsert replaces mutable state`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        #expect(await store.upsertFile(file))
        file.size = 999
        file.parsedBytes = 800
        file.scanState.isComplete = false
        file.updatedAtUnixMs = 20

        #expect(await store.upsertFile(file))
        #expect(await store.fetchFile(path: file.path) == file)
    }

    @Test
    func `missing file returns nil`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }

        #expect(await CostUsageStore(cacheRoot: fixture.root).fetchFile(path: "/missing") == nil)
    }

    @Test
    func `deleting file cascades dependent tables`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        #expect(await store.upsertFile(file))
        #expect(await store.appendTokenSnapshots([Self.snapshot(path: file.path, eventIndex: 0)]))
        #expect(await store.replaceFileDayAggregates(
            path: file.path,
            aggregates: [Self.aggregate(day: "2026-08-01", model: "model-a", scale: 1)]))
        #expect(await store.upsertForkLineage(Self.lineage(path: file.path)))
        #expect(await store.upsertAccumulator(Self.accumulator(path: file.path)))

        #expect(await store.deleteFile(path: file.path))
        let snapshot = await store.readSnapshot()
        #expect(snapshot.files.isEmpty)
        #expect(snapshot.tokenSnapshots.isEmpty)
        #expect(snapshot.fileDayAggregates.isEmpty)
        #expect(snapshot.forkLineage.isEmpty)
        #expect(snapshot.accumulators.isEmpty)
    }
}

extension CostUsageStoreTests {
    @Test
    func `token snapshot deltas round trip`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        #expect(await store.upsertFile(file))
        let snapshots = [
            Self.snapshot(path: file.path, eventIndex: 0),
            Self.snapshot(path: file.path, eventIndex: 1, day: "2026-08-02"),
        ]

        #expect(await store.appendTokenSnapshots(snapshots))
        #expect(await store.fetchTokenSnapshots(path: file.path) == snapshots)
    }

    @Test
    func `token snapshot append is idempotent by event index`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        #expect(await store.upsertFile(file))
        var snapshot = Self.snapshot(path: file.path, eventIndex: 0)
        #expect(await store.appendTokenSnapshots([snapshot]))
        snapshot.endOffset = 222

        #expect(await store.appendTokenSnapshots([snapshot]))
        #expect(await store.fetchTokenSnapshots(path: file.path) == [snapshot])
    }

    @Test
    func `persistence planner materializes only the delta and store preserves absolute indexes`() async throws {
        var transformedIndexes: [Int] = []

        func materialize(
            _ action: CostUsagePersistenceAction,
            source: [Int]) -> [Int]
        {
            transformedIndexes = []
            return action.materialize(source) { index, value in
                transformedIndexes.append(index)
                return value
            }
        }

        let initialAction = CostUsagePersistencePlanner.action(
            canReuse: false,
            appendSafe: false,
            persistedCount: 0,
            baseline: [],
            source: [10, 20])
        #expect(initialAction == .replace)
        #expect(materialize(initialAction, source: [10, 20]) == [10, 20])
        #expect(transformedIndexes == [0, 1])

        let stableAction = CostUsagePersistencePlanner.action(
            canReuse: true,
            appendSafe: false,
            persistedCount: 2,
            baseline: [10, 20],
            source: [10, 20])
        #expect(stableAction == .reuse)
        #expect(materialize(stableAction, source: [10, 20]).isEmpty)
        #expect(transformedIndexes.isEmpty)

        let appendAction = CostUsagePersistencePlanner.action(
            canReuse: true,
            appendSafe: true,
            persistedCount: 2,
            baseline: [10, 20],
            source: [10, 20, 30])
        #expect(appendAction == .append(startingAt: 2))
        #expect(materialize(appendAction, source: [10, 20, 30]) == [30])
        #expect(transformedIndexes == [2])

        let replacementAction = CostUsagePersistencePlanner.action(
            canReuse: true,
            appendSafe: false,
            persistedCount: 3,
            baseline: [10, 20, 30],
            source: [40, 50])
        #expect(replacementAction == .replace)
        #expect(materialize(replacementAction, source: [40, 50]) == [40, 50])
        #expect(transformedIndexes == [0, 1])

        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let path = "/rollouts/delta.jsonl"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        func token(_ index: Int) -> CostUsageCodexTokenSnapshot {
            CostUsageCodexTokenSnapshot(
                timestamp: "2026-08-01T12:00:0\(index)Z",
                last: CostUsageCodexTotals(input: index + 1, cached: 0, output: 1),
                total: CostUsageCodexTotals(input: (index + 1) * 10, cached: 0, output: index + 1),
                endOffset: Int64(100 + index))
        }

        func row(_ index: Int) -> CostUsageScanner.CodexUsageRow {
            CostUsageScanner.CodexUsageRow(
                day: "2026-08-01",
                model: "model-\(index)",
                turnID: "turn-\(index)",
                eventIndex: index,
                timestampUnixMs: Int64(1_754_046_000_000 + index),
                input: index + 1,
                cached: 0,
                output: 1)
        }

        var usage = CostUsageFileUsage(
            mtimeUnixMs: 1000,
            size: 200,
            days: ["2026-08-01": ["model-0": [1, 0, 1]]])
        usage.parsedBytes = 200
        usage.codexScanFileId = "1:42"
        usage.codexScanComplete = true
        usage.codexTokenTimestampsMonotonic = true
        usage.codexTokenSnapshots = [token(0), token(1)]
        usage.codexRows = [row(0), row(1)]

        var cache = CostUsageCache()
        cache.scanSinceKey = "2026-08-01"
        cache.scanUntilKey = "2026-08-01"
        cache.files = [path: usage]
        cache.days = usage.days

        func save() {
            _ = store.syncSaveCodexCache(
                cache,
                calendar: calendar,
                requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"))
        }

        save()
        save()

        usage.parsedBytes = 300
        usage.size = 300
        usage.codexTokenSnapshots = [token(0), token(1), token(2)]
        usage.codexRows = [row(0), row(1), row(2)]
        cache.files[path] = usage
        save()

        #expect(await store.fetchTokenSnapshots(path: path).map(\.eventIndex) == [0, 1, 2])
        let appendedRows = await store.fetchUsageRows(path: path)
        #expect(appendedRows.map(\.rowIndex) == [0, 1, 2])
        #expect(try appendedRows.map {
            try CostUsageScanner.CodexUsageRow(payload: $0.payload)
        } == usage.codexRows)

        // Stable or growing offsets do not prove that the retained prefix is unchanged.
        for indexes in [[0, 3, 4], [0, 5, 6, 7]] {
            usage.parsedBytes = Int64(indexes.count * 100)
            usage.size = Int64(indexes.count * 100)
            usage.codexTokenSnapshots = indexes.map(token)
            usage.codexRows = indexes.map(row)
            cache.files[path] = usage
            save()

            #expect(await store.fetchTokenSnapshots(path: path).map(\.timestamp)
                == usage.codexTokenSnapshots?.map(\.timestamp))
            let rewrittenRows = await store.fetchUsageRows(path: path)
            #expect(try rewrittenRows.map {
                try CostUsageScanner.CodexUsageRow(payload: $0.payload)
            } == usage.codexRows)
        }

        usage.parsedBytes = 400
        usage.size = 400
        usage.codexScanFileId = "2:99"
        usage.codexTokenSnapshots = [token(3), token(4)]
        usage.codexRows = [row(3), row(4)]
        cache.files[path] = usage
        save()

        let replacedSnapshots = await store.fetchTokenSnapshots(path: path)
        #expect(replacedSnapshots.map(\.eventIndex) == [0, 1])
        #expect(replacedSnapshots.map(\.timestamp) == usage.codexTokenSnapshots?.map(\.timestamp))
        let replacedRows = await store.fetchUsageRows(path: path)
        #expect(replacedRows.map(\.rowIndex) == [0, 1])
        #expect(try replacedRows.map {
            try CostUsageScanner.CodexUsageRow(payload: $0.payload)
        } == usage.codexRows)
    }

    @Test
    // swiftlint:disable:next function_body_length
    func `identical codex cache save skips content rewrites but advances the scan timestamp`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let path = "/rollouts/stable.jsonl"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        func token(_ index: Int) -> CostUsageCodexTokenSnapshot {
            CostUsageCodexTokenSnapshot(
                timestamp: "2026-08-01T12:00:0\(index)Z",
                last: CostUsageCodexTotals(input: index + 1, cached: 0, output: 1),
                total: CostUsageCodexTotals(input: (index + 1) * 10, cached: 0, output: index + 1),
                endOffset: Int64(100 + index))
        }

        func row(_ index: Int) -> CostUsageScanner.CodexUsageRow {
            CostUsageScanner.CodexUsageRow(
                day: "2026-08-01",
                model: "model-\(index)",
                turnID: "turn-\(index)",
                eventIndex: index,
                timestampUnixMs: Int64(1_754_046_000_000 + index),
                input: index + 1,
                cached: 0,
                output: 1)
        }

        var usage = CostUsageFileUsage(
            mtimeUnixMs: 1000,
            size: 200,
            days: ["2026-08-01": ["model-0": [1, 0, 1]]])
        usage.parsedBytes = 200
        usage.codexScanFileId = "1:42"
        usage.codexScanComplete = true
        usage.codexTokenTimestampsMonotonic = true
        usage.codexTokenSnapshots = [token(0), token(1)]
        usage.codexRows = [row(0), row(1)]

        var cache = CostUsageCache()
        cache.scanSinceKey = "2026-08-01"
        cache.scanUntilKey = "2026-08-01"
        cache.files = [path: usage]
        cache.days = usage.days
        cache.lastScanUnixMs = 1000
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        cache.codexPricingKey = "pricing-v1"
        cache.codexPriorityMetadataKey = "priority-v1"
        cache.codexProjectMetadataVersion = 7
        cache.codexPriorityTurnKeys = ["turn-0": "priority"]
        cache.codexPriorityTurnIDsByDay = ["2026-08-01": ["turn-0"]]
        cache.codexScanCatchUpPending = false
        cache.codexScanProcessedBytes = 200
        cache.codexScanTotalBytes = 200
        cache.codexScanCompletedFiles = 1
        cache.codexScanTotalFiles = 1
        cache.roots = ["/synthetic/root": 123]
        cache.codexSessionDiscovery = CostUsageCodexSessionDiscovery(
            roots: ["/synthetic/root"],
            generation: "generation-v1",
            directoryStamps: [:],
            directoryPaths: [],
            nextDirectoryIndex: 0,
            filePaths: [path],
            nextFileIndex: 1,
            fileStamps: [:],
            headScan: nil,
            filePathBySessionId: ["session-1": path],
            missingSessionIds: [],
            pendingSessionIds: [],
            validationDirectoryIndex: 0,
            isComplete: true)
        cache.codexActiveLookbackState = CostUsageCodexActiveLookbackState(
            scanSinceKey: "2026-08-01",
            rootPaths: ["/synthetic/root"],
            nextDayKeyByRoot: ["/synthetic/root": "2026-08-02"])
        cache.codexPreviousReport = CostUsageCodexPreviousReport(
            report: CostUsageDailyReport(data: [
                CostUsageDailyReport.Entry(
                    date: "2026-08-01",
                    inputTokens: 1,
                    outputTokens: 1,
                    totalTokens: 2,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ], summary: nil),
            cache: cache,
            reportSinceKey: "2026-08-01",
            reportUntilKey: "2026-08-01")

        func save(_ cache: CostUsageCache) {
            _ = store.syncSaveCodexCache(
                cache,
                calendar: calendar,
                requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"),
                skipIdenticalContent: true)
        }

        save(cache)

        #expect(await store.setWALAutoCheckpointForTesting(0))
        #expect(await store.truncateWALForTesting())
        let dbURL = store.databaseURL
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        struct Footprint: Equatable {
            var size: Int64
            var mtime: Date?
        }

        func footprint() -> [URL: Footprint] {
            var out: [URL: Footprint] = [:]
            for url in [dbURL, walURL] {
                if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
                    out[url] = Footprint(
                        size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                        mtime: attributes[.modificationDate] as? Date)
                }
            }
            return out
        }

        let before = footprint()
        let snapshotBefore = await store.readSnapshot()
        _ = await store.persistenceWriteMetricsForTesting(resetPageCounter: true)
        let countersBefore = await store.persistenceWriteMetricsForTesting()

        // A later scan pass over unchanged files stamps a new timestamp: the content tables
        // stay untouched, but the durable timestamp advances so refresh debounce survives
        // cache reloads and app restarts.
        var reread = CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar)
        #expect(reread.files[path] != nil)
        reread.lastScanUnixMs = 2000
        let noOpResult = store.syncSaveCodexCache(
            reread,
            calendar: calendar,
            requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"),
            skipIdenticalContent: true)

        let after = footprint()
        let countersAfter = await store.persistenceWriteMetricsForTesting(resetPageCounter: true)
        var expectedSnapshot = snapshotBefore
        expectedSnapshot.metadata.lastScanUnixMs = 2000
        #expect(await store.readSnapshot() == expectedSnapshot)
        #expect(countersAfter.rows - countersBefore.rows == 1)
        #expect(countersAfter.pages <= 2)
        #expect(noOpResult.deletedRows == 0)
        #expect(after[dbURL]?.size == before[dbURL]?.size)
        #expect(after[walURL]?.size ?? 0 > 0)
        #expect(after[walURL]?.mtime != before[walURL]?.mtime)
        #expect(await store.fetchTokenSnapshots(path: path).map(\.eventIndex) == [0, 1])
        #expect(await store.fetchUsageRows(path: path).count == 2)
        let reloaded = CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar)
        #expect(reloaded.lastScanUnixMs == 2000)

        // With automatic checkpoints disabled, another unchanged scan appends freshness frames
        // instead of truncating the WAL. It still emits exactly one metadata-row change. Both files
        // use SQLite's real `-wal` path; no claim of zero physical writes is made.
        var repeated = reloaded
        repeated.lastScanUnixMs = 2500
        let repeatBefore = footprint()
        let repeatCountersBefore = await store.persistenceWriteMetricsForTesting()
        save(repeated)
        let repeatAfter = footprint()
        let repeatCountersAfter = await store.persistenceWriteMetricsForTesting(resetPageCounter: true)
        #expect(repeatCountersAfter.rows - repeatCountersBefore.rows == 1)
        #expect(repeatCountersAfter.pages <= 2)
        #expect(repeatAfter[dbURL]?.size == repeatBefore[dbURL]?.size)
        let priorWALBytes = try #require(repeatBefore[walURL]?.size)
        let repeatedWALBytes = try #require(repeatAfter[walURL]?.size)
        #expect(repeatedWALBytes > priorWALBytes)
        #expect(repeatAfter[dbURL]?.mtime != nil)
        #expect(repeatAfter[walURL]?.mtime != repeatBefore[walURL]?.mtime)
        print("[no-op-write-proof] first before=\(before) after=\(after)")
        print("[no-op-write-proof] repeat before=\(repeatBefore) after=\(repeatAfter)")

        // A real content change still uses the full all-or-nothing save.
        var changed = repeated
        changed.lastScanUnixMs = 3000
        changed.files[path]?.parsedBytes = 201
        changed.files[path]?.codexTokenSnapshots = [token(0), token(1), token(2)]
        changed.files[path]?.codexRows = [row(0), row(1), row(2)]
        let changedCountersBefore = await store.persistenceWriteMetricsForTesting()
        save(changed)
        let changedCountersAfter = await store.persistenceWriteMetricsForTesting(resetPageCounter: true)

        #expect(changedCountersAfter.rows - changedCountersBefore.rows > 1)
        #expect(await store.fetchTokenSnapshots(path: path).map(\.eventIndex) == [0, 1, 2])

        // Tightening the byte budget still runs enforcement before any identical-content
        // return, but requested-window content is protected, so the cap becomes best-effort
        // and the unchanged save completes without requesting a rescan.
        let tightenedBudget = store.syncSaveCodexCache(
            CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar),
            calendar: calendar,
            requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"),
            fileBudgetBytes: 1,
            skipIdenticalContent: true)
        #expect(tightenedBudget.catchUpRequired == false)
        #expect(tightenedBudget.fileBytes > 1)
        #expect(await store.fetchUsageRows(path: path).count == 3)
    }

    @Test
    func `identical scanner save preserves content committed before the writer lock`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let path = "/rollouts/recheck.jsonl"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        var usage = CostUsageFileUsage(
            mtimeUnixMs: 1000,
            size: 100,
            days: ["2026-08-01": ["gpt-5.6-sol": [10, 2, 1]]])
        usage.parsedBytes = 100
        usage.codexScanFileId = "1:42"
        usage.codexScanComplete = true
        var cache = CostUsageCache()
        cache.scanSinceKey = "2026-08-01"
        cache.scanUntilKey = "2026-08-01"
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        cache.files = [path: usage]
        cache.days = usage.days
        cache.lastScanUnixMs = 1000

        func save(_ value: CostUsageCache) -> CostUsageStoreBudgetResult {
            store.syncSaveCodexCache(
                value,
                calendar: calendar,
                requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"),
                skipIdenticalContent: true)
        }

        _ = save(cache)
        var reread = CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar)
        reread.lastScanUnixMs = 2000
        let interloper = try SQLiteTestConnection(url: store.databaseURL)
        let checkpointError = LockIsolated<Error?>(nil)
        var hooks = CostUsageStoreTestHooks.current
        hooks.identicalContentPreLockCheckpoint = (store.databaseURL, {
            do {
                try interloper.execute("UPDATE files SET parsed_bytes = 999 WHERE path = '\(path)'")
            } catch {
                checkpointError.setValue(error)
            }
        })

        let result = CostUsageStoreTestHooks.$current.withValue(hooks) { save(reread) }

        #expect(checkpointError.value == nil)
        #expect(result.catchUpRequired)
        #expect(await store.rebuildCount == 0)
        #expect(await store.fetchFile(path: path)?.parsedBytes == 999)
        #expect(CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar).lastScanUnixMs == 1000)

        var refreshed = CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar)
        refreshed.lastScanUnixMs = 3000
        let retried = save(refreshed)
        #expect(!retried.catchUpRequired)
        #expect(await store.fetchFile(path: path)?.parsedBytes == 999)
        #expect(CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar).lastScanUnixMs == 3000)
    }

    @Test(.timeLimit(.minutes(1)))
    func `identical scanner save reports retry while the writer lock is unavailable`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root, busyTimeoutMilliseconds: 25)
        let path = "/rollouts/locked-save.jsonl"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        var usage = CostUsageFileUsage(
            mtimeUnixMs: 1000,
            size: 100,
            days: ["2026-08-01": ["gpt-5.6-sol": [10, 2, 1]]])
        usage.parsedBytes = 100
        usage.codexScanFileId = "1:42"
        usage.codexScanComplete = true
        var cache = CostUsageCache()
        cache.scanSinceKey = "2026-08-01"
        cache.scanUntilKey = "2026-08-01"
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        cache.files = [path: usage]
        cache.days = usage.days
        cache.lastScanUnixMs = 1000

        func save(_ value: CostUsageCache) -> CostUsageStoreBudgetResult {
            store.syncSaveCodexCache(
                value,
                calendar: calendar,
                requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"),
                skipIdenticalContent: true)
        }

        _ = save(cache)
        var reread = CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar)
        reread.lastScanUnixMs = 2000
        let holder = try SQLiteTestConnection(url: store.databaseURL)
        try holder.execute("BEGIN IMMEDIATE")
        try holder.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('save-holder', '1')")

        let blocked = save(reread)

        #expect(blocked.catchUpRequired)
        #expect(await store.rebuildCount == 0)
        #expect(CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar).lastScanUnixMs == 1000)

        var changed = reread
        changed.files[path]?.parsedBytes = 200
        changed.lastScanUnixMs = 2500
        let blockedFullSave = store.syncSaveCodexCache(
            changed,
            calendar: calendar,
            requestedScanWindow: (sinceKey: "2026-08-01", untilKey: "2026-08-01"))
        #expect(blockedFullSave.catchUpRequired)
        #expect(await store.fetchFile(path: path)?.parsedBytes == 100)
        #expect(CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar).lastScanUnixMs == 1000)

        try holder.execute("COMMIT")
        let retried = save(reread)
        #expect(!retried.catchUpRequired)
        #expect(CostUsageStoreAccess.read(cacheRoot: fixture.root, calendar: calendar).lastScanUnixMs == 2000)
    }

    @Test
    func `day aggregate inserts and reads by model`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let aggregate = Self.aggregate(day: "2026-08-01", model: "gpt-5.6-sol", scale: 1)

        #expect(await store.mergeDayAggregates([aggregate]))
        #expect(await store.fetchDayAggregates(sinceDay: "2026-08-01", untilDay: "2026-08-01") == [aggregate])
    }

    @Test
    func `per file aggregates replace and round trip`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        let first = Self.aggregate(day: "2026-08-01", model: "model-a", scale: 1)
        let replacement = Self.aggregate(day: "2026-08-02", model: "model-b", scale: 2)
        #expect(await store.upsertFile(file))
        #expect(await store.replaceFileDayAggregates(path: file.path, aggregates: [first]))
        #expect(await store.replaceFileDayAggregates(path: file.path, aggregates: [replacement]))

        #expect(await store.fetchFileDayAggregates(path: file.path) == [replacement])
    }

    @Test
    func `day aggregate merge adds every metric`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let first = Self.aggregate(day: "2026-08-01", model: "gpt-5.6-sol", scale: 1)
        let second = Self.aggregate(day: "2026-08-01", model: "gpt-5.6-sol", scale: 2)

        #expect(await store.mergeDayAggregates([first, second]))
        #expect(await store.fetchDayAggregates(sinceDay: "2026-08-01", untilDay: "2026-08-01") == [
            Self.aggregate(day: "2026-08-01", model: "gpt-5.6-sol", scale: 3),
        ])
    }

    @Test
    func `day aggregate range is inclusive and sorted`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let values = [
            Self.aggregate(day: "2026-08-03", model: "model-b", scale: 1),
            Self.aggregate(day: "2026-08-01", model: "model-a", scale: 1),
            Self.aggregate(day: "2026-08-02", model: "model-a", scale: 1),
        ]
        #expect(await store.mergeDayAggregates(values))

        let fetched = await store.fetchDayAggregates(sinceDay: "2026-08-01", untilDay: "2026-08-02")
        #expect(fetched.map(\.day) == ["2026-08-01", "2026-08-02"])
    }

    @Test
    func `negative aggregate delta subtracts prior contribution`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let first = Self.aggregate(day: "2026-08-01", model: "model-a", scale: 3)
        let delta = Self.aggregate(day: "2026-08-01", model: "model-a", scale: -1)
        #expect(await store.mergeDayAggregates([first, delta]))

        #expect(await store.fetchDayAggregates(sinceDay: "2026-08-01", untilDay: "2026-08-01") == [
            Self.aggregate(day: "2026-08-01", model: "model-a", scale: 2),
        ])
    }
}

extension CostUsageStoreTests {
    @Test
    func `fork lineage round trips typed and opaque state`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/child.jsonl", day: "2026-08-01")
        let lineage = Self.lineage(path: file.path)
        #expect(await store.upsertFile(file))

        #expect(await store.upsertForkLineage(lineage))
        #expect(await store.fetchForkLineage(path: file.path) == lineage)
    }

    @Test
    func `buffered lines round trip every retry kind`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/child.jsonl", day: "2026-08-01")
        #expect(await store.upsertFile(file))
        var expected: [CostUsageStoreBufferedLine] = []
        for (index, kind) in CostUsageStoreBufferedLineKind.allCases.enumerated() {
            let line = Self.bufferedLine(path: file.path, kind: kind, index: index)
            expected.append(line)
            #expect(await store.replaceBufferedLines(path: file.path, kind: kind, lines: [line]))
        }

        #expect(await store.fetchBufferedLines(path: file.path) == expected.sorted {
            $0.kind.rawValue < $1.kind.rawValue
        })
    }

    @Test
    func `buffer replacement is scoped by retry kind`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/child.jsonl", day: "2026-08-01")
        #expect(await store.upsertFile(file))
        let subagent = Self.bufferedLine(path: file.path, kind: .subagent, index: 1)
        let fork = Self.bufferedLine(path: file.path, kind: .unresolvedFork, index: 2)
        #expect(await store.replaceBufferedLines(path: file.path, kind: .subagent, lines: [subagent]))
        #expect(await store.replaceBufferedLines(path: file.path, kind: .unresolvedFork, lines: [fork]))

        #expect(await store.replaceBufferedLines(path: file.path, kind: .subagent, lines: []))
        #expect(await store.fetchBufferedLines(path: file.path) == [fork])
    }

    @Test
    func `discovery state round trips and clears`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let state = Self.discoveryState(paths: ["/a", "/b"])

        #expect(await store.setDiscoveryState(state))
        #expect(await store.fetchDiscoveryState() == state)
        #expect(await store.setDiscoveryState(nil))
        #expect(await store.fetchDiscoveryState() == nil)
    }

    @Test
    func `active lookback state round trips`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let state = CostUsageStoreLookbackState(
            scanSinceDay: "2026-07-01",
            rootPaths: ["/root"],
            nextDayByRoot: ["/root": "2026-07-10"],
            completedRootPaths: [],
            pendingFilePaths: ["/pending"],
            legacyRecursivePendingRootPaths: ["/legacy"])

        #expect(await store.setLookbackState(state))
        #expect(await store.fetchLookbackState() == state)
    }

    @Test
    func `scan metadata round trips`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let metadata = Self.metadata()

        #expect(await store.setMetadata(metadata))
        #expect(await store.fetchMetadata() == metadata)
    }

    @Test
    func `terminal accumulator round trips all state`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        let accumulator = Self.accumulator(path: file.path)
        #expect(await store.upsertFile(file))

        #expect(await store.upsertAccumulator(accumulator))
        #expect(await store.fetchAccumulator(path: file.path) == accumulator)
    }
}

extension CostUsageStoreTests {
    @Test
    func `full snapshot reads every table from one transaction`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        let token = Self.snapshot(path: file.path, eventIndex: 0)
        let aggregate = Self.aggregate(day: "2026-08-01", model: "model-a", scale: 1)
        let lineage = Self.lineage(path: file.path)
        let line = Self.bufferedLine(path: file.path, kind: .subagent, index: 0)
        let discovery = Self.discoveryState(paths: [file.path])
        let lookback = CostUsageStoreLookbackState(
            scanSinceDay: "2026-08-01",
            rootPaths: ["/root"],
            nextDayByRoot: [:],
            completedRootPaths: [],
            pendingFilePaths: [],
            legacyRecursivePendingRootPaths: [])
        let accumulator = Self.accumulator(path: file.path)
        let metadata = Self.metadata()
        #expect(await store.upsertFile(file))
        #expect(await store.appendTokenSnapshots([token]))
        #expect(await store.replaceFileDayAggregates(path: file.path, aggregates: [aggregate]))
        #expect(await store.mergeDayAggregates([aggregate]))
        #expect(await store.upsertForkLineage(lineage))
        #expect(await store.replaceBufferedLines(path: file.path, kind: .subagent, lines: [line]))
        #expect(await store.setDiscoveryState(discovery))
        #expect(await store.setLookbackState(lookback))
        #expect(await store.upsertAccumulator(accumulator))
        #expect(await store.setMetadata(metadata))

        let snapshot = await store.readSnapshot()
        #expect(snapshot == CostUsageStoreSnapshot(
            metadata: metadata,
            files: [file],
            tokenSnapshots: [token],
            fileDayAggregates: [CostUsageStoreFileDayAggregate(path: file.path, aggregate: aggregate)],
            dayAggregates: [aggregate],
            forkLineage: [lineage],
            bufferedLines: [line],
            discoveryState: discovery,
            lookbackState: lookback,
            accumulators: [accumulator]))
    }

    @Test
    func `report readback includes metadata and bounded aggregates`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let metadata = Self.metadata()
        let inside = Self.aggregate(day: "2026-08-02", model: "model-a", scale: 1)
        let outside = Self.aggregate(day: "2026-07-31", model: "model-a", scale: 1)
        #expect(await store.setMetadata(metadata))
        #expect(await store.mergeDayAggregates([inside, outside]))

        #expect(await store.readReport(sinceDay: "2026-08-01", untilDay: "2026-08-03") ==
            CostUsageStoreReport(metadata: metadata, aggregates: [inside]))
    }

    @Test
    func `database persists across store instances`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/a.jsonl", day: "2026-08-01")
        #expect(await first.upsertFile(file))
        let second = CostUsageStore(cacheRoot: fixture.root)

        #expect(await second.fetchFile(path: file.path) == file)
        #expect(await second.rebuildCount == 0)
    }
}

extension CostUsageStoreTests {
    private static let testedPredecessorParserHashes = [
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
        "8f0b529415c14241",
        "c691a29608ce5462",
        "43b2792388791835",
        "8731babb9b71b705", // Compact identities are derived from the stored full text on read.
        "2fc46f9d7e550265", // 0.88.1: packing Claude rows leaves the Codex ledger unchanged.
        "d5968757e14c0c1c", // Reading new sessions first keeps existing requests, queues and reports.
        "793ac719ff9f42b9", // Sharing the decoded price catalog leaves the ledger unchanged.
        "0b6b97f655230b83", // Report projection changes preserve native rows and retained reports.
        "7457803cf546683f", // Shared scanner accounting preserves native rows and retained reports.
        "119fd7ab8773d0c9", // The main branch before ledger relocation used the same parsed rows.
        "f3b3b3fcfc6a655f", // The original migration build differs only in scanner comments.
        "fdcd97c9a8fb5f9d", // File identity and pricing path changes keep parsed rows and reports.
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
        "697b988ae1344634", // Cursor pricing branch before merging main; preserve native rows and checkpoints.
        "0e253ad335df6daa", // Preserve rows and checkpoints when adopting native Ultrafast pricing.
        "51f8655d53d65b3d", // Current main before Terra and Luna Fast repricing.
        "ad011f05e9ab733a", // Released in 0.84.0; retain history while recalculating Fast prices.
        "2dc85fe95af0aa95", // Preserve project-accumulation caches when combined with linked-root discovery.
        "5454415c8ea2ce7b", // Linked-root discovery preserves native rows, checkpoints, and report totals.
        "6b42e42bafad1922", // Project accumulation preserves native rows and retained report totals.
        "f98b2d0afc00443c", // Corrected revision-14 reports survive the identified-pricing export change.
        "0ef5e15cc00e8e25", // Current main before resumed-tier and Fast pricing correction.
        "5a57546c60494379", // Home-scoped main before archived-row retention.
        "e5909f60274b2c47", // Home scoping preserves the released rows and scan checkpoints.
        "4e1358d00a4a47b5", // Current main before the optional local-history source.
        "54a95e8fe7bd6ee9", // Selected-session inspection before checkpoint validation.
        "455876ace937d42a", // Current main before selected-session detail reads.
        "4feea9e203d85529", // Previous inspector build; request details were never persisted.
        "fc698834d6329beb", // Before opt-in request observation; saved rows and cursors are unchanged.
        "f406dae284de4a55", // Current main before the Auto-review creator-account reparse.
        "379b799bb4b91683", // Current main before on-demand tool inspection.
        "7ce21041b7a36242", // Prior tool inspection build before upstream process cleanup.
        "0d8f9504f8e63d0f", // Current main before on-demand tool inspection.
        "c0f8e9be04d824c2", // Timing before supplied start timestamps were validated.
        "89c0662767e633ea", // Upstream row-string sharing before timing.
        "e1088fb29c221187", // Timing before value-preserving row-string sharing.
        "7ff985e81e281a11", // Upstream accounting before timing.
        "865cef15206ea5c0", // Advanced timing before upstream accounting correction.
        "d35c9fb00bee059b", // Initial timing before upstream accounting correction.
        "ed735dc27ffa70d9", // Current release before session-tier evidence.
        "99d920977063318a", // Scheduling diagnostics retain history and checkpoints.
        "029fe80aa98f27e8", // Before the shared JSON fallback.
        "c61aebb9cf043a72", // Previous request-ledger revision.
        "4a4c4ef34ce6f037", // Before request-ledger accounting.
        // Orphan-fork scheduling preserves parsed rows, replay buffers, and scan checkpoints.
        "04a6361469a4ff77", // Released in 0.70.0; adoption must not rebuild stalled histories.
        "98de5f52231e524e", // Released in 0.68.0.
        "9972dad7f7aeff21", // Before direct-fork baseline corrections.
        "03e43d1217789d16",
        "4dd9e5769818370a", // Before Linux Priority trace support.
        "50813ce2a3edfdc7", // Released in 0.63.0.
        "865a444e01b818f1", // Released in 0.62.0.
        "6a4df886696f4ab5",
        "6d48baf0ed980828", // Released in 0.60.5.
        "c2ac37e84074d2b2",
        "710f475c3d1cfb61", // Released in 0.60.4.
        "aa57b010b3c0bee4",
        "aef0df6c73f8052c",
        "4969a789db679c93", // Released in 0.58.0.
        "c4fa7db2cf54bc41",
        "ca4bc3875600536f",
        "7f00691fa96c78d1",
        "9ca89383b9957b07",
        "ba2eca901de4c53d",
        "9547dc9d7b7675f6", // Released in 0.56.7.
        "2590d36e1cc4a2ea",
        "edd0a6ad56c0e4e7",
        "f043ae98075c8e4d",
        "e3fca1e6d81137d6",
        "e0b0319de43e22d7",
        "7e293e8fc9e25700",
        "494eee446bb2e5f9",
        "6366caa15c925349",
        "3f88178bf03ad704",
        "a47b70abaf8ad86c",
        "d9542d1ef3ce1875",
        "4a593b5d59c7bcf3",
        "b77d4ec72e14ea63",
        "cfd84d13ad7d4cfa",
        "c6c46a376ba16304",
        "55f640e6bb0ccba4",
        "21f10143afe00c55",
        "f8577be489f4c13d",
        "d9a91f31d0addc15",
        "7b1b44d62a411215",
    ]

    @Test(arguments: [0.04, 0.05], [1, 2])
    func `adoption reconciles a retained day before comparing new Codex usage`(
        small: Double,
        perMillisecond: Int) async throws
    {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let hash = "51b6e86bcd8ce341" // v0.88.3
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion,
                parserHash: hash),
            parserHash: hash)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 12)))
        let yesterday = now.addingTimeInterval(-86400)
        let range = CostUsageScanner.CostUsageDayRange(since: yesterday, until: now, calendar: calendar)
        let charges = Array(repeating: 100.0, count: 100) + Array(repeating: small, count: 2000)
        let legacy = charges.reduce(0, +)
        let corrected = 10000 + 2000 * small
        #expect(abs(legacy - corrected) > 1e-9)
        let tokens = charges.count * 1000
        var aggregate = CostUsageStoreDayAggregate.zero(day: range.untilKey, model: "test-model")
        aggregate.requestCount = Int64(charges.count)
        aggregate.inputTokens = Int64(tokens)
        aggregate.authoritativeCostNanos = Int64(corrected * CostUsageScanner.costScale)
        var routed = CostUsageStoreDayAggregate.zero(day: range.untilKey, model: "opencode-go/test-model")
        routed.inputTokens = 1
        routed.requestCount = 1
        #expect(await predecessor.mergeDayAggregates([aggregate, routed]))
        let slices = CostUsageScanner.sortedQuotaSlices(charges.enumerated().map { index, cost in
            var totals = CostUsageTemporalTotals()
            totals.add(totalTokens: 1000, costUSD: cost)
            return (now.addingTimeInterval(Double(index / perMillisecond)), totals)
        })
        let earlier = Self.billedDay(date: range.sinceKey, tokens: 7, cost: 3.25)
        func report(_ tokens: Int, _ amount: Double) -> CostUsageDailyReport {
            let days = [earlier, Self.billedDay(date: range.untilKey, tokens: tokens, cost: amount)]
            return CostUsageDailyReport(
                data: days,
                summary: CostUsageDailyReport.summary(for: days),
                quotaSlices: slices)
        }
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        var retained = try #require(CostUsageCodexPreviousReport(
            report: report(tokens, legacy),
            cache: CostUsageCache(
                lastScanUnixMs: metadata.lastScanUnixMs,
                timeZoneIdentifier: metadata.timeZoneIdentifier,
                roots: metadata.rootMtimes),
            reportSinceKey: range.sinceKey,
            reportUntilKey: range.untilKey))
        retained.isPartial = true
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        #expect(await predecessor.setMetadata(metadata))
        // Another home with unreadable metadata must not cause the whole database to be rebuilt.
        try SQLiteTestConnection.execute(
            at: fixture.databaseURL,
            sql: "INSERT INTO scan_metadata(home, id, payload) VALUES ('other-home', 1, X'7B7D')")

        let current = CostUsageStore(cacheRoot: fixture.root)
        let adopted = await current.fetchMetadata()
        let prior = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        #expect(await current.rebuildCount == 0)
        #expect(adopted.processedBytes == metadata.processedBytes)
        #expect(adopted.catchUpPending)
        #expect(prior.data.first == retained.data.first)
        #expect(prior.data.last?.costUSD == corrected)
        #expect(prior.summary?.totalCostUSD == corrected + 3.25)
        #expect(prior.quotaSlices == retained.quotaSlices)
        let next = prior.advancing(with: report(tokens + 1000, corrected + 1e-9), range: range, updatedAt: 200)
        #expect(next.data.last?.totalTokens == tokens + 1000)
        #expect(next.isPartial == true)
        #expect(prior.advancing(with: report(tokens + 1000, corrected - 1e-9), range: range, updatedAt: 200) == prior)
        func snapshot(_ value: CostUsageCodexPreviousReport) -> CostUsageTokenSnapshot {
            CostUsageFetcher.tokenSnapshot(
                from: value.report(in: range),
                now: now,
                calendar: calendar,
                historyCoverageIsEstablished: false,
                historyScanIsPartial: true)
        }
        #expect(snapshot(next).advancesCodexSubtotal(from: snapshot(prior)))
    }

    enum VendorReplayCase: CaseIterable {
        case grouped, hourly, sameHourAppend, nextHourAppend, changedHour, incompleteHour, missingRecentSlices

        case mixed, changedMixed, earlierPath, splitTimestamp, includedReview, hourlyReview, lostAccount

        var review: Bool {
            self == .includedReview || self == .hourlyReview || self == .lostAccount
        }

        var separateAppend: Bool {
            self == .earlierPath || self == .splitTimestamp
        }

        func addReview(to cache: inout CostUsageCache, day: String, start: Date, appending: Bool) {
            guard self.review else { return }
            let reviewer = "codex-auto-review"
            cache.days[day]?[reviewer] = [1000, 0, 0]
            cache.files["/synthetic/review.jsonl"] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: 100,
                size: 10,
                days: [day: [reviewer: [1000, 0, 0]]],
                parsedBytes: 10,
                sessionId: "review",
                codexSession: .init(hasCreatorAccount: self != .lostAccount || !appending),
                codexRows: [.init(
                    day: day,
                    model: reviewer,
                    turnID: "review",
                    eventIndex: 0,
                    timestampUnixMs: Int64(start.timeIntervalSince1970 * 1000) + 2500,
                    input: 1000,
                    cached: 0,
                    output: 0,
                    pricingModel: "gpt-5.4",
                    pricingMode: "priority")],
                codexScanComplete: true)
        }

        var mixedPricing: Bool {
            self == .mixed || self == .changedMixed
        }

        var prices: [Double] {
            if self.mixedPricing {
                return Array(repeating: 6.0, count: 1670)
                    + Array(repeating: 1000 * 3e-5, count: self == .changedMixed ? 1528 : 3000)
            }
            return Array(repeating: 100.0, count: 100) + Array(repeating: 0.04, count: 2000)
                + (self == .grouped ? [4600.000000002] : [])
        }

        func knownCost(at index: Int, amount: Double) -> Int64? {
            if self == .changedMixed, index == 0 { return 5_999_999_999 }
            if self.mixedPricing, index >= 1670, amount > 1e-9 { return nil }
            return Int64((amount * CostUsageScanner.costScale).rounded())
        }

        var hourly: Bool {
            self != .grouped && self != .missingRecentSlices && self != .includedReview && self != .lostAccount
        }

        var committed: Bool {
            self == .sameHourAppend || self == .nextHourAppend || self.separateAppend || self.review
        }
    }

    @Test(arguments: VendorReplayCase.allCases)
    func `vendor adoption verifies grouped and hourly charges before advancing the saved report`(
        scenario: VendorReplayCase) async throws
    {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kathmandu"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 12)))
        let end = start.addingTimeInterval(scenario.hourly ? 80 * 86400 : 0)
        let range = CostUsageScanner.CostUsageDayRange(since: start, until: end, calendar: calendar)
        let day = range.sinceKey
        let model = scenario.mixedPricing ? "gpt-5.4-pro" : "test-model"
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        metadata.scanUntilDay = range.untilKey
        let prices = scenario.prices
        let old = prices.reduce(0, +)
        let corrected: Double = switch scenario {
        case .mixed: 10110
        case .changedMixed: 10065.839999999
        case .grouped: 14680.000000002
        default: 10080
        }
        let tokens = (prices.count + (scenario.review ? 1 : 0)) * 1000
        if !scenario.mixedPricing {
            #expect(old == (scenario == .grouped ? 14680.000000003747 : 10080.000000001746))
        }
        func cache(appending: Bool) -> CostUsageCache {
            let amounts = prices + (appending ? [1e-9] : [])
            var rows = amounts.enumerated().map { index, amount in
                let appendTime = scenario == .splitTimestamp ? 2099 : 3000
                let offset = index == prices.count ? (scenario == .nextHourAppend ? 3_600_000 : appendTime) : min(
                    index,
                    2099)
                return CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: index,
                    timestampUnixMs: Int64(start.timeIntervalSince1970 * 1000) + Int64(offset),
                    input: 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: scenario.knownCost(at: index, amount: amount),
                    pricingMode: "standard")
            }
            var cache = CostUsageCache(timeZoneIdentifier: metadata.timeZoneIdentifier, roots: metadata.rootMtimes)
            cache.days = [day: [model: [rows.count * 1000, 0, 0]]]
            if scenario.separateAppend, appending {
                let added = rows.removeLast()
                cache.files["/synthetic/append.jsonl"] = CostUsageScanner.makeFileUsage(
                    mtimeUnixMs: 110,
                    size: 10,
                    days: [day: [model: [1000, 0, 0]]],
                    parsedBytes: 10,
                    sessionId: "append",
                    codexRows: [added],
                    codexScanComplete: true)
            }
            scenario.addReview(to: &cache, day: day, start: start, appending: appending)
            cache.files["/synthetic/vendor.jsonl"] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: 100,
                size: 100,
                days: [day: [model: [rows.count * 1000, 0, 0]]],
                parsedBytes: 50,
                sessionId: "vendor",
                codexRows: rows,
                codexScanComplete: false)
            return cache
        }
        func report(_ cache: CostUsageCache) -> CostUsageDailyReport {
            CostUsageScanner.buildCodexReportFromCache(
                cache: cache, range: range, modelsDevCatalog: ModelsDevCatalog(providers: [:]), customPricing: .empty)
        }
        let original = cache(appending: false)
        let appended = cache(appending: true)
        let billed = report(original)
        #expect(billed.data.first?.costUSD == corrected)
        #expect(billed.hourly.count == 1)
        #expect(billed.quotaSlices.count == (scenario.hourly ? 0 : (scenario.review ? 2101 : 2100)))
        if scenario == .grouped {
            var sum = CostUsageScanner.CodexRowCostBreakdown.CostSum()
            for price in billed.quotaSlices.compactMap(\.costUSD) {
                sum.add(price)
            }
            #expect(sum.value == 14680.000000001999)
        }
        var retained = try #require(CostUsageCodexPreviousReport(
            report: billed, cache: original, reportSinceKey: day, reportUntilKey: range.untilKey))
        retained.data[0].costUSD = old
        let vendor = try #require(retained.data[0].modelBreakdowns?.firstIndex { $0.modelName == model })
        retained.data[0].modelBreakdowns?[vendor].costUSD = old
        retained.summary?.totalCostUSD = old
        if scenario == .changedHour { retained.hourly?[0].costUSD = old - 1e-9 }
        if scenario == .changedMixed {
            let replayed = prices.dropFirst().reduce(5.999999999, +)
            #expect(replayed == 10065.84)
            // Mixing vendor and estimated rows during replay would hide the changed first charge.
            retained.hourly?[0].costUSD = 10065.84
        }
        if scenario == .incompleteHour { retained.hourly?[0].costIsComplete = false }
        if scenario == .missingRecentSlices { retained.quotaSlices = nil }
        let hash = scenario == .grouped ? "51b6e86bcd8ce341" : "f73e4ddd891a7e1f"
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion, parserHash: hash),
            parserHash: hash)
        _ = predecessor.syncSaveCodexCache(
            scenario.committed ? appended : original,
            calendar: calendar,
            requestedScanWindow: (sinceKey: day, untilKey: range.untilKey))
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        #expect(await predecessor.setMetadata(metadata))
        let current = CostUsageStore(cacheRoot: fixture.root)
        let adopted = await current.fetchMetadata()
        let prior = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        #expect(adopted.catchUpPending)
        #expect(await current.rebuildCount == 0)
        if [.changedHour, .incompleteHour, .missingRecentSlices, .changedMixed, .splitTimestamp, .lostAccount]
            .contains(scenario)
        {
            #expect(prior == retained)
            return
        }
        // Round once from the exact nanodollar ledger, as the report does.
        let appendedCost = scenario == .grouped ? 14680.000000003 : corrected + 1e-9
        #expect(prior.data.first?.costUSD == (scenario.committed ? appendedCost : corrected))
        if scenario.committed {
            #expect(prior.data.first?.totalTokens == tokens + 1000)
            if scenario.review {
                let models = try #require(prior.data.first?.modelBreakdowns)
                #expect(models.first { $0.modelName == "codex-auto-review" }?.costUSD == 0)
            }
            #expect(prior.hourly?.count == (scenario == .nextHourAppend ? 2 : 1))
        }
        let next = prior.advancing(with: report(appended), range: range, updatedAt: 200)
        #expect(next.data.first?.totalTokens == tokens + 1000)
        #expect(next.summary?.totalCostUSD == appendedCost)
        #expect(next.isPartial == true)
        if scenario.hourly { #expect(next.quotaSlices?.isEmpty != false) }
    }

    enum PartialVendorDay: CaseIterable {
        case separate, sharedTimestamp, hourly, sharedStore, both, unpricedAppend, priorParser
        case unknownRate, reclassifiedAsFree, wrongCount, missingFlag, missingHourFlag, movedGap, lowerCharge,
             swappedFree

        var hasGap: Bool {
            self != .sharedStore
        }

        var openCode: Bool {
            self == .sharedStore || self == .both
        }

        var invalid: Bool {
            [.reclassifiedAsFree, .wrongCount, .missingFlag, .missingHourFlag, .movedGap, .lowerCharge, .swappedFree]
                .contains(self)
        }

        func rows(day: String, model: String, stamp: Int64, appending: Bool) -> [CostUsageScanner.CodexUsageRow] {
            let prices = VendorReplayCase.hourly.prices
            var rows = prices.enumerated().map { index, price in
                CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: index,
                    timestampUnixMs: stamp + Int64(index),
                    input: 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: Int64((price * 1e9).rounded()),
                    pricingMode: "standard")
            }
            if self.hasGap {
                let separateModel = self == .unknownRate || self == .swappedFree
                let missing = CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: separateModel ? "test-unpriced-model" : model,
                    turnID: nil,
                    eventIndex: rows.count,
                    timestampUnixMs: stamp +
                        (self == .sharedTimestamp ? 2099 : self == .missingHourFlag ? 3_600_000 : 2500),
                    input: 1000,
                    cached: 0,
                    output: 0,
                    unpricedTokens: separateModel ? nil : 1000,
                    pricingMode: "standard")
                rows.append(missing)
            }
            if self == .swappedFree {
                // The timestamp, known cost and number of missing prices stay the same across the swap.
                if appending { rows[prices.count].knownCostNanos = 0 }
                rows.append(.init(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: rows.count,
                    timestampUnixMs: stamp + 2500,
                    input: 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: appending ? nil : 0,
                    unpricedTokens: appending ? 1000 : nil,
                    pricingMode: "standard"))
            }
            if appending {
                if self == .reclassifiedAsFree {
                    rows[prices.count].knownCostNanos = 0
                    rows[prices.count].unpricedTokens = nil
                }
                if self == .movedGap {
                    rows[prices.count].knownCostNanos = rows[0].knownCostNanos
                    rows[prices.count].unpricedTokens = nil
                    rows[0].knownCostNanos = nil
                    rows[0].unpricedTokens = 1000
                }
                if self == .lowerCharge { rows[0].knownCostNanos = 99_999_999_999 }
                rows.append(.init(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: rows.count,
                    timestampUnixMs: stamp + 3000,
                    input: 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: self == .unpricedAppend ? nil : 1,
                    unpricedTokens: self == .unpricedAppend ? 1000 : nil,
                    pricingMode: "standard"))
            }
            return rows
        }
    }

    @Test(arguments: PartialVendorDay.allCases)
    func `adoption preserves missing prices and excludes OpenCode from native totals`(
        scenario: PartialVendorDay) async throws
    {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 12)))
        let hourly = scenario == .hourly || scenario == .missingHourFlag
        let end = hourly ? start.addingTimeInterval(80 * 86400) : start
        let range = CostUsageScanner.CostUsageDayRange(since: start, until: end, calendar: calendar)
        let day = range.sinceKey
        let stamp = Int64(start.timeIntervalSince1970 * 1000)
        let model = "gpt-5.4"
        let source = "/synthetic/opencode"
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        metadata.scanUntilDay = range.untilKey
        let prices = VendorReplayCase.hourly.prices
        let old = prices.reduce(0, +)
        let originalTokens = (prices.count + (scenario.hasGap ? 1 : 0)) * 1000

        func cache(appending: Bool) -> CostUsageCache {
            let rows = scenario.rows(day: day, model: model, stamp: stamp, appending: appending)
            var cache = CostUsageCache(timeZoneIdentifier: metadata.timeZoneIdentifier, roots: metadata.rootMtimes)
            cache.days = CostUsageScanner.codexFileDays(rows: rows)
            cache.files["/synthetic/vendor.jsonl"] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: stamp,
                size: 100,
                days: cache.days,
                parsedBytes: 50,
                sessionId: "native",
                codexRows: rows,
                codexScanComplete: false)
            if appending, scenario.openCode {
                cache.files[source] = CostUsageScanner.makeFileUsage(
                    mtimeUnixMs: stamp,
                    size: 50,
                    days: [day: [model: [1000, 0, 0]]],
                    parsedBytes: 50,
                    sessionId: "other",
                    codexRows: [rows[0]],
                    codexScanComplete: true)
                cache.days[day]?[model]?[0] += 1000
            }
            return cache
        }

        let original = cache(appending: false)
        let billed = CostUsageScanner.buildCodexReportFromCache(
            cache: original, range: range, modelsDevCatalog: ModelsDevCatalog(providers: [:]), customPricing: .empty)
        var retained = try #require(CostUsageCodexPreviousReport(
            report: billed, cache: original, reportSinceKey: day, reportUntilKey: range.untilKey))
        #expect(retained.data[0].unpricedRequestCount == (scenario.hasGap ? 1 : nil))
        retained.data[0].costUSD = old
        let index = try #require(retained.data[0].modelBreakdowns?.firstIndex { $0.modelName == model })
        retained.data[0].modelBreakdowns?[index].costUSD = old
        retained.summary?.totalCostUSD = old
        if scenario == .wrongCount { retained.data[0].unpricedRequestCount = 2 }
        if scenario == .missingFlag { retained.quotaSlices?[prices.count].costIsComplete = true }
        if scenario == .missingHourFlag { retained.hourly?[1].costIsComplete = true }
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        let hash = scenario == .priorParser ? "b29c97211aca8d49" : "51b6e86bcd8ce341"
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion, parserHash: hash),
            parserHash: hash)
        _ = predecessor.syncSaveCodexCache(
            cache(appending: scenario != .priorParser),
            calendar: calendar,
            requestedScanWindow: (sinceKey: day, untilKey: range.untilKey))
        if scenario.openCode {
            var file = try #require(await predecessor.fetchFile(path: source))
            file.scanState.source = .opencodeLocalHistory
            #expect(await predecessor.upsertFile(file))
        }
        #expect(await predecessor.setMetadata(metadata))
        let current = CostUsageStore(cacheRoot: fixture.root)
        let adopted = await current.fetchMetadata()
        let prior = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        #expect(adopted.catchUpPending)
        #expect(await current.rebuildCount == 0)
        let reopened = CostUsageStore(cacheRoot: fixture.root)
        #expect(await reopened.fetchMetadata().previousReportPayload == adopted.previousReportPayload)
        if scenario.invalid {
            #expect(prior.data == retained.data)
            return
        }
        if scenario == .unpricedAppend || scenario == .priorParser {
            #expect(prior.data.first?.totalTokens == originalTokens)
            #expect(prior.data.first?.costUSD == 10080)
            #expect(prior.data.first?.unpricedRequestCount == 1)
            return
        }
        let entry = try #require(prior.data.first)
        #expect(entry.totalTokens == originalTokens + 1000)
        #expect(entry.costUSD == 10080.000000001)
        #expect(prior.summary?.totalCostUSD == entry.costUSD)
        #expect(entry.unpricedRequestCount == (scenario.hasGap ? 1 : nil))
        #expect(entry.pricedRequestCount == (scenario.hasGap ? 2101 : nil))
        #expect(prior.hourly?.first?.costIsComplete == !scenario.hasGap)
        if scenario.hasGap, !hourly {
            let missing = try #require(prior.quotaSlices?.filter { $0.costIsComplete == false })
            #expect(missing.count == 1)
            #expect(missing.first?.costUSD == (scenario == .sharedTimestamp ? 0.04 : nil))
        }
        if scenario.openCode {
            let snapshot = await current.readSnapshot()
            #expect(snapshot.dayAggregates.first?.inputTokens == Int64(originalTokens + 2000))
            let hasOpenCode = snapshot.files.contains(where: \.belongsToOpenCodeLocalHistory)
            #expect(hasOpenCode)
        }
    }

    enum RetainedEstimateCase {
        case matching, matchingGroup, groupedVendorFee, offsettingPrices, shiftedTimestamp, duplicateTimestamp
        case unpricedAppend, unpricedAppendWithChangedHistory
        case longDay, reorderedGroup, changedGroup, singleMillisecond, changedSingleMillisecond
        case twoGroups, ambiguousGroup, ambiguousSessions

        var reordered: Bool {
            self == .reorderedGroup || self == .changedGroup
        }

        var single: Bool {
            self == .singleMillisecond || self == .changedSingleMillisecond
                || self == .ambiguousGroup || self == .ambiguousSessions
        }

        var unpriced: Bool {
            self == .unpricedAppend || self == .unpricedAppendWithChangedHistory
        }

        var smallCount: Int {
            self == .longDay ? 20000 : 3000
        }

        var count: Int {
            1670 + self.smallCount
        }

        var tokens: Int {
            1670 * 200_000 + self.smallCount * 1000 + (self == .groupedVendorFee ? 1000 : 0)
        }

        func cache(
            day: String,
            start: Int64,
            metadata: CostUsageStoreMetadata,
            appending: Bool) -> CostUsageCache
        {
            let model = "gpt-5.4-pro"
            var rows = (0..<self.count).map { index in
                let separate = self.reordered && (1670...1671).contains(index)
                let shared = self.single || separate || (self == .matchingGroup && index == 1)
                    || (self == .twoGroups && index < self.count - 1)
                return CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: separate ? 0 : index,
                    timestampUnixMs: start + Int64(shared ? 0 : index),
                    input: index < 1670 ? 200_000 : 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: self == .ambiguousSessions && index == 0 ? 5_999_999_999 : nil,
                    pricingMode: "standard")
            }
            if self == .groupedVendorFee {
                rows.append(.init(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: rows.count,
                    timestampUnixMs: start + 4669,
                    input: 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: 4_600_000_000_002,
                    pricingMode: "standard"))
            }
            var models = [model: [self.tokens, 0, 0]]
            if appending {
                let extra = self.unpriced ? "test-unpriced-model" : model
                rows.append(.init(
                    day: day,
                    model: extra,
                    turnID: nil,
                    eventIndex: rows.count,
                    timestampUnixMs: start + Int64(self.count),
                    input: 1000,
                    cached: 0,
                    output: 0,
                    knownCostNanos: self.unpriced ? nil : 1,
                    pricingMode: "standard"))
                models[extra, default: [0, 0, 0]][0] += 1000
            }
            let days = [day: models]
            var cache = CostUsageCache(timeZoneIdentifier: metadata.timeZoneIdentifier, roots: metadata.rootMtimes)
            cache.days = days
            if self.reordered {
                // Sorted file paths replay the $6 request before the two $0.03 requests.
                for session in ["small-a", "small-b"] {
                    let row = rows.remove(at: 1670)
                    cache.files["/synthetic/\(session).jsonl"] = CostUsageScanner.makeFileUsage(
                        mtimeUnixMs: start,
                        size: 100,
                        days: [day: [model: [1000, 0, 0]]],
                        parsedBytes: 100,
                        sessionId: session,
                        codexRows: [row],
                        codexScanComplete: true)
                }
                models[model]?[0] -= 2000
            }
            if self == .ambiguousSessions {
                let tail = (self.count - 1530)..<self.count
                cache.files["/synthetic/small.jsonl"] = CostUsageScanner.makeFileUsage(
                    mtimeUnixMs: start,
                    size: 100,
                    days: [day: [model: [1_530_000, 0, 0]]],
                    parsedBytes: 100,
                    sessionId: "small",
                    codexRows: Array(rows[tail]),
                    codexScanComplete: true)
                rows.removeSubrange(tail)
                models[model]?[0] -= 1_530_000
            }
            cache.files["/synthetic/estimates.jsonl"] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: start,
                size: 100,
                days: [day: models],
                parsedBytes: 50,
                sessionId: "estimates",
                codexRows: rows,
                codexScanComplete: false)
            return cache
        }
    }

    @Test(
        arguments: ["51b6e86bcd8ce341", "44e91865a734cc24", "a6e039c17642a340"],
        [
            RetainedEstimateCase.matching, .matchingGroup, .groupedVendorFee, .offsettingPrices,
            .shiftedTimestamp, .duplicateTimestamp, .unpricedAppend, .unpricedAppendWithChangedHistory,
        ])
    func `adoption verifies native estimates before publishing additional tokens`(
        hash: String,
        evidence: RetainedEstimateCase) async throws
    {
        try await self.verifyRetainedEstimate(hash: hash, evidence: evidence)
    }

    @Test(arguments: [
        RetainedEstimateCase.longDay, .reorderedGroup, .changedGroup, .singleMillisecond, .changedSingleMillisecond,
        .twoGroups, .ambiguousGroup, .ambiguousSessions,
    ])
    func `adoption distinguishes accumulated rounding from a changed millisecond charge`(
        evidence: RetainedEstimateCase) async throws
    {
        try await self.verifyRetainedEstimate(hash: "af2d40d27487f437", evidence: evidence)
    }

    private func verifyRetainedEstimate(hash: String, evidence: RetainedEstimateCase) async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 12)))
        let range = CostUsageScanner.CostUsageDayRange(since: now, until: now, calendar: calendar)
        let day = range.sinceKey
        let start = Int64(now.timeIntervalSince1970 * 1000)
        let groupedFee = evidence == .groupedVendorFee
        let count = evidence.count
        let tokens = evidence.tokens
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        func report(_ cache: CostUsageCache) -> CostUsageDailyReport {
            CostUsageScanner.buildCodexReportFromCache(
                cache: cache, range: range, modelsDevCatalog: ModelsDevCatalog(providers: [:]), customPricing: .empty)
        }
        let original = evidence.cache(day: day, start: start, metadata: metadata, appending: false)
        let billed = report(original)
        let groups = switch evidence {
        case .twoGroups: 2
        case .matchingGroup: count - 1
        case .reorderedGroup, .changedGroup: count - 2
        default: evidence.single ? 1 : count
        }
        #expect(billed.quotaSlices.count == groups)
        // v0.88.3 added individual requests before merging timestamps.
        let prices = Array(repeating: 6.0, count: 1670) + Array(repeating: 1000 * 3e-5, count: evidence.smallCount)
        let old: Double
        if evidence == .ambiguousSessions {
            // The small session came first in the report. Replaying it last hides a one-nanodollar decrease.
            old = prices.dropLast(1530).reduce(prices.suffix(1530).reduce(0, +), +)
            let replayed = prices.dropFirst().reduce(5.999999999, +)
            #expect(old == 10110.000000000964)
            #expect(replayed == old)
        } else {
            old = prices.reduce(0, +) + (groupedFee ? 4600.000000002 : 0)
        }
        let corrected = try #require(billed.data.first?.costUSD)
        let appended = evidence.cache(day: day, start: start, metadata: metadata, appending: true)
        let updated = report(appended)
        if evidence == .longDay {
            #expect(old == 10620.000000013097)
            #expect(corrected == 10620)
            #expect(updated.data.first?.costUSD == 10620.000000001)
        }
        if groupedFee {
            var grouped = CostUsageScanner.CodexRowCostBreakdown.CostSum()
            for price in billed.quotaSlices.compactMap(\.costUSD) {
                grouped.add(price)
            }
            #expect(abs(grouped.value - corrected) == corrected.ulp)
            #expect(corrected == 14710.000000002)
            #expect(updated.data.first?.costUSD == 14710.000000003)
        }
        if evidence.unpriced {
            #expect(updated.data.first?.unpricedRequestCount == 1)
            #expect(updated.data.first?.costUSD == 10110)
        }
        #expect(try old - #require(updated.data.first?.costUSD) > 0.5e-9)
        var retained = try #require(CostUsageCodexPreviousReport(
            report: billed, cache: original, reportSinceKey: day, reportUntilKey: day))
        retained.data[0].costUSD = old
        retained.data[0].modelBreakdowns?[0].costUSD = old
        retained.summary?.totalCostUSD = old
        switch evidence {
        case .matching, .matchingGroup, .groupedVendorFee, .unpricedAppend, .longDay: break
        case .reorderedGroup, .changedGroup:
            // The original report merged the small sessions first. Its sum differs by one ULP.
            let saved = [0.03, 0.03, 6.0].reduce(0, +)
            let replayed = [6.0, 0.03, 0.03].reduce(0, +)
            #expect(saved == 6.06)
            #expect(replayed - saved == saved.ulp)
            retained.quotaSlices?[0].costUSD = saved + (evidence == .changedGroup ? 1e-9 : 0)
        case .singleMillisecond, .changedSingleMillisecond, .ambiguousSessions:
            retained.quotaSlices?[0].costUSD = old + (evidence == .changedSingleMillisecond ? 1e-9 : 0)
        case .twoGroups:
            // Adding the two saved groups reproduces the old daily error exactly.
            let first = prices.dropLast().reduce(0, +)
            retained.quotaSlices?[0].costUSD = first
            let last = try #require(retained.quotaSlices?.last?.costUSD)
            #expect(first + last == old)
        case .ambiguousGroup:
            // Reordering thousands of requests can conceal a genuine nanodollar change.
            let saved = old.nextUp
            #expect(saved - old == old.ulp)
            retained.quotaSlices?[0].costUSD = saved
        case .offsettingPrices:
            // The daily cost still matches even though the individual prices do not.
            retained.quotaSlices?[0].costUSD = 6 - 1e-9
            retained.quotaSlices?[1].costUSD = 6 + 1e-9
        case .shiftedTimestamp, .unpricedAppendWithChangedHistory:
            retained.quotaSlices?[0].timestampUnixMs -= 1
        case .duplicateTimestamp:
            retained.quotaSlices?[0].timestampUnixMs += 1
        }

        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion, parserHash: hash),
            parserHash: hash)
        _ = predecessor.syncSaveCodexCache(
            evidence.unpriced || evidence.single ? appended : original,
            calendar: calendar,
            requestedScanWindow: (sinceKey: day, untilKey: day))
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        #expect(await predecessor.setMetadata(metadata))
        let current = CostUsageStore(cacheRoot: fixture.root)
        let adopted = await current.fetchMetadata()
        let prior = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        #expect(adopted.catchUpPending)
        if evidence == .singleMillisecond {
            #expect(prior.data.first?.totalTokens == tokens + 1000)
            #expect(prior.data.first?.costUSD == 10110.000000001)
            #expect(prior.quotaSlices?.count == 2)
            return
        }
        #expect(prior.data.first?.totalTokens == tokens)
        let rejected: [RetainedEstimateCase] = [
            .offsettingPrices, .shiftedTimestamp, .duplicateTimestamp, .unpricedAppendWithChangedHistory,
            .changedGroup, .changedSingleMillisecond, .ambiguousGroup, .ambiguousSessions,
        ]
        if rejected.contains(evidence) {
            #expect(prior.data.first?.costUSD == old)
            #expect(prior.quotaSlices == retained.quotaSlices)
            return
        }
        #expect(prior.data.first?.costUSD == corrected)
        let next = prior.advancing(with: updated, range: range, updatedAt: 200)
        #expect(next.data.first?.totalTokens == tokens + 1000)
        #expect(next.data.first?.costUSD == updated.data.first?.costUSD)
        #expect(next.isPartial == true)
        let decrease = Self.billedDay(date: day, tokens: tokens + 1000, cost: corrected - 1e-9)
        let loss = CostUsageDailyReport(data: [decrease], summary: nil)
        #expect(prior.advancing(with: loss, range: range, updatedAt: 200) == prior)
    }

    @Test
    func `adoption cannot price new Auto-review rows from a Fast alias alone`() {
        let catalog = ModelsDevCatalog(providers: [:])
        let pricing = CostUsageScanner.CodexReportPricing(
            priorityTurns: ["review": .init(turnID: "review", model: "gpt-5.4")],
            modelsDevCatalog: catalog,
            modelsDevCacheRoot: nil,
            customPricing: .empty,
            pricingResolver: CostUsagePricing.CodexResolver(catalog: catalog))
        var charges = CostUsageScanner.CodexRetainedCharges(saved: [], pricing: pricing)
        func review(at timestamp: Int64, cost: Int64? = nil) -> CostUsageScanner.CodexUsageRow {
            .init(
                day: "2026-10-06",
                model: "codex-auto-review",
                turnID: "review",
                eventIndex: 1,
                timestampUnixMs: timestamp,
                input: 100,
                cached: 0,
                output: 0,
                knownCostNanos: cost)
        }
        let cutoff: Int64 = 1_791_270_000_000
        let beforeCutoff = charges.add(review(at: cutoff - 1), source: 0)
        let explicitCharge = charges.add(review(at: cutoff, cost: 1), source: 0)
        let ambiguous = charges.add(review(at: cutoff + 1), source: 0)
        #expect(beforeCutoff)
        #expect(explicitCharge)
        #expect(ambiguous)
        #expect(charges.hasUnpricedAppend)
    }

    enum AdoptedCoverage: CaseIterable {
        case resolved, missing, custom, list, absentDetails, invalidDetails
    }

    @Test(arguments: AdoptedCoverage.allCases)
    func `adoption uses current fork coverage and keeps the original cache savings cohort`(
        scenario: AdoptedCoverage) async throws
    {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 12)))
        let range = CostUsageScanner.CostUsageDayRange(since: start, until: start, calendar: calendar)
        let day = range.sinceKey
        let stamp = Int64(start.timeIntervalSince1970 * 1000)
        let model = "gpt-5"
        let rates = #"{"openai/gpt-5":{"input":1.25,"cacheRead":0.125,"output":10}}"#
        let custom = scenario == .custom ? CostUsageCustomPricing.parse(Data(rates.utf8)) : .empty
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        if scenario != .custom { metadata.pricingKey = CostUsageScanner.bundledCodexPricingKey }
        func cache(appending: Bool) -> CostUsageCache {
            var cache = CostUsageCache(timeZoneIdentifier: metadata.timeZoneIdentifier, roots: metadata.rootMtimes)
            let rows = (0..<(appending ? 2 : 1)).map { index in
                CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: index,
                    timestampUnixMs: stamp + Int64(index),
                    input: 1000,
                    cached: index == 0 ? 900 : 0,
                    output: 0,
                    knownCostNanos: index == 0 ? nil : 1,
                    pricingMode: "standard")
            }
            cache.days = [day: [model: [rows.count * 1000, 900, 0]]]
            cache.files["/synthetic/usage.jsonl"] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: stamp,
                size: 100,
                days: cache.days,
                parsedBytes: 50,
                sessionId: "usage",
                codexRows: rows,
                codexScanComplete: false)
            if scenario == .resolved || scenario == .missing {
                let missing = (scenario == .missing) == appending
                cache.files["/synthetic/fork.jsonl"] = CostUsageScanner.makeFileUsage(
                    mtimeUnixMs: stamp + 86_400_000,
                    size: 10,
                    days: [:],
                    parsedBytes: 10,
                    sessionId: "child",
                    forkedFromId: "parent",
                    forkBaselineDependencyKey: missing ? "file|child|inherited|missing|parent" : "file|parent",
                    codexSession: .init(startedAtUnixMs: stamp),
                    codexRows: [],
                    codexScanComplete: true)
            }
            return cache
        }
        func report(_ cache: CostUsageCache) -> CostUsageDailyReport {
            CostUsageScanner.buildCodexReportFromCache(
                cache: cache, range: range, modelsDevCatalog: ModelsDevCatalog(providers: [:]), customPricing: custom)
        }
        let original = cache(appending: false)
        let appended = cache(appending: true)
        let retained = try #require(CostUsageCodexPreviousReport(
            report: report(original), cache: original, reportSinceKey: day, reportUntilKey: day))
        let normal = report(appended)
        let expected = try #require(normal.data.first)
        #expect(expected.unmeteredRequestCount == (scenario == .missing ? 1 : nil))
        #expect(expected.cacheSavings?.isDisplayable == (scenario != .custom))
        #expect(expected.cacheSavings?.isPartial == true)
        let hash = "f73e4ddd891a7e1f"
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion, parserHash: hash),
            parserHash: hash)
        _ = predecessor.syncSaveCodexCache(
            appended, calendar: calendar, requestedScanWindow: (sinceKey: day, untilKey: day))
        if scenario == .absentDetails || scenario == .invalidDetails {
            // Normal restore skips files without decodable session details, even with a current mtime.
            var file = Self.file(path: "/synthetic/incomplete.jsonl", day: day)
            file.mtimeUnixMs = stamp
            file.scanState.detailsPayload = scenario == .absentDetails ? nil : Data([0xFF])
            var lineage = Self.lineage(path: file.path)
            lineage.dependencyKey = nil
            #expect(await predecessor.upsertFile(file))
            #expect(await predecessor.upsertForkLineage(lineage))
        }
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        #expect(await predecessor.setMetadata(metadata))
        let current = CostUsageStore(cacheRoot: fixture.root)
        let adopted = await current.fetchMetadata()
        let prior = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        let actual = try #require(prior.data.first)
        #expect(actual.totalTokens == 2000)
        #expect(actual.costUSD == expected.costUSD)
        #expect(actual.unmeteredRequestCount == expected.unmeteredRequestCount)
        #expect(actual.cacheSavings == expected.cacheSavings)
        let sameCount = prior.advancing(with: normal, range: range, updatedAt: 200)
        #expect(sameCount.data.first?.unmeteredRequestCount == expected.unmeteredRequestCount)
        #expect(sameCount.data.first?.cacheSavings == expected.cacheSavings)
    }

    @Test(arguments: [true, false])
    func `adoption checks the persisted mode split of each billed file`(staleSplit: Bool) async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 12)))
        let range = CostUsageScanner.CostUsageDayRange(since: date, until: date, calendar: calendar)
        let day = range.sinceKey
        let stamp = Int64(date.timeIntervalSince1970 * 1000)
        let model = "gpt-5.5"
        let path = "/synthetic/split.jsonl"
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        metadata.pricingKey = CostUsageScanner.bundledCodexPricingKey
        func cache(_ count: Int) -> CostUsageCache {
            var cache = CostUsageCache(timeZoneIdentifier: metadata.timeZoneIdentifier, roots: metadata.rootMtimes)
            let rows = (0..<count).map { index in
                CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: "turn-\(index)",
                    eventIndex: index,
                    timestampUnixMs: stamp + Int64(index),
                    input: 150_000,
                    cached: 0,
                    output: 10,
                    pricingModel: model,
                    pricingMode: "standard")
            }
            cache.days = [day: [model: [150_000 * count, 0, 10 * count]]]
            cache.files[path] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: stamp,
                size: 100,
                days: cache.days,
                parsedBytes: 50,
                sessionId: "split",
                codexRows: rows,
                codexScanComplete: false)
            return cache
        }
        let original = cache(1)
        let report = CostUsageScanner.buildCodexReportFromCache(
            cache: original, range: range, modelsDevCatalog: ModelsDevCatalog(providers: [:]), customPricing: .empty)
        let retained = try #require(CostUsageCodexPreviousReport(
            report: report, cache: original, reportSinceKey: day, reportUntilKey: day))
        let hash = "95029708477b4aab"
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion, parserHash: hash),
            parserHash: hash)
        _ = predecessor.syncSaveCodexCache(
            cache(2), calendar: calendar, requestedScanWindow: (sinceKey: day, untilKey: day))
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        #expect(await predecessor.setMetadata(metadata))
        if staleSplit {
            // Keep the home aggregate unchanged. Only the individual file disagrees with the rows.
            try SQLiteTestConnection.execute(
                at: fixture.databaseURL,
                sql: "UPDATE file_day_aggregates SET standard_tokens = 150010, priority_tokens = 150010")
        }
        let current = CostUsageStore(cacheRoot: fixture.root)
        let adopted = await current.fetchMetadata()
        let result = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        let entry = try #require(result.data.first)
        #expect(entry.totalTokens == (staleSplit ? 150_010 : 300_020))
        #expect(result.summary?.totalTokens == entry.totalTokens)
        #expect(result.quotaSlices?.count == (staleSplit ? 1 : 2))
        let unit = try #require(report.data.first?.costUSD)
        #expect(entry.costUSD == (staleSplit ? unit : 2 * unit))
    }

    private static func emptyUnresolvedFork(start: Int64) -> CostUsageFileUsage {
        CostUsageScanner.makeFileUsage(
            mtimeUnixMs: start,
            size: 10,
            days: [:],
            parsedBytes: 10,
            sessionId: "fork",
            forkedFromId: "missing",
            codexSession: .init(startedAtUnixMs: start),
            codexRows: [],
            codexScanComplete: true)
    }

    enum CommittedAppend: CaseIterable {
        case valid, corrected, estimated, unknownRates, conflictingTimestamp, conflictingAmount, conflictingModelCost,
             missingRow, damagedFork
    }

    @Test(arguments: CommittedAppend.allCases)
    func `adoption verifies committed appends across days in one pass per session`(
        example: CommittedAppend) async throws
    {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 12)))
        let since = now.addingTimeInterval(-2 * 86400)
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: now, calendar: calendar)
        let model = "gpt-5.4-pro"
        let path = "/root/long.jsonl"
        var metadata = Self.metadata()
        metadata.timeZoneIdentifier = calendar.timeZone.identifier
        metadata.lastScanUnixMs = 0
        if example == .estimated { metadata.pricingKey = CostUsageScanner.bundledCodexPricingKey }
        let estimate = example == .estimated || example == .unknownRates
        let advances = [.valid, .corrected, .estimated, .damagedFork].contains(example)
        let tokens = 337_000_000
        let appended = 1000
        let start = Int64(since.timeIntervalSince1970 * 1000)
        var rows: [CostUsageScanner.CodexUsageRow] = []
        var days: [String: [String: [Int]]] = [:]
        for offset in 0..<3 {
            let day = CostUsageScanner.CostUsageDayRange.dayKey(
                from: since.addingTimeInterval(Double(offset * 86400)), calendar: calendar)
            days[day] = [model: [tokens, 0, 0]]
            for index in 0..<4670 {
                rows.append(CostUsageScanner.CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: rows.count,
                    timestampUnixMs: start + Int64(offset * 86_400_000 + index),
                    input: index < 1670 ? 200_000 : 1000,
                    cached: 0,
                    output: 0,
                    pricingMode: "standard"))
            }
        }
        func cache() -> CostUsageCache {
            var cache = CostUsageCache(timeZoneIdentifier: calendar.timeZone.identifier, roots: metadata.rootMtimes)
            cache.days = days
            cache.files[path] = CostUsageScanner.makeFileUsage(
                mtimeUnixMs: start,
                size: 200,
                days: days,
                parsedBytes: 100,
                sessionId: "long",
                codexRows: rows,
                codexScanComplete: false)
            return cache
        }
        let original = cache()
        let billed = CostUsageScanner.buildCodexReportFromCache(
            cache: original, range: range, modelsDevCatalog: ModelsDevCatalog(providers: [:]), customPricing: .empty)
        var retained = try #require(CostUsageCodexPreviousReport(
            report: billed, cache: original, reportSinceKey: range.sinceKey, reportUntilKey: range.untilKey))
        let old = 10110.000000001965
        for index in retained.data.indices {
            retained.data[index].costUSD = old
            retained.data[index].modelBreakdowns?[0].costUSD = old
        }
        retained.summary?.totalCostUSD = 3 * old
        retained.updatedAtUnixMs = 99
        if example == .corrected { retained.data[2].costUSD = 10110 }
        if example == .conflictingModelCost { retained.data[2].modelBreakdowns?[0].costUSD = old + 1 }
        metadata.previousReportPayload = try JSONEncoder().encode(retained)
        let timestamp = Int64(now.timeIntervalSince1970 * 1000)
        rows.append(CostUsageScanner.CodexUsageRow(
            day: range.untilKey,
            model: model,
            turnID: nil,
            eventIndex: rows.count,
            timestampUnixMs: timestamp + (example == .conflictingTimestamp ? 0 : 4670),
            input: appended,
            cached: 0,
            output: 0,
            knownCostNanos: estimate ? nil : 1,
            pricingMode: "standard"))
        days[range.untilKey] = [model: [tokens + appended, 0, 0]]
        if example == .damagedFork {
            rows.append(CostUsageScanner.CodexUsageRow(
                day: range.sinceKey,
                model: model,
                turnID: nil,
                eventIndex: rows.count,
                timestampUnixMs: start + 4670,
                input: appended,
                cached: 0,
                output: 0,
                knownCostNanos: 1,
                pricingMode: "standard"))
            days[range.sinceKey] = [model: [tokens + appended, 0, 0]]
        }
        let hash = example == .corrected ? "1fad2ab4b93e4045" : "51b6e86bcd8ce341"
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion, parserHash: hash),
            parserHash: hash)
        var committed = cache()
        let forkPath = "/root/damaged-fork.jsonl"
        if example == .damagedFork {
            committed.files[forkPath] = Self.emptyUnresolvedFork(start: start)
        }
        _ = predecessor.syncSaveCodexCache(
            committed, calendar: calendar, requestedScanWindow: (sinceKey: range.sinceKey, untilKey: range.untilKey))
        #expect(await predecessor.setMetadata(metadata))

        if example == .damagedFork {
            #expect(await predecessor.replaceUsageRows(
                path: forkPath,
                rows: [.init(path: forkPath, rowIndex: 0, payload: Data([0xFF]))]))
        }
        if example == .conflictingAmount {
            try SQLiteTestConnection.execute(
                at: fixture.databaseURL,
                sql: "UPDATE day_aggregates SET authoritative_cost_nanos = 2 WHERE day = '2026-08-03'")
        }
        if example == .missingRow {
            try SQLiteTestConnection.execute(
                at: fixture.databaseURL, sql: "DELETE FROM usage_rows WHERE row_index = 13999")
        }
        let current = CostUsageStore(cacheRoot: fixture.root)
        #if DEBUG
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder
        let adopted = await CostUsageStoreTestHooks.$current.withValue(hooks) { await current.fetchMetadata() }
        let attempts = rows.count - (example == .missingRow ? 1 : 0) + (example == .damagedFork ? 1 : 0)
        #expect(recorder.snapshot().usageRowDecodeAttempts == attempts)
        #else
        let adopted = await current.fetchMetadata()
        #endif
        let result = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.self, from: #require(adopted.previousReportPayload))
        #expect(adopted.catchUpPending)
        #expect(adopted.processedBytes == metadata.processedBytes)
        #expect(result.data.first?.costUSD == 10110)
        #expect(result.data.first?.totalTokens == tokens)
        #expect(result.data.last?.totalTokens == tokens + (advances ? appended : 0))
        let expected = estimate ? 10110.03 : 10110.000000001
        let unchanged = example == .unknownRates ? 10110.0 : old
        #expect(result.data.last?.costUSD == (advances ? expected : unchanged))
        #expect(result.updatedAtUnixMs == 99)
        let originalCount = 3 * 4670
        #expect(result.quotaSlices?.count == originalCount + (advances ? 1 : 0))
        #expect(result.summary?.totalTokens == 3 * tokens + (advances ? appended : 0))
        #expect(result.hourly?.last?.totalTokens == tokens + (advances ? appended : 0))
        #expect((result.isPartial == true) == advances)
        let reopened = CostUsageStore(cacheRoot: fixture.root)
        #expect(await reopened.fetchMetadata().previousReportPayload == adopted.previousReportPayload)
    }

    @Test
    func `retained cost migration requires complete matching evidence from the original day`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 3, hour: 1)))
        let charges = [10000.0] + Array(repeating: 0.04, count: 2000)
        let slices = charges.enumerated().map { index, cost in
            CostUsageTimedEntry(timestamp: start.addingTimeInterval(Double(index)), totalTokens: 1, costUSD: cost)
        }
        let old = charges.reduce(0, +)
        let day = Self.billedDay(date: "2026-08-03", tokens: charges.count, cost: old)
        let retained = try #require(CostUsageCodexPreviousReport(
            report: CostUsageDailyReport(data: [day], summary: nil, quotaSlices: slices),
            cache: CostUsageCache(timeZoneIdentifier: calendar.timeZone.identifier),
            reportSinceKey: day.date,
            reportUntilKey: day.date))
        var valid = retained
        let changed = valid.reconcileLegacyCosts()
        #expect(changed)
        #expect(valid.data.first?.costUSD == 10080)
        let repeated = valid.reconcileLegacyCosts()
        #expect(!repeated)

        func unchanged(
            aggregates: [CostUsageStoreDayAggregate] = [],
            _ mutate: (inout CostUsageCodexPreviousReport) -> Void)
        {
            var original = retained
            mutate(&original)
            var value = original
            let changed = value.reconcileLegacyCosts(aggregates: aggregates)
            #expect(!changed)
            #expect(value == original)
        }
        unchanged { $0.timeZoneIdentifier = nil }
        unchanged { $0.timeZoneIdentifier = "GMT" }
        unchanged { $0.quotaSlices = nil }
        unchanged { $0.quotaSlices?[0].tokensAreComplete = false }
        unchanged { $0.quotaSlices?[0].costIsComplete = false }
        unchanged { $0.quotaSlices?[0].totalTokens = Int.max }
        unchanged { $0.quotaSlices?[0].totalTokens = 2 }
        unchanged { $0.quotaSlices?[0].costUSD = 9999.99 }
        unchanged { $0.data[0].unpricedRequestCount = 1 }
        unchanged { $0.data[0].costUSD = nil }
        // One timestamp containing many requests can itself be off by more than a nanodollar.
        var regrouped = CostUsageStoreDayAggregate.zero(day: day.date, model: "test-model")
        regrouped.inputTokens = 4100
        regrouped.requestCount = 2001
        regrouped.authoritativeCostNanos = 10_180_000_000_000
        unchanged(aggregates: [regrouped]) {
            $0.data[0].inputTokens = 4100
            $0.quotaSlices?[0].totalTokens = 2100
            $0.quotaSlices?[0].costUSD = 10100 - 1.455e-9
            $0.data[0].totalTokens = 4100
            $0.data[0].costUSD = 10180
        }
        // The uncorrected slice sum can match the old total by cancellation alone.
        regrouped.inputTokens = 3767
        regrouped.requestCount = 3767
        regrouped.authoritativeCostNanos = 10_166_680_000_000
        unchanged(aggregates: [regrouped]) {
            $0.quotaSlices?.removeLast(333)
            $0.quotaSlices?[0].totalTokens = 2100
            $0.quotaSlices?[0].costUSD = Array(repeating: 0.05, count: 2000).reduce(10000, +)
            $0.data[0].inputTokens = 3767
            $0.data[0].totalTokens = 3767
            $0.data[0].costUSD = 10166.68
        }
        unchanged {
            $0.quotaSlices?[0].totalTokens = 35
            $0.quotaSlices?[0].costUSD = 200_000.0000027875
            $0.data[0].totalTokens = 2035
            $0.data[0].costUSD = 200_080.000002788
        }
    }

    private static func billedDay(date: String, tokens: Int, cost: Double) -> CostUsageDailyReport.Entry {
        CostUsageDailyReport.Entry(
            date: date,
            inputTokens: tokens,
            outputTokens: 0,
            totalTokens: tokens,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil)
    }

    @Test(arguments: Self.testedPredecessorParserHashes)
    func `compatible predecessor parser hash adopts without rebuilding`(predecessorHash: String) async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        #expect(CostUsageStore.compatiblePredecessorParserHashes == Set(Self.testedPredecessorParserHashes).union([
            "dd19ffa2dcfa8d47",
            "8050a4faf4fddb96",
            "98da5914d2f6a9cd",
            "43609cc56f76a003",
            "b975eb705f905b9a",
            "47144baa8daccf52",
            "2d17f4981b78d07f",
            "3c984b655688593f",
            "5f8507161b23757c",
        ]))
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: predecessorVersion,
            parserHash: predecessorHash)
        let input = fixture.root.appendingPathComponent("compatible.jsonl")
        let partial = Data("{}\n{\"body\":\"unfinished".utf8)
        try partial.write(to: input)
        let progress = try CostUsageJsonl.scanBounded(
            fileURL: input,
            maxLineBytes: 1024,
            prefixBytes: 1024,
            maxBytesToRead: nil,
            resumeState: nil,
            onLine: { _ in })
        let resume = try #require(progress.resumeState)
        var file = Self.file(path: input.path, day: "2026-08-01")
        file.size = Int64(partial.count)
        file.parsedBytes = progress.committedOffset
        file.anchor = nil
        file.scanState.targetSize = file.size
        file.scanState.isComplete = false
        file.scanState.resumePayload = try JSONEncoder().encode(resume)
        let token = Self.snapshot(path: file.path, eventIndex: 0)
        let usageRow = CostUsageStoreUsageRow(path: file.path, rowIndex: 0, payload: Data([8, 9, 10]))
        let aggregate = Self.aggregate(day: "2026-08-01", model: "gpt-5.6-sol", scale: 1)
        let lineage = Self.lineage(path: file.path)
        var line = Self.bufferedLine(path: file.path, kind: .subagent, index: 0)
        line
            .payload = Data(
                #"{"lineIndex":0,"ordinal":10,"endOffset":100,"line":{"threadSettingsApplied":{"priority":true}}}"#
                    .utf8)
        let discovery = Self.discoveryState(paths: [file.path])
        let lookback = CostUsageStoreLookbackState(
            scanSinceDay: "2026-08-01",
            rootPaths: ["/root"],
            nextDayByRoot: ["/root": "2026-08-02"],
            completedRootPaths: [],
            pendingFilePaths: [file.path],
            legacyRecursivePendingRootPaths: [])
        let accumulator = Self.accumulator(path: file.path)
        let metadata = Self.metadata()
        #expect(await predecessor.upsertFile(file))
        #expect(await predecessor.appendTokenSnapshots([token]))
        #expect(await predecessor.replaceUsageRows(path: file.path, rows: [usageRow]))
        #expect(await predecessor.replaceFileDayAggregates(path: file.path, aggregates: [aggregate]))
        #expect(await predecessor.mergeDayAggregates([aggregate]))
        #expect(await predecessor.upsertForkLineage(lineage))
        #expect(await predecessor.replaceBufferedLines(path: file.path, kind: .subagent, lines: [line]))
        #expect(await predecessor.setDiscoveryState(discovery))
        #expect(await predecessor.setLookbackState(lookback))
        #expect(await predecessor.upsertAccumulator(accumulator))
        #expect(await predecessor.setMetadata(metadata))
        let before = await predecessor.readSnapshot()

        try FileManager.default.removeItem(at: input)
        #expect(!FileManager.default.fileExists(atPath: input.path))
        let current = CostUsageStore(cacheRoot: fixture.root)
        let after = await current.readSnapshot()
        var expected = before
        let retainedReportHashes = [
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
        ]
        if !retainedReportHashes.contains(predecessorHash) {
            expected.metadata.previousReportPayload = nil
        }
        #expect(after == expected)
        let legacy = try JSONDecoder().decode(
            CostUsageScanner.CodexBufferedFastLine.self, from: #require(after.bufferedLines.first).payload)
        #expect(legacy.line == .threadSettingsApplied(priority: .priority))
        #expect(await current.rebuildCount == 0)
        #expect(await current.configuration()?.userVersion == Int(CostUsageStore.schemaVersion))
        let connection = try SQLiteTestConnection(url: fixture.databaseURL, readOnly: true)
        #expect(try connection.scalarInt(
            "SELECT COUNT(*) FROM meta WHERE key = 'parser_hash' AND value = '\(CodexParserHash.value)'") == 1)
        let adoptedFile = try #require(await current.fetchFile(path: file.path))
        let adoptedResume = try JSONDecoder().decode(
            CostUsageJsonl.ResumeState.self,
            from: #require(adoptedFile.scanState.resumePayload))
        #expect(adoptedResume == resume)
        try (partial + Data("\"}\n".utf8)).write(to: input)
        var resumedLines: [Data] = []
        let resumed = try CostUsageJsonl.scanBounded(
            fileURL: input,
            maxLineBytes: 1024,
            prefixBytes: 1024,
            maxBytesToRead: nil,
            resumeState: adoptedResume,
            onLine: { resumedLines.append($0.bytes) })
        #expect(resumedLines == [Data(#"{"body":"unfinished"}"#.utf8)])
        #expect(resumed.committedOffset == Int64(partial.count + 3))
        #expect(resumed.resumeState == nil)
    }

    @Test(arguments: [
        "8050a4faf4fddb96", "dd19ffa2dcfa8d47", "ed735dc27ffa70d9", "99d920977063318a",
        "0ef5e15cc00e8e25", "5a57546c60494379", "e5909f60274b2c47", "ad011f05e9ab733a",
        "51f8655d53d65b3d", "f98b2d0afc00443c", "6b42e42bafad1922", "2dc85fe95af0aa95", "5454415c8ea2ce7b",
    ])
    func `retained report migration preserves compatible rows and clears stale payload`(
        predecessorHash: String) async throws
    {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: predecessorVersion,
            parserHash: predecessorHash)
        let file = Self.file(path: "/rollouts/retained-report.jsonl", day: "2026-08-01")
        let aggregate = Self.aggregate(day: "2026-08-01", model: "gpt-5.6-sol", scale: 1)
        #expect(await predecessor.upsertFile(file))
        #expect(await predecessor.replaceFileDayAggregates(path: file.path, aggregates: [aggregate]))
        #expect(await predecessor.mergeDayAggregates([aggregate]))
        #expect(await predecessor.setMetadata(Self.metadata()))
        var expected = await predecessor.readSnapshot()
        expected.metadata.previousReportPayload = nil

        let current = CostUsageStore(cacheRoot: fixture.root)

        #expect(await current.readSnapshot() == expected)
        #expect(await current.rebuildCount == 0)
        #expect(await current.configuration()?.userVersion == Int(CostUsageStore.schemaVersion))
    }

    @Test
    func `compatible predecessor parser hash adopts cursorless priority payload without rebuilding`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let predecessorHash = "2d17f4981b78d07f"
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: predecessorVersion,
            parserHash: predecessorHash)
        let file = Self.file(path: "/rollouts/compatible.jsonl", day: "2026-08-01")
        var metadata = CostUsageStoreMetadata.empty
        metadata.priorityTurnStatePayload = Data(
            #"{"turnKeys":{"turn-a":"priority"},"turnIDsByDay":{"2026-05-10":["turn-a"]}}"#.utf8)
        #expect(await predecessor.upsertFile(file))
        #expect(await predecessor.setMetadata(metadata))

        let current = CostUsageStore(cacheRoot: fixture.root)
        let loaded = current.syncLoadCodexCache(calendar: .current)
        #expect(await current.fetchFile(path: file.path) == file)
        #expect(await current.fetchMetadata() == metadata)
        #expect(await current.rebuildCount == 0)
        #expect(await current.configuration()?.userVersion == Int(CostUsageStore.schemaVersion))
        #expect(loaded.codexPriorityTurnKeys == ["turn-a": "priority"])
        #expect(loaded.codexPriorityTurnIDsByDay == ["2026-05-10": ["turn-a"]])
        #expect(loaded.codexPriorityTurnsCursor == nil)
        let connection = try SQLiteTestConnection(url: fixture.databaseURL, readOnly: true)
        #expect(try connection.scalarInt(
            "SELECT COUNT(*) FROM meta WHERE key = 'parser_hash' AND value = '\(CodexParserHash.value)'") == 1)
    }

    @Test
    func `main parser hash adopts legacy priority cursor payload without rebuilding`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let predecessorHash = "494eee446bb2e5f9"
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: predecessorVersion,
            parserHash: predecessorHash)
        var metadata = CostUsageStoreMetadata.empty
        metadata.priorityTurnStatePayload = Data(#"""
        {
          "turnKeys": {"2026-08-31": "priority"},
          "turnIDsByDay": {"2026-08-31": ["turn-a"]},
          "turnsCursor": {
            "databasePath": "/private/tmp/logs_2.sqlite",
            "coverageSinceEpoch": 0,
            "lastRowID": 8,
            "fileIdentity": 42,
            "anchorRowID": 8,
            "anchorDigest": "legacy-terminal-digest",
            "turns": {"turn-a": {"threadID": "thread-a", "turnID": "turn-a"}},
            "requestSourcesByTurnID": {},
            "priorityCompletedModelsByTurnID": {},
            "completedModelsByTurnID": {},
            "completedTurnIDInsertionOrder": [],
            "completedTurnIDInsertionOrderStartIndex": 0
          }
        }
        """#.utf8)
        #expect(await predecessor.setMetadata(metadata))

        let current = CostUsageStore(cacheRoot: fixture.root)
        let loaded = current.syncLoadCodexCache(calendar: .current)
        let cursor = try #require(loaded.codexPriorityTurnsCursor)

        #expect(await current.fetchMetadata() == metadata)
        #expect(await current.rebuildCount == 0)
        #expect(cursor.anchors == nil)
        #expect(loaded.codexResolvedPriorityTurns == nil)
        #expect(cursor.anchorRowID == 8)
        #expect(cursor.anchorDigest == "legacy-terminal-digest")
        #expect(cursor.turns.keys.sorted() == ["turn-a"])
        #expect(cursor.requestSourcesByTurnID.isEmpty)
        let connection = try SQLiteTestConnection(url: fixture.databaseURL, readOnly: true)
        #expect(try connection.scalarInt(
            "SELECT COUNT(*) FROM meta WHERE key = 'parser_hash' AND value = '\(CodexParserHash.value)'") == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func `concurrent predecessor adoption never rebuilds a valid store`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let predecessorHash = "b975eb705f905b9a"
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: predecessorVersion,
            parserHash: predecessorHash)
        let metadata = Self.metadata()
        #expect(await predecessor.setMetadata(metadata))

        let expected = {
            var value = metadata
            value.previousReportPayload = nil
            return value
        }()
        let stores = (0..<16).map { _ in CostUsageStore(cacheRoot: fixture.root) }
        await withTaskGroup(of: Void.self) { group in
            for store in stores {
                group.addTask {
                    #expect(await store.fetchMetadata() == expected)
                    #expect(await store.rebuildCount == 0)
                }
            }
        }
        let connection = try SQLiteTestConnection(url: fixture.databaseURL, readOnly: true)
        #expect(try connection.scalarInt("PRAGMA user_version") == Int64(CostUsageStore.schemaVersion))
        #expect(try connection.scalarInt(
            "SELECT COUNT(*) FROM meta WHERE key = 'parser_hash' AND value = '\(CodexParserHash.value)'") == 1)
    }

    @Test
    func `version mismatch drops and recreates`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let url = fixture.databaseURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SQLiteTestConnection.execute(at: url, sql: "PRAGMA user_version = 7")
        let store = CostUsageStore(cacheRoot: fixture.root)

        #expect(await store.fetchMetadata() == .empty)
        #expect(await store.rebuildCount == 1)
        #expect(await store.configuration()?.userVersion == Int(CostUsageStore.schemaVersion))
    }

    @Test
    func `parser hash mismatch drops and recreates`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let url = fixture.databaseURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SQLiteTestConnection.execute(at: url, sql: """
        PRAGMA auto_vacuum=INCREMENTAL;
        VACUUM;
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT INTO meta(key, value) VALUES ('parser_hash', 'old-parser');
        PRAGMA user_version = \(CostUsageStore.schemaVersion);
        """)
        let store = CostUsageStore(cacheRoot: fixture.root)

        #expect(await store.fetchMetadata() == .empty)
        #expect(await store.rebuildCount == 1)
    }

    @Test
    func `v0_49_2 parser hash upgrades without rebuilding completed files`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let previousParserHash = "b975eb705f905b9a"
        let previousSchemaVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: previousParserHash)
        let previousStore = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: previousSchemaVersion,
            parserHash: previousParserHash)
        let file = Self.file(path: "/rollouts/completed.jsonl", day: "2026-08-01")
        #expect(await previousStore.upsertFile(file))

        let upgradedStore = CostUsageStore(cacheRoot: fixture.root)

        #expect(await upgradedStore.fetchFile(path: file.path) == file)
        #expect(await upgradedStore.rebuildCount == 0)
        #expect(await upgradedStore.configuration()?.userVersion == Int(CostUsageStore.schemaVersion))
        let connection = try SQLiteTestConnection(url: fixture.databaseURL, readOnly: true)
        #expect(try connection.scalarInt(
            "SELECT COUNT(*) FROM meta WHERE key = 'parser_hash' AND value = '\(CodexParserHash.value)'") == 1)
    }

    @Test
    func `compatible predecessor hash with mismatched version still rebuilds`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let predecessorHash = "b975eb705f905b9a"
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        let predecessor = CostUsageStore(
            cacheRoot: fixture.root,
            schemaVersion: predecessorVersion,
            parserHash: predecessorHash)
        #expect(await predecessor.setMetadata(Self.metadata()))
        try SQLiteTestConnection.execute(
            at: fixture.databaseURL,
            sql: "PRAGMA user_version = \(predecessorVersion + 1)")

        let current = CostUsageStore(cacheRoot: fixture.root)
        #expect(await current.fetchMetadata() == .empty)
        #expect(await current.rebuildCount == 1)
    }

    @Test
    func `compatible predecessor hash without incremental auto vacuum still rebuilds`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let predecessorHash = "b975eb705f905b9a"
        let predecessorVersion = CostUsageStore.combinedSchemaVersion(
            base: CostUsageStore.baseSchemaVersion,
            parserHash: predecessorHash)
        try FileManager.default.createDirectory(
            at: fixture.databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try SQLiteTestConnection.execute(at: fixture.databaseURL, sql: """
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT INTO meta(key, value) VALUES ('parser_hash', '\(predecessorHash)');
        PRAGMA user_version = \(predecessorVersion);
        """)

        let current = CostUsageStore(cacheRoot: fixture.root)
        #expect(await current.fetchMetadata() == .empty)
        #expect(await current.rebuildCount == 1)
        #expect(await current.configuration()?.autoVacuumMode == 2)
    }

    @Test
    func `garbage database recovers by rebuild`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let url = fixture.databaseURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a sqlite database".utf8).write(to: url)
        let store = CostUsageStore(cacheRoot: fixture.root)

        #expect(await store.fetchMetadata() == .empty)
        #expect(await store.rebuildCount == 1)
        #expect(await store.configuration()?.journalMode.lowercased() == "wal")
    }

    @Test
    func `runtime sqlite error degrades to a fresh store`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        #expect(await store.mergeDayAggregates([Self.aggregate(day: "2026-08-01", model: "model-a", scale: 1)]))
        try SQLiteTestConnection.execute(at: store.databaseURL, sql: "DROP TABLE day_aggregates")

        #expect(await store.fetchDayAggregates(sinceDay: "2026-08-01", untilDay: "2026-08-01").isEmpty)
        #expect(await store.rebuildCount == 1)
    }
}

extension CostUsageStoreTests {
    @Test
    func `retention keeps inclusive window edges`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let days = ["2026-07-31", "2026-08-01", "2026-08-03", "2026-08-04"]
        for (index, day) in days.enumerated() {
            let file = Self.file(path: "/rollouts/\(index).jsonl", day: day)
            #expect(await store.upsertFile(file))
            #expect(await store.appendTokenSnapshots([Self.snapshot(path: file.path, eventIndex: 0, day: day)]))
            let aggregate = Self.aggregate(day: day, model: "model-a", scale: 1)
            #expect(await store.replaceFileDayAggregates(path: file.path, aggregates: [aggregate]))
            #expect(await store.mergeDayAggregates([aggregate]))
        }

        let result = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")
        #expect(result.deletedFiles == 2)
        #expect(result.deletedFileDayAggregates == 2)
        #expect(await (store.readSnapshot()).files.map(\.coverageSinceDay) == ["2026-08-01", "2026-08-03"])
        #expect(await (store.readSnapshot()).dayAggregates.map(\.day) == ["2026-08-01", "2026-08-03"])
    }

    @Test
    func `retention preserves incomplete out of window file`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var file = Self.file(path: "/rollouts/incomplete.jsonl", day: "2026-07-01")
        file.scanState.isComplete = false
        #expect(await store.upsertFile(file))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")
        #expect(await store.fetchFile(path: file.path) != nil)
    }

    @Test
    func `retention preserves file with buffered retry lines`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let file = Self.file(path: "/rollouts/buffered.jsonl", day: "2026-07-01")
        let line = Self.bufferedLine(path: file.path, kind: .unresolvedFork, index: 0)
        #expect(await store.upsertFile(file))
        #expect(await store.replaceBufferedLines(path: file.path, kind: .unresolvedFork, lines: [line]))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")
        #expect(await store.fetchFile(path: file.path) != nil)
    }

    @Test
    func `retention preserves parent referenced by surviving child`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var parent = Self.file(path: "/rollouts/parent.jsonl", day: "2026-07-01")
        parent.sessionID = "parent-session"
        let child = Self.file(path: "/rollouts/child.jsonl", day: "2026-08-02")
        var lineage = Self.lineage(path: child.path)
        lineage.forkedFromID = "parent-session"
        #expect(await store.upsertFile(parent))
        #expect(await store.upsertFile(child))
        #expect(await store.upsertForkLineage(lineage))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")
        #expect(await store.fetchFile(path: parent.path) != nil)
    }

    @Test
    func `retention keeps recently modified file with stale coverage`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        var file = Self.file(path: "/rollouts/stale-but-active.jsonl", day: "2026-07-01")
        let recentMtime = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 8,
            day: 1,
            hour: 6)))
        file.mtimeUnixMs = Int64(recentMtime.timeIntervalSince1970 * 1000)
        #expect(await store.upsertFile(file))

        _ = await store.retainDayWindow(
            sinceDay: "2026-08-01",
            untilDay: "2026-08-03",
            calendar: calendar)
        #expect(await store.fetchFile(path: file.path) != nil)
    }

    @Test
    func `retention prunes stale file modified before the window`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        var file = Self.file(path: "/rollouts/stale-and-idle.jsonl", day: "2026-07-01")
        let oldMtime = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 7,
            day: 1,
            hour: 12)))
        file.mtimeUnixMs = Int64(oldMtime.timeIntervalSince1970 * 1000)
        #expect(await store.upsertFile(file))

        _ = await store.retainDayWindow(
            sinceDay: "2026-08-01",
            untilDay: "2026-08-03",
            calendar: calendar)
        #expect(await store.fetchFile(path: file.path) == nil)
    }

    @Test
    func `retention prunes stale file modified after the window`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        var file = Self.file(path: "/rollouts/stale-after-window.jsonl", day: "2026-07-01")
        let lateMtime = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 8,
            day: 4,
            hour: 12)))
        file.mtimeUnixMs = Int64(lateMtime.timeIntervalSince1970 * 1000)
        #expect(await store.upsertFile(file))

        _ = await store.retainDayWindow(
            sinceDay: "2026-08-01",
            untilDay: "2026-08-03",
            calendar: calendar)
        #expect(await store.fetchFile(path: file.path) == nil)
    }

    @Test
    func `retention keeps stale file modified at the window edges`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let startMtime = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 8,
            day: 1,
            hour: 0)))
        let endMtime = try #require(calendar.date(from: DateComponents(
            year: 2026,
            month: 8,
            day: 3,
            hour: 23,
            minute: 59,
            second: 59)))
        for (index, mtime) in [startMtime, endMtime].enumerated() {
            var file = Self.file(
                path: "/rollouts/edge-\(index).jsonl",
                day: "2026-07-01")
            file.mtimeUnixMs = Int64(mtime.timeIntervalSince1970 * 1000)
            #expect(await store.upsertFile(file))
        }

        _ = await store.retainDayWindow(
            sinceDay: "2026-08-01",
            untilDay: "2026-08-03",
            calendar: calendar)
        #expect(await store.fetchFile(path: "/rollouts/edge-0.jsonl") != nil)
        #expect(await store.fetchFile(path: "/rollouts/edge-1.jsonl") != nil)
    }

    @Test
    func `retention prunes discovery references for removed files`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var old = Self.file(path: "/rollouts/old.jsonl", day: "2026-07-01")
        old.sessionID = "old-session"
        #expect(await store.upsertFile(old))
        #expect(await store.setDiscoveryState(Self.discoveryState(paths: [old.path])))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")
        let discovery = try #require(await store.fetchDiscoveryState())
        #expect(discovery.filePaths.isEmpty)
        #expect(discovery.pendingSessionIDs.isEmpty)
        #expect(discovery.filePathBySessionID.isEmpty)
    }

    @Test
    func `retention prunes the discovery payload in sync with typed state`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var old = Self.file(path: "/rollouts/old.jsonl", day: "2026-07-01")
        old.sessionID = "old-session"
        var kept = Self.file(path: "/rollouts/kept.jsonl", day: "2026-08-02")
        kept.sessionID = "kept-session"
        #expect(await store.upsertFile(old))
        #expect(await store.upsertFile(kept))
        let discovery = CostUsageCodexSessionDiscovery(
            roots: ["/rollouts"],
            generation: nil,
            directoryStamps: [:],
            directoryPaths: [],
            nextDirectoryIndex: 3,
            filePaths: [old.path, kept.path],
            nextFileIndex: 2,
            fileStamps: [
                old.path: .init(mtimeUnixMs: 1, size: 100, fileId: nil),
                kept.path: .init(mtimeUnixMs: 1, size: 100, fileId: nil),
            ],
            headScan: nil,
            filePathBySessionId: [
                "old-session": old.path,
                "kept-session": kept.path,
            ],
            missingSessionIds: ["old-session"],
            pendingSessionIds: [],
            validationDirectoryIndex: 1,
            isComplete: true)
        var state = Self.discoveryState(paths: [old.path, kept.path])
        state.payload = try JSONEncoder().encode(discovery)
        #expect(await store.setDiscoveryState(state))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")

        // The scanner round-trips discovery through the opaque payload, so pruning must
        // reach it or deleted files resurface on the next load.
        let cache = store.syncLoadCodexCache(calendar: .current)
        let pruned = try #require(cache.codexSessionDiscovery)
        #expect(pruned.filePaths == [kept.path])
        #expect(pruned.fileStamps[old.path] == nil)
        #expect(pruned.fileStamps[kept.path] != nil)
        #expect(pruned.filePathBySessionId["old-session"] == nil)
        #expect(pruned.filePathBySessionId["kept-session"] != nil)
        #expect(pruned.missingSessionIds.isEmpty)
        #expect(pruned.isComplete == false)
        #expect(pruned.nextFileIndex == 0)
        #expect(pruned.nextDirectoryIndex == 0)
    }

    @Test
    func `retention does not protect a parent referenced only by a lineage only child`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var parent = Self.file(path: "/rollouts/parent.jsonl", day: "2026-07-01")
        parent.sessionID = "parent-session"
        let child = Self.file(path: "/rollouts/child.jsonl", day: "2026-08-02")
        var lineage = Self.lineage(path: child.path)
        lineage.forkedFromID = "parent-session"
        lineage.dependencyKey = CostUsageScanner.codexForkDependencyNotRequiredKey
        #expect(await store.upsertFile(parent))
        #expect(await store.upsertFile(child))
        #expect(await store.upsertForkLineage(lineage))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")

        // Lineage-only children never resolve inherited totals, so they do not keep a
        // stale out-of-window parent alive.
        #expect(await store.fetchFile(path: parent.path) == nil)
        #expect(await store.fetchFile(path: child.path) != nil)
    }

    @Test
    func `retention drops a stale parent referenced only by a stale child`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var parent = Self.file(path: "/rollouts/parent.jsonl", day: "2026-07-01", updatedAt: 1)
        parent.sessionID = "parent-session"
        var child = Self.file(path: "/rollouts/child.jsonl", day: "2026-07-02", updatedAt: 2)
        child.sessionID = "child-session"
        var lineage = Self.lineage(path: child.path)
        lineage.forkedFromID = "parent-session"
        #expect(await store.upsertFile(parent))
        #expect(await store.upsertFile(child))
        #expect(await store.upsertForkLineage(lineage))

        let result = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03")

        // One pass: deleting the stale child releases the parent's fork protection, and the
        // parent must not linger as an unreferenced out-of-window row.
        #expect(result.deletedFiles == 2)
        #expect(await store.fetchFile(path: parent.path) == nil)
        #expect(await store.fetchFile(path: child.path) == nil)
    }

    @Test
    func `retention preserves an out of window file modified inside the window`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let calendar = CostUsageScanner.CostUsageDayRange.localGregorianCalendar()
        let activeDate = try #require(CostUsageScanner.parseDayKey("2026-08-02", calendar: calendar))
        var active = Self.file(path: "/rollouts/active.jsonl", day: "2026-07-01")
        active.mtimeUnixMs = Int64(activeDate.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        var stale = Self.file(path: "/rollouts/stale.jsonl", day: "2026-07-01")
        stale.mtimeUnixMs = 1
        #expect(await store.upsertFile(active))
        #expect(await store.upsertFile(stale))

        _ = await store.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-03", calendar: calendar)

        // A recent mtime means the file may hold unscanned in-window rows; dropping it would
        // force a rediscovery and full reparse on every refresh.
        #expect(await store.fetchFile(path: active.path) != nil)
        #expect(await store.fetchFile(path: stale.path) == nil)
    }
}

extension CostUsageStoreTests {
    @Test
    func `save preserves an existing previous report when protected data exceeds the byte cap`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var cache = CostUsageCache()
        cache.scanSinceKey = "2026-06-01"
        cache.scanUntilKey = "2026-07-01"
        var older = CostUsageFileUsage(
            mtimeUnixMs: 1,
            size: 100,
            days: ["2026-06-05": ["gpt-5.5": [1, 0, 0]]])
        older.sessionId = "older-session"
        var recent = CostUsageFileUsage(
            mtimeUnixMs: 1,
            size: 100,
            days: ["2026-06-28": ["gpt-5.5": [1, 0, 0]]])
        recent.sessionId = "recent-session"
        cache.files = [
            "/sessions/older.jsonl": older,
            "/sessions/recent.jsonl": recent,
        ]
        cache.days = [
            "2026-06-05": ["gpt-5.5": [1, 0, 0]],
            "2026-06-28": ["gpt-5.5": [1, 0, 0]],
        ]
        // Simulate an already pending catch-up pass with a complete previous report.
        cache.codexScanCatchUpPending = true
        cache.codexPreviousReport = CostUsageCodexPreviousReport(
            report: CostUsageDailyReport(data: [
                CostUsageDailyReport.Entry(
                    date: "2026-06-05",
                    inputTokens: 1,
                    outputTokens: 0,
                    totalTokens: 1,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ], summary: nil),
            cache: cache,
            reportSinceKey: "2026-06-01",
            reportUntilKey: "2026-07-01")

        let result = store.syncSaveCodexCache(
            cache,
            calendar: .current,
            requestedScanWindow: (sinceKey: "2026-06-01", untilKey: "2026-07-01"),
            reportWindow: (sinceKey: "2026-06-01", untilKey: "2026-07-01"),
            fileBudgetBytes: 1)

        #expect(result.catchUpRequired == false)
        let metadata = await store.fetchMetadata()
        let payload = try #require(metadata.previousReportPayload)
        let preserved = try JSONDecoder().decode(CostUsageCodexPreviousReport.self, from: payload)
        #expect(preserved.data.count == 1)
        #expect(preserved.data.first?.date == "2026-06-05")
        #expect(preserved.data.contains { $0.date == "2026-06-28" } == false)
    }

    @Test
    func `save over byte cap keeps non-gregorian in window report intact`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var cache = CostUsageCache()
        cache.scanSinceKey = "2026-06-01"
        cache.scanUntilKey = "2026-07-01"
        var entry = CostUsageFileUsage(
            mtimeUnixMs: 1,
            size: 100,
            days: ["2026-06-05": ["gpt-5.5": [1, 0, 0]]])
        entry.sessionId = "in-window-session"
        cache.files = ["/sessions/in-window.jsonl": entry]
        cache.days = ["2026-06-05": ["gpt-5.5": [1, 0, 0]]]

        let result = store.syncSaveCodexCache(
            cache,
            calendar: calendar,
            requestedScanWindow: (sinceKey: "2026-06-01", untilKey: "2026-07-01"),
            reportWindow: (sinceKey: "2026-06-01", untilKey: "2026-07-01"),
            fileBudgetBytes: 1)
        let report = await store.readReport(sinceDay: "2026-06-01", untilDay: "2026-07-01")

        #expect(result.catchUpRequired == false)
        #expect(await store.fetchMetadata().previousReportPayload == nil)
        #expect(report.aggregates.map(\.day) == ["2026-06-05"])
        #expect(report.aggregates.contains { $0.day == "1483-06-05" } == false)
    }
}

extension CostUsageStoreTests {
    @Test
    func `narrow dashboard windows preserve wider retained cache under byte pressure`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let calendar = CostUsageScanner.CostUsageDayRange.localGregorianCalendar()
        let retainedWindow = (sinceKey: "2025-08-15", untilKey: "2026-08-14")
        let olderDay = "2026-01-15"
        let recentDay = "2026-08-14"
        let model = "gpt-5.5"
        let olderPath = "/rollouts/older.jsonl"
        let recentPath = "/rollouts/recent.jsonl"

        func usage(day: String, mtimeUnixMs: Int64) -> CostUsageFileUsage {
            var value = CostUsageFileUsage(
                mtimeUnixMs: mtimeUnixMs,
                size: 500,
                days: [day: [model: [1, 0, 0]]])
            value.parsedBytes = 500
            value.codexScanComplete = true
            return value
        }

        let olderUsage = usage(day: olderDay, mtimeUnixMs: 1)
        let recentUsage = usage(day: recentDay, mtimeUnixMs: 2)
        var cache = CostUsageCache()
        cache.scanSinceKey = retainedWindow.sinceKey
        cache.scanUntilKey = retainedWindow.untilKey
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        cache.files = [olderPath: olderUsage, recentPath: recentUsage]
        cache.days = olderUsage.days.merging(recentUsage.days) { _, recent in recent }

        let seeded = store.syncSaveCodexCache(
            cache,
            calendar: calendar,
            requestedScanWindow: retainedWindow,
            fileBudgetBytes: 1)
        #expect(seeded.deletedRows == 0)
        #expect(seeded.rowCount == 2)

        let dashboardWindows = [
            (sinceKey: "2026-07-16", skipIdenticalContent: true),
            (sinceKey: "2026-08-08", skipIdenticalContent: false),
        ]
        for dashboardWindow in dashboardWindows {
            let result = store.syncSaveCodexCache(
                cache,
                calendar: calendar,
                requestedScanWindow: (sinceKey: dashboardWindow.sinceKey, untilKey: recentDay),
                fileBudgetBytes: 1,
                skipIdenticalContent: dashboardWindow.skipIdenticalContent)
            let report = await store.readReport(
                sinceDay: retainedWindow.sinceKey,
                untilDay: retainedWindow.untilKey)
            let metadata = await store.fetchMetadata()

            #expect(result.catchUpRequired == false)
            #expect(result.deletedRows == 0)
            #expect(result.rowCount == 2)
            #expect(result.fileBytes > 1)
            #expect(await store.fetchFile(path: olderPath) != nil)
            #expect(await store.fetchFile(path: recentPath) != nil)
            #expect(report.aggregates.map(\.day) == [olderDay, recentDay])
            #expect(metadata.scanSinceDay == retainedWindow.sinceKey)
            #expect(metadata.scanUntilDay == retainedWindow.untilKey)
        }
    }

    @Test
    func `row budget deletes oldest rows to cap`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        for index in 0..<10 {
            let file = Self.file(path: "/rollouts/\(index).jsonl", day: "2026-08-01", updatedAt: Int64(index))
            #expect(await store.upsertFile(file))
        }

        let result = await store.enforceBudgets(maxRows: 3, maxFileBytes: Int64.max)
        #expect(result.rowCount <= 3)
        #expect(result.deletedRows >= 7)
    }

    @Test
    func `file size budget reclaims bytes after incremental vacuum`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        for index in 0..<8 {
            let file = Self.file(path: "/rollouts/\(index).jsonl", day: "2026-08-01", updatedAt: Int64(index))
            #expect(await store.upsertFile(file))
            let row = CostUsageStoreUsageRow(
                path: file.path,
                rowIndex: 0,
                payload: Data(repeating: UInt8(index), count: 256 * 1024))
            #expect(await store.replaceUsageRows(path: file.path, rows: [row]))
        }
        let before = await store.fileSizeBytes()
        let limit = max(1, before / 2)

        let result = await store.enforceBudgets(maxRows: .max, maxFileBytes: limit)
        #expect(result.fileBytes < before)
        #expect(result.deletedRows > 0)
    }

    @Test
    func `empty append and merge are no ops`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)

        #expect(await store.appendTokenSnapshots([]))
        #expect(await store.mergeDayAggregates([]))
        #expect(await (store.readSnapshot()).files.isEmpty)
    }

    @Test
    func `budget pruning uses the requested window and narrows retained coverage`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        #expect(await store.upsertFile(Self.file(path: "/rollouts/stale.jsonl", day: "2026-06-01", updatedAt: 1)))
        #expect(await store.upsertFile(Self.file(path: "/rollouts/current.jsonl", day: "2026-08-01", updatedAt: 2)))

        let result = await store.enforceBudgets(
            maxRows: 1,
            maxFileBytes: .max,
            requestedSinceDay: "2026-07-31",
            requestedUntilDay: "2026-08-02")

        #expect(result.rowCount == 1)
        #expect(await store.fetchFile(path: "/rollouts/stale.jsonl") == nil)
        #expect(await store.fetchFile(path: "/rollouts/current.jsonl") != nil)
        let metadata = await store.fetchMetadata()
        #expect(metadata.scanSinceDay == "2026-07-31")
        #expect(metadata.scanUntilDay == "2026-08-02")
    }

    @Test
    func `budget keeps a recently active zero day entry`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let calendar = CostUsageScanner.CostUsageDayRange.localGregorianCalendar()
        let activeDate = try #require(CostUsageScanner.parseDayKey("2026-08-01", calendar: calendar))
        var active = Self.file(path: "/rollouts/active.jsonl", day: "2026-08-01", updatedAt: 1)
        active.coverageSinceDay = nil
        active.coverageUntilDay = nil
        active.mtimeUnixMs = Int64(activeDate.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        var stale = Self.file(path: "/rollouts/stale-zero.jsonl", day: "2026-08-01", updatedAt: 0)
        stale.coverageSinceDay = nil
        stale.coverageUntilDay = nil
        stale.mtimeUnixMs = 1
        #expect(await store.upsertFile(active))
        #expect(await store.upsertFile(stale))

        _ = await store.enforceBudgets(
            maxRows: 1,
            maxFileBytes: .max,
            requestedSinceDay: "2026-08-01",
            requestedUntilDay: "2026-08-02",
            calendar: calendar)

        #expect(await store.fetchFile(path: active.path) != nil)
        #expect(await store.fetchFile(path: stale.path) == nil)
    }

    @Test
    func `byte budget preserves in window data across repeated enforcement`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let day = "2026-08-01"
        let model = "gpt-5.5"
        for (index, path) in ["/rollouts/one.jsonl", "/rollouts/two.jsonl"].enumerated() {
            let file = Self.file(path: path, day: day, updatedAt: Int64(index))
            #expect(await store.upsertFile(file))
            #expect(await store.replaceUsageRows(path: path, rows: [CostUsageStoreUsageRow(
                path: path,
                rowIndex: 0,
                payload: Data(repeating: UInt8(index), count: 256 * 1024))]))
            #expect(await store.replaceFileDayAggregates(
                path: path,
                aggregates: [Self.aggregate(day: day, model: model, scale: 1)]))
        }
        #expect(await store.mergeDayAggregates([Self.aggregate(day: day, model: model, scale: 2)]))

        let first = await store.enforceBudgets(
            maxRows: .max,
            maxFileBytes: 1,
            requestedSinceDay: day,
            requestedUntilDay: day)
        let second = await store.enforceBudgets(
            maxRows: .max,
            maxFileBytes: 1,
            requestedSinceDay: day,
            requestedUntilDay: day)
        let report = await store.readReport(sinceDay: day, untilDay: day)

        #expect(first.catchUpRequired == false)
        #expect(second.catchUpRequired == false)
        #expect(first.deletedRows == 0)
        #expect(second.deletedRows == 0)
        #expect(first.rowCount == 2)
        #expect(second.rowCount == 2)
        #expect(first.fileBytes > 1)
        #expect(second.fileBytes > 1)
        #expect(await store.fetchUsageRows(path: "/rollouts/one.jsonl").count == 1)
        #expect(await store.fetchUsageRows(path: "/rollouts/two.jsonl").count == 1)
        #expect(report.aggregates == [Self.aggregate(day: day, model: model, scale: 2)])
        #expect(await store.fetchMetadata().catchUpPending == false)
    }

    @Test
    func `row budget never deletes files touching the requested window`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        #expect(await store.upsertFile(Self.file(path: "/rollouts/stale.jsonl", day: "2026-06-01", updatedAt: 0)))
        #expect(await store.upsertFile(Self.file(path: "/rollouts/one.jsonl", day: "2026-08-01", updatedAt: 1)))
        #expect(await store.upsertFile(Self.file(path: "/rollouts/two.jsonl", day: "2026-08-02", updatedAt: 2)))

        let result = await store.enforceBudgets(
            maxRows: 1,
            maxFileBytes: .max,
            requestedSinceDay: "2026-08-01",
            requestedUntilDay: "2026-08-02")

        // The out-of-window file is pruned, but in-window files stay even though the row
        // count remains above the cap: the former entry budget never dropped in-window data.
        #expect(result.rowCount == 2)
        #expect(await store.fetchFile(path: "/rollouts/stale.jsonl") == nil)
        #expect(await store.fetchFile(path: "/rollouts/one.jsonl") != nil)
        #expect(await store.fetchFile(path: "/rollouts/two.jsonl") != nil)
        #expect(await store.fetchMetadata().catchUpPending == false)
    }

    @Test
    func `byte budget removes only data outside the requested window`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        let stale = Self.file(path: "/rollouts/stale.jsonl", day: "2026-06-01", updatedAt: 0)
        let current = Self.file(path: "/rollouts/current.jsonl", day: "2026-08-01", updatedAt: 1)
        for file in [stale, current] {
            #expect(await store.upsertFile(file))
            #expect(await store.replaceUsageRows(path: file.path, rows: [CostUsageStoreUsageRow(
                path: file.path,
                rowIndex: 0,
                payload: Data(repeating: 7, count: 256 * 1024))]))
        }

        let result = await store.enforceBudgets(
            maxRows: .max,
            maxFileBytes: 1,
            requestedSinceDay: "2026-08-01",
            requestedUntilDay: "2026-08-02")

        #expect(result.deletedRows == 1)
        #expect(result.rowCount == 1)
        #expect(result.fileBytes > 1)
        #expect(await store.fetchFile(path: stale.path) == nil)
        #expect(await store.fetchFile(path: current.path) != nil)
        #expect(await store.fetchUsageRows(path: current.path).count == 1)
        #expect(await store.fetchMetadata().catchUpPending == false)
    }

    @Test
    func `byte budget preserves fork parent detail required by a surviving child`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        var parent = Self.file(path: "/rollouts/parent.jsonl", day: "2026-06-01", updatedAt: 1)
        parent.sessionID = "parent-session"
        #expect(await store.upsertFile(parent))
        #expect(await store.upsertForkLineage(CostUsageStoreForkLineage(
            path: parent.path,
            sessionID: "parent-session",
            forkedFromID: nil,
            forkTimestamp: nil,
            dependencyKey: nil,
            subagentState: nil,
            accountingState: nil)))
        #expect(await store.replaceUsageRows(path: parent.path, rows: [CostUsageStoreUsageRow(
            path: parent.path,
            rowIndex: 0,
            payload: Data(repeating: 5, count: 256 * 1024))]))
        var child = Self.file(path: "/rollouts/child.jsonl", day: "2026-08-01", updatedAt: 2)
        child.sessionID = "child-session"
        child.scanState.isComplete = false
        var lineage = Self.lineage(path: child.path)
        lineage.forkedFromID = "parent-session"
        #expect(await store.upsertFile(child))
        #expect(await store.upsertForkLineage(lineage))

        let result = await store.enforceBudgets(
            maxRows: .max,
            maxFileBytes: 1,
            requestedSinceDay: "2026-08-01",
            requestedUntilDay: "2026-08-02")

        let retained = try #require(await store.fetchFile(path: parent.path))
        #expect(result.catchUpRequired == false)
        #expect(retained.parsedBytes == parent.parsedBytes)
        #expect(retained.scanState.isComplete)
        #expect(await store.fetchUsageRows(path: parent.path).count == 1)
        #expect(await store.fetchFile(path: child.path) != nil)
        #expect(await store.fetchMetadata().catchUpPending == false)
    }

    @Test
    func `read only WAL reader keeps a consistent snapshot during write`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root)
        #expect(await store.upsertFile(Self.file(path: "/rollouts/one.jsonl", day: "2026-08-01")))
        let reader = try SQLiteTestConnection(url: store.databaseURL, readOnly: true)
        try reader.execute("BEGIN")
        #expect(try reader.scalarInt("SELECT COUNT(*) FROM files") == 1)

        #expect(await store.upsertFile(Self.file(path: "/rollouts/two.jsonl", day: "2026-08-01")))
        #expect(try reader.scalarInt("SELECT COUNT(*) FROM files") == 1)
        try reader.execute("COMMIT")
        #expect(try reader.scalarInt("SELECT COUNT(*) FROM files") == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func `write lock held by another process skips the write instead of deleting the store`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = CostUsageStore(cacheRoot: fixture.root, busyTimeoutMilliseconds: 25)
        #expect(await store.upsertFile(Self.file(path: "/rollouts/one.jsonl", day: "2026-08-01")))

        // The CLI cost command scans through CostUsageFetcher and therefore opens its own
        // writable store connection. Hold that cross-process lock past this fixture's short busy timeout.
        let holder = try SQLiteTestConnection(url: store.databaseURL)
        try holder.execute("BEGIN IMMEDIATE")
        try holder.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('holder', '1')")

        let blocked = await store.upsertFile(Self.file(path: "/rollouts/two.jsonl", day: "2026-08-02"))
        #expect(blocked == false)
        #expect(await store.rebuildCount == 0)
        #expect(FileManager.default.fileExists(atPath: store.databaseURL.path))

        try holder.execute("COMMIT")
        #expect(await store.upsertFile(Self.file(path: "/rollouts/two.jsonl", day: "2026-08-02")))
        let reader = try SQLiteTestConnection(url: store.databaseURL, readOnly: true)
        #expect(try reader.scalarInt("SELECT COUNT(*) FROM files") == 2)
        #expect(await store.rebuildCount == 0)
    }
}

// MARK: - Fixtures

extension CostUsageStoreTests {
    private static func file(
        path: String,
        day: String,
        updatedAt: Int64 = 10) -> CostUsageStoreFile
    {
        CostUsageStoreFile(
            path: path,
            inode: 42,
            mtimeUnixMs: 1000,
            size: 500,
            parsedBytes: 400,
            anchor: CostUsageStoreValidationAnchor(indexedBytes: 400, windowStart: 144, sha256: "abc123"),
            scanState: CostUsageStoreScanState(
                targetSize: 500,
                isComplete: true,
                resumePayload: Data([1, 2, 3]),
                tokenTimestampsMonotonic: true,
                nextUsageRowIndex: 7,
                lastModel: "gpt-5.6-sol",
                lastTurnID: "turn-1",
                fileIdentity: "1:42",
                detailsPayload: Data([4, 5, 6])),
            sessionID: "session-\(path)",
            coverageSinceDay: day,
            coverageUntilDay: day,
            updatedAtUnixMs: updatedAt)
    }

    private static func snapshot(
        path: String,
        eventIndex: Int,
        day: String = "2026-08-01") -> CostUsageStoreTokenSnapshot
    {
        CostUsageStoreTokenSnapshot(
            path: path,
            eventIndex: eventIndex,
            timestamp: "2026-08-01T12:00:00Z",
            timestampUnixMs: 1_754_046_000_000 + Int64(eventIndex),
            day: day,
            last: CostUsageStoreTotals(input: 2, cached: 1, output: 3, reasoning: 1),
            total: CostUsageStoreTotals(input: 20, cached: 10, output: 30, reasoning: 5),
            endOffset: 100 + Int64(eventIndex))
    }

    private static func aggregate(
        day: String,
        model: String,
        scale: Int64) -> CostUsageStoreDayAggregate
    {
        CostUsageStoreDayAggregate(
            day: day,
            model: model,
            inputTokens: 10 * scale,
            cachedTokens: 2 * scale,
            outputTokens: 3 * scale,
            reasoningTokens: 1 * scale,
            requestCount: 1 * scale,
            authoritativeCostNanos: 1000 * scale,
            standardInputTokens: 6 * scale,
            standardCachedTokens: 1 * scale,
            standardOutputTokens: 2 * scale,
            priorityInputTokens: 4 * scale,
            priorityCachedTokens: 1 * scale,
            priorityOutputTokens: 1 * scale,
            standardTokens: 9 * scale,
            priorityTokens: 6 * scale)
    }

    private static func lineage(path: String) -> CostUsageStoreForkLineage {
        CostUsageStoreForkLineage(
            path: path,
            sessionID: "child-session",
            forkedFromID: "parent-session",
            forkTimestamp: "2026-08-01T11:00:00Z",
            dependencyKey: "parent-key",
            subagentState: Data([4, 5]),
            accountingState: Data([6, 7]))
    }

    private static func bufferedLine(
        path: String,
        kind: CostUsageStoreBufferedLineKind,
        index: Int) -> CostUsageStoreBufferedLine
    {
        CostUsageStoreBufferedLine(
            path: path,
            kind: kind,
            lineIndex: index,
            ordinal: index + 10,
            endOffset: Int64(index + 100),
            payload: Data([UInt8(index), 9, 8]))
    }

    private static func discoveryState(paths: [String]) -> CostUsageStoreDiscoveryState {
        CostUsageStoreDiscoveryState(
            roots: ["/root"],
            generation: "generation-1",
            directoryPaths: ["/root/2026/08/01"],
            nextDirectoryIndex: 1,
            filePaths: paths,
            nextFileIndex: paths.count,
            filePathBySessionID: paths.isEmpty ? [:] : ["old-session": paths[0]],
            missingSessionIDs: ["old-session"],
            pendingSessionIDs: ["old-session"],
            validationDirectoryIndex: 2,
            isComplete: false,
            payload: Data([1, 3, 5]))
    }

    private static func accumulator(path: String) -> CostUsageStoreAccumulator {
        CostUsageStoreAccumulator(
            path: path,
            eventCount: 12,
            nextUsageRowIndex: 9,
            countedTotals: CostUsageStoreTotals(input: 10, cached: 2, output: 3, reasoning: 1),
            rawTotalsBaseline: CostUsageStoreTotals(input: 8, cached: 1, output: 2, reasoning: nil),
            rawTotalsWatermark: CostUsageStoreTotals(input: 12, cached: 3, output: 4, reasoning: 1),
            sawDivergentTotals: true,
            sawInterleavedTotals: true,
            seenRawTotals: [CostUsageStoreTotals(input: 9, cached: 1, output: 2, reasoning: nil)],
            updatedAtUnixMs: 99)
    }

    private static func metadata() -> CostUsageStoreMetadata {
        CostUsageStoreMetadata(
            lastScanUnixMs: 100,
            scanSinceDay: "2026-08-01",
            scanUntilDay: "2026-08-03",
            timeZoneIdentifier: "UTC",
            pricingKey: "pricing-v1",
            priorityMetadataKey: "priority-v1",
            catchUpPending: true,
            processedBytes: 100,
            totalBytes: 200,
            completedFiles: 2,
            totalFiles: 4,
            scanInventoryPaths: ["/root/2026/08/01/session.jsonl"],
            rootMtimes: ["/root": 123],
            previousReportPayload: Data([2, 4, 6]),
            priorityTurnStatePayload: Data([1, 3, 5]),
            projectMetadataVersion: 2,
            scannedSources: CodexHistorySources(
                window: .init(.init(since: Date(timeIntervalSince1970: 0), until: Date(timeIntervalSince1970: 1))),
                sessionFiles: Data([7, 8]),
                prices: "pricing-v1"))
    }
}

private struct StoreFixture: Sendable {
    let root: URL

    init() throws {
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexBar-CostUsageStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
    }

    var databaseURL: URL {
        self.root
            .appendingPathComponent("cost-usage", isDirectory: true)
            .appendingPathComponent("cost-usage.sqlite", isDirectory: false)
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.root)
    }
}

private final class SQLiteTestConnection: @unchecked Sendable {
    enum TestError: Error {
        case sqlite(Int32)
    }

    private var database: OpaquePointer?

    init(url: URL, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let result = sqlite3_open_v2(url.path, &self.database, flags, nil)
        guard result == SQLITE_OK else { throw TestError.sqlite(result) }
        sqlite3_busy_timeout(self.database, 5000)
    }

    deinit {
        if let database {
            sqlite3_close_v2(database)
        }
    }

    func execute(_ sql: String) throws {
        let result = sqlite3_exec(self.database, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw TestError.sqlite(result) }
    }

    func scalarInt(_ sql: String) throws -> Int64 {
        var statement: OpaquePointer?
        let prepare = sqlite3_prepare_v2(self.database, sql, -1, &statement, nil)
        guard prepare == SQLITE_OK, let statement else { throw TestError.sqlite(prepare) }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else { throw TestError.sqlite(result) }
        return sqlite3_column_int64(statement, 0)
    }

    static func execute(at url: URL, sql: String) throws {
        try Self(url: url).execute(sql)
    }

    static func indexNames(at url: URL) throws -> Set<String> {
        let connection = try Self(url: url, readOnly: true)
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(
            connection.database,
            "SELECT name FROM sqlite_master WHERE type = 'index'",
            -1,
            &statement,
            nil)
        guard result == SQLITE_OK, let statement else { throw TestError.sqlite(result) }
        defer { sqlite3_finalize(statement) }
        var names: Set<String> = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let value = sqlite3_column_text(statement, 0) {
                names.insert(String(cString: value))
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw TestError.sqlite(step) }
        return names
    }
}

extension CostUsageStoreTests {
    @Test
    func `aggregate writes retention and budgets cannot change another home`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = CostUsageStore(cacheRoot: fixture.root, home: "/fixture/home-a/sessions")
        let second = CostUsageStore(cacheRoot: fixture.root, home: "/fixture/home-b/sessions")
        for (store, path) in [(first, "/fixture/a.jsonl"), (second, "/fixture/b.jsonl")] {
            #expect(await store.upsertFile(Self.file(path: path, day: "2026-07-01")))
            #expect(await store.appendTokenSnapshots([Self.snapshot(path: path, eventIndex: 0)]))
            let aggregate = Self.aggregate(day: "2026-07-01", model: "fixture-model", scale: 1)
            #expect(await store.replaceFileDayAggregates(path: path, aggregates: [aggregate]))
            #expect(await store.mergeDayAggregates([aggregate]))
            #expect(await store.setDiscoveryState(Self.discoveryState(paths: [path])))
        }
        let preserved = await first.readSnapshot()
        #expect(preserved.dayAggregates.map(\.inputTokens) == [10])
        #expect(await !(second.deleteFile(path: "/fixture/a.jsonl")))
        #expect(await !(second.upsertFile(Self.file(path: "/fixture/a.jsonl", day: "2026-08-01"))))
        #expect(await second.rebuildCount == 0)
        _ = await second.retainDayWindow(sinceDay: "2026-08-01", untilDay: "2026-08-01")
        #expect(await second.readSnapshot().files.isEmpty)
        #expect(await second.readSnapshot().dayAggregates.isEmpty)
        _ = await second.enforceBudgets(maxRows: 0, maxFileBytes: 0)
        #expect(await first.readSnapshot() == preserved)
        #expect(await first.rebuildCount == 0)
    }

    @Test
    func `reading one home does not visit another homes rows`() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let first = CostUsageStore(cacheRoot: fixture.root, home: "/fixture/home-a/sessions")
        let second = CostUsageStore(cacheRoot: fixture.root, home: "/fixture/home-b/sessions")
        #expect(await first.upsertFile(Self.file(path: "/fixture/a.jsonl", day: "2026-08-01")))
        let (expected, smallWork) = try await first.measureSQLWork { $0.readSnapshot() }
        // Only the selected home's index range should be traversed, even with many other rows.
        for index in 0..<1000 {
            let path = "/fixture/b-\(index).jsonl"
            #expect(await second.upsertFile(Self.file(path: path, day: "2026-08-01")))
            #expect(await second.appendTokenSnapshots([Self.snapshot(path: path, eventIndex: 0)]))
        }
        let (actual, largeWork) = try await first.measureSQLWork { $0.readSnapshot() }
        #expect(actual == expected)
        #expect(largeWork.virtualMachineSteps <= smallWork.virtualMachineSteps + 100)
        #expect(largeWork.statements == smallWork.statements)
    }
}
