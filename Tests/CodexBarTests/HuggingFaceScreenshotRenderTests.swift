import CodexBarCore
import XCTest
@testable import CodexBar

@MainActor
final class HuggingFaceScreenshotRenderTests: XCTestCase {
    func test_includedCreditSpendDoesNotBecomeExtraUsage() async throws {
        let snapshot = try await HuggingFacePluginTests.fetch(engine: .quickJS)
        let model = try Self.model(snapshot)
        XCTAssertNil(model.providerCost)
        XCTAssertTrue(model.providerDetails.flatMap(\.rows)
            .contains { $0.label == "Billable usage" && $0.value == "$0.45" })
    }

    private static func model(_ snapshot: UsageSnapshot) throws -> UsageMenuCardView.Model {
        try UsageMenuCardView.Model.make(.init(
            provider: .huggingface,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.huggingface]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: snapshot.loginMethod(for: .huggingface)),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: HuggingFacePluginTests.now))
    }
}
