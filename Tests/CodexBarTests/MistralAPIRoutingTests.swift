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
        #expect(ProviderTokenResolver.token(for: .mistral, environment: environment) == "fixture-mistral-key")
    }
}
