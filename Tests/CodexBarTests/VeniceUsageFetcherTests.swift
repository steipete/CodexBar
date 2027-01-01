// not Bend: Swift Testing exercises both upstream plugin engines.
#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import CodexBarCore

struct VenicePluginGoldenTests {
    private struct BalanceCase: Sendable {
        var canConsume = true
        var currency = "\"DIEM\""
        var diem = "null"
        var usd = "null"
        var allocation = "null"
        let usedPercent: Double
        let description: String
    }

    @Test(arguments: [
        BalanceCase(
            diem: "90.5",
            allocation: "100.0",
            usedPercent: 9.5,
            description: "DIEM 90.50 / 100.00 epoch allocation"),
        BalanceCase(currency: "\"USD\"", usd: "25.75", usedPercent: 0, description: "$25.75 USD remaining"),
        BalanceCase(
            diem: "\"90.50\"",
            usd: "\"25.75\"",
            allocation: "\"100.0\"",
            usedPercent: 9.5,
            description: "DIEM 90.50 / 100.00 epoch allocation"),
        BalanceCase(
            currency: "\"BUNDLED_CREDITS\"",
            diem: "50.0",
            usd: "10.0",
            allocation: "100.0",
            usedPercent: 50,
            description: "DIEM 50.00 / 100.00 epoch allocation"),
        BalanceCase(
            currency: "\"USD\"",
            diem: "50.0",
            usd: "12.34",
            allocation: "100.0",
            usedPercent: 0,
            description: "$12.34 USD remaining"),
        BalanceCase(canConsume: false, currency: "\"USD\"", usd: "100.0", usedPercent: 100, description: "$100.00"),
        BalanceCase(
            diem: "75.0",
            allocation: "100.0",
            usedPercent: 25,
            description: "DIEM 75.00 / 100.00 epoch allocation"),
        BalanceCase(diem: "50.0", usedPercent: 0, description: "DIEM 50.00 remaining"),
        BalanceCase(currency: "\"USD\"", usd: "15.5", usedPercent: 0, description: "$15.50 USD remaining"),
        BalanceCase(
            currency: "\"USD\"",
            diem: "0.0",
            usd: "0.0",
            usedPercent: 100,
            description: "No Venice API balance available"),
        BalanceCase(currency: "null", usedPercent: 100, description: "No Venice API balance available"),
        BalanceCase(
            diem: "150.0",
            allocation: "100.0",
            usedPercent: 0,
            description: "DIEM 150.00 / 100.00 epoch allocation"),
    ])
    private func `balance fixtures match production goldens`(_ fixture: BalanceCase) async throws {
        let snapshot = try await Self.fetch("""
        {
          "canConsume": \(fixture.canConsume),
          "consumptionCurrency": \(fixture.currency),
          "balances": { "diem": \(fixture.diem), "usd": \(fixture.usd) },
          "diemEpochAllocation": \(fixture.allocation)
        }
        """)
        #expect(snapshot.primary?.usedPercent == fixture.usedPercent)
        #expect(snapshot.primary?.resetDescription == fixture.description)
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

    @Test(arguments: BundledPluginTestSupport.engines)
    func `blank USD does not hide a known DIEM balance`(engine: ProviderPluginEngineKind) async throws {
        let body = #"{"canConsume":false,"consumptionCurrency":"USD","balances":{"usd":"  ","diem":3}}"#
        let runtime = try BundledPluginTestSupport.runtime(
            "venice",
            engine: engine,
            transport: Self.transport(body: body))
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "fixture-key"])
        #expect(snapshot.primary?.resetDescription == "DIEM 3.00")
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

    @Test(arguments: BundledPluginTestSupport.engines)
    func `inference keys show bundled subscription credits alongside the prepaid USD balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.path == "/api/v1/billing/balance" {
                return try Self.response(request: request, status: 403, body: "{}")
            }
            #expect(request.url?.path == "/api/v1/api_keys/rate_limits")
            return try Self.response(request: request, body: """
            {"data":{"accessPermitted":true,"balances":{"USD":0.01,"DIEM":0,"BUNDLED_CREDITS":12.3456}}}
            """)
        }
        let runtime = try BundledPluginTestSupport.runtime("venice", engine: engine, transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "fixture-key"])
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "$0.01 USD remaining")
        let row = try #require(snapshot.details.first?.rows.first)
        #expect(row.label == "Subscription credits available")
        #expect(row.value == "1,234.56")
    }

    @Test
    func `billing preserves the USD window alongside subscription credits`() async throws {
        let snapshot = try await Self.fetch("""
        {"canConsume":true,"consumptionCurrency":"BUNDLED_CREDITS","balances":{"bundledCredits":5,"usd":1}}
        """)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.primary?.resetDescription == "$1.00 USD remaining")
        #expect(snapshot.details.first?.rows.first?.value == "500")
    }

    @Test
    func `subscription credits do not hide a measured DIEM window or blocked access`() async throws {
        let measured = try await Self.fetch("""
        {"canConsume":true,"consumptionCurrency":"BUNDLED_CREDITS",
        "balances":{"bundledCredits":5,"diem":3},"diemEpochAllocation":4}
        """)
        #expect(measured.primary?.usedPercent == 25)
        #expect(measured.details.first?.rows.first?.value == "500")
        let blocked = try await Self.fetch("""
        {"canConsume":false,"consumptionCurrency":"BUNDLED_CREDITS","balances":{"bundledCredits":5}}
        """)
        #expect(blocked.primary?.usedPercent == 100)
        #expect(blocked.details.first?.rows.first?.value == "500")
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
            {"data":{"accessPermitted":false,"balances":{"USD":-0.25,"DIEM":0,"BUNDLED_CREDITS":5}}}
            """)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "venice", transport: transport)
        let snapshot = try await runtime.fetchUsage(secrets: ["VENICE_API_KEY": "venice-test"])
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetDescription == "-$0.25")
        #expect(snapshot.details.first?.rows.first?.value == "500")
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
