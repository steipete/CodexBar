import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct MeshyPluginTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `total balance ignores credit breakdowns without inventing a quota`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            body: #"{"balance":125,"monthly_credits":50,"permanent_credits":75,"monthly_resets_at":1793491200000}"#)
        #expect(usage.detailRow(label: "Balance")?.value == "125")
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
        let zero = try await Self.fetch(engine, body: #"{"balance":0}"#)
        #expect(zero.detailRow(label: "Balance")?.value == "0")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid balance responses do not expose server contents`(engine: ProviderPluginEngineKind) async {
        for body in [
            "not-json", "[]", "{}", #"{"balance":null}"#, #"{"balance":"private-response-marker"}"#,
            #"{"balance":true}"#, #"{"balance":-1}"#, #"{"balance":0.5}"#, #"{"balance":9007199254740992}"#,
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
    func `HTTP failures are classified without retries or server messages`(engine: ProviderPluginEngineKind) async {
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

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String,
        status: Int = 200) async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "meshy", engine: engine, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                #expect(request.url?.absoluteString == "https://api.meshy.ai/openapi/v1/balance")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer meshy_fixture")
                #expect(request.value(forHTTPHeaderField: "User-Agent") == "CodexBar/1.2.3")
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://api.meshy.ai")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        do {
            let usage = try await runtime.fetchUsage(
                settings: ["CLIENT_VERSION": "1.2.3"],
                secrets: ["MESHY_API_KEY": "meshy_fixture"])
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
