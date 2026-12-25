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

    @Test
    func `one-day local scan preserves scanned span so Overview keeps unscanned days unknown`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let reference = Date(timeIntervalSince1970: 1_772_798_400)
        let today = calendar.startOfDay(for: reference)
        let now = today.addingTimeInterval(12 * 3600 + 300)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(yesterday.addingTimeInterval(10 * 3600)),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(today.addingTimeInterval(9 * 3600)),
            cost: 2.0,
            tokens: ["total": 900, "input": 700, "output": 200])

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try reader.fetch(now: now, historyDays: 1, calendar: calendar)
        #expect(scanned.dailyHistoryDays == 1)

        // Overlay paths preserve the local reader's scanned span.
        let webOverlay = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 20,
            monthlyUsagePercent: 30,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            updatedAt: now)
        let merged = scanned.applyingWebUsage(webOverlay)
        #expect(merged.dailyHistoryDays == 1)

        // SpendDashboardSource requests the full scan window (365d), but coverage stays capped at 1 day.
        let projected = merged.toCostUsageTokenSnapshot(historyDays: SpendDashboardSource.scanDays, calendar: calendar)
        #expect(projected.historyDays == 1)
        #expect(projected.last30DaysTokens == 900)

        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .opencodego, displayName: "OpenCode Go", snapshot: projected)],
            now: now,
            calendar: calendar))
        #expect(trend.week.buckets.first { $0.date == today }?.total.value == 900)
        #expect(trend.week.buckets.first { $0.date == yesterday }?.total.value == nil)
        #expect(trend.week.total.hasGap)
        #expect(trend.month.buckets.first { $0.date == yesterday }?.total.value == nil)
        #expect(trend.month.total.hasGap)
        #expect(trend.hours.buckets.first?.total.value == nil)
        #expect(trend.hours.total.hasGap)
    }

    private static func makeSettings() -> SettingsStore {
        let settings = testSettingsStore(suiteName: "OpenCodeGoTokenCostTests")
        settings.providerDetectionCompleted = true
        return settings
    }
}
