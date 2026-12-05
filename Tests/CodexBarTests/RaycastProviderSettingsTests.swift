import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
@Suite(.serialized)
struct RaycastProviderSettingsTests {
    @Test
    func `raycast account actions follow a temporary credentials file`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("raycast-oauth-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RaycastOAuthCredentialsStore(fileURL: root.appendingPathComponent("oauth_creds.json"))
        let homeCredentials = RaycastOAuthCredentialsStore.defaultURL().path
        #expect(store.fileURL.path != homeCredentials)
        #expect(store.fileURL.path.contains("/.codexbar/raycast/") == false)

        let host = ProviderSettingsDescriptorTests()
        let fixture = try host.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-account")
        let context = fixture.settingsContext(provider: .raycast)
        let session = RaycastAccountSession(store: store)
        let implementation = RaycastProviderImplementation(session: session)

        let signedOut = implementation.settingsActions(context: context)
        let account = try #require(signedOut.first { $0.id == "raycast-account" })
        #expect(account.title == "Raycast account")
        #expect(account.subtitle == "Sign in to read AI credits without importing browser cookies.")
        #expect(account.actions.map(\.title) == ["Sign in with Raycast", "Sign out"])
        #expect(account.actions.first { $0.id == "raycast-oauth-sign-out" }?.isVisible?() == false)
        self.expectRaycastCookieControls(implementation, context: context)

        try store.save(RaycastOAuthCredentials(
            accessToken: "fixture-access",
            refreshToken: "fixture-refresh",
            expiresAt: Date(timeIntervalSince1970: 1_900_000_000),
            scope: "read write",
            username: "fixture-user",
            email: "fixture@example.com",
            name: "Fixture"))
        session.reload()
        let signedInActions = implementation.settingsActions(context: context)
        let signedIn = try #require(signedInActions.first { $0.id == "raycast-account" })
        let signedInSubtitle = String(
            format: L("Signed in as %@. Auto uses this account before browser cookies."),
            "fixture-user")
        #expect(signedIn.subtitle == signedInSubtitle)
        #expect(signedIn.subtitle.contains("fixture-access") == false)
        #expect(signedIn.subtitle.contains("fixture-refresh") == false)
        #expect(signedIn.actions.first { $0.id == "raycast-oauth-sign-in" }?.title == "Sign in again")
        #expect(signedIn.actions.first { $0.id == "raycast-oauth-sign-out" }?.isVisible?() == true)
        self.expectRaycastCookieControls(implementation, context: context)
    }

    @Test
    func `menu login label and default source follow the session`() async throws {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-menu")
        let session = RaycastAccountSession(store: store)
        let implementation = RaycastProviderImplementation(session: session)
        let loginContext = ProviderMenuLoginContext(
            provider: .raycast,
            store: fixture.store,
            settings: fixture.settings,
            account: AccountInfo(email: nil, plan: nil),
            hasAccount: false)
        let labelContext = ProviderSourceLabelContext(
            provider: .raycast,
            settings: fixture.settings,
            store: fixture.store,
            descriptor: ProviderDescriptorRegistry.descriptor(for: .raycast))

        #expect(session.state == .signedOut)
        #expect(implementation.loginMenuAction(context: loginContext)?.label == "Sign in with Raycast")
        #expect(implementation.defaultSourceLabel(context: labelContext) == "web")

        // A file written behind the session's back is not observed until a sign-in reloads it.
        try store.save(Self.credentials(access: "fixture-access"))
        #expect(implementation.defaultSourceLabel(context: labelContext) == "web")
        session.reload()
        #expect(session.state == .signedIn(identity: "fixture-user"))
        #expect(implementation.loginMenuAction(context: loginContext)?.label == "Sign in again")
        #expect(implementation.defaultSourceLabel(context: labelContext) == "oauth")

        try await session.signOut()
        #expect(session.state == .signedOut)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path) == false)
        #expect(implementation.loginMenuAction(context: loginContext)?.label == "Sign in with Raycast")
        #expect(implementation.defaultSourceLabel(context: labelContext) == "web")
    }

    @Test
    func `a blank access token reads as signed out`() throws {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "  "))
        #expect(RaycastAccountSession(store: store).state == .signedOut)
    }

    @Test
    func `the shared session never reads the real credentials file in tests`() {
        let shared = RaycastAccountSession.shared.store.fileURL.path
        #expect(shared != RaycastOAuthCredentialsStore.defaultURL().path)
        #expect(shared.contains("/.codexbar/") == false)
    }

    @Test
    func `usage source picker comes first and offers auto, account, and cookies`() throws {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-usage-source")
        let context = fixture.settingsContext(provider: .raycast)
        let implementation = RaycastProviderImplementation(session: RaycastAccountSession(store: store))

        let pickers = implementation.settingsPickers(context: context)
        #expect(pickers.map(\.id) == ["raycast-usage-source", "raycast-cookie-source"])
        let picker = try #require(pickers.first)
        #expect(picker.title == "Usage source")
        #expect(picker.subtitle == "Auto uses your Raycast account when you are signed in, otherwise browser cookies.")
        #expect(picker.options.map(\.id) == ["auto", "oauth", "web"])
        #expect(picker.options.map(\.title) == ["Auto", "Raycast account", "Browser cookies"])
        #expect(picker.binding.wrappedValue == "auto")
        #expect(fixture.settings.providerConfig(for: .raycast)?.source == nil)

        picker.binding.wrappedValue = "web"
        #expect(fixture.settings.raycastUsageDataSource == .web)
        #expect(fixture.settings.providerConfig(for: .raycast)?.source == .web)
        #expect(picker.trailingText?() == nil)

        picker.binding.wrappedValue = "oauth"
        #expect(fixture.settings.providerConfig(for: .raycast)?.source == .oauth)

        picker.binding.wrappedValue = "auto"
        #expect(fixture.settings.providerConfig(for: .raycast)?.source == nil)
        fixture.store.lastSourceLabels[.raycast] = "oauth"
        #expect(picker.trailingText?() == "oauth")
        fixture.store.lastSourceLabels[.raycast] = "web"
        #expect(picker.trailingText?() == "web")
    }

    @Test(arguments: [
        (RaycastUsageDataSource.auto, ProviderSourceMode.auto),
        (.oauth, .oauth),
        (.web, .web),
    ])
    func `usage source maps to the fetch source mode`(
        source: RaycastUsageDataSource,
        mode: ProviderSourceMode) throws
    {
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-mode-\(source.rawValue)")
        fixture.settings.raycastUsageDataSource = source
        let implementation = try #require(ProviderCatalog.implementation(for: .raycast))
        let context = ProviderSourceModeContext(provider: .raycast, settings: fixture.settings)
        #expect(implementation.sourceMode(context: context) == mode)
        #expect(ProviderRegistry.resolvedSourceMode(
            provider: .raycast,
            settings: fixture.settings,
            account: nil) == mode)
        ProviderCookieRefreshScope.$provider.withValue(.raycast) {
            #expect(implementation.sourceMode(context: context) == .web)
        }
        ProviderCookieRefreshScope.$provider.withValue(.ollama) {
            #expect(implementation.sourceMode(context: context) == mode)
        }
    }

    @Test
    func `config sources written by the CLI drive the setting and unsupported ones read as auto`() throws {
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-config-source")
        for (source, expected) in [
            (ProviderSourceMode.web, RaycastUsageDataSource.web),
            (.oauth, .oauth),
            (.cli, .auto),
            (.api, .auto),
        ] {
            fixture.settings.updateProviderConfig(provider: .raycast) { $0.source = source }
            #expect(fixture.settings.raycastUsageDataSource == expected)
        }
    }

    @Test(arguments: [ProviderSourceMode.oauth, .web])
    func `the CLI persists and reads back a Raycast source`(source: ProviderSourceMode) throws {
        let selection = try CodexBarCLI.configSourceSelection(provider: "raycast", source: source.rawValue)
        #expect(selection.provider == .raycast)
        #expect(selection.source == source)
        let config = CodexBarCLI.configSettingSource(CodexBarConfig(providers: []), provider: .raycast, source: source)
        #expect(config.providerConfig(for: .raycast)?.source == source)
        let context = try TokenAccountCLIContext(
            selection: TokenAccountCLISelection(label: nil, index: nil, allAccounts: false),
            config: config,
            verbose: false,
            baseEnvironment: [:])
        #expect(context.preferredSourceMode(for: .raycast) == source)
        #expect(throws: (any Error).self) {
            _ = try CodexBarCLI.configSourceSelection(provider: "raycast", source: "cli")
        }
    }

    @Test(arguments: [
        (RaycastUsageDataSource.auto, "Signed in as fixture-user. Auto uses this account before browser cookies."),
        (RaycastUsageDataSource.oauth, "Signed in as fixture-user."),
        (RaycastUsageDataSource.web, "Signed in as fixture-user. Usage source is set to browser cookies."),
    ])
    func `signed in account subtitle follows the usage source`(
        source: RaycastUsageDataSource,
        expected: String) throws
    {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "fixture-access"))
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-account-subtitle")
        fixture.settings.raycastUsageDataSource = source
        let context = fixture.settingsContext(provider: .raycast)
        let implementation = RaycastProviderImplementation(session: RaycastAccountSession(store: store))

        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let account = try #require(implementation.settingsActions(context: context)
                .first { $0.id == "raycast-account" })
            #expect(account.subtitle == expected)
        }
    }

    @Test
    func `signed in account subtitle without an identity follows the usage source`() {
        #expect(RaycastProviderImplementation.signedInSubtitle(identity: nil, usageSource: .auto)
            == "Signed in. Auto uses this account before browser cookies.")
        #expect(RaycastProviderImplementation.signedInSubtitle(identity: nil, usageSource: .oauth) == "Signed in.")
        #expect(RaycastProviderImplementation.signedInSubtitle(identity: nil, usageSource: .web)
            == "Signed in. Usage source is set to browser cookies.")
    }

    @Test(arguments: RaycastUsageDataSource.allCases, [false, true])
    func `cookie controls show only when cookies can be used`(
        source: RaycastUsageDataSource,
        signedIn: Bool) throws
    {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        if signedIn { try store.save(Self.credentials(access: "fixture-access")) }
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-cookie-visibility")
        fixture.settings.raycastUsageDataSource = source
        fixture.settings.setCookieSource(.manual, provider: .raycast)
        let context = fixture.settingsContext(provider: .raycast)
        let implementation = RaycastProviderImplementation(session: RaycastAccountSession(store: store))
        let expected = source == .web || (source == .auto && !signedIn)

        let pickers = implementation.settingsPickers(context: context)
        #expect(pickers.first { $0.id == "raycast-usage-source" }?.isVisible == nil)
        let cookiePicker = try #require(pickers.first { $0.id == "raycast-cookie-source" })
        #expect(cookiePicker.isVisible?() == expected)
        let header = try #require(implementation.settingsFields(context: context)
            .first { $0.id == "raycast-cookie-header" })
        #expect(header.isVisible?() == expected)

        fixture.settings.setCookieSource(.auto, provider: .raycast)
        let refresh = try #require(cookiePicker.trailingActions.first { $0.id == "raycast-reimport-cookie" })
        #expect(refresh.isVisible?() == expected)
        #expect(header.isVisible?() == false)
    }

    @Test
    func `sign in and sign out clear a stale cookie refresh status`() async throws {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-status")
        fixture.store._test_providerRefreshOverride = { _ in }
        defer { fixture.store._test_providerRefreshOverride = nil }
        let session = RaycastAccountSession(store: store)
        let context = fixture.settingsContext(provider: .raycast) {
            try? store.save(Self.credentials(access: "fixture-access"))
            session.reload()
        }
        let implementation = RaycastProviderImplementation(session: session)
        let statusID = ProviderCookieRefreshAction.statusID(.raycast)
        #expect(statusID == "raycast-cookie-refresh-status")

        context.setStatusText(statusID, L("Failed"))
        let signIn = try #require(implementation.settingsActions(context: context).first?.actions
            .first { $0.id == "raycast-oauth-sign-in" })
        await signIn.perform()
        #expect(session.state == .signedIn(identity: "fixture-user"))
        #expect(context.statusText(statusID) == nil)

        context.setStatusText(statusID, L("Failed"))
        let signOut = try #require(implementation.settingsActions(context: context).first?.actions
            .first { $0.id == "raycast-oauth-sign-out" })
        await signOut.perform()
        #expect(session.state == .signedOut)
        #expect(context.statusText(statusID) == nil)
    }

    @Test
    func `a failed sign in keeps the cookie refresh status`() async throws {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-status-failed")
        let context = fixture.settingsContext(provider: .raycast)
        let implementation = RaycastProviderImplementation(session: RaycastAccountSession(store: store))
        let statusID = ProviderCookieRefreshAction.statusID(.raycast)
        context.setStatusText(statusID, L("Failed"))
        let signIn = try #require(implementation.settingsActions(context: context).first?.actions
            .first { $0.id == "raycast-oauth-sign-in" })
        await signIn.perform()
        #expect(context.statusText(statusID) == L("Failed"))
    }

    @Test
    func `cookie refresh runs the web source even when the account would be used`() async throws {
        let (store, root) = Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "fixture-access"))
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-raycast-refresh")
        fixture.settings.raycastUsageDataSource = .oauth
        let context = fixture.settingsContext(provider: .raycast)
        let implementation = RaycastProviderImplementation(session: RaycastAccountSession(store: store))
        let picker = try #require(implementation.settingsPickers(context: context)
            .first { $0.id == "raycast-cookie-source" })
        let refresh = try #require(picker.trailingActions.first { $0.id == "raycast-reimport-cookie" })

        var recordedModes: [ProviderSourceMode] = []
        fixture.store._test_providerRefreshOverride = { provider in
            let mode = ProviderRegistry.resolvedSourceMode(
                provider: provider,
                settings: fixture.settings,
                account: nil)
            recordedModes.append(mode)
            if mode == .web { CookieHeaderCache.markNonpersistentRefreshValidated(provider: provider) }
            fixture.store.snapshots[provider.instanceID] = UsageSnapshot(
                primary: nil, secondary: nil, updatedAt: Date())
            fixture.store.lastSourceLabels[provider.instanceID] = mode == .web ? "web" : "oauth"
        }
        defer { fixture.store._test_providerRefreshOverride = nil }
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storage) }
        await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(storage) {
            await refresh.perform()
        }
        #expect(recordedModes == [.web])
        #expect(fixture.store.lastSourceLabels[.raycast] == "web")
        #expect(context.statusText(ProviderCookieRefreshAction.statusID(.raycast)) == nil)
        #expect(ProviderRegistry.resolvedSourceMode(provider: .raycast, settings: fixture.settings, account: nil)
            == .oauth)
    }

    private static func makeStore() -> (RaycastOAuthCredentialsStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("raycast-oauth-session-\(UUID().uuidString)", isDirectory: true)
        return (RaycastOAuthCredentialsStore(fileURL: root.appendingPathComponent("oauth_creds.json")), root)
    }

    private static func credentials(access: String) -> RaycastOAuthCredentials {
        RaycastOAuthCredentials(
            accessToken: access,
            refreshToken: "fixture-refresh",
            expiresAt: Date(timeIntervalSince1970: 1_900_000_000),
            scope: "read write",
            username: "fixture-user",
            email: "fixture@example.com",
            name: "Fixture")
    }

    private func expectRaycastCookieControls(
        _ implementation: RaycastProviderImplementation,
        context: ProviderSettingsContext)
    {
        let pickers = implementation.settingsPickers(context: context)
        let picker = pickers.first { $0.id == "raycast-cookie-source" }
        let autoKey = "Used when you're not signed in with Raycast. " +
            "Automatic imports browser cookies from www.raycast.com."
        #expect(picker?.subtitle.contains(L(autoKey)) == true)
        if case let .localized(key, _) = RaycastProviderDescriptor.spec.webSource?.picker?.auto {
            #expect(key == autoKey)
        } else {
            Issue.record("Raycast automatic cookie text is not a localized key")
        }
        let fields = implementation.settingsFields(context: context)
        #expect(fields.contains { $0.id == "raycast-cookie-header" })
    }
}
