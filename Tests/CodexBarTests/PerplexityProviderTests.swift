import Foundation
import Testing
@testable import CodexBarCore

struct PerplexityProviderTests {
    @Test
    func `manual cookie or environment session exempts Linux CLI from browser support`() {
        let cli = PerplexityProviderDescriptor.descriptor.cli
        let manual = ProviderSettingsSnapshot.make(
            perplexity: .init(cookieSource: .manual, manualCookieHeader: "__Secure-next-auth.session-token=abc"))
        let automatic = ProviderSettingsSnapshot.make(
            perplexity: .init(cookieSource: .auto, manualCookieHeader: nil))

        #expect(cli.isBrowserSupportExempt(sourceMode: .auto, environment: nil, settings: manual))
        #expect(cli.isBrowserSupportExempt(
            sourceMode: .auto,
            environment: ["PERPLEXITY_SESSION_TOKEN": "abc"],
            settings: automatic))
        #expect(!cli.isBrowserSupportExempt(sourceMode: .auto, environment: [:], settings: automatic))
        #expect(!cli.isBrowserSupportExempt(sourceMode: .auto, environment: nil, settings: nil))
    }

    @Test(arguments: [UsageProvider.perplexity, .qoder])
    func `cookie cutovers are authoritative without prototype flag and availability never imports`(
        provider: UsageProvider) async
    {
        for source in [ProviderCookieSource.auto, .manual, .off] {
            let settings: ProviderSettingsSnapshot = provider == .qoder
                ? .make(qoder: .init(cookieSource: source, manualCookieHeader: "session=fixture"))
                : .make(perplexity: .init(cookieSource: source, manualCookieHeader: "fixture"))
            let context = Self.context(settings: settings)
            let strategies = await ProviderDescriptorRegistry.descriptor(for: provider).fetchPlan.pipeline
                .resolveStrategies(context)
            #expect(strategies.map(\.id) == ["\(provider.rawValue).js"])
            #expect(await strategies[0].isAvailable(context) == (source != .off))
        }
    }

    @Test
    func `Qoder strategy keeps successful regional source label`() async throws {
        let strategy = QoderPluginFetchStrategy(transport: ProviderHTTPTransportHandler { request in
            #expect(request.url?.host == "qoder.com.cn")
            return try CookiePluginFixtures.response(
                request, body: #"{"totalQuota":{"quotaSummary":{"usedValue":25,"limitValue":100}}}"#)
        })
        let context = Self.context(settings: .make(qoder: .init(
            cookieSource: .manual, manualCookieHeader: "curl https://qoder.com.cn -H 'Cookie: session=fixture'")))
        let result = try await strategy.fetch(context)
        #expect(result.sourceLabel == "manual / qoder.com.cn")
        #expect(result.strategyID == "qoder.js")
        #expect(result.usage.identity?.loginMethod == nil)
        #expect(result.usage.primary?.usedPercent == 25)
    }

    @Test
    func `Qoder enterprise strategy uses China manual origin and keeps balance when plan fails`() async throws {
        let paths = QoderPolicyRequestLog()
        let strategy = QoderPluginFetchStrategy(transport: ProviderHTTPTransportHandler { request in
            paths.append(request.url?.path)
            #expect(request.url?.host == "qoder.com.cn")
            #expect(request.value(forHTTPHeaderField: "Origin") == "https://qoder.com.cn")
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://qoder.com.cn/account/usage")
            #expect(request.value(forHTTPHeaderField: "Cookie") == "session=fixture")
            switch request.url?.path {
            case "/api/v2/me/usages/big_model_credits":
                return try CookiePluginFixtures.response(request, body: Self.enterpriseMemberJSON)
            case "/sash/api/v2/me/usage":
                return try CookiePluginFixtures.response(request, body: Self.enterprisePresentationJSON)
            case "/api/v1/me/organization-shared-usages/big_model_credits":
                return try CookiePluginFixtures.response(request, body: Self.enterpriseSharedJSON)
            case "/api/v1/me/userplan":
                return try CookiePluginFixtures.response(request, body: #"{"error":"unauthorized"}"#, status: 401)
            default:
                Issue.record("Unexpected Qoder request: \(request.url?.absoluteString ?? "nil")")
                return try CookiePluginFixtures.response(request, body: "{}", status: 404)
            }
        })
        let context = Self.context(settings: .make(qoder: .init(
            cookieSource: .manual, manualCookieHeader: "curl https://qoder.com.cn -H 'Cookie: session=fixture'")))
        let result = try await strategy.fetch(context)

        #expect(result.sourceLabel == "manual / qoder.com.cn")
        #expect(result.strategyID == "qoder.js")
        #expect(result.usage.identity?.loginMethod == nil)
        #expect(result.usage.primary?.usedPercent == 100)
        #expect(result.usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(result.usage.secondary?.usedPercent == 24)
        #expect(result.usage.secondary?.resetDescription == "1,200 / 5,000 credits")
        #expect(paths.value == [
            "/api/v2/me/usages/big_model_credits",
            "/sash/api/v2/me/usage",
            "/api/v1/me/organization-shared-usages/big_model_credits",
            "/api/v1/me/userplan",
        ])
    }

    private static func context(settings: ProviderSettingsSnapshot) -> ProviderFetchContext {
        ProviderFetchTestFixture.make(
            runtime: .app,
            sourceMode: .auto,
            webTimeout: 15,
            env: ["PERPLEXITY_SESSION_TOKEN": "environment-fixture"],
            settings: settings,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: ProviderTestClaudeFetcher(error: URLError(.unknown), debug: "fixture"))
    }

    private static let enterpriseMemberJSON = """
    {
      "quota_key": "big_model_credits",
      "total_quota": {
        "quota_summary": {
          "used_value": 0,
          "limit_value": 0,
          "remaining_value": 0,
          "usage_percentage": 0,
          "unit": "credits"
        }
      },
      "nextResetAt": 1767225600000
    }
    """

    private static let enterprisePresentationJSON = """
    {
      "displayMode": "enterprise",
      "enterpriseUsage": {
        "detailUrl": "https://qoder.com.cn/account/usage",
        "openMode": "systemDeepLink"
      }
    }
    """

    private static let enterpriseSharedJSON = """
    {
      "quota_key": "big_model_credits",
      "shared_quota": {
        "quota_summary": {
          "used_value": 1200,
          "limit_value": 5000,
          "remaining_value": 3800,
          "usage_percentage": 24,
          "unit": "credits"
        }
      },
      "organization_pool": {
        "used_value": 20000,
        "limit_value": 80000,
        "remaining_value": 60000,
        "usage_percentage": 25,
        "unit": "credits"
      }
    }
    """
}

private final class QoderPolicyRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ path: String?) {
        guard let path else { return }
        self.lock.lock()
        defer { self.lock.unlock() }
        self.storage.append(path)
    }

    var value: [String] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.storage
    }
}
