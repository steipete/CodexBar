import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct PerplexityCreditFormattingTests {
    @Test(arguments: [
        (0.0, 300.0, "0/300 credits"),
        (300.0, 300.0, "300/300 credits"),
        (1.6, 10.9, "2/10 credits"),
        (-0.25, 10.9, "0/10 credits"),
        (1e20, 2e20, "100000000000000000000/200000000000000000000 credits"),
    ])
    func `credit descriptions retain zero rounding and large counts on every platform`(
        used: Double,
        total: Double,
        expected: String) async throws
    {
        let data = Data("""
        {
          "balance_cents": 0,
          "renewal_date_ts": 1743000000,
          "current_period_purchased_cents": 0,
          "credit_grants": [{"type":"recurring","amount_cents":\(total)}],
          "total_usage_cents": \(used)
        }
        """.utf8)
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "perplexity", transport: ProviderHTTPTransportHandler { request in
                (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
        let usage = try await runtime.fetchUsage(
            now: Date(timeIntervalSince1970: 1_740_000_000),
            cookieResolver: { _, _ in "authjs.session-token=fixture" })

        #expect(usage.primary?.resetDescription == expected)
        #expect(usage.secondary?.resetDescription == "0/0 bonus")
        #expect(usage.tertiary?.resetDescription == "0/0 credits")
    }

    @Test
    func `console API balances render separately in CLI text and JSON output`() async throws {
        let now = Date(timeIntervalSince1970: 1_740_000_000)
        let noUBB = Data(#"{"detail":{"error_code":"no_ubb_customer"}}"#.utf8)
        let groups = Data(#"""
        {
          "orgs": [
            { "api_org_id": "org-sandbox", "display_name": "Sandbox", "is_default_org": false },
            { "api_org_id": "org-primary", "display_name": "Acme Research", "is_default_org": true }
          ]
        }
        """#.utf8)
        let primaryDetail = Data(#"{"customerInfo":{"balance":12.3456,"pending_balance":0}}"#.utf8)
        let sandboxDetail = Data(#"{"customerInfo":{"balance":0,"pending_balance":0}}"#.utf8)
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "perplexity",
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let (status, body): (Int, Data) = switch (url.host, url.path) {
                case ("www.perplexity.ai", "/rest/billing/credits"): (404, noUBB)
                case ("console.perplexity.ai", "/rest/pplx-api/v2/groups"): (200, groups)
                case ("console.perplexity.ai", "/rest/pplx-api/v2/groups/org-primary"): (200, primaryDetail)
                case ("console.perplexity.ai", "/rest/pplx-api/v2/groups/org-sandbox"): (200, sandboxDetail)
                default: (404, Data("{}".utf8))
                }
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                return (body, response)
            },
            timeout: PerplexityProviderDescriptor.webTimeout)
        let usage = try await runtime.fetchUsage(
            now: now,
            cookieResolver: { _, domain in
                "__Secure-next-auth.session-token=\(domain == "console.perplexity.ai" ? "console" : "www")"
            })

        let text = CLIRenderer.renderText(
            provider: .perplexity,
            snapshot: usage,
            credits: nil,
            context: RenderContext(
                header: "Perplexity (web)",
                status: nil,
                useColor: false,
                resetStyle: .countdown),
            now: now)
        #expect(text == [
            "== Perplexity (web) ==",
            "Acme Research: $12.35",
            "Sandbox: $0.00",
            "Plan: Api Console",
        ].joined(separator: "\n"))

        let encoded = try JSONEncoder().encode(usage)
        let decoded = try JSONDecoder().decode(UsageSnapshot.self, from: encoded)
        #expect(decoded.details.first?.title == "API balance")
        #expect(decoded.details.first?.rows.map(\.label) == ["Acme Research", "Sandbox"])
        #expect(decoded.details.first?.rows.map(\.value) == ["$12.35", "$0.00"])
        #expect(decoded.providerCost == nil)
    }
}
