import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct StepFunCredentialAndAvailabilityTests {
    @Test
    func `browser support exemption allows Linux CLI for auto and web modes`() async {
        let cli = StepFunProviderDescriptor.descriptor.cli
        #expect(cli.isBrowserSupportExempt(sourceMode: .auto, environment: ["STEPFUN_TOKEN": "tok"], settings: nil))
        #expect(cli.isBrowserSupportExempt(sourceMode: .web, environment: ["STEPFUN_TOKEN": "tok"], settings: nil))
        #expect(cli.isBrowserSupportExempt(sourceMode: .auto, environment: [:], settings: nil))

        let env = ["STEPFUN_TOKEN": "tok"]
        let browserDetection = BrowserDetection(cacheTTL: 0)
        for sourceMode: ProviderSourceMode in [.auto, .web] {
            let context = ProviderFetchContext(
                runtime: .cli,
                sourceMode: sourceMode,
                includeCredits: false,
                includeOptionalUsage: false,
                webTimeout: 5,
                webDebugDumpHTML: false,
                verbose: false,
                env: env,
                settings: nil,
                fetcher: UsageFetcher(environment: env),
                claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection, environment: env),
                browserDetection: browserDetection)
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(provider: .stepfun, context: context) == false)
        }
    }

    @Test
    func `environment STEPFUN_TOKEN is normalized like manual and cached tokens`() async throws {
        let env = ["STEPFUN_TOKEN": "Oasis-Token=jwt-payload-token; Oasis-Webid=ignored-id"]
        let browserDetection = BrowserDetection(cacheTTL: 0)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .web,
            includeCredits: false,
            includeOptionalUsage: false,
            webTimeout: 5,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: .make(stepfun: .init(cookieSource: .auto, manualToken: "", username: "", password: "")),
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection, environment: env),
            browserDetection: browserDetection)

        let resolved = try #require(await StepFunWebFetchStrategy.configuredToken(context))
        #expect(resolved.source == StepFunWebFetchStrategy.TokenSource.environmentToken)
        #expect(resolved.token == "jwt-payload-token")
    }

    @Test
    @MainActor
    func `availability honors cookieSource off and token-account-only setups`() {
        let suite = "StepFunCredentialAndAvailabilityTests-\(UUID().uuidString)"
        let settings = testSettingsStore(
            suiteName: suite,
            tokenAccountStore: InMemoryTokenAccountStore())
        let impl = StepFunProviderImplementation()

        settings.stepfunCookieSource = .off
        #expect(!impl.isAvailable(context: ProviderAvailabilityContext(
            provider: .stepfun,
            settings: settings,
            environment: ["STEPFUN_TOKEN": "env-tok"])))

        settings.stepfunCookieSource = .manual
        settings.stepfunToken = ""
        #expect(!impl.isAvailable(context: ProviderAvailabilityContext(
            provider: .stepfun,
            settings: settings,
            environment: ["STEPFUN_TOKEN": "env-tok"])))

        settings.addTokenAccount(provider: .stepfun, label: "Main", token: "Oasis-Token=acct-tok")
        #expect(impl.isAvailable(context: ProviderAvailabilityContext(
            provider: .stepfun,
            settings: settings,
            environment: [:])))
    }
}
