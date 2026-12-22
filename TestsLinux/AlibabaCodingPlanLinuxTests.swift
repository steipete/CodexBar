import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct AlibabaCodingPlanLinuxTests {
    @Test
    func `manual cookie header passes the Linux web support gate`() async {
        let manual = ProviderSettingsSnapshot.make(
            alibaba: .init(cookieSource: .manual, manualCookieHeader: "login_aliyunid_ticket=fixture"))
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .alibaba, settings: manual))
        }
    }

    @Test
    func `environment cookie passes the Linux web support gate unless cookies are off`() async {
        let env = [AlibabaCodingPlanSettingsReader.cookieHeaderKey: "login_aliyunid_ticket=fixture"]
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .alibaba, environment: env))
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode,
                provider: .alibaba,
                environment: env,
                settings: ProviderSettingsSnapshot.make(
                    alibaba: .init(cookieSource: .off, manualCookieHeader: nil))))
        }
    }

    @Test
    func `auto without an explicit cookie or API key still requires web support`() async {
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .alibaba, environment: [:]))
        }
    }
}
