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
        {"reports":[{"provider":"google-ai-ultra","fetchedAt":1797000000000,
          "limits":[{"id":"monthly","window":{"resetsAt":1798790400000},"amount":{"used":37.6,"unit":"percent"}}],
          "metadata":{"email":"ultra@example.com"}}]}
        """#
        let snapshot = try GoogleAIUltraCLIFetchStrategy.omp.parse(Data(report.utf8), now: now)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .googleaiultra,
            metadata: #require(ProviderDefaults.metadata[.googleaiultra]),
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
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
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
        try png.write(to: directory.appendingPathComponent("googleaiultra-menu-omp.png"))
    }
}
