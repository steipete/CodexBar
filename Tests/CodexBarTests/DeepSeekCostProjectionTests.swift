import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct DeepSeekCostProjectionTests {
    @Test
    func `each native feed keeps its billing calendar when the viewer differs`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-15T02:00:00Z"))
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let local = CostUsageBucketTimeZone.calendar(identifier: "America/Los_Angeles")
        let cases: [(DeepSeekUsagePeriod, String, Double, Double)] = [
            (.currentMonth, "2026-06-15", 4, 4),
            (.last30Days, "2026-06-14", 3, 103),
        ]
        for (period, day, todayCost, selectedCost) in cases {
            let summary = DeepSeekUsageSummary(
                todayTokens: 200,
                currentMonthTokens: 300,
                todayCost: todayCost,
                currentMonthCost: 100 + todayCost,
                requestCount: 1,
                currentMonthRequestCount: 2,
                topModel: nil,
                categoryBreakdown: [],
                daily: [
                    .init(date: "2026-06-08", totalTokens: 100, cost: 100, requestCount: 1),
                    .init(date: day, totalTokens: 200, cost: todayCost, requestCount: 1),
                ],
                currency: "USD",
                period: period,
                updatedAt: now)
            let viewer = period == .currentMonth ? local : utc
            let selected = summary.toCostUsageTokenSnapshot(calendar: local)
                .selecting(.rolling(days: 7), now: now, calendar: viewer)
            let days = UsageMenuCardView.Model.inlineCostHistoryDays(
                snapshot: selected,
                historyDays: selected.historyDays,
                calendar: viewer)
            #expect(selected.last30DaysCostUSD == selectedCost)
            #expect(days.last?.date == day)
            #expect(selected.summary(forLastDays: 1, calendar: viewer).totalCostUSD == todayCost)
            #expect(selected.currentDayEntry(calendar: viewer)?.date == day)
        }
    }

    @Test
    func `shorter rolling spend preserves signed daily adjustments`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T12:00:00Z"))
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let summary = DeepSeekUsageSummary(
            todayTokens: 0,
            currentMonthTokens: 100,
            todayCost: -3,
            currentMonthCost: 7,
            requestCount: 0,
            currentMonthRequestCount: 1,
            topModel: nil,
            categoryBreakdown: [],
            daily: [
                .init(date: "2026-02-01", totalTokens: 100, cost: 10, requestCount: 1),
                .init(date: "2026-02-02", totalTokens: 0, cost: -3, requestCount: 0),
            ],
            currency: "USD",
            period: .last30Days,
            updatedAt: now)
        let selected = summary.toCostUsageTokenSnapshot(calendar: calendar)
            .selecting(.rolling(days: 7), now: now, calendar: calendar)
        #expect(selected.daily.map(\.costUSD) == [10, -3])
        #expect(selected.last30DaysCostUSD == 7)
    }

    @Test
    func `reported Platform spend reaches the shared cost snapshot`() throws {
        let now = Date(timeIntervalSince1970: 1_794_398_400)
        let summary = DeepSeekUsageSummary(
            todayTokens: 1000,
            currentMonthTokens: 1000,
            todayCost: 0.797,
            currentMonthCost: 0.797,
            requestCount: 10,
            currentMonthRequestCount: 10,
            topModel: nil,
            categoryBreakdown: [],
            daily: [.init(date: "2026-11-11", totalTokens: 1000, cost: 0.797, requestCount: 10)],
            currency: "CNY",
            period: .last30Days,
            updatedAt: now)
        let usage = DeepSeekUsageSnapshot(
            isAvailable: true,
            currency: "CNY",
            totalBalance: 47.19,
            grantedBalance: 0,
            toppedUpBalance: 47.19,
            usageSummary: summary,
            updatedAt: now).toUsageSnapshot()

        #expect(DeepSeekProviderDescriptor.descriptor.tokenCost.supportsTokenCost)
        #expect(UsageStore.tokenCostRequiresProviderSnapshot(.deepseek))
        let cost = try #require(usage.costUsage)
        #expect(cost.currencyCode == "CNY")
        #expect(cost.daily.first?.costUSD == 0.797)
        #expect(cost.costProvenance == .vendorMetered)
    }

    @MainActor
    @Test
    func `profile transitions clear the snapshot and published spend`() {
        let store = self.makeStore()
        defer { store.stopSharedSpendDashboardPublication() }
        let now = Date(timeIntervalSince1970: 1_794_398_400)
        let cost = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 0.797,
            last30DaysTokens: nil,
            last30DaysCostUSD: 0.797,
            daily: [],
            updatedAt: now)
        let usage = UsageSnapshot(primary: nil, secondary: nil, costUsage: cost, updatedAt: now)
        #expect(usage.withoutDeepSeekDetailedUsage().costUsage == nil)
        store.snapshots[.deepseek] = usage
        store.publishProviderDerivedTokenSnapshot(from: usage, for: .deepseek)
        #expect(store.tokenSnapshot(for: .deepseek) != nil)
        store.beginDeepSeekProfileTransition()
        #expect(store.deepseekProfileTransitionSnapshot?.costUsage == nil)
        #expect(store.tokenSnapshot(for: .deepseek) == nil)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek) == nil)
    }

    @MainActor
    @Test
    func `missing Platform usage is unavailable rather than confirmed zero`() async {
        let store = self.makeStore()
        defer { store.stopSharedSpendDashboardPublication() }
        let now = Date(timeIntervalSince1970: 1_794_398_400)
        let cost = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 0.797,
            last30DaysTokens: nil,
            last30DaysCostUSD: 0.797,
            daily: [],
            updatedAt: now)
        store.publishProviderDerivedTokenSnapshot(
            from: UsageSnapshot(primary: nil, secondary: nil, costUsage: cost, updatedAt: now),
            for: .deepseek)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek)?.snapshot != nil)

        store.publishProviderDerivedTokenSnapshot(
            from: UsageSnapshot(primary: nil, secondary: nil, updatedAt: now),
            for: .deepseek)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek)?.snapshot == nil)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek)?.isUnavailable == true)

        store._test_providerFetchOutcomeOverride = { _ in
            ProviderFetchOutcome(result: .success(ProviderFetchResult(
                usage: UsageSnapshot(primary: nil, secondary: nil, updatedAt: now),
                credits: nil,
                dashboard: nil,
                sourceLabel: "fixture",
                strategyID: "fixture",
                strategyKind: .apiToken)), attempts: [])
        }
        await store.refreshProvider(.deepseek, allowDisabled: true)
        #expect(store.snapshots[.deepseek]?.updatedAt == now)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek)?.snapshot == nil)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek)?.isUnavailable == true)
    }

    @MainActor
    private func makeStore() -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "DeepSeekCostProjectionTests",
            userDefaults: InMemoryUserDefaults(),
            config: CodexBarConfig(providers: []))
        settings.statusChecksEnabled = false
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(homeDirectory: "/nonexistent/deepseek-projection", cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }
}
