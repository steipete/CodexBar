import Foundation
import Testing
@testable import CodexBarCore

struct RaycastSettingsTests {
    @Test
    func `descriptor uses shared browser cookies and script strategy`() async throws {
        let descriptor = RaycastProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .oauth, .web])
        #expect(descriptor.metadata.usesDetailBackedWindow)
        #expect(descriptor.credentials?.tokenAccountSupport == nil)
        #expect(descriptor.metadata.browserCookieOrder == ProviderBrowserCookieDefaults.defaultImportOrder)
        for source in ProviderCookieSource.allCases {
            let context = ProviderFetchContext(
                runtime: .cli,
                sourceMode: .web,
                includeCredits: false,
                webTimeout: 22,
                webDebugDumpHTML: false,
                verbose: false,
                env: [:],
                settings: .make(raycast: .init(cookieSource: source, manualCookieHeader: nil)),
                fetcher: UsageFetcher(environment: [:]),
                claudeFetcher: RaycastUnusedClaudeFetcher(),
                browserDetection: BrowserDetection(
                    homeDirectory: "/nonexistent/raycast-fixture",
                    fileExists: { _ in false },
                    directoryContents: { _ in nil }))
            let strategy = try #require(await descriptor.fetchPlan.pipeline.resolveStrategies(context).first)
            #expect(strategy.id == "raycast.js")
            #expect(strategy.kind == .web)
            #expect(await strategy.isAvailable(context) == (source != .off))
        }
    }

    @Test
    func `usage data source round trips through the persisted source mode`() {
        for source in RaycastUsageDataSource.allCases {
            #expect(RaycastUsageDataSource(sourceMode: source.sourceMode) == source)
            #expect(RaycastProviderDescriptor.descriptor.fetchPlan.sourceModes.contains(source.sourceMode))
        }
        #expect(RaycastUsageDataSource(sourceMode: nil) == .auto)
        #expect(RaycastUsageDataSource(sourceMode: .cli) == .auto)
        #expect(RaycastUsageDataSource(sourceMode: .api) == .auto)
    }
}

private struct RaycastUnusedClaudeFetcher: ClaudeUsageFetching {
    func detectVersion() -> String? { nil }
    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot { throw CancellationError() }
    func debugRawProbe(model _: String) async -> String { "unused" }
}
