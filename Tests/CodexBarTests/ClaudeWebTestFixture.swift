import Foundation
import Testing
@testable import CodexBarCore

enum ClaudeWebTestFixture {
    static func withIsolatedCookieCache<T>(_ operation: () async throws -> T) async rethrows -> T {
        let legacyBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-web-test-fixture-\(UUID().uuidString)", isDirectory: true)
        return try await KeychainCacheStore
            .withServiceOverrideForTesting("claude-web-test-fixture-\(UUID().uuidString)") {
                try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacyBase) {
                    KeychainCacheStore.setTestStoreForTesting(true)
                    defer { KeychainCacheStore.setTestStoreForTesting(false) }
                    CookieHeaderCache.resetDisplayCacheForTesting()
                    defer { CookieHeaderCache.resetDisplayCacheForTesting() }
                    return try await operation()
                }
            }
    }

    static func withClaudeWebStub<T>(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data),
        operation: () async throws -> T) async rethrows -> T
    {
        let transport = ProviderHTTPTransportHandler { request in
            let (response, data) = try handler(request)
            return (data, response)
        }
        return try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await operation()
        }
    }

    static func response(
        for request: URLRequest,
        setCookie: String?) throws -> (HTTPURLResponse, Data)
    {
        let url = try #require(request.url)
        switch url.path {
        case "/api/organizations":
            return self.jsonResponse(
                url: url,
                body: #"[{"uuid":"org-123","name":"Test Org","capabilities":["chat"]}]"#,
                setCookie: setCookie)
        case "/api/organizations/org-123/usage":
            return self.jsonResponse(
                url: url,
                body: """
                {
                  "five_hour": { "utilization": 11 },
                  "seven_day": { "utilization": 22 }
                }
                """,
                setCookie: setCookie)
        case "/api/account", "/api/organizations/org-123/overage_spend_limit":
            return self.jsonResponse(url: url, body: "{}", statusCode: 404, setCookie: setCookie)
        default:
            return self.jsonResponse(url: url, body: "{}", statusCode: 404, setCookie: setCookie)
        }
    }

    static func jsonResponse(
        url: URL,
        body: String,
        statusCode: Int = 200,
        setCookie: String?) -> (HTTPURLResponse, Data)
    {
        var headerFields = ["Content-Type": "application/json"]
        if let setCookie {
            headerFields["Set-Cookie"] = setCookie
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headerFields)!
        return (response, Data(body.utf8))
    }
}

extension ClaudeWebAPIFetcher {
    static func _parsePrepaidCreditsForTesting(_ data: Data) -> ProviderCostSnapshot? {
        guard let balance = ClaudeWebExtraUsageCost.parsePrepaidBalance(data) else { return nil }
        return ClaudeWebExtraUsageCost.applyingPrepaidBalance(balance, to: nil)
    }
}
