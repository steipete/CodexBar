import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
extension CredentialNotificationTests.RefreshIntegrationTests {
    @Test
    func `MiniMax refresh keeps China retry, browser recovery, and page quota on 2049 envelopes and optional 401`()
        async throws
    {
        let cookieEnvelopeBody = Data("""
        {"base_resp":{"status_code":2049,"status_msg":"cookie is required"},"data":{}}
        """.utf8)
        let html75 = """
        <script id="__NEXT_DATA__">{"modelRemains":[{"current_interval_total_count":100,\
        "current_interval_usage_count":25}],"currentSubscribeTitle":"Max"}</script>
        """
        try await self.withIsolatedCookieCache {
            defer { CookieHeaderCache.clear(provider: .minimax) }

            // 1. Global token-plan 404 -> Global legacy 2049 cookie envelope -> China 200 quota -> quota, 0 alerts.
            let chinaRecovered = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxAPIToken = "sk-cp-fixture"
                    $0.minimaxCookieSource = .off
                },
                handler: { request in
                    if request.url?.host == "api.minimax.io" {
                        if request.url?.path == "/v1/token_plan/remains" {
                            return Self.httpResponse(for: request, statusCode: 404, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 200, body: cookieEnvelopeBody)
                    }
                    return Self.httpResponse(
                        for: request,
                        statusCode: 200,
                        body: Data(Self.miniMaxQuotaJSON.utf8))
                })
            #expect(chinaRecovered.alerts == 0)
            #expect(chinaRecovered.usage?.primary != nil)
            #expect(chinaRecovered.error == nil)
            #expect(chinaRecovered.requests.map { "\($0.url?.host ?? "")\($0.url?.path ?? "")" } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
            ])

            // 2. Cached web session bearer receives 2049 -> cookie-only retry succeeds, 0 alerts.
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=stale-bearer",
                sourceLabel: "Safari")
            let cookieRetryRecovered = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxCookieSource = .auto
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.contains("coding-plan") || path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-bearer" {
                            return Self.httpResponse(for: request, statusCode: 200, body: cookieEnvelopeBody)
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(Self.miniMaxQuotaJSON.utf8))
                    }
                    return Self.httpResponse(
                        for: request,
                        statusCode: 200,
                        body: Data(#"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#.utf8))
                })
            #expect(cookieRetryRecovered.alerts == 0)
            #expect(cookieRetryRecovered.usage?.primary != nil)
            #expect(cookieRetryRecovered.error == nil)

            // 3. Manual web session with usable HTML quota + optional remains HTTP 401/403 -> quota, 0 alerts.
            for statusCode in [401, 403] {
                let htmlKept = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIRegion = .chinaMainland
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-html"
                    },
                    handler: { request in
                        let path = request.url?.path ?? ""
                        if path == "/console/usage" {
                            return Self.httpResponse(
                                for: request,
                                statusCode: 200,
                                body: Data(html75.utf8),
                                headers: ["Content-Type": "text/html"])
                        }
                        if path.contains("remains") {
                            return Self.httpResponse(for: request, statusCode: statusCode, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#.utf8))
                    })
                #expect(htmlKept.alerts == 0)
                #expect(htmlKept.usage?.primary?.usedPercent == 75)
                #expect(htmlKept.error == nil)
            }

            // 4. Primary fetch HTTP 401 when HTML fails still sends 1 alert.
            let primary401 = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .chinaMainland
                    $0.minimaxCookieSource = .manual
                    $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=expired"
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(primary401.alerts == 1)
            #expect(primary401.usage == nil)
            #expect(primary401.error != nil)
        }
    }
}
