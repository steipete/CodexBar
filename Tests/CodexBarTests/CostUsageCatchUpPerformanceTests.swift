import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct CostUsageCatchUpPerformanceTests {
    @Test
    func `retained scans drop legacy price maps just like SQLite decoding`() throws {
        let fixture = try ReadWorkFixture(fileCount: 1, rowsPerFile: 4)
        defer { fixture.remove() }
        let loaded = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        defer { loaded.release() }
        var cache = loaded.cache
        let path = try #require(cache.files.keys.min())
        cache.files[path]?.codexPrioritySurchargeNanos = [ReadWorkFixture.day: [ReadWorkFixture.model: 42]]
        cache.files[path]?.codexStandardCostNanos = [ReadWorkFixture.day: [ReadWorkFixture.model: 100]]
        cache.files[path]?.codexPriorityCostNanos = [ReadWorkFixture.day: [ReadWorkFixture.model: 200]]
        cache.files[path]?.claudeRows = []
        #expect(!fixture.save(cache, load: loaded).catchUpRequired)
        let warm = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        defer { warm.release() }
        let cold = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
            .syncLoadCodexScan(calendar: fixture.calendar)
        defer { cold.release() }
        #expect(warm.cache == cold.cache)
        #expect(warm.cache.files[path]?.codexPrioritySurchargeNanos == nil)
        #expect(warm.cache.files[path]?.codexStandardCostNanos == nil)
        #expect(warm.cache.files[path]?.codexPriorityCostNanos == nil)
        #expect(warm.cache.files[path]?.claudeRows == nil)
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
                codexRequests: .loaded([
                    CostUsageScanner.CodexUsageRow(
                        day: dayKey, model: "gpt-5.4", turnID: "t1", eventIndex: 0, input: 100, cached: 10, output: 5),
                ]),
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
            #expect(warmLoad.cache.files["/session-a.jsonl"]?.storedAggregates?.first?.requestCount == 1)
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
                    codexRequests: .loaded([
                        CostUsageScanner.CodexUsageRow(
                            day: dayKey,
                            model: "gpt-5.4",
                            turnID: "t2",
                            eventIndex: 0,
                            input: 200,
                            cached: 20,
                            output: 10),
                    ]),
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
            #expect(reloadWork.usageRows == 0)
            #expect(reloadWork.fileDetailsDecodeAttempts == 2)
        }
    }
}
