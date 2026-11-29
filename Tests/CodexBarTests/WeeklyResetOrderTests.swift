import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct WeeklyResetOrderTests {
    @Test
    func `overview reorders Kimi Codex and Gemini when their next weekly reset changes`() {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let now = Date()
        let providers: [ProviderInstanceID] = [.codex, .gemini, .kimi, .deepseek]
        let day = self.window(minutes: 24 * 60, reset: now.addingTimeInterval(60))
        let week = self.window(minutes: 7 * 24 * 60, reset: now.addingTimeInterval(3600))
        let later = self.window(minutes: 7 * 24 * 60, reset: now.addingTimeInterval(7200))
        store.snapshots[.codex] = UsageSnapshot(primary: nil, secondary: later, updatedAt: now)
        store.snapshots[.gemini] = UsageSnapshot(primary: day, secondary: nil, updatedAt: now)
        store.snapshots[.kimi] = UsageSnapshot(primary: week, secondary: nil, updatedAt: now)
        store.errors[.deepseek] = "No usage data yet"

        #expect(store.mergedOverviewRows(for: providers, now: now).map(\.provider) == [.codex, .gemini, .kimi])
        settings.providersSortedByWeeklyReset = true
        #expect(store.mergedOverviewRows(for: providers, now: now).map(\.provider) ==
            [.kimi, .codex, .gemini, .deepseek])

        store.snapshots[.gemini] = UsageSnapshot(primary: day, secondary: week, updatedAt: now)
        #expect(store.mergedOverviewRows(for: providers, now: now).map(\.provider) ==
            [.gemini, .kimi, .codex, .deepseek])
        #expect(store.mergedOverviewRows(for: providers, now: now.addingTimeInterval(3600)).map(\.provider) ==
            [.codex, .gemini, .kimi, .deepseek])
    }

    @Test
    func `only future measured weekly windows supply a reset date`() {
        let now = Date()
        let soon = now.addingTimeInterval(60)
        let tomorrow = now.addingTimeInterval(24 * 3600)
        let weekly = 7 * 24 * 60
        let snapshot = UsageSnapshot(
            primary: self.window(minutes: 24 * 60, reset: soon),
            secondary: self.window(minutes: weekly, reset: now),
            tertiary: self.window(minutes: 30 * 24 * 60, reset: soon),
            extraRateWindows: [
                NamedRateWindow(
                    id: "placeholder",
                    title: "Placeholder",
                    window: self.window(minutes: weekly, reset: soon, isSyntheticPlaceholder: true)),
                NamedRateWindow(
                    id: "unknown",
                    title: "Unknown",
                    window: self.window(minutes: weekly, reset: soon),
                    usageKnown: false),
                NamedRateWindow(
                    id: "without-date",
                    title: "No date",
                    window: self.window(minutes: weekly, reset: nil)),
                NamedRateWindow(
                    id: "weekly",
                    title: "Weekly",
                    window: self.window(minutes: weekly, reset: tomorrow)),
            ],
            updatedAt: now)

        #expect(WeeklyResetOrder.nextReset(in: snapshot, now: now) == tomorrow)
        #expect(WeeklyResetOrder.nextReset(in: snapshot, now: tomorrow) == nil)
        #expect(WeeklyResetOrder.nextReset(in: nil, now: now) == nil)
    }

    private func window(minutes: Int, reset: Date?, isSyntheticPlaceholder: Bool = false) -> RateWindow {
        RateWindow(
            usedPercent: 10,
            windowMinutes: minutes,
            resetsAt: reset,
            resetDescription: nil,
            isSyntheticPlaceholder: isSyntheticPlaceholder)
    }
}
