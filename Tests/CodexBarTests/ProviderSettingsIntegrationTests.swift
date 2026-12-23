import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct ProviderSettingsIntegrationTests {
    @Test
    func `a provider fetch constructs only its own settings section`() throws {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        settings.kimiCookieSource = .off
        settings.debugMenuEnabled = true
        settings.debugKeepCLISessionsAlive = true
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let context = store.makeFetchContext(provider: .kimi, override: nil)
        let snapshot = try #require(context.settings)
        let sectionCount = ProviderDescriptorRegistry.all.count { $0.settingsSection.canRead(from: snapshot) }

        #expect(sectionCount == 1)
        #expect(snapshot.kimi?.cookieSource == .off)
        #expect(snapshot.debugMenuEnabled)
        #expect(snapshot.debugKeepCLISessionsAlive)

        settings.kimiCookieSource = .manual
        settings.kimiManualCookieHeader = "kimi-auth=fixture"
        let refreshed = store.makeFetchContext(provider: .kimi, override: nil)
        #expect(refreshed.settings?.kimi?.manualCookieHeader == "kimi-auth=fixture")
    }

    @Test
    func `reordering visible providers preserves saved configuration for absent plugins`() throws {
        let absent = try #require(ProviderInstanceID(rawValue: "absent-fixture-plugin"))
        let settings = testSettingsStore(
            suiteName: #function,
            userDefaults: InMemoryUserDefaults())
        // Model a plugin becoming unavailable after its configuration is already loaded.
        settings.updatePluginConfig(instanceID: absent) {
            $0.enabled = false
            $0.apiKey = "synthetic-plugin-key"
        }
        #expect(settings.configSnapshot.providerConfig(for: absent)?.apiKey == "synthetic-plugin-key")
        let before = settings.orderedProviders()
        #expect(!before.contains(absent))
        settings.moveVisibleProviders(before, fromOffsets: IndexSet(integer: 0), toOffset: before.count)

        #expect(settings.orderedProviders().last == before.first)
        #expect(settings.configSnapshot.providerConfig(for: absent)?.apiKey == "synthetic-plugin-key")
        #expect(settings.configSnapshot.providerConfig(for: absent)?.enabled == false)
        #expect(settings.configSnapshot.providers.count(where: { $0.id == absent }) == 1)
    }

    @Test
    func `settings links resolve their destination only when clicked`() async {
        var resolutions = 0
        let destination: () -> URL? = {
            resolutions += 1
            return nil
        }
        let action = ProviderSettingsActionDescriptor.openURL(id: "fixture", title: "Fixture", url: destination())
        #expect(resolutions == 0)
        await action.perform()
        #expect(resolutions == 1)
    }

    @Test
    func `cookie pickers write only their provider and keep subtitles live`() throws {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let providers: [UsageProvider] = [
            .abacus, .alibaba, .alibabatokenplan, .amp, .augment, .claude, .codex, .commandcode,
            .copilot, .cursor, .devin, .factory, .grok, .kimi, .longcat, .manus, .mimo, .minimax,
            .mistral, .notion, .ollama, .opencode, .opencodego, .perplexity, .qoder, .qwencloud,
            .museai, .parallel, .raycast, .stepfun, .t3chat, .typesafe, .venice, .windsurf, .zoommate,
        ]
        for provider in providers {
            let context = ProviderSettingsContext(
                provider: provider,
                settings: settings,
                store: store,
                statusText: { _ in nil },
                setStatusText: { _, _ in })
            let implementation = try #require(ProviderCatalog.implementation(for: provider))
            let picker = try #require(implementation.settingsPickers(context: context)
                .first { $0.id.hasSuffix("cookie-source") })
            let otherSources = providers.filter { $0 != provider }
                .map { settings.providerConfig(for: $0)?.cookieSource }

            picker.binding.wrappedValue = "auto"
            let automaticText = picker.dynamicSubtitle?()
            picker.binding.wrappedValue = "manual"
            #expect(settings.providerConfig(for: provider)?.cookieSource == .manual)
            #expect(picker.binding.wrappedValue == "manual")
            #expect(picker.dynamicSubtitle?() != automaticText)
            picker.binding.wrappedValue = "unknown"
            #expect(settings.providerConfig(for: provider)?.cookieSource == .auto)
            #expect(picker.dynamicSubtitle?() == automaticText)
            #expect(providers.filter { $0 != provider }.map { settings.providerConfig(for: $0)?.cookieSource }
                == otherSources)
        }
    }

    @Test
    func `alibaba coding plan cookie picker offers and persists off`() throws {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        defer { settings.debugDisableKeychainAccess = false }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let context = ProviderSettingsContext(
            provider: .alibaba,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in })
        let implementation = try #require(ProviderCatalog.implementation(for: .alibaba))
        let picker = try #require(implementation.settingsPickers(context: context)
            .first { $0.id == "alibaba-coding-plan-cookie-source" })

        #expect(picker.options.map(\.id) == ["auto", "manual", "off"])

        picker.binding.wrappedValue = "off"
        #expect(settings.providerConfig(for: .alibaba)?.cookieSource == .off)
        #expect(settings.alibabaCodingPlanCookieSource == .off)
        #expect(picker.binding.wrappedValue == "off")
        #expect(picker.dynamicSubtitle?() == L("%@ cookies are disabled.", "Alibaba"))
        #expect(store.makeFetchContext(provider: .alibaba, override: nil).settings?.alibaba?.cookieSource == .off)

        settings.debugDisableKeychainAccess = true
        let keychainDisabledPicker = try #require(implementation.settingsPickers(context: context)
            .first { $0.id == "alibaba-coding-plan-cookie-source" })
        #expect(keychainDisabledPicker.options.map(\.id) == ["manual", "off"])
        #expect(settings.alibabaCodingPlanCookieSource == .off)
        #expect(keychainDisabledPicker.dynamicSubtitle?() == L("%@ cookies are disabled.", "Alibaba"))
    }

    @Test
    func `standard app cookie sections preserve configured modes and empty headers`() throws {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        defer { settings.debugDisableKeychainAccess = false }
        let providers: [UsageProvider] = [
            .abacus, .amp, .augment, .commandcode, .cursor, .factory, .kimi, .longcat,
            .manus, .mimo, .mistral, .museai, .ollama, .parallel, .perplexity, .qoder, .qwencloud, .raycast, .t3chat,
            .typesafe, .venice, .zoommate,
        ]
        for provider in providers {
            let implementation = try #require(ProviderCatalog.implementation(for: provider))
            let registration = ProviderDescriptorRegistry.descriptor(for: provider).settingsSection
            for header in ["", "session=fixture"] {
                settings[providerConfig: provider, field: .cookieHeader] = header
                for mode in [ProviderCookieSource.auto, .manual, .off] {
                    settings.setCookieSource(mode, provider: provider)
                    for keychainDisabled in [false, true] {
                        settings.debugDisableKeychainAccess = keychainDisabled
                        let contribution = try #require(implementation.settingsSnapshot(context: .init(
                            settings: settings,
                            tokenOverride: nil)))
                        #expect(registration.accepts(contribution))
                        let cookie = try #require(registration
                            .cookieSettings(from: .init(contributions: [contribution])))
                        #expect(cookie.cookieSource == (keychainDisabled && mode != .off ? .manual : mode))
                        #expect(cookie.manualCookieHeader == header)
                    }
                }
            }
        }
    }

    @Test
    func `standard app cookie sections keep account overrides scoped and normalized`() {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        settings[providerConfig: .manus, field: .cookieHeader] = "session_id=configured"
        settings.miMoCookieHeader = "mimo=configured"
        let account = ProviderTokenAccount(id: UUID(), label: "Fixture", token: "override", addedAt: 0, lastUsed: nil)
        let snapshot = ProviderRegistry.makeSettingsSnapshot(
            provider: .manus,
            settings: settings,
            tokenOverride: TokenAccountOverride(provider: .manus, account: account))
        let otherSnapshot = ProviderRegistry.makeSettingsSnapshot(
            provider: .mimo,
            settings: settings,
            tokenOverride: TokenAccountOverride(provider: .manus, account: account))

        #expect(snapshot.manus?.cookieSource == .manual)
        #expect(snapshot.manus?.manualCookieHeader == "session_id=override")
        #expect(otherSnapshot.mimo?.cookieSource == .auto)
        #expect(otherSnapshot.mimo?.manualCookieHeader == "mimo=configured")
        #expect(settings[providerConfig: .manus, field: .cookieHeader] == "session_id=configured")
        #expect(settings.tokenAccounts(for: .manus).isEmpty)

        #expect(TokenAccountSupportCatalog.support(for: .qwencloud) == nil)
        settings.qwenCloudCookieHeader = "qwen=configured"
        let unsupportedOverride = ProviderRegistry.makeSettingsSnapshot(
            provider: .qwencloud,
            settings: settings,
            tokenOverride: TokenAccountOverride(provider: .qwencloud, account: account))
        #expect(unsupportedOverride.qwenCloud?.cookieSource == .auto)
        #expect(unsupportedOverride.qwenCloud?.manualCookieHeader == "qwen=configured")

        #expect(TokenAccountSupportCatalog.support(for: .raycast) == nil)
        settings.setCookieSource(.manual, provider: .raycast)
        settings[providerConfig: .raycast, field: .cookieHeader] = "__raycast_session=configured"
        let raycastOverride = ProviderRegistry.makeSettingsSnapshot(
            provider: .raycast,
            settings: settings,
            tokenOverride: TokenAccountOverride(provider: .raycast, account: account))
        #expect(raycastOverride.raycast?.cookieSource == .manual)
        #expect(raycastOverride.raycast?.manualCookieHeader == "__raycast_session=configured")
    }
}
