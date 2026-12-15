import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct FluenceProviderDescriptorTests {
    @Test
    func `metadata declares Fluence dashboard capabilities and alias`() {
        let descriptor = FluenceProviderDescriptor.descriptor
        #expect(descriptor.id == .fluence)
        #expect(descriptor.metadata.displayName == "Fluence")
        #expect(descriptor.metadata.dashboardURL == "https://inference.fluence.cloud/app/usage")
        #expect(descriptor.metadata.statusLinkURL == nil)
        #expect(descriptor.metadata.sessionLabel == "Month")
        #expect(descriptor.metadata.supportsCredits)
        #expect(descriptor.metadata.widgetSelectable)
        #expect(descriptor.cli.aliases == ["fl"])
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.branding.iconResourceName == "ProviderIcon-fluence")
    }

    @Test
    @MainActor
    func `settings fields bind required key and optional hosted endpoint`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function)
        let implementation = FluenceProviderImplementation()
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .fluence))
        #expect(fields.map(\.id) == ["fluence-api-key", "fluence-api-url"])
        #expect(fields.first?.kind == .secure)
        #expect(fields.first?.placeholder == "fl-...")
        #expect(fields.last?.kind == .plain)
        #expect(!implementation.isAvailable(context: .init(
            provider: .fluence, settings: fixture.settings, environment: [:])))
        #expect(implementation.isAvailable(context: .init(
            provider: .fluence, settings: fixture.settings, environment: ["FLUENCE_API_KEY": "fixture-env"])))
        #expect(!implementation.isAvailable(context: .init(
            provider: .fluence, settings: fixture.settings, environment: ["FLUENCE_API_KEY": " \n "])))
        fields.first?.binding.wrappedValue = "fixture-config"
        #expect(implementation.isAvailable(context: .init(
            provider: .fluence, settings: fixture.settings, environment: [:])))
        #expect(fixture.settings.providerConfig(for: .fluence)?.sanitizedAPIKey == "fixture-config")
    }

    @Test
    func `script values keep token secret and normalize HTTPS endpoint`() throws {
        #expect(FluenceProviderDescriptor.scriptValues(environment: [:]) == nil)
        let values = try #require(FluenceProviderDescriptor.scriptValues(environment: [
            "FLUENCE_API_KEY": " fixture-key ", "FLUENCE_API_URL": "proxy.example/v1",
        ]))
        #expect(values.settings == ["FLUENCE_API_URL": "https://proxy.example/v1"])
        #expect(values.secrets == ["FLUENCE_API_KEY": "fixture-key"])
        #expect(FluenceSettingsReader.apiURL(environment: [:]).absoluteString == "https://api.fluence.cloud/v1")
        #expect(throws: FluenceSettingsError.invalidEndpointOverride("FLUENCE_API_URL")) {
            try FluenceSettingsReader.validateEndpointOverrides(environment: [
                "FLUENCE_API_URL": "http://proxy.example/v1",
            ])
        }
        let config = ProviderConfig(id: .fluence, apiKey: "fixture-saved", enterpriseHost: "proxy.example/v1")
        let environment = ProviderConfigEnvironment.applyAPIKeyOverride(base: [:], provider: .fluence, config: config)
        #expect(environment["FLUENCE_API_KEY"] == "fixture-saved")
        #expect(environment["FLUENCE_API_URL"] == "proxy.example/v1")
        let invalid = ProviderConfig(id: .fluence, enterpriseHost: "http://proxy.example/v1")
        let issues = FluenceProviderDescriptor.descriptor.credentials?.validateConfig(invalid)
        #expect(issues?.first?.code == "invalid_enterprise_host")
    }

    @Test(arguments: [CodexBarCore.ProviderRuntime.app, .cli])
    func `missing key remains an actionable strategy failure`(runtime: CodexBarCore.ProviderRuntime) async {
        let outcome = await FluenceProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
            context: ProviderCutoverTestSupport.context(environment: [:], runtime: runtime), provider: .fluence)
        switch outcome.result {
        case .success: Issue.record("Missing credentials unexpectedly fetched usage")
        case let .failure(error):
            #expect((error as? ProviderFetchClassifiedError)?.kind == .missingCredential)
            #expect(error.localizedDescription.contains("FLUENCE_API_KEY"))
        }
        #expect(outcome.attempts.count == 1)
    }

    @Test(arguments: [CodexBarCore.ProviderRuntime.app, .cli])
    func `invalid endpoint is rejected before network access`(runtime: CodexBarCore.ProviderRuntime) async {
        let outcome = await FluenceProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
            context: ProviderCutoverTestSupport.context(environment: [
                "FLUENCE_API_KEY": "fixture-key", "FLUENCE_API_URL": "http://proxy.example/v1",
            ], runtime: runtime), provider: .fluence)
        switch outcome.result {
        case .success: Issue.record("Invalid endpoint unexpectedly fetched usage")
        case let .failure(error):
            #expect((error as? FluenceSettingsError) == .invalidEndpointOverride("FLUENCE_API_URL"))
        }
    }
}
