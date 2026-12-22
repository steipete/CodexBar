import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct OllamaModelUsageTests {
    private static let balance = #"{"included":{"allowance_usd":60,"balance_usd":45}}"#
    private static let key = ["OLLAMA_API_KEY": "fixture-key"]

    @Test(arguments: BundledPluginTestSupport.engines)
    func `disabled optional usage requests only the balance`(engine: ProviderPluginEngineKind) async throws {
        let calls = Counter()
        let runtime = try BundledPluginTestSupport.runtime(
            "ollama-api", engine: engine, transport: ProviderHTTPTransportHandler { request in
                calls.increment()
                #expect(request.url?.absoluteString == "https://ollama.com/api/balance")
                return try BundledPluginTestSupport.response(request, body: Self.balance)
            })
        let usage = try await runtime.fetchUsage(settings: ["OPTIONAL_USAGE": "false"], secrets: Self.key)
        #expect(usage.primary?.usedPercent == 25)
        #expect(calls.value == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `optional usage keeps both periods distinct and never supplies a wallet balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "ollama-api", engine: engine, transport: ProviderHTTPTransportHandler { request in
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                // Synthetic values using https://docs.ollama.com/api/cloud-usage
                let body: String = switch request.url?.absoluteString {
                case "https://ollama.com/api/balance": Self.balance
                case "https://ollama.com/api/usage?range=24h&group_by=model":
                    """
                    {"range":"24h","scope":"self","group_by":"model","totals":{"groups":[
                      {"model":"fixture-a","request_count":1,"usage_usd":0.001234,"input_tokens":55137620,
                       "cached_input_tokens":52061312,"output_tokens":397487},
                      {"model":"Credit balance","request_count":5},null]}}
                    """
                case "https://ollama.com/api/usage?range=30d&group_by=model":
                    """
                    {"range":"30d","granularity":"day","totals":{"groups":[{"model":"fixture-a","request_count":8}],
                      "remainder":{"request_count":2,"usage_usd":0.125}},"buckets":[
                      {"from":"2026-02-31T00:00:00Z","request_count":2},
                      {"from":"2026-12-20T00:00:00Z","request_count":10}]}
                    """
                default: throw URLError(.badURL)
                }
                return try BundledPluginTestSupport.response(request, body: body)
            })
        let usage = try await runtime.fetchUsage(settings: ["OPTIONAL_USAGE": "true"], secrets: Self.key)
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.detailRow(label: "Credit balance") == nil)
        try #require(usage.details.map(\.title) == [
            "Credits", "Models (last 24 hours)", "Models (last 30 days)", "Daily requests (UTC)",
        ])
        let row = try #require(usage.details[1].rows.first)
        #expect(row.value == "1 request · $0.001234")
        #expect(row.secondaryValue == "55.1M in · 52.1M cached · 397.5K out")
        #expect(usage.details[2].rows.map(\.label) == ["fixture-a", "Other models"])
        #expect(usage.details[2].rows.map(\.value) == ["8 requests", "2 requests · $0.13"])
        #expect(usage.details[3].chart?.points.map(\.label) == ["2026-12-20"])
        #expect(usage.details[3].chart?.points.first?.value == 10)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid or unavailable activity never hides a good balance`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "ollama-api", engine: engine, transport: ProviderHTTPTransportHandler { request in
                if request.url?.path == "/api/balance" {
                    return try BundledPluginTestSupport.response(request, body: Self.balance)
                }
                let status = request.url?.query?.contains("24h") == true ? 429 : 200
                return try BundledPluginTestSupport.response(request, body: "not JSON", status: status)
            })
        let usage = try await runtime.fetchUsage(settings: ["OPTIONAL_USAGE": "true"], secrets: Self.key)
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.details.map(\.title) == ["Credits"])
        #expect(usage.detailRow(label: "Monthly credits used")?.value == "$15.00")
    }

    @Test(.timeLimit(.minutes(1)), arguments: BundledPluginTestSupport.engines)
    func `slow activity is dropped at the optional deadline`(engine: ProviderPluginEngineKind) async throws {
        let options = ProviderPluginContextOptions(
            optionalRequestTimeoutSeconds: nil,
            waitForOptionalDeadline: { _, budget in #expect(budget == .seconds(1)) },
            waitForHTTPDeadline: { _, budget in
                if budget != .seconds(1) { try await BundledPluginTestSupport.suspendUntilCancelled() }
            })
        let runtime = try BundledPluginTestSupport.runtime(
            "ollama-api",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                if request.url?.path == "/api/usage" { try await BundledPluginTestSupport.suspendUntilCancelled() }
                return try BundledPluginTestSupport.response(request, body: Self.balance)
            },
            contextOptions: options)
        let usage = try await runtime.fetchUsage(settings: ["OPTIONAL_USAGE": "true"], secrets: Self.key)
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.details.map(\.title) == ["Credits"])
        #expect(usage.detailRow(label: "Monthly credits used")?.value == "$15.00")
    }
}
