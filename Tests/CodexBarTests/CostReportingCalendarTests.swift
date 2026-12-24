import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct CostReportingCalendarTests {
    @Test
    func `xAI Today and rolling selections use UTC billing days`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T02:00:00Z"))
        let store = self.store()
        let chart = try ProviderDetailSection.Chart(
            kind: .bars, title: "Daily spend", unit: "USD", points: [
                .init(label: "2026-01-26", value: 100),
                .init(label: "2026-02-01", value: 3),
                .init(label: "2026-02-02", value: 4),
            ])
        let source = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [.init(title: "Billing summary", rows: [], chart: chart)],
            updatedAt: now)
        for (days, expected) in [(1, 4.0), (7, 7.0)] {
            store.settings.costReportingPeriod = .rolling(days: days)
            let selected = try #require(store.tokenSnapshot(
                fromProviderSnapshot: source, provider: .xai, now: now))
            #expect(selected.sessionCostUSD == 4)
            #expect(selected.last30DaysCostUSD == expected)
            #expect(selected.daily.last?.date == "2026-02-02")
            let points = UsageMenuCardView.Model.inlineCostHistoryDays(
                snapshot: selected,
                historyDays: selected.historyDays,
                calendar: ProviderDescriptorRegistry.descriptor(for: .xai).tokenCost.chartCalendar
                    ?? store.settings.costUsageBucketCalendar)
            #expect(points.last?.date == "2026-02-02")
            #expect(points.last?.costUSD == 4)
        }
    }

    @Test
    func `OpenRouter selected rows and chart share the window end without refreshing source time`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T02:00:00Z"))
        let observed = try #require(ISO8601DateFormatter().date(from: "2026-02-01T12:00:00Z"))
        let store = self.store()
        store.settings.costReportingPeriod = .rolling(days: 7)
        let source = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 300,
            last30DaysCostUSD: 107,
            daily: [
                InlineCostCalendarFixture.entry("2026-01-26", cost: 100),
                InlineCostCalendarFixture.entry("2026-01-27", cost: 3),
                InlineCostCalendarFixture.entry("2026-02-01", cost: 4),
            ], updatedAt: observed)
        let selected = try #require(store.tokenSnapshot(
            fromProviderSnapshot: UsageSnapshot(primary: nil, secondary: nil, costUsage: source, updatedAt: now),
            provider: .openrouter,
            now: now))
        #expect(selected.updatedAt == observed)
        #expect(selected.daily.map(\.date) == ["2026-01-27", "2026-02-01"])
        #expect(selected.last30DaysCostUSD == 7)
        #expect(!selected.historyCoverageIsEstablished)
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        #expect(selected.summary(forLastDays: 1, calendar: utc).totalCostUSD == nil)
        #expect(selected.summary(forLastDays: 1, calendar: store.settings.costUsageBucketCalendar).totalCostUSD == nil)
        let points = UsageMenuCardView.Model.inlineCostHistoryDays(
            snapshot: selected,
            historyDays: selected.historyDays,
            calendar: ProviderDescriptorRegistry.descriptor(for: .openrouter).tokenCost.chartCalendar
                ?? store.settings.costUsageBucketCalendar)
        #expect(points.map(\.date) == [
            "2026-01-27", "2026-01-28", "2026-01-29", "2026-01-30", "2026-01-31", "2026-02-01", "2026-02-02",
        ])
        #expect(points.last?.costUSD == nil)
    }

    @Test
    func `a selected new billing day cannot reuse prior session values`() throws {
        let observed = try #require(ISO8601DateFormatter().date(from: "2026-02-01T23:00:00Z"))
        let source = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 4,
            sessionRequests: 2,
            last30DaysTokens: 100,
            last30DaysCostUSD: 4,
            daily: [InlineCostCalendarFixture.entry("2026-02-01", cost: 4)],
            updatedAt: observed)
        let selected = source.selecting(
            .rolling(days: 1),
            now: observed.addingTimeInterval(7200),
            calendar: CostUsageBucketTimeZone.calendar(identifier: "UTC"))
        #expect(selected.sessionTokens == nil)
        #expect(selected.sessionCostUSD == nil)
        #expect(selected.sessionRequests == nil)
        #expect(selected.updatedAt == observed)
    }

    @Test
    func `billing calendar also owns comparison totals in both cost surfaces`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-15T20:00:00Z"))
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let local = CostUsageBucketTimeZone.calendar(identifier: "America/Los_Angeles")
        let source = CostUsageFetcher.tokenSnapshot(
            from: .init(data: [
                InlineCostCalendarFixture.entry("2026-02-08", cost: 100),
                InlineCostCalendarFixture.entry("2026-02-15", cost: 4),
            ], summary: nil),
            now: now,
            calendar: utc)
        let selected = source.selecting(.monthToDate, now: now, calendar: utc)
        let section = try #require(UsageMenuCardView.Model.tokenUsageSection(
            provider: .openai,
            enabled: true,
            comparisonPeriodsEnabled: true,
            snapshot: selected,
            error: nil,
            preferredCurrencyCode: "USD",
            calendar: local))
        let model = try self.inlineModel(selected, calendar: local, now: now)
        let expected = UsageMenuCardView.Model.costWindowLine(
            summary: selected.summary(forLastDays: 7, calendar: utc), currencyCode: "USD")
        #expect(selected.summary(forLastDays: 7, calendar: utc).totalCostUSD == 4)
        #expect(section.comparisonLines == [expected])
        #expect(model.inlineUsageDashboard?.detailLines.contains(expected) == true)
    }

    @Test
    func `narrowed xAI spend keeps its partial qualification`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T02:00:00Z"))
        let chart = try ProviderDetailSection.Chart(
            kind: .bars,
            title: "Daily spend",
            unit: "USD",
            points: [.init(label: "2026-02-02", value: 4)])
        let source = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [.init(title: "Billing summary", rows: [], chart: chart)],
            updatedAt: now,
            dataConfidence: .estimated)
        let store = self.store()
        store.settings.costReportingPeriod = .rolling(days: 7)
        let selected = try #require(store.tokenSnapshot(fromProviderSnapshot: source, provider: .xai, now: now))
        let section = try #require(UsageMenuCardView.Model.tokenUsageSection(
            provider: .xai,
            enabled: true,
            comparisonPeriodsEnabled: false,
            snapshot: selected,
            error: nil,
            preferredCurrencyCode: "USD"))
        #expect(!selected.historyIsFullyScanned)
        #expect(section.monthLine == "Last 7 days (partial): $4.00")
    }

    @Test
    func `an empty selected billing day retains an unavailable chart slot`() throws {
        let observed = try #require(ISO8601DateFormatter().date(from: "2026-02-01T12:00:00Z"))
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let source = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 100,
            last30DaysCostUSD: 4,
            daily: [InlineCostCalendarFixture.entry("2026-02-01", cost: 4)],
            updatedAt: observed)
        let selected = source.selecting(.rolling(days: 1), now: observed.addingTimeInterval(86400), calendar: utc)
        let days = UsageMenuCardView.Model.inlineCostHistoryDays(snapshot: selected, historyDays: 1, calendar: utc)
        #expect(days.map(\.date) == ["2026-02-02"])
        #expect(days.first?.costUSD == nil)
        let model = try self.inlineModel(selected, calendar: utc, now: observed.addingTimeInterval(86400))
        let dashboard = try #require(model.inlineUsageDashboard)
        #expect(dashboard.points.map(\.id) == ["2026-02-02"])
        #expect(dashboard.points.first?.value == nil)
    }

    @Test
    func `cached daily reports keep their selected chart end and source scan time`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T12:00:00Z"))
        let observed = now.addingTimeInterval(-86400)
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let snapshot = CostUsageFetcher.tokenSnapshot(
            from: .init(data: [
                InlineCostCalendarFixture.entry("2026-01-27", cost: 3),
                InlineCostCalendarFixture.entry("2026-02-02", cost: 4),
            ], summary: nil),
            now: now,
            historyDays: 7,
            calendar: utc,
            updatedAt: observed)
        #expect(snapshot.updatedAt == observed)
        let days = UsageMenuCardView.Model.inlineCostHistoryDays(snapshot: snapshot, historyDays: 7, calendar: utc)
        #expect(days.map(\.date) == [
            "2026-01-27", "2026-01-28", "2026-01-29", "2026-01-30", "2026-01-31", "2026-02-01", "2026-02-02",
        ])
        #expect(snapshot.summary(forLastDays: 7, calendar: utc).totalCostUSD == 7)
        #expect(snapshot.summary(
            forLastDays: 7,
            calendar: CostUsageBucketTimeZone.calendar(identifier: "America/Los_Angeles")).totalCostUSD == 7)
    }

    @Test
    func `covered empty cost-only windows never invent token counters`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T12:00:00Z"))
        let chart = try ProviderDetailSection.Chart(
            kind: .bars,
            title: "Daily spend",
            unit: "USD",
            points: [.init(label: "2026-01-20", value: 100)])
        let source = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [.init(title: "Billing summary", rows: [], chart: chart)],
            updatedAt: now)
        let store = self.store()
        store.settings.costReportingPeriod = .rolling(days: 7)
        let selected = try #require(store.tokenSnapshot(fromProviderSnapshot: source, provider: .xai, now: now))
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let days = UsageMenuCardView.Model.inlineCostHistoryDays(snapshot: selected, historyDays: 7, calendar: utc)
        #expect(selected.historyIsFullyScanned)
        #expect(days.count == 7)
        #expect(days.allSatisfy { $0.costUSD == 0 })
        #expect(days.allSatisfy { $0.totalTokens == nil })
        let model = try self.inlineModel(selected, calendar: utc, now: now)
        let dashboard = try #require(model.inlineUsageDashboard)
        #expect(dashboard.points.first?.hoverDetail?.tokenCount == nil)
    }

    @Test
    func `partial selected histories qualify cost comparisons in both surfaces`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-02-02T12:00:00Z"))
        let observed = now.addingTimeInterval(-86400)
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let source = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 200,
            last30DaysCostUSD: 7,
            daily: [
                InlineCostCalendarFixture.entry("2026-01-27", cost: 3),
                InlineCostCalendarFixture.entry("2026-02-01", cost: 4),
            ],
            updatedAt: observed)
        let selected = source.selecting(.rolling(days: 14), now: now, calendar: utc)
        let section = try #require(UsageMenuCardView.Model.tokenUsageSection(
            provider: .openrouter,
            enabled: true,
            comparisonPeriodsEnabled: true,
            snapshot: selected,
            error: nil,
            preferredCurrencyCode: "USD",
            calendar: utc))
        let model = try self.inlineModel(selected, calendar: utc, now: now)
        let expected = "Last 7 days (partial): $7.00 · 200 tokens"
        #expect(section.comparisonLines == [expected])
        #expect(model.inlineUsageDashboard?.detailLines.contains(expected) == true)
    }

    @Test
    func `plugin providers publish provider snapshot cost usage for today`() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let store = self.store()
        let utc = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        for provider in [UsageProvider.opengateway, .architectinference] {
            let source = CostUsageTokenSnapshot(
                sessionTokens: nil,
                sessionCostUSD: nil,
                last30DaysTokens: 0,
                last30DaysCostUSD: 2.5,
                historyDays: 1,
                costProvenance: .vendorMetered,
                daily: [InlineCostCalendarFixture.entry("2026-12-24", cost: 2.5, totalTokens: 0)],
                updatedAt: now)
            let providerSnapshot = UsageSnapshot(
                primary: nil,
                secondary: nil,
                costUsage: source,
                updatedAt: now)
            let selected = try #require(store.tokenSnapshot(
                fromProviderSnapshot: providerSnapshot,
                provider: provider,
                historyDays: 1,
                now: now))
            #expect(selected.daily.map(\.date) == ["2026-12-24"])
            #expect(selected.last30DaysCostUSD == 2.5)
            #expect(selected.costProvenance == .vendorMetered)
            #expect(UsageStore.tokenCostRequiresProviderSnapshot(provider))
            let values = MenuBarLayoutCostResolver.values(
                snapshot: selected,
                preferredCurrencyCode: "USD",
                now: now,
                calendar: utc)
            #expect(values.today == "$2.50")
            #expect(values.todayUSD == 2.5)
        }
        #expect(!UsageStore.tokenCostRequiresProviderSnapshot(.munito))
    }

    private func inlineModel(
        _ snapshot: CostUsageTokenSnapshot, calendar: Calendar, now: Date) throws -> UsageMenuCardView.Model
    {
        try UsageMenuCardView.Model.make(.init(
            provider: .openai,
            metadata: #require(ProviderDefaults.metadata[.openai]),
            snapshot: nil,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: snapshot,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: true,
            costComparisonPeriodsEnabled: true,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            preferredCurrencyCode: "USD",
            costUsageBucketCalendar: calendar,
            now: now))
    }

    private func store() -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "CostReportingCalendarTests", userDefaults: InMemoryUserDefaults())
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.costUsageBucketTimeZoneIdentifier = "America/Los_Angeles"
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent", cacheTTL: 0, fileExists: { _ in false }, directoryContents: { _ in [] }),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }
}
