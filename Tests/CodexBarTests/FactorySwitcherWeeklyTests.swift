import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct FactorySwitcherWeeklyTests {
    @Test(arguments: [false, true])
    func `switcher tracks standard weekly regardless of core usage`(_ showUsed: Bool) {
        let snapshot = Self.snapshot(weeklyUsed: 38, coreUsed: 100)
        let window = snapshot.switcherWeeklyWindow(for: .factory, showUsed: showUsed)
        #expect(window == snapshot.secondary)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .factory,
            snapshot: snapshot,
            showUsed: showUsed) == (showUsed ? 38 : 62))
        #expect(snapshot.extraRateWindows?.last?.window.usedPercent == 100)
    }

    @Test(arguments: [false, true])
    func `exhausted standard weekly stays exhausted when core has quota`(_ showUsed: Bool) {
        let snapshot = Self.snapshot(weeklyUsed: 100, coreUsed: 0)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .factory,
            snapshot: snapshot,
            showUsed: showUsed) == (showUsed ? 100 : 0))
    }

    /// Preserves switcherWeeklyWindow's pre-existing fallback (secondary ?? primary) when no
    /// 7-day standard window exists, keeping the switcher bar visible on primary instead of Core.
    @Test
    func `missing standard weekly falls back to primary not core`() {
        let snapshot = Self.snapshot(weeklyUsed: nil, coreUsed: 100)
        #expect(snapshot.switcherWeeklyWindow(for: .factory, showUsed: false) == snapshot.primary)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .factory,
            snapshot: snapshot,
            showUsed: false) == 97)
    }

    @Test
    func `legacy factory secondary fallback is preserved`() {
        let snapshot = UsageSnapshot(
            primary: Self.window(used: 3, minutes: nil),
            secondary: Self.window(used: 38, minutes: nil),
            updatedAt: Date(timeIntervalSince1970: 1_788_480_000))
        #expect(snapshot.switcherWeeklyWindow(for: .factory, showUsed: false) == snapshot.secondary)
    }

    @Test
    func `core exclusion does not affect other providers`() {
        let snapshot = Self.snapshot(weeklyUsed: 38, coreUsed: 100)
        #expect(snapshot.switcherWeeklyWindow(for: .codex, showUsed: false)?.remainingPercent == 0)
    }

    private static func snapshot(weeklyUsed: Double?, coreUsed: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: self.window(used: 3, minutes: 300),
            secondary: weeklyUsed.map { Self.window(used: $0, minutes: 10080) },
            tertiary: self.window(used: 29, minutes: nil),
            extraRateWindows: [
                NamedRateWindow(
                    id: "factory-core-5h",
                    title: "Core 5h",
                    window: self.window(used: 100, minutes: 300)),
                NamedRateWindow(
                    id: "factory-core-7d",
                    title: "Core 7-day",
                    window: self.window(used: coreUsed, minutes: 10080)),
            ],
            updatedAt: Date(timeIntervalSince1970: 1_788_480_000))
    }

    private static func window(used: Double, minutes: Int?) -> RateWindow {
        RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil)
    }
}
