import AppKit
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore

@MainActor
final class QuotaAndHistoryScreenshotRenderTests: XCTestCase {
    func test_renderEnabledGeminiQuotas() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let definitions: [(String, String, Double, Int)] = [
            ("gemini-5h", "Gemini 5-hour", 0, 300),
            ("gemini-weekly", "Gemini weekly", 0, 10080),
            ("3p-5h", "Claude/GPT 5-hour", 20, 300),
            ("3p-weekly", "Claude/GPT weekly", 40, 10080),
        ]
        let windows = definitions.map { id, title, used, minutes in
            NamedRateWindow(id: "antigravity-quota-summary-\(id)", title: title, window: RateWindow(
                usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil))
        }
        let model = try self.model(
            provider: .antigravity,
            snapshot: UsageSnapshot(primary: nil, secondary: nil, extraRateWindows: windows, updatedAt: now))
            .applyingUsageItemVisibility(hiddenItemIDs: [
                .metric("antigravity-quota-summary-3p-5h"), .metric("antigravity-quota-summary-3p-weekly"),
            ])
        _ = try self.render(
            UsageMenuCardView(model: model, width: 360)
                .padding(12).frame(width: 384).background(Color.white),
            name: "enabled-gemini")
        XCTAssertEqual(model.metrics.map(\.percent), [100, 100])
    }

    func test_renderClaudeOrganizationFallback() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let before = UsageSnapshot(primary: nil, secondary: nil, updatedAt: now)
        let after = UsageSnapshot(
            primary: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 34, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: now,
            identity: .init(
                providerID: .claude,
                accountEmail: nil,
                accountOrganization: "Synthetic Team",
                loginMethod: "Claude Team"))
        for (name, snapshot) in [("before", before), ("after", after)] {
            let model = try self.model(provider: .claude, snapshot: snapshot)
            _ = try self.render(
                UsageMenuCardView(model: model, width: 360)
                    .padding(12).frame(width: 384).background(Color.white),
                name: "claude-organization-\(name)")
        }
        XCTAssertEqual(try self.model(provider: .claude, snapshot: after).metrics.map(\.percent), [88, 66])
    }

    private func model(provider: UsageProvider, snapshot: UsageSnapshot) throws -> UsageMenuCardView.Model {
        try UsageMenuCardView.Model.make(.init(
            provider: provider,
            metadata: XCTUnwrap(ProviderDefaults.metadata[provider]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: snapshot.updatedAt))
    }

    private func render(_ view: some View, name: String) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        let data = try XCTUnwrap(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        if let path = ProcessInfo.processInfo.environment["CODEXBAR_QUOTA_HISTORY_PROOF_DIR"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
        }
        return try XCTUnwrap(NSBitmapImageRep(data: data))
    }
}
