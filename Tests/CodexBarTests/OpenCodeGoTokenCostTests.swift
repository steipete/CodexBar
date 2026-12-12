import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct OpenCodeGoTokenCostTests {
    @Test(arguments: [nil, 1.23, 0] as [Double?])
    func `local daily history distinguishes empty measured and zero cost`(cost: Double?) {
        let settings = Self.makeSettings()
        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)

        let populatedSnapshot = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 12,
            weeklyUsagePercent: 57,
            monthlyUsagePercent: 34,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            daily: cost.map { value in [
                CostUsageDailyReport.Entry(
                    date: "2025-12-23",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 5,
                    costUSD: value,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ] } ?? [],
            updatedAt: Date())

        let tokenSnapshot = store.tokenSnapshot(
            fromProviderSnapshot: populatedSnapshot.toUsageSnapshot(),
            provider: .opencodego)
        if let cost {
            #expect(tokenSnapshot?.daily.isEmpty == false)
            #expect(tokenSnapshot?.last30DaysCostUSD == cost)
            #expect(tokenSnapshot?.last30DaysTokens == nil)
        } else {
            #expect(tokenSnapshot == nil)
        }
    }

    private static func makeSettings() -> SettingsStore {
        let suite = "OpenCodeGoTokenCostTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.providerDetectionCompleted = true
        return settings
    }
}
