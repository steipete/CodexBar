import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
struct OMPPassProviderTests {
    @Test
    func `OMP Pass is opt in and stores its key in the shared API key field`() throws {
        let descriptor = OMPPassProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(ProviderSelection(argument: "omppass")?.asList == [.omppass])
        #expect(ProviderSelection(argument: "stencil")?.asList == [.omppass])

        let values = try #require(OMPPassProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["STENCIL_API_KEY": "omp-fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(OMPPassProviderDescriptor.diagnosticMessages))

        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "OMPPassProviderTests-field")
        let implementation = try #require(ProviderCatalog.implementation(for: .omppass))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .omppass))
        #expect(fields.map(\.id) == ["omppass-api-key"])
        fields[0].binding.wrappedValue = "omp-fixture"
        #expect(fixture.settings.providerConfig(for: .omppass)?.apiKey == "omp-fixture")
    }

    @Test
    func `saved accounts alone make the provider available`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "OMPPassProviderTests-accounts")
        let settings = fixture.settings
        let implementation = try #require(ProviderCatalog.implementation(for: .omppass))
        let context = ProviderAvailabilityContext(provider: .omppass, settings: settings, environment: [:])
        #expect(!implementation.isAvailable(context: context))

        settings.addTokenAccount(provider: .omppass, label: "Personal", token: "omp-personal")
        settings.addTokenAccount(provider: .omppass, label: "Work", token: "omp-work")

        #expect(settings.tokenAccounts(for: .omppass).map(\.label) == ["Personal", "Work"])
        #expect(implementation.isAvailable(context: context))
    }

    @Test
    func `each selected account sends only its own key`() async throws {
        for token in ["omp-personal", "omp-work"] {
            let environment = ProviderEnvironmentResolver.resolve(
                base: ["STENCIL_API_KEY": "omp-ambient"],
                provider: .omppass,
                config: ProviderConfig(id: .omppass, apiKey: "omp-config"),
                selectedAccount: ProviderTokenAccount(
                    id: UUID(), label: token, token: token, addedAt: 0, lastUsed: nil))
            let strategy = OMPPassProviderDescriptor.spec.makeStrategy(
                transport: ProviderHTTPTransportHandler { request in
                    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
                    let url = try #require(request.url)
                    let response = try #require(HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                    let body = #"{"plan":{"status":"active"},"windows":{"weekly7d":{"usedFraction":0.25}}}"#
                    return (Data(body.utf8), response)
                })
            let result = try await strategy.fetch(ProviderCutoverTestSupport.context(environment: environment))
            #expect(result.usage.secondary?.usedPercent == 25)
        }
    }
}
