import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeWebOrganizationSelectionTests {
    @Test(arguments: [200, 403])
    func `empty or forbidden personal organization falls through to team quotas`(statusCode: Int) async throws {
        let usage = try await self.fetch(personalStatusCode: statusCode)
        #expect(usage.sessionPercentUsed == 12)
        #expect(usage.weeklyPercentUsed == 34)
        #expect(usage.accountOrganizationID == "team")
        #expect(usage.accountOrganization == "Synthetic Team")
        #expect(usage.loginMethod == "Claude Team")
    }

    @Test
    func `explicit organization pin never selects another organization`() async throws {
        let usage = try await self.fetch(target: "free")
        #expect(usage.accountOrganizationID == "free")
        #expect(usage.sessionPercentUsed == nil)
        #expect(usage.weeklyPercentUsed == nil)
    }

    @Test
    func `empty automatic organization selection fails instead of publishing empty usage`() async {
        await #expect(throws: (any Error).self) {
            try await self.fetch(teamUsage: #"{"five_hour":null,"seven_day":null}"#)
        }
    }

    @Test
    func `spend only organization remains usable`() async throws {
        let usage = try await self.fetch(teamUsage: #"{"extra_usage":{"monthly_limit":100000,"used_credits":4132}}"#)
        #expect(usage.accountOrganizationID == "team")
        #expect(usage.extraUsageCost?.used == 41.32)
        #expect(usage.extraUsageCost?.limit == 1000)
    }

    @Test
    func `supplemental spend on a later organization remains usable`() async throws {
        let usage = try await self.fetch(
            teamUsage: #"{"five_hour":null,"seven_day":null}"#,
            teamOverage: #"{"is_enabled":true,"monthly_credit_limit":100000,"used_credits":4132,"currency":"USD"}"#)
        #expect(usage.accountOrganizationID == "team")
        #expect(usage.extraUsageCost?.used == 41.32)
        #expect(usage.extraUsageCost?.limit == 1000)
    }

    @Test
    func `missing selected membership never borrows another organizations plan`() {
        let data = Data(#"{"memberships":[{"organization":{"uuid":"other","rate_limit_tier":"claude_max"}}]}"#.utf8)
        let account = ClaudeWebAPIFetcher._parseAccountInfoForTesting(data, orgId: "team")
        #expect(account?.loginMethod == nil)
    }

    @Test(arguments: [404, 403])
    func `optional organization failure preserves spend but authentication still fails`(statusCode: Int) async throws {
        let spending = #"{"extra_usage":{"monthly_limit":100000,"used_credits":4132}}"#
        let usage = try await self.fetch(personalUsage: spending, teamStatusCode: statusCode)
        #expect(usage.accountOrganizationID == "free")
        #expect(usage.extraUsageCost?.used == 41.32)
        let error = await #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
            try await self.fetch(personalUsage: spending, teamStatusCode: 401)
        }
        #expect(error?.localizedDescription == ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription)
    }

    private func fetch(
        target: String? = nil,
        personalStatusCode: Int = 200,
        personalUsage: String = #"{"five_hour":null,"seven_day":null}"#,
        teamStatusCode: Int = 200,
        teamUsage: String = #"{"five_hour":{"utilization":12},"seven_day":{"utilization":34}}"#,
        teamOverage: String? = nil)
        async throws -> ClaudeWebAPIFetcher.WebUsageData
    {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Cookie") == "sessionKey=sk-ant-synthetic")
            let body: String
            switch url.path {
            case "/api/organizations":
                body = """
                [{"uuid":"free","capabilities":["chat"]},
                 {"uuid":"api","capabilities":["api","other"]},
                 {"uuid":"team","name":"Synthetic Team","capabilities":["raven","chat"]}]
                """
            case "/api/organizations/free/usage":
                body = personalUsage
            case "/api/organizations/team/usage":
                #expect(target == nil, "A pinned organization must not fall through")
                body = teamUsage
            case "/api/organizations/free/overage_spend_limit":
                body = "{}"
            case "/api/organizations/team/overage_spend_limit":
                body = try #require(teamOverage)
            case "/api/account":
                body = """
                {"email_address":"synthetic@example.com","memberships":[
                  {"organization":{"uuid":"free","rate_limit_tier":"free"}},
                  {"organization":{"uuid":"team","rate_limit_tier":"claude_team"}}]}
                """
            default:
                Issue.record("Unexpected request: \(url.path)")
                body = "{}"
            }
            let code = switch url.path {
            case "/api/organizations/free/usage": personalStatusCode
            case "/api/organizations/team/usage": teamStatusCode
            case "/api/organizations/free/overage_spend_limit": 404
            default: 200
            }
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: code, httpVersion: nil, headerFields: nil)))
        }
        return try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebAPIFetcher.fetchUsage(
                cookieHeader: "sessionKey=sk-ant-synthetic",
                targetOrganizationID: target,
                includeUsageDetails: teamOverage != nil,
                includePrepaidBalance: false)
        }
    }
}
