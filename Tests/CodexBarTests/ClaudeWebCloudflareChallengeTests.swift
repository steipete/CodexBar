import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct ClaudeWebCloudflareChallengeTests {
    private static let expectedChallengeMessage =
        "claude.ai is behind a Cloudflare challenge, often caused by VPN or datacenter networks. " +
        "Re-authenticating will not help. Switch Claude Usage source to OAuth in Settings " +
        "(Usage credits balance will be unavailable), or try a different network."

    @Test(arguments: [
        (403, ["cf-mitigated": "challenge"], "challenge", "/api/organizations", true),
        (403, [:], "<html><title>Just a moment...</title></html>", "/api/organizations/org-123/usage", true),
        (403, [:], "forbidden", "/api/organizations", false),
        (401, ["cf-mitigated": "challenge"], "<title>Just a moment...</title>", "/api/organizations", false),
    ])
    func `web errors distinguish Cloudflare challenges from authentication rejection`(
        status: Int,
        headers: [String: String],
        body: String,
        path: String,
        challenge: Bool) async
    {
        let error = await Self.fetchError(statusCode: status, headers: headers, body: body, challengedPath: path)
        #expect(error.localizedDescription == (challenge
                ? Self.expectedChallengeMessage : ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription))
    }

    private static func fetchError(
        statusCode: Int,
        headers: [String: String],
        body: String,
        challengedPath: String = "/api/organizations") async -> ClaudeWebAPIFetcher.FetchError
    {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            if url.path != challengedPath {
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                let data = Data(
                    #"[{"uuid":"org-123","name":"Test Org","capabilities":["chat"]}]"#.utf8)
                return (data, response)
            }
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: headers))
            return (Data(body.utf8), response)
        }

        do {
            _ = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
                try await ClaudeWebAPIFetcher.fetchUsage(cookieHeader: "sessionKey=sk-ant-test")
            }
            Issue.record("Expected Claude web fetch to fail")
            return .invalidResponse
        } catch let error as ClaudeWebAPIFetcher.FetchError {
            return error
        } catch {
            Issue.record("Unexpected error: \(error)")
            return .invalidResponse
        }
    }
}
