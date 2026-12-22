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
        let groups = #"""
        {"orgs":[{"api_org_id":"sandbox","display_name":"Sandbox"},
        {"api_org_id":"primary","display_name":"Acme Research","is_default_org":true}]}
        """#
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "perplexity", transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let (status, body): (Int, String) = switch (url.host, url.path) {
                case ("www.perplexity.ai", "/rest/billing/credits"):
                    (404, #"{"detail":{"error_code":"no_ubb_customer"}}"#)
                case ("console.perplexity.ai", "/rest/pplx-api/v2/groups"): (200, groups)
                case ("console.perplexity.ai", "/rest/pplx-api/v2/groups/primary"):
                    (200, #"{"customerInfo":{"balance":12.3456}}"#)
                case ("console.perplexity.ai", "/rest/pplx-api/v2/groups/sandbox"):
                    (200, #"{"customerInfo":{"balance":0}}"#)
                default: (404, "{}")
                }
                return try (Data(body.utf8), #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
            })
        let usage = try await runtime
            .fetchUsage(cookieResolver: { _, domain in "authjs.session-token=fixture-\(domain)" })
        let text = CLIRenderer.renderText(
            provider: .perplexity,
            snapshot: usage,
            credits: nil,
            context: RenderContext(header: "Perplexity (web)", status: nil, useColor: false, resetStyle: .countdown))
        #expect(text == "== Perplexity (web) ==\nAPI balance\nAcme Research: $12.35\nSandbox: $0.00\nPlan: Api Console")
        let decoded = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(usage))
        #expect(decoded.details.first?.title == "API balance")
        #expect(decoded.details.first?.rows.map(\.label) == ["Acme Research", "Sandbox"])
        #expect(decoded.details.first?.rows.map(\.value) == ["$12.35", "$0.00"])
        #expect(decoded.providerCost == nil)
    }
}
