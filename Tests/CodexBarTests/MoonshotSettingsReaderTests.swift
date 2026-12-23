import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct MoonshotSettingsReaderTests {
    @Test
    func `environment keys trim before unquoting while saved keys preserve inner quotes`() {
        var environment = ["MOONSHOT_API_KEY": " '' ", "MOONSHOT_KEY": " 'quoted' "]
        #expect(MoonshotSettingsReader.apiKey(environment: environment) == "quoted")
        environment[MoonshotSettingsReader.configAPIKeyRegionEnvironmentKey] = MoonshotRegion.international.rawValue
        environment[MoonshotSettingsReader.configAPIKeyEnvironmentKey] = " 'quoted' "
        #expect(MoonshotSettingsReader.apiKey(environment: environment) == "'quoted'")
    }

    @Test
    func `api key prefers MOONSHOT API KEY`() {
        let env = [
            "MOONSHOT_API_KEY": "primary-token",
            "MOONSHOT_KEY": "fallback-token",
        ]

        #expect(MoonshotSettingsReader.apiKey(environment: env) == "primary-token")
    }

    @Test
    func `api key strips quotes`() {
        let env = ["MOONSHOT_KEY": "\"quoted-token\""]

        #expect(MoonshotSettingsReader.apiKey(environment: env) == "quoted-token")
    }

    @Test
    func `region parses china`() {
        let env = ["MOONSHOT_REGION": "china"]

        #expect(MoonshotSettingsReader.region(environment: env) == .china)
    }

    @Test
    func `default settings snapshot does not mask environment region`() {
        let settings = ProviderSettingsSnapshot.MoonshotProviderSettings()

        #expect(settings.region == nil)
    }

    @Test
    func `region defaults to international for unknown values`() {
        let env = ["MOONSHOT_REGION": "moon"]

        #expect(MoonshotSettingsReader.region(environment: env) == .international)
    }

    @Test
    func `region bound config key is unavailable to the other host`() {
        let env = [
            MoonshotSettingsReader.configAPIKeyEnvironmentKey: "china-token",
            MoonshotSettingsReader.configAPIKeyRegionEnvironmentKey: MoonshotRegion.china.rawValue,
        ]

        #expect(MoonshotSettingsReader.apiKey(for: .china, environment: env) == "china-token")
        #expect(MoonshotSettingsReader.apiKey(for: .international, environment: env) == nil)
    }

    @Test
    func `environment key requires a matching explicit China region`() {
        let unscoped = ["MOONSHOT_API_KEY": "china-token"]
        let china = [
            "MOONSHOT_API_KEY": "china-token",
            "MOONSHOT_REGION": "china",
        ]

        #expect(MoonshotSettingsReader.apiKey(for: .china, environment: unscoped) == nil)
        #expect(MoonshotSettingsReader.apiKey(for: .international, environment: unscoped) == "china-token")
        #expect(MoonshotSettingsReader.apiKey(for: .china, environment: china) == "china-token")
        #expect(MoonshotSettingsReader.apiKey(for: .international, environment: china) == nil)
    }

    @Test
    func `strategy rejects mismatched key before building a request`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            Issue.record("Unexpected Moonshot request to \(request.url?.absoluteString ?? "<nil>")")
            throw URLError(.userAuthenticationRequired)
        }
        let env = [
            MoonshotSettingsReader.configAPIKeyEnvironmentKey: "international-token",
            MoonshotSettingsReader.configAPIKeyRegionEnvironmentKey: MoonshotRegion.international.rawValue,
        ]
        let context = ProviderFetchTestFixture.make(
            runtime: .app,
            sourceMode: .api,
            env: env,
            settings: .make(moonshot: .init(region: .china)),
            claudeFetcher: ProviderTestClaudeFetcher(error: URLError(.userAuthenticationRequired)))
        let strategies = await MoonshotProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.count == 1)
        #expect(strategies.first is ScriptFetchStrategy)
        let strategy = MoonshotProviderDescriptor.scriptStrategy(transport: transport)

        #expect(await strategy.isAvailable(context) == false)
        await #expect {
            try await strategy.fetch(context)
        } throws: { error in
            let classified = error as? ProviderFetchClassifiedError
            return classified?.kind == .missingCredential && classified?.message == "Missing Moonshot API key."
        }
        #expect(await transport.requests().isEmpty)
    }

    @Test(arguments: MoonshotRegion.allCases, [true, false])
    func `script strategy resolves regional settings and credentials without a feature flag`(
        region: MoonshotRegion, savedKey: Bool) async throws
    {
        let environment = savedKey
            ? [
                MoonshotSettingsReader.configAPIKeyEnvironmentKey: "saved-token",
                MoonshotSettingsReader.configAPIKeyRegionEnvironmentKey: region.rawValue,
                "MOONSHOT_API_KEY": "other-region-token",
                "MOONSHOT_REGION": region == .china ? "international" : "china",
                "CODEXBAR_JS_PROVIDERS": "0",
            ]
            : [
                "MOONSHOT_API_KEY": "environment-token",
                "MOONSHOT_REGION": region.rawValue,
                "CODEXBAR_JS_PROVIDERS": "0",
            ]
        let transport = ProviderHTTPTransportStub { request in
            let expectedOrigin = region == .china ? "https://api.moonshot.cn" : "https://api.moonshot.ai"
            #expect(request.url?.absoluteString == "\(expectedOrigin)/v1/users/me/balance")
            #expect(request.value(forHTTPHeaderField: "Authorization")
                == "Bearer \(savedKey ? "saved-token" : "environment-token")")
            let body = """
            {"code":0,"data":{"available_balance":49.58,"voucher_balance":50,"cash_balance":12.34},
            "scode":"0x0","status":true}
            """
            return (Data(body.utf8), HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let context = ProviderFetchTestFixture.make(
            runtime: .app,
            sourceMode: .api,
            env: environment,
            settings: .make(moonshot: .init(region: savedKey ? region : nil)),
            claudeFetcher: ProviderTestClaudeFetcher(error: URLError(.userAuthenticationRequired)))
        let strategy = MoonshotProviderDescriptor.scriptStrategy(transport: transport)
        #expect(await strategy.isAvailable(context))
        let result = try await strategy.fetch(context)
        #expect(result.sourceLabel == "api")
        #expect(result.strategyID == "moonshot.js")
        #expect(result.usage
            .loginMethod(for: .moonshot) == (region == .china ? "Balance: CN¥49.58" : "Balance: $49.58"))
        #expect(await transport.requests().count == 1)
    }
}

struct MoonshotProviderTokenResolverTests {
    @Test
    func `resolves from environment`() {
        let env = ["MOONSHOT_API_KEY": "env-token"]
        let resolution = ProviderTokenResolver.resolution(for: .moonshot, environment: env)

        #expect(resolution?.token == "env-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `uses kimi branding icon`() {
        let branding = MoonshotProviderDescriptor.descriptor.branding

        #expect(branding.iconStyle == .kimi)
        #expect(branding.iconResourceName == "ProviderIcon-kimi")
    }

    @Test
    func `dashboard url opens account console`() {
        #expect(
            MoonshotProviderDescriptor.descriptor.metadata.dashboardURL
                == "https://platform.moonshot.ai/console/account")
    }

    @Test
    func `resolves china config key and scopes diagnostic summary by region`() throws {
        let credentials = try #require(MoonshotProviderDescriptor.descriptor.credentials)
        var config = ProviderConfig(
            id: .moonshot,
            apiKey: "china-saved-token",
            region: MoonshotRegion.china.rawValue)
        config.apiKeyRegion = MoonshotRegion.china.rawValue
        let applied = credentials.applyConfig(base: [:], config: config)

        let resolution = ProviderTokenResolver.resolution(for: .moonshot, environment: applied)
        #expect(resolution?.token == "china-saved-token")

        let mismatched = credentials.diagnosticAuthSummary(
            account: nil,
            config: ProviderConfig(id: .moonshot, region: MoonshotRegion.china.rawValue),
            environment: ["MOONSHOT_API_KEY": "intl-only-token"],
            settings: .make(moonshot: .init(region: .china)))
        #expect(mismatched.configured == false)
        #expect(mismatched.modes.isEmpty)

        let matched = credentials.diagnosticAuthSummary(
            account: nil,
            config: config,
            environment: applied,
            settings: .make(moonshot: .init(region: .china)))
        #expect(matched.configured == true)
        #expect(matched.modes == ["api"])

        config.region = MoonshotRegion.international.rawValue
        let switched = credentials.applyConfig(base: [:], config: config)
        #expect(ProviderTokenResolver.resolution(for: .moonshot, environment: switched) == nil)
        #expect(!credentials.diagnosticAuthSummary(
            account: nil,
            config: config,
            environment: switched,
            settings: .make(moonshot: .init(region: .international))).configured)

        config.region = nil
        let fallback = credentials.applyConfig(
            base: ["MOONSHOT_REGION": "international", "MOONSHOT_API_KEY": "intl-only-token"], config: config)
        #expect(ProviderTokenResolver.token(for: .moonshot, environment: fallback) == "intl-only-token")
    }

    @Test
    @MainActor
    func `availability uses the same regional environment as a fetch`() {
        let settings = testSettingsStore(suiteName: "MoonshotProviderTokenResolverTests")
        func available(_ base: [String: String]) -> Bool {
            let environment = ProviderRegistry.makeEnvironment(
                base: base, provider: .moonshot, settings: settings, tokenOverride: nil)
            return MoonshotProviderImplementation().isAvailable(context: ProviderAvailabilityContext(
                provider: .moonshot, settings: settings, environment: environment))
        }

        #expect(available(["MOONSHOT_REGION": "china", "MOONSHOT_API_KEY": "china-env-token"]))
        settings.moonshotRegion = .china
        settings.moonshotAPIToken = "china-saved-token"
        #expect(available([:]))
        settings.moonshotRegion = .international
        #expect(!available([:]))
    }
}

@MainActor
@Suite(.serialized)
struct MoonshotRegionBindingAndDashboardTests {
    @Test
    func `saving default international key persists region against ambient china env`() {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        #expect(settings.configuredMoonshotRegion == nil)

        // Clearing a keyless entry keeps region nil.
        settings.moonshotAPIToken = ""
        #expect(settings.configuredMoonshotRegion == nil)
        #expect(settings.configSnapshot.providerConfig(for: .moonshot)?.region == nil)

        // Saving a non-empty key binds and persists the default international region.
        settings.moonshotAPIToken = "intl-saved-token"
        #expect(settings.configuredMoonshotRegion == .international)
        #expect(settings.configSnapshot.providerConfig(for: .moonshot)?.region == MoonshotRegion.international.rawValue)
        #expect(settings.configSnapshot.providerConfig(for: .moonshot)?.apiKeyRegion
            == MoonshotRegion.international.rawValue)

        let ambientChina = [
            "MOONSHOT_REGION": "china",
            "MOONSHOT_API_KEY": "china-env-token",
        ]
        let environment = ProviderRegistry.makeEnvironment(
            base: ambientChina,
            provider: .moonshot,
            settings: settings,
            tokenOverride: nil)
        #expect(MoonshotSettingsReader.region(environment: environment) == .international)
        #expect(MoonshotSettingsReader.apiKey(environment: environment) == "intl-saved-token")
    }

    @Test
    func `dashboard url follows configured region and falls back to environment region`() {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = false

        let fetcher = UsageFetcher(environment: [:])
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)

        withStatusItemControllerForTesting(store: store, settings: settings, fetcher: fetcher) { controller in
            #expect(controller.dashboardURL(for: .moonshot, environment: [:])
                == MoonshotRegion.international.consoleURL)
            #expect(controller.dashboardURL(for: .moonshot, environment: ["MOONSHOT_REGION": "china"])
                == MoonshotRegion.china.consoleURL)

            settings.moonshotRegion = .china
            #expect(controller.dashboardURL(for: .moonshot, environment: [:])
                == MoonshotRegion.china.consoleURL)
            #expect(controller.dashboardURL(for: .moonshot, environment: ["MOONSHOT_REGION": "international"])
                == MoonshotRegion.china.consoleURL)

            settings.moonshotRegion = .international
            #expect(controller.dashboardURL(for: .moonshot, environment: ["MOONSHOT_REGION": "china"])
                == MoonshotRegion.international.consoleURL)
        }
    }
}
