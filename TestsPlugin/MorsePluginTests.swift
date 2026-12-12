import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MorsePluginTests {
    /// Redacted `GET /v1/key` response for a key with a spend limit, in the documented shape.
    private static let limitedKey = """
    {"object":"key","id":"<key-id>","name":"example","prefix":"morse-test",\
    "created_at":"2026-11-24T04:31:29.020797Z","revoked_at":null,"last_used_at":"2026-11-30T09:30:49.229605Z",\
    "expires_at":null,"status":"active",\
    "allowed_ips":[],"min_privacy":"anon","min_tier":"anon","sealed_only":false,"privacy_veil":false,\
    "forward_settings":true,"spend_limit":{"limit_micros":3000000,"limit_credits":300,"reset":"never",\
    "spent_micros":244598,"spent_credits":24.4598,"resets_at":null},\
    "account":{"rate_limit_rpm":60,"concurrency_limit":5},"spend_remaining":{"micros":2755402,"credits":275.5402}}
    """

    /// Redacted `GET /v1/key` response for a key without a spend limit, which reads the account balance.
    private static let unlimitedKey = """
    {"object":"key","id":"<key-id>","name":"example","prefix":"morse-test","status":"active","spend_limit":null,\
    "account":{"balance_micros":1234567,"balance_credits":123.4567,"rate_limit_rpm":600,"concurrency_limit":10}}
    """

    private static func key(limit: String, spent: String, remaining: String, reset: String = "never") -> String {
        """
        {"spend_limit":{"limit_micros":\(limit),"reset":"\(reset)","spent_micros":\(spent),\
        "resets_at":\(reset == "never" ? "null" : "\"2026-12-01T00:00:00Z\"")},\
        "account":{"rate_limit_rpm":60,"concurrency_limit":5},"spend_remaining":{"micros":\(remaining)}}
        """
    }

    private static func balance(_ micros: String) -> String {
        #"{"spend_limit":null,"account":{"balance_micros":\#(micros),"rate_limit_rpm":60}}"#
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `limited key shows its spend meter and remaining amount without the account balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine)
        #expect(abs((usage.primary?.usedPercent ?? -1) - 8.153266666666667) < 0.000001)
        #expect(usage.primary?.resetDescription == "$0.24 / $3.00")
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.detailRow(label: "Remaining")?.value == "$2.76")
        #expect(usage.detailRow(label: "Limit")?.value == "$3.00")
        #expect(usage.detailRow(label: "Balance") == nil)
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unlimited key shows the account balance only`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine, body: Self.unlimitedKey)
        #expect(usage.primary == nil)
        #expect(usage.detailRow(label: "Balance")?.value == "$1.23")
        #expect(usage.detailRow(label: "Remaining") == nil)
        #expect(usage.detailRow(label: "Limit") == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `resetting, exhausted, and zero limits keep honest amounts`(engine: ProviderPluginEngineKind) async throws {
        let monthly = try await Self.fetch(
            engine,
            body: Self.key(limit: "5000000", spent: "1250000", remaining: "3750000", reset: "monthly"))
        #expect(monthly.primary?.usedPercent == 25)
        #expect(monthly.primary?.resetDescription == "$1.25 / $5.00")
        #expect(monthly.primary?.resetsAt == Date(timeIntervalSince1970: 1_796_083_200))
        #expect(monthly.detailRow(label: "Remaining")?.value == "$3.75")
        let exhausted = try await Self.fetch(engine, body: Self.key(limit: "3000000", spent: "3100000", remaining: "0"))
        #expect(exhausted.primary?.usedPercent == 100)
        #expect(exhausted.detailRow(label: "Remaining")?.value == "$0.00")
        let zero = try await Self.fetch(engine, body: Self.key(limit: "0", spent: "0", remaining: "0"))
        #expect(zero.primary == nil)
        #expect(zero.detailRow(label: "Remaining")?.value == "$0.00")
        #expect(zero.detailRow(label: "Limit")?.value == "$0.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `limited keys require the reported remaining amount`(engine: ProviderPluginEngineKind) async {
        let body = #"{"spend_limit":{"limit_micros":3000000,"spent_micros":1000000,"reset":"never"}}"#
        await #expect {
            try await Self.fetch(engine, body: body)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `account debt remains a negative balance`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine, body: Self.balance("-1250000"))
        #expect(usage.detailRow(label: "Balance")?.value == "-$1.25")
        #expect(usage.primary == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed key responses fail closed without disclosing the response`(
        engine: ProviderPluginEngineKind) async
    {
        for body in [
            "not-json", "[]", "{}", #"{"spend_limit":null,"account":{}}"#,
            #"{"spend_limit":[],"account":{"balance_micros":1000000}}"#,
            Self.balance("\"1000000\""),
            Self.balance("1000000.5"),
            Self.balance("1e309"),
            Self.key(limit: "null", spent: "0", remaining: "0"),
            Self.key(limit: "3000000", spent: "\"private-response-marker\"", remaining: "0"),
            Self.key(limit: "3000000", spent: "true", remaining: "0"),
            Self.key(limit: "3000000", spent: "0", remaining: "-1"),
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
                "Morse request failed. Try refreshing later.": "Localized fixture failure.",
            ])
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .providerUnavailable &&
                error.localizedDescription == "Localized fixture failure."
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String = Self.limitedKey,
        status: Int = 200,
        messages: [String: String] = [:]) async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "morse", engine: engine, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                #expect(request.url?.absoluteString == "https://inference.trymorse.ai/v1/key")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer morse-test-key")
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://inference.trymorse.ai")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        let encodedMessages = try JSONEncoder().encode(messages)
        let settingsMessages = try #require(String(bytes: encodedMessages, encoding: .utf8))
        do {
            let usage = try await runtime.fetchUsage(
                settings: ["MESSAGES": settingsMessages],
                secrets: ["MORSE_API_KEY": "morse-test-key"])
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
