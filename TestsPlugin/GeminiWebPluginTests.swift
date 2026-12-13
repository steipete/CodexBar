import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct GeminiWebPluginTests {
    /// Account prefixes tried before rejecting an ambiguous permission response.
    private static let accountPaths = [
        "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/1/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/2/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/3/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/4/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/5/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/6/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/7/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/8/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
        "/u/9/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery",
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

    /// Current UsagePageQuery shape from #5176, with invented values: quota sits under the conditional
    /// `if_can_see_usage_limits` container while the extra-usage sibling only carries credits.
    private static let nestedUsage = #"""
    )]}'
    [{"data":{"viewer":{
      "status":{"featureGates":{"canSeeUsageLimits":true}},
      "if_can_see_usage_limits":{
        "rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[
          {"poolType":"GXU_WEEKLY","percentageUsed":0.0342,
           "remainingCredits":"9001","gxu":{"windowRefreshesAt":"2026-12-12T10:00:00.000000Z"}},
          {"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.12,
           "remainingCredits":"42","gxu":{"windowRefreshesAt":"2026-12-09T10:00:00.000000Z"}}
        ]}},
        "if_extra_usage_enabled":{"rpcs":{"getUsageInfo":{"pools":[
          {"poolType":"GXU_WEEKLY","remainingCredits":"9001"},
          {"poolType":"GXU_FIVE_HOURLY","remainingCredits":"42"}
        ]}}}
      }}},"path":[]}]
    """#

    private static let nestedPermissionAnswer = #"""
    [{"data":{"viewer":{"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":null}}}},"errors":[
      {"message":"The caller does not have permission","errorType":"DATA_FETCHING_EXCEPTION",
       "path":["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"],
       "extensions":{"status":{"code":7}}}]}]
    """#

    /// Two @defer chunks: the first viewer chunk has no quota, the second carries the conditional container.
    private static let deferredUsage = #"""
    [{"data":{"viewer":{"status":{"featureGates":{"canSeeUsageLimits":true}}}},"path":[]},
     {"data":{"viewer":{"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[
       {"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.08,
        "gxu":{"windowRefreshesAt":"2026-12-09T10:00:00.000000Z"}},
       {"poolType":"GXU_WEEKLY","percentageUsed":0.02,
        "gxu":{"windowRefreshesAt":"2026-12-12T10:00:00.000000Z"}}
     ]}}}}},"path":["viewer"]}]
    """#

    /// Two @defer chunks where the first is status-only and the second only reports the denied null container.
    private static let deferredDeniedContainer = #"""
    [{"data":{"viewer":{"status":{"featureGates":{"canSeeUsageLimits":true}}}},"path":[]},
     {"data":{"viewer":{"if_can_see_usage_limits":null}},"errors":[
       {"path":["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"],
        "extensions":{"status":{"code":7}}}]}]
    """#

    /// The same deferred shape with a non-permission error stays query drift.
    private static let deferredDeniedContainerDrift = #"""
    [{"data":{"viewer":{"status":{"featureGates":{"canSeeUsageLimits":true}}}},"path":[]},
     {"data":{"viewer":{"if_can_see_usage_limits":null}},"errors":[
       {"path":["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"],
        "extensions":{"status":{"code":13}}}]}]
    """#

    private static let nestedNullWithLegacyError = #"""
    [{"data":{"viewer":{"if_can_see_usage_limits":{"rpcs":{"getUsageInfo":null}}}},"errors":[
      {"path":["viewer","rpcs","getUsageInfo"],"extensions":{"status":{"code":7}}}]}]
    """#

    private static let legacyNullWithNestedError = #"""
    [{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},"errors":[
      {"path":["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"],
       "extensions":{"status":{"code":7}}}]}]
    """#

    private static let deniedNullContainer = #"""
    [{"data":{"viewer":{"if_can_see_usage_limits":null}},"errors":[
      {"path":["viewer","if_can_see_usage_limits","rpcs","getUsageInfo"],
       "extensions":{"status":{"code":7}}}]}]
    """#

    private static let emptyContainer = #"""
    [{"data":{"viewer":{"if_can_see_usage_limits":{}}}}]
    """#

    private static let creditsOnly = #"""
    [{"data":{"viewer":{"if_extra_usage_enabled":{"rpcs":{"getUsageInfo":{"pools":[
      {"poolType":"GXU_WEEKLY","remainingCredits":"9001"}]}}}}}}]
    """#

    private static let validationFailure = #"""
    [{"data":null,"errors":[{"message":"field does not exist: ViewerRpcs.getUserStatus",
      "errorType":"VALIDATION_ERROR","extensions":{"status":{"code":3}}}]}]
    """#

    /// Sanitized response shape reported in #5238 and #5270: the default account answers null usage with gRPC 7
    /// on the usage RPC and a separate 16 on the recommendations RPC. The cookie is still valid.
    private static let permissionAnswer = #"""
    [{"data":{"viewer":{"rpcs":{"getUsageInfo":null,"getUserStatus":{"featureGates":["CAN_ENROLL_IN_AUREUS"]}}}},"errors":[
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
    func `the conditional usage container maps pools and ignores credits-only siblings`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture([(200, Self.nestedUsage)])
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(abs((usage.primary?.usedPercent ?? -1) - 12) < 0.000_001)
        #expect(usage.primary?.windowMinutes == 300)
        #expect(usage.primary?.resetsAt != nil)
        #expect(abs((usage.secondary?.usedPercent ?? -1) - 3.42) < 0.000_001)
        #expect(usage.secondary?.windowMinutes == 10080)
        #expect(usage.secondary?.resetsAt != nil)
        #expect(usage.identity?.loginMethod == "Pro")
        #expect(await fixture.requests == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `permission answers under the conditional container reach the next account`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture(
            [(200, Self.nestedPermissionAnswer), (200, Self.usage)],
            expectedPaths: Array(Self.accountPaths.prefix(2)))
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `deferred usage in a later chunk is parsed`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine, fixture: Fixture([(200, Self.deferredUsage)]))
        #expect(abs((usage.primary?.usedPercent ?? -1) - 8) < 0.000_001)
        #expect(abs((usage.secondary?.usedPercent ?? -1) - 2) < 0.000_001)
        #expect(usage.identity?.loginMethod == "Pro")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a deferred denied null container still reaches the next account`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture(
            [(200, Self.deferredDeniedContainer), (200, Self.usage)],
            expectedPaths: Array(Self.accountPaths.prefix(2)))
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a deferred null container with a non-permission error stays query drift`(
        engine: ProviderPluginEngineKind) async
    {
        let fixture = Fixture([(200, Self.deferredDeniedContainerDrift), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a legacy permission error does not excuse nested null usage`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.nestedNullWithLegacyError), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a nested permission error does not excuse legacy null usage`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.legacyNullWithNestedError), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `an explicitly null usage-limits container with permission errors reaches the next account`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture(
            [(200, Self.deniedNullContainer), (200, Self.usage)],
            expectedPaths: Array(Self.accountPaths.prefix(2)))
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `an empty usage-limits container stays query drift`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.emptyContainer), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `credits-only responses stay query drift`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.creditsOnly), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a validation error without a viewer stays query drift`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.validationFailure), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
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
    func `a quota-less profile hands over to the next browser profile`(engine: ProviderPluginEngineKind) async throws {
        let emptyAccount = Self.permissionAnswer
        // A profile whose every index answers "no quota" is indistinguishable from a dead cookie, so
        // the next profile gets its turn instead of the fetch claiming a limit.
        let fixture = Fixture(
            Array(repeating: (200, emptyAccount), count: Self.accountPaths.count) + [(200, Self.usage)],
            expectedPaths: Self.accountPaths + [Fixture.defaultPath])
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == Self.accountPaths.count + 1)
        #expect(await fixture.sessions == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `an unrelated redirect on a secondary account still stops traversal`(engine: ProviderPluginEngineKind) async {
        let emptyAccount = Self.permissionAnswer
        // One browser profile only: the second response is the absent account index, not a new session.
        let fixture = Fixture(
            [(200, emptyAccount), (302, "must not be read")],
            expectedPaths: Self.accountPaths,
            maxSessions: 1,
            redirectLocation: "https://unrelated.example/")
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .apiFailure }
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
    func `permission answers everywhere end as authentication expired`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture([(200, Self.permissionAnswer)], expectedPaths: Self.accountPaths)
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .authenticationExpired }
        #expect(await fixture.requests == Self.accountPaths.count)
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
    func `Google sign in redirects allow the next browser candidate`(engine: ProviderPluginEngineKind) async throws {
        let fixture = Fixture(
            [(302, ""), (200, Self.usage)], redirectLocation: "https://accounts.google.com/ServiceLogin")
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unrelated redirects do not change browser identity`(engine: ProviderPluginEngineKind) async {
        let fixture = Fixture(
            [(302, ""), (200, Self.usage)], redirectLocation: "https://unrelated.example/")
        await #expect(throws: (any Error).self) { try await Self.fetch(engine, fixture: fixture) }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Google verification redirects stop without rejecting the account`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture(
            [(302, ""), (200, Self.usage)], redirectLocation: "https://www.google.com/sorry/index?private=query")
        let runtime = try BundledPluginTestSupport.runtime("gemini-web", engine: engine, transport: fixture)
        let rejected = Counter()
        await #expect {
            try await runtime.fetchUsage(
                cookieSessionResolver: { _, _ in await fixture.nextSession() },
                cookieSessionInvalidator: { _, _ in rejected.increment() })
        } throws: { error in
            guard let error = error as? ProviderFetchClassifiedError else { return false }
            return error.kind == .providerUnavailable && error.message.contains("browser verification")
                && !error.message.contains("private=query")
        }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
        #expect(rejected.value == 0)
    }

    @Test(
        arguments: BundledPluginTestSupport.engines,
        [#"{"code":7}"#, #"{"code":16}"#, #"{"details":[{"code":"UNAUTHENTICATED"}]}"#])
    func `null getUsageInfo without usage auth error still fails as query drift`(
        engine: ProviderPluginEngineKind,
        unrelatedStatus: String) async
    {
        let body = #"""
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},
          "errors":[
            {"message":"private-internal-error","path":["viewer","rpcs","getUsageInfo"],
             "extensions":{"status":{"code":13}}},
            {"message":"unrelated-auth","path":["viewer","if_workspace_upsell_enabled","rpcs","fetchRecommendations"],
             "extensions":{"status":\#(unrelatedStatus)}}
          ]}]
        """#
        let fixture = Fixture([(200, body), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { error in
            guard let error = error as? ProviderFetchClassifiedError else { return false }
            return error.kind == .parseFailure && !error.message.contains("private-internal-error")
        }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage auth errors from another batch entry do not reject the selected viewer`(
        engine: ProviderPluginEngineKind) async
    {
        let body = #"""
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},
          "errors":[{"path":["viewer","rpcs","getUsageInfo"],"extensions":{"status":{"code":13}}}]},
         {"errors":[{"path":["viewer","rpcs","getUsageInfo"],"extensions":{"status":{"code":16}}}]}]
        """#
        let fixture = Fixture([(200, body), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `null usage without a permission error remains drift`(engine: ProviderPluginEngineKind) async {
        let body = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}}}]"#
        let fixture = Fixture([(200, body), (200, Self.usage)])
        await #expect {
            try await Self.fetch(engine, fixture: fixture)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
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

    @Test(arguments: BundledPluginTestSupport.engines)
    func `explicit account index queries only that /u/N slot`(
        engine: ProviderPluginEngineKind) async throws
    {
        let fixture = Fixture(
            [(200, Self.usage)],
            expectedPaths: ["/u/2/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"])
        let usage = try await Self.fetch(engine, fixture: fixture, settings: ["ACCOUNT_INDEX": "2"])
        #expect(usage.primary?.usedPercent == 24)
        #expect(await fixture.requests == 1)
        #expect(await fixture.sessions == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unpaid browser session defers to a later browser with a paid subscription`(
        engine: ProviderPluginEngineKind) async throws
    {
        let freeBody = #"""
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"UNRECOGNIZED","pools":[
          {"poolType":"GXU_FIVE_HOURLY","percentageUsed":0},
          {"poolType":"GXU_WEEKLY","percentageUsed":0}
        ]}}}}}]
        """#
        let fixture = Fixture([(200, freeBody), (200, Self.usage)])
        let usage = try await Self.fetch(engine, fixture: fixture)
        #expect(usage.primary?.usedPercent == 24)
        #expect(usage.identity?.loginMethod == "Pro")
        #expect(await fixture.requests == 2)
        #expect(await fixture.sessions == 2)
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        fixture: Fixture,
        settings: [String: String] = [:]) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime("gemini-web", engine: engine, transport: fixture)
        return try await runtime.fetchUsage(
            settings: settings,
            cookieSessionResolver: { _, _ in await fixture.nextSession() })
    }

    private actor Fixture: ProviderHTTPTransport {
        static let defaultPath = "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
        let responses: [(Int, String)]
        let expectedPaths: [String]
        let maxSessions: Int
        let redirectLocation: String?
        var sessions = 0
        var requests = 0

        init(
            _ responses: [(Int, String)],
            expectedPaths: [String] = [Fixture.defaultPath],
            maxSessions: Int = .max,
            redirectLocation: String? = nil)
        {
            self.responses = responses
            self.expectedPaths = expectedPaths
            self.maxSessions = maxSessions
            self.redirectLocation = redirectLocation
        }

        func nextSession() -> ProviderPluginCookieSession? {
            guard self.sessions < min(self.responses.count, self.maxSessions) else { return nil }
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
                "2/5lDNmBrHIZkSoin7wYb4bP/STTnKMgWgTsrorauoKeg=")
            let variables = try #require(query.first { $0.name == "variables" }?.value)
            let actual = try #require(JSONSerialization.jsonObject(with: Data(variables.utf8)) as? NSDictionary)
            let expected = try #require(JSONSerialization.jsonObject(with: Data(#"""
            {"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},
             "workspaceRequest":{"recommendationsForSurfaceRequests":[]},"includeUsageLimits":true}
            """#.utf8)) as? NSDictionary)
            #expect(actual == expected)
            let (code, body) = self.responses[min(self.requests, self.responses.count - 1)]
            self.requests += 1
            var headers = ["Retry-After": "0"]
            if code == 302, let redirectLocation { headers["Location"] = redirectLocation }
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: code, httpVersion: nil, headerFields: headers)))
        }
    }
}
