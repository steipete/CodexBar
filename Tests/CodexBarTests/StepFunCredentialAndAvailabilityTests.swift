import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct StepFunCredentialAndAvailabilityTests {
    @Test
    func `manual availability follows the selected token account and respects Off`() {
        let settings = testSettingsStore(suiteName: #function)
        let store = testUsageStore(settings: settings, fetcherEnvironment: [:], environmentBase: [:])
        settings.stepfunCookieSource = .manual
        settings.addTokenAccount(provider: .stepfun, label: "Main", token: "Oasis-Token=acct-tok")
        #expect(settings.stepfunToken.isEmpty)
        #expect(store.isProviderAvailable(.stepfun))
        settings.stepfunCookieSource = .off
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).cookieSource == .off)
        #expect(!store.isProviderAvailable(.stepfun))
    }

    @Test
    func `Off and empty Manual ignore environment credentials`() {
        let settings = testSettingsStore(suiteName: #function)
        let store = testUsageStore(
            settings: settings, fetcherEnvironment: [:], environmentBase: ["STEPFUN_TOKEN": "env-tok"])
        settings.stepfunCookieSource = .off
        #expect(!store.isProviderAvailable(.stepfun))
        settings.stepfunCookieSource = .manual
        #expect(!store.isProviderAvailable(.stepfun))
    }

    @Test
    func `clearing username clears saved password so it is never sent as manual Oasis-Token`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.stepfunUsername = "alice@example.com"
        settings.stepfunPassword = "secret-password"
        #expect(settings.stepfunPassword == "secret-password")

        settings.stepfunUsername = ""
        #expect(settings.stepfunPassword.isEmpty)

        settings.stepfunCookieSource = .manual
        let snapshot = settings.stepfunSettingsSnapshot(tokenOverride: nil)
        #expect(snapshot.manualToken.isEmpty)
        #expect(snapshot.password.isEmpty)
    }

    @Test
    func `password entered without username is never promoted to legacy manual token`() {
        var config = ProviderConfig(id: .stepfun, cookieSource: .manual)
        config.stepfunPassword = "secret-password"
        let resolved = StepFunProviderDescriptor.settings(.init(config: config, account: nil))
        #expect(resolved.manualToken.isEmpty)
        #expect(resolved.password.isEmpty)
    }

    @Test
    func `legacy session stays a token when switching to Auto and entering a username`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.updateProviderConfig(provider: .stepfun) {
            $0.cookieSource = .manual
            $0.cookieHeader = "legacy-session"
        }
        settings.stepfunCookieSource = .auto
        #expect(settings.stepfunPassword.isEmpty)
        settings.stepfunUsername = "user@example.invalid"
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).password.isEmpty)
        settings.stepfunCookieSource = .manual
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).manualToken == "legacy-session")
    }

    @Test
    func `legacy manual token in cookieHeader does not leak into stepfunPassword`() {
        let config = ProviderConfig(
            id: .stepfun,
            cookieHeader: "legacy-oasis-token",
            cookieSource: .manual)
        #expect(config.stepfunPassword == nil)
        let resolved = StepFunProviderDescriptor.settings(.init(config: config, account: nil))
        #expect(resolved.manualToken == "legacy-oasis-token")
        #expect(resolved.password.isEmpty)
    }
}
