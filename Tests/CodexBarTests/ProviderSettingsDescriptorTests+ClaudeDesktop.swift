import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension ProviderSettingsDescriptorTests {
    @Test
    func `Claude explains background reuse only for CLI and Auto`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-claude-reuse")
        let context = fixture.settingsContext(provider: .claude)
        let picker = try #require(ClaudeProviderImplementation().settingsPickers(context: context).first {
            $0.id == "claude-usage-source"
        })
        let minutes = Int(ClaudeCLIUsageSpawnThrottle.minimumBackgroundSpawnInterval / 60)
        let caption = L("claude_cli_refresh_caption", language: "en")
        #expect(caption.contains("\(minutes) minutes"))
        #expect(caption.contains("Refresh"))
        for source in ClaudeUsageDataSource.allCases {
            fixture.settings.claudeUsageDataSource = source
            let subtitle = picker.dynamicSubtitle?() ?? picker.subtitle
            let usesCLI = source == .cli || source == .auto
            #expect(subtitle.contains(L("claude_cli_refresh_caption")) == usesCLI)
        }
    }

    @Test
    func `Claude desktop cookie source defaults off and persists independently of credentials`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-claude-desktop")
        let context = fixture.settingsContext(provider: .claude)
        let toggle = try #require(ClaudeProviderImplementation().settingsToggles(context: context).first {
            $0.id == "claude-desktop-cookies"
        })
        #expect(!toggle.binding.wrappedValue)
        toggle.binding.wrappedValue = true
        let picker = try #require(ClaudeProviderImplementation().settingsPickers(context: context).first {
            $0.id == "claude-cookie-source"
        })
        #expect(picker.trailingText?() == L("Claude desktop app"))
        #expect(fixture.settings.configSnapshot.providerConfig(for: .claude)?.claudeDesktopCookiesEnabled == true)
        #expect(fixture.settings.claudeSettingsSnapshot(tokenOverride: nil).desktopCookiesEnabled)
        let config = try #require(fixture.settings.configSnapshot.providerConfig(for: .claude))
        let decoded = try JSONDecoder().decode(ProviderConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.claudeDesktopCookiesEnabled == true)
        let contribution = try #require(ClaudeProviderDescriptor.descriptor.settingsSection.credentialContribution(
            context: ProviderCredentialSettingsContext(config: config, account: nil)))
        #expect(ProviderSettingsSnapshot(contributions: [contribution]).claude?.desktopCookiesEnabled == true)
    }
}
