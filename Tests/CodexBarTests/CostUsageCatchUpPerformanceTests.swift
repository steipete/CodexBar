import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct CostUsageCatchUpPerformanceTests {
    @Test
    func `codex path key string fast path matches standardized file URL`() {
        let samples = [
            "/Users/example/.codex/sessions/2026/05/13/rollout-1.jsonl",
            "/private/var/folders/ab/cd/T/codex/rollout.jsonl",
            "/var/folders/ab/cd/T/codex/rollout.jsonl",
            "/Users/example/.codex/sessions//2026/./05/../05/rollout.jsonl",
            "/Users/example/.codex/sessions/",
            "/Users/example/.codex/sessions/.",
            "/Users/example/.codex/sessions/..",
            "/",
            "relative/rollout.jsonl",
        ]
        for path in samples {
            let expected = CostUsageScanner.codexPathKey(URL(fileURLWithPath: path, isDirectory: false))
            #expect(CostUsageScanner.codexPathKey(path: path) == expected)
        }
    }

    @Test
    func `changed codex save retains scan baseline and reloads after external write`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let calendar = Calendar.current
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day, calendar: calendar)
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: store.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder

        await CostUsageStoreTestHooks.$current.withValue(hooks) {
            let initialLoad = await store.loadCodexScan(calendar: calendar)
            var cache = initialLoad.cache
            cache.scanSinceKey = dayKey
            cache.scanUntilKey = dayKey
            cache.days[dayKey] = ["gpt-5.4": [100, 10, 5]]
            cache.files["/session-a.jsonl"] = CostUsageFileUsage(
                mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
                size: 100,
                days: [dayKey: ["gpt-5.4": [100, 10, 5]]],
                parsedBytes: 100,
                sessionId: "sess-a",
                codexCostCacheComplete: true,
                codexRows: [
                    CostUsageScanner.CodexUsageRow(
                        day: dayKey, model: "gpt-5.4", turnID: "t1", eventIndex: 0, input: 100, cached: 10, output: 5),
                ],
                codexScanComplete: true)
            let firstSave = await store.saveCodexCache(
                cache,
                calendar: calendar,
                requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
                receipt: initialLoad.receipt)
            #expect(!firstSave.catchUpRequired)

            // Subsequent load on the same store reuses retainedCodexScan without hitting SQLite.
            recorder.reset()
            let warmLoad = await store.loadCodexScan(calendar: calendar)
            let warmWork = recorder.snapshot()
            #expect(warmLoad.cache.files["/session-a.jsonl"]?.codexRows?.count == 1)
            #expect(warmWork.usageRows == 0)
            #expect(warmWork.fileDetailsDecodeAttempts == 0)

            // Mutate through a second independent store connection (external writer).
            var unrecordedHooks = CostUsageStoreTestHooks.current
            unrecordedHooks.readWorkRecorder = nil
            await CostUsageStoreTestHooks.$current.withValue(unrecordedHooks) {
                let externalStore = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
                let externalLoad = await externalStore.loadCodexScan(calendar: calendar)
                var externalCache = externalLoad.cache
                externalCache.files["/session-b.jsonl"] = CostUsageFileUsage(
                    mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
                    size: 200,
                    days: [dayKey: ["gpt-5.4": [200, 20, 10]]],
                    parsedBytes: 200,
                    sessionId: "sess-b",
                    codexCostCacheComplete: true,
                    codexRows: [
                        CostUsageScanner.CodexUsageRow(
                            day: dayKey,
                            model: "gpt-5.4",
                            turnID: "t2",
                            eventIndex: 0,
                            input: 200,
                            cached: 20,
                            output: 10),
                    ],
                    codexScanComplete: true)
                _ = await externalStore.saveCodexCache(
                    externalCache,
                    calendar: calendar,
                    requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
                    receipt: externalLoad.receipt)
            }

            // Original store must detect the external write via databaseStamp and reload both files.
            recorder.reset()
            let reloaded = await store.loadCodexScan(calendar: calendar)
            let reloadWork = recorder.snapshot()
            #expect(reloaded.cache.files.count == 2)
            #expect(reloadWork.usageRows == 2)
            #expect(reloadWork.fileDetailsDecodeAttempts == 2)
        }
    }

    @Test
    func `lazy remember codex rows deduplicates duplicate session and file rows`() {
        var state = CostUsageScanner.CodexScanState()
        let row = CostUsageScanner.CodexUsageRow(
            day: "2026-05-10",
            model: "gpt-5.4",
            turnID: "turn-1",
            eventIndex: 0,
            input: 100,
            cached: 10,
            output: 5,
            responseID: "resp-1")
        CostUsageScanner.rememberCodexRows([row], sessionId: "sess-1", fileIdentity: "/a.jsonl", state: &state)
        // Unique sessions remain lazy until another call inspects that scope.
        #expect(state.seenCodexUsageRowKeys.isEmpty)
        #expect(state.pendingCodexUsageRowsByScope["sess-1"]?.count == 1)

        let deduped = CostUsageScanner.uniqueCodexRows(
            rows: [row],
            sessionId: "sess-1",
            fileIdentity: "/b.jsonl",
            state: &state)
        #expect(deduped.isEmpty)
        #expect(state.pendingCodexUsageRowsByScope["sess-1"] == nil)
        #expect(!state.seenCodexUsageRowKeys.isEmpty)

        // Nil-session rows sharing a fileIdentity scope also deduplicate identically.
        let nilSessionRow = CostUsageScanner.CodexUsageRow(
            day: "2026-05-10",
            model: "gpt-5.4",
            turnID: "turn-2",
            eventIndex: 1,
            input: 50,
            cached: 0,
            output: 5,
            responseID: "resp-2")
        CostUsageScanner.rememberCodexRows(
            [nilSessionRow], sessionId: nil, fileIdentity: "/same.jsonl", state: &state)
        let dedupedNil = CostUsageScanner.uniqueCodexRows(
            rows: [nilSessionRow], sessionId: nil, fileIdentity: "/same.jsonl", state: &state)
        #expect(dedupedNil.isEmpty)
    }

    @Test
    func `custom pricing empty overlay short circuits and report skips out of window files`() throws {
        #expect(CostUsageCustomPricing.empty.rates(providerID: "openai", model: "gpt-5.4") == nil)

        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let oldDay = try env.makeLocalNoon(year: 2025, month: 10, day: 1)
        let recentDay = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let calendar = Calendar.current
        let range = CostUsageScanner.CostUsageDayRange(since: recentDay, until: recentDay, calendar: calendar)
        let oldKey = CostUsageScanner.CostUsageDayRange.dayKey(from: oldDay, calendar: calendar)
        let recentKey = CostUsageScanner.CostUsageDayRange.dayKey(from: recentDay, calendar: calendar)

        let recentRow = CostUsageScanner.CodexUsageRow(
            day: recentKey,
            model: "gpt-5.4",
            turnID: "t-recent",
            eventIndex: 0,
            input: 1000,
            cached: 100,
            output: 50)
        let oldRow = CostUsageScanner.CodexUsageRow(
            day: oldKey,
            model: "gpt-5.4",
            turnID: "t-old",
            eventIndex: 0,
            input: 5000,
            cached: 0,
            output: 200)

        var fullCache = CostUsageCache()
        fullCache.days[oldKey] = ["gpt-5.4": [5000, 0, 200]]
        fullCache.days[recentKey] = ["gpt-5.4": [1000, 100, 50]]
        fullCache.files["/old.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: 1,
            size: 100,
            days: [oldKey: ["gpt-5.4": [5000, 0, 200]]],
            parsedBytes: 100,
            sessionId: "old",
            codexCostCacheComplete: true,
            codexRows: [oldRow],
            codexScanComplete: true)
        fullCache.files["/recent.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: 2,
            size: 100,
            days: [recentKey: ["gpt-5.4": [1000, 100, 50]]],
            parsedBytes: 100,
            sessionId: "recent",
            codexCostCacheComplete: true,
            codexRows: [recentRow],
            codexScanComplete: true)

        var windowOnlyCache = CostUsageCache()
        windowOnlyCache.days[recentKey] = fullCache.days[recentKey]
        windowOnlyCache.files["/recent.jsonl"] = fullCache.files["/recent.jsonl"]

        let fullReport = CostUsageScanner.buildCodexReportFromCache(cache: fullCache, range: range)
        let windowReport = CostUsageScanner.buildCodexReportFromCache(cache: windowOnlyCache, range: range)
        #expect(fullReport.data.count == windowReport.data.count)
        #expect(fullReport.summary?.totalInputTokens == windowReport.summary?.totalInputTokens)
        #expect(fullReport.summary?.totalOutputTokens == windowReport.summary?.totalOutputTokens)
        #expect(fullReport.summary?.totalCostUSD == windowReport.summary?.totalCostUSD)
        #expect(fullReport.summary?.totalInputTokens == 1000)
    }

    @Test
    func `enforce budgets stops after finding all retained files protected`() async throws {
        let fixture = try CostUsageTestEnvironment()
        defer { fixture.cleanup() }
        let day = try fixture.makeLocalNoon(year: 2026, month: 5, day: 10)
        let calendar = Calendar.current
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day, calendar: calendar)
        let store = CostUsageStore(cacheRoot: fixture.cacheRoot, home: fixture.codexStoreHome)
        let load = await store.loadCodexScan(calendar: calendar)
        var cache = load.cache
        cache.scanSinceKey = dayKey
        cache.scanUntilKey = dayKey
        cache.days[dayKey] = ["gpt-5.4": [100, 0, 10]]
        cache.files["/protected-1.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
            size: 100,
            days: [dayKey: ["gpt-5.4": [100, 0, 10]]],
            parsedBytes: 100,
            sessionId: "p1",
            codexCostCacheComplete: true,
            codexScanComplete: true)
        cache.files["/protected-2.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
            size: 100,
            days: [dayKey: ["gpt-5.4": [100, 0, 10]]],
            parsedBytes: 100,
            sessionId: "p2",
            codexCostCacheComplete: true,
            codexScanComplete: true)
        let result = await store.saveCodexCache(
            cache,
            calendar: calendar,
            requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
            rowBudget: 1,
            fileBudgetBytes: 1,
            receipt: load.receipt)
        #expect(result.deletedRows == 0)
        #expect(result.rowCount == 2)
        #expect(!result.catchUpRequired)
    }

    @Test
    func `changed codex save does not certify retained baseline after unaccounted trigger write`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let calendar = Calendar.current
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day, calendar: calendar)
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)

        let seedLoad = await store.loadCodexScan(calendar: calendar)
        var seedCache = seedLoad.cache
        seedCache.scanSinceKey = dayKey
        seedCache.scanUntilKey = dayKey
        seedCache.days[dayKey] = ["gpt-5.4": [100, 10, 5]]
        seedCache.files["/session-a.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
            size: 100,
            days: [dayKey: ["gpt-5.4": [100, 10, 5]]],
            parsedBytes: 100,
            sessionId: "sess-a",
            codexCostCacheComplete: true,
            codexRows: [
                CostUsageScanner.CodexUsageRow(
                    day: dayKey, model: "gpt-5.4", turnID: "t1", eventIndex: 0, input: 100, cached: 10, output: 5),
            ],
            codexScanComplete: true)
        let seedSave = await store.saveCodexCache(
            seedCache,
            calendar: calendar,
            requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
            receipt: seedLoad.receipt)
        #expect(!seedSave.catchUpRequired)

        // Install the same unaccounted-write trigger used by CostUsageWarmScannerPassDecodeTests.
        let writer = try BaselineSQLiteConnection(url: store.databaseURL)
        try writer.execute("""
        CREATE TRIGGER change_content AFTER UPDATE ON scan_metadata
        BEGIN DELETE FROM usage_rows WHERE rowid = (SELECT MIN(rowid) FROM usage_rows); END
        """)

        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: store.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder
        await CostUsageStoreTestHooks.$current.withValue(hooks) {
            let load = await store.loadCodexScan(calendar: calendar)
            var updated = load.cache
            updated.days[dayKey] = ["gpt-5.4": [300, 30, 15]]
            updated.files["/session-b.jsonl"] = CostUsageFileUsage(
                mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
                size: 200,
                days: [dayKey: ["gpt-5.4": [200, 20, 10]]],
                parsedBytes: 200,
                sessionId: "sess-b",
                codexCostCacheComplete: true,
                codexRows: [
                    CostUsageScanner.CodexUsageRow(
                        day: dayKey,
                        model: "gpt-5.4",
                        turnID: "t2",
                        eventIndex: 0,
                        input: 200,
                        cached: 20,
                        output: 10),
                ],
                codexScanComplete: true)
            _ = await store.saveCodexCache(
                updated,
                calendar: calendar,
                requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
                receipt: load.receipt)

            // The trigger deleted 1 of the 2 usage rows inside setMetadata, so total_changes
            // exceeded the expected write count. Next load must reload from SQLite and match
            // a fresh store read rather than returning the deleted row from memory.
            recorder.reset()
            let reloaded = await store.loadCodexScan(calendar: calendar)
            let reloadWork = recorder.snapshot()
            #expect(reloadWork.usageRowDecodeAttempts == 1)
            let persistedRows = await store.readSnapshot().usageRows.count
            #expect(persistedRows == 1)
            let freshStore = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            let freshLoad = await freshStore.loadCodexScan(calendar: calendar)
            #expect(reloaded.cache.files["/session-a.jsonl"]?.codexRows
                == freshLoad.cache.files["/session-a.jsonl"]?.codexRows)
            #expect(reloaded.cache.files["/session-a.jsonl"]?.codexRows?.contains(where: { $0.turnID == "t1" })
                == false)
            #expect(reloaded.cache.files["/session-b.jsonl"]?.codexRows
                == freshLoad.cache.files["/session-b.jsonl"]?.codexRows)
        }
    }

    @Test(arguments: ["write", "commit"])
    func `changed codex save rolls back and avoids retaining baseline on failure`(failure: String) async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let calendar = Calendar.current
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day, calendar: calendar)
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)

        let seedLoad = await store.loadCodexScan(calendar: calendar)
        var seedCache = seedLoad.cache
        seedCache.scanSinceKey = dayKey
        seedCache.scanUntilKey = dayKey
        seedCache.days[dayKey] = ["gpt-5.4": [100, 10, 5]]
        seedCache.files["/session-a.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
            size: 100,
            days: [dayKey: ["gpt-5.4": [100, 10, 5]]],
            parsedBytes: 100,
            sessionId: "sess-a",
            codexCostCacheComplete: true,
            codexRows: [
                CostUsageScanner.CodexUsageRow(
                    day: dayKey, model: "gpt-5.4", turnID: "t1", eventIndex: 0, input: 100, cached: 10, output: 5),
            ],
            codexScanComplete: true)
        let seedSave = await store.saveCodexCache(
            seedCache,
            calendar: calendar,
            requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
            receipt: seedLoad.receipt)
        #expect(!seedSave.catchUpRequired)

        if failure == "write" {
            let writer = try BaselineSQLiteConnection(url: store.databaseURL)
            try writer.execute("""
            CREATE TRIGGER reject_metadata BEFORE UPDATE ON scan_metadata
            BEGIN SELECT RAISE(ABORT, 'synthetic metadata failure'); END
            """)
        }

        let load = await store.loadCodexScan(calendar: calendar)
        if failure == "commit" {
            #expect(await store.rejectSaveCommitForTesting())
        }
        var updated = load.cache
        updated.files["/session-b.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
            size: 200,
            days: [dayKey: ["gpt-5.4": [200, 20, 10]]],
            parsedBytes: 200,
            sessionId: "sess-b",
            codexCostCacheComplete: true,
            codexRows: [
                CostUsageScanner.CodexUsageRow(
                    day: dayKey, model: "gpt-5.4", turnID: "t2", eventIndex: 0, input: 200, cached: 20, output: 10),
            ],
            codexScanComplete: true)
        let saveResult = await store.saveCodexCache(
            updated,
            calendar: calendar,
            requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
            receipt: load.receipt)
        #expect(saveResult.catchUpRequired)
        if failure == "commit" {
            #expect(await store.rejectSaveCommitForTesting(false))
        }

        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: store.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder
        await CostUsageStoreTestHooks.$current.withValue(hooks) {
            let fresh = await store.loadCodexScan(calendar: calendar)
            #expect(recorder.snapshot().usageRowDecodeAttempts == 1)
            #expect(fresh.cache.files.count == 1)
            #expect(fresh.cache.files["/session-b.jsonl"] == nil)
        }
    }

    @Test
    func `retained baseline matches fresh SQLite decode when legacy cost maps are present`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let calendar = Calendar.current
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day, calendar: calendar)
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)

        let load = await store.loadCodexScan(calendar: calendar)
        var cache = load.cache
        cache.scanSinceKey = dayKey
        cache.scanUntilKey = dayKey
        cache.days[dayKey] = ["gpt-5.4": [100, 10, 5]]
        cache.files["/legacy.jsonl"] = CostUsageFileUsage(
            mtimeUnixMs: Int64(day.timeIntervalSince1970 * 1000),
            size: 100,
            days: [dayKey: ["gpt-5.4": [100, 10, 5]]],
            parsedBytes: 100,
            sessionId: "sess-legacy",
            codexCostCacheComplete: true,
            codexPrioritySurchargeNanos: [dayKey: ["gpt-5.4": 42]],
            codexStandardCostNanos: [dayKey: ["gpt-5.4": 100]],
            codexPriorityCostNanos: [dayKey: ["gpt-5.4": 200]],
            codexRows: [
                CostUsageScanner.CodexUsageRow(
                    day: dayKey, model: "gpt-5.4", turnID: "t1", eventIndex: 0, input: 100, cached: 10, output: 5),
            ],
            codexScanComplete: true)
        let save = await store.saveCodexCache(
            cache,
            calendar: calendar,
            requestedScanWindow: (sinceKey: dayKey, untilKey: dayKey),
            receipt: load.receipt)
        #expect(!save.catchUpRequired)

        let warmLoad = await store.loadCodexScan(calendar: calendar)
        let freshStore = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let freshLoad = await freshStore.loadCodexScan(calendar: calendar)
        #expect(warmLoad.cache == freshLoad.cache)
        #expect(warmLoad.cache.files["/legacy.jsonl"]?.codexPrioritySurchargeNanos == nil)
        #expect(warmLoad.cache.files["/legacy.jsonl"]?.codexStandardCostNanos == nil)
        #expect(warmLoad.cache.files["/legacy.jsonl"]?.codexPriorityCostNanos == nil)
    }
}
