import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct SiliconFlowLinuxTests {
    @Test
    func `auto mode uses API only and passes the Linux web support gate without an API key`() async {
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto, provider: .siliconflow, environment: [:]))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .api, provider: .siliconflow, environment: [:]))
    }

    @Test
    func `explicit web mode requires macOS unless manual cookies are configured`() async {
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web, provider: .siliconflow, environment: [:]))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .siliconflow,
            settings: ProviderSettingsSnapshot.make(
                CookieProviderSettings(cookieSource: .manual, manualCookieHeader: "a=b"),
                for: SiliconFlowProviderSettingsKey.self)))
    }
}
