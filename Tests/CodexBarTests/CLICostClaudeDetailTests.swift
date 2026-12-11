import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLICostClaudeDetailTests {
    @Test(arguments: [
        (UsageProvider.claude, "claude-sonnet-4", false),
        (UsageProvider.codex, "gpt-5.4", true),
    ])
    func `breakdown stays hidden unless requested for Claude`(
        provider: UsageProvider, model: String, includeBreakdown: Bool)
    {
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 0.1,
            last30DaysTokens: 10,
            last30DaysCostUSD: 0.1,
            daily: [Self.entry(
                date: "2026-08-27",
                tokens: 10,
                cost: 0.1,
                model: model)],
            updatedAt: Date(timeIntervalSince1970: 1_777_000_000))

        let output = if includeBreakdown {
            Self.render(provider: provider, snapshot: snapshot)
        } else {
            // Exercise the production default.
            CodexBarCLI.renderCostText(provider: provider, snapshot: snapshot, useColor: false)
        }

        #expect(!output.contains("Daily breakdown"))
        #expect(!output.contains("Top models"))
    }

    @Test
    func `daily detail uses the configured bucket calendar and labels the interval`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 14 * 60 * 60))
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-08-26T12:30:00Z"))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 20,
            sessionCostUSD: 0.2,
            last30DaysTokens: 20,
            last30DaysCostUSD: 0.2,
            historyDays: 30,
            historyLabel: "Custom full-history label",
            daily: [
                Self.entry(date: "2026-08-21", tokens: 10, cost: 0.1, model: "claude-sonnet-4-20250514"),
                Self.entry(date: "2026-08-27", tokens: 10, cost: 0.1, model: "claude-sonnet-4-20250514"),
            ],
            updatedAt: updatedAt)

        let output = Self.render(
            snapshot: snapshot,
            calendar: calendar)

        #expect(output.contains("Daily breakdown (last 7 calendar days):"))
        #expect(output.contains("2026-08-21:"))
        #expect(output.contains("2026-08-27:"))
        #expect(!output.contains("last 2 days"))
        #expect(output.contains("Top models (last 7 calendar days):"))
        #expect(!output.contains("Top models (Custom"))
    }

    @Test
    func `model aggregation stays unknown on integer overflow`() throws {
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-08-27T12:00:00Z"))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyCoverageIsEstablished: true,
            daily: [
                Self.entry(
                    date: "2026-08-26",
                    tokens: Int.max - 1,
                    cost: 1.0,
                    model: "claude-sonnet-4-20250514"),
                Self.entry(
                    date: "2026-08-27",
                    tokens: 2,
                    cost: 1.0,
                    model: "claude-sonnet-4-20250514"),
            ],
            updatedAt: updatedAt)

        let output = Self.render(
            snapshot: snapshot,
            calendar: Self.utcCalendar)

        #expect(output.contains("Top models (last 7 calendar days — partial):"))
        #expect(output.contains("Ranking is partial"))
    }

    @Test
    func `model ranking distinguishes unattributed usage from explicit zero`() throws {
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-08-27T12:00:00Z"))
        let attributed = Self.entry(
            date: "2026-08-27",
            tokens: 10,
            cost: 0.1,
            model: "claude-sonnet-4-20250514")
        let positiveUnattributed = Self.entry(date: "2026-08-26", tokens: 5, cost: 0.05)
        let explicitZero = Self.entry(date: "2026-08-26", tokens: 0, cost: 0)

        let partialSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 15,
            sessionCostUSD: 0.15,
            last30DaysTokens: 15,
            last30DaysCostUSD: 0.15,
            historyCoverageIsEstablished: true,
            daily: [positiveUnattributed, attributed],
            updatedAt: updatedAt)
        let completeSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 0.1,
            last30DaysTokens: 10,
            last30DaysCostUSD: 0.1,
            historyCoverageIsEstablished: true,
            daily: [explicitZero, attributed],
            updatedAt: updatedAt)

        let partial = Self.render(
            snapshot: partialSnapshot,
            calendar: Self.utcCalendar)
        let complete = Self.render(
            snapshot: completeSnapshot,
            calendar: Self.utcCalendar)

        #expect(partial.contains("Top models (last 7 calendar days — partial):"))
        #expect(partial.contains("Ranking is partial"))
        #expect(complete.contains("Top models (last 7 calendar days):"))
        #expect(!complete.contains("Ranking is partial"))
    }

    @Test
    func `stale history falls back to recorded days capped at the requested interval`() {
        let old = [
            Self.entry(date: "2020-01-01", tokens: 10, cost: 0.1, model: "claude-sonnet-4-20250514"),
            Self.entry(date: "2020-01-02", tokens: 20, cost: 0.2, model: "claude-sonnet-4-20250514"),
            Self.entry(date: "2020-01-03", tokens: 30, cost: 0.3, model: "claude-sonnet-4-20250514"),
        ]
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 60,
            last30DaysCostUSD: 0.6,
            historyDays: 1,
            daily: old,
            updatedAt: Date(timeIntervalSince1970: 1_777_000_000))

        let output = Self.render(
            snapshot: snapshot)

        // One recorded day (not three): the fallback honors the requested interval
        // and never labels stale rows as calendar days.
        #expect(output.contains("Daily breakdown (last 1 recorded day):"))
        #expect(output.contains("2020-01-03:"))
        #expect(!output.contains("2020-01-02:"))
        #expect(!output.contains("calendar day"))
        #expect(output.contains("Top models (last 1 recorded day):"))
    }

    @Test
    func `single day detail uses a singular shared period label`() throws {
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-08-27T12:00:00Z"))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 0.1,
            last30DaysTokens: 10,
            last30DaysCostUSD: 0.1,
            historyDays: 1,
            daily: [Self.entry(
                date: "2026-08-27",
                tokens: 10,
                cost: 0.1,
                model: "fixture-model")],
            updatedAt: updatedAt)
        let output = Self.render(
            snapshot: snapshot,
            calendar: Self.utcCalendar)
        #expect(output.contains("Daily breakdown (last 1 calendar day):"))
        #expect(output.contains("Top models (last 1 calendar day):"))
    }

    @Test
    func `detail uses calendar days across daylight saving and excludes older models`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-03-08T10:30:00Z"))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 0.1,
            last30DaysTokens: 30,
            last30DaysCostUSD: 0.3,
            daily: [
                Self.entry(date: "2026-03-01", tokens: 10, cost: 0.1, model: "fixture-old"),
                Self.entry(date: "2026-03-02", tokens: 10, cost: 0.1, model: "fixture-recent"),
                Self.entry(date: "2026-03-08", tokens: 10, cost: 0.1, model: "fixture-recent"),
            ],
            updatedAt: updatedAt)
        let output = Self.render(
            snapshot: snapshot,
            calendar: calendar)
        #expect(output.contains("Top models (last 7 calendar days):"))
        #expect(output.contains("2026-03-02:"))
        #expect(output.contains("2026-03-08:"))
        #expect(!output.contains("2026-03-01:"))
        #expect(!output.contains("fixture-old"))
    }

    @Test
    func `merged priced subtotals retain unpriced coverage in detail`() throws {
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-08-27T12:00:00Z"))
        let priced = Self.entry(date: "2026-08-27", tokens: 10, cost: 0.1, model: "fixture-model")
        let unpriced = CostUsageDailyReport.Entry(
            date: "2026-08-27",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: 5,
            costUSD: nil,
            modelsUsed: ["fixture-model"],
            modelBreakdowns: [.init(
                modelName: "fixture-model",
                costUSD: nil,
                totalTokens: 5)])
        let report = CostUsageDailyReport.merged([
            CostUsageDailyReport(data: [priced], summary: nil),
            CostUsageDailyReport(data: [unpriced], summary: nil),
        ])
        let entry = try #require(report.data.first)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.modelBreakdowns?.first?.costUSD == 0.1)
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 15,
            sessionCostUSD: 0.1,
            last30DaysTokens: 15,
            last30DaysCostUSD: 0.1,
            daily: report.data,
            updatedAt: updatedAt)
        let output = Self.render(
            snapshot: snapshot,
            calendar: Self.utcCalendar)
        #expect(output.contains("2026-08-27: —"))
        #expect(output.contains("Top models (last 7 calendar days — partial):"))
        #expect(output.contains("Ranking is partial"))
    }

    private static func render(
        provider: UsageProvider = .claude,
        snapshot: CostUsageTokenSnapshot,
        calendar: Calendar = .current,
        includeBreakdown: Bool = true) -> String
    {
        CodexBarCLI.renderCostText(
            provider: provider,
            snapshot: snapshot,
            useColor: false,
            calendar: calendar,
            includeBreakdown: includeBreakdown)
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func entry(
        date: String,
        tokens: Int,
        cost: Double,
        model: String? = nil) -> CostUsageDailyReport.Entry
    {
        let breakdowns = model.map {
            [CostUsageDailyReport.ModelBreakdown(modelName: $0, costUSD: cost, totalTokens: tokens)]
        } ?? []
        return CostUsageDailyReport.Entry(
            date: date,
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: tokens,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: breakdowns)
    }
}
