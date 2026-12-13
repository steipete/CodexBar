import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct GoogleAIUltraScreenshotRenderTests {
    @Test
    func `Google AI Ultra allowance renders as one monthly window with model shares`() async throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-11T14:40:00Z
        let body = #"""
        {
          "remainingPercentage": 62.4,
          "resetTime": "2027-01-01T08:00:00Z",
          "modelUsages": [
            {"modelId": "gemini-3.1-pro", "usedPercentage": 87.5},
            {"modelId": "gemini-3-flash", "usedPercentage": 12.5}
          ]
        }
        """#
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }
        // The plugin hides a reset that has passed, so the script sees the same fixed clock as the card.
        let bundle = try #require(CodexBarCoreResources.bundle)
        let url = try #require(bundle.url(forResource: "googleaiultra", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let runtime = try ProviderPluginRuntime(
            source: "Date.now = () => \(now.timeIntervalSince1970 * 1000);\n" + source,
            transport: transport,
            engine: .quickJS)
        let snapshot = try await runtime.fetchUsage(
            settings: ["ACCOUNT_EMAIL": "private@example.invalid"],
            secrets: ["GOOGLE_AI_ULTRA_ACCESS_TOKEN": "fixture-token"],
            now: now)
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
        let modelLabels = model.providerDetails.flatMap(\.rows).map(\.label)
        #expect(modelLabels == ["gemini-3.1-pro", "gemini-3-flash"])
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
        try png.write(to: directory.appendingPathComponent("googleaiultra-menu-after.png"))
    }
}
