import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct LumoScreenshotRenderTests {
    @Test
    func `Lumo credits render without a quota or dollar conversion`() async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "lumo", engine: .quickJS, transport: ProviderHTTPTransportHandler { request in
                let body = #"{"Code":1000,"Balance":"12.3750000000","AutoTopUp":{"SpendingLimit":100}}"#
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        let snapshot = try await runtime.fetchUsage(
            secrets: ["UID": "fixture-user", "TOKEN": "fixture-token"],
            now: Date(timeIntervalSince1970: 1_800_000_000))
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .lumo,
            metadata: #require(ProviderDefaults.metadata[.lumo]),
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
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            preferredCurrencyCode: "USD",
            now: snapshot.updatedAt))
        #expect(model.providerCost == nil)
        #expect(model.providerDetails.flatMap(\.rows)
            .contains { $0.label == "Balance" && $0.value == "12.375 credits" })
        #expect(snapshot.primary == nil && snapshot.secondary == nil)
        #expect(snapshot.identity?.accountEmail == nil)
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_LUMO_SCREENSHOT_DIR"] else { return }
        let view = UsageMenuCardView(model: model, width: 320)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .dark)
            .environment(\.displayScale, 2)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("lumo-menu-after.png"))
    }
}
