import AppKit
import Network
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore

@MainActor
final class NetworkProxyScreenshotRenderTests: XCTestCase {
    func test_savingProxyWaitsForAppRestart() throws {
        ProviderNetworkProxy.configureApp(proxy: "")
        defer { ProviderNetworkProxy.configureApp(proxy: "") }
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(
            suiteName: "NetworkProxyRestart",
            userDefaults: defaults,
            config: testConfigWithAllProvidersDisabled())
        defer { try? FileManager.default.removeItem(at: settings.configStore.fileURL.deletingLastPathComponent()) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let request = try URLRequest(url: XCTUnwrap(URL(string: "https://fixture.invalid/usage")))
        settings.networkProxy = "http://127.0.0.1:1"
        XCTAssertEqual(defaults.string(forKey: "networkProxy"), "http://127.0.0.1:1")
        let pending = try ProviderNetworkProxy.session(for: request, copying: session)
        defer { if pending !== session { pending.invalidateAndCancel() } }
        XCTAssertTrue(pending === session, "Saving must leave the current process route unchanged.")
        ProviderNetworkProxy.configureApp(proxy: settings.networkProxy)
        let restarted = try ProviderNetworkProxy.session(for: request, copying: session)
        defer { restarted.invalidateAndCancel() }
        XCTAssertEqual(restarted.configuration.proxyConfigurations.count, 1)
        XCTAssertEqual(restarted.configuration.proxyConfigurations.first?.allowFailover, false)
    }

    func test_renderSyntheticGeneralSettings() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_PROXY_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_PROXY_SCREENSHOT_DIR to render synthetic General settings.")
        }
        let defaults = InMemoryUserDefaults()
        defaults.set("http://127.0.0.1:8080", forKey: "networkProxy")
        let settings = testSettingsStore(
            suiteName: "NetworkProxyScreenshot",
            userDefaults: defaults,
            config: testConfigWithAllProvidersDisabled())
        defer { try? FileManager.default.removeItem(at: settings.configStore.fileURL.deletingLastPathComponent()) }
        let view = GeneralPane(settings: settings).frame(width: 680, height: 820).background(Color.white)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        let size = NSSize(width: 680, height: 820)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("general-proxy.png"))
    }
}
