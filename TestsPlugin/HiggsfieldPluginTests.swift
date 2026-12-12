import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct HiggsfieldPluginTests {
    private static let workspace = "ac271652-abcd-433b-9204-2e64930d2d06"

    @Test(arguments: BundledPluginTestSupport.engines)
    func `only credits and the optional plan are published for the selected workspace`(
        engine: ProviderPluginEngineKind) async throws
    {
        let body = #"{"credits":12.375,"subscription_plan_type":"plus","email":"private@example.invalid"}"#
        let usage = try await Self.fetch(engine, body: body)
        #expect(usage.detailRow(label: "Balance")?.value == "12.375")
        #expect(usage.identity?.providerID == .higgsfield)
        #expect(usage.identity?.loginMethod == "plus")
        #expect(usage.identity?.accountEmail == nil)
        #expect(usage.primary == nil && usage.secondary == nil && usage.tertiary == nil)
        #expect(usage.providerCost == nil)
        let zero = try await Self.fetch(engine, body: #"{"credits":0,"subscription_plan_type":null}"#)
        #expect(zero.detailRow(label: "Balance")?.value == "0")
        #expect(zero.identity == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid balances never turn into zero credits`(engine: ProviderPluginEngineKind) async {
        for body in [
            "private-marker", "null", "[]", "{}", #"{"credits":null}"#, #"{"credits":true}"#,
            #"{"credits":"private-marker"}"#, #"{"credits":-1}"#, #"{"credits":1e309}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, body: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `errors give recovery advice without exposing credentials or the response`(
        engine: ProviderPluginEngineKind) async
    {
        let failures: [Int: ProviderFetchClassifiedError.Kind] = [
            401: .authenticationExpired, 403: .permissionDenied, 429: .rateLimited,
            502: .providerUnavailable, 422: .apiFailure,
        ]
        for (status, kind) in failures {
            await #expect {
                try await Self.fetch(engine, body: "private-marker", status: status)
            } throws: { error in
                let message = error.localizedDescription
                return (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    (message.contains("higgsfield auth login") || message.contains("Try")) &&
                    !message.contains("private-marker") && !message.contains("fixture-token")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid workspace stops before transport`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "higgsfield", engine: engine, transport: ProviderHTTPTransportHandler { _ in
                Issue.record("Unexpected request")
                throw URLError(.badURL)
            })
        for workspace in ["", "bad\r\nX-Injected: value"] {
            await #expect {
                try await runtime.fetchUsage(
                    settings: ["WORKSPACE_ID": workspace], secrets: ["ACCESS_TOKEN": "fixture-token"])
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .missingCredential
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `manual cycle estimates only the plan share of the live balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let cycle = ["CYCLE_ALLOWANCE": "100", "CYCLE_EXTRA": "30.5", "CYCLE_RESET": "4102444800"]
        let usage = try await Self.fetch(
            engine,
            body: #"{"credits":105.5,"subscription_plan_type":"plus","email":"private@example.invalid"}"#,
            cycle: cycle)
        let window = try #require(usage.primary)
        #expect(window.title == "Estimated plan credits")
        #expect(window.usedPercent == 25)
        #expect(window.quotaLimit == 100)
        #expect(window.quotaUnit == "credits")
        #expect(window.resetsAt == Date(timeIntervalSince1970: 4_102_444_800))
        #expect(window.windowMinutes == nil)
        #expect(usage.dataConfidence == .estimated)
        #expect(usage.subscriptionRenewsAt == nil)
        #expect(usage.identity?.accountEmail == nil)
        #expect(usage.identity?.loginMethod == "plus")
        #expect(usage.detailRow(label: "Balance")?.value == "105.5")
        #expect(usage.detailRow(label: "Plan credits")?.value == "75 / 100")
        #expect(usage.detailRow(label: "Extra credits")?.value == "30.5")
        let exhausted = try await Self.fetch(engine, body: #"{"credits":30.5}"#, cycle: cycle)
        #expect(exhausted.primary?.usedPercent == 100)
        let zeroExtra = ["CYCLE_ALLOWANCE": "100", "CYCLE_EXTRA": "0", "CYCLE_RESET": "4102444800"]
        let full = try await Self.fetch(engine, body: #"{"credits":100}"#, cycle: zeroExtra)
        #expect(full.primary?.usedPercent == 0)
        #expect(full.detailRow(label: "Extra credits") == nil)
        let fractional = try await Self.fetch(
            engine,
            body: #"{"credits":0.4}"#,
            cycle: ["CYCLE_ALLOWANCE": "0.3", "CYCLE_EXTRA": "0.1", "CYCLE_RESET": "4102444800"])
        #expect(fractional.primary?.usedPercent == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid stale or contradictory inputs leave the reported balance intact`(
        engine: ProviderPluginEngineKind) async throws
    {
        for (limit, extra, reset) in [
            ("0", "0", "4102444800"), ("100", "", "4102444800"), ("100", "0", "1"),
            ("100", "-1", "4102444800"), ("100", "60", "4102444800"), ("10", "0", "4102444800"),
        ] {
            let usage = try await Self.fetch(
                engine,
                body: #"{"credits":50}"#,
                cycle: ["CYCLE_ALLOWANCE": limit, "CYCLE_EXTRA": extra, "CYCLE_RESET": reset])
            #expect(usage.primary == nil)
            #expect(usage.detailRow(label: "Balance")?.value == "50")
            #expect(usage.detailRow(label: "Plan credits") == nil)
            #expect(usage.dataConfidence == .exact)
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String,
        status: Int = 200,
        cycle: [String: String] = [:]) async throws -> UsageSnapshot
    {
        let calls = Counter()
        let runtime = try BundledPluginTestSupport.runtime(
            "higgsfield", engine: engine, transport: ProviderHTTPTransportHandler { request in
                calls.increment()
                #expect(request.url?
                    .absoluteString == "https://fnf-api-gw.higgsfield.ai/fnf/developer/v2alpha/account/balance")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
                #expect(request.value(forHTTPHeaderField: "hf-workspace-id") == Self.workspace)
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
                return try BundledPluginTestSupport.response(request, body: body, status: status)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://fnf-api-gw.higgsfield.ai")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        defer { #expect(calls.value == 1) }
        return try await runtime.fetchUsage(
            settings: cycle.merging(["WORKSPACE_ID": Self.workspace]) { _, id in id },
            secrets: ["ACCESS_TOKEN": "fixture-token"])
    }
}
