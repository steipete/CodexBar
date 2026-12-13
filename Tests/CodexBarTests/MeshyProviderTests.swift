import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct MeshyProviderTests {
    @Test
    func `Meshy is an opt in balance provider using the shared API key field`() throws {
        let descriptor = MeshyProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.balanceOnly)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(ProviderSelection(argument: "meshy")?.asList == [.meshy])

        let config = ProviderConfig(id: .meshy, apiKey: "meshy_fixture")
        #expect(descriptor.credentials?.applyConfig(base: [:], config: config)["MESHY_API_KEY"] == "meshy_fixture")
        let values = try #require(MeshyProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["MESHY_API_KEY": "meshy_fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(MeshyProviderDescriptor.diagnosticMessages))
        #expect(values.settings["CLIENT_VERSION"]?.isEmpty == false)

        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "MeshyProviderTests")
        let implementation = try #require(ProviderCatalog.implementation(for: .meshy))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .meshy))
        #expect(fields.map(\.id) == ["meshy-api-key"])
        #expect(fields.map(\.kind) == [.secure])
        fields[0].binding.wrappedValue = "meshy_fixture"
        #expect(fixture.settings.providerConfig(for: .meshy)?.apiKey == "meshy_fixture")
    }
}
