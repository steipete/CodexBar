import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AsideScreenshotRenderTests {
    @Test(arguments: [true, false])
    func `Aside shows weekly usage and add-on credits`(showCredits: Bool) throws {
        let now = Date()
        let reset = ISO8601DateFormatter().string(from: now.addingTimeInterval(2 * 86400))
        let snapshot = try AsideCLIUsage.parse(AsideProviderTests.quota.replacingOccurrences(
            of: "2027-01-01T00:00:00.000Z", with: reset))
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .aside_cli,
            metadata: #require(ProviderDefaults.metadata[.aside_cli]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: snapshot.identity?.accountEmail, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: showCredits,
            hidePersonalInfo: false,
            usesLiveSubtitle: false,
            preferredCurrencyCode: "USD",
            now: now))
        #expect(snapshot.primary?.remainingPercent == 70)
        #expect(model.providerDetails.flatMap(\.rows).contains { $0.label == "Plan" && $0.value == "Pro" })
        #expect(model.providerDetails.flatMap(\.rows).contains { $0.label == "Add-on credits" } == showCredits)
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_ASIDE_SCREENSHOT_DIR"] else { return }
        // The card draws no background of its own; without one its dark-mode text is unreadable in the PNG.
        let view = UsageMenuCardView(model: model, width: 320)
            .background(Color(red: 0.12, green: 0.12, blue: 0.13))
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .dark)
            .environment(\.displayScale, 2)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(showCredits ? "aside-menu.png" : "aside-menu-hidden.png"))
    }
}
