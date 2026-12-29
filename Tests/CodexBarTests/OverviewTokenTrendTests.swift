import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct OverviewTokenTrendTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    private static let now = Date(timeIntervalSince1970: 1_767_355_200) // 2026-01-02T12:00:00Z

    private static func dayKey(_ date: Date, calendar: Calendar = utc) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0)
    }

    private static func entry(
        daysAgo: Int,
        tokens: Int?,
        costUSD: Double? = 1,
        requestCount: Int? = 1,
        incompleteRequestCount: Int = 0,
        now: Date = now,
        calendar: Calendar = utc) -> CostUsageDailyReport.Entry
    {
        let date = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
        let breakdowns: [CostUsageDailyReport.ModelBreakdown]? = incompleteRequestCount > 0
            ? [
                CostUsageDailyReport.ModelBreakdown(
                    modelName: "test-model",
                    costUSD: costUSD,
                    totalTokens: tokens,
                    requestCount: requestCount,
                    incompleteRequestCount: incompleteRequestCount),
            ]
            : nil
        return CostUsageDailyReport.Entry(
            date: self.dayKey(date, calendar: calendar),
            inputTokens: tokens,
            outputTokens: nil,
            totalTokens: tokens,
            requestCount: requestCount,
            costUSD: costUSD,
            modelsUsed: ["test-model"],
            modelBreakdowns: breakdowns)
    }

    private static func input(
        id: String? = nil,
        provider: UsageProvider,
        daily: [CostUsageDailyReport.Entry],
        last30DaysTokens: Int? = nil,
        historyDays: Int = 30,
        historyScanIsPartial: Bool = false,
        currencyCode: String = "USD",
        sourceKind: SpendDashboardModel.SourceKind = .native,
        now: Date = now) -> SpendDashboardModel.ProviderInput
    {
        SpendDashboardModel.ProviderInput(
            id: id ?? provider.rawValue,
            provider: provider,
            displayName: provider.rawValue.capitalized,
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: nil,
                sessionCostUSD: nil,
                last30DaysTokens: last30DaysTokens,
                last30DaysCostUSD: nil,
                currencyCode: currencyCode,
                historyDays: historyDays,
                historyScanIsPartial: historyScanIsPartial,
                costProvenance: .listPriceEstimate,
                daily: daily,
                updatedAt: now),
            sourceKind: sourceKind)
    }

    @Test
    func `recorded provider segments sum to bar and range totals across accounts`() throws {
        let claude = Self.input(
            provider: .claude,
            daily: [Self.entry(daysAgo: 1, tokens: 100), Self.entry(daysAgo: 0, tokens: 50)],
            last30DaysTokens: 150)
        let codexA = Self.input(
            id: "codex:a",
            provider: .codex,
            daily: [Self.entry(daysAgo: 1, tokens: 200), Self.entry(daysAgo: 10, tokens: 400)],
            last30DaysTokens: 600)
        let codexB = Self.input(
            id: "codex:b",
            provider: .codex,
            daily: [Self.entry(daysAgo: 1, tokens: 300)],
            last30DaysTokens: 300)

        let model = SpendDashboardModel.build(
            inputs: [claude, codexA, codexB],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.claude, .codex])
        #expect(trend.week.buckets.count == 7)
        #expect(trend.month.buckets.count == 30)

        let yesterday = try #require(Self.utc.date(byAdding: .day, value: -1, to: Self.utc.startOfDay(for: Self.now)))
        let yesterdayBucket = try #require(trend.week.buckets.first { $0.date == yesterday })
        #expect(yesterdayBucket.counts == [.init(value: 100), .init(value: 500)])
        #expect(yesterdayBucket.total == .init(value: 600))
        #expect(trend.week.totals == [.init(value: 150), .init(value: 500)])
        #expect(trend.week.total == .init(value: 650))
        #expect(trend.month.totals == [.init(value: 150), .init(value: 900)])
        #expect(trend.month.total == .init(value: 1050))
    }

    @Test
    func `hidden sources canonical Codex replacement and multiple currencies preserve ownership`() throws {
        let claude = Self.input(
            id: "claude",
            provider: .claude,
            daily: [Self.entry(daysAgo: 0, tokens: 120)],
            last30DaysTokens: 120,
            currencyCode: "EUR")
        let hidden = Self.input(
            id: "codex:hidden",
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: 900)],
            last30DaysTokens: 900)
        let nativeCodex = Self.input(
            id: "codex:native",
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: 500)],
            last30DaysTokens: 500,
            sourceKind: .native)
        let openCodex = Self.input(
            id: SpendDashboardModel.openCodexSourceID,
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: 250)],
            last30DaysTokens: 250,
            sourceKind: .openCodex)

        let model = SpendDashboardModel.build(
            inputs: [claude, hidden, nativeCodex, openCodex],
            now: Self.now,
            calendar: Self.utc,
            hiddenSourceIDs: ["codex:hidden"],
            hideNativeCodexWhenOpenCodexPresent: true,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.claude, .codex])
        #expect(trend.week.totals == [.init(value: 120), .init(value: 250)])
        #expect(trend.week.total == .init(value: 370))
    }

    @Test
    func `disjoint coverage retains independently recorded bars without fabricating zeros`() throws {
        let codex = Self.input(
            provider: .codex,
            daily: (0..<7).map { Self.entry(daysAgo: $0, tokens: 100) },
            last30DaysTokens: 700,
            historyDays: 7)
        let openCodeGo = Self.input(
            provider: .opencodego,
            daily: [Self.entry(daysAgo: 0, tokens: 40)],
            last30DaysTokens: 40,
            historyDays: 1)

        let model = SpendDashboardModel.build(
            inputs: [codex, openCodeGo],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.codex, .opencodego])
        #expect(trend.week.buckets.dropLast().allSatisfy { $0.counts == [.init(value: 100), .empty] })
        #expect(trend.week.buckets.last?.counts == [.init(value: 100), .init(value: 40)])
        #expect(trend.week.total == .init(value: 740))
    }

    @Test
    func `recorded zeros stay distinct from absent days and partial records carry lower bounds`() throws {
        let explicitZero = Self.input(
            provider: .claude,
            daily: [Self.entry(daysAgo: 0, tokens: 0)],
            last30DaysTokens: 0)
        let incompleteOnly = Self.input(
            provider: .gemini,
            daily: [Self.entry(daysAgo: 0, tokens: nil, costUSD: nil, requestCount: 0, incompleteRequestCount: 2)])
        let partialCodex = Self.input(
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: 200, requestCount: 3, incompleteRequestCount: 1)],
            last30DaysTokens: 200)

        let model = SpendDashboardModel.build(
            inputs: [explicitZero, incompleteOnly, partialCodex],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.claude, .codex])
        #expect(trend.week.buckets.first?.total == .empty)
        #expect(trend.week.buckets.last?.counts == [.init(value: 0), .init(value: 200, isLowerBound: true)])
        #expect(trend.week.total == .init(value: 200, isLowerBound: true))
    }

    @Test
    func `contradictory aggregates cost-only rows and integer overflow fail safely`() throws {
        let contradicted = Self.input(
            provider: .claude,
            daily: [Self.entry(daysAgo: 0, tokens: 100)],
            last30DaysTokens: 999)
        let mixedCostOnly = Self.input(
            provider: .opencodego,
            daily: [
                Self.entry(daysAgo: 1, tokens: 150, costUSD: 1),
                Self.entry(daysAgo: 0, tokens: nil, costUSD: 2),
            ],
            last30DaysTokens: nil)
        let negative = Self.input(
            provider: .gemini,
            daily: [Self.entry(daysAgo: 0, tokens: -5)],
            last30DaysTokens: nil)

        let model = SpendDashboardModel.build(
            inputs: [contradicted, mixedCostOnly, negative],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.opencodego])
        #expect(trend.week.buckets.last?.total == .init(value: nil, isLowerBound: true))
        #expect(trend.week.total == .init(value: 150, isLowerBound: true))

        let overflowA = Self.input(
            id: "codex:a",
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: Int.max)],
            last30DaysTokens: Int.max)
        let overflowB = Self.input(
            id: "codex:b",
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: 1)],
            last30DaysTokens: 1)
        let overflowModel = SpendDashboardModel.build(
            inputs: [overflowA, overflowB],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let overflowTrend = try #require(overflowModel.overviewTrend)
        #expect(overflowTrend.week.buckets.last?.total == .overflow)
        #expect(overflowTrend.week.total == .overflow)
    }

    @Test
    func `Azores fall-back DST maps colliding UTC days onto one display bucket matching the dashboard`() throws {
        var azores = Calendar(identifier: .gregorian)
        azores.timeZone = try #require(TimeZone(identifier: "Atlantic/Azores"))
        let now = try #require(Self.utc.date(from: DateComponents(year: 2025, month: 10, day: 27, hour: 12)))
        let oct26Azores = try #require(azores.date(from: DateComponents(year: 2025, month: 10, day: 26)))

        let openRouter = Self.input(
            provider: .openrouter,
            daily: [
                CostUsageDailyReport.Entry(
                    date: "2025-10-26",
                    inputTokens: 100,
                    outputTokens: nil,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
                CostUsageDailyReport.Entry(
                    date: "2025-10-27",
                    inputTokens: 250,
                    outputTokens: nil,
                    totalTokens: 250,
                    requestCount: 1,
                    costUSD: 2,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            last30DaysTokens: 350,
            now: now)

        let model = SpendDashboardModel.build(
            inputs: [openRouter],
            now: now,
            calendar: azores,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        let bucket = try #require(trend.week.buckets.first { $0.date == oct26Azores })
        #expect(bucket.total == .init(value: 350))
        #expect(trend.week.total == .init(value: 350))
    }

    @Test
    @MainActor
    func `selection supports hover pinning range changes stale cleanup and 30D-only empty 7D state`() throws {
        let older = Self.input(
            provider: .codex,
            daily: [Self.entry(daysAgo: 12, tokens: 420)],
            last30DaysTokens: 420)
        let model = SpendDashboardModel.build(
            inputs: [older],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.week.total == .empty)
        #expect(trend.month.total == .init(value: 420))

        let state = OverviewTrendSelectionState()
        let view = OverviewTokenTrendView(trend: trend, selectionState: state)
        #expect(view.subtitle(for: state.selection).contains(L("No data")))

        let dayA = try #require(trend.month.buckets.first?.date)
        let dayB = try #require(trend.month.buckets.last?.date)
        state.selection.select(.month)
        #expect(view.subtitle(for: state.selection).contains(L("overview_trend_recorded_only")))

        state.selection.toggle(dayA)
        #expect(state.selection.pinned == dayA)
        #expect(state.selection.selectedDate == dayA)

        state.selection.hovered = dayB
        #expect(state.selection.selectedDate == dayB)
        state.selection.hovered = nil
        #expect(state.selection.selectedDate == dayA)

        state.selection.toggle(dayA)
        #expect(state.selection.pinned == nil)

        state.selection.pinned = Date(timeIntervalSince1970: 0)
        state.reconcile(with: trend)
        #expect(state.selection.pinned == nil)
    }

    @Test
    @MainActor
    func `account token gaps qualify combined provider totals and compact lower bounds round downward`() throws {
        let meteredAccount = Self.input(
            id: "codex:acct-a",
            provider: .codex,
            daily: [Self.entry(daysAgo: 0, tokens: 1999)],
            last30DaysTokens: 1999)
        let forkGapSnapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 30,
            historyScanIsPartial: true,
            costProvenance: .listPriceEstimate,
            daily: [
                CostUsageDailyReport.Entry(
                    date: Self.dayKey(Self.now),
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: nil,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil,
                    unmeteredRequestCount: 1),
            ],
            updatedAt: Self.now)
        let gapAccount = SpendDashboardModel.ProviderInput(
            id: "codex:acct-b",
            provider: .codex,
            displayName: "Codex B",
            snapshot: forkGapSnapshot)

        let model = SpendDashboardModel.build(
            inputs: [meteredAccount, gapAccount],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.codex])
        #expect(trend.week.buckets.last?.total == .init(value: 1999, isLowerBound: true))
        #expect(trend.week.total == .init(value: 1999, isLowerBound: true))

        // A date with only gap records stays blank while still qualifying the range total.
        let earlierMetered = Self.input(
            id: "codex:acct-a",
            provider: .codex,
            daily: [Self.entry(daysAgo: 1, tokens: 100)],
            last30DaysTokens: 100)
        let splitModel = SpendDashboardModel.build(
            inputs: [earlierMetered, gapAccount],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let splitTrend = try #require(splitModel.overviewTrend)
        #expect(splitTrend.week.buckets.last?.total == .init(value: nil, isLowerBound: true))
        #expect(splitTrend.week.total == .init(value: 100, isLowerBound: true))

        // A gap-only provider (e.g., Codex settled fork with no measured tokens) stays off the
        // displayed provider list while qualifying combined day and range totals (#5458).
        let claudeOnly = Self.input(
            provider: .claude,
            daily: [Self.entry(daysAgo: 0, tokens: 100)],
            last30DaysTokens: 100)
        let crossProviderModel = SpendDashboardModel.build(
            inputs: [claudeOnly, gapAccount],
            now: Self.now,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let crossProviderTrend = try #require(crossProviderModel.overviewTrend)
        #expect(crossProviderTrend.providers == [.claude])
        #expect(crossProviderTrend.week.buckets.last?.counts == [.init(value: 100)])
        #expect(crossProviderTrend.week.buckets.last?.total == .init(value: 100, isLowerBound: true))
        #expect(crossProviderTrend.week.totals == [.init(value: 100)])
        #expect(crossProviderTrend.week.total == .init(value: 100, isLowerBound: true))

        // Compact lower-bound labels never round upward above the proven token count.
        let enUS = Locale(identifier: "en_US")
        let view = OverviewTokenTrendView(trend: trend, selectionState: OverviewTrendSelectionState())
        #expect(view.text(.init(value: 1999, isLowerBound: true)).hasPrefix("≥"))
        #expect(OverviewTokenTrendView.compactLowerBound(1999, locale: enUS) == "1.99K")
        #expect(OverviewTokenTrendView.compactLowerBound(9999, locale: enUS) == "9.99K")
        #expect(OverviewTokenTrendView.compactLowerBound(19999, locale: enUS) == "19.9K")
        #expect(OverviewTokenTrendView.compactLowerBound(999_999, locale: enUS) == "999K")
        #expect(OverviewTokenTrendView.compactLowerBound(1_999_999, locale: enUS) == "1.99M")
        #expect(OverviewTokenTrendView.compactLowerBound(999, locale: enUS) == "999")
    }

    @Test
    @MainActor
    func `chart range axis ticks and inspected date labels all use the reporting calendar`() throws {
        let march11 = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 12)))
        let march9 = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 3, day: 9)))
        let codex = Self.input(
            provider: .codex,
            daily: [Self.entry(daysAgo: 2, tokens: 120, now: march11)],
            last30DaysTokens: 120,
            now: march11)
        let model = SpendDashboardModel.build(
            inputs: [codex],
            now: march11,
            calendar: Self.utc,
            includeOverviewTrend: true)
        let trend = try #require(model.overviewTrend)

        let hebrewLocale = Locale(identifier: "en_US@calendar=hebrew")
        let state = OverviewTrendSelectionState()
        state.selection.select(.month)
        let view = OverviewTokenTrendView(trend: trend, selectionState: state)

        let rangeSubtitle = view.subtitle(for: state.selection, locale: hebrewLocale)
        let tickLabel = view.axisLabel(march9, period: .month, locale: hebrewLocale)
        state.selection.pinned = march9
        let detailSubtitle = view.subtitle(for: state.selection, locale: hebrewLocale)

        #expect(rangeSubtitle.contains("Mar 11"))
        #expect(tickLabel == "Mar 9")
        #expect(detailSubtitle.contains("Mar 9"))
        #expect(!rangeSubtitle.contains("Adar"))
        #expect(!tickLabel.contains("Adar"))
        #expect(!detailSubtitle.contains("Adar"))
    }
}
