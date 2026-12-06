import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct UncensoredLabsPluginTests {
    /// Redacted `GET /v1/key` sample matching the live UncensoredLabs response contract.
    private static let unlimitedKey = """
    {"object":"api_key","data":{"id":"key_fixture","name":"My Key","prefix":"ul_xxxx",\
    "created_at":1796537645,"last_used_at":1796537700,\
    "balance_nano":"10500000000","reserved_nano":"100000000","available_nano":"10400000000",\
    "balance_usd":10.5,"reserved_usd":0.1,"available_usd":10.4,\
    "spend_limit_nano":null,"spent_nano":"5000000000","key_held_nano":"0","remaining_spend_limit_nano":null,\
    "spend_limit_usd":null,"spent_usd":5.0,"key_held_usd":0.0,"remaining_spend_limit_usd":null,\
    "request_limit":null,"concurrency_limit":null,"model_allowlist":null,\
    "plan_id":"growth","discount_bps":500}}
    """

    private static func key(
        balance: String = "\"10500000000\"",
        reserved: String = "\"100000000\"",
        available: String = "\"10400000000\"",
        spent: String = "\"5000000000\"",
        limit: String = "null",
        remaining: String = "null") -> String
    {
        """
        {"object":"api_key","data":{"balance_nano":\(balance),"reserved_nano":\(reserved),\
        "available_nano":\(available),"spent_nano":\(spent),\
        "spend_limit_nano":\(limit),"remaining_spend_limit_nano":\(remaining)}}
        """
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unlimited key shows available balance reservation and total key spend`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine)
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity == nil)
        #expect(usage.detailRow(label: "Balance")?.value == "$10.40")
        #expect(usage.detailRow(label: "Reserved")?.value == "$0.10")
        #expect(usage.detailRow(label: "Remaining") == nil)
        #expect(usage.detailRow(label: "Limit") == nil)
        #expect(usage.detailRow(label: "Total usage")?.value == "$5.00")

        let idle = try await Self.fetch(
            engine,
            body: Self.key(balance: "\"369111372915\"", reserved: "\"0\"", available: "\"369111372915\""))
        #expect(idle.detailRow(label: "Balance")?.value == "$369.11")
        #expect(idle.detailRow(label: "Reserved") == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `limited exhausted and zero limit keys preserve honest amounts`(
        engine: ProviderPluginEngineKind) async throws
    {
        let limited = try await Self.fetch(
            engine,
            body: Self.key(
                balance: "\"369111372915\"",
                reserved: "\"2584048320\"",
                available: "\"366527324595\"",
                spent: "\"5000000000\"",
                limit: "\"10000000000\"",
                remaining: "\"4500000000\""))
        #expect(abs((limited.primary?.usedPercent ?? -1) - 55) < 0.000001)
        #expect(limited.primary?.resetDescription == "$5.50 / $10.00")
        #expect(limited.primary?.resetsAt == nil)
        #expect(limited.primary?.windowMinutes == nil)
        #expect(limited.detailRow(label: "Balance")?.value == "$366.53")
        #expect(limited.detailRow(label: "Reserved")?.value == "$2.58")
        #expect(limited.detailRow(label: "Remaining")?.value == "$4.50")
        #expect(limited.detailRow(label: "Limit")?.value == "$10.00")
        #expect(limited.detailRow(label: "Total usage")?.value == "$5.00")

        let exhausted = try await Self.fetch(
            engine,
            body: Self.key(limit: "\"10000000000\"", remaining: "\"0\""))
        #expect(exhausted.primary?.usedPercent == 100)
        #expect(exhausted.primary?.resetDescription == "$10.00 / $10.00")
        #expect(exhausted.detailRow(label: "Remaining")?.value == "$0.00")

        let zero = try await Self.fetch(
            engine,
            body: Self.key(limit: "\"0\"", remaining: "\"0\""))
        #expect(zero.primary == nil)
        #expect(zero.detailRow(label: "Remaining")?.value == "$0.00")
        #expect(zero.detailRow(label: "Limit")?.value == "$0.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed key responses fail closed without disclosing the response`(
        engine: ProviderPluginEngineKind) async
    {
        for body in [
            "not-json", "[]", "{}", #"{"data":[]}"#,
            #"{"data":{"balance_usd":10.5,"reserved_usd":0.1,"available_usd":10.4,"spent_usd":5.0}}"#,
            Self.key(limit: "\"10000000000\"", remaining: "null"),
            Self.key(limit: "null", remaining: "\"4500000000\""),
            Self.key().replacingOccurrences(of: "\"spend_limit_nano\":null,", with: ""),
            Self.key(available: "10400000000"),
            Self.key(available: "\"-1\""),
            Self.key(available: "\"10400000000.5\""),
            Self.key(available: "\"9007199254740992\""),
            Self.key(spent: "\"private-response-marker\""),
            Self.key(reserved: "true"),
            Self.key(balance: "null"),
        ] {
            await #expect {
                try await Self.fetch(engine, body: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP failures are classified without retrying or exposing server messages`(
        engine: ProviderPluginEngineKind) async
    {
        for status in [401, 403, 429, 500, 404] {
            let kind: ProviderFetchClassifiedError.Kind = switch status {
            case 401: .authenticationExpired
            case 403: .permissionDenied
            case 429: .rateLimited
            case 500: .providerUnavailable
            default: .apiFailure
            }
            await #expect {
                try await Self.fetch(engine, body: "private-response-marker", status: status)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `diagnostics use the host supplied translation`(engine: ProviderPluginEngineKind) async {
        await #expect {
            try await Self.fetch(engine, status: 500, messages: [
                "UncensoredLabs request failed. Try refreshing later.": "Localized fixture failure.",
            ])
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .providerUnavailable &&
                error.localizedDescription == "Localized fixture failure."
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String = Self.unlimitedKey,
        status: Int = 200,
        messages: [String: String] = [:]) async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "uncensoredlabs", engine: engine, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                #expect(request.url?.absoluteString == "https://uncensoredlabs.dev/v1/key")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ul_fixture")
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://uncensoredlabs.dev")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        do {
            let usage = try await runtime.fetchUsage(
                settings: ["MESSAGES": String(decoding: JSONEncoder().encode(messages), as: UTF8.self)],
                secrets: ["UNCENSOREDLABS_API_KEY": "ul_fixture"])
            #expect(await calls.value == 1)
            return usage
        } catch {
            #expect(await calls.value == 1)
            throw error
        }
    }

    private actor RequestCount {
        var value = 0
        func increment() { self.value += 1 }
    }
}
