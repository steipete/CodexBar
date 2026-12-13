import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import CodexBar
@testable import CodexBarCore

extension MenuLayoutScreenshotRenderTests {
    func test_meshyBalanceCard() async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "meshy", engine: .javaScriptCore, transport: ProviderHTTPTransportHandler { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.meshy.ai/openapi/v2/balance")
                let response = try XCTUnwrap(try HTTPURLResponse(
                    url: XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil))
                return (Data(#"{"balance":125}"#.utf8), response)
            })
        let snapshot = try await runtime.fetchUsage(
            settings: ["CLIENT_VERSION": "1.2.3"], secrets: ["MESHY_API_KEY": "meshy_fixture"])
        XCTAssertEqual(MenuBarLayoutBalanceResolver.balance(provider: .meshy, snapshot: snapshot), "125")
        XCTAssertEqual(StatusItemController.menuBarLayoutAutomaticText(
            provider: .meshy, snapshot: snapshot, automatic: nil), "125")
        let model = UsageMenuCardView.Model.make(.init(
            provider: .meshy,
            metadata: MeshyProviderDescriptor.descriptor.metadata,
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
        XCTAssertTrue(model.metrics.isEmpty)
        XCTAssertEqual(model.providerDetails.first?.rows.first?.label, "Balance")
        XCTAssertEqual(model.providerDetails.first?.rows.first?.value, "125")
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_MESHY_SCREENSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = AnyView(UsageMenuCardView(model: model, width: Self.width)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(Color(nsColor: .windowBackgroundColor)))
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let png = try XCTUnwrap(Self.pngData(hosting: hosting))
            try png.write(to: directory.appendingPathComponent("meshy-balance-\(dark ? "dark" : "light").png"))
        }
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderLocalSocialCardProof() async throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_SOCIAL_SCREENSHOT"] else {
            throw XCTSkip("Set CODEXBAR_SOCIAL_SCREENSHOT to render the social card.")
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 630), configuration: configuration)
        let source = try XCTUnwrap(
            ProcessInfo.processInfo.environment["CODEXBAR_SOCIAL_SOURCE_URL"].flatMap(URL.init(string:)))
        guard source.scheme == "http", source.host == "127.0.0.1" else {
            XCTFail("Social-card proof must use the local docs server.")
            return
        }
        let window = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            window.contentView = nil
            window.close()
        }
        webView.load(URLRequest(url: source))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            if !webView.isLoading { break }
        }
        XCTAssertFalse(webView.isLoading)
        try await Task.sleep(for: .seconds(1))
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = webView.bounds
        snapshot.snapshotWidth = 1200
        let image = try await webView.takeSnapshot(configuration: snapshot)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1200,
            pixelsHigh: 630,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        bitmap.size = NSSize(width: 1200, height: 630)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 1200, height: 630))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: path))
    }
}
