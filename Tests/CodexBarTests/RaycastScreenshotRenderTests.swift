import AppKit
import CodexBarCore
import SwiftUI
import XCTest
@testable import CodexBar

/// Opt-in synthetic Raycast cards for PR proof.
///
///     CODEXBAR_RAYCAST_SCREENSHOT_DIR=/tmp/raycast-cards swift test --filter RaycastScreenshotRenderTests
@MainActor
final class RaycastScreenshotRenderTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_790_251_200)

    func test_renderSyntheticCreditCards() async throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_RAYCAST_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_RAYCAST_SCREENSHOT_DIR to render synthetic Raycast cards.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let remaining = try await Self.fetch(#"""
        {
          "remaining_balance_credits": "125",
          "total_balance_credits": "500",
          "next_credits_at": "2026-10-18T00:00:00.000Z",
          "funding_subscription": {"tier": "pro", "status": "active"}
        }
        """#)

        let cards: [(String, Bool, ResetTimeDisplayStyle)] = [
            ("remaining-left", false, .countdown),
            ("remaining-used", true, .absolute),
        ]

        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            for (name, showUsed, resetStyle) in cards {
                let model = try Self.model(remaining, showUsed: showUsed, resetStyle: resetStyle)
                let view = AnyView(UsageMenuCardView(model: model, width: 360)
                    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    .environment(\.colorScheme, .light)
                    .environment(\.displayScale, 2)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: .aqua)
                try XCTUnwrap(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
                    .write(to: directory.appendingPathComponent("raycast-\(name).png"))
            }
        }
    }

    func test_renderSyntheticOAuthCardAndAccountRows() async throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_RAYCAST_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_RAYCAST_SCREENSHOT_DIR to render synthetic Raycast OAuth proof.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let body = #"""
        {
          "remaining_balance_credits": "125",
          "total_balance_credits": "500",
          "next_credits_at": "2026-10-18T00:00:00.000Z",
          "funding_subscription": {"tier": "pro", "status": "active"}
        }
        """#
        let snapshot = try await Self.fetchOAuth(body)
        // The pane subtitle is relative to the wall clock, so the stored snapshot is fetched "now".
        let liveSnapshot = try await Self.fetchOAuth(body, now: Date())

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("raycast-oauth-proof-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let credentials = RaycastOAuthCredentialsStore(fileURL: root.appendingPathComponent("oauth_creds.json"))
        let session = RaycastAccountSession(store: credentials)
        let implementation = RaycastProviderImplementation(session: session)
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "RaycastScreenshotRenderTests-oauth")
        fixture.settings.statusChecksEnabled = false
        fixture.store._setSnapshotForTesting(liveSnapshot, provider: .raycast)
        let context = fixture.settingsContext(provider: .raycast)

        let states: [SettingsState] = [
            SettingsState(name: "auto-signed-out", usageSource: .auto, cookieSource: .auto, signedIn: false),
            SettingsState(name: "auto-signed-in", usageSource: .auto, cookieSource: .auto, signedIn: true),
            // Manual, so the Cookie header field shows.
            SettingsState(name: "cookies-signed-in", usageSource: .web, cookieSource: .manual, signedIn: true),
        ]

        try await CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let model = try Self.model(snapshot, showUsed: false, resetStyle: .absolute)
            for (name, dark) in [("light", false), ("dark", true)] {
                try Self.write(
                    AnyView(UsageMenuCardView(model: model, width: 360)),
                    dark: dark,
                    to: directory.appendingPathComponent("raycast-oauth-card-\(name).png"))
            }
            for state in states {
                if state.signedIn {
                    try credentials.save(RaycastOAuthCredentials(
                        accessToken: "fixture-access",
                        refreshToken: "fixture-refresh",
                        expiresAt: Self.now.addingTimeInterval(30 * 24 * 3600),
                        scope: "read write",
                        username: "fixture-user",
                        email: "fixture@example.com",
                        name: "Fixture"))
                } else {
                    try credentials.deleteIfPresent()
                }
                session.reload()
                fixture.settings.raycastUsageDataSource = state.usageSource
                fixture.settings.setCookieSource(state.cookieSource, provider: .raycast)
                fixture.store.lastSourceLabels[.raycast] = state.usageSource == .auto && state.signedIn
                    ? "oauth" : "web"

                let detail = ProviderDetailView(
                    provider: .raycast,
                    store: fixture.store,
                    isEnabled: .constant(true),
                    subtitle: ProvidersPane(settings: fixture.settings, store: fixture.store)
                        ._test_providerSubtitle(.raycast),
                    model: model,
                    openAIWebDiagnostic: nil,
                    settingsPickers: implementation.settingsPickers(context: context)
                        .filter { $0.isVisible?() ?? true },
                    settingsToggles: implementation.settingsToggles(context: context)
                        .filter { $0.isVisible?() ?? true },
                    settingsFields: implementation.settingsFields(context: context)
                        .filter { $0.isVisible?() ?? true },
                    settingsActions: implementation.settingsActions(context: context)
                        .filter { $0.isVisible?() ?? true },
                    settingsTokenAccounts: nil,
                    errorDisplay: nil,
                    isErrorExpanded: .constant(false),
                    onCopyError: { _ in },
                    onRefresh: {},
                    supplementarySettingsContent: { EmptyView() })
                for (name, dark) in [("light", false), ("dark", true)] {
                    try await Self.writeSettings(
                        AnyView(detail),
                        dark: dark,
                        to: directory.appendingPathComponent("raycast-settings-\(state.name)-\(name).png"))
                }
            }
        }
    }

    private struct SettingsState {
        let name: String
        let usageSource: RaycastUsageDataSource
        let cookieSource: ProviderCookieSource
        let signedIn: Bool
    }

    /// `Form` scrolls, so it needs a fixed frame instead of a fitting size; the window is never ordered onscreen.
    private static func writeSettings(_ view: AnyView, dark: Bool, to url: URL) async throws {
        let size = NSSize(width: 640, height: Self.settingsHeight)
        let hosting = NSHostingView(rootView: AnyView(view
                .frame(width: size.width, height: size.height)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.displayScale, 2)
                .background(Color(nsColor: .windowBackgroundColor))))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = hosting.appearance
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    private static let settingsHeight: CGFloat = 1040

    private static func write(_ view: AnyView, dark: Bool, to url: URL) throws {
        let themed = AnyView(view
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.displayScale, 2)
            .background(Color(nsColor: .windowBackgroundColor)))
        let hosting = NSHostingView(rootView: themed)
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        try XCTUnwrap(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting)).write(to: url)
    }

    private static func fetchOAuth(
        _ body: String,
        now: Date = RaycastScreenshotRenderTests.now) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "raycast-oauth",
            engine: .quickJS,
            transport: ProviderHTTPTransportHandler { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                return (Data(body.utf8), response)
            })
        return try await runtime.fetchUsage(
            settings: ["webTimeoutSeconds": "15"],
            secrets: [RaycastOAuthConfig.accessTokenSecretKey: "fixture-access"],
            now: now,
            timeZone: TimeZone(identifier: "UTC") ?? .gmt)
    }

    private static func fetch(_ body: String) async throws -> UsageSnapshot {
        let runtime = try BundledPluginTestSupport.runtime(
            "raycast",
            engine: .quickJS,
            transport: ProviderHTTPTransportHandler { request in
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                return (Data(body.utf8), response)
            })
        return try await runtime.fetchUsage(
            now: Self.now,
            timeZone: TimeZone(identifier: "UTC") ?? .gmt,
            cookieResolver: { _, _ in
                "__raycast_session=fixture-session; csrf_token=fixture-csrf"
            })
    }

    private static func model(
        _ snapshot: UsageSnapshot,
        showUsed: Bool,
        resetStyle: ResetTimeDisplayStyle) throws -> UsageMenuCardView.Model
    {
        try UsageMenuCardView.Model.make(.init(
            provider: .raycast,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.raycast]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: snapshot.loginMethod(for: .raycast)),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: showUsed,
            resetTimeDisplayStyle: resetStyle,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: self.now))
    }
}
