import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

/// A source that publishes contiguous but shorter history (a 120-day plugin feed viewed over 365
/// days) once showed `Coverage: 120 / 365` while presenting its 120-day sum as the exact 365-day
/// total. These tests pin the rule that decides when a window total is a floor.
struct SpendDashboardCoverageLowerBoundTests {
    @Test
    func `a 120 day source is a floor inside a 365 day dashboard`() throws {
        let model = Self.model(inputs: [Self.input(id: "long", historyDays: 120)], requestedDays: 365)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.coveredDayCount == 120)
        #expect(provider.totalCost == 5)
        #expect(provider.totalTokens == 10)
        #expect(provider.costIsLowerBound)
        #expect(provider.tokensAreLowerBound)
        #expect(group.hasPartialCost)
        #expect(group.hasPartialTokens)

        let breakdown = try #require(spendDashboardProviderBreakdowns(group).first)
        #expect(breakdown.costIsLowerBound)
        #expect(breakdown.tokensAreLowerBound)
        #expect(breakdown.hasPartialCost)
        #expect(breakdown.hasPartialTokens)

        let exported = try #require(SpendDashboardExportPayload.make(model: model, hiddenSourceIDs: []).groups.first)
        #expect(exported.costIsLowerBound)
        #expect(exported.tokensAreLowerBound)
        #expect(exported.providers.first?.costIsLowerBound == true)
        #expect(exported.providers.first?.tokensAreLowerBound == true)
    }

    @Test(arguments: [30, 90])
    func `the same 120 day source is exact once the window fits inside it`(requestedDays: Int) throws {
        let model = Self.model(inputs: [Self.input(id: "long", historyDays: 120)], requestedDays: requestedDays)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.coveredDayCount == requestedDays)
        #expect(provider.costIsLowerBound == false)
        #expect(provider.tokensAreLowerBound == false)
        #expect(group.hasPartialCost == false)
        #expect(group.hasPartialTokens == false)
    }

    /// Matches `OpenRouterSharingTests`: a completed-days feed ends yesterday, so the trailing
    /// in-progress day is not a shortfall, but a window reaching further back is.
    @Test
    func `a completed days source is exact in its own 30 day window`() throws {
        let model = Self.model(inputs: [Self.completedSource(id: "completed")], requestedDays: 30)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.coveredDayCount == 29)
        #expect(provider.costIsLowerBound == false)
        #expect(provider.tokensAreLowerBound == false)
        #expect(group.hasPartialCost == false)
        #expect(group.hasPartialTokens == false)
    }

    @Test
    func `the same completed days source is a floor in a 90 day window`() throws {
        let model = Self.model(inputs: [Self.completedSource(id: "completed")], requestedDays: 90)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.costIsLowerBound)
        #expect(provider.tokensAreLowerBound)
    }

    @Test
    func `a snapshot more than one day stale is a floor`() throws {
        let stale = Self.input(id: "stale", historyDays: 30, updatedAtOffset: -10)
        let model = Self.model(inputs: [stale], requestedDays: 30)
        let provider = try #require(model.groups.first?.providers.first)

        #expect(provider.costIsLowerBound)
        #expect(provider.tokensAreLowerBound)
    }

    @Test
    func `a live snapshot one day stale is a floor`() throws {
        let yesterday = Self.input(id: "yesterday", historyDays: 30, updatedAtOffset: -1)
        let model = Self.model(inputs: [yesterday], requestedDays: 30)
        let provider = try #require(model.groups.first?.providers.first)

        #expect(provider.costIsLowerBound)
        #expect(provider.tokensAreLowerBound)
    }

    @Test
    func `a fully attributed short source marks model ranking partial over the window but complete on a covered day`()
        throws
    {
        let entry = CostUsageDailyReport.Entry(
            date: "2026-07-15",
            inputTokens: 6,
            outputTokens: 4,
            totalTokens: 10,
            costUSD: 5,
            modelsUsed: ["example-model"],
            modelBreakdowns: [.init(modelName: "example-model", costUSD: 5, totalTokens: 10)])
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 5,
            last30DaysTokens: 10,
            last30DaysCostUSD: 5,
            currencyCode: "USD",
            historyDays: 120,
            daily: [entry],
            updatedAt: Self.now)
        let input = SpendDashboardModel.ProviderInput(
            id: "short-attributed",
            provider: .claude,
            displayName: "Claude",
            snapshot: snapshot)

        let fullWindow = Self.model(inputs: [input], requestedDays: 365)
        let windowGroup = try #require(fullWindow.groups.first)
        #expect(windowGroup.hasPartialCost)
        #expect(windowGroup.hasPartialTokens)
        let windowRanking = try #require(SpendModelRanking.make(windowGroup))
        #expect(windowRanking.isPartial)
        #expect(windowRanking.rows.allSatisfy { $0.share == nil })

        let coveredDay = try #require(Self.calendar.date(byAdding: .day, value: -1, to: Self.now))
        let singleDay = SpendDashboardModel.build(
            inputs: [input],
            requestedDays: 365,
            now: Self.now,
            calendar: Self.calendar,
            selectedDay: coveredDay)
        let dayGroup = try #require(singleDay.groups.first)
        let dayRanking = try #require(SpendModelRanking.make(dayGroup))
        #expect(dayRanking.isPartial == false)
        #expect(dayRanking.rows.map(\.share) == [1.0])
    }

    @Test
    func `a third party local calendar plugin at UTC+14 keeps today inside dashboard coverage`() throws {
        let plus14 = try #require(TimeZone(secondsFromGMT: 14 * 3600))
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.locale = Locale(identifier: "en_US_POSIX")
        localCalendar.timeZone = plus14
        // 2026-07-15T11:00:00Z is 2026-07-16T01:00:00+14:00 (different civil date from UTC).
        let now = Date(timeIntervalSince1970: 1_784_113_200)
        let pluginID = try #require(ProviderInstanceID(rawValue: "custom-local-plugin"))
        let entry = Self.entry(day: "2026-07-16", cost: 7, tokens: 42)
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 42,
            sessionCostUSD: 7,
            last30DaysTokens: 42,
            last30DaysCostUSD: 7,
            currencyCode: "USD",
            historyDays: 30,
            daily: [entry],
            bucketTimeZone: plus14,
            updatedAt: now)
        let model = SpendDashboardModel.build(
            inputs: [.init(id: "custom-local", providerID: pluginID, displayName: "Custom Local", snapshot: snapshot)],
            requestedDays: 30,
            now: now,
            calendar: localCalendar)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.coveredDayCount == 30)
        #expect(provider.totalCost == 7)
        #expect(provider.totalTokens == 42)
        #expect(provider.costIsLowerBound == false)
        #expect(provider.tokensAreLowerBound == false)
    }

    @Test(arguments: [false, true])
    func `a plugin ending yesterday is exact only when it explicitly declares excludesCurrentDay`(
        excludesCurrentDay: Bool) async throws
    {
        let pluginID = try #require(ProviderInstanceID(rawValue: "plugin-trailing-contract"))
        let flag = excludesCurrentDay ? "excludesCurrentDay: true," : ""
        let source = """
        defineProvider({
          id: "plugin-trailing-contract",
          name: "Trailing",
          endpoints: ["https://example.com"],
          settings: [],
          async fetchUsage() {
            return {
              costUsage: {
                currency: "USD",
                historyDays: 30,
                windowEnd: "2026-07-15",
                \(flag)
                entries: [{ date: "2026-07-15", inputTokens: 6, outputTokens: 4, requests: 1, cost: 5 }]
              }
            };
          }
        });
        """
        let runtime = try ProviderPluginRuntime(source: source, allowsDynamicID: true)
        let usage = try await runtime.fetchUsage(now: Self.now, timeZone: #require(TimeZone(secondsFromGMT: 0)))
        let cost = try #require(usage.costUsage)
        #expect(cost.excludesCurrentDay == excludesCurrentDay)

        let model = SpendDashboardModel.build(
            inputs: [.init(id: "plugin", providerID: pluginID, displayName: "Trailing", snapshot: cost)],
            requestedDays: 30,
            now: Self.now,
            calendar: Self.calendar)
        let provider = try #require(model.groups.first?.providers.first)
        #expect(provider.costIsLowerBound == !excludesCurrentDay)
        #expect(provider.tokensAreLowerBound == !excludesCurrentDay)
    }

    @Test
    func `an unknown cost total is never marked as a floor`() throws {
        let unpriced = Self.input(id: "tokens-only", historyDays: 120, cost: nil)
        let model = Self.model(inputs: [unpriced], requestedDays: 365)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.totalCost == nil)
        #expect(provider.totalTokens == 10)
        #expect(provider.costIsLowerBound == false)
        #expect(provider.tokensAreLowerBound)
    }

    @Test
    func `an unknown token total is never marked as a floor`() throws {
        let spendOnly = Self.input(id: "spend-only", historyDays: 120, tokens: nil)
        let model = Self.model(inputs: [spendOnly], requestedDays: 365)
        let group = try #require(model.groups.first)
        let provider = try #require(group.providers.first)

        #expect(provider.totalTokens == nil)
        #expect(provider.totalCost == 5)
        #expect(provider.tokensAreLowerBound == false)
        #expect(provider.costIsLowerBound)
    }

    @Test
    func `a complete and a short source share one group with per provider flags`() throws {
        let model = Self.model(
            inputs: [
                Self.input(id: "complete", historyDays: 365),
                Self.input(id: "short", historyDays: 120),
            ],
            requestedDays: 365)
        let group = try #require(model.groups.first)

        let complete = try #require(group.providers.first { $0.id == "complete" })
        let short = try #require(group.providers.first { $0.id == "short" })
        #expect(complete.coveredDayCount == 365)
        #expect(complete.costIsLowerBound == false)
        #expect(complete.tokensAreLowerBound == false)
        #expect(short.coveredDayCount == 120)
        #expect(short.costIsLowerBound)
        #expect(short.tokensAreLowerBound)
        // The common coverage is still the shorter source's, so the group totals are floors.
        #expect(group.coveredDayCount == 120)
        #expect(group.hasPartialCost)
        #expect(group.hasPartialTokens)
        #expect(group.totalCost == 10)
    }

    @Test
    func `a partial scan keeps its own lower bound even with no total`() throws {
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            currencyCode: "USD",
            historyDays: 30,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: [],
            updatedAt: Self.now)
        let input = SpendDashboardModel.ProviderInput(
            id: "partial",
            provider: .claude,
            displayName: "Claude",
            snapshot: snapshot)
        let provider = try #require(
            SpendDashboardModel.build(inputs: [input], requestedDays: 30, now: Self.now, calendar: Self.calendar)
                .groups.first?.providers.first)

        #expect(provider.totalCost == nil)
        #expect(provider.totalTokens == nil)
        #expect(provider.costIsLowerBound)
        #expect(provider.tokensAreLowerBound)
    }

    private static func model(
        inputs: [SpendDashboardModel.ProviderInput],
        requestedDays: Int) -> SpendDashboardModel
    {
        SpendDashboardModel.build(
            inputs: inputs,
            requestedDays: requestedDays,
            now: self.now,
            calendar: self.calendar)
    }

    private static func input(
        id: String,
        historyDays: Int,
        updatedAtOffset: Int = 0,
        cost: Double? = 5,
        tokens: Int? = 10) -> SpendDashboardModel.ProviderInput
    {
        let updatedAt = Self.calendar.date(byAdding: .day, value: updatedAtOffset, to: Self.now) ?? Self.now
        // One day before the source's own window end, so the row is always inside its coverage.
        let day = Self.calendar.date(byAdding: .day, value: -1, to: updatedAt) ?? updatedAt
        return SpendDashboardModel.ProviderInput(
            id: id,
            provider: .claude,
            displayName: "Claude",
            snapshot: Self.snapshot(
                historyDays: historyDays,
                entries: [Self.entry(day: Self.dayKey(day), cost: cost, tokens: tokens)],
                updatedAt: updatedAt))
    }

    private static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// The completed-days shape: a 30-day window that intentionally excludes today, as OpenRouter publishes it.
    private static func completedSource(id: String) -> SpendDashboardModel.ProviderInput {
        SpendDashboardModel.ProviderInput(
            id: id,
            provider: .openrouter,
            displayName: "OpenRouter",
            snapshot: self.snapshot(
                historyDays: 30,
                entries: [self.entry(day: "2026-07-15", cost: 5, tokens: 10)],
                excludesCurrentDay: true,
                updatedAt: self.calendar.date(byAdding: .day, value: -1, to: self.now) ?? self.now))
    }

    private static func snapshot(
        historyDays: Int,
        entries: [CostUsageDailyReport.Entry],
        excludesCurrentDay: Bool = false,
        updatedAt: Date) -> CostUsageTokenSnapshot
    {
        CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            currencyCode: "USD",
            historyDays: historyDays,
            daily: entries,
            excludesCurrentDay: excludesCurrentDay,
            updatedAt: updatedAt)
    }

    private static func entry(day: String, cost: Double?, tokens: Int?) -> CostUsageDailyReport.Entry {
        CostUsageDailyReport.Entry(
            date: day,
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: tokens,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil)
    }

    private static let now = Date(timeIntervalSince1970: 1_784_179_200) // 2026-07-16 00:00:00 UTC
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}
