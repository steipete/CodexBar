import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct CostUsageClaudeSliceSharingTests {
    @Test
    func `only the regular report keeps exact quota events`() throws {
        let fixture = try CostUsageClaudeWriteAmplificationTests.Fixture(rowCount: 4096)
        defer { fixture.env.cleanup() }
        var options = CostUsageScanner.Options(
            claudeProjectsRoots: [fixture.env.claudeProjectsRoot], cacheRoot: fixture.env.cacheRoot)
        options.refreshMinIntervalSeconds = 0
        func load(_ context: CostUsageReportContext) throws -> ClaudeReportProjections {
            try CostUsageScanner.loadClaudeReportProjectionsCancellable(
                since: fixture.day.addingTimeInterval(context == .regular ? -364 * 86400 : -730 * 86400),
                until: fixture.day,
                now: fixture.day,
                options: options,
                reportContext: context,
                checkCancellation: nil)
        }
        let regularProjections = try load(.regular)
        let historyProjections = try load(.spendDashboard)
        let regular = regularProjections.daily
        let history = historyProjections.daily
        #expect(regularProjections.sessions.map(\.sessionID) == ["session"])
        #expect(historyProjections.sessions.map(\.sessionID) == ["session"])
        #expect(regularProjections.projects.map(\.totalTokens) == [4096 * 15])
        #expect(historyProjections.projects.map(\.totalTokens) == [4096 * 15])
        #expect(regular.quotaSlices.count == 4096)
        #expect(history.quotaSlices.isEmpty)
        #expect(history.data == regular.data)
        #expect(history.hourly == regular.hourly)
        #expect(try load(.regular).daily.quotaSlices == regular.quotaSlices)
        #expect(try load(.spendDashboard).daily.quotaSlices.isEmpty)
    }

    @Test
    func `persisted headers are released while unchanged saves reuse fragments`() throws {
        let fixture = try CostUsageClaudeWriteAmplificationTests.Fixture(rowCount: 128)
        defer { fixture.env.cleanup() }
        _ = try fixture.load(context: .regular)
        _ = try fixture.load(context: .spendDashboard)
        let paths = [CostUsageReportContext.regular, .spendDashboard].map {
            fixture.cacheURL(context: $0).standardizedFileURL.resolvingSymlinksInPath().path
        }
        for path in paths {
            CostUsageClaudeFragments.shared.evict(at: CostUsageClaudeReportMemo.reportMemoFileURL(
                cacheFileURL: URL(fileURLWithPath: path)))
        }
        let memo = CostUsageClaudeReportMemo()
        let first = try #require(memo.entry(provider: .claude, canonicalCachePath: paths[0]))
        let second = try #require(memo.entry(provider: .claude, canonicalCachePath: paths[1]))
        #expect(first.reportKey != second.reportKey)
        #expect(CostUsageClaudeFragments.shared.retainedDecodedHeaderCountForTesting == 0)
        let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
        CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
            for (path, entry) in zip(paths, [first, second]) {
                memo.store(
                    provider: .claude,
                    canonicalCachePath: path,
                    sourceInventory: entry.sourceInventory,
                    reportKey: entry.reportKey,
                    report: entry.report,
                    hasWindowScopedRows: entry.hasWindowScopedRows)
            }
        }
        #expect(recorder.persistenceSnapshot().reads == 0)
        #expect(recorder.persistenceSnapshot().writes == 0)
    }
}
