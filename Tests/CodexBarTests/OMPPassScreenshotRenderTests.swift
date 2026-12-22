import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct OMPPassScreenshotRenderTests {
    @Test
    func `OMP Pass card shows both limits, renewal and reset credits`() async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "omppass", engine: .quickJS, transport: ProviderHTTPTransportHandler { request in
                let body = #"""
                {
                  "plan": {"status":"active","name":"Core","periodEnd":1801000000,"exempt":false},
                  "windows": {
                    "rolling5h": {"usedFraction":0.42,"resetsAt":1800009000,"state":"ok"},
                    "weekly7d": {"usedFraction":0.18,"resetsAt":1800400000,"state":"ok"}
                  },
                  "resets": {"available":1}
                }
                """#
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        let snapshot = try await runtime.fetchUsage(
            secrets: ["STENCIL_API_KEY": "omp-fixture"],
            now: Date(timeIntervalSince1970: 1_800_000_000))
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .omppass,
            metadata: #require(ProviderDefaults.metadata[.omppass]),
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
            now: snapshot.updatedAt))
        #expect(model.metrics.map(\.percent) == [58, 82])
        #expect(model.providerDetails.flatMap(\.rows).map(\.value) == ["1"])
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_OMPPASS_SCREENSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = UsageMenuCardView(model: model, width: 320)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.displayScale, 2)
                .background(Color(nsColor: .windowBackgroundColor))
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
            try png.write(to: directory.appendingPathComponent("omppass-card-\(dark ? "dark" : "light").png"))
        }
    }
}
