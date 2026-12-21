import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeWebOrganizationFallbackTests {
    static let empty = #"{"five_hour":null,"seven_day":null}"#
    static let team = #"{"five_hour":{"utilization":28},"seven_day":{"utilization":61}}"#

    @Test
    func `personal Free followed by Team recovers quotas and the matching membership`() async throws {
        let (usage, paths) = try await Self.load()
        #expect(usage.primary?.usedPercent == 28)
        #expect(usage.secondary?.usedPercent == 61)
        #expect(usage.identity?.accountOrganization == "Example Team")
        #expect(usage.identity?.loginMethod == "Claude Team Standard")
        #expect(usage.identity?.accountEmail == "member@example.test")
        #expect(paths.filter { $0 == "/api/organizations" }.count == 1)
        #expect(paths.filter { $0 == "/api/account" }.count == 1)
        #expect(!paths.contains { $0.contains("org-api") })
    }

    @Test
    func `known organization never borrows another membership plan`() {
        let data = Data(#"""
        {"email_address":"member@example.test","memberships":[
          {"organization":{"uuid":"org-personal","rate_limit_tier":"default_claude_pro"}}]}
        """#.utf8)
        let account = ClaudeWebAPIFetcher.parseAccountInfo(data, orgId: "org-team")
        #expect(account?.email == "member@example.test")
        #expect(account?.loginMethod == nil)
    }

    @Test
    func `explicit empty organization stays authoritative`() async throws {
        let (usage, paths) = try await Self.load(target: "org-personal")
        #expect(usage.primary == nil)
        #expect(usage.identity?.accountOrganization == "Personal")
        #expect(!paths.contains { $0.contains("org-team") })
    }

    @Test
    func `spend only primary does not fall back`() async throws {
        let (usage, paths) = try await Self.load(primarySpend: true)
        #expect(usage.primary == nil)
        #expect(usage.providerCost?.used == 41.32)
        #expect(usage.providerCost?.limit == 1000)
        #expect(usage.identity?.accountOrganization == "Personal")
        #expect(!paths.contains { $0.contains("org-team") })
    }

    @Test
    func `all empty organizations retain the first result and skip API only orgs`() async throws {
        let (usage, paths) = try await Self.load(teamUsage: Self.empty)
        #expect(usage.primary == nil)
        #expect(usage.identity?.accountOrganization == "Personal")
        #expect(paths.contains("/api/organizations/org-team/usage"))
        #expect(!paths.contains { $0.contains("org-api") })
    }

    @Test
    func `empty fallback stops after five distinct eligible organizations`() async throws {
        let (_, paths) = try await Self.load(teamUsage: Self.empty, extraOrganizations: 6)
        #expect(paths.filter { $0.hasSuffix("/usage") }.count == 5)
        #expect(!paths.contains { $0.contains("org-api") })
    }

    @Test
    func `slow secondary usage preserves primary before the caller timeout`() async throws {
        let usage = try await Self.stalledFallback("/usage")
        #expect(usage.primary == nil)
        #expect(usage.identity?.accountOrganization == "Personal")
    }

    @Test
    func `slow optional billing preserves recovered Team quotas`() async throws {
        let usage = try await Self.stalledFallback("/overage_spend_limit")
        #expect(usage.primary?.usedPercent == 28)
        #expect(usage.identity?.accountOrganization == "Example Team")
    }

    @Test(arguments: ["/overage_spend_limit", "/prepaid/credits"])
    func `optional billing rate limits preserve recovered Team quotas`(endpoint: String) async throws {
        let (usage, paths) = try await Self.load(terminalEndpoint: endpoint, terminalStatus: 429)
        #expect(usage.primary?.usedPercent == 28)
        #expect(usage.identity?.accountOrganization == "Example Team")
        #expect(!paths.contains { $0.contains("org-last") })
        if endpoint == "/overage_spend_limit" {
            #expect(!paths.contains("/api/organizations/org-team/prepaid/credits"))
        }
    }

    @Test(arguments: [ClaudeWebOrganizationFallbackTests.empty, ClaudeWebOrganizationFallbackTests.team])
    func `primary billing rate limits stop all further probes`(primaryUsage: String) async throws {
        let (usage, paths) = try await Self.load(
            primaryUsage: primaryUsage,
            terminalEndpoint: "/overage_spend_limit",
            terminalStatus: 429,
            terminalOrganization: "org-personal")
        #expect(usage.primary?.usedPercent == (primaryUsage == Self.team ? 28 : nil))
        #expect(usage.identity?.accountOrganization == "Personal")
        #expect(!paths.contains { $0.contains("org-team") })
        #expect(!paths.contains("/api/organizations/org-personal/prepaid/credits"))
    }

    @Test(arguments: ["/usage", "/overage_spend_limit", "/prepaid/credits"])
    func `rate limits stop fallback requests`(endpoint: String) async throws {
        let (usage, paths) = try await Self.load(teamUsage: Self.empty, terminalEndpoint: endpoint, terminalStatus: 429)
        #expect(usage.identity?.accountOrganization == "Personal")
        #expect(!paths.contains { $0.contains("org-last") })
    }

    @Test(arguments: ["/usage", "/overage_spend_limit", "/prepaid/credits"])
    func `Cloudflare challenges remain terminal`(endpoint: String) async {
        await #expect {
            _ = try await Self.load(teamUsage: Self.empty, terminalEndpoint: endpoint, terminalStatus: 403)
        } throws: { error in
            if case ClaudeWebAPIFetcher.FetchError.cloudflareChallenge = error { return true }
            return false
        }
    }

    @Test(arguments: [true, false], [true, false])
    func `organization selection preserves unexpired Duet independently of visibility`(
        active: Bool, showOptional: Bool) async throws
    {
        let reset = active ? "2099-12-12T14:00:00Z" : "2000-12-12T14:00:00Z"
        let primary = #"""
        {"maple_sundial":{"started":true,"limit_dollars":500,"remaining_dollars":375.25,
          "resets_at":"\#(reset)","ends_at":"2100-01-09T07:59:59Z"}}
        """#
        let (usage, paths) = try await Self.load(primaryUsage: primary, includeOptionalUsage: showOptional)
        #expect(usage.identity?.accountOrganization == (active ? "Personal" : "Example Team"))
        #expect(paths.contains("/api/organizations/org-team/usage") == !active)
        #expect(usage.details.first { $0.title == "Claude Duet credit" }?.rows.first?.usageValue
            == (active && showOptional ? 375.25 : nil))
        #expect(usage.primary?.usedPercent == (active ? nil : 28))
    }

    private static func stalledFallback(_ endpoint: String) async throws -> UsageSnapshot {
        let started = HeldRequestGate()
        defer { Task { await started.open() } }
        // Fire the fallback timer only after its request starts. Real timers can wake in either order on a busy runner.
        let sleep: @Sendable (Duration) async throws -> Void = { budget in
            guard ClaudeWebHTTPTransport.fallbackDeadline != nil else {
                try await Task.sleep(for: budget)
                return
            }
            await started.wait()
            try Task.checkCancellation()
            #expect(budget <= .milliseconds(3750))
        }
        let (usage, paths) = try await BoundedTaskJoinTiming.$sleep.withValue(sleep) {
            try await Self.load(stall: (endpoint, started), timeout: 4)
        }
        #expect(paths.contains("/api/organizations/org-team" + endpoint))
        return usage
    }

    static func load(
        target: String? = nil,
        primaryUsage: String = ClaudeWebOrganizationFallbackTests.empty,
        primarySpend: Bool = false,
        teamUsage: String = ClaudeWebOrganizationFallbackTests.team,
        stall: (endpoint: String, started: HeldRequestGate)? = nil,
        timeout: TimeInterval = 10,
        terminalEndpoint: String? = nil,
        terminalStatus: Int = 200,
        terminalOrganization: String = "org-team",
        extraOrganizations: Int = 0,
        includeOptionalUsage: Bool = true) async throws -> (UsageSnapshot, [String])
    {
        let paths = Requests()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            await paths.record(url.path)
            let body: String
            var status = 200
            var headers: [String: String] = [:]
            if let stall, url.path == "/api/organizations/org-team" + stall.endpoint {
                let caller = try #require(ClaudeWebHTTPTransport.callerDeadline)
                let fallback = try #require(ClaudeWebHTTPTransport.fallbackDeadline)
                #expect(fallback <= caller.advanced(by: .milliseconds(-250)))
                await stall.started.open()
                try await Task.sleep(for: .seconds(30))
            }
            if let terminalEndpoint, url.path == "/api/organizations/" + terminalOrganization + terminalEndpoint {
                body = "{}"
                status = terminalStatus
                if status == 403 { headers["cf-mitigated"] = "challenge" }
            } else {
                switch url.path {
                case "/api/organizations":
                    let last = terminalEndpoint == nil ? "" :
                        #",{"uuid":"org-last","name":"Last","capabilities":["chat"]}"#
                    let extras = (0..<extraOrganizations).map { index in
                        #",{"uuid":"org-extra-\#(index)","name":"Extra","capabilities":["chat"]}"#
                    }.joined()
                    body = #"""
                    [{"uuid":"org-personal","name":"Personal","capabilities":["chat"]},
                     {"uuid":"org-team","name":"Example Team",
                      "capabilities":["raven","chat","customer_terms:standard"]},
                     {"uuid":"org-api","name":"API","capabilities":["api","console_billing"]}\#(last)\#(extras)]
                    """#
                case "/api/organizations/org-personal/usage": body = primaryUsage
                case "/api/organizations/org-team/usage": body = teamUsage
                case "/api/organizations/org-personal/overage_spend_limit" where primarySpend:
                    body = #"{"monthly_credit_limit":100000,"used_credits":4132,"currency":"USD","is_enabled":true}"#
                case let path where path.hasPrefix("/api/organizations/org-extra-") && path.hasSuffix("/usage"):
                    body = Self.empty
                case "/api/account":
                    body = #"""
                    {"email_address":"member@example.test","memberships":[
                      {"organization":{"uuid":"org-personal","rate_limit_tier":"default_claude_free"}},
                      {"organization":{"uuid":"org-team","rate_limit_tier":"default_claude_team",
                        "billing_type":"stripe_subscription"},"seat_tier":"team_standard"}]}
                    """#
                default:
                    #expect(url.path.hasSuffix("/overage_spend_limit") || url.path.hasSuffix("/prepaid/credits"))
                    body = "{}"
                    status = 404
                }
            }
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: headers)))
        }
        let browser = BrowserDetection(cacheTTL: 0)
        let fetcher = ClaudeUsageFetcher(
            browserDetection: browser,
            environment: [:],
            dataSource: .web,
            manualCookieHeader: "sessionKey=sk-ant-fixture-session",
            webOrganizationID: target,
            includePrepaidBalance: includeOptionalUsage)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .web,
            includeCredits: false,
            includeOptionalUsage: includeOptionalUsage,
            webTimeout: timeout,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: fetcher,
            browserDetection: browser)
        let result = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebFetchStrategy(browserDetection: browser, usageLoader: { _ in
                try await fetcher.loadLatestUsage()
            }).fetch(context)
        }
        return await (result.usage, paths.snapshot())
    }

    private actor Requests {
        var paths: [String] = []
        func record(_ path: String) { self.paths.append(path) }
        func snapshot() -> [String] { self.paths }
    }
}
