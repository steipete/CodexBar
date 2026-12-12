import Foundation
@testable import CodexBarCore

enum ProviderFetchTestFixture {
    static func make(
        runtime: ProviderRuntime,
        sourceMode: ProviderSourceMode,
        includeCredits: Bool = false,
        includeOptionalUsage: Bool = true,
        requiresOptionalUsageCompleteness: Bool = false,
        webTimeout: TimeInterval = 1,
        verbose: Bool = false,
        env: [String: String] = [:],
        settings: ProviderSettingsSnapshot? = nil,
        fetcher: UsageFetcher? = nil,
        claudeFetcher: any ClaudeUsageFetching = ProviderTestClaudeFetcher(),
        browserDetection: BrowserDetection = BrowserDetection(cacheTTL: 0),
        selectedTokenAccountID: UUID? = nil,
        tokenAccountTokenUpdater: ProviderFetchContext.TokenAccountTokenUpdater? = nil,
        providerManualTokenUpdater: ProviderFetchContext.ProviderManualTokenUpdater? = nil) -> ProviderFetchContext
    {
        ProviderFetchContext(
            runtime: runtime,
            sourceMode: sourceMode,
            includeCredits: includeCredits,
            includeOptionalUsage: includeOptionalUsage,
            requiresOptionalUsageCompleteness: requiresOptionalUsageCompleteness,
            webTimeout: webTimeout,
            webDebugDumpHTML: false,
            verbose: verbose,
            env: env,
            settings: settings,
            fetcher: fetcher ?? UsageFetcher(environment: env),
            claudeFetcher: claudeFetcher,
            browserDetection: browserDetection,
            selectedTokenAccountID: selectedTokenAccountID,
            tokenAccountTokenUpdater: tokenAccountTokenUpdater,
            providerManualTokenUpdater: providerManualTokenUpdater)
    }
}

struct ProviderTestClaudeFetcher: ClaudeUsageFetching {
    var error: any Error = ClaudeUsageError.parseFailed("stub")
    var debug = "stub"

    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
        throw self.error
    }

    func debugRawProbe(model _: String) async -> String { self.debug }
    func detectVersion() -> String? { nil }
}
