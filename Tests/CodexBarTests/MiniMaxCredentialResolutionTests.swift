import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct MiniMaxCredentialResolutionTests {
    @Test
    func `environment cookie works with default auto settings and respects off and manual modes`() async {
        let env = ["MINIMAX_COOKIE": "HERTZ-SESSION=synthetic-session"]
        let autoContext = Self.makeContext(
            env: env,
            settings: .make(minimax: .init(cookieSource: .auto, manualCookieHeader: nil)))
        let offContext = Self.makeContext(
            env: env,
            settings: .make(minimax: .init(cookieSource: .off, manualCookieHeader: nil)))
        let emptyManualContext = Self.makeContext(
            env: env,
            settings: .make(minimax: .init(cookieSource: .manual, manualCookieHeader: nil)))
        let populatedManualContext = Self.makeContext(
            env: [:],
            settings: .make(minimax: .init(
                cookieSource: .manual,
                manualCookieHeader: "HERTZ-SESSION=manual-session")))

        let strategy = MiniMaxCodingPlanFetchStrategy()
        #expect(await strategy.isAvailable(autoContext) == true)
        #expect(await strategy.isAvailable(offContext) == false)
        #expect(await strategy.isAvailable(emptyManualContext) == false)
        #expect(await strategy.isAvailable(populatedManualContext) == true)
    }

    @Test
    func `configured apiKey overrides ambient MINIMAX_CODING_API_KEY`() throws {
        let credentials = try #require(MiniMaxProviderDescriptor.descriptor.credentials)
        let applied = credentials.applyConfig(
            base: ["MINIMAX_CODING_API_KEY": "sk-cp-ambient"],
            config: ProviderConfig(id: .minimax, apiKey: "sk-cp-saved"))

        #expect(MiniMaxAPISettingsReader.apiToken(environment: applied) == "sk-cp-saved")
        #expect(applied[MiniMaxAPISettingsReader.codingPlanAPITokenKey] == nil)

        let unchanged = credentials.applyConfig(
            base: ["MINIMAX_CODING_API_KEY": "sk-cp-ambient"],
            config: ProviderConfig(id: .minimax))
        #expect(MiniMaxAPISettingsReader.apiToken(environment: unchanged) == "sk-cp-ambient")
    }

    @Test
    func `browser support exemption allows manual and environment cookies on Linux CLI gate`() {
        let exempt = MiniMaxProviderDescriptor.descriptor.cli.browserSupportExemption
        let envCookie = ["MINIMAX_COOKIE": "HERTZ-SESSION=synthetic-session"]

        #expect(exempt?(
            .web,
            [:],
            .make(minimax: .init(cookieSource: .manual, manualCookieHeader: "HERTZ-SESSION=manual"))) == true)
        #expect(exempt?(
            .auto,
            envCookie,
            .make(minimax: .init(cookieSource: .auto, manualCookieHeader: nil))) == true)
        #expect(exempt?(
            .web,
            envCookie,
            .make(minimax: .init(cookieSource: .auto, manualCookieHeader: nil))) == true)
        #expect(exempt?(
            .web,
            envCookie,
            .make(minimax: .init(cookieSource: .off, manualCookieHeader: nil))) == false)
    }

    @Test
    func `diagnostic summary matches cookieSource gating`() throws {
        let credentials = try #require(MiniMaxProviderDescriptor.descriptor.credentials)
        let env = ["MINIMAX_COOKIE": "HERTZ-SESSION=synthetic-session"]

        let autoSummary = credentials.diagnosticAuthSummary(
            account: nil,
            config: nil,
            environment: env,
            settings: .make(minimax: .init(cookieSource: .auto, manualCookieHeader: nil)))
        #expect(autoSummary.configured == true)
        #expect(autoSummary.modes == ["cookie"])

        let offSummary = credentials.diagnosticAuthSummary(
            account: nil,
            config: nil,
            environment: env,
            settings: .make(minimax: .init(cookieSource: .off, manualCookieHeader: nil)))
        #expect(offSummary.configured == false)
        #expect(offSummary.modes.isEmpty)
    }

    private static func makeContext(
        env: [String: String],
        settings: ProviderSettingsSnapshot) -> ProviderFetchContext
    {
        ProviderFetchContext(
            runtime: .cli,
            sourceMode: .web,
            includeCredits: false,
            includeOptionalUsage: false,
            webTimeout: 5,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: settings,
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(environment: env),
            browserDetection: BrowserDetection(cacheTTL: 0))
    }
}
