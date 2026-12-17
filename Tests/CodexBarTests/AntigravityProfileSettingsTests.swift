import Testing
@testable import CodexBar
@testable import CodexBarCore

extension ProviderSettingsDescriptorTests {
    @Test
    func `antigravity profile directories default empty and persist add remove edits`() throws {
        let suite = "ProviderSettingsDescriptorTests-antigravity-profile-homes"
        let fixture = try self.makeSettingsFixture(suite: suite)
        let context = fixture.settingsContext(provider: .antigravity)
        let implementation = AntigravityProviderImplementation()
        let descriptor = try #require(implementation.settingsDirectoryLists(context: context).first)
        #expect(descriptor.title == "Additional Gemini profile homes")
        #expect(descriptor.binding.wrappedValue.isEmpty)
        #expect(fixture.settings.providerConfig(for: .antigravity)?.antigravityAdditionalProfileHomes == nil)
        let homes = ["/Synthetic/Profiles/Work/.gemini", "/Synthetic/Profiles/Personal/.gemini"]
        descriptor.binding.wrappedValue = homes
        let persisted = try #require(try testConfigStore(suiteName: suite, reset: false).load())
        #expect(persisted.providerConfig(for: .antigravity)?.antigravityAdditionalProfileHomes == homes)
        #expect(persisted.providerConfig(for: .gemini)?.antigravityAdditionalProfileHomes == nil)
        descriptor.binding.wrappedValue.removeFirst()
        #expect(fixture.settings.antigravityAdditionalProfileHomes == [homes[1]])
        descriptor.binding.wrappedValue = []
        let cleared = try #require(try testConfigStore(suiteName: suite, reset: false).load())
        #expect(cleared.providerConfig(for: .antigravity)?.antigravityAdditionalProfileHomes == [])
    }

    @Test
    func `antigravity profile home help names gemini and T3 Code folders in every language`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-antigravity-profile-help")
        let context = fixture.settingsContext(provider: .antigravity)
        let implementation = AntigravityProviderImplementation()
        let descriptor = try #require(implementation.settingsDirectoryLists(context: context).first)
        for language in AppLanguage.allCases where language != .system {
            let help = L(descriptor.subtitle, language: language.rawValue)
            #expect(help.contains(".gemini"), "\(language.rawValue)")
            #expect(help.contains("antigravity-acp"), "\(language.rawValue)")
        }
    }
}
