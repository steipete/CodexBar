#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import CodexBarCore

struct VenicePluginGoldenTests {
    @Test
    func `DIEM balance fixture matches the production golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "DIEM",
          "balances": { "diem": 90.50, "usd": null },
          "diemEpochAllocation": 100.0
        }
        """)
        #expect(snapshot.primary?.usedPercent == 9.5)
        #expect(snapshot.primary?.resetDescription == "DIEM 90.50 / 100.00 epoch allocation")
    }

    @Test
    func `USD balance fixture matches the production golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "USD",
          "balances": { "diem": null, "usd": 25.75 },
          "diemEpochAllocation": null
        }
        """)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "$25.75 USD remaining")
    }

    @Test
    func `string-encoded balances and allocation match the production golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "DIEM",
          "balances": { "diem": "90.50", "usd": "25.75" },
          "diemEpochAllocation": "100.0"
        }
        """)
        #expect(snapshot.primary?.usedPercent == 9.5)
        #expect(snapshot.primary?.resetDescription == "DIEM 90.50 / 100.00 epoch allocation")
    }

    @Test
    func `bundled credits prefer DIEM allocation when both balances are present`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "BUNDLED_CREDITS",
          "balances": { "diem": 50.0, "usd": 10.0 },
          "diemEpochAllocation": 100.0
        }
        """)
        #expect(snapshot.primary?.usedPercent == 50)
        #expect(snapshot.primary?.resetDescription == "DIEM 50.00 / 100.00 epoch allocation")
    }

    @Test
    func `USD currency wins when both balances are present`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "USD",
          "balances": { "diem": 50.0, "usd": 12.34 },
          "diemEpochAllocation": 100.0
        }
        """)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "$12.34 USD remaining")
    }

    @Test
    func `non-consumable fixture is exhausted`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": false,
          "consumptionCurrency": "USD",
          "balances": { "diem": null, "usd": 100.0 },
          "diemEpochAllocation": null
        }
        """)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == "$100.00")
    }

    @Test(arguments: [
        ("USD", "0.09549", "3", "$0.10"),
        ("USD", "-0.25", "3", "-$0.25"),
        ("DIEM", "0.5", "0", "DIEM 0.00"),
        ("DIEM", "0.5", "-2", "DIEM -2.00"),
        ("DIEM", "0.5", "null", "$0.50"),
        ("USD", "null", "3", "DIEM 3.00"),
        ("USD", "null", "null", "Balance unavailable for API calls"),
    ])
    func `blocked calls retain the known balance without claiming it can be spent`(
        currency: String, usd: String, diem: String, expected: String) async throws
    {
        let snapshot = try await Self.fetch("""
        {"canConsume":false,"consumptionCurrency":"\(currency)",
         "balances":{"usd":\(usd),"diem":\(diem)},"diemEpochAllocation":100}
        """)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == expected)
    }

    @Test
    func `DIEM allocation progress matches the production golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "DIEM",
          "balances": { "diem": 75.0, "usd": null },
          "diemEpochAllocation": 100.0
        }
        """)
        #expect(snapshot.primary?.usedPercent == 25)
        #expect(snapshot.primary?.resetDescription == "DIEM 75.00 / 100.00 epoch allocation")
    }

    @Test
    func `DIEM without allocation matches the production golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "DIEM",
          "balances": { "diem": 50.0, "usd": null },
          "diemEpochAllocation": null
        }
        """)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "DIEM 50.00 remaining")
    }

    @Test
    func `USD-only balance matches the production golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "USD",
          "balances": { "diem": null, "usd": 15.50 },
          "diemEpochAllocation": null
        }
        """)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "$15.50 USD remaining")
    }

    @Test
    func `zero balances match the exhausted golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "USD",
          "balances": { "diem": 0.0, "usd": 0.0 },
          "diemEpochAllocation": null
        }
        """)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == "No Venice API balance available")
    }

    @Test
    func `null balances match the exhausted golden`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": null,
          "balances": { "diem": null, "usd": null },
          "diemEpochAllocation": null
        }
        """)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == "No Venice API balance available")
    }

    @Test
    func `identity stays scoped to Venice`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "DIEM",
          "balances": { "diem": 90.0, "usd": null },
          "diemEpochAllocation": 100.0
        }
        """)
        #expect(snapshot.identity?.providerID == .venice)
        #expect(snapshot.identity?.accountEmail == nil)
        #expect(snapshot.identity?.accountOrganization == nil)
        #expect(snapshot.identity?.loginMethod == nil)
    }

    @Test(arguments: [#"[{ "canConsume": true }]"#, "{ invalid json }"])
    func `malformed fixtures fail the JS contract`(_ body: String) async throws {
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "venice",
            transport: Self.transport(body: body))
        await #expect(throws: ProviderPluginError.self) {
            _ = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "fixture-key"])
        }
    }

    @Test
    func `used percentage clamps to zero`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": true,
          "consumptionCurrency": "DIEM",
          "balances": { "diem": 150.0, "usd": null },
          "diemEpochAllocation": 100.0
        }
        """)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "DIEM 150.00 / 100.00 epoch allocation")
    }

    @Test
    func `plugin request uses the billing endpoint and bearer token`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            #expect(request.url?.absoluteString == "https://api.venice.ai/api/v1/billing/balance")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer venice-test")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            return try Self.response(request: request, body: """
            {"canConsume":true,"consumptionCurrency":"USD","balances":{"diem":null,"usd":1},"diemEpochAllocation":null}
            """)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        #expect(snapshot.primary?.resetDescription == "$1.00 USD remaining")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `inference keys fall back to the key balance when billing needs an admin key`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ProviderHTTPTransportHandler { request in
            switch request.url?.absoluteString {
            case "https://api.venice.ai/api/v1/billing/balance":
                return try Self.response(request: request, status: 401, body: #"{"error":"Admin API key required"}"#)
            case "https://api.venice.ai/api/v1/api_keys/rate_limits":
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer venice-test")
                return try Self.response(request: request, body: """
                {"data":{"accessPermitted":true,"apiTier":{"id":"paid","isCharged":true},
                "balances":{"USD":12.5,"DIEM":0,"BUNDLED_CREDITS":0},"keyExpiration":null,"rateLimits":[]}}
                """)
            default:
                Issue.record("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return try Self.response(request: request, status: 404, body: "{}")
            }
        }
        let runtime = try BundledPluginTestSupport.runtime("venice", engine: engine, transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "$12.50 USD remaining")
    }

    @Test
    func `key balance fallback reports blocked access as exhausted`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.path == "/api/v1/billing/balance" {
                return try Self.response(request: request, status: 401, body: "{}")
            }
            return try Self.response(request: request, body: """
            {"data":{"accessPermitted":false,"balances":{"USD":0,"DIEM":3.5}}}
            """)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == "DIEM 3.50")
    }

    @Test
    func `blocked fallback keys keep a USD-only balance`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.path == "/api/v1/billing/balance" {
                return try Self.response(request: request, status: 401, body: "{}")
            }
            return try Self.response(request: request, body: """
            {"data":{"accessPermitted":false,"balances":{"USD":12.5,"DIEM":0}}}
            """)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription?.contains("12.50") == true)
        #expect(snapshot.primary?.resetDescription?.contains("DIEM") == false)
    }

    @Test
    func `blocked fallback keys keep a negative USD balance`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.path == "/api/v1/billing/balance" {
                return try Self.response(request: request, status: 401, body: "{}")
            }
            return try Self.response(request: request, body: """
            {"data":{"accessPermitted":false,"balances":{"USD":-0.25,"DIEM":0}}}
            """)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == "-$0.25")
    }

    @Test(arguments: [429, 503])
    func `fallback service errors report the fallback status`(status: Int) async throws {
        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.path == "/api/v1/billing/balance" {
                return try Self.response(request: request, status: 401, body: "{}")
            }
            return try Self.response(request: request, status: status, body: #"{"error":"unavailable"}"#)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        await #expect {
            _ = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        } throws: { error in
            String(describing: error).contains("Venice API error: HTTP \(status)")
        }
    }

    @Test
    func `rejected keys still report the billing status`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(request: request, status: 401, body: "{}")
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        await #expect {
            _ = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        } throws: { error in
            String(describing: error).contains("Venice API error: HTTP 401")
        }
    }

    @Test
    func `server errors do not fall back to the key balance`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            #expect(request.url?.path == "/api/v1/billing/balance")
            return try Self.response(request: request, status: 500, body: "{}")
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        await #expect(throws: ProviderPluginError.self) {
            _ = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        }
    }

    static func fetch(_ body: String) async throws -> UsageSnapshot {
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "venice",
            transport: Self.transport(body: body))
        return try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "fixture-key"])
    }

    private static func transport(body: String) -> ProviderHTTPTransportHandler {
        ProviderHTTPTransportHandler { request in
            try Self.response(request: request, body: body)
        }
    }

    private static func response(
        request: URLRequest,
        status: Int = 200,
        body: String) throws -> (Data, URLResponse)
    {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }
}
#endif
