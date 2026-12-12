import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct SakanaMenuCardModelTests {
    @Test
    func `pay as you go renders in the live menu card`() throws {
        let model = try Self.model(showOptionalUsage: true)

        #expect(model.providerDetails.first?.title == "Extra usage")
        #expect(model.providerDetails.first?.rows.first?.value == "$12.34")
        #expect(model.providerDetails.first?.rows.last?.value == "$5.67")
    }

    @Test
    func `pay as you go hides immediately when optional usage is disabled`() throws {
        let model = try Self.model(showOptionalUsage: false)

        #expect(model.providerCost == nil)
        #expect(model.providerDetails.isEmpty)
        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly"])
    }

    private static func model(showOptionalUsage: Bool) throws -> UsageMenuCardView.Model {
        let now = Date(timeIntervalSince1970: 0)
        let snapshot = try sakanaMenuSnapshot(now: now)
        let metadata = try #require(ProviderDefaults.metadata[.sakana])

        return UsageMenuCardView.Model.make(.init(
            provider: .sakana,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: showOptionalUsage,
            hidePersonalInfo: false,
            now: now))
    }
}

private func sakanaMenuSnapshot(now: Date) throws -> UsageSnapshot {
    try UsageSnapshot(
        primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
        secondary: RateWindow(usedPercent: 20, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
        tertiary: nil,
        details: [ProviderDetailSection(title: "Extra usage", rows: [
            ProviderDetailSection.Row(label: "Balance", value: "$12.34"),
            ProviderDetailSection.Row(label: "Usage", value: "$5.67", secondaryValue: "Jun 02, 2026 - Jul 01, 2026"),
        ])],
        updatedAt: now,
        identity: ProviderIdentitySnapshot(
            providerID: .sakana, accountEmail: nil, accountOrganization: nil, loginMethod: "Standard $20/mo"))
}
