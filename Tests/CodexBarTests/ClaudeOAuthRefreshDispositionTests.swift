import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeOAuthRefreshDispositionTests {
    @Test(arguments: [
        (400, #"{"error":"invalid_grant"}"#, Optional("terminalInvalidGrant")),
        (400, #"{"error":"invalid_request"}"#, "transientBackoff"),
        (401, "not-json", "transientBackoff"),
        (500, #"{"error":"invalid_grant"}"#, nil),
    ])
    func `refresh disposition distinguishes terminal transient and non auth errors`(
        status: Int,
        body: String,
        expected: String?)
    {
        let data = Data(body.utf8)
        #expect(ClaudeOAuthCredentialsStore.refreshFailureDispositionForTesting(statusCode: status, data: data)
            == expected)
        if body == "not-json" {
            #expect(ClaudeOAuthCredentialsStore.extractOAuthErrorCodeForTesting(from: data) == nil)
        }
    }
}
