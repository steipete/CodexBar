import AppKit
import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct StatusItemLayoutPaceSignatureTests {
    @Test
    func `named pace observes its own reset even without a generic quota`() {
        let id = "antigravity-quota-summary-gemini-weekly"
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.menuBarShowsBrandIconWithPercent = true
        settings.menuBarLayout = MenuBarLayout(lines: [[.extraPace(id: id)]])
        enableTestProviders([.antigravity], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(userDefaults: InMemoryUserDefaults()),
            statusBar: testStatusBar(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false)
        defer { controller.releaseStatusItemsForTesting() }
        let now = Date()
        func snapshot(days: Double) -> UsageSnapshot {
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                extraRateWindows: [NamedRateWindow(
                    id: id,
                    title: "Gemini weekly",
                    window: RateWindow(
                        usedPercent: 20,
                        windowMinutes: 10080,
                        resetsAt: now.addingTimeInterval(days * 86400),
                        resetDescription: nil))],
                updatedAt: now)
        }
        store._setSnapshotForTesting(snapshot(days: 3), provider: .antigravity)
        let first = controller.storeIconObservationSignature()
        #expect(first.contains("layoutPace=\(id)="))
        store._setSnapshotForTesting(snapshot(days: 6), provider: .antigravity)
        #expect(controller.storeIconObservationSignature() != first)
    }

    @Test
    func `selected weekly reset date changes icon signature without usage changes`() {
        let settings = testSettingsStore(suiteName: "StatusItemLayoutPaceSignatureTests-weekly-reset")
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.menuBarShowsBrandIconWithPercent = true
        settings.menuBarLayout = MenuBarLayout(lines: [[.windowResetCountdown(window: .weekly)]])
        if let metadata = ProviderRegistry.shared.metadata[.codex] {
            settings.setProviderEnabled(
                provider: .codex,
                metadata: metadata,
                enabled: true)
        }
        let fetcher = UsageFetcher()
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        defer { controller.releaseStatusItemsForTesting() }
        let now = Date()
        func snapshot(weeklyReset: Date) -> UsageSnapshot {
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 30,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(3600),
                    resetDescription: nil),
                secondary: RateWindow(
                    usedPercent: 60,
                    windowMinutes: 10080,
                    resetsAt: weeklyReset,
                    resetDescription: nil),
                updatedAt: now)
        }
        store._setSnapshotForTesting(
            snapshot(weeklyReset: now.addingTimeInterval(86400)),
            provider: .codex)
        let first = controller.storeIconObservationSignature()
        store._setSnapshotForTesting(
            snapshot(weeklyReset: now.addingTimeInterval(172_800)),
            provider: .codex)
        #expect(controller.storeIconObservationSignature() != first)
    }

    @Test
    func `icon observation signature tracks stored layout pace tokens`() {
        let suite = "StatusItemLayoutPaceSignatureTests-layout-pace-signature"
        let settings = testSettingsStore(suiteName: suite)
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.menuBarShowsBrandIconWithPercent = true
        settings.menuBarLayout = MenuBarLayout(lines: [[
            .icon,
            .percent(window: .weekly),
            .separatorDot,
            .pace(window: .weekly),
        ]])

        let registry = ProviderRegistry.shared
        if let claudeMeta = registry.metadata[.claude] {
            settings.setProviderEnabled(provider: .claude, metadata: claudeMeta, enabled: true)
        }

        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        defer { controller.releaseStatusItemsForTesting() }

        let now = Date()
        func snapshot(weeklyResetInDays days: Double) -> UsageSnapshot {
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 30,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(60 * 60),
                    resetDescription: nil),
                secondary: RateWindow(
                    usedPercent: 60,
                    windowMinutes: 10080,
                    resetsAt: now.addingTimeInterval(days * 24 * 60 * 60),
                    resetDescription: nil),
                updatedAt: now)
        }

        store._setSnapshotForTesting(snapshot(weeklyResetInDays: 3), provider: .claude)
        let nearReset = controller.storeIconObservationSignature()

        // Same used percents, later reset => identical percent fields but a different pace delta.
        // The observer must see a signature change here, or a custom pace token renders stale.
        store._setSnapshotForTesting(snapshot(weeklyResetInDays: 6), provider: .claude)
        let farReset = controller.storeIconObservationSignature()

        #expect(nearReset.contains("layoutPace=weekly="))
        #expect(nearReset != farReset)
    }
}
