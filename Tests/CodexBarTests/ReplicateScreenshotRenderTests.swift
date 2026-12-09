import CodexBarCore
import XCTest
@testable import CodexBar

@MainActor
final class ReplicateScreenshotRenderTests: XCTestCase {
    func test_billingUsesDetailsWithoutAnInventedQuota() async throws {
        let snapshot = try await ReplicatePluginTests.fetch(engine: .quickJS)
        let model = try Self.model(snapshot)
        XCTAssertNil(model.providerCost)
        XCTAssertTrue(model.providerDetails.flatMap(\.rows)
            .contains { $0.label == "Spent this month" && $0.value == "$12.40" })
    }

    private static func model(_ snapshot: UsageSnapshot) throws -> UsageMenuCardView.Model {
        try UsageMenuCardView.Model.make(.init(
            provider: .replicate,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.replicate]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: snapshot.loginMethod(for: .replicate)),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: ReplicatePluginTests.now))
    }
}
