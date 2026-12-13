import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageOrphanForkTests {
    @Test(arguments: [false, true], [0, 512])
    func `archived missing parent forks settle without hiding current gaps and recover their parent`(
        currentTokens: Bool,
        byteBudget: Int64) throws
    {
        try self.runScenario(currentTokens: currentTokens, byteBudget: byteBudget, parentDay: "2026-08-15")
    }

    @Test(arguments: [0, 512])
    func `a parent restored outside the scan window stays pending until snapshots arrive`(byteBudget: Int64) throws {
        try self.runScenario(currentTokens: false, byteBudget: byteBudget, parentDay: "2026-08-10")
    }

    private func runScenario(currentTokens: Bool, byteBudget: Int64, parentDay: String) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 12)))
        let old = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 15, hour: 12)))
        for (session, parent) in [("fork-b", "missing-a"), ("fork-c", "missing-a"), ("fork-d", "fork-b")] {
            let forkTime = session == "fork-d" ? "2026-08-15T04:00:02Z" : "2026-08-15T04:00:00Z"
            let tokenTime = currentTokens ? "2026-09-30T04:00:00Z" : "2026-08-15T04:00:03Z"
            let contents = """
            {"type":"session_meta","payload":{"id":"\(session)","forked_from_id":"\(parent)","timestamp":"\(forkTime)"}}
            {"type":"turn_context","payload":{"model":"gpt-5.4"}}
            {"type":"event_msg","timestamp":"\(tokenTime)","payload":{"type":"token_count",\
            "info":{"total_token_usage":{"input_tokens":100,"output_tokens":10}}}}
            {"type":"event_msg","timestamp":"2026-09-30T04:00:00Z","payload":{"type":"task_complete"}}

            """
            try contents.write(
                to: env.codexArchivedSessionsRoot.appendingPathComponent("rollout-2026-08-15-\(session).jsonl"),
                atomically: true,
                encoding: .utf8)
        }
        let currentFile = try env.writeCodexSessionFile(
            day: now,
            filename: "rollout-2026-09-30-current.jsonl",
            contents: """
            {"type":"session_meta","payload":{"id":"current","timestamp":"2026-09-30T04:00:00Z"}}
            {"type":"turn_context","payload":{"model":"gpt-5.4"}}
            {"type":"event_msg","timestamp":"2026-09-30T04:00:01Z","payload":{"type":"token_count",\
            "info":{"total_token_usage":{"input_tokens":20,"output_tokens":2}}}}

            """)
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: [],
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        options.calendar = calendar
        options.maxCodexScanBytesPerRefresh = byteBudget
        var clock = now
        func scanUntilSettled() {
            for _ in 0..<32 {
                clock.addTimeInterval(1)
                _ = CostUsageScanner.loadDailyReport(
                    provider: .codex, since: old, until: now, now: clock, options: options)
                if CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
                    .codexScanCatchUpPending == false { return }
            }
        }
        scanUntilSettled()
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
        #expect(cache.files.count == 4)
        #expect(cache.files.values.allSatisfy { $0.codexScanComplete == true && $0.parsedBytes == $0.size })
        #expect(cache.files.values.filter(\.hasBufferedCodexForkRetryLines).count == 3)
        #expect(cache.codexScanCatchUpPending == false)
        #expect(cache.codexScanCompletedFiles == 4)
        #expect(cache.codexScanTotalFiles == 4)
        let view = CostUsageStoreAccess.readView(
            cacheRoot: env.cacheRoot,
            home: env.codexStoreHome,
            calendar: calendar,
            purpose: .report)
        let range = CostUsageScanner.CostUsageDayRange(since: now, until: now, calendar: calendar)
        #expect(view.historyCoverageIsEstablished(
            range: range, rootsFingerprint: CostUsageScanner.codexRootsFingerprint(options: options)) == !currentTokens)
        #expect(view.days["2026-09-30"]?.values.first?.first == 20)
        #expect(!view.hasPendingScan)
        let fullRange = CostUsageScanner.CostUsageDayRange(since: old, until: now, calendar: calendar)
        #expect(!view.historyCoverageIsEstablished(
            range: fullRange, rootsFingerprint: CostUsageScanner.codexRootsFingerprint(options: options)))
        #expect(view.dailyReport(range: fullRange, cacheRoot: env.cacheRoot).data
            .reduce(0) { $0 + ($1.unmeteredRequestCount ?? 0) } == 3)

        let handle = try FileHandle(forWritingTo: currentFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("""
        {"type":"event_msg","timestamp":"2026-09-30T04:00:02Z","payload":{"type":"token_count",\
        "info":{"total_token_usage":{"input_tokens":30,"output_tokens":3}}}}

        """.utf8))
        try handle.close()
        options.maxCodexScanBytesPerRefresh = 64
        clock.addTimeInterval(1)
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex, since: now, until: now, now: clock, options: options)
        let pending = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
        #expect(pending.codexScanCatchUpPending == true)
        // A settled missing-parent window is retained too, marked so reuse stays a lower bound.
        #expect(pending.codexPreviousReport != nil)
        #expect(pending.codexPreviousReport?.hasMissingParentGap(sinceKey: range.sinceKey, untilKey: range.untilKey)
            == currentTokens)
        if !currentTokens {
            #expect(pending.codexPreviousReport?.report.data.first?.inputTokens == 20)
        }
        options.maxCodexScanBytesPerRefresh = byteBudget
        scanUntilSettled()

        try """
        {"type":"session_meta","payload":{"id":"missing-a","timestamp":"\(parentDay)T03:59:58Z"}}
        {"type":"turn_context","payload":{"model":"gpt-5.4"}}
        {"type":"event_msg","timestamp":"\(parentDay)T03:59:59Z","payload":{"type":"token_count",\
        "info":{"total_token_usage":{"input_tokens":60,"output_tokens":6}}}}

        """.write(
            to: env.codexArchivedSessionsRoot.appendingPathComponent("rollout-\(parentDay)-missing-a.jsonl"),
            atomically: true,
            encoding: .utf8)
        scanUntilSettled()
        let recovered = CostUsageStoreAccess.read(
            cacheRoot: env.cacheRoot,
            home: env.codexStoreHome,
            calendar: calendar)
        #expect(recovered.codexScanCatchUpPending == false)
        #expect(recovered.files.count == 5)
        #expect(recovered.files.values.allSatisfy { !$0.hasBufferedCodexForkRetryLines })
        for id in ["fork-b", "fork-c", "fork-d"] {
            let usage = try #require(recovered.files.values.first { $0.sessionId == id })
            #expect(usage.codexRows?.reduce(0) { $0 + $1.input } == 40)
        }
    }
}

extension CostUsageOrphanForkTests {
    @Test(arguments: [false, true])
    func `fork only settled history survives a bounded refresh`(startsBeforeWindow: Bool) async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-01T12:00:00Z"))
        let startedAt = startsBeforeWindow ? "2026-07-31T00:00:00Z" : "2026-08-01T00:00:00Z"
        let file = try env.writeCodexSessionFile(
            day: now,
            filename: "rollout-2026-08-01-orphan.jsonl",
            contents: """
            {"type":"session_meta","payload":{"id":"orphan","forked_from_id":"missing-parent",\
            "timestamp":"\(startedAt)"}}
            {"type":"turn_context","payload":{"model":"gpt-5.4"}}
            {"type":"event_msg","timestamp":"2026-08-01T00:00:02Z","payload":{"type":"token_count",\
            "info":{"total_token_usage":{"input_tokens":100,"output_tokens":10}}}}

            """)
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: [],
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"),
            calendar: calendar)
        options.refreshMinIntervalSeconds = 0
        var clock = now
        for _ in 0..<32 {
            clock.addTimeInterval(1)
            _ = CostUsageScanner.loadDailyReport(
                provider: .codex, since: now, until: now, now: clock, options: options)
            if CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
                .codexScanCatchUpPending == false { break }
        }
        let settled = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
        #expect(settled.codexScanCatchUpPending == false)
        #expect(settled.days.isEmpty)
        #expect(settled.files.values.first?.forkBaselineDependencyKey != nil)
        let range = CostUsageScanner.CostUsageDayRange(since: now, until: now, calendar: calendar)
        #expect(CostUsageScanner.buildCodexReportFromCache(cache: settled, range: range)
            .data.first?.unmeteredRequestCount == (startsBeforeWindow ? nil : 1))
        let fresh = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: clock,
            historyDays: 1,
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: options)
        #expect(fresh.historyScanIsPartial)
        #expect(fresh.hasSettledMissingParentGap)
        #expect(fresh.daily.first?.unmeteredRequestCount == (startsBeforeWindow ? nil : 1))
        #expect(fresh.last30DaysCostUSD == (startsBeforeWindow ? 0 : nil))
        let hydrated = await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
            now: clock,
            historyDays: 1,
            includePiSessions: false,
            requireCompleteHistory: true,
            scannerOptions: options,
            environment: [:])
        #expect(hydrated?.snapshot.daily.map(\.date) == fresh.daily.map(\.date))
        #expect(hydrated?.snapshot.daily.first?.coverageCounts == fresh.daily.first?.coverageCounts)
        #expect(hydrated?.snapshot.last30DaysCostUSD == (startsBeforeWindow ? 0 : nil))
        #expect(hydrated?.snapshot.last30DaysTokens == (startsBeforeWindow ? 0 : nil))
        #expect(hydrated?.snapshot.sessions == fresh.sessions)
        let beforeRefresh = CostUsageStoreAccess.read(
            cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("  \n".utf8))
        try handle.close()
        options.maxCodexScanBytesPerRefresh = 1
        clock.addTimeInterval(1)
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex, since: now, until: now, now: clock, options: options)
        let pending = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: calendar)
        #expect(pending.codexScanCatchUpPending == true)
        let previous = try #require(pending.codexPreviousReport)
        #expect(previous.report.data.first?.unmeteredRequestCount == (startsBeforeWindow ? nil : 1))
        #expect(previous.hasMissingParentGap(sinceKey: "2026-08-01", untilKey: "2026-08-01"))
        #expect(previous.updatedAt == Date(timeIntervalSince1970: TimeInterval(beforeRefresh.lastScanUnixMs) / 1000))
        let retained = try #require(await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
            now: clock,
            historyDays: 1,
            includePiSessions: false,
            scannerOptions: options,
            environment: [:]))
        #expect(retained.snapshot.historyScanIsPartial)
        #expect(retained.snapshot.hasSettledMissingParentGap)
        #expect(await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
            now: clock,
            historyDays: 1,
            includePiSessions: false,
            requireCompleteHistory: true,
            scannerOptions: options,
            environment: [:]) == nil)
        #expect(retained.staleSnapshotUpdatedAt == previous.updatedAt)
        let retainedLive = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: clock,
            historyDays: 1,
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: options)
        #expect(retainedLive.historyScanIsPartial)
        #expect(retainedLive.hasSettledMissingParentGap)
        if startsBeforeWindow {
            #expect(retained.snapshot.last30DaysCostUSD == 0)
            #expect(retained.snapshot.last30DaysTokens == 0)
            #expect(retainedLive.last30DaysCostUSD == 0)
            #expect(retainedLive.last30DaysTokens == 0)
        }
    }
}
