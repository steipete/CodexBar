import CodexBarCore
@testable import CodexBar

@MainActor
enum SpendDashboardTestStore {
    static func settings(suiteName: String, provider enabledProvider: UsageProvider) -> SettingsStore {
        let settings = testSettingsStore(suiteName: suiteName)
        settings.costUsageEnabled = true
        for provider in UsageProvider.allCases {
            guard let metadata = ProviderRegistry.shared.metadata[provider] else { continue }
            settings.setProviderEnabled(provider: provider, metadata: metadata, enabled: provider == enabledProvider)
        }
        return settings
    }

    static func make(settings: SettingsStore) -> UsageStore {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }
}
