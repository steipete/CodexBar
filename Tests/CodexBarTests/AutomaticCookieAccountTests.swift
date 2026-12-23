import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct AutomaticCookieAccountTests {
    @Test
    func `automatic restores StepFun login and MiniMax API key in app and CLI`() throws {
        let settings = testSettingsStore(suiteName: #function)
        settings.updateProviderConfig(provider: .stepfun) {
            $0.apiKey = "fixture"
            $0.stepfunPassword = "fixture-password"
        }
        settings.minimaxAPIToken = "sk-cp-fixture"
        for provider in [UsageProvider.stepfun, .minimax] {
            settings.addTokenAccount(provider: provider, label: "Saved", token: "session=fixture")
            #expect(settings.providerConfig(for: provider)?.cookieSource == .manual)
            settings.setCookieSource(.auto, provider: provider)
            #expect(settings.effectiveSelectedTokenAccount(for: provider) == nil)
            let cli = try TokenAccountCLIContext(
                selection: .init(label: nil, index: nil, allAccounts: false),
                config: settings.configSnapshot,
                verbose: false,
                baseEnvironment: [:])
            #expect(try cli.resolvedAccounts(for: provider).isEmpty)
            let selected = try TokenAccountCLIContext(
                selection: .init(label: "Saved", index: nil, allAccounts: false),
                config: settings.configSnapshot,
                verbose: false,
                baseEnvironment: [:])
            #expect(try selected.resolvedAccounts(for: provider).first?.label == "Saved")
            let snapshot = try #require(cli.settingsSnapshot(for: provider, account: nil))
            if provider == .stepfun {
                #expect(snapshot.stepfun?.cookieSource == .auto)
                #expect(snapshot.stepfun?.password == "fixture-password")
            } else {
                #expect(snapshot.minimax?.cookieSource == .auto)
            }
        }
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).cookieSource == .auto)
        let environment = ProviderRegistry.makeEnvironment(
            base: [:], provider: .minimax, settings: settings, tokenOverride: nil)
        #expect(environment["MINIMAX_API_KEY"] == "sk-cp-fixture")
    }

    @Test
    func `Automatic leaves a stored Claude session out of the runtime snapshot`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.addTokenAccount(provider: .claude, label: "Saved", token: "sessionKey=fixture")
        settings.claudeCookieSource = .auto
        let snapshot = settings.claudeSettingsSnapshot(tokenOverride: nil)
        #expect(snapshot.cookieSource == .auto)
        #expect(snapshot.manualCookieHeader?.isEmpty != false)
    }

    @Test
    func `omitted cookie source retains saved account and explicit selection restores Manual`() throws {
        let settings = testSettingsStore(suiteName: #function)
        settings.addTokenAccount(provider: .stepfun, label: "Saved", token: "Oasis-Token=fixture")
        settings.updateProviderConfig(provider: .stepfun) { $0.cookieSource = nil }
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).cookieSource == .manual)
        let cli = try TokenAccountCLIContext(
            selection: .init(label: nil, index: nil, allAccounts: false),
            config: settings.configSnapshot,
            verbose: false,
            baseEnvironment: [:])
        #expect(try cli.resolvedAccounts(for: .stepfun).first?.label == "Saved")
        settings.stepfunCookieSource = .auto
        settings.setActiveTokenAccountIndex(0, for: .stepfun)
        #expect(settings.stepfunCookieSource == .manual)
        #expect(settings.effectiveSelectedTokenAccount(for: .stepfun)?.label == "Saved")
    }

    @Test
    func `Automatic preserves non-cookie credentials in mixed lists`() throws {
        let settings = testSettingsStore(suiteName: #function)
        for (provider, token, directory) in [
            (UsageProvider.claude, "sk-ant-oat-fixture", nil as String?),
            (.claude, "sk-ant-admin-fixture", nil),
            (.claude, "directory", "/synthetic/claude"),
            (.opencodego, "fixture-api-key", nil),
            (.deepseek, "fixture-api-key", nil),
        ] {
            settings.addTokenAccount(
                provider: provider,
                label: "Active",
                token: token,
                claudeConfigDirectory: directory)
            settings.setCookieSource(.auto, provider: provider)
            #expect(settings.effectiveSelectedTokenAccount(for: provider)?.token == token)
            let cli = try TokenAccountCLIContext(
                selection: .init(label: nil, index: nil, allAccounts: false),
                config: settings.configSnapshot,
                verbose: false,
                baseEnvironment: [:])
            #expect(try cli.resolvedAccounts(for: provider).first?.token == token)
        }
    }
}
