import Foundation
import Testing
@testable import CodexBarCore

enum ClaudeFetcherTestFixture {
    static func withWebStub<T>(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data),
        operation: () async throws -> T) async rethrows -> T
    {
        let transport = ProviderHTTPTransportHandler { request in
            guard request.url?.host == "claude.ai" else {
                Issue.record("Unexpected Claude web request host")
                throw URLError(.unsupportedURL)
            }
            let (response, data) = try handler(request)
            return (data, response)
        }
        return try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport, operation: operation)
    }

    static func oauthUsageResponse() throws -> OAuthUsageResponse {
        let json = """
        {
          "five_hour": { "utilization": 7, "resets_at": "2025-12-23T16:00:00.000Z" },
          "seven_day": { "utilization": 21, "resets_at": "2025-12-29T23:00:00.000Z" }
        }
        """
        return try ClaudeOAuthUsageFetcher._decodeUsageResponseForTesting(Data(json.utf8))
    }

    static func withNoOAuthCredentials<T>(operation: () async throws -> T) async rethrows -> T {
        let missingCredentialsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-claude-creds-\(UUID().uuidString).json")
        return try await KeychainCacheStore
            .withServiceOverrideForTesting("claude-fetcher-fixture-\(UUID().uuidString)") {
                KeychainCacheStore.setTestStoreForTesting(true)
                defer { KeychainCacheStore.setTestStoreForTesting(false) }
                return try await ClaudeOAuthCredentialsStore.withIsolatedMemoryCacheForTesting {
                    try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
                        try await ClaudeOAuthCredentialsStore
                            .withCredentialsURLOverrideForTesting(missingCredentialsURL) {
                                try await ClaudeOAuthCredentialsStore.withKeychainAccessOverrideForTesting(true) {
                                    try await ClaudeOAuthCredentialsStore.withClaudeKeychainOverridesForTesting(
                                        data: nil,
                                        fingerprint: nil)
                                    {
                                        try await operation()
                                    }
                                }
                            }
                    }
                }
            }
    }
}
