import Foundation
import Testing
@testable import CodexBarCore

struct UserProviderPluginHTTPClientTests {
    @Test
    func `user plugin http client is released after its request ends`() async throws {
        weak var weakClient: UserProviderPluginHTTPClient?
        do {
            let client = UserProviderPluginHTTPClient(maximumResponseBytes: 1024)
            weakClient = client
            var request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:1/")))
            request.timeoutInterval = 2
            _ = try? await client.data(for: request)
        }
        await expectEventually { weakClient == nil }
    }
}
