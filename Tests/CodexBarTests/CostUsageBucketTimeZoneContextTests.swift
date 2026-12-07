import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
struct CostUsageBucketTimeZoneContextTests {
    private static let zone = TimeZone(identifier: "Pacific/Auckland")!

    @Test
    func `script strategy forwards the bucket time zone to the plugin runtime`() async throws {
        let recorder = TimeZoneRequestRecorder()
        let strategy = ScriptFetchStrategy(
            id: "sub2api.js",
            provider: .sub2api,
            bundledPlugin: "sub2api",
            transport: ProviderHTTPTransportHandler { request in
                recorder.append(request)
                let body = """
                {"mode":"quota_limited","isValid":true,"status":"active","remaining":75,"unit":"USD",
                 "quota":{"limit":100,"used":25,"remaining":75,"unit":"USD"}}
                """
                return try (
                    Data(body.utf8),
                    #require(HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "application/json"])))
            },
            resolveValues: { _ in
                ScriptFetchStrategy.Values(
                    settings: ["SUB2API_BASE_URL": "https://api.example.com"],
                    secrets: ["SUB2API_API_KEY": "fixture-key"])
            },
            isEnabled: { _ in true })

        _ = try await strategy.fetch(Self.context(timeZone: Self.zone))

        let url = try #require(recorder.urls.first)
        #expect(url.contains("timezone=Pacific%2FAuckland"))
    }

    @Test
    func `settings bucket zone reaches both app fetch context builders`() {
        let store = Self.makeStore()
        store.settings.costUsageBucketTimeZoneIdentifier = "Pacific/Auckland"

        #expect(store.providerSpecs[.codex]?.makeFetchContext().costUsageBucketTimeZone?.identifier
            == "Pacific/Auckland")
        #expect(store.makeFetchContext(provider: .codex, override: nil).costUsageBucketTimeZone?.identifier
            == "Pacific/Auckland")
    }

    private static func context(timeZone: TimeZone?) -> ProviderFetchContext {
        ProviderFetchContext(
            runtime: .app,
            sourceMode: .api,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: TimeZoneUnusedClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            costUsageBucketTimeZone: timeZone)
    }

    private static func makeStore() -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "CostUsageBucketTimeZoneContextTests",
            config: testConfigWithAllProvidersDisabled(),
            prepareDefaults: { $0.set(false, forKey: "openAIWebAccessEnabled") })
        settings.providerDetectionCompleted = true
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }
}

private final class TimeZoneRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var urls: [String] {
        self.lock.withLock { self.storage }
    }

    func append(_ request: URLRequest) {
        self.lock.withLock { self.storage.append(request.url?.absoluteString ?? "") }
    }
}

private struct TimeZoneUnusedClaudeFetcher: ClaudeUsageFetching {
    func detectVersion() -> String? { nil }
    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot { throw CancellationError() }
    func debugRawProbe(model _: String) async -> String { "unused" }
}
