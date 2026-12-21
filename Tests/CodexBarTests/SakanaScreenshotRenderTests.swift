import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct SakanaScreenshotRenderTests {
    @Test
    func `Sakana Code quota appears in the Sakana card`() async throws {
        let now = Date(timeIntervalSince1970: 1_795_164_212)
        let fixture = #"""
        {"billing_mode":"subscription","window_usage":{"usage_percent":10.5,"reset_at":"2026-11-20T10:43:32Z"},
        "weekly_usage":{"usage_percent":32.25,"reset_at":"2026-11-23T00:00:00Z"},
        "pay_as_you_go":{"available_amount_micro_usd":12345678}}
        """#
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(fixture.utf8), response)
        }
        let plugin = try BundledPluginTestSupport.runtime("sakana-api", engine: .quickJS, transport: transport)
        let snapshot = try await plugin.fetchUsage(
            settings: ["OPTIONAL_USAGE": "true"],
            secrets: ["CODEXBAR_SAKANA_API_KEY": "fixture-key"],
            now: now)
        let model = try ProviderMenuCardTestFixture.make(
            provider: .sakana,
            metadata: #require(ProviderDefaults.metadata[.sakana]),
            snapshot: snapshot,
            usageBarsShowUsed: true,
            sourceLabel: "api",
            preferredCurrencyCode: "USD",
            now: now)
        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly"])
        #expect(model.providerDetails.first?.rows.first?.value == "$12.35")
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_SAKANA_SCREENSHOT_DIR"] else { return }
        let view = UsageMenuCardView(model: model, width: 320)
            .background(Color(red: 0.12, green: 0.12, blue: 0.13))
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .dark)
            .environment(\.displayScale, 2)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("sakana-menu-api.png"))
    }
}
