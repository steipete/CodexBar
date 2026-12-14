import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct SpendDashboardMetricTextTests {
    @Test
    func `metric text shows cost and tokens together`() {
        let text = spendDashboardMetricText(cost: 1.25, tokens: 953_000, currencyCode: "USD")
        #expect(text.contains("$"))
        #expect(text.contains("953"))
    }

    @Test
    func `metric text falls back to cost or tokens alone`() {
        #expect(spendDashboardMetricText(cost: 2, tokens: nil, currencyCode: "USD").contains("$"))
        #expect(spendDashboardMetricText(cost: nil, tokens: 1200, currencyCode: "USD").contains("1"))
        #expect(spendDashboardMetricText(cost: nil, tokens: nil, currencyCode: "USD") == "—")
    }

    @Test
    func `detail sections expose only breakdowns backed by data`() {
        #expect(spendDashboardAvailableDetailSections(hasProjects: false, hasSessions: false) == [
            .providers,
        ])
        #expect(spendDashboardAvailableDetailSections(hasProjects: true, hasSessions: true) == [
            .providers,
            .projects,
            .sessions,
        ])
    }

    @Test
    func `provider metric marks partial aggregates without hiding known values`() {
        let text = spendDashboardMetricText(
            cost: 2.5,
            tokens: 1200,
            currencyCode: "USD",
            hasPartialCost: true,
            hasPartialTokens: true)
        #expect(text.contains("~$"))
        #expect(text.contains("~1"))
    }

    @Test
    func `provider metrics preserve incomplete warnings even when no amount is known`() {
        let missing = spendDashboardMetricText(
            cost: nil, tokens: nil, currencyCode: "USD", incompleteRequestCount: 2)
        #expect(missing == "—" + UsageFormatter.incompleteUsageSuffix(2))
        let subtotal = spendDashboardMetricText(
            cost: 4,
            tokens: 40,
            currencyCode: "USD",
            hasPartialCost: true,
            hasPartialTokens: true,
            incompleteRequestCount: 2)
        #expect(subtotal.contains("~$4.00"))
        #expect(subtotal.contains("~40"))
        #expect(subtotal.hasSuffix(UsageFormatter.incompleteUsageSuffix(2)))
    }
}
