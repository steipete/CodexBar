import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct MenuDescriptorOpenAIAPITests {
    @Test
    func `openai api admin usage reaches the live card model`() throws {
        let suite = "MenuDescriptorOpenAIAPITests-admin-summary"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let now = try Self.localNoon(year: 2023, month: 11, day: 17)
        let firstDay = try Self.localNoon(year: 2023, month: 11, day: 13)
        let secondDay = try Self.localNoon(year: 2023, month: 11, day: 14)
        let usage = OpenAIAPIUsageSnapshot(
            daily: [
                OpenAIAPIUsageSnapshot.DailyBucket(
                    day: "2023-11-13",
                    startTime: firstDay,
                    endTime: firstDay.addingTimeInterval(86400),
                    costUSD: 5,
                    requests: 8,
                    inputTokens: 100,
                    cachedInputTokens: 0,
                    outputTokens: 50,
                    totalTokens: 150,
                    lineItems: [],
                    models: [
                        OpenAIAPIUsageSnapshot.ModelBreakdown(
                            name: "gpt-5.2",
                            requests: 8,
                            inputTokens: 100,
                            cachedInputTokens: 0,
                            outputTokens: 50,
                            totalTokens: 150),
                    ]),
                OpenAIAPIUsageSnapshot.DailyBucket(
                    day: "2023-11-14",
                    startTime: secondDay,
                    endTime: secondDay.addingTimeInterval(86400),
                    costUSD: 12.5,
                    requests: 40,
                    inputTokens: 1000,
                    cachedInputTokens: 250,
                    outputTokens: 500,
                    totalTokens: 1500,
                    lineItems: [],
                    models: [
                        OpenAIAPIUsageSnapshot.ModelBreakdown(
                            name: "gpt-5.2-codex",
                            requests: 40,
                            inputTokens: 1000,
                            cachedInputTokens: 250,
                            outputTokens: 500,
                            totalTokens: 1500),
                    ]),
            ],
            updatedAt: now)
        store._setSnapshotForTesting(usage.toUsageSnapshot(), provider: .openai)

        let model = store.menuCardModel(for: .openai, now: now)
        let visibleUsage = try #require(model.openAIAPIUsage)
        #expect(model.hasUsageContent)
        #expect(visibleUsage.currentDay.costUSD == 0)
        #expect(visibleUsage.last7Days.costUSD == 17.5)
        #expect(visibleUsage.last30Days.requests == 48)
        #expect(visibleUsage.topModels.first?.name == "gpt-5.2-codex")
    }

    private static func localNoon(year: Int, month: Int, day: Int) throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }
}
