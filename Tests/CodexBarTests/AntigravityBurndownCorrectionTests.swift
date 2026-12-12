import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AntigravityBurndownCorrectionTests {
    @Test
    func `reporter weekly fixture keeps all fourteen observations`() throws {
        let history = try Self.reporterHistory()
        let latest = try #require(history.entries.last)
        let view = QuotaBurndownChartMenuView(
            provider: .antigravity, histories: [history], width: 310, referenceDate: latest.capturedAt)

        #expect(view._seriesSampleCountsForTesting == ["weekly:10080": 14])
        #expect(view._seriesRemainingForTesting == ["weekly:10080": 100 - latest.usedPercent])
    }

    @Test(arguments: [(2.27, 2), (2.5, 2), (2.500001, 1), (70.0, 1)])
    func `antigravity correction tolerance ends at two and a half points`(drop: Double, count: Int) {
        #expect(Self.sampleCount(provider: .antigravity, drop: drop) == count)
    }

    @Test(arguments: [UsageProvider.codex, .claude, .kiro])
    func `other providers still reset on small decreases`(provider: UsageProvider) {
        #expect(Self.sampleCount(provider: provider, drop: 0.01) == 1)
    }

    @Test(arguments: [nil, 90.0, 121.0])
    func `correction tolerance requires the exact same known reset`(priorResetOffset: Double?) {
        #expect(Self.sampleCount(provider: .antigravity, drop: 1, priorResetOffset: priorResetOffset) == 1)
    }

    @Test
    func `both antigravity session families retain observed corrections`() {
        for name: PlanUtilizationSeriesName in [.session, .antigravityClaudeGPTSession] {
            #expect(Self.sampleCount(provider: .antigravity, drop: 2.27, name: name, minutes: 300) == 2)
        }
        #expect(Self.sampleCount(provider: .antigravity, drop: 2.27, name: .antigravityClaudeGPTWeekly) == 2)
    }

    private static func sampleCount(
        provider: UsageProvider,
        drop: Double,
        priorResetOffset: Double? = 0,
        name: PlanUtilizationSeriesName = .weekly,
        minutes: Int = 10080) -> Int?
    {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = now.addingTimeInterval(3600)
        let history = PlanUtilizationSeriesHistory(name: name, windowMinutes: minutes, entries: [
            .init(
                capturedAt: now.addingTimeInterval(-3600),
                usedPercent: 80,
                resetsAt: priorResetOffset.map { reset.addingTimeInterval($0) }),
            .init(capturedAt: now, usedPercent: 80 - drop, resetsAt: reset),
        ])
        let view = QuotaBurndownChartMenuView(
            provider: provider, histories: [history], width: 310, referenceDate: now)
        return view._seriesSampleCountsForTesting["\(name.rawValue):\(minutes)"]
    }

    /// Redacted 14-point same-reset fixture supplied by @dennech in #5408.
    static func reporterHistory() throws -> PlanUtilizationSeriesHistory {
        let formatter = ISO8601DateFormatter()
        let reset = try #require(formatter.date(from: "2026-12-12T21:59:54Z"))
        let observations: [(String, Double)] = [
            ("2026-12-05T22:51:03Z", 0.09236335754394531),
            ("2026-12-05T23:51:20Z", 0.13391971588134766),
            ("2026-12-06T00:51:38Z", 0.13391971588134766),
            ("2026-12-06T01:51:56Z", 0.13391971588134766),
            ("2026-12-06T02:52:14Z", 0.13391971588134766),
            ("2026-12-06T03:52:32Z", 0.13391971588134766),
            ("2026-12-06T04:52:51Z", 0.13391971588134766),
            ("2026-12-06T05:53:09Z", 0.13391971588134766),
            ("2026-12-06T06:53:26Z", 0.13391971588134766),
            ("2026-12-06T07:44:23Z", 4.3930113315582275),
            ("2026-12-06T08:35:18Z", 7.107806205749512),
            ("2026-12-06T09:32:41Z", 8.888447284698486),
            ("2026-12-06T10:50:59Z", 8.374911546707153),
            ("2026-12-06T11:54:55Z", 13.991045951843262),
        ]
        return try PlanUtilizationSeriesHistory(name: .weekly, windowMinutes: 10080, entries: observations.map {
            try .init(capturedAt: #require(formatter.date(from: $0.0)), usedPercent: $0.1, resetsAt: reset)
        })
    }
}
