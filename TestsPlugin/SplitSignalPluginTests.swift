import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SplitSignalPluginTests {
    private static let hostedBalance = """
    {"mode":"hosted","balance_usd":7.5,"limit_usd":10.0,"used_usd":2.5,"plan":"light"}
    """

    @Test(arguments: BundledPluginTestSupport.engines)
    func `hosted balance reports allowance window and detail rows`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine)
        #expect(abs((usage.primary?.usedPercent ?? -1) - 25) < 0.000001)
        #expect(usage.primary?.resetDescription == "$2.50 / $10.00")
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.detailRow(label: "Remaining")?.value == "$7.50")
        #expect(usage.detailRow(label: "Limit")?.value == "$10.00")
        #expect(usage.detailRow(label: "Used")?.value == "$2.50")
        #expect(usage.detailRow(label: "Plan")?.value == "light")
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `zero limit BYOK balance omits primary meter while keeping detail rows`(
        engine: ProviderPluginEngineKind) async throws
    {
        let body = #"{"mode":"hosted","balance_usd":0,"limit_usd":0,"used_usd":0,"plan":"byok"}"#
        let usage = try await Self.fetch(engine, body: body)
        #expect(usage.primary == nil)
        #expect(usage.detailRow(label: "Remaining")?.value == "$0.00")
        #expect(usage.detailRow(label: "Limit")?.value == "$0.00")
        #expect(usage.detailRow(label: "Used")?.value == "$0.00")
        #expect(usage.detailRow(label: "Plan")?.value == "byok")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed balance responses fail closed without disclosing the response`(
        engine: ProviderPluginEngineKind) async
    {
        for body in [
            "not-json",
            "[]",
            "null",
            #"{"balance_usd":"private-response-marker","limit_usd":10,"used_usd":2.5}"#,
            #"{"balance_usd":7.5,"limit_usd":"bad","used_usd":2.5}"#,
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
                "SplitSignal request failed. Try refreshing later.": "Localized fixture failure.",
            ])
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .providerUnavailable &&
                error.localizedDescription == "Localized fixture failure."
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String = Self.hostedBalance,
        status: Int = 200,
        messages: [String: String] = [:]) async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "splitsignal", engine: engine, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                #expect(request.url?.absoluteString == "https://consumer.splitsignal.ai/api/balance")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ss_fixture")
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://consumer.splitsignal.ai")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        do {
            let usage = try await runtime.fetchUsage(
                settings: ["MESSAGES": String(decoding: JSONEncoder().encode(messages), as: UTF8.self)],
                secrets: ["SPLITSIGNAL_API_KEY": "ss_fixture"])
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
