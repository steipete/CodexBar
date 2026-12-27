import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct MistralAPIRoutingTests {
    @Test
    func `configured API source and saved cookie ownership agree`() throws {
        let settings = testSettingsStore(
            suiteName: "MistralAPIRoutingTests",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        settings.addTokenAccount(provider: .mistral, label: "Fixture", token: "ory_session_fixture=fixture")
        let account = try #require(settings.selectedTokenAccount(for: .mistral))
        let implementation = MistralProviderImplementation()
        let context = ProviderSourceModeContext(provider: .mistral, settings: settings)
        for mode in [ProviderSourceMode.auto, .api, .web] {
            settings.updateProviderConfig(provider: .mistral) { $0.source = mode }
            #expect(implementation.sourceMode(context: context) == mode)
            #expect(settings.effectiveSelectedTokenAccount(for: .mistral)?.id ==
                (mode == .api ? nil : account.id))
        }
        settings.updateProviderConfig(provider: .mistral) { $0.source = .api }
        settings.updateTokenAccount(provider: .mistral, accountID: account.id, label: "Renamed fixture")
        #expect(implementation.sourceMode(context: context) == .api)
        settings.setActiveTokenAccountIndex(0, for: .mistral)
        #expect(implementation.sourceMode(context: context) == .web)
        #expect(settings.effectiveSelectedTokenAccount(for: .mistral)?.id == account.id)
    }

    @Test
    func `config API keys are supported and projected through the credential adapter`() {
        let config = ProviderConfig(id: .mistral, apiKey: "fixture-mistral-key")
        #expect(ProviderConfigEnvironment.supportsAPIKeyOverride(for: .mistral))
        let environment = ProviderConfigEnvironment.applyAPIKeyOverride(
            base: [:], provider: .mistral, config: config)
        #expect(environment["MISTRAL_API_KEY"] == "fixture-mistral-key")
        #expect(environment[MistralVibeCredentialResolver.configuredAPIKeyEnvironmentKey] == "fixture-mistral-key")
        #expect(ProviderTokenResolver.token(for: .mistral, environment: environment) == "fixture-mistral-key")
        let apiOnlyConfig = CodexBarConfig(providers: [ProviderConfig(id: .mistral, source: .api, apiKey: nil)])
        #expect(!CodexBarConfigValidator.validate(apiOnlyConfig).contains {
            $0.provider == .mistral && $0.code == "api_key_missing"
        })
    }

    @Test
    func `settings UI exposes usage source picker cookie off option and API key field`() throws {
        let settings = testSettingsStore(
            suiteName: "MistralAPIRoutingTests.UI",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let implementation = MistralProviderImplementation()
        let context = ProviderSettingsContext(
            provider: .mistral,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in })

        let pickers = implementation.settingsPickers(context: context)
        let sourcePicker = try #require(pickers.first { $0.id == "mistral-usage-source" })
        #expect(sourcePicker.options.map(\.id) == ["auto", "api", "web"])
        let cookiePicker = try #require(pickers.first { $0.id == "mistral-cookie-source" })
        #expect(cookiePicker.options.map(\.id).contains(ProviderCookieSource.off.rawValue))

        let fields = implementation.settingsFields(context: context)
        let apiKeyField = try #require(fields.first { $0.id == "mistral-api-key" })
        let cookieHeaderField = try #require(fields.first { $0.id == "mistral-cookie-header" })

        #expect(apiKeyField.isVisible?() == true)
        settings.updateProviderConfig(provider: .mistral) { $0.source = .web }
        #expect(apiKeyField.isVisible?() == false)

        settings.mistralCookieSource = .manual
        settings.updateProviderConfig(provider: .mistral) { $0.source = .auto }
        #expect(cookieHeaderField.isVisible?() == true)
        settings.updateProviderConfig(provider: .mistral) { $0.source = .api }
        #expect(cookieHeaderField.isVisible?() == false)
    }
}
