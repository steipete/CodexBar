import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct LongCatLinuxTests {
    @Test
    func `manual cookie header passes the Linux web support gate`() async {
        let manual = ProviderSettingsSnapshot.make(
            longcat: .init(cookieSource: .manual, manualCookieHeader: "passport_token=fixture"))
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .longcat, settings: manual))
        }
    }

    @Test
    func `environment manual cookie passes the Linux web support gate unless cookies are off`() async {
        let env = [LongCatSettingsReader.cookieHeaderKey: "passport_token=fixture"]
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .longcat, environment: env))
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode,
                provider: .longcat,
                environment: env,
                settings: ProviderSettingsSnapshot.make(
                    longcat: .init(cookieSource: .off, manualCookieHeader: nil))))
        }
    }

    @Test
    func `auto without an explicit cookie still requires web support`() async {
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .longcat, environment: [:]))
        }
    }
}
