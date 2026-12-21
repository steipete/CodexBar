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
}
