import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct PlanUsageChartSelectionPersistenceTests {
    private static func makeSettings(defaults: UserDefaults) -> SettingsStore {
        let settings = testSettingsStore(
            suiteName: "PlanUsageChartSelectionPersistenceTests",
            userDefaults: defaults,
            config: testConfigWithAllProvidersDisabled())
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.setProviderEnabled(
            provider: .antigravity,
            metadata: ProviderDefaults.metadata[.antigravity]!,
            enabled: true)
        settings.setProviderEnabled(provider: .codex, metadata: ProviderDefaults.metadata[.codex]!, enabled: true)
        return settings
    }

    private static func seedAntigravityHistory(
        in store: UsageStore,
        now: Date,
        includeWeekly: Bool = true)
    {
        let fiveHourReset = now.addingTimeInterval(3 * 3600)
        let weeklyReset = now.addingTimeInterval(4 * 86400)
        let claudeWeeklyReset = now.addingTimeInterval(5 * 86400)

        var histories: [PlanUtilizationSeriesHistory] = [
            PlanUtilizationSeriesHistory(
                name: .session,
                windowMinutes: 300,
                entries: [
                    .init(capturedAt: now.addingTimeInterval(-3600), usedPercent: 10, resetsAt: fiveHourReset),
                    .init(capturedAt: now, usedPercent: 22, resetsAt: fiveHourReset),
                ]),
        ]
        if includeWeekly {
            histories.append(PlanUtilizationSeriesHistory(
                name: .weekly,
                windowMinutes: 10080,
                entries: [
                    .init(capturedAt: now.addingTimeInterval(-86400), usedPercent: 8, resetsAt: weeklyReset),
                    .init(capturedAt: now, usedPercent: 14, resetsAt: weeklyReset),
                ]))
        }
        histories.append(PlanUtilizationSeriesHistory(
            name: .antigravityClaudeGPTWeekly,
            windowMinutes: 10080,
            entries: [
                .init(capturedAt: now.addingTimeInterval(-86400), usedPercent: 40, resetsAt: claudeWeeklyReset),
                .init(capturedAt: now, usedPercent: 79, resetsAt: claudeWeeklyReset),
            ]))

        store.planUtilizationHistoryLoaded = true
        store.planUtilizationHistory[.antigravity] = PlanUtilizationHistoryBuckets(accounts: ["default": histories])
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: .init(usedPercent: 22, windowMinutes: 300, resetsAt: fiveHourReset, resetDescription: nil),
                secondary: includeWeekly
                    ? .init(usedPercent: 14, windowMinutes: 10080, resetsAt: weeklyReset, resetDescription: nil)
                    : nil,
                extraRateWindows: [
                    .init(
                        id: "antigravity-quota-summary-3p-weekly",
                        title: "Claude/GPT weekly",
                        window: .init(
                            usedPercent: 79,
                            windowMinutes: 10080,
                            resetsAt: claudeWeeklyReset,
                            resetDescription: nil)),
                ],
                updatedAt: now),
            provider: .antigravity)
    }

    private static func seedCodexHistory(in store: UsageStore, now: Date) {
        let sessionReset = now.addingTimeInterval(2 * 3600)
        let weeklyReset = now.addingTimeInterval(3 * 86400)
        store.planUtilizationHistoryLoaded = true
        store.planUtilizationHistory[.codex] = PlanUtilizationHistoryBuckets(accounts: [
            "default": [
                PlanUtilizationSeriesHistory(
                    name: .session,
                    windowMinutes: 300,
                    entries: [
                        .init(capturedAt: now.addingTimeInterval(-3600), usedPercent: 12, resetsAt: sessionReset),
                        .init(capturedAt: now, usedPercent: 30, resetsAt: sessionReset),
                    ]),
                PlanUtilizationSeriesHistory(
                    name: .weekly,
                    windowMinutes: 10080,
                    entries: [
                        .init(capturedAt: now.addingTimeInterval(-86400), usedPercent: 18, resetsAt: weeklyReset),
                        .init(capturedAt: now, usedPercent: 45, resetsAt: weeklyReset),
                    ]),
            ],
        ])
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: .init(usedPercent: 30, windowMinutes: 300, resetsAt: sessionReset, resetDescription: nil),
                secondary: .init(usedPercent: 45, windowMinutes: 10080, resetsAt: weeklyReset, resetDescription: nil),
                updatedAt: now),
            provider: .codex)
    }

    private static func makeController(
        settings: SettingsStore,
        store: UsageStore) -> StatusItemController
    {
        StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: .system,
            menuCardRenderingEnabled: true,
            menuRefreshEnabled: true)
    }

    private static func segmentedControl(in view: NSView) -> NSSegmentedControl? {
        if let match = view as? NSSegmentedControl {
            return match
        }
        for subview in view.subviews {
            if let match = self.segmentedControl(in: subview) {
                return match
            }
        }
        return nil
    }

    private static func selectSegment(_ index: Int, on control: NSSegmentedControl) {
        control.selectedSegment = index
        _ = control.sendAction(control.action, to: control.target)
    }

    private static func burndownControl(in submenu: NSMenu) throws -> NSSegmentedControl {
        let hostedViews = submenu.items.compactMap(\.view)
        try #require(hostedViews.count == 2)
        hostedViews[0].layoutSubtreeIfNeeded()
        return try #require(self.segmentedControl(in: hostedViews[0]))
    }

    private static func burndownAndUtilizationControls(
        in submenu: NSMenu) throws -> (burndown: NSSegmentedControl, utilization: NSSegmentedControl)
    {
        let hostedViews = submenu.items.compactMap(\.view)
        try #require(hostedViews.count == 2)
        for view in hostedViews {
            view.layoutSubtreeIfNeeded()
        }
        let burndown = try #require(self.segmentedControl(in: hostedViews[0]))
        let utilization = try #require(self.segmentedControl(in: hostedViews[1]))
        return (burndown, utilization)
    }

    @Test
    func `selected plan usage chart tabs persist across reopen relaunch and per provider`() throws {
        let now = Date()
        let defaults = InMemoryUserDefaults()

        // First session: open Antigravity Plan Usage submenu and pick Weekly (burndown) + Claude/GPT (history).
        let firstSettings = Self.makeSettings(defaults: defaults)
        let firstStore = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: firstSettings)
        Self.seedAntigravityHistory(in: firstStore, now: now)
        Self.seedCodexHistory(in: firstStore, now: now)

        let firstController = Self.makeController(settings: firstSettings, store: firstStore)
        defer { firstController.releaseStatusItemsForTesting() }

        let firstSubmenu = try #require(firstController.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        firstController.menuWillOpen(firstSubmenu)

        let firstControls = try Self.burndownAndUtilizationControls(in: firstSubmenu)
        #expect(firstControls.burndown.segmentCount == 3)
        #expect(firstControls.burndown.selectedSegment == 0)
        #expect(firstControls.utilization.segmentCount == 2)
        #expect(firstControls.utilization.selectedSegment == 0)

        Self.selectSegment(1, on: firstControls.burndown)
        Self.selectSegment(1, on: firstControls.utilization)

        // Reopen submenu in a fresh controller + SettingsStore backed by the same UserDefaults (simulating relaunch).
        let relaunchedSettings = Self.makeSettings(defaults: defaults)
        let relaunchedStore = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: relaunchedSettings)
        Self.seedAntigravityHistory(in: relaunchedStore, now: now)
        Self.seedCodexHistory(in: relaunchedStore, now: now)

        let relaunchedController = Self.makeController(settings: relaunchedSettings, store: relaunchedStore)
        defer { relaunchedController.releaseStatusItemsForTesting() }

        let reopenedSubmenu = try #require(relaunchedController.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        relaunchedController.menuWillOpen(reopenedSubmenu)

        let reopenedControls = try Self.burndownAndUtilizationControls(in: reopenedSubmenu)
        #expect(reopenedControls.burndown.selectedSegment == 1)
        #expect(reopenedControls.utilization.selectedSegment == 1)
        #expect(relaunchedSettings.selectedQuotaBurndownSeriesID(for: .antigravity) == "weekly:10080")
        #expect(relaunchedSettings
            .selectedPlanUtilizationSeriesID(for: .antigravity) == "antigravityClaudeGPTWeekly:10080")

        // Codex stays independent on its default first tab.
        let codexSubmenu = try #require(relaunchedController.makeUsageHistorySubmenu(
            provider: .codex,
            width: StatusItemController.menuCardBaseWidth))
        relaunchedController.menuWillOpen(codexSubmenu)
        let codexControls = try Self.burndownAndUtilizationControls(in: codexSubmenu)
        #expect(codexControls.burndown.selectedSegment == 0)
        #expect(relaunchedSettings.selectedQuotaBurndownSeriesID(for: .codex) == nil)
    }

    @Test
    func `temporarily missing saved series falls back to first without overwriting preference`() throws {
        let now = Date()
        let defaults = InMemoryUserDefaults()
        let settings = Self.makeSettings(defaults: defaults)
        settings.setSelectedQuotaBurndownSeriesID("weekly:10080", for: .antigravity)

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        Self.seedAntigravityHistory(in: store, now: now, includeWeekly: false)

        let controller = Self.makeController(settings: settings, store: store)
        defer { controller.releaseStatusItemsForTesting() }

        let submenuWithoutWeekly = try #require(controller.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        controller.menuWillOpen(submenuWithoutWeekly)
        let missingBurndown = try Self.burndownControl(in: submenuWithoutWeekly)
        #expect(missingBurndown.segmentCount == 2)
        #expect(missingBurndown.selectedSegment == 0)
        #expect(settings.selectedQuotaBurndownSeriesID(for: .antigravity) == "weekly:10080")

        // Once the weekly window returns, the preserved preference restores automatically.
        Self.seedAntigravityHistory(in: store, now: now, includeWeekly: true)
        let submenuRestored = try #require(controller.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        controller.menuWillOpen(submenuRestored)
        let restoredControls = try Self.burndownAndUtilizationControls(in: submenuRestored)
        #expect(restoredControls.burndown.segmentCount == 3)
        #expect(restoredControls.burndown.selectedSegment == 1)
    }

    @Test
    func `retained submenus stay in sync across a 5h to Weekly to 5h round trip`() throws {
        let now = Date()
        let defaults = InMemoryUserDefaults()
        let settings = Self.makeSettings(defaults: defaults)
        settings.setSelectedQuotaBurndownSeriesID("session:300", for: .antigravity)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        Self.seedAntigravityHistory(in: store, now: now)

        let controller = Self.makeController(settings: settings, store: store)
        defer { controller.releaseStatusItemsForTesting() }

        let overviewSubmenu = try #require(controller.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        let providerSubmenu = try #require(controller.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        controller.menuWillOpen(overviewSubmenu)
        controller.menuWillOpen(providerSubmenu)

        // Start on 5h in A (Overview), switch to Weekly in A.
        let overviewControls = try Self.burndownAndUtilizationControls(in: overviewSubmenu)
        #expect(overviewControls.burndown.selectedSegment == 0)
        Self.selectSegment(1, on: overviewControls.burndown)
        Self.selectSegment(1, on: overviewControls.utilization)

        // Open B (Provider): picks up Weekly + Claude/GPT, then switch B back to 5h + Weekly.
        controller.menuWillOpen(providerSubmenu)
        let providerControls = try Self.burndownAndUtilizationControls(in: providerSubmenu)
        #expect(providerControls.burndown.selectedSegment == 1)
        #expect(providerControls.utilization.selectedSegment == 1)
        Self.selectSegment(0, on: providerControls.burndown)
        Self.selectSegment(0, on: providerControls.utilization)

        // Reopen retained A within the same minute with unchanged chart data: must reflect 5h + Weekly, not stale
        // Weekly.
        controller.menuWillOpen(overviewSubmenu)
        let roundTripControls = try Self.burndownAndUtilizationControls(in: overviewSubmenu)
        #expect(roundTripControls.burndown.selectedSegment == 0)
        #expect(roundTripControls.utilization.selectedSegment == 0)
    }

    @Test
    func `open submenu refresh preserves selected tabs when history updates`() throws {
        let now = Date()
        let defaults = InMemoryUserDefaults()
        let settings = Self.makeSettings(defaults: defaults)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        Self.seedAntigravityHistory(in: store, now: now)

        let controller = Self.makeController(settings: settings, store: store)
        defer { controller.releaseStatusItemsForTesting() }

        let submenu = try #require(controller.makeUsageHistorySubmenu(
            provider: .antigravity,
            width: StatusItemController.menuCardBaseWidth))
        controller.menuWillOpen(submenu)
        let initialControls = try Self.burndownAndUtilizationControls(in: submenu)
        Self.selectSegment(1, on: initialControls.burndown)
        Self.selectSegment(1, on: initialControls.utilization)

        // Simulate a live history update while Plan Usage is visible.
        store.planUtilizationHistoryRevision &+= 1
        controller.refreshHostedSubviewMenu(submenu)

        let refreshedControls = try Self.burndownAndUtilizationControls(in: submenu)
        #expect(refreshedControls.burndown.selectedSegment == 1)
        #expect(refreshedControls.utilization.selectedSegment == 1)
    }

    @Test
    func `malformed persisted chart tab entries are ignored without discarding valid providers`() {
        let defaults = InMemoryUserDefaults(values: [
            "quotaBurndownSelectedSeriesByProvider": "invalid",
            "planUtilizationSelectedSeriesByProvider": 42,
        ])
        let settings = Self.makeSettings(defaults: defaults)
        #expect(settings.selectedQuotaBurndownSeriesID(for: .antigravity) == nil)
        #expect(settings.selectedPlanUtilizationSeriesID(for: .antigravity) == nil)

        defaults.set([
            "antigravity": "weekly:10080",
            "codex": "   ",
            "claude": 123,
        ] as [String: Any], forKey: "quotaBurndownSelectedSeriesByProvider")

        #expect(settings.selectedQuotaBurndownSeriesID(for: .antigravity) == "weekly:10080")
        #expect(settings.selectedQuotaBurndownSeriesID(for: .codex) == nil)
        #expect(settings.selectedQuotaBurndownSeriesID(for: .claude) == nil)

        settings.setSelectedQuotaBurndownSeriesID("weekly:10080", for: .codex)
        #expect(settings.selectedQuotaBurndownSeriesID(for: .antigravity) == "weekly:10080")
        #expect(settings.selectedQuotaBurndownSeriesID(for: .codex) == "weekly:10080")

        settings.setSelectedQuotaBurndownSeriesID(nil, for: .antigravity)
        settings.setSelectedQuotaBurndownSeriesID("  ", for: .codex)
        #expect(defaults.object(forKey: "quotaBurndownSelectedSeriesByProvider") == nil)
    }
}
