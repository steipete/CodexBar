import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageRowsOnDemandTests {
    @Test
    func `a growing session reads only its previous requests during the scan`() throws {
        let history = try GrowingHistory()
        defer { history.env.cleanup() }
        #expect(try history.scan() == 1)
        #expect(history.savedRequests == 2)
    }

    @Test(arguments: [false, true])
    func `a scan that misses requests is discarded and the next one loads them all`(whileSaving: Bool) throws {
        let history = try GrowingHistory()
        defer { history.env.cleanup() }
        let unloaded = CostUsageUnloadedRequests()
        @Sendable func read() {
            #expect(CostUsageFileUsage.RequestRows.stored([], count: 1).requiredRows.isEmpty)
        }
        _ = try history.scan(
            unloaded: unloaded,
            duringScan: { if !whileSaving, unloaded.count < 1 { read() } },
            duringSave: { if whileSaving { read() } })
        #expect(unloaded.count == 1)
        #expect(history.savedRequests == 1)

        #expect(try history.scan(unloaded: unloaded) == 8)
        #expect(history.savedRequests == 2)
    }

    /// Eight scanned sessions; the first one has since gained a second request.
    private struct GrowingHistory {
        let env: CostUsageTestEnvironment
        let store: CostUsageStore
        private let day: Date
        private let grown: URL
        private let options: CostUsageScanner.Options

        init() throws {
            let env = try CostUsageTestEnvironment()
            let day = try env.makeLocalNoon(year: 2026, month: 8, day: 1)
            let iso = env.isoString(for: day)
            let event = #"{"type":"event_msg","timestamp":"\#(iso)","payload":{"type":"token_count","#
                + #""info":{"last_token_usage":{"input_tokens":10,"output_tokens":3}}}}"# + "\n"
            let files = try (0..<8).map { i in
                let session = #"{"type":"session_meta","timestamp":"\#(iso)","payload":{"id":"sample-\#(i)"}}"#
                let model = #"{"type":"turn_context","timestamp":"\#(iso)","payload":{"model":"gpt-5.4"}}"#
                return try env.writeCodexSessionFile(
                    day: day, filename: "sample-\(i).jsonl", contents: "\(session)\n\(model)\n\(event)")
            }
            var options = CostUsageScanner.Options(
                codexSessionsRoot: env.codexSessionsRoot,
                cacheRoot: env.cacheRoot,
                codexTraceDatabaseURL: env.root.appendingPathComponent("missing-trace.sqlite"))
            options.refreshMinIntervalSeconds = 0
            self.env = env
            self.store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            self.day = day
            self.grown = files[0]
            self.options = options
            _ = try self.scan()
            let handle = try FileHandle(forWritingTo: files[0])
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(event.utf8))
        }

        var savedRequests: Int? {
            self.store.syncLoadCodexCache(calendar: self.options.calendar).files[self.grown.path]?.codexRows?.count
        }

        /// Returns how many stored requests were decoded. `duringScan` runs once the grown session was loaded.
        func scan(
            unloaded: CostUsageUnloadedRequests? = nil,
            duringScan: @escaping () -> Void = {},
            duringSave: @escaping @Sendable () -> Void = {}) throws -> Int
        {
            let recorder = CostUsageStoreReadWorkRecorder(databaseURL: self.store.databaseURL)
            var hooks = CostUsageStoreTestHooks.current
            hooks.readWorkRecorder = recorder
            hooks.scanStoreOverride = self.store
            hooks.unloadedRequests = unloaded
            hooks.saveCycleCheckpoint = { _ in duringSave() }
            try CostUsageStoreTestHooks.$current.withValue(hooks) {
                _ = try CostUsageScanner.loadDailyReportCancellable(
                    provider: .codex,
                    since: self.day,
                    until: self.day,
                    now: self.day,
                    options: self.options,
                    buildCodexReport: false,
                    checkCancellation: { if recorder.snapshot().usageRowDecodeAttempts > 0 { duringScan() } })
            }
            return recorder.snapshot().usageRowDecodeAttempts
        }
    }
}

#if os(macOS)
extension CostUsageRowsOnDemandTests {
    @Test
    func `an unindexed request forces source repair even with a valid next ordinal`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 29)
        let url = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-repair.jsonl",
            contents: Rollouts.forkParentRollout(env: env, id: "repair", at: day))
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        func scan() -> CostUsageFileUsage? {
            _ = CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
            return CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome).files[url.path]
        }
        let original = try #require(scan())
        let row = try #require(original.codexRows?.first)
        #expect(original.codexNextUsageRowIndex == 1)
        // Simulate an older writer's aggregate fallback without passing through today's save guards.
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let fallback = CostUsageScanner.CodexUsageRow(
            day: row.day,
            model: row.model,
            turnID: row.turnID,
            eventIndex: nil,
            input: row.input,
            cached: row.cached,
            output: row.output)
        #expect(await store.replaceUsageRows(
            path: url.path, rows: [.init(path: url.path, rowIndex: 0, payload: fallback.packedPayload)]))
        #expect(scan()?.codexRows == original.codexRows)
    }

    @Test
    func `a failed first ledger write preserves the parsed report and retries`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 29)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-first.jsonl",
            contents: Rollouts.forkParentRollout(env: env, id: "first", at: day))
        let options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        _ = await store.readSnapshot()
        let writer = try BaselineSQLiteConnection(url: store.databaseURL)
        try writer.execute("""
        CREATE TRIGGER reject_first BEFORE INSERT ON files
        BEGIN SELECT RAISE(ABORT, 'injected failure'); END
        """)
        func run() -> CostUsageDailyReport {
            CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
        }
        let first = run()
        #expect(first.summary?.totalTokens == 1000)
        #expect(await store.readSnapshot().usageRows.isEmpty)
        try writer.execute("DROP TRIGGER reject_first")
        #expect(run().summary == first.summary)
        #expect(await store.readSnapshot().usageRows.count == 1)
    }

    private typealias Events = CostUsageCodexRequestLedgerTests
    private typealias Rollouts = CostUsageArchivedRolloutTests

    @Test
    func `deferred scans match eager scans through a changing history`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try #require(ISO8601DateFormatter().date(from: Events.timestampA))
        let trace = env.root.appendingPathComponent("trace.sqlite")
        try CostUsageScannerCodexPriorityTests.createTestLogsDatabase(at: trace)
        defer { CostUsageScanner._test_resetCodexPriorityTurnsMemo(forPath: trace.path) }
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot, cacheRoot: env.cacheRoot, codexTraceDatabaseURL: trace)
        options.refreshMinIntervalSeconds = 0
        options.readCodexArchives = true
        options.calendar.timeZone = .gmt
        let roots = [env.cacheRoot, env.root.appendingPathComponent("eager")]
        let stores = roots.map { CostUsageStore(cacheRoot: $0, home: env.codexStoreHome) }
        let pauses = roots.map { _ in CostUsageScanner.CodexArchives.Pause() }
        var now = day.addingTimeInterval(600)
        @discardableResult
        func compare(_ step: String, race: Bool = false) async throws -> CostUsageCache {
            now.addTimeInterval(1)
            var reports: [CostUsageDailyReport] = []
            var caches: [CostUsageCache] = []
            var snapshots: [CostUsageStoreSnapshot] = []
            for (index, store) in stores.enumerated() {
                var hooks = CostUsageStoreTestHooks.current
                hooks.scanStoreOverride = store
                hooks.loadAllCodexRows = index == 1
                if race {
                    let writer = try BaselineSQLiteConnection(url: store.databaseURL)
                    hooks.identicalContentPreLockCheckpoint = (store.databaseURL, {
                        do {
                            try writer.execute("""
                            UPDATE scan_metadata
                            SET payload = json_set(CAST(payload AS TEXT), '$.lastScanUnixMs', 12345)
                            """)
                        } catch { Issue.record(error) }
                    })
                }
                var run = options
                run.codexArchivePause = pauses[index]
                run.cacheRoot = roots[index]
                let report = try CostUsageStoreTestHooks.$current.withValue(hooks) {
                    try CostUsageScanner.loadDailyReportCancellable(
                        provider: .codex, since: day, until: now, now: now, options: run, checkCancellation: nil)
                }
                reports.append(report)
                let cache = store.syncLoadCodexCache(calendar: run.calendar)
                if race { #expect(cache.lastScanUnixMs == 12345) }
                caches.append(cache)
                var snapshot = await store.readSnapshot()
                // The decoded cache compares these JSON fields without depending on object key order.
                snapshot.metadata.previousReportPayload = nil
                snapshot.metadata.priorityTurnStatePayload = nil
                snapshots.append(snapshot)
            }
            #expect(reports[0].data == reports[1].data, "\(step)")
            #expect(reports[0].summary == reports[1].summary, "\(step)")
            #expect(reports[0].hourly == reports[1].hourly, "\(step)")
            #expect(reports[0].quotaSlices == reports[1].quotaSlices, "\(step)")
            #expect(snapshots[0].usageRows == snapshots[1].usageRows, "\(step)")
            #expect(snapshots[0].dayAggregates == snapshots[1].dayAggregates, "\(step)")
            #expect(snapshots[0].fileDayAggregates == snapshots[1].fileDayAggregates, "\(step)")
            #expect(snapshots[0].metadata == snapshots[1].metadata, "\(step)")
            #expect(caches[0] == caches[1], "\(step)")
            let range = CostUsageScanner.CostUsageDayRange(since: day, until: now, calendar: options.calendar)
            let coverage = caches.map {
                CostUsageStoreReadView(cache: $0, purpose: .report).historyCoverage(
                    range: range, rootsFingerprint: CostUsageScanner.codexRootsFingerprint(options: options))
            }
            #expect(coverage[0] == coverage[1], "\(step)")
            return caches[0]
        }

        // Million-token units at binary-exact prices keep floating sums independent of dictionary order.
        let usage = [2_000_000, 1_000_000, 1_000_000, 0]
        let second = usage.map { $0 * 2 }
        let legacy = Events.legacy(timestamp: Events.timestampA, usage: usage, total: usage)
        let session = try env.writeCodexSessionFile(
            day: day, filename: "rollout-source.jsonl", contents: env.jsonl(Events.header() + [legacy]))
        func append(_ events: [[String: Any]], to url: URL) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(env.jsonl(events).utf8))
        }
        let first = try await compare("initial")
        #expect(first.files[session.path]?.codexRows?.count == 1)
        try append([Events.legacy(timestamp: Events.timestampB, usage: usage, total: second)], to: session)
        try await compare("grow")
        let other = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-spare.jsonl",
            contents: Rollouts.forkParentRollout(env: env, id: "spare", at: day))
        try await compare("new session")
        try FileManager.default.removeItem(at: other)
        try await compare("delete")
        let copy = env.codexArchivedSessionsRoot.appendingPathComponent(session.lastPathComponent)
        try FileManager.default.copyItem(at: session, to: copy)
        try await compare("copies in two folders")
        try FileManager.default.removeItem(at: session)
        try await compare("archive")
        let plain = try String(contentsOf: copy, encoding: .utf8)
        try Rollouts.frame(plain).write(to: copy.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at: copy)
        try await compare("compress")
        let parent = "00000000-0000-4000-8000-000000000001"
        let child = "00000000-0000-4000-8000-000000000002"
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(child).jsonl",
            contents: Rollouts.forkChildRollout(
                env: env, id: child, parent: parent, at: day, inherited: 1_000_000, added: 1_000_000))
        try await compare("missing parent")
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(parent).jsonl",
            contents: Rollouts.forkParentRollout(env: env, id: parent, at: day, input: 1_000_000))
        try await compare("found parent")
        let response = Events.record(id: "one", timestamp: Events.timestampA, usage: usage, total: usage)
        let responses = try env.writeCodexSessionFile(
            day: day, filename: "rollout-responses.jsonl", contents: env.jsonl(Events.header() + [response]))
        try await compare("mirror before response")
        let third = usage.map { $0 * 3 }
        try append(
            [Events.record(id: "three", timestamp: Events.timestampC, usage: usage, total: third)],
            to: responses)
        try await compare("response before mirror")
        let late = Events.legacy(timestamp: Events.timestampC, usage: usage, total: third)
        _ = try env.writeCodexSessionFile(
            day: day, filename: "rollout-mirror.jsonl", contents: env.jsonl(Events.header() + [late]))
        try await compare("late mirror")
        try CostUsageScannerCodexPriorityTests.insertTestLog(
            dbURL: trace,
            epochSeconds: Int64(day.timeIntervalSince1970),
            body: "thread_id=synthetic-thread turn.id=synthetic-turn websocket request: " +
                #"{"type":"response.create","model":"gpt-5","service_tier":"priority"}"#)
        _ = try await compare("priority change")
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-bounded.jsonl",
            contents: Rollouts.forkParentRollout(env: env, id: "bounded", at: day, input: 1_000_000))
        options.maxCodexScanBytesPerRefresh = 64
        let partial = try await compare("interrupted pass")
        #expect(partial.codexScanCatchUpPending == true)
        options.maxCodexScanBytesPerRefresh = 1_000_000
        try await compare("resume")
        try append([Events.record(id: "four", usage: usage, total: usage.map { $0 * 4 })], to: responses)
        try await compare("external write", race: true)
        try await compare("retry")
        now.addTimeInterval(86400)
        try await compare("day change")
        options.calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        try await compare("time zone change")
    }
}
#endif
