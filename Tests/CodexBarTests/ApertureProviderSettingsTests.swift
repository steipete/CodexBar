import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ApertureProviderSettingsTests {
    @Test
    func `Aperture settings and dashboard use the same validated endpoint`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "PluginSpec-aperture")
        let implementation = try #require(ProviderCatalog.implementation(for: .aperture))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .aperture))
        #expect(fields.map(\.id) == ["aperture-base-url"])
        let endpoint = try #require(fields.first)
        let context = ProviderAvailabilityContext(provider: .aperture, settings: fixture.settings, environment: [:])
        #expect(!implementation.isAvailable(context: context))
        #expect(implementation.dashboardURL(settings: fixture.settings, environment: [:]) == nil)
        endpoint.binding.wrappedValue = "https://fixture.example.com"
        #expect(implementation.isAvailable(context: context))
        #expect(implementation.dashboardURL(settings: fixture.settings, environment: [:])?.absoluteString ==
            "https://fixture.example.com")
        endpoint.binding.wrappedValue = "http://fixture.example.com"
        #expect(!implementation.isAvailable(context: context))
        #expect(implementation.dashboardURL(settings: fixture.settings, environment: [:]) == nil)
    }
}
