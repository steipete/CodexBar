import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct CostUsageClaudeWindowReuseTests {
    private typealias Fixture = CostUsageClaudeReportContextTests.Fixture

    @Test(arguments: [CostUsageReportContext.regular, .spendDashboard, nil])
    func `midnight reuses complete files inside or outside both windows`(context: CostUsageReportContext?) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "recent.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.write(path: "old.jsonl", day: fixture.day(-120), id: "old", input: 20)
        _ = try fixture.env.writeClaudeProjectFile(relativePath: "empty.jsonl", contents: "{}\n")
        let original = try fixture.load(context: context, days: 30).0
        CostUsageClaudeCacheIO.evictArtifactMemoForTesting(at: CostUsageClaudeCacheIO.cacheFileURL(
            provider: .claude, cacheRoot: fixture.env.cacheRoot, reportContext: context ?? .regular))
        let (next, work) = try fixture.load(context: context, days: 30, until: fixture.day(1), cold: true)
        #expect(next.data == original.data)
        #expect(work.transcriptParses == 0)
        try fixture.expectColdOracle(next, context: context, days: 30, until: fixture.day(1))
    }

    @Test
    func `the app and a command for a longer period share what they have read`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "recent.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.write(path: "old.jsonl", day: fixture.day(-60), id: "old", input: 20)
        _ = try fixture.load(context: .regular, days: 30)
        for (context, days, input, parses) in [
            (CostUsageReportContext?.none, 90, 30, 1), (.regular, 30, 10, 0), (nil, 90, 30, 1),
        ] {
            let (report, work) = try fixture.load(context: context, days: days, cold: true)
            #expect(report.summary?.totalInputTokens == input)
            #expect(work.transcriptParses == parses)
            try fixture.expectColdOracle(report, days: days)
        }
    }

    @Test
    func `a year keeps exact times as far back as quota weeks reach`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let reach = CostUsageTokenSnapshot.quotaWeekReachDays
        for age in [1, reach, reach + 1, 200] {
            _ = try fixture.write(path: "\(age).jsonl", day: fixture.day(-age), id: "\(age)", input: 10)
        }
        let report = try fixture.load(context: .regular, days: 365).0
        #expect(report.data.count == 4)
        #expect(report.hourly.count == 4)
        #expect(report.quotaSlices.count == 2)

        // The longest weeks the menu can show, right after a reset.
        let weeks = CostUsageFetcher.tokenSnapshot(from: report, now: fixture.now, historyDays: 365)
            .quotaWeekSummaries(
                resetAt: fixture.now.addingTimeInterval(1), windowMinutes: 8 * 24 * 60, weekCount: .max)
        #expect(weeks.count == 8)
        #expect(try #require(weeks.last).start > fixture.day(-reach))
    }

    @Test
    func `a command for a shorter period leaves the longer history in place`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let recent = try fixture.write(path: "recent.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.write(path: "older.jsonl", day: fixture.day(-20), id: "older", input: 20)
        _ = try fixture.load(context: .regular, days: 30)
        let handle = try FileHandle(forWritingTo: recent)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.event(day: fixture.day(-1), id: "append", input: 5).utf8))
        try handle.close()
        let (week, weekWork) = try fixture.load(context: nil, days: 7, cold: true)
        #expect(week.summary?.totalInputTokens == 15)
        #expect(weekWork.transcriptParses == 1)
        #expect(weekWork.incrementalTranscriptParses == 1)
        try fixture.expectColdOracle(week, days: 7)
        let (month, monthWork) = try fixture.load(context: .regular, days: 30, cold: true)
        #expect(month.summary?.totalInputTokens == 35)
        #expect(monthWork.transcriptParses == 0)
        try fixture.expectColdOracle(month, days: 30)
    }

    @Test(arguments: [
        (CostUsageReportContext.spendDashboard, 90, CostUsageReportContext?.some(.regular), 30, 1),
        (.spendDashboard, 90, nil, 30, 1),
        (.regular, 30, .spendDashboard, 90, 2),
        (.regular, 30, .spendDashboard, 30, 0),
    ])
    func `a first scan starts from what the other report has read`(
        other: CostUsageReportContext,
        otherDays: Int,
        context: CostUsageReportContext?,
        days: Int,
        parses: Int) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "recent.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.write(path: "older.jsonl", day: fixture.day(-60), id: "older", input: 20)
        _ = try fixture.write(path: "oldest.jsonl", day: fixture.day(-200), id: "oldest", input: 40)
        // The larger duplicate is outside the shorter period, which then has to count the smaller one.
        let events = try [(-60, 7), (-3, 5)].map { try fixture.event(day: fixture.day($0.0), id: "twice", input: $0.1) }
        _ = try fixture.env.writeClaudeProjectFile(relativePath: "both.jsonl", contents: events.joined())
        _ = try fixture.load(context: other, days: otherDays)

        for round in 0..<2 {
            let (report, work) = try fixture.load(context: context, days: days, cold: true)
            #expect(work.transcriptParses == (round == 0 ? parses : 0))
            try fixture.expectColdOracle(report, context: context, days: days)
        }
        let (again, work) = try fixture.load(context: other, days: otherDays, cold: true)
        #expect(work.transcriptParses == 0)
        try fixture.expectColdOracle(again, context: other, days: otherDays)
    }

    /// Whoever scans first cannot read one file. The app then has to find it, whatever was stored.
    @Test(arguments: [(CostUsageReportContext?.none, 30), (.none, 7), (.regular, 30)], [false, true])
    func `the app reads a file again that could not be read before`(
        first: (context: CostUsageReportContext?, days: Int),
        hasHistory: Bool) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "recent.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        if hasHistory { _ = try fixture.load(context: .regular, days: 30) }
        let locked = try fixture.write(path: "locked.jsonl", day: fixture.day(-1), id: "locked", input: 20)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        #expect(try fixture.load(context: first.context, days: first.days).0.summary?.totalInputTokens == 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        if first.context != nil {
            // The app keeps its report until something changes.
            _ = try fixture.write(path: "next.jsonl", day: fixture.now, id: "next", input: 5)
        }
        let (report, work) = try fixture.load(context: .regular, days: 30, cold: true)
        #expect(report.summary?.totalInputTokens == (first.context == nil ? 30 : 35))
        #expect(work.transcriptParses == (first.context == nil ? 1 : 2))
        try fixture.expectColdOracle(report, days: 30)
    }

    @Test(arguments: [CostUsageReportContext.regular, nil])
    func `an append that could not be read is read by the next scan`(context: CostUsageReportContext?) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "growing.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.load(context: .regular, days: 30)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.event(day: fixture.day(-1), id: "append", input: 5).utf8))
        try handle.close()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(try fixture.load(context: context, days: 30).0.summary?.totalInputTokens == 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        if context != nil {
            _ = try fixture.write(path: "next.jsonl", day: fixture.now, id: "next", input: 1)
        }
        let (report, work) = try fixture.load(context: .regular, days: 30, cold: true)
        #expect(report.summary?.totalInputTokens == (context == nil ? 15 : 16))
        #expect(work.incrementalTranscriptParses == 1)
        try fixture.expectColdOracle(report, days: 30)
    }

    @Test(arguments: [CostUsageReportContext.regular, nil])
    func `a deleted file leaves the report even if its last append could not be read`(
        context: CostUsageReportContext?) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "growing.jsonl", day: fixture.day(-2), id: "growing", input: 10)
        _ = try fixture.write(path: "stable.jsonl", day: fixture.day(-3), id: "stable", input: 20)
        _ = try fixture.load(context: context, days: 30)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.event(day: fixture.day(-1), id: "append", input: 5).utf8))
        try handle.close()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(try fixture.load(context: context, days: 30).0.summary?.totalInputTokens == 30)
        try FileManager.default.removeItem(at: file)
        #expect(try fixture.load(context: context, days: 30).0.summary?.totalInputTokens == 20)
    }

    @Test
    func `a command reads a file again at once that it could not read before`() throws {
        var fixture = try Fixture()
        defer { fixture.env.cleanup() }
        fixture.options.refreshMinIntervalSeconds = 60
        let file = try fixture.write(path: "growing.jsonl", day: fixture.day(-2), id: "growing", input: 10)
        _ = try fixture.load(context: nil, days: 30)
        try fixture.removeReport(context: .regular)
        _ = try fixture.write(path: "new.jsonl", day: fixture.day(-3), id: "new", input: 20)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.event(day: fixture.day(-1), id: "append", input: 5).utf8))
        try handle.close()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        #expect(try fixture.load(context: nil, days: 30, cold: true).0.summary?.totalInputTokens == 30)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try fixture.load(context: nil, days: 30, cold: true).0.summary?.totalInputTokens == 35)
    }

    @Test
    func `the app does not adopt a shorter report selected from a longer history`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let contents = try fixture.event(day: fixture.day(-2), id: "same", input: 10)
            + fixture.event(day: fixture.day(-20), id: "same", input: 20)
        _ = try fixture.env.writeClaudeProjectFile(relativePath: "boundary.jsonl", contents: contents)
        _ = try fixture.load(context: .regular, days: 30)
        _ = try fixture.load(context: nil, days: 7)
        let (week, _) = try fixture.load(context: .regular, days: 7)
        #expect(week.summary?.totalInputTokens == 10)
        try fixture.expectColdOracle(week, days: 7)
    }

    @Test(arguments: [CostUsageReportContext.regular, nil])
    func `rollover reparses boundary duplicates and newly included future events`(
        context: CostUsageReportContext?) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let contents = try fixture.event(day: fixture.day(-2), id: "duplicate", input: 10)
            + fixture.event(day: fixture.day(-30), id: "duplicate", input: 20)
        _ = try fixture.env.writeClaudeProjectFile(relativePath: "boundary.jsonl", contents: contents)
        _ = try fixture.write(path: "future.jsonl", day: fixture.day(2), id: "future", input: 30)
        _ = try fixture.write(path: "stable.jsonl", day: fixture.day(-1), id: "stable", input: 5)
        #expect(try fixture.load(context: context, days: 30).0.summary?.totalInputTokens == 5)
        let (next, work) = try fixture.load(context: context, days: 30, until: fixture.day(1), cold: true)
        #expect(next.summary?.totalInputTokens == 15)
        #expect(work.transcriptParses == 2)
        try fixture.expectColdOracle(next, days: 30, until: fixture.day(1))
        let (later, laterWork) = try fixture.load(context: context, days: 30, until: fixture.day(2), cold: true)
        #expect(later.summary?.totalInputTokens == 45)
        #expect(laterWork.transcriptParses == 1)
        try fixture.expectColdOracle(later, days: 30, until: fixture.day(2))
    }

    @Test
    func `append coverage includes filtered days and replacement discards prior coverage`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "changing.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.load(context: .regular, days: 30)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.event(day: fixture.day(3), id: "future", input: 20).utf8))
        try handle.close()
        let (_, appended) = try fixture.load(context: .regular, days: 30)
        #expect(appended.incrementalTranscriptParses == 1)
        let (next, work) = try fixture.load(context: .regular, days: 30, until: fixture.day(1), cold: true)
        #expect(next.summary?.totalInputTokens == 10)
        #expect(work.transcriptParses == 1)
        try fixture.expectColdOracle(next, days: 30, until: fixture.day(1))
        let (later, _) = try fixture.load(context: .regular, days: 30, until: fixture.day(3), cold: true)
        #expect(later.summary?.totalInputTokens == 30)
        try fixture.expectColdOracle(later, days: 30, until: fixture.day(3))
        try Data(fixture.event(day: fixture.day(-2), id: "replacement", input: 7).utf8)
            .write(to: file, options: .atomic)
        let (replaced, replacedWork) = try fixture.load(context: .regular, days: 30, until: fixture.day(3))
        #expect(replaced.summary?.totalInputTokens == 7)
        #expect(replacedWork.transcriptParses == 1)
        let (final, finalWork) = try fixture.load(context: .regular, days: 30, until: fixture.day(4), cold: true)
        #expect(finalWork.transcriptParses == 0)
        try fixture.expectColdOracle(final, days: 30, until: fixture.day(4))
    }

    @Test
    func `certified older caches without source coverage rebuild once`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "old-cache.jsonl", day: fixture.day(-2), id: "recent", input: 10)
        _ = try fixture.load(context: .regular, days: 30)
        let url = CostUsageClaudeCacheIO.cacheFileURL(provider: .claude, cacheRoot: fixture.env.cacheRoot)
        let canonicalPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        let prior = try #require(CostUsageClaudeReportMemo.shared.entry(
            provider: .claude, canonicalCachePath: canonicalPath))
        var cache = CostUsageClaudeCacheIO.load(provider: .claude, cacheRoot: fixture.env.cacheRoot)
        cache.sourceDayBounds = [:]
        let stamp = try #require(try CostUsageClaudeCacheIO.save(
            provider: .claude,
            cache: cache,
            cacheRoot: fixture.env.cacheRoot,
            calendar: fixture.options.calendar))
        var key = prior.reportKey
        key.cacheArtifactStamp = stamp
        CostUsageClaudeReportMemo.shared.store(
            provider: .claude,
            canonicalCachePath: canonicalPath,
            sourceInventory: prior.sourceInventory,
            reportKey: key,
            report: prior.report,
            hasWindowScopedRows: true)
        CostUsageClaudeCacheIO.evictArtifactMemoForTesting(at: url)
        let (next, work) = try fixture.load(context: .regular, days: 30, until: fixture.day(1), cold: true)
        #expect(work.transcriptParses == 1)
        try fixture.expectColdOracle(next, days: 30, until: fixture.day(1))
        let (later, laterWork) = try fixture.load(context: .regular, days: 30, until: fixture.day(2), cold: true)
        #expect(laterWork.transcriptParses == 0)
        try fixture.expectColdOracle(later, days: 30, until: fixture.day(2))
    }

    @Test
    func `an unfinished source tail cannot certify rollover reuse`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let contents = try fixture.event(day: fixture.day(-2), id: "recent", input: 10)
            + "{\"type\":\"assistant\""
        _ = try fixture.env.writeClaudeProjectFile(relativePath: "partial.jsonl", contents: contents)
        _ = try fixture.load(context: .regular, days: 30)
        let (next, work) = try fixture.load(context: .regular, days: 30, until: fixture.day(1), cold: true)
        #expect(work.transcriptParses == 1)
        try fixture.expectColdOracle(next, days: 30, until: fixture.day(1))
    }

    @Test
    func `source coverage keeps identity key spelling through fragment round trips`() throws {
        var cache = CostUsageClaudeCache()
        let path = "/synthetic/caf\u{e9}.jsonl"
        let sourceKey = "/synthetic/cafe\u{301}.jsonl"
        cache.usage.files[path] = CostUsageFileUsage(mtimeUnixMs: 1, size: 1, days: [:], claudeRows: [])
        cache.sourceFileIDs[sourceKey] = "synthetic-identity"
        cache.sourceDayBounds[sourceKey] = CostUsageClaudeDayBounds(first: "2026-08-30", last: "2026-08-30")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(cache)
        let (header, files) = try cache.split()
        var restored = header
        restored.join(files)
        #expect(try encoder.encode(restored) == before)
    }

    @Test
    func `symlink sources keep Claude and Vertex coverage separate across rollover`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let native = try fixture.event(day: fixture.day(-2), id: "native", input: 10)
        let vertex = try fixture.event(day: fixture.day(-2), id: "vertex", input: 20)
            .replacingOccurrences(of: "request-vertex", with: "req_vrtx_synthetic")
        let source = try fixture.env.writeClaudeProjectFile(relativePath: "mixed.jsonl", contents: native + vertex)
        try FileManager.default.createSymbolicLink(
            at: fixture.env.claudeProjectsRoot.appendingPathComponent("alias.jsonl"),
            withDestinationURL: source)
        func load(
            provider: UsageProvider,
            options: CostUsageScanner.Options,
            offset: Int) throws -> (CostUsageDailyReport, CostUsageScanner.ClaudeScanWorkMetrics)
        {
            let end = fixture.day(offset)
            let start = try #require(fixture.options.calendar.date(byAdding: .day, value: -29, to: end))
            let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
            let report = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
                try CostUsageScanner.loadDailyReportCancellable(
                    provider: provider,
                    since: start,
                    until: end,
                    now: end,
                    options: options,
                    reportContext: .regular,
                    checkCancellation: nil)
            }
            return (report, recorder.snapshot())
        }
        for (provider, filter, expected) in [
            (UsageProvider.claude, CostUsageScanner.ClaudeLogProviderFilter.excludeVertexAI, 10),
            (.vertexai, .all, 20),
        ] {
            var options = fixture.options
            options.claudeLogProviderFilter = filter
            #expect(try load(provider: provider, options: options, offset: 0).0.summary?.totalInputTokens == expected)
            let (next, work) = try load(provider: provider, options: options, offset: 1)
            #expect(next.summary?.totalInputTokens == expected)
            #expect(work.transcriptParses == 0)
            options.cacheRoot = fixture.env.root.appendingPathComponent("oracle-\(provider.rawValue)")
            let oracle = try load(provider: provider, options: options, offset: 1).0
            #expect(next.data == oracle.data)
            #expect(next.summary == oracle.summary)
            #expect(next.hourly == oracle.hourly)
            #expect(next.quotaSlices == oracle.quotaSlices)
        }
        let (changedFilter, work) = try load(provider: .claude, options: fixture.options, offset: 2)
        #expect(changedFilter.summary?.totalInputTokens == 30)
        #expect(work.transcriptParses == 2)
    }
}
