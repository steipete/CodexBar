import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct GoogleAIUltraScreenshotRenderTests {
    @Test
    func `Google AI Ultra allowance renders as one monthly window`() throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-11T14:40:00Z
        let report = #"""
        {"provider":"google-ai-ultra","source":"google","fetched_at":"2026-12-11T14:40:00+00:00",
         "windows":[{"label":"Monthly allowance","used_percent":37.6,"resets_at":"2027-01-01T08:00:00+00:00"}]}
        """#
        let snapshot = try GoogleAIUltraCLIFetchStrategy.parse(Data(report.utf8), now: now)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .googleaiultra,
            metadata: #require(ProviderDefaults.metadata[.googleaiultra]),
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
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            preferredCurrencyCode: "USD",
            now: now))
        #expect(snapshot.primary?.usedPercent == 37.6)
        #expect(snapshot.secondary == nil)
        #expect(model.providerCost == nil)
        #expect(model.providerDetails.isEmpty)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_798_790_400))
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_GOOGLEAIULTRA_SCREENSHOT_DIR"] else { return }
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
        try png.write(to: directory.appendingPathComponent("googleaiultra-menu-cli.png"))
    }
}
