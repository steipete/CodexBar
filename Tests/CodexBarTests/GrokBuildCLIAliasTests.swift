import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct GrokBuildCLIAliasTests {
    @Test(arguments: ["cursor", "grok-build", "grokbuild", "GROK-BUILD", "GrokBuild"])
    func `Grok Build CLI names select the cursor provider`(name: String) {
        #expect(ProviderSelection(argument: name)?.asList == [.cursor])
    }

    @Test
    func `Grok Build aliases do not change the provider id or CLI name`() {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .cursor)
        #expect(UsageProvider.cursor.rawValue == "cursor")
        #expect(descriptor.cli.name == "cursor")
        #expect(descriptor.cli.aliases == ["grok-build", "grokbuild"])
        #expect(ProviderDescriptorRegistry.cliNameMap["grok-build"] == .cursor)
        #expect(ProviderDescriptorRegistry.cliNameMap["grokbuild"] == .cursor)
    }

    @Test
    func `Grok Build aliases stay separate from the Grok provider`() {
        #expect(ProviderSelection(argument: "grok")?.asList == [.grok])
        #expect(ProviderSelection(argument: "grok-build")?.asList != [.grok])
    }

    @Test(arguments: ["grok-build", "Grok Build", "cursor"])
    func `provider search finds Grok Build by alias, name, and id`(query: String) {
        #expect(ProvidersPane.filteredProviders(
            [.codex, .cursor],
            query: query,
            displayName: { ProviderDescriptorRegistry.descriptor(for: $0).metadata.displayName }) == [.cursor])
    }
}
