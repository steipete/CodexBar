import CodexBarCore
import XCTest
@testable import CodexBar

@MainActor
final class TypeSafeScreenshotRenderTests: XCTestCase {
    func test_billingUsesPayAsYouGoCardWithoutAnInventedQuota() async throws {
        let snapshot = try await TypeSafeTestFixture.fetch(engine: .quickJS)
        let model = try Self.model(snapshot, costSummaryInline: true)
        let cost = try XCTUnwrap(model.providerCost)
        XCTAssertNil(cost.percentUsed)
        XCTAssertEqual(cost.spendLine, "September 2026: $0.01")
        XCTAssertEqual(cost.balanceLine, "Balance: $4.98")
        let rows = model.providerDetails.flatMap(\.rows)
        XCTAssertFalse(rows.contains { $0.label.hasPrefix("Spent") })
        XCTAssertTrue(rows.contains { $0.value.contains("4.98 of 5") })

        let defaultModel = try Self.model(snapshot)
        XCTAssertNil(defaultModel.providerCost)
        XCTAssertTrue(defaultModel.providerDetails.flatMap(\.rows)
            .contains { $0.label == "Spent (September 2026)" && $0.value == "$0.01" })
    }

    private static func model(
        _ snapshot: UsageSnapshot,
        costSummaryInline: Bool = false) throws -> UsageMenuCardView.Model
    {
        try UsageMenuCardView.Model.make(.init(
            provider: .typesafe,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.typesafe]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: snapshot.loginMethod(for: .typesafe)),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            costSummaryInlineEnabled: costSummaryInline,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: TypeSafeTestFixture.now))
    }
}
