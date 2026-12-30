import Foundation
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

    @Test
    func `Scoped platform token paired with API key works with swift-crypto on Linux`() async throws {
        let accountID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")
        let envScope = try #require(DeepSeekSettingsReader.profileScope(
            selectedTokenAccountID: nil,
            apiKey: "synthetic-api-key"))
        let accountScope = try #require(DeepSeekSettingsReader.profileScope(
            selectedTokenAccountID: accountID,
            apiKey: "synthetic-api-key"))
        let otherKeyScope = try #require(DeepSeekSettingsReader.profileScope(
            selectedTokenAccountID: nil,
            apiKey: "other-api-key"))

        #expect(envScope.hasPrefix("v1:"))
        #expect(envScope.count == 67)
        #expect(envScope != accountScope)
        #expect(envScope != otherKeyScope)

        let environment = [
            "DEEPSEEK_API_KEY": "synthetic-api-key",
            "DEEPSEEK_PLATFORM_TOKEN": "scoped-platform-token",
            DeepSeekSettingsReader.profileScopeEnvironmentKey: envScope,
        ]
        #expect(DeepSeekSettingsReader.scopedPlatformToken(
            environment: environment,
            selectedTokenAccountID: nil,
            apiKey: "synthetic-api-key") == "scoped-platform-token")
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .deepseek,
            environment: environment))

        let owner = try #require(DeepSeekPlatformBalanceOwner(
            profileID: "chrome:Default",
            token: "scoped-platform-token"))
        #expect(owner.profileID == "chrome:Default")
        #expect(owner.tokenDigest.count == 64)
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
