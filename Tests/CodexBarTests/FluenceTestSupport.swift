import Foundation
import Testing
@testable import CodexBarCore

enum FluenceTestSupport {
    static let now = Date(timeIntervalSince1970: 1_797_249_600) // 2026-12-14 12:00 UTC
    static let keyBody = #"""
    {"data":{"label":"Eval","limit":null,"usage":0,"limit_remaining":null,"limit_reset":null,
    "is_free_tier":false,"is_provisioning_key":false,"rate_limit":{"requests":-1,"interval":"1m"},"plan":null}}
    """#
    static let plan = #"""
    {"id":"fixture-plan","interval":"month","status":"active","included_nano":"100000000000",
    "granted_nano":"100000000000","spent_nano":"15600000000","left_nano":"84400000000",
    "used_percent":15.6,"resets_at":"2027-01-01T00:00:00Z","renews_at":"2027-01-01T00:00:00Z","ends_at":null}
    """#
    static let accountBody = #"""
    {"balance_nano":"25000000000","reserved_nano":"0","run_reserved_nano":"0","bonus_balance_nano":"0",
    "paid_balance_nano":"25000000000","plan_balance_nano":"84400000000","plan":null,
    "first_topup_offer":false,"concurrency_limit":50}
    """#
    static let summaryBody = #"""
    {"stats":{"as_of":"2026-12-14T12:00:00Z","days":[
    {"day":"2026-11-30","input_tokens":"100","output_tokens":"10","cached_tokens":"50",
    "requests":1,"charged_nano":"1000000000","models":[{"model_id":"fixture/model-a"}]},
    {"day":"2026-12-13","input_tokens":"100","output_tokens":"10","cached_tokens":"50",
    "requests":2,"charged_nano":2000000000,"models":[{"model_id":"fixture/model-a"}]},
    {"day":"2026-12-14","tokens":"6114435","requests":56,"charged_nano":"23146567",
    "input_tokens":"6094521","cached_tokens":"5758720","output_tokens":"19914","reasoning_tokens":"8075",
    "images":"0","video_seconds":"0","speech_characters":"0","models":[
    {"model_id":"fixture/model-b","tokens":"6114435","requests":56,"charged_nano":"23146567"}]}],
    "requests":59,"successful":59,"charged_nano":"3023146567","input_tokens":"6094721",
    "cached_tokens":"5758820","output_tokens":"19934","reasoning_tokens":"8075","saved_nano":"5758720",
    "average_ttft_ms":5781,"average_duration_ms":6496,"backfill_complete":true,"projection_lag_ms":17160}}
    """#

    static func snapshot(
        engine: ProviderPluginEngineKind,
        keyBody: String = Self.keyBody,
        keyStatus: Int = 200,
        accountBody: String = Self.accountBody,
        accountStatus: Int = 200,
        summaryBody: String = Self.summaryBody,
        summaryStatus: Int = 200,
        transportErrorPath: String? = nil,
        transportError: URLError.Code = .timedOut) async throws -> UsageSnapshot
    {
        let transport = ProviderHTTPTransportHandler { request in
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
            #expect(request.url?.host == "api.fluence.cloud")
            #expect(request.url?.query == nil)
            if request.url?.path == transportErrorPath { throw URLError(transportError) }
            let body: String
            let status: Int
            switch request.url?.path {
            case "/v1/key": (body, status) = (keyBody, keyStatus)
            case "/v1/account": (body, status) = (accountBody, accountStatus)
            case "/v1/usage/summary": (body, status) = (summaryBody, summaryStatus)
            default:
                Issue.record("Unexpected Fluence fixture request")
                throw URLError(.unsupportedURL)
            }
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }
        return try await BundledPluginTestSupport.runtime("fluence", engine: engine, transport: transport)
            .fetchUsage(secrets: ["FLUENCE_API_KEY": "fixture-key"], now: Self.now)
    }
}
