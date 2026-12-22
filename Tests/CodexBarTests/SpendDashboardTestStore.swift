import CodexBarCore
@testable import CodexBar

@MainActor
enum SpendDashboardTestStore {
    static func settings(suiteName: String, provider enabledProvider: UsageProvider) -> SettingsStore {
        let settings = testSettingsStore(suiteName: suiteName)
        settings.costUsageEnabled = true
        enableTestProviders([enabledProvider], settings: settings)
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
