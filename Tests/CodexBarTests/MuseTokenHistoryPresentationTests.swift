import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct MuseTokenHistoryPresentationTests {
    private let now = Date(timeIntervalSince1970: 1_788_177_600)

    @Test
    func `token history has token summaries comparisons and chart units while quotas remain visible`() throws {
        let snapshot = self.history()
        let model = try self.model(history: snapshot)
        #expect(model.metrics.map(\.percent) == [96, 40])
        let section = try #require(model.tokenUsage)
        #expect(section.sessionLine == "Today: 300 tokens")
        #expect(section.monthLine == "Last 30 days: 300 tokens")
        #expect(section.meteredLine == nil)
        #expect(section.comparisonLines.allSatisfy { !$0.contains("$") && $0.contains("tokens") })
        #expect(UsageMenuCardView.Model.tokenUsageHeader(provider: .muse) == "Cost")
        #expect(StatusItemController.costMenuTitleForProvider(.muse) == "Cost")
        let dashboard = try #require(model.inlineUsageDashboard)
        #expect(dashboard.valueStyle == .tokens)
        #expect(dashboard.currencyCode == nil)
        #expect(dashboard.kpis.allSatisfy { !$0.value.contains("$") && !$0.title.lowercased().contains("cost") })
        #expect(dashboard.points.first { $0.id == "2026-08-31" }?.value == 300)
        #expect(dashboard.points.first { $0.id == "2026-08-31" }?.hoverDetail?.tokensOnly == true)
        #expect(dashboard.points.first { $0.id == "2026-08-31" }?.hoverDetail?.cost == nil)
        #expect(dashboard.points.first { $0.id == "2026-08-31" }?.accessibilityValue.contains("300 tokens") == true)
        #expect(dashboard.detailLines.contains { $0.contains("dollar costs unavailable") })
    }

    @Test
    func `partial token history retains the recorded subtotal with explicit coverage`() throws {
        let model = try self.model(history: self.history(complete: false))
        let section = try #require(model.tokenUsage)
        #expect(section.monthLine == "Last 30 days: 300 tokens")
        #expect(section.hintLine?.contains("Partial local history") == true)
        #expect(model.inlineUsageDashboard?.detailLines.contains { $0.contains("Partial local history") } == true)
    }

    @Test
    func `priced Muse history shows spend and tokens in the menu`() throws {
        let snapshot = self.history(cost: 1.25)
        let model = try self.model(history: snapshot)
        let section = try #require(model.tokenUsage)
        #expect(section.sessionLine.contains("$1.25"))
        #expect(section.sessionLine.contains("300 tokens"))
        let dashboard = try #require(model.inlineUsageDashboard)
        #expect(dashboard.kpis.contains { $0.value.contains("$1.25") })
        #expect(CostHistoryChartMenuView.defaultMetric(provider: .muse, daily: snapshot.daily) == .cost)
    }

    @Test
    func `partial Muse estimates contribute a lower bound to the spend dashboard`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let input = SpendDashboardModel.ProviderInput(
            provider: .muse,
            displayName: "Muse Code",
            snapshot: self.history(complete: false, cost: 1.25))
        let model = SpendDashboardModel.build(inputs: [input], requestedDays: 30, now: self.now, calendar: calendar)
        let group = try #require(model.groups.first)
        #expect(group.totalCost == 1.25)
        #expect(group.provenance == .listPriceEstimate)
        #expect(group.providers.first?.costIsLowerBound == true)
    }

    @Test
    func `incomplete only token days cannot create a cost metric`() {
        let entry = CostUsageDailyReport.Entry(
            date: "2026-08-31",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: nil,
            costUSD: nil,
            modelsUsed: nil,
            modelBreakdowns: [.init(
                modelName: "unknown",
                costUSD: nil,
                totalTokens: nil,
                incompleteRequestCount: 1)],
            unmeteredRequestCount: 1)
        #expect(CostHistoryChartMenuView.availableMetrics(provider: .muse, daily: [entry]) == [.tokens])
        #expect(CostHistoryChartMenuView.defaultMetric(provider: .muse, daily: []) == .tokens)
        #expect(CostHistoryChartMenuView._chartValuesForTesting(provider: .muse, daily: [entry], metric: .cost).isEmpty)
    }

    @Test
    func `unpriced local history never manufactures zero dollar totals`() {
        let snapshot = CostUsageFetcher.tokenSnapshot(
            from: CostUsageDailyReport(data: [], summary: nil),
            now: self.now,
            monetaryValuesAreAvailable: false)
        #expect(snapshot.sessionTokens == 0)
        #expect(snapshot.last30DaysTokens == 0)
        #expect(snapshot.sessionCostUSD == nil)
        #expect(snapshot.last30DaysCostUSD == nil)
        #expect(snapshot.meteredCostUSD == nil)
    }

    private func history(complete: Bool = true, cost: Double? = nil) -> CostUsageTokenSnapshot {
        CostUsageTokenSnapshot(
            sessionTokens: 300,
            sessionCostUSD: cost,
            last30DaysTokens: 300,
            last30DaysCostUSD: cost,
            historyCoverageIsEstablished: complete,
            historyScanIsPartial: !complete,
            costProvenance: cost == nil ? .unknown : .listPriceEstimate,
            daily: [.init(
                date: "2026-08-31",
                inputTokens: 200,
                outputTokens: 100,
                totalTokens: 300,
                costUSD: cost,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            updatedAt: self.now)
    }

    private func model(history: CostUsageTokenSnapshot) throws -> UsageMenuCardView.Model {
        let usage = UsageSnapshot(
            primary: RateWindow(usedPercent: 96, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: self.now,
            identity: ProviderIdentitySnapshot(
                providerID: .muse,
                accountEmail: "fixture@example.com",
                accountOrganization: nil,
                loginMethod: "Muse Code Power Usage"))
        return try ProviderMenuCardTestFixture.make(
            provider: .muse,
            metadata: #require(ProviderDefaults.metadata[.muse]),
            snapshot: usage,
            tokenSnapshot: history,
            account: AccountInfo(email: nil, plan: "Muse Code Power Usage"),
            usageBarsShowUsed: true,
            tokenCostUsageEnabled: true,
            costComparisonPeriodsEnabled: true,
            preferredCurrencyCode: "USD",
            now: self.now)
    }
}
