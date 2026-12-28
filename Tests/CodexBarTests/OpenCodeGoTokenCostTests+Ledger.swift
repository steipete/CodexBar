import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension OpenCodeGoTokenCostTests {
    @Test
    @MainActor
    func `non-overlapping OpenCode Go Today scan and OpenRouter completed-day report keep both ledger days`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let jan06 = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 6, hour: 12)))
        let jan07 = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan06Day = utc.startOfDay(for: jan06)
        let jan07Day = utc.startOfDay(for: jan07)

        let openCodeGoToday = CostUsageTokenSnapshot(
            sessionTokens: 900,
            sessionCostUSD: 2.0,
            last30DaysTokens: 900,
            last30DaysCostUSD: 2.0,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-07",
                    inputTokens: 600,
                    outputTokens: 300,
                    totalTokens: 900,
                    requestCount: 1,
                    costUSD: 2.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 2.0, totalTokens: 900)]),
            ],
            updatedAt: jan07)
        let openRouterCompleted = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 400,
            last30DaysCostUSD: 3.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-06",
                    inputTokens: 250,
                    outputTokens: 150,
                    totalTokens: 400,
                    requestCount: 1,
                    costUSD: 3.0,
                    modelsUsed: ["openai/gpt-5"],
                    modelBreakdowns: [.init(modelName: "openai/gpt-5", costUSD: 3.0, totalTokens: 400)]),
            ],
            updatedAt: jan06)

        let model = SpendDashboardModel.build(
            inputs: [
                .init(id: "opencodego", provider: .opencodego, displayName: "OpenCode Go", snapshot: openCodeGoToday),
                .init(
                    id: "openrouter",
                    provider: .openrouter,
                    displayName: "OpenRouter",
                    snapshot: openRouterCompleted),
            ],
            requestedDays: 7,
            now: jan07,
            calendar: utc)
        let group = try #require(model.groups.first)
        #expect(group.coveredDayCount == 0)
        #expect(group.dailySummaries.map(\.day) == [jan06Day, jan07Day])
        let jan06Ledger = try #require(group.dailySummaries.first { $0.day == jan06Day })
        #expect(jan06Ledger.providers.first { $0.provider == .openrouter }?.totalCost == 3.0)
        #expect(jan06Ledger.providers.first { $0.provider == .opencodego }?.totalCost == nil)
        let jan07Ledger = try #require(group.dailySummaries.first { $0.day == jan07Day })
        #expect(jan07Ledger.providers.first { $0.provider == .opencodego }?.totalCost == 2.0)
        #expect(jan07Ledger.providers.first { $0.provider == .openrouter }?.totalCost == nil)

        let trendChart = SpendTrendChart(group: group, section: .daily, day: nil, sourceID: nil)
        #expect(!trendChart.costText(2.0, sourceID: "opencodego", bucketDate: jan07Day).hasPrefix("≥"))
        #expect(!trendChart.costText(3.0, sourceID: "openrouter", bucketDate: jan06Day).hasPrefix("≥"))

        // When the January 7 OpenCode Go scan is idle, the ledger still keeps January 7's verified
        // zero alongside OpenRouter's January 6 measured row.
        let idleOpenCodeGoToday = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [],
            updatedAt: jan07)
        let idleMixedModel = SpendDashboardModel.build(
            inputs: [
                .init(
                    id: "opencodego",
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    snapshot: idleOpenCodeGoToday),
                .init(
                    id: "openrouter",
                    provider: .openrouter,
                    displayName: "OpenRouter",
                    snapshot: openRouterCompleted),
            ],
            requestedDays: 7,
            now: jan07,
            calendar: utc)
        let idleMixedGroup = try #require(idleMixedModel.groups.first)
        #expect(idleMixedGroup.dailySummaries.map(\.day) == [jan06Day, jan07Day])
        let idleJan07 = try #require(idleMixedGroup.dailySummaries.first { $0.day == jan07Day })
        #expect(idleJan07.providers.first { $0.provider == .opencodego }?.totalCost == 0)
        #expect(idleJan07.providers.first { $0.provider == .opencodego }?.totalTokens == 0)
        #expect(idleJan07.providers.first { $0.provider == .openrouter }?.totalCost == nil)
    }

    @Test
    func `supplemental tokens survive beside a priced covered row without token counts`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan02Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 2)))
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))

        var snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 1.0,
            last30DaysTokens: 300,
            last30DaysCostUSD: 2.5,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 1,
                    costUSD: 1.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.5, totalTokens: 300)]),
                .init(
                    date: "2026-01-07",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 1,
                    costUSD: 1.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.0, totalTokens: nil)]),
            ],
            updatedAt: now)
        snapshot.hasSupplementalActivityOutsideCoverage = true
        let input = SpendDashboardModel.ProviderInput(
            id: "opencodego",
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: snapshot)

        let model = SpendDashboardModel.build(inputs: [input], requestedDays: 7, now: now, calendar: utc)
        let group = try #require(model.groups.first)
        let jan02Ledger = try #require(group.dailySummaries.first { $0.day == jan02Day })
        #expect(jan02Ledger.totalTokens == 300)
        #expect(jan02Ledger.hasPartialCounts)
        let jan07Ledger = try #require(group.dailySummaries.first { $0.day == jan07Day })
        #expect(jan07Ledger.totalTokens == nil)

        let series = SpendActivitySeries.make(from: model.tokenActivity, now: now, calendar: utc)
        let jan02Index = try #require(series.visibleIndices.first { series.date(at: $0) == jan02Day })
        let jan07Index = try #require(series.visibleIndices.first { series.date(at: $0) == jan07Day })
        #expect(series.daily[jan02Index] == 300)
        #expect(series.isLowerBoundDay(jan02Index))
        #expect(!series.isCovered[jan07Index])

        // Production mergeSnapshots with 100 OpenCodex tokens on Jan 7 beside the cost-only SQLite
        // row still preserves Jan 2's 300 supplemental tokens and leaves Jan 7 unknown.
        let baseCostOnly = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 1.0,
            last30DaysTokens: nil,
            last30DaysCostUSD: 1.0,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-07",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 1,
                    costUSD: 1.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.0, totalTokens: nil)]),
            ],
            updatedAt: now)
        let openCodexSupplement = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 0.5,
            last30DaysTokens: 400,
            last30DaysCostUSD: 2.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 1,
                    costUSD: 1.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.5, totalTokens: 300)]),
                .init(
                    date: "2026-01-07",
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 0.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 0.5, totalTokens: 100)]),
            ],
            updatedAt: now)
        let merged = OpenCodexUsageFanOut.mergeSnapshots(
            baseCostOnly,
            openCodexSupplement,
            now: now,
            historyDays: 7,
            calendar: utc)
        let mergedModel = SpendDashboardModel.build(
            inputs: [.init(id: "opencodego", provider: .opencodego, displayName: "OpenCode Go", snapshot: merged)],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let mergedGroup = try #require(mergedModel.groups.first)
        let mergedJan02 = try #require(mergedGroup.dailySummaries.first { $0.day == jan02Day })
        #expect(mergedJan02.totalTokens == 300)
        #expect(mergedJan02.hasPartialCounts)
        let mergedJan07 = try #require(mergedGroup.dailySummaries.first { $0.day == jan07Day })
        #expect(mergedJan07.totalTokens == nil)
        let mergedSeries = SpendActivitySeries.make(from: mergedModel.tokenActivity, now: now, calendar: utc)
        #expect(mergedSeries.daily[jan02Index] == 300)
        #expect(mergedSeries.isLowerBoundDay(jan02Index))
        #expect(!mergedSeries.isCovered[jan07Index])
    }

    @Test
    func `merged two-day scan preserves measured ledger day beside an incomplete-only OpenCodex day`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan06Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 6)))
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))
        let twoDayNative = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 300,
            last30DaysCostUSD: 1.5,
            historyDays: 2,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-06",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 1,
                    costUSD: 1.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.5, totalTokens: 300)]),
            ],
            updatedAt: now)
        let incompleteOpenCodex = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 2,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-07",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 0,
                    costUSD: nil,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [
                        .init(modelName: "glm-5", costUSD: nil, totalTokens: nil, incompleteRequestCount: 1),
                    ]),
            ],
            updatedAt: now)
        let incompleteMerged = OpenCodexUsageFanOut.mergeSnapshots(
            twoDayNative,
            incompleteOpenCodex,
            now: now,
            historyDays: 2,
            calendar: utc)
        #expect(incompleteMerged.last30DaysTokens == 300)
        let incompleteModel = SpendDashboardModel.build(
            inputs: [
                .init(
                    id: "opencodego",
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    snapshot: incompleteMerged),
            ],
            requestedDays: 2,
            now: now,
            calendar: utc)
        let incompleteGroup = try #require(incompleteModel.groups.first)
        let incompleteJan06 = try #require(incompleteGroup.dailySummaries.first { $0.day == jan06Day })
        let incompleteJan07 = try #require(incompleteGroup.dailySummaries.first { $0.day == jan07Day })
        #expect(incompleteJan06.totalTokens == 300)
        #expect(incompleteJan07.totalTokens == nil)
    }

    @Test
    func `merged two-day scan keeps measured covered day beside mixed-token day and supplemental day`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan02Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 2)))
        let jan06Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 6)))
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))

        let baseTwoDay = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 1.0,
            last30DaysTokens: nil,
            last30DaysCostUSD: 3.0,
            historyDays: 2,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-06",
                    inputTokens: 300,
                    outputTokens: 200,
                    totalTokens: 500,
                    requestCount: 1,
                    costUSD: 2.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 2.0, totalTokens: 500)]),
                .init(
                    date: "2026-01-07",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 1,
                    costUSD: 1.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.0, totalTokens: nil)]),
            ],
            updatedAt: now)
        let openCodexSupplement = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 0.5,
            last30DaysTokens: 400,
            last30DaysCostUSD: 2.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 1,
                    costUSD: 1.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 1.5, totalTokens: 300)]),
                .init(
                    date: "2026-01-07",
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 0.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 0.5, totalTokens: 100)]),
            ],
            updatedAt: now)
        let merged = OpenCodexUsageFanOut.mergeSnapshots(
            baseTwoDay,
            openCodexSupplement,
            now: now,
            historyDays: 7,
            calendar: utc)
        let model = SpendDashboardModel.build(
            inputs: [.init(id: "opencodego", provider: .opencodego, displayName: "OpenCode Go", snapshot: merged)],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let group = try #require(model.groups.first)
        let jan02 = try #require(group.dailySummaries.first { $0.day == jan02Day })
        let jan06 = try #require(group.dailySummaries.first { $0.day == jan06Day })
        let jan07 = try #require(group.dailySummaries.first { $0.day == jan07Day })
        #expect(jan02.totalTokens == 300)
        #expect(jan02.hasPartialCounts)
        #expect(jan06.totalTokens == 500)
        #expect(!jan06.hasPartialCounts)
        #expect(jan07.totalTokens == nil)

        let series = SpendActivitySeries.make(from: model.tokenActivity, now: now, calendar: utc)
        let jan02Index = try #require(series.visibleIndices.first { series.date(at: $0) == jan02Day })
        let jan06Index = try #require(series.visibleIndices.first { series.date(at: $0) == jan06Day })
        let jan07Index = try #require(series.visibleIndices.first { series.date(at: $0) == jan07Day })
        #expect(series.daily[jan02Index] == 300)
        #expect(series.isLowerBoundDay(jan02Index))
        #expect(series.daily[jan06Index] == 500)
        #expect(series.isCovered[jan06Index])
        #expect(try #require(model.tokenActivity.first { $0.day == jan07Day }).totalTokens == nil)
        #expect(!series.isCovered[jan07Index])
    }

    @Test
    @MainActor
    func `hourly spend chart uses focused day coverage instead of seven-day lower bound`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))
        let jan07Hour10 = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 10)))

        let idleOneDayNative = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [],
            updatedAt: now)
        let openCodexSameDay = CostUsageTokenSnapshot(
            sessionTokens: 500,
            sessionCostUSD: 2.0,
            last30DaysTokens: 500,
            last30DaysCostUSD: 2.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-07",
                    inputTokens: 300,
                    outputTokens: 200,
                    totalTokens: 500,
                    requestCount: 1,
                    costUSD: 2.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 2.0, totalTokens: 500)]),
            ],
            hourly: [
                .init(hour: jan07Hour10, totalTokens: 500, costUSD: 2.0),
            ],
            updatedAt: now)
        let merged = OpenCodexUsageFanOut.mergeSnapshots(
            idleOneDayNative,
            openCodexSameDay,
            now: now,
            historyDays: 7,
            calendar: utc)
        let model = SpendDashboardModel.build(
            inputs: [.init(id: "opencodego", provider: .opencodego, displayName: "OpenCode Go", snapshot: merged)],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let group = try #require(model.groups.first)
        let dailyChart = SpendTrendChart(group: group, section: .daily, day: nil, sourceID: nil)
        #expect(dailyChart.costText(2.0).hasPrefix("≥"))
        #expect(!dailyChart.costText(2.0, bucketDate: jan07Day).hasPrefix("≥"))

        let hourlyChart = SpendTrendChart(group: group, section: .hourly, day: jan07Day, sourceID: nil)
        let peak = try #require(hourlyChart.model.peak)
        #expect(peak.date == jan07Hour10)
        #expect(!hourlyChart.costText(hourlyChart.model.total).hasPrefix("≥"))
        #expect(!hourlyChart.costText(peak.total, bucketDate: peak.date).hasPrefix("≥"))
        #expect(!hourlyChart.costText(2.0, sourceID: "opencodego", bucketDate: jan07Hour10).hasPrefix("≥"))

        // An unpriced gap inside the focused day itself keeps the hourly labels qualified.
        let openCodexWithGap = CostUsageTokenSnapshot(
            sessionTokens: 500,
            sessionCostUSD: 2.0,
            last30DaysTokens: 500,
            last30DaysCostUSD: 2.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-07",
                    inputTokens: 300,
                    outputTokens: 200,
                    totalTokens: 500,
                    requestCount: 2,
                    costUSD: 2.0,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 2.0, totalTokens: 500)],
                    unpricedRequestCount: 1),
            ],
            hourly: [
                .init(hour: jan07Hour10, totalTokens: 500, costUSD: 2.0),
            ],
            updatedAt: now)
        let mergedWithGap = OpenCodexUsageFanOut.mergeSnapshots(
            idleOneDayNative,
            openCodexWithGap,
            now: now,
            historyDays: 7,
            calendar: utc)
        let gapModel = SpendDashboardModel.build(
            inputs: [
                .init(id: "opencodego", provider: .opencodego, displayName: "OpenCode Go", snapshot: mergedWithGap),
            ],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let gapGroup = try #require(gapModel.groups.first)
        let gapHourlyChart = SpendTrendChart(group: gapGroup, section: .hourly, day: jan07Day, sourceID: nil)
        #expect(gapHourlyChart.costText(gapHourlyChart.model.total).hasPrefix("≥"))
        #expect(gapHourlyChart.costText(2.0, bucketDate: jan07Hour10).hasPrefix("≥"))
        #expect(gapHourlyChart.costText(2.0, sourceID: "opencodego", bucketDate: jan07Hour10).hasPrefix("≥"))
    }
}
