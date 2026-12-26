import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct VercelMonthlyWindowPluginTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `granted Token Pass exposes the monthly sentinel and omits it without a grant`(
        engine: ProviderPluginEngineKind) async throws
    {
        let granted = try await Self.fetch(
            engine,
            tokenPass: #"{"granted":"100","remaining":"60","resets_at":"2026-08-01T00:00:00Z"}"#)
        let monthly = try #require(granted.extraRateWindows?.first)
        #expect(monthly.id == "token-pass-monthly")
        #expect(monthly.window.windowMinutes == ProviderPaceCapability.monthlyWindowSentinelMinutes)
        #expect(monthly.window.usedPercent == 40)

        let ungranted = try await Self.fetch(
            engine,
            tokenPass: #"{"granted":"0","remaining":"60","resets_at":"2026-08-01T00:00:00Z"}"#)
        #expect(ungranted.extraRateWindows == nil)
    }

    private static func fetch(_ engine: ProviderPluginEngineKind, tokenPass: String) async throws -> UsageSnapshot {
        let body = #"{"balance":"50","total_used":"10","token_pass":\#(tokenPass)}"#
        let runtime = try BundledPluginTestSupport.runtime(
            "vercel", engine: engine, transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.absoluteString == "https://ai-gateway.vercel.sh/v1/credits")
                return try BundledPluginTestSupport.response(request, body: body)
            })
        return try await runtime.fetchUsage(settings: [:], secrets: ["AI_GATEWAY_API_KEY": "fixture-key"])
    }
}
