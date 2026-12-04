import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct GeminiWebPluginTests {
    /// Account prefixes the plugin enumerates inside one authenticated browser profile.
    private static let accountPaths = [
        "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/1/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/2/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/3/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
    ]

    private static let usage = #"""
    )]}'
    [{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[
      {"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.24,
       "gxu":{"windowRefreshesAt":"2026-10-15T05:43:53.558200Z"}},
      {"poolType":"GXU_WEEKLY","percentageUsed":0.01786011,
       "gxu":{"windowRefreshesAt":"2026-10-21T04:43:53.558273Z"}}
    ]}}}},"errors":[{"message":"Unrelated upsell unavailable"}]}]
    """#

    /// Recorded from a two-account Chrome profile: the default account answers null usage with gRPC 7
    /// on the usage RPC and a separate 16 on the recommendations RPC. The cookie is still valid.
    private static let permissionAnswer = #"""
    [{"data":{"viewer":{"rpcs":{"getUsageInfo":null,"id":"ViewerRpcs__viewer_rpcs_v1"}}},"errors":[
      {"message":"The caller does not have permission","errorType":"DATA_FETCHING_EXCEPTION",
       "path":["viewer","rpcs","getUsageInfo"],"extensions":{"status":{"code":7}}},
      {"message":"Request is missing required authentication credential.","errorType":"DATA_FETCHING_EXCEPTION",
       "path":["viewer","if_workspace_upsell_enabled","rpcs","fetchRecommendations"],
       "extensions":{"status":{"code":16,"details":[{"code":"UNAUTHENTICATED"}]}}}]}]
    """#

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Gemini app query maps fractions and stops at the first validated session`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture([(200, Self.usage), (200, "must not be requested")])
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(usage.primary?.windowMinutes == 300)
        #expect(usage.primary?.resetsAt != nil)
        #expect(abs((usage.secondary?.usedPercent ?? -1) - 1.786011) < 0.000_001)
        #expect(usage.secondary?.windowMinutes == 10080)
        #expect(usage.secondary?.resetsAt != nil)
        #expect(usage.identity?.loginMethod == "Pro")
        #expect(usage.identity?.accountEmail == nil)
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unknown windows stay absent while a reported zero remains zero`(
        engine: ProviderPluginEngineKind) async throws
    {
        let body = #"""
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"UNRECOGNIZED","pools":[
          {"poolType":"GXU_FIVE_HOURLY","percentageUsed":null},
          {"poolType":"GXU_WEEKLY","percentageUsed":0,"gxu":{"windowRefreshesAt":"unknown"}}
        ]}}}}}]
        """#
        let usage = try await Self.fetch(engine, fixture: Fixture([(200, body)]))
        #expect(usage.primary == nil)
        #expect(usage.secondary?.usedPercent == 0)
        #expect(usage.secondary?.resetsAt == nil)
        #expect(usage.identity?.loginMethod == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `accounts without reported quota do not manufacture empty bars`(engine: ProviderPluginEngineKind) async {
        let body = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"pools":[]}}}}}]"#
        let fixture = Fixture([(200, body), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .providerUnavailable }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `signed out sessions allow the next browser candidate`(engine: ProviderPluginEngineKind) async throws {
        let fixture = Fixture([(200, #"[{"data":{"viewer":null}}]"#), (200, Self.usage)])
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a second Google account is read through its account prefix`(engine: ProviderPluginEngineKind) async throws {
        let emptyAccount = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null,"id":"ViewerRpcs__viewer_rpcs_v1"}}}}]"#
        let fixture = Fixture(
            [(200, emptyAccount), (200, Self.usage)],
            expectedPaths: [
                "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
                "/u/1/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
            ])
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `percentage-shaped quotas are not scaled twice`(engine: ProviderPluginEngineKind) async throws {
        let body = #"""
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":{"pools":[
          {"poolType":"GXU_FIVE_HOURLY","percentageUsed":15},
          {"poolType":"GXU_WEEKLY","percentageUsed":4.56}
        ]}}}}}]
        """#
        let usage = try await Self.fetch(engine, fixture: Fixture([(200, body)]))
        #expect(usage.primary?.usedPercent == 15)
        #expect(abs((usage.secondary?.usedPercent ?? -1) - 4.56) < 0.000_001)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `quota-less accounts report unavailable, not drift`(engine: ProviderPluginEngineKind) async {
        let emptyAccount = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}}}]"#
        let fixture = Fixture([(200, emptyAccount)], expectedPaths: Self.accountPaths)
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .providerUnavailable }
        // All four account prefixes on the first profile, and the cookie is kept for the next refresh.
        #expect(await fixture.requests == 4)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `an authenticated profile never lends quotas from another profile`(engine: ProviderPluginEngineKind) async {
        let emptyAccount = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}}}]"#
        // Every prefix on the first profile is quota-less; a second profile's usage must stay unused.
        let fixture = Fixture(
            [(200, emptyAccount), (200, emptyAccount), (200, emptyAccount), (200, emptyAccount), (200, Self.usage)],
            expectedPaths: Self.accountPaths)
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .providerUnavailable }
        #expect(await fixture.requests == 4)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `an account index the profile does not have ends enumeration`(engine: ProviderPluginEngineKind) async {
        let emptyAccount = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}}}]"#
        let fixture = Fixture(
            [(200, emptyAccount), (302, "must not be read")],
            expectedPaths: Self.accountPaths)
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .providerUnavailable }
        #expect(await fixture.requests == 2)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a missing usage field is still query drift`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, #"[{"data":{"viewer":{"rpcs":{}}}}]"#)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a permission answer on the default account still reaches the next account`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture(
            [(200, Self.permissionAnswer), (200, Self.usage)],
            expectedPaths: Array(Self.accountPaths.prefix(2)))
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `permission answers everywhere report unavailable, not expired`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.permissionAnswer)], expectedPaths: Self.accountPaths)
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .providerUnavailable }
        #expect(await fixture.requests == 4)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a non-access usage error stays query drift`(engine: ProviderPluginEngineKind) async {
        let body = #"""
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},"errors":[
          {"message":"backend failure","errorType":"DATA_FETCHING_EXCEPTION",
           "path":["viewer","rpcs","getUsageInfo"],"extensions":{"status":{"code":13}}}]}]
        """#
        await #expect {
            try await Self.fetch(engine, fixture: Fixture([(200, body)]))
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `query drift stops browser traversal without echoing the response`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([
            (200, #"[{"data":{},"errors":[{"message":"private-response"}]}]"#),
            (200, Self.usage),
        ])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { error in
            guard let error = error as? ProviderFetchClassifiedError else { return false }
            return error.kind == .parseFailure && !error.message.contains("private-response")
        }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTML server errors keep their HTTP classification`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(503, "<html>Temporarily unavailable</html>")])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .providerUnavailable }
        // The host may retry this GET once; it must never try another browser's identity.
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `disabled cookies never read a browser and sessions stay nonpersistent`(
        engine: ProviderPluginEngineKind) async throws
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "gemini-web", engine: engine, transport: Fixture([(200, Self.usage)]))
        let policy = try #require(runtime.manifest.cookiePolicy)
        #expect(policy.cache == .nonpersistent)
        #expect(policy.allowsImportAttempt(runtime: .app, interaction: .background))
        await #expect {
            try await runtime.fetchUsage(cookieSource: .off, cookieSessionResolver: { _, _ in
                Issue.record("Disabled Gemini cookies reached the browser")
                return nil
            })
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .missingCredential }
    }

    private static func fetch(_ engine: ProviderPluginEngineKind, fixture: Fixture) async throws -> UsageSnapshot {
        let runtime = try BundledPluginTestSupport.runtime("gemini-web", engine: engine, transport: fixture)
        return try await runtime.fetchUsage(cookieSessionResolver: { _, _ in await fixture.nextSession() })
    }

    private actor Fixture: ProviderHTTPTransport {
        static let defaultPath = "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
        let responses: [(Int, String)]
        let expectedPaths: [String]
        var sessions = 0
        var requests = 0

        init(_ responses: [(Int, String)], expectedPaths: [String] = [Fixture.defaultPath]) {
            self.responses = responses
            self.expectedPaths = expectedPaths
        }

        func nextSession() -> ProviderPluginCookieSession? {
            guard self.sessions < self.responses.count else { return nil }
            self.sessions += 1
            return .init(
                header: "SID=fixture-\(self.sessions)",
                source: "Synthetic",
                origin: "https://gemini.google.com")
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            #expect(url.host == "gemini.google.com")
            #expect(url.path == self.expectedPaths[min(self.requests, self.expectedPaths.count - 1)])
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Cookie") == "SID=fixture-\(self.sessions)")
            let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(query.first { $0.name == "query_signature" }?.value ==
                "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g=")
            let variables = try #require(query.first { $0.name == "variables" }?.value)
            let actual = try #require(JSONSerialization.jsonObject(with: Data(variables.utf8)) as? NSDictionary)
            let expected = try #require(JSONSerialization.jsonObject(with: Data(#"""
            {"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},
             "workspaceRequest":{"recommendationsForSurfaceRequests":[]}}
            """#.utf8)) as? NSDictionary)
            #expect(actual == expected)
            let (code, body) = self.responses[min(self.requests, self.responses.count - 1)]
            self.requests += 1
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: code, httpVersion: nil, headerFields: ["Retry-After": "0"])))
        }
    }
}
