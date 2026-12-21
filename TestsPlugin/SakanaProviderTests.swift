import Foundation
import Testing
@testable import CodexBarCore

struct SakanaProviderTests {
    @Test
    func `Auto preserves the configured Web account and never launches a CLI`() async {
        let context = ProviderFetchContext.sakana(environment: [
            "CODEXBAR_SAKANA_API_KEY": "fixture-key",
            "SAKANA_COOKIE": "session=fixture",
        ])
        let pipeline = SakanaProviderDescriptor.descriptor.fetchPlan.pipeline
        let strategies = await pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["sakana.js"])
    }

    @Test
    func `Sakana Code credentials are never forwarded to the production API`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(#"{"version":1,"credentials":{"system/api_key":"custom-key"}}"#.utf8)
            .write(to: home.appendingPathComponent("credentials.json"))
        let environment = ["SAKANA_HOME": home.path, "SAKANA_API_KEY": "custom-env-key"]
        let context = ProviderFetchContext.sakana(environment: environment)
        let descriptor = SakanaProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["sakana.api"])
        let api = try #require(strategies.first as? ScriptFetchStrategy)
        #expect(await !api.isAvailable(context))
        let configured = ProviderFetchContext.sakana(
            source: .api,
            environment: ["CODEXBAR_SAKANA_API_KEY": "fixture-key", "SAKANA_COOKIE": "session=fixture"])
        #expect(api.resolveValues(configured)?.secrets == ["CODEXBAR_SAKANA_API_KEY": "fixture-key"])
        let rejected = ProviderFetchClassifiedError(kind: .authenticationExpired, message: "fixture")
        #expect(!api.shouldFallback(on: rejected, context: configured))
    }
}

extension ProviderFetchContext {
    fileprivate static func sakana(
        source: ProviderSourceMode = .auto,
        environment: [String: String]) -> ProviderFetchContext
    {
        let browser = BrowserDetection(cacheTTL: 0)
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: source,
            includeCredits: false,
            includeOptionalUsage: true,
            webTimeout: 15,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: nil,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browser),
            browserDetection: browser)
    }
}
