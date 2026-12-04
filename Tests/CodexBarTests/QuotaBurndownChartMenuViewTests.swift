import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct QuotaBurndownChartMenuViewTests {
    @Test(arguments: [PlanUtilizationSeriesName.session, .weekly])
    func `saved legacy Codex thirty day windows display as monthly`(name: PlanUtilizationSeriesName) throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let history = PlanUtilizationSeriesHistory(
            name: name,
            windowMinutes: 43200,
            entries: [.init(capturedAt: now, usedPercent: 40, resetsAt: now.addingTimeInterval(86400))])
        let saved = try JSONDecoder().decode(
            PlanUtilizationSeriesHistory.self,
            from: JSONEncoder().encode(history))
        let view = QuotaBurndownChartMenuView(
            provider: .codex,
            histories: [saved],
            width: 400,
            referenceDate: now)

        #expect(saved.name == name)
        #expect(view._seriesTitlesForTesting == ["monthly:43200": L("Monthly")])
        #expect(view._seriesRemainingForTesting == ["monthly:43200": 60])
    }

    @Test
    func `kiro monthly credits show a burndown`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = now.addingTimeInterval(20 * 86400)
        let history = PlanUtilizationSeriesHistory(name: .monthly, windowMinutes: 43200, entries: [
            .init(capturedAt: now.addingTimeInterval(-86400), usedPercent: 10, resetsAt: reset),
            .init(capturedAt: now, usedPercent: 18, resetsAt: reset),
        ])
        let view = QuotaBurndownChartMenuView(
            provider: .kiro,
            histories: [history],
            width: 400,
            referenceDate: now)

        #expect(view._seriesRemainingForTesting == ["monthly:43200": 82])
        #expect(view._seriesSampleCountsForTesting == ["monthly:43200": 2])
    }

    @Test(arguments: [
        ("2026-02-01T00:00:00Z", "2026-03-01T00:00:00Z"),
        ("2026-09-01T00:00:00Z", "2026-10-01T00:00:00Z"),
        ("2026-10-01T00:00:00Z", "2026-11-01T00:00:00Z"),
    ])
    func `kiro burndown starts at the calendar month start`(start: String, reset: String) throws {
        let start = try #require(ISO8601DateFormatter().date(from: start))
        let reset = try #require(ISO8601DateFormatter().date(from: reset))
        let now = start.addingTimeInterval(3600)
        let history = PlanUtilizationSeriesHistory(name: .monthly, windowMinutes: 43200, entries: [
            .init(capturedAt: now, usedPercent: 1, resetsAt: reset),
        ])
        let view = QuotaBurndownChartMenuView(
            provider: .kiro,
            histories: [history],
            width: 400,
            referenceDate: now)

        #expect(view._seriesStartsForTesting == ["monthly:43200": start])
    }

    @Test
    func `legacy and migrated monthly captures merge without duplicate tabs or lost samples`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = now.addingTimeInterval(86400)
        let histories = [
            PlanUtilizationSeriesHistory(name: .session, windowMinutes: 43200, entries: [
                .init(capturedAt: now.addingTimeInterval(-7200), usedPercent: 20, resetsAt: reset),
            ]),
            PlanUtilizationSeriesHistory(name: .weekly, windowMinutes: 43200, entries: [
                .init(capturedAt: now.addingTimeInterval(-3600), usedPercent: 40, resetsAt: reset),
            ]),
            PlanUtilizationSeriesHistory(name: .monthly, windowMinutes: 43200, entries: [
                .init(capturedAt: now.addingTimeInterval(-10800), usedPercent: 10, resetsAt: reset),
                .init(capturedAt: now.addingTimeInterval(-7200), usedPercent: 20, resetsAt: reset),
            ]),
        ]
        let view = QuotaBurndownChartMenuView(
            provider: .codex,
            histories: histories,
            width: 400,
            referenceDate: now)

        #expect(view._seriesTitlesForTesting == ["monthly:43200": L("Monthly")])
        #expect(view._seriesRemainingForTesting == ["monthly:43200": 60])
        #expect(view._seriesSampleCountsForTesting == ["monthly:43200": 3])
        #expect(view._seriesLastKnownMessagesForTesting["monthly:43200"] == LastKnownUsagePresentation.message(
            capturedAt: now.addingTimeInterval(-3600),
            now: now))
    }

    @Test
    func `keeps same duration quota lanes separate`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let histories = [
            PlanUtilizationSeriesHistory(
                name: .weekly,
                windowMinutes: 10080,
                entries: [
                    .init(capturedAt: now, usedPercent: 20, resetsAt: now.addingTimeInterval(3600)),
                ]),
            PlanUtilizationSeriesHistory(
                name: .opus,
                windowMinutes: 10080,
                entries: [
                    .init(
                        capturedAt: now.addingTimeInterval(-7200),
                        usedPercent: 70,
                        resetsAt: now.addingTimeInterval(7200)),
                ]),
        ]

        let view = QuotaBurndownChartMenuView(
            provider: .claude,
            histories: histories,
            width: 400,
            referenceDate: now)

        #expect(view._seriesRemainingForTesting["weekly:10080"] == 80)
        #expect(view._seriesRemainingForTesting["opus:10080"] == 30)
        #expect(view._seriesTitlesForTesting["opus:10080"] == "Sonnet")
        #expect(view._seriesLastKnownMessagesForTesting["weekly:10080"] == LastKnownUsagePresentation.message(
            capturedAt: now,
            now: now))
        #expect(view._seriesLastKnownMessagesForTesting["opus:10080"] == LastKnownUsagePresentation.message(
            capturedAt: now.addingTimeInterval(-7200),
            now: now))
    }

    @Test(arguments: [60.0, 21600.0, 172_800.0])
    func `saved weekly usage reports actual capture time rather than current time`(age: TimeInterval) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let capturedAt = now.addingTimeInterval(-age)
        let history = PlanUtilizationSeriesHistory(
            name: .weekly,
            windowMinutes: 10080,
            entries: [.init(capturedAt: capturedAt, usedPercent: 40, resetsAt: now.addingTimeInterval(86400))])
        let view = QuotaBurndownChartMenuView(
            provider: .codex,
            histories: [history],
            width: 400,
            referenceDate: now)

        #expect(view.hasSeries)
        #expect(view._seriesRemainingForTesting["weekly:10080"] == 60)
        #expect(view._seriesLastKnownMessagesForTesting["weekly:10080"] == LastKnownUsagePresentation.message(
            capturedAt: capturedAt,
            now: now))
        #expect(view._seriesLastKnownMessagesForTesting["weekly:10080"] != LastKnownUsagePresentation.message(
            capturedAt: now,
            now: now))
    }

    @Test
    func `hides a completed reset window`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let history = PlanUtilizationSeriesHistory(
            name: .session,
            windowMinutes: 300,
            entries: [
                .init(
                    capturedAt: now.addingTimeInterval(-3600),
                    usedPercent: 40,
                    resetsAt: now.addingTimeInterval(-1)),
            ])

        let view = QuotaBurndownChartMenuView(
            provider: .codex,
            histories: [history],
            width: 400,
            referenceDate: now)

        #expect(!view.hasSeries)
    }

    @Test
    func `antigravity structured families render separate burndown lanes`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let gemini5hReset = now.addingTimeInterval(3 * 3600)
        let geminiWeeklyReset = now.addingTimeInterval(3 * 86400)
        let claudeWeeklyReset = now.addingTimeInterval(5 * 86400)
        let histories = [
            PlanUtilizationSeriesHistory(
                name: .session,
                windowMinutes: 300,
                entries: [
                    .init(capturedAt: now.addingTimeInterval(-3600), usedPercent: 10, resetsAt: gemini5hReset),
                    .init(capturedAt: now, usedPercent: 25, resetsAt: gemini5hReset),
                ]),
            PlanUtilizationSeriesHistory(
                name: .weekly,
                windowMinutes: 10080,
                entries: [
                    .init(capturedAt: now.addingTimeInterval(-86400), usedPercent: 20, resetsAt: geminiWeeklyReset),
                    .init(capturedAt: now, usedPercent: 42, resetsAt: geminiWeeklyReset),
                ]),
            PlanUtilizationSeriesHistory(
                name: .antigravityClaudeGPTSession,
                windowMinutes: 300,
                entries: [
                    .init(capturedAt: now, usedPercent: 0, resetsAt: nil),
                ]),
            PlanUtilizationSeriesHistory(
                name: .antigravityClaudeGPTWeekly,
                windowMinutes: 10080,
                entries: [
                    .init(capturedAt: now.addingTimeInterval(-86400), usedPercent: 30, resetsAt: claudeWeeklyReset),
                    .init(capturedAt: now, usedPercent: 50, resetsAt: claudeWeeklyReset),
                ]),
        ]

        let view = QuotaBurndownChartMenuView(
            provider: .antigravity,
            histories: histories,
            width: 400,
            referenceDate: now)

        #expect(view._seriesTitlesForTesting == [
            "session:300": "Gemini 5h",
            "weekly:10080": "Gemini weekly",
            "antigravityClaudeGPTWeekly:10080": "Claude/GPT weekly",
        ])
        #expect(view._seriesRemainingForTesting == [
            "session:300": 75,
            "weekly:10080": 58,
            "antigravityClaudeGPTWeekly:10080": 50,
        ])
        #expect(view._seriesSampleCountsForTesting == [
            "session:300": 2,
            "weekly:10080": 2,
            "antigravityClaudeGPTWeekly:10080": 2,
        ])
    }

    @Test
    func `antigravity pool observations suppress burndown`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let poolSnapshot = UsageSnapshot(
            primary: .init(
                usedPercent: 40,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: nil,
            updatedAt: now)
        let histories = [
            PlanUtilizationSeriesHistory(
                name: .weekly,
                windowMinutes: 10080,
                entries: [.init(capturedAt: now, usedPercent: 40, resetsAt: now.addingTimeInterval(86400))]),
        ]

        let view = QuotaBurndownChartMenuView(
            provider: .antigravity,
            histories: histories,
            snapshot: poolSnapshot,
            width: 400,
            referenceDate: now)

        #expect(!view.hasSeries)
    }
}
