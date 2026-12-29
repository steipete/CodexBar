import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct RouterPlusPluginTests {
    /// Redacted `GET /v1/usage` response in the documented shape.
    private static let passResponse = """
    {"balance_usd":0.98971,"credited_usd":1.0,"spent_usd":0.01029,"recent_attempts":[
    {"request_id":"pass-1","model":"deepseek/deepseek-v4.1-flash-1214","outcome":"completed",
    "cost_usd":0,"billing_source":"house","inference_cost_usd":0.0125,
    "inference_price_source":"platform_list","price_snapshot_id":"pass:deepseek-peak-2026-12"},
    {"request_id":"pass-2","model":"deepseek/deepseek-v4.1-flash-1214","outcome":"failed",
    "cost_usd":0,"billing_source":"house","inference_cost_usd":0.0075,
    "price_snapshot_id":"pass:deepseek-peak-2026-12"},
    {"request_id":"credit","model":"claude-sonnet-4-5","outcome":"completed","cost_usd":0.01,
    "billing_source":"house","inference_cost_usd":0.01,"price_snapshot_id":"5d2c"},
    {"request_id":"byok","model":"claude-sonnet-4-5","outcome":"completed","cost_usd":0,
    "billing_source":"byok","inference_cost_usd":null,"price_snapshot_id":null}]}
    """

    private static let usageResponse = """
    {"balance_usd":0.98971,"credited_usd":1.0,"spent_usd":0.01029,"recent_attempts":[{"request_id":"0b6f6a4e",\
    "deployment":"provider-b","model":"claude-sonnet-4-5","outcome":"completed","usage_provenance":"observed",\
    "input_tokens":1200,"output_tokens":350,"cost_usd":0.00669,"billing_source":"house",\
    "inference_cost_usd":0.00669,"inference_price_source":"platform_list","price_snapshot_id":"5d2c",\
    "fee_policy_version":"house-pass-through-v1","at":"2026-09-04T09:12:33.104Z"}]}
    """

    @Test(arguments: BundledPluginTestSupport.engines)
    func `documented response yields USD amounts without a quota window`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine)
        // Lifetime spend over lifetime credit is not a quota, so it must never reach session alerts.
        #expect(usage.primary == nil)
        #expect(usage.detailRow(label: "Balance")?.value == "$0.99")
        #expect(usage.detailRow(label: "Spent")?.value == "$0.01")
        #expect(usage.detailRow(label: "Credited")?.value == "$1.00")
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `zero credited and overspent balances preserve honest amounts`(
        engine: ProviderPluginEngineKind) async throws
    {
        let unused = try await Self.fetch(
            engine, body: #"{"balance_usd":0,"credited_usd":0,"spent_usd":0,"recent_attempts":[]}"#)
        #expect(unused.primary == nil)
        #expect(unused.detailRow(label: "Balance")?.value == "$0.00")
        #expect(unused.detailRow(label: "Spent")?.value == "$0.00")
        #expect(unused.detailRow(label: "Credited")?.value == "$0.00")
        let overspent = try await Self.fetch(
            engine, body: #"{"balance_usd":-10,"credited_usd":50,"spent_usd":60,"recent_attempts":[]}"#)
        #expect(overspent.primary == nil)
        #expect(overspent.detailRow(label: "Balance")?.value == "-$10.00")
        #expect(overspent.detailRow(label: "Spent")?.value == "$60.00")
        #expect(overspent.detailRow(label: "Credited")?.value == "$50.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass attempts report the draw and count from the last 20 attempts`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine, body: Self.passResponse)
        #expect(usage.primary == nil)
        #expect(usage.detailRow(label: "Balance")?.value == "$0.99")
        let pass = try #require(usage.details.first { $0.title == "RouterPlus Pass (last 20)" })
        #expect(pass.rows.map(\.label) == ["Usage", "Attempts"])
        #expect(pass.rows.map(\.value) == ["$0.02", "2"])
        #expect(usage.details.map(\.title) == ["Credits", "RouterPlus Pass (last 20)"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass attempts remain visible when the key has no balance fields`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            body: #"{"balance_usd":null,"credited_usd":null,"spent_usd":null,"recent_attempts":["# +
                #"{"cost_usd":0,"billing_source":"house","inference_cost_usd":0.5,"price_snapshot_id":"pass:deepseek-peak-2026-12"}]}"#)
        #expect(usage.details.map(\.title) == ["RouterPlus Pass (last 20)"])
        #expect(usage.detailRow(label: "Usage")?.value == "$0.50")
        #expect(usage.detailRow(label: "Attempts")?.value == "1")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass section stays hidden without Pass attempts`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine)
        #expect(usage.details.map(\.title) == ["Credits"])
        #expect(usage.detailRow(label: "Attempts") == nil)
        let empty = try await Self.fetch(
            engine, body: #"{"balance_usd":0,"credited_usd":0,"spent_usd":0,"recent_attempts":[]}"#)
        #expect(empty.details.map(\.title) == ["Credits"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed Pass attempts fail closed`(engine: ProviderPluginEngineKind) async {
        let pass = #"{"cost_usd":0,"billing_source":"house","inference_cost_usd":INVALID,"price_snapshot_id":SNAPSHOT}"#
        func body(_ invalid: String, snapshot: String = "\"pass:deepseek-peak-2026-12\"") -> String {
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0,"recent_attempts":["# +
                pass.replacingOccurrences(of: "INVALID", with: invalid).replacingOccurrences(of: "SNAPSHOT", with: snapshot) +
                "]}"
        }
        for invalid in ["null", "\"0.01\"", "-0.01", "1e309", "true"] {
            await #expect {
                try await Self.fetch(engine, body: body(invalid))
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
        for recent in [
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0}"#,
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0,"recent_attempts":{}}"#,
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0,"recent_attempts":[null]}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, body: recent)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `workspace bound keys without a balance fail with actionable guidance`(
        engine: ProviderPluginEngineKind) async throws
    {
        await #expect {
            try await Self.fetch(
                engine, body: #"{"balance_usd":null,"credited_usd":null,"spent_usd":null,"recent_attempts":[]}"#)
        } throws: { error in
            let classified = error as? ProviderFetchClassifiedError
            return classified?.kind == .parseFailure &&
                classified?.message.contains("did not report an account balance") == true
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed counters fail closed without disclosing the response`(engine: ProviderPluginEngineKind) async {
        for body in [
            "not-json", "[]", "{}",
            #"{"balance_usd":1,"credited_usd":1}"#,
            #"{"balance_usd":null,"credited_usd":1,"spent_usd":0}"#,
            #"{"balance_usd":1,"credited_usd":null,"spent_usd":0}"#,
            #"{"balance_usd":"1","credited_usd":1,"spent_usd":0}"#,
            #"{"balance_usd":1,"credited_usd":-1,"spent_usd":0}"#,
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":-1}"#,
            #"{"balance_usd":true,"credited_usd":1,"spent_usd":0}"#,
            #"{"balance_usd":1e309,"credited_usd":1,"spent_usd":0}"#,
            #"{"balance_usd":1,"credited_usd":1e309,"spent_usd":0}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, body: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP errors use classified recovery and never retry within a refresh`(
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
                    !error.localizedDescription.contains("private-response-marker") &&
                    (status != 401 || error.localizedDescription.contains("Check your API key in Settings."))
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `forbidden responses separate another region from key and account restrictions`(
        engine: ProviderPluginEngineKind) async
    {
        let region = "from another region that CodexBar does not support yet."
        let denied = "Check the key and account restrictions in the RouterPlus console."
        for (body, expected) in [
            (#"{"error":{"code":"wrong_region","message":"private-marker"}}"#, region),
            (#"{"error":{"message":"private-marker","metadata":{"error_type":"wrong_region"}}}"#, region),
            (#"{"error":{"code":"ip_not_allowed","message":"private-marker"}}"#, denied),
            (#"{"error":{"code":"email_not_verified","message":"wrong_region private-marker"}}"#, denied),
            (#"{"error":null}"#, denied), ("null", denied), ("<html>private-marker</html>", denied), ("", denied),
        ] {
            await #expect {
                try await Self.fetch(engine, body: body, status: 403)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .permissionDenied &&
                    error.localizedDescription.contains(expected) &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String = Self.usageResponse,
        status: Int = 200) async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "routerplus", engine: engine, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                #expect(request.url?.absoluteString == "https://api.routerplus.com/v1/usage")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tm_vk_fixture")
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://api.routerplus.com")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        do {
            let usage = try await runtime.fetchUsage(secrets: ["ROUTERPLUS_API_KEY": "tm_vk_fixture"])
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
