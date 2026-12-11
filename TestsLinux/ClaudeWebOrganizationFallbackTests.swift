import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

@Suite(.serialized)
struct ClaudeWebOrganizationFallbackTests {
    private static let manualHeader = "sessionKey=sk-ant-fixture-session"

    private static let personalTeamAndAPIOrgsJSON = #"""
    [
      { "uuid": "org-personal", "name": "Personal", "capabilities": ["chat"] },
      { "uuid": "org-team", "name": "Acme Team", "capabilities": ["raven", "chat", "customer_terms:standard"] },
      { "uuid": "org-api", "name": "Acme API", "capabilities": ["api", "console_billing"] }
    ]
    """#

    private static let emptyUsageJSON = #"{"five_hour":null,"seven_day":null}"#

    private static let teamUsageJSON = #"""
    {
      "five_hour": { "utilization": 28, "resets_at": "2026-12-10T05:00:00.000Z" },
      "seven_day": { "utilization": 61, "resets_at": "2026-12-15T00:00:00.000Z" }
    }
    """#

    private static let accountJSON = #"""
    {
      "email_address": "member@acme.test",
      "memberships": [
        {
          "organization": {
            "uuid": "org-personal",
            "name": "Personal",
            "rate_limit_tier": "default_claude_free",
            "billing_type": null
          }
        },
        {
          "organization": {
            "uuid": "org-team",
            "name": "Acme Team",
            "rate_limit_tier": "default_claude_team",
            "billing_type": "stripe_subscription"
          },
          "seat_tier": "team_standard"
        }
      ]
    }
    """#

    @Test
    func `unpinned personal-first empty usage falls back to populated Team org and renders in CLI`() async throws {
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, Self.personalTeamAndAPIOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-personal/overage_spend_limit",
                 "/api/organizations/org-personal/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/organizations/org-team/usage":
                return try Self.json(url, Self.teamUsageJSON)
            case "/api/organizations/org-team/overage_spend_limit",
                 "/api/organizations/org-team/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Unexpected request path: \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: Self.manualHeader)
        }

        #expect(usage.sessionPercentUsed == 28)
        #expect(usage.weeklyPercentUsed == 61)
        #expect(usage.accountOrganizationID == "org-team")
        #expect(usage.accountOrganization == "Acme Team")
        #expect(usage.accountEmail == "member@acme.test")
        #expect(usage.loginMethod == "Claude Team Standard")
        #expect(recorded.values.filter { $0 == "/api/organizations" }.count == 1)
        #expect(!recorded.values.contains { $0.contains("org-api") })

        let now = Date(timeIntervalSince1970: 1_796_870_000)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: #require(usage.sessionPercentUsed),
                windowMinutes: 300,
                resetsAt: usage.sessionResetsAt,
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: #require(usage.weeklyPercentUsed),
                windowMinutes: 10080,
                resetsAt: usage.weeklyResetsAt,
                resetDescription: nil),
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .claude,
                accountEmail: usage.accountEmail,
                accountOrganization: usage.accountOrganization,
                loginMethod: usage.loginMethod))
        let rendered = CLIRenderer.renderText(
            provider: .claude,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(
                header: "Claude (web)",
                status: nil,
                useColor: false,
                resetStyle: .countdown),
            now: now)
        #expect(rendered.contains("Session: 72% left"))
        #expect(rendered.contains("Weekly: 39% left"))
        #expect(rendered.contains("Plan: Claude Team Standard"))
    }

    @Test
    func `explicit targetOrganizationID stays authoritative and never falls back to another org`() async throws {
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, Self.personalTeamAndAPIOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-personal/overage_spend_limit",
                 "/api/organizations/org-personal/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Pinned organization must not query \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(
                cookieHeader: Self.manualHeader,
                targetOrganizationID: "org-personal")
        }

        #expect(usage.sessionPercentUsed == nil)
        #expect(usage.weeklyPercentUsed == nil)
        #expect(usage.accountOrganizationID == "org-personal")
        #expect(usage.accountOrganization == "Personal")
        #expect(!recorded.values.contains { $0.contains("org-team") })
    }

    @Test
    func `spend-only first organization stays selected without probing later organizations`() async throws {
        let recorded = RecordedPaths()
        let overageJSON = #"{"monthly_credit_limit":100000,"used_credits":4132,"currency":"USD","is_enabled":true}"#
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, Self.personalTeamAndAPIOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-personal/overage_spend_limit":
                return try Self.json(url, overageJSON)
            case "/api/organizations/org-personal/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Spend-only primary organization must not query \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: Self.manualHeader)
        }

        #expect(usage.sessionPercentUsed == nil)
        #expect(usage.weeklyPercentUsed == nil)
        #expect(usage.extraUsageCost?.used == 41.32)
        #expect(usage.extraUsageCost?.limit == 1000)
        #expect(usage.accountOrganizationID == "org-personal")
        #expect(usage.accountOrganization == "Personal")
        #expect(!recorded.values.contains { $0.contains("org-team") })
    }

    @Test
    func `all-empty organizations retain the first organization empty result without failing`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, Self.personalTeamAndAPIOrgsJSON)
            case "/api/organizations/org-personal/usage",
                 "/api/organizations/org-team/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-personal/overage_spend_limit",
                 "/api/organizations/org-personal/prepaid/credits",
                 "/api/organizations/org-team/overage_spend_limit",
                 "/api/organizations/org-team/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Unexpected request path: \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: Self.manualHeader)
        }

        #expect(usage.sessionPercentUsed == nil)
        #expect(usage.weeklyPercentUsed == nil)
        #expect(usage.extraUsageCost == nil)
        #expect(usage.accountOrganizationID == "org-personal")
        #expect(usage.accountOrganization == "Personal")
    }

    @Test
    func `failing secondary organization is skipped so a later populated organization still recovers`() async throws {
        let threeOrgsJSON = #"""
        [
          { "uuid": "org-personal", "name": "Personal", "capabilities": ["chat"] },
          { "uuid": "org-denied", "name": "Suspended", "capabilities": ["chat"] },
          { "uuid": "org-team", "name": "Acme Team", "capabilities": ["raven", "chat"] }
        ]
        """#
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, threeOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-denied/usage":
                return try Self.json(url, #"{"error":"forbidden"}"#, status: 403)
            case "/api/organizations/org-team/usage":
                return try Self.json(url, Self.teamUsageJSON)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(
                cookieHeader: Self.manualHeader,
                includeUsageDetails: false,
                includePrepaidBalance: false)
        }

        #expect(usage.sessionPercentUsed == 28)
        #expect(usage.weeklyPercentUsed == 61)
        #expect(usage.accountOrganizationID == "org-team")
        #expect(usage.accountOrganization == "Acme Team")
    }

    @Test
    func `cloudflare challenge on fallback organization propagates immediately`() async {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, Self.personalTeamAndAPIOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-team/usage":
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: 403,
                    httpVersion: nil,
                    headerFields: ["cf-mitigated": "challenge"]))
                return (Data("Just a moment".utf8), response)
            default:
                return try Self.json(url, "{}", status: 404)
            }
        }

        await #expect {
            _ = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
                try await ClaudeWebAPIFetcher.fetchUsage(
                    cookieHeader: Self.manualHeader,
                    includeUsageDetails: false,
                    includePrepaidBalance: false)
            }
        } throws: { error in
            if case ClaudeWebAPIFetcher.FetchError.cloudflareChallenge = error { return true }
            return false
        }
    }

    @Test
    func `organization fallback probes are bounded to five candidates`() async throws {
        let orgs = (1...8).map { index in
            #"{"uuid":"org-\#(index)","name":"Org \#(index)","capabilities":["chat"]}"#
        }
        let orgsJSON = "[\(orgs.joined(separator: ","))]"
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, orgsJSON)
            case let path where path.hasSuffix("/usage"):
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(
                cookieHeader: Self.manualHeader,
                includeUsageDetails: false,
                includePrepaidBalance: false)
        }

        let usagePaths = recorded.values.filter { $0.hasSuffix("/usage") }
        #expect(usagePaths == (1...5).map { "/api/organizations/org-\($0)/usage" })
        #expect(usage.accountOrganizationID == "org-1")
    }

    @Test
    func `rate limit on fallback organization stops further probing and keeps primary result`() async throws {
        let threeOrgsJSON = #"""
        [
          { "uuid": "org-personal", "name": "Personal", "capabilities": ["chat"] },
          { "uuid": "org-limited", "name": "Rate Limited", "capabilities": ["chat"] },
          { "uuid": "org-team", "name": "Acme Team", "capabilities": ["raven", "chat"] }
        ]
        """#
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, threeOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-limited/usage":
                return try Self.json(url, "{}", status: 429)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Must stop probing after 429; unexpected request \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(
                cookieHeader: Self.manualHeader,
                includeUsageDetails: false,
                includePrepaidBalance: false)
        }

        #expect(usage.accountOrganizationID == "org-personal")
        #expect(!recorded.values.contains { $0.contains("org-team") })
    }

    @Test(arguments: ["/usage", "/overage_spend_limit"])
    func `fallback time budget expires cleanly and retains primary empty response`(
        hangingEndpoint: String) async throws
    {
        let threeOrgsJSON = #"""
        [
          { "uuid": "org-personal", "name": "Personal", "capabilities": ["chat"] },
          { "uuid": "org-slow", "name": "Slow Org", "capabilities": ["chat"] },
          { "uuid": "org-team", "name": "Acme Team", "capabilities": ["raven", "chat"] }
        ]
        """#
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, threeOrgsJSON)
            case "/api/organizations/org-personal/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-personal/overage_spend_limit",
                 "/api/organizations/org-personal/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/organizations/org-slow\(hangingEndpoint)":
                try await Task.sleep(for: .seconds(5))
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-slow/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Budget expiry must stop before querying \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let start = ContinuousClock.now
        let usage = try await ClaudeWebOrganizationFallbackBudget.$budgetOverrideForTesting.withValue(
            .milliseconds(80))
        {
            try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
                try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: Self.manualHeader)
            }
        }
        let elapsed = start.duration(to: ContinuousClock.now)

        #expect(elapsed < .seconds(2))
        #expect(usage.accountOrganizationID == "org-personal")
        #expect(usage.accountOrganization == "Personal")
        #expect(usage.sessionPercentUsed == nil)
        #expect(!recorded.values.contains { $0.contains("org-team") })
    }

    @Test(arguments: ["/overage_spend_limit", "/prepaid/credits"])
    func `optional endpoint rate limit on fallback organization stops further probing`(
        rateLimitedEndpoint: String) async throws
    {
        let threeOrgsJSON = #"""
        [
          { "uuid": "org-personal", "name": "Personal", "capabilities": ["chat"] },
          { "uuid": "org-limited", "name": "Limited Org", "capabilities": ["chat"] },
          { "uuid": "org-team", "name": "Acme Team", "capabilities": ["raven", "chat"] }
        ]
        """#
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, threeOrgsJSON)
            case "/api/organizations/org-personal/usage",
                 "/api/organizations/org-limited/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-limited\(rateLimitedEndpoint)":
                return try Self.json(url, "{}", status: 429)
            case "/api/organizations/org-personal/overage_spend_limit",
                 "/api/organizations/org-personal/prepaid/credits",
                 "/api/organizations/org-limited/overage_spend_limit",
                 "/api/organizations/org-limited/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            case "/api/account":
                return try Self.json(url, Self.accountJSON)
            default:
                Issue.record("Must stop probing after optional 429; unexpected request \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        let usage = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: Self.manualHeader)
        }

        #expect(usage.accountOrganizationID == "org-personal")
        #expect(!recorded.values.contains { $0.contains("org-team") })
    }

    @Test(arguments: ["/overage_spend_limit", "/prepaid/credits"])
    func `optional endpoint cloudflare challenge on fallback organization propagates immediately`(
        challengedEndpoint: String) async
    {
        let threeOrgsJSON = #"""
        [
          { "uuid": "org-personal", "name": "Personal", "capabilities": ["chat"] },
          { "uuid": "org-challenged", "name": "Challenged Org", "capabilities": ["chat"] },
          { "uuid": "org-team", "name": "Acme Team", "capabilities": ["raven", "chat"] }
        ]
        """#
        let recorded = RecordedPaths()
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            recorded.append(url.path)
            switch url.path {
            case "/api/organizations":
                return try Self.json(url, threeOrgsJSON)
            case "/api/organizations/org-personal/usage",
                 "/api/organizations/org-challenged/usage":
                return try Self.json(url, Self.emptyUsageJSON)
            case "/api/organizations/org-challenged\(challengedEndpoint)":
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: 403,
                    httpVersion: nil,
                    headerFields: ["cf-mitigated": "challenge"]))
                return (Data("Just a moment".utf8), response)
            case "/api/organizations/org-personal/overage_spend_limit",
                 "/api/organizations/org-personal/prepaid/credits",
                 "/api/organizations/org-challenged/overage_spend_limit",
                 "/api/organizations/org-challenged/prepaid/credits":
                return try Self.json(url, "{}", status: 404)
            default:
                Issue.record("Must stop probing after optional Cloudflare challenge; unexpected \(url.path)")
                return try Self.json(url, "{}", status: 404)
            }
        }

        await #expect {
            _ = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
                try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: Self.manualHeader)
            }
        } throws: { error in
            if case ClaudeWebAPIFetcher.FetchError.cloudflareChallenge = error { return true }
            return false
        }
        #expect(!recorded.values.contains { $0.contains("org-team") })
    }

    private static func json(_ url: URL, _ body: String, status: Int = 200) throws -> (Data, URLResponse) {
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }

    private final class RecordedPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        func append(_ path: String) {
            self.lock.withLock { self.storage.append(path) }
        }

        var values: [String] {
            self.lock.withLock { self.storage }
        }
    }
}
