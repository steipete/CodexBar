import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct MistralLinuxTests {
    @Test
    func `Mistral API key bypasses browser support only for API and auto sources`() async {
        let env = ["MISTRAL_API_KEY": "synthetic-key"]
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .mistral, environment: env))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.api, provider: .mistral, environment: env))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(.web, provider: .mistral, environment: env))
    }

    @Test(arguments: [ProviderSourceMode.auto, .web])
    func `Mistral manual cookie header does not require browser support`(sourceMode: ProviderSourceMode) async {
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            sourceMode,
            provider: .mistral,
            settings: ProviderSettingsSnapshot.make(
                mistral: .init(cookieSource: .manual, manualCookieHeader: "Cookie: ory_session_test=1; csrftoken=2"))))
    }

    @Test(arguments: [ProviderSourceMode.auto, .web], [ProviderCookieSource.auto, .off])
    func `Mistral nonmanual cookie sources still require browser support`(
        sourceMode: ProviderSourceMode,
        cookieSource: ProviderCookieSource) async
    {
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            sourceMode,
            provider: .mistral,
            settings: ProviderSettingsSnapshot.make(
                mistral: .init(cookieSource: cookieSource, manualCookieHeader: "ory_session_test=1"))))
    }

    @Test(arguments: [ProviderSourceMode.auto, .web], [nil, "  ", "Cookie: \"\""] as [String?])
    func `Mistral manual source without a normalized header still requires browser support`(
        sourceMode: ProviderSourceMode,
        header: String?) async
    {
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            sourceMode,
            provider: .mistral,
            settings: ProviderSettingsSnapshot.make(
                mistral: .init(cookieSource: .manual, manualCookieHeader: header))))
    }

    @Test(arguments: [ProviderSourceMode.auto, .web])
    func `Mistral missing settings still require browser support`(sourceMode: ProviderSourceMode) async {
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(sourceMode, provider: .mistral))
    }

    @Test
    func `Mistral manual cookies retain session validation and do not expose the header`() async {
        let header = "csrftoken=synthetic-private-value"
        let settings = ProviderSettingsSnapshot.make(
            mistral: .init(cookieSource: .manual, manualCookieHeader: header))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .mistral, settings: settings))
        let browserDetection = BrowserDetection(cacheTTL: 0)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: settings,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
        let outcome = await MistralProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
            context: context,
            provider: .mistral)
        #expect(outcome.attempts.map(\.strategyID) == ["mistral.api", "mistral.web"])
        #expect(outcome.attempts.map(\.wasAvailable) == [false, true])
        switch outcome.result {
        case .success:
            Issue.record("Expected a manual header without an ory_session cookie to fail before network access")
        case let .failure(error):
            #expect(error as? MistralSettingsError == .invalidCookie)
            #expect(!error.localizedDescription.contains("synthetic-private-value"))
        }
    }

    @Test(arguments: [ProviderSourceMode.auto, .web])
    func `Mistral Linux gate message names the API key setup`(sourceMode: ProviderSourceMode) {
        let message = CodexBarCLI.webUnsupportedMessage(
            provider: .mistral,
            context: Self.makeContext(sourceMode: sourceMode, settings: ProviderSettingsSnapshot.make()))
        #expect(message.contains("only supported on macOS"))
        #expect(message.contains("MISTRAL_API_KEY"))
        #expect(message.contains("cookieSource to manual"))
        // The CLI adds its own `Error: ` prefix when printing, so the message must not carry one.
        #expect(!message.hasPrefix("Error:"))
    }

    @Test
    func `Mistral Linux gate message points at the API source when a key is configured`() {
        let message = CodexBarCLI.webUnsupportedMessage(
            provider: .mistral,
            context: Self.makeContext(sourceMode: .web, environment: ["MISTRAL_API_KEY": "synthetic-key"]))
        #expect(message.contains("--source api"))
        #expect(!message.contains("Set MISTRAL_API_KEY"))
    }

    @Test
    func `Providers without a browserless setup keep the bare platform message`() {
        let message = CodexBarCLI.webUnsupportedMessage(
            provider: .claude,
            context: Self.makeContext(sourceMode: .web, settings: ProviderSettingsSnapshot.make()))
        #expect(message == "Selected source requires web support and is only supported on macOS.")
    }

    private static func makeContext(
        sourceMode: ProviderSourceMode,
        environment: [String: String] = [:],
        settings: ProviderSettingsSnapshot? = nil) -> ProviderFetchContext
    {
        let browserDetection = BrowserDetection(cacheTTL: 0)
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: sourceMode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: settings,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
    }
}
