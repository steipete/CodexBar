import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct DeepSeekSourceModeTests {
    @Test
    func `Auto with an API key passes the Linux web support gate`() async {
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto, provider: .deepseek, environment: ["DEEPSEEK_API_KEY": "synthetic-api-key"]))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto, provider: .deepseek, environment: ["DEEPSEEK_KEY": "synthetic-api-key"]))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto, provider: .deepseek, environment: [:]))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .auto, provider: .deepseek, environment: ["DEEPSEEK_API_KEY": " \n "]))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web, provider: .deepseek, environment: ["DEEPSEEK_API_KEY": "synthetic-api-key"]))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.api, provider: .deepseek, environment: [:]))
    }

    @Test
    func `Platform token passes the Linux web support gate in auto and web modes`() async {
        for key in DeepSeekSettingsReader.platformTokenEnvironmentKeys {
            for mode: ProviderSourceMode in [.auto, .web] {
                #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: .deepseek, environment: [key: "synthetic-platform-token"]))
            }
        }
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .deepseek,
            environment: [
                "DEEPSEEK_API_KEY": "synthetic-api-key",
                "DEEPSEEK_PLATFORM_TOKEN": "unscoped-platform-token",
            ]))
    }
}

extension CodexBarCLI {
    static func sourceModeRequiresWebSupport(
        _ sourceMode: ProviderSourceMode,
        provider: UsageProvider,
        environment: [String: String]? = nil,
        settings: ProviderSettingsSnapshot? = nil) async -> Bool
    {
        let env = environment ?? [:]
        let browserDetection = BrowserDetection(cacheTTL: 0)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: sourceMode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: settings,
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
        return await self.sourceModeRequiresWebSupport(provider: provider, context: context)
    }
}
