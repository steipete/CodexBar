import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct AntigravitySourceAccountIsolationTests {
    @Test
    func `retired sources migrate to Auto without saved account attribution`() {
        let account = ProviderTokenAccount(
            id: UUID(), label: "retired@example.test", token: "synthetic-retired", addedAt: 0, lastUsed: nil)
        let config = CodexBarConfig(providers: [ProviderConfig(
            id: .antigravity,
            source: .oauth,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0))])
        let settings = testSettingsStore(
            suiteName: "AntigravitySourceAccountIsolationTests", userDefaults: InMemoryUserDefaults(), config: config)
        #expect(settings.antigravityUsageDataSource == .auto)
        #expect(settings.providerConfig(for: .antigravity)?.source == .auto)
        #expect(settings.providerConfig(for: .antigravity)?.tokenAccounts == nil)
        #expect(settings.effectiveSelectedTokenAccount(for: .antigravity) == nil)
        #expect(TokenAccountSupportCatalog.support(for: .antigravity) == nil)
        let environment = ProviderRegistry.makeEnvironment(
            base: [:], provider: .antigravity, settings: settings, tokenOverride: nil)
        #expect(environment["ANTIGRAVITY_OAUTH_CREDENTIALS_JSON"] == nil)
        var cliConfig = ProviderConfig(id: .antigravity, source: .cli)
        AntigravityProviderDescriptor.descriptor.normalizeConfig(&cliConfig)
        #expect(cliConfig.source == .auto)
        settings.antigravityUsageDataSource = .statusline
        #expect(settings.antigravityUsageDataSource == .statusline)
    }
}
