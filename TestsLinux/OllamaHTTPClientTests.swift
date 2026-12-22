import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct OllamaHTTPClientTests {
    @Test(.timeLimit(.minutes(1)))
    func `production HTTP client preserves balance when activity is unavailable`() async throws {
        guard #available(macOS 15.0, *) else { return }
        let progress = CancellationTestProgress()
        let server = CLILocalHTTPServer(host: "127.0.0.1", port: 0) { request in
            #expect(request.authorization == nil)
            if request.path == "/api/balance" {
                progress.mark("balance")
                return CLILocalHTTPResponse(
                    status: .ok,
                    body: Data(#"{"included":{"allowance_usd":60,"balance_usd":45}}"#.utf8))
            }
            progress.mark("activity")
            return CLILocalHTTPResponse(status: .internalServerError, body: Data())
        }
        let serverTask = Task(executorPreference: CancellationFixtureExecutor.shared) {
            try await server.run { progress.mark("listening") }
        }
        defer { server.stop() }
        try #require(await progress.waitFor("listening"))
        let port = try #require(server.listeningPort)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = ProviderHTTPClient(session: session)
        let transport = ProviderHTTPTransportHandler { request in
            let original = try #require(request.url)
            var target = try #require(URLComponents(url: original, resolvingAgainstBaseURL: false))
            target.scheme = "http"
            target.host = "127.0.0.1"
            target.port = Int(port)
            var local = request
            local.url = target.url
            // The fixture receives no credentials, including the synthetic key.
            local.setValue(nil, forHTTPHeaderField: "Authorization")
            let (data, response) = try await client.data(for: local)
            let http = try #require(response as? HTTPURLResponse)
            // Preserve the declared endpoint for the plugin's origin validation.
            let mapped = try #require(HTTPURLResponse(
                url: original, statusCode: http.statusCode, httpVersion: nil, headerFields: nil))
            return (data, mapped)
        }
        let runtime = try ProviderPluginRuntime(bundledPlugin: "ollama-api", transport: transport)
        let usage = try await runtime.fetchUsage(
            settings: ["OPTIONAL_USAGE": "true"], secrets: ["OLLAMA_API_KEY": "fixture-only"])
        #expect(usage.primary?.usedPercent == 25)
        #expect(!usage.details.contains { $0.title?.hasPrefix("Models (last ") == true })
        #expect(progress.count("balance") == 1)
        #expect(progress.count("activity") > 0)
        server.stop()
        try await serverTask.value
    }
}
