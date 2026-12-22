import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct MiniMaxCredentialResolutionTests {
    @Test(arguments: ["MINIMAX_COOKIE", "MINIMAX_COOKIE_HEADER"])
    func `Auto resolves environment cookies with settings and preserves GroupID`(key: String) async {
        let env = [key: "Cookie: HERTZ-SESSION=synthetic; GroupID=12345"]
        let settings = MiniMaxProviderSettings(cookieSource: .auto, manualCookieHeader: nil)
        let context = ProviderFetchTestFixture.make(
            runtime: .cli, sourceMode: .auto, env: env, settings: .make(minimax: settings))
        #expect(MiniMaxProviderDescriptor.cookieOverride(environment: env, settings: settings)?.groupID == "12345")
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(provider: .minimax, context: context))
        #expect(await MiniMaxCodingPlanFetchStrategy().isAvailable(context))
    }

    @Test
    func `configured apiKey overrides ambient MINIMAX_CODING_API_KEY`() throws {
        let credentials = try #require(MiniMaxProviderDescriptor.descriptor.credentials)
        let env = ["MINIMAX_CODING_API_KEY": "sk-cp-ambient", "MINIMAX_API_KEY": "sk-api-ambient"]
        let applied = credentials.applyConfig(base: env, config: ProviderConfig(id: .minimax, apiKey: "sk-api-saved"))
        #expect(MiniMaxAPISettingsReader.apiToken(environment: applied) == "sk-api-saved")
        let unchanged = credentials.applyConfig(base: env, config: ProviderConfig(id: .minimax))
        #expect(MiniMaxAPISettingsReader.apiToken(environment: unchanged) == "sk-cp-ambient")
    }

    @Test
    func `web availability and diagnostics respect manual and disabled cookies`() async throws {
        let credentials = try #require(MiniMaxProviderDescriptor.descriptor.credentials)
        let env = ["MINIMAX_COOKIE": "HERTZ-SESSION=ambient"]
        for (source, header, available) in [
            (ProviderCookieSource.auto, nil, true),
            (.manual, "HERTZ-SESSION=manual", true),
            (.manual, nil, false),
            (.off, "HERTZ-SESSION=old", false),
        ] {
            let settings = ProviderSettingsSnapshot.make(minimax: .init(
                cookieSource: source,
                manualCookieHeader: header))
            let context = ProviderFetchTestFixture.make(runtime: .cli, sourceMode: .web, env: env, settings: settings)
            let auth = credentials.diagnosticAuthSummary(
                account: nil,
                config: nil,
                environment: env,
                settings: settings)
            #expect(auth.modes == (available ? ["cookie"] : []))
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(provider: .minimax, context: context) == !available)
            #expect(await MiniMaxCodingPlanFetchStrategy().isAvailable(context) == available)
        }
    }

    @Test
    func `standard sk-api keys do not resolve to apiToken auth mode or hide cookies`() throws {
        let credentials = try #require(MiniMaxProviderDescriptor.descriptor.credentials)
        #expect(MiniMaxAuthMode.resolve(apiToken: "sk-api-standard123", cookieHeader: nil) == .none)
        #expect(MiniMaxAuthMode.resolve(apiToken: "sk-api-standard123", cookieHeader: "HERTZ-SESSION=abc") == .cookie)
        #expect(MiniMaxAuthMode.resolve(apiToken: "sk-cp-coding123", cookieHeader: nil) == .apiToken)

        let standardOnly = credentials.diagnosticAuthSummary(
            account: nil,
            config: nil,
            environment: ["MINIMAX_API_KEY": "sk-api-standard123"],
            settings: nil)
        #expect(!standardOnly.configured)
        #expect(standardOnly.modes.isEmpty)

        let standardWithCookie = credentials.diagnosticAuthSummary(
            account: nil,
            config: nil,
            environment: [
                "MINIMAX_API_KEY": "sk-api-standard123",
                "MINIMAX_COOKIE": "HERTZ-SESSION=abc",
            ],
            settings: nil)
        #expect(standardWithCookie.configured)
        #expect(standardWithCookie.modes == ["cookie"])
    }

    @Test
    func `selected MiniMax cookie token account routes to web and scrubs ambient API keys`() throws {
        let credentials = try #require(MiniMaxProviderDescriptor.descriptor.credentials)
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Work",
            token: "HERTZ-SESSION=work-cookie",
            addedAt: 0,
            lastUsed: nil)

        #expect(credentials.selectedAccountSourceMode(base: .auto, account: nil, config: nil) == .auto)
        #expect(credentials.selectedAccountSourceMode(base: .auto, account: account, config: nil) == .web)
        #expect(credentials.selectedAccountSourceMode(base: .api, account: account, config: nil) == .web)

        let environment = [
            "MINIMAX_CODING_API_KEY": "sk-cp-ambient",
            "MINIMAX_API_KEY": "sk-api-ambient",
            "MINIMAX_COOKIE": "HERTZ-SESSION=ambient",
            "MINIMAX_COOKIE_HEADER": "HERTZ-SESSION=legacy",
            "KEEP_ME": "1",
        ]
        let resolved = ProviderEnvironmentResolver.resolve(
            base: environment,
            provider: .minimax,
            config: ProviderConfig(id: .minimax, apiKey: "sk-cp-saved"),
            selectedAccount: account)
        #expect(resolved == ["KEEP_ME": "1"])
    }
}
