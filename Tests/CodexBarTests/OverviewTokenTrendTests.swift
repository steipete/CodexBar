import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite
struct OverviewTokenTrendTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static let now = ISO8601DateFormatter().date(from: "2026-04-08T15:30:00Z")!

    private static func day(_ date: Date, calendar: Calendar = Self.utc) -> Date {
        calendar.startOfDay(for: date)
    }

    private static func dayKey(_ date: Date, calendar: Calendar = Self.utc) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
    }

    private static func input(
        id: String? = nil,
        provider: UsageProvider,
        daily: [(daysAgo: Int, tokens: Int?, incomplete: Int)],
        last30DaysTokens: Int? = nil,
        historyDays: Int = 30,
        historyScanIsPartial: Bool = false,
        currencyCode: String = "USD",
        sourceKind: SpendDashboardModel.SourceKind = .native,
        now: Date = Self.now,
        calendar: Calendar = Self.utc) -> SpendDashboardModel.ProviderInput
    {
        let entries = daily.map { item -> CostUsageDailyReport.Entry in
            let date = calendar.date(byAdding: .day, value: -item.daysAgo, to: now)!
            let breakdowns = item.incomplete > 0
                ? [CostUsageDailyReport.ModelBreakdown(
                    modelName: "test-model",
                    costUSD: item.tokens.map { Double($0) * 0.001 },
                    totalTokens: item.tokens,
                    incompleteRequestCount: item.incomplete)]
                : nil
            return CostUsageDailyReport.Entry(
                date: Self.dayKey(date, calendar: calendar),
                inputTokens: item.tokens,
                outputTokens: item.tokens == nil ? nil : 0,
                totalTokens: item.tokens,
                requestCount: item.tokens == nil ? 0 : 1,
                costUSD: item.tokens.map { Double($0) * 0.001 },
                modelsUsed: ["test-model"],
                modelBreakdowns: breakdowns)
        }
        let summed = entries.allSatisfy { $0.totalTokens != nil }
            ? entries.compactMap(\.totalTokens).reduce(0, +)
            : nil
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: last30DaysTokens ?? (historyScanIsPartial ? nil : summed),
            last30DaysCostUSD: nil,
            currencyCode: currencyCode,
            historyDays: historyDays,
            historyScanIsPartial: historyScanIsPartial,
            costProvenance: .listPriceEstimate,
            daily: entries,
            updatedAt: now)
        return SpendDashboardModel.ProviderInput(
            id: id ?? provider.rawValue,
            provider: provider,
            displayName: provider.rawValue.capitalized,
            snapshot: snapshot,
            sourceKind: sourceKind)
    }

    @Test
    func `returns nil when no token-bearing input has known data`() {
        #expect(OverviewTokenTrend(inputs: [], now: Self.now, calendar: Self.utc) == nil)

        let billingOnly = Self.input(
            provider: .xai,
            daily: [(daysAgo: 0, tokens: 500, incomplete: 0)])
        #expect(OverviewTokenTrend(inputs: [billingOnly], now: Self.now, calendar: Self.utc) == nil)
    }

    @Test
    func `builds 7D and 30D series in provider order matching SpendDashboardModel totals`() throws {
        let codex = Self.input(
            provider: .codex,
            daily: [
                (daysAgo: 0, tokens: 200, incomplete: 0),
                (daysAgo: 6, tokens: 300, incomplete: 0),
                (daysAgo: 10, tokens: 400, incomplete: 0),
            ])
        let claude = Self.input(
            provider: .claude,
            daily: [
                (daysAgo: 0, tokens: 100, incomplete: 0),
                (daysAgo: 29, tokens: 500, incomplete: 0),
            ],
            currencyCode: "EUR")

        let model = SpendDashboardModel.build(
            inputs: [codex, claude],
            requestedDays: 30,
            now: Self.now,
            calendar: Self.utc,
            overviewMissingProviders: [])
        let trend = try #require(model.overviewTrend)

        #expect(trend.providers == [.claude, .codex])
        #expect(trend.week.buckets.count == 7)
        #expect(trend.month.buckets.count == 30)
        #expect(trend.week.totals == [.init(value: 100), .init(value: 500)])
        #expect(trend.week.total == .init(value: 600))
        #expect(trend.month.totals == [.init(value: 600), .init(value: 900)])
        #expect(trend.month.total == .init(value: 1500))

        let dashboardTotal = model.groups.compactMap(\.totalTokens).reduce(0, +)
        #expect(trend.month.total.value == dashboardTotal)
    }

    @Test
    func `aggregates multi-account providers and openCodex enrichments while excluding billing-only feeds`() throws {
        let primary = Self.input(
            id: "codex:primary",
            provider: .codex,
            daily: [(daysAgo: 0, tokens: 120, incomplete: 0)])
        let secondary = Self.input(
            id: "codex:work",
            provider: .codex,
            daily: [(daysAgo: 0, tokens: 80, incomplete: 0)])
        let openCodex = Self.input(
            id: SpendDashboardModel.openCodexSourceID,
            provider: .codex,
            daily: [(daysAgo: 0, tokens: 50, incomplete: 0)],
            sourceKind: .openCodex)
        let bedrock = Self.input(
            provider: .bedrock,
            daily: [(daysAgo: 0, tokens: 999, incomplete: 0)])

        let trend = try #require(OverviewTokenTrend(
            inputs: [primary, secondary, openCodex, bedrock],
            missingProviders: [.xai],
            now: Self.now,
            calendar: Self.utc))

        #expect(trend.providers == [.codex])
        #expect(trend.week.total == .init(value: 250))
    }

    @Test
    func `marks missing providers and partial scans accurately and avoids fabricating zero`() throws {
        let codex = Self.input(
            provider: .codex,
            daily: [(daysAgo: 0, tokens: 200, incomplete: 0)])

        let trend = try #require(OverviewTokenTrend(
            inputs: [codex],
            missingProviders: [.claude],
            now: Self.now,
            calendar: Self.utc))

        #expect(trend.providers == [.claude, .codex])
        #expect(trend.week.totals[0] == .missing)
        #expect(trend.week.totals[1] == .init(value: 200, isPartial: false))
        #expect(trend.week.total == .init(value: 200, isPartial: true))

        // On an idle day (yesterday), Codex has 0 while Claude is missing -> total must be unknown, not 0.
        let yesterday = try #require(trend.week.buckets.dropLast().last)
        #expect(yesterday.counts[0] == .missing)
        #expect(yesterday.counts[1] == .init(value: 0, isPartial: false))
        #expect(yesterday.total == .missing)

        // Incomplete requests on a day mark that day and total as partial.
        let partialCodex = Self.input(
            provider: .codex,
            daily: [
                (daysAgo: 0, tokens: 100, incomplete: 2),
                (daysAgo: 1, tokens: nil, incomplete: 1),
            ],
            last30DaysTokens: 100)
        let partialTrend = try #require(OverviewTokenTrend(
            inputs: [partialCodex],
            now: Self.now,
            calendar: Self.utc))
        #expect(partialTrend.week.buckets.last?.total == .init(value: 100, isPartial: true))
        #expect(partialTrend.week.buckets.dropLast().last?.total == .missing)
        #expect(partialTrend.week.total == .init(value: 100, isPartial: true))
    }

    @Test
    func `matches SpendDashboardModel UTC day mapping for Mistral and OpenRouter`() throws {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-04-08T15:30:00Z"))

        let mistral = Self.input(
            provider: .mistral,
            daily: [(daysAgo: 0, tokens: 350, incomplete: 0)],
            now: now,
            calendar: Self.utc)

        let model = SpendDashboardModel.build(
            inputs: [mistral],
            requestedDays: 30,
            now: now,
            calendar: newYork,
            overviewMissingProviders: [])
        let trend = try #require(model.overviewTrend)
        let summary = SpendDashboardModel.inputSummary(
            input: mistral,
            costMultiplier: 1,
            bounds: CostReportingPeriod.rolling(days: 30).bounds(now: now, calendar: newYork),
            calendar: newYork)

        let expectedDay = try #require(summary.entries.first?.day)
        let bucket = try #require(trend.week.buckets.first { $0.date == expectedDay })
        #expect(bucket.total.value == 350)
        #expect(trend.month.total.value == summary.totalTokens)
    }

    @Test
    func `selection defaults to 7D and reconciles pins when dates roll out`() throws {
        let codex = Self.input(
            provider: .codex,
            daily: [(daysAgo: 0, tokens: 100, incomplete: 0)])
        let trend = try #require(OverviewTokenTrend(
            inputs: [codex],
            now: Self.now,
            calendar: Self.utc))

        var selection = OverviewTrendSelection()
        #expect(selection.period == .week)
        let today = try #require(trend.week.buckets.last?.date)
        selection.toggle(today)
        #expect(selection.pinned == today)
        #expect(selection.selectedDate == today)

        selection.hovered = trend.week.buckets.first?.date
        #expect(selection.selectedDate == trend.week.buckets.first?.date)

        selection.select(.month)
        #expect(selection.period == .month)
        #expect(selection.pinned == nil)
        #expect(selection.hovered == nil)

        let expired = try #require(Self.utc.date(byAdding: .day, value: -40, to: today))
        selection.pinned = expired
        selection.hovered = expired
        selection.reconcile(with: trend.month)
        #expect(selection.pinned == nil)
        #expect(selection.hovered == nil)
    }

    @Test
    @MainActor
    func `view formats subtitle and tooltip and renders cleanly with idle providers`() throws {
        let codex = Self.input(
            provider: .codex,
            daily: [(daysAgo: 0, tokens: 400, incomplete: 0)])
        let claude = Self.input(
            provider: .claude,
            daily: [],
            last30DaysTokens: 0)
        let trend = try #require(OverviewTokenTrend(
            inputs: [codex, claude],
            missingProviders: [.openrouter],
            now: Self.now,
            calendar: Self.utc))
        let state = OverviewTrendSelectionState()
        let view = OverviewTokenTrendView(trend: trend, selectionState: state)

        #expect(view.subtitle(for: state.selection).contains(L("codex_workspaces_partial_data")))
        let help = view.coverageHelp(for: state.selection)
        #expect(help.contains("OpenRouter"))
        #expect(help.contains(L("Unavailable")))

        let host = NSHostingView(rootView: view.frame(width: 310))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        #expect(host.fittingSize.height > 0)
        #expect(host.fittingSize.height < 220)
    }

    @Test
    @MainActor
    func `explains OpenRouter completed-UTC-day gap without refresh guidance`() throws {
        let yesterday = try #require(Self.utc.date(byAdding: .day, value: -1, to: Self.now))
        let openRouter = Self.input(
            provider: .openrouter,
            daily: [(daysAgo: 0, tokens: 400, incomplete: 0)],
            last30DaysTokens: 400,
            historyDays: 30,
            now: yesterday,
            calendar: Self.utc)

        let trend = try #require(OverviewTokenTrend(
            inputs: [openRouter],
            now: Self.now,
            calendar: Self.utc))
        let today = try #require(trend.week.buckets.last)
        #expect(today.total == .completedUTCDayPending)
        #expect(trend.week.total == .init(value: 400, isPartial: true, isCompletedUTCDayOnly: true))

        let state = OverviewTrendSelectionState()
        state.selection.hovered = today.date
        let view = OverviewTokenTrendView(trend: trend, selectionState: state)
        let help = view.coverageHelp(for: state.selection)
        #expect(help.contains("OpenRouter"))
        #expect(help.contains(L("overview_trend_completed_utc_days")))
        #expect(!help.contains(L("Turn on cost tracking or refresh after using a supported provider.")))

        // Under Los Angeles reporting at Jan 2 20:00 UTC, a fresh OpenRouter response through Jan 1
        // UTC leaves both Jan 1 LA and Jan 2 LA pending completed UTC days without refresh guidance.
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let jan02LateUTC = try #require(ISO8601DateFormatter().date(from: "2026-01-02T20:00:00Z"))
        let jan01NoonUTC = try #require(ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z"))
        let laOpenRouter = Self.input(
            provider: .openrouter,
            daily: [(daysAgo: 0, tokens: 400, incomplete: 0)],
            last30DaysTokens: 400,
            historyDays: 30,
            now: jan01NoonUTC,
            calendar: Self.utc)
        let laTrend = try #require(OverviewTokenTrend(
            inputs: [laOpenRouter],
            now: jan02LateUTC,
            calendar: losAngeles))
        let laJan02 = try #require(laTrend.week.buckets.last)
        let laJan01 = try #require(laTrend.week.buckets.dropLast().last)
        #expect(laJan01.total == .completedUTCDayPending)
        #expect(laJan02.total == .completedUTCDayPending)
        let laState = OverviewTrendSelectionState()
        laState.selection.hovered = laJan02.date
        let laHelp = OverviewTokenTrendView(trend: laTrend, selectionState: laState)
            .coverageHelp(for: laState.selection)
        #expect(laHelp.contains(L("overview_trend_completed_utc_days")))
        #expect(!laHelp.contains(L("Turn on cost tracking or refresh after using a supported provider.")))
    }

    @Test
    func `keeps unscanned OpenCode Go rowless days unknown instead of fabricating zeroes`() throws {
        let openCodeGo = Self.input(
            provider: .opencodego,
            daily: [(daysAgo: 0, tokens: 300, incomplete: 0)],
            historyDays: 30)

        let trend = try #require(OverviewTokenTrend(
            inputs: [openCodeGo],
            now: Self.now,
            calendar: Self.utc))
        #expect(trend.month.buckets.last?.total == .init(value: 300, isPartial: false))
        #expect(trend.month.buckets.dropLast().allSatisfy { $0.total == .missing })
        #expect(trend.month.total == .init(value: 300, isPartial: true))
        #expect(trend.week.total == .init(value: 300, isPartial: true))

        let emptyOpenCodeGo = Self.input(
            provider: .opencodego,
            daily: [],
            last30DaysTokens: 0,
            historyDays: 30)
        #expect(OverviewTokenTrend(inputs: [emptyOpenCodeGo], now: Self.now, calendar: Self.utc) == nil)

        // A UTC device OpenCode Go scan (without bucketCalendar stamped) keeps its recorded days
        // under Los Angeles reporting both before and after Los Angeles midnight.
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let jan02UTC = try #require(ISO8601DateFormatter().date(from: "2026-01-02T01:00:00Z"))
        let afterLAMidnight = try #require(ISO8601DateFormatter().date(from: "2026-01-02T08:05:00Z"))
        let crossZoneGo = Self.input(
            provider: .opencodego,
            daily: [
                (daysAgo: 1, tokens: 300, incomplete: 0),
                (daysAgo: 0, tokens: 200, incomplete: 0),
            ],
            last30DaysTokens: 500,
            historyDays: 30,
            now: jan02UTC,
            calendar: Self.utc)
        #expect(crossZoneGo.snapshot.bucketCalendar == nil)

        let beforeMidnightTrend = try #require(OverviewTokenTrend(
            inputs: [crossZoneGo],
            now: jan02UTC,
            calendar: losAngeles,
            deviceCalendar: Self.utc))
        #expect(beforeMidnightTrend.week.buckets.last?.total == .init(value: 300, isPartial: false))
        #expect(beforeMidnightTrend.week.total == .init(value: 300, isPartial: true))

        let afterMidnightTrend = try #require(OverviewTokenTrend(
            inputs: [crossZoneGo],
            now: afterLAMidnight,
            calendar: losAngeles,
            deviceCalendar: Self.utc))
        #expect(afterMidnightTrend.week.buckets.last?.total == .init(value: 200, isPartial: false))
        #expect(afterMidnightTrend.week.total == .init(value: 500, isPartial: true))

        // Standalone OpenCodex routed to OpenCode Go uses the reporting calendar (UTC), not the
        // device calendar (Los Angeles), so Jan 2 01:00 UTC keeps its 100-token row.
        let openCodexGo = Self.input(
            id: "opencodego:opencodex",
            provider: .opencodego,
            daily: [(daysAgo: 0, tokens: 100, incomplete: 0)],
            last30DaysTokens: 100,
            historyDays: 30,
            sourceKind: .openCodex,
            now: jan02UTC,
            calendar: Self.utc)
        let routedTrend = try #require(OverviewTokenTrend(
            inputs: [openCodexGo],
            now: jan02UTC,
            calendar: Self.utc,
            deviceCalendar: losAngeles))
        #expect(routedTrend.week.buckets.last?.total == .init(value: 100, isPartial: false))
        #expect(routedTrend.week.total == .init(value: 100, isPartial: false))

        // Merged native OpenCode Go + OpenCodex (.native sourceKind) with UTC reporting on a Los
        // Angeles device reconciles in UTC and preserves all 400 tokens.
        let mergedNativeGo = Self.input(
            id: "opencodego",
            provider: .opencodego,
            daily: [
                (daysAgo: 1, tokens: 300, incomplete: 0),
                (daysAgo: 0, tokens: 100, incomplete: 0),
            ],
            last30DaysTokens: 400,
            historyDays: 30,
            sourceKind: .native,
            now: jan02UTC,
            calendar: Self.utc)
        let mergedTrend = try #require(OverviewTokenTrend(
            inputs: [mergedNativeGo],
            now: jan02UTC,
            calendar: Self.utc,
            deviceCalendar: losAngeles))
        #expect(mergedTrend.week.total == .init(value: 400, isPartial: true))
    }

    @Test
    func `reconciles OpenAI, DeepSeek, and Grok token history in their producer calendar before plotting`() throws {
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-01-02T01:00:00Z"))

        let openAI = Self.input(
            provider: .openai,
            daily: [
                (daysAgo: 1, tokens: 300, incomplete: 0),
                (daysAgo: 0, tokens: 200, incomplete: 0),
            ],
            last30DaysTokens: 500,
            now: now,
            calendar: Self.utc)

        var deepSeekSnapshot = Self.input(
            provider: .deepseek,
            daily: [
                (daysAgo: 1, tokens: 120, incomplete: 0),
                (daysAgo: 0, tokens: 80, incomplete: 0),
            ],
            last30DaysTokens: 200,
            now: now,
            calendar: Self.utc).snapshot
        deepSeekSnapshot.bucketCalendar = Self.utc
        let deepSeek = SpendDashboardModel.ProviderInput(
            id: "deepseek",
            provider: .deepseek,
            displayName: "DeepSeek",
            snapshot: deepSeekSnapshot)

        var grokSnapshot = Self.input(
            provider: .grok,
            daily: [
                (daysAgo: 1, tokens: 400, incomplete: 0),
                (daysAgo: 0, tokens: 100, incomplete: 0),
            ],
            last30DaysTokens: 500,
            now: now,
            calendar: tokyo).snapshot
        grokSnapshot.bucketCalendar = tokyo
        let grok = SpendDashboardModel.ProviderInput(
            id: "grok",
            provider: .grok,
            displayName: "Grok",
            snapshot: grokSnapshot)

        let trend = try #require(OverviewTokenTrend(
            inputs: [openAI, deepSeek, grok],
            now: now,
            calendar: losAngeles))
        let jan01 = try #require(trend.week.buckets.last)
        #expect(Self.dayKey(jan01.date, calendar: losAngeles) == "2026-01-01")
        #expect(jan01.total == .init(value: 820, isPartial: false))
        #expect(trend.week.total == .init(value: 820, isPartial: false))
    }

    @Test
    func `preserves quiet-day zeroes from a settled Codex fork scan as a lower bound`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-07-16T12:00:00Z"))
        let missingParent = CostUsageDailyReport.Entry(
            date: "2026-06-06",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: nil,
            costUSD: nil,
            modelsUsed: nil,
            modelBreakdowns: nil,
            unmeteredRequestCount: 1)
        var snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 90,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            costProvenance: .listPriceEstimate,
            daily: [missingParent],
            updatedAt: now)
        snapshot.hasSettledMissingParentGap = true
        let codex = SpendDashboardModel.ProviderInput(
            id: "codex",
            provider: .codex,
            displayName: "Codex",
            snapshot: snapshot)

        let trend = try #require(OverviewTokenTrend(inputs: [codex], now: now, calendar: Self.utc))
        #expect(trend.week.total == .init(value: 0, isPartial: true))
        #expect(trend.week.buckets.allSatisfy { $0.total == .init(value: 0, isPartial: true) })
        #expect(trend.month.total == .init(value: 0, isPartial: true))

        // When the 30D window itself includes the June 6 fork (June 16), June 6 stays unknown while
        // the covered quiet days still produce a 7D ~0 lower bound.
        let june16 = try #require(ISO8601DateFormatter().date(from: "2026-06-16T12:00:00Z"))
        var inWindowSnapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 90,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            costProvenance: .listPriceEstimate,
            daily: [missingParent],
            updatedAt: june16)
        inWindowSnapshot.hasSettledMissingParentGap = true
        let inWindowCodex = SpendDashboardModel.ProviderInput(
            id: "codex",
            provider: .codex,
            displayName: "Codex",
            snapshot: inWindowSnapshot)

        let inWindowTrend = try #require(OverviewTokenTrend(
            inputs: [inWindowCodex],
            now: june16,
            calendar: Self.utc))
        #expect(inWindowTrend.week.total == .init(value: 0, isPartial: true))
        #expect(inWindowTrend.week.buckets.allSatisfy { $0.total == .init(value: 0, isPartial: true) })
        let forkDay = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 6, day: 6)))
        #expect(inWindowTrend.month.buckets.first { $0.date == forkDay }?.total == .missing)
        #expect(inWindowTrend.month.total == .missing)
    }

    @Test
    func `validates 7D independently of older out-of-coverage or unknown 30D rows`() throws {
        let july16 = try #require(ISO8601DateFormatter().date(from: "2026-07-16T12:00:00Z"))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-07-01",
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
                .init(
                    date: "2026-07-16",
                    inputTokens: 20,
                    outputTokens: 10,
                    totalTokens: 30,
                    requestCount: 1,
                    costUSD: 0.3,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: july16)
        let claude = SpendDashboardModel.ProviderInput(
            id: "claude",
            provider: .claude,
            displayName: "Claude",
            snapshot: snapshot)

        let trend = try #require(OverviewTokenTrend(inputs: [claude], now: july16, calendar: Self.utc))
        #expect(trend.week.buckets.last?.total == .init(value: 30, isPartial: false))
        #expect(trend.week.total == .init(value: 30, isPartial: true))
        #expect(trend.month.total == .missing)

        // Unknown token count on an older covered day (10 days ago, no aggregate) also keeps 7D intact.
        let olderUnknown = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 30,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-07-06",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
                .init(
                    date: "2026-07-16",
                    inputTokens: 20,
                    outputTokens: 10,
                    totalTokens: 30,
                    requestCount: 1,
                    costUSD: 0.3,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: july16)
        let unknownTrend = try #require(OverviewTokenTrend(
            inputs: [.init(id: "claude", provider: .claude, displayName: "Claude", snapshot: olderUnknown)],
            now: july16,
            calendar: Self.utc))
        #expect(unknownTrend.week.buckets.last?.total == .init(value: 30, isPartial: false))
        #expect(unknownTrend.week.total == .init(value: 30, isPartial: true))
        #expect(unknownTrend.month.total == .init(value: 30, isPartial: true))
    }

    @Test
    func `cross-calendar UTC rows outside the visible reporting range do not drop valid 7D bars`() throws {
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let july16NoonUTC = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 7, day: 16, hour: 12)))
        let july15LA = try #require(losAngeles.date(from: DateComponents(year: 2026, month: 7, day: 15)))

        // Mistral declares 1 day of coverage (2026-07-16 UTC -> 2026-07-15 PDT) and also carries
        // an older nonzero 2026-07-09 UTC row (2026-07-08 PDT, outside the July 10–16 7D range).
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-07-09",
                    inputTokens: 10,
                    outputTokens: 10,
                    totalTokens: 20,
                    requestCount: 1,
                    costUSD: 0.2,
                    modelsUsed: ["mistral-small"],
                    modelBreakdowns: nil),
                .init(
                    date: "2026-07-16",
                    inputTokens: 20,
                    outputTokens: 10,
                    totalTokens: 30,
                    requestCount: 1,
                    costUSD: 0.3,
                    modelsUsed: ["mistral-small"],
                    modelBreakdowns: nil),
            ],
            updatedAt: july16NoonUTC)
        let mistral = SpendDashboardModel.ProviderInput(
            id: "mistral",
            provider: .mistral,
            displayName: "Mistral",
            snapshot: snapshot)

        let trend = try #require(OverviewTokenTrend(inputs: [mistral], now: july16NoonUTC, calendar: losAngeles))
        let july15Bucket = try #require(trend.week.buckets.first { $0.date == july15LA })
        #expect(july15Bucket.total == .init(value: 30, isPartial: false))
        #expect(trend.week.total == .init(value: 30, isPartial: true))
        #expect(trend.month.total == .missing)

        // A supplied full-source aggregate that contradicts the snapshot still fails reconciliation.
        let mismatched = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 999,
            last30DaysCostUSD: nil,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: snapshot.daily,
            updatedAt: july16NoonUTC)
        let mismatchedInput = SpendDashboardModel.ProviderInput(
            id: "mistral",
            provider: .mistral,
            displayName: "Mistral",
            snapshot: mismatched)
        #expect(OverviewTokenTrend(inputs: [mismatchedInput], now: july16NoonUTC, calendar: losAngeles) == nil)
    }

    @Test
    func `measured day stays visible beside a cost-only day with missing token counts`() throws {
        let july16 = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 7, day: 16, hour: 12)))
        let july15 = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 7, day: 15)))
        let july16Day = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 7, day: 16)))

        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 1.0,
            last30DaysTokens: nil,
            last30DaysCostUSD: 3.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-07-15",
                    inputTokens: 300,
                    outputTokens: 200,
                    totalTokens: 500,
                    requestCount: 1,
                    costUSD: 2.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: nil),
                .init(
                    date: "2026-07-16",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 1,
                    costUSD: 1.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: nil),
            ],
            updatedAt: july16)
        let input = SpendDashboardModel.ProviderInput(
            id: "opencodego",
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: snapshot)

        let trend = try #require(OverviewTokenTrend(inputs: [input], now: july16, calendar: Self.utc))
        #expect(trend.week.buckets.first { $0.date == july15 }?.total == .init(value: 500, isPartial: false))
        #expect(trend.week.buckets.first { $0.date == july16Day }?.total == .missing)
        #expect(trend.week.total == .init(value: 500, isPartial: true))

        // Contradictory supplied aggregate still rejects the source.
        let contradicted = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 1.0,
            last30DaysTokens: 999,
            last30DaysCostUSD: 3.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: snapshot.daily,
            updatedAt: july16)
        #expect(OverviewTokenTrend(
            inputs: [.init(
                id: "opencodego",
                provider: .opencodego,
                displayName: "OpenCode Go",
                snapshot: contradicted)],
            now: july16,
            calendar: Self.utc) == nil)
    }

    @Test
    @MainActor
    func `Azores fall-back marks covered chart date partial when pending UTC day shares it`() throws {
        var azores = Calendar(identifier: .gregorian)
        azores.timeZone = try #require(TimeZone(identifier: "Atlantic/Azores"))
        let now = try #require(Self.utc.date(from: DateComponents(year: 2025, month: 10, day: 27, hour: 0, minute: 30)))
        let oct26UTC = try #require(Self.utc.date(from: DateComponents(year: 2025, month: 10, day: 26, hour: 12)))
        let oct26Azores = try #require(azores.date(from: DateComponents(year: 2025, month: 10, day: 26)))

        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 100,
            last30DaysCostUSD: 0.5,
            historyDays: 30,
            costProvenance: .vendorMetered,
            daily: [
                .init(
                    date: "2025-10-26",
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 0.5,
                    modelsUsed: ["openai/gpt-5"],
                    modelBreakdowns: nil),
            ],
            updatedAt: oct26UTC)
        let openRouter = SpendDashboardModel.ProviderInput(
            id: "openrouter",
            provider: .openrouter,
            displayName: "OpenRouter",
            snapshot: snapshot)

        let trend = try #require(OverviewTokenTrend(inputs: [openRouter], now: now, calendar: azores))
        let oct26Bucket = try #require(trend.week.buckets.first { $0.date == oct26Azores })
        #expect(oct26Bucket.total == .init(value: 100, isPartial: true, isCompletedUTCDayOnly: true))
        let state = OverviewTrendSelectionState()
        state.selection.pinned = oct26Azores
        let help = OverviewTokenTrendView(trend: trend, selectionState: state).coverageHelp(for: state.selection)
        #expect(help.contains("OpenRouter"))
        #expect(help.contains(L("overview_trend_completed_utc_days")))
        #expect(!help.contains(L("Turn on cost tracking or refresh after using a supported provider.")))
    }
}

extension OverviewTokenTrendTests {
    @Test
    func `OpenCode Go verified 30-day scan marks covered idle days exact and qualifies partial scans`() throws {
        let now = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 15)))
        let jan1 = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let jan2 = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 1, day: 2)))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            historyDays: 30,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-01",
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let input = SpendDashboardModel.ProviderInput(
            id: "opencodego",
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: snapshot)

        let fullScan = OpenCodeGoUsageSnapshot.LocalDailyScan(
            startDay: "2025-12-04",
            endDay: "2026-01-02",
            timeZoneIdentifier: "UTC",
            scannedAt: now)
        let exactTrend = try #require(OverviewTokenTrend(
            inputs: [input],
            verifiedScanWindows: [.opencodego: fullScan],
            now: now,
            calendar: Self.utc))
        #expect(exactTrend.week.total == .init(value: 100, isPartial: false))
        #expect(exactTrend.month.total == .init(value: 100, isPartial: false))
        #expect(exactTrend.week.buckets.first { $0.date == jan1 }?.total == .init(value: 100, isPartial: false))
        #expect(exactTrend.week.buckets.first { $0.date == jan2 }?.total == .init(value: 0, isPartial: false))

        // A narrower 2-day scan still leaves earlier days in 7D/30D partial.
        let narrowScan = OpenCodeGoUsageSnapshot.LocalDailyScan(
            startDay: "2026-01-01",
            endDay: "2026-01-02",
            timeZoneIdentifier: "UTC",
            scannedAt: now)
        let narrowTrend = try #require(OverviewTokenTrend(
            inputs: [input],
            verifiedScanWindows: [.opencodego: narrowScan],
            now: now,
            calendar: Self.utc))
        #expect(narrowTrend.week.buckets.first { $0.date == jan1 }?.total == .init(value: 100, isPartial: false))
        #expect(narrowTrend.week.buckets.first { $0.date == jan2 }?.total == .init(value: 0, isPartial: false))
        #expect(narrowTrend.week.total == .init(value: 100, isPartial: true))
        #expect(narrowTrend.month.total == .init(value: 100, isPartial: true))
    }

    @Test
    func `OpenCode Go UTC scan qualifies Los Angeles day whose final hours fell after the scan`() throws {
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let scannedAt = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 3)))
        let afterMidnightLA = try #require(
            losAngeles.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 30)))
        let dec31LA = try #require(losAngeles.date(from: DateComponents(year: 2025, month: 12, day: 31)))
        let jan1LA = try #require(losAngeles.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let jan2LA = try #require(losAngeles.date(from: DateComponents(year: 2026, month: 1, day: 2)))

        let utcScan = OpenCodeGoUsageSnapshot.LocalDailyScan(
            startDay: "2025-12-04",
            endDay: "2026-01-02",
            timeZoneIdentifier: "UTC",
            scannedAt: scannedAt)

        // Empty UTC-device scan taken Jan 2 03:00 UTC viewed after midnight in LA: Jan 1 LA ended at
        // Jan 2 08:00 UTC (five hours after the scan), so Jan 1 LA and Jan 2 LA remain partial while
        // Dec 31 LA is fully covered.
        let codex = SpendDashboardModel.ProviderInput(
            id: "codex",
            provider: .codex,
            displayName: "Codex",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 0,
                sessionCostUSD: 0,
                last30DaysTokens: 100,
                last30DaysCostUSD: 1,
                historyDays: 30,
                costProvenance: .listPriceEstimate,
                daily: [
                    .init(
                        date: "2026-01-01",
                        inputTokens: 60,
                        outputTokens: 40,
                        totalTokens: 100,
                        requestCount: 1,
                        costUSD: 1,
                        modelsUsed: ["test-model"],
                        modelBreakdowns: nil),
                ],
                updatedAt: afterMidnightLA))
        let emptyTrend = try #require(OverviewTokenTrend(
            inputs: [codex],
            verifiedScanWindows: [.opencodego: utcScan],
            now: afterMidnightLA,
            calendar: losAngeles))
        #expect(emptyTrend.providers == [.codex, .opencodego])
        #expect(emptyTrend.week.buckets.first { $0.date == dec31LA }?.total == .init(value: 0, isPartial: false))
        #expect(emptyTrend.week.buckets.first { $0.date == jan1LA }?.total == .init(value: 100, isPartial: true))
        #expect(emptyTrend.week.buckets.first { $0.date == jan2LA }?.total == .missing)
        #expect(emptyTrend.week.total == .init(value: 100, isPartial: true))

        // Non-empty UTC-device scan with one 100-token day (`2026-01-01`): exact 7D at scan time
        // (`Jan 1 19:00 PST`), but partial after LA midnight once Jan 1 LA's final five hours fall
        // outside the scan.
        let openCodeGo = SpendDashboardModel.ProviderInput(
            id: "opencodego",
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 0,
                sessionCostUSD: 0,
                last30DaysTokens: 100,
                last30DaysCostUSD: 1,
                historyDays: 30,
                costProvenance: .listPriceEstimate,
                daily: [
                    .init(
                        date: "2026-01-01",
                        inputTokens: 60,
                        outputTokens: 40,
                        totalTokens: 100,
                        requestCount: 1,
                        costUSD: 1,
                        modelsUsed: ["glm-5"],
                        modelBreakdowns: nil),
                ],
                updatedAt: scannedAt))
        let atScanTrend = try #require(OverviewTokenTrend(
            inputs: [openCodeGo],
            verifiedScanWindows: [.opencodego: utcScan],
            now: scannedAt,
            calendar: losAngeles))
        #expect(atScanTrend.week.buckets.first { $0.date == jan1LA }?.total == .init(value: 100, isPartial: false))
        #expect(atScanTrend.week.total == .init(value: 100, isPartial: false))
        #expect(atScanTrend.month.total == .init(value: 100, isPartial: true))

        let postMidnightTrend = try #require(OverviewTokenTrend(
            inputs: [openCodeGo],
            verifiedScanWindows: [.opencodego: utcScan],
            now: afterMidnightLA,
            calendar: losAngeles))
        #expect(postMidnightTrend.week.buckets.first { $0.date == dec31LA }?.total == .init(value: 0, isPartial: false))
        #expect(postMidnightTrend.week.buckets.first { $0.date == jan1LA }?.total == .init(value: 100, isPartial: true))
        #expect(postMidnightTrend.week.buckets.first { $0.date == jan2LA }?.total == .missing)
        #expect(postMidnightTrend.week.total == .init(value: 100, isPartial: true))
    }
}
