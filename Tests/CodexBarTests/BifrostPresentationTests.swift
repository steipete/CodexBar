import AppKit
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore

@MainActor
final class BifrostPresentationTests: XCTestCase {
    func test_resetOnlyQuotaRendersUnavailable() async throws {
        let snapshot = try await BifrostPluginTests.fetch(BifrostPluginTests.quota, engine: .quickJS)
        let model = try Self.model(snapshot)
        let metric = try XCTUnwrap(model.metrics.first { $0.id == "bifrost-requests-1" })
        XCTAssertTrue(metric.statusText?.contains("Unavailable") == true)
        XCTAssertNotNil(model.providerDetails.first { $0.title == "Budgets" }?.rows.first?.progress)
    }

    private static func model(_ snapshot: UsageSnapshot) throws -> UsageMenuCardView.Model {
        try UsageMenuCardView.Model.make(.init(
            provider: .bifrost,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.bifrost]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: "api"),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: BifrostPluginTests.now))
    }
}
