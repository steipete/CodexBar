import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct WeeklyResetOrderTests {
    @Test
    func `opening the menu bar popup puts the next weekly resets first in the provider tabs`() throws {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        settings.mergeIcons = true
        settings.refreshFrequency = .manual
        let manual: [ProviderInstanceID] = [.codex, .antigravity, .kimi, .deepseek]
        enableTestProviders(Set(manual.compactMap(\.firstPartyProvider)), settings: settings)
        settings.setProviderOrder(manual)
        settings.selectedMenuProvider = .codex
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let now = Date.now
        let weekly = 7 * 24 * 60
        store.snapshots[.codex] = UsageSnapshot(
            primary: nil,
            secondary: self.window(minutes: weekly, reset: now.addingTimeInterval(3600)),
            updatedAt: now)
        store.snapshots[.kimi] = UsageSnapshot(
            primary: self.window(minutes: weekly, reset: now.addingTimeInterval(7200)),
            secondary: nil,
            updatedAt: now)
        store.snapshots[.antigravity] = UsageSnapshot(
            primary: self.window(minutes: 300, reset: now.addingTimeInterval(1800)),
            secondary: nil,
            updatedAt: now)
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
        let menu = controller.makeMenu()
        controller.mergedMenu = menu

        func openSwitcher() throws -> ProviderSwitcherView {
            controller.menuWillOpen(menu)
            defer { controller.menuDidClose(menu) }
            return try #require(menu.items.first?.view as? ProviderSwitcherView)
        }

        let initial = try openSwitcher()
        #expect(initial.providerIDs == manual)
        try self.saveProofIfRequested(initial, name: "before")

        settings.providersSortedByWeeklyReset = true
        let sorted = try openSwitcher()
        #expect(sorted.providerIDs == [.codex, .kimi, .antigravity, .deepseek])
        #expect(sorted._test_segmentTitles().first == L("Overview"))

        store.snapshots[.kimi] = UsageSnapshot(
            primary: self.window(minutes: weekly, reset: now.addingTimeInterval(900)),
            secondary: nil,
            updatedAt: now.addingTimeInterval(30))
        let refreshed = try openSwitcher()
        #expect(refreshed.providerIDs == [.kimi, .codex, .antigravity, .deepseek])
        #expect(refreshed._test_segmentTitles().first == L("Overview"))
        #expect(refreshed.subviews.compactMap { $0 as? NSButton }.first { $0.state == .on }?.tag == 2)
        #expect(Array(settings.orderedProviders().prefix(manual.count)) == manual)
        try self.saveProofIfRequested(refreshed, name: "after")
    }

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
            [.kimi, .codex, .gemini])

        store.snapshots[.gemini] = UsageSnapshot(primary: day, secondary: week, updatedAt: now)
        #expect(store.mergedOverviewRows(for: providers, now: now).map(\.provider) ==
            [.gemini, .kimi, .codex])
        #expect(store.mergedOverviewRows(for: providers, now: now.addingTimeInterval(3600)).map(\.provider) ==
            [.codex, .gemini, .kimi])
    }

    @Test
    func `reopening overview refreshes account rows when an inactive weekly reset expires`() throws {
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        settings.mergeIcons = true
        settings.refreshFrequency = .manual
        settings.mergedOverviewAllAccounts = true
        settings.providersSortedByWeeklyReset = true
        settings.mergedMenuLastSelectedWasOverview = true
        enableTestProviders([.claude, .codex], settings: settings)
        settings.addTokenAccount(provider: .claude, label: "Expiring", token: "fixture-expiring")
        settings.addTokenAccount(provider: .claude, label: "Later", token: "fixture-later")
        let accounts = settings.tokenAccounts(for: .claude)
        #expect(accounts.count == 2)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let now = Date()
        let weekly = 7 * 24 * 60

        func accountSnapshot(account: ProviderTokenAccount, reset: Date) -> TokenAccountUsageSnapshot {
            TokenAccountUsageSnapshot(
                account: account,
                snapshot: UsageSnapshot(
                    primary: nil,
                    secondary: self.window(minutes: weekly, reset: reset),
                    updatedAt: now),
                error: nil,
                sourceLabel: "fixture",
                cacheKey: store.tokenAccountSnapshotCacheKey(provider: .claude, account: account))
        }

        store.accountSnapshots[.claude] = [
            accountSnapshot(account: accounts[0], reset: now.addingTimeInterval(3600)),
            accountSnapshot(account: accounts[1], reset: now.addingTimeInterval(7200)),
        ]
        store.snapshots[.claude] = store.accountSnapshots[.claude]?[1].snapshot
        store.snapshots[.codex] = UsageSnapshot(
            primary: nil,
            secondary: self.window(minutes: weekly, reset: now.addingTimeInterval(10800)),
            updatedAt: now)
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
        let menu = controller.makeMenu()
        controller.mergedMenu = menu

        func openOverview() {
            controller.menuWillOpen(menu)
            controller.menuDidClose(menu)
        }

        func overviewRowIDs() -> [String] {
            menu.items.compactMap { $0.representedObject as? String }
                .filter { $0.hasPrefix(StatusItemController.overviewRowIdentifierPrefix) }
                .map { String($0.dropFirst(StatusItemController.overviewRowIdentifierPrefix.count)) }
        }

        let claudeRowIDs = accounts.map { "\(ProviderInstanceID.claude.rawValue)/account/\($0.id.uuidString)" }
        openOverview()
        #expect(overviewRowIDs() == [claudeRowIDs[0], claudeRowIDs[1], ProviderInstanceID.codex.rawValue])
        #expect(try #require(menu.items.first?.view as? ProviderSwitcherView).providerIDs == [.claude, .codex])

        store.accountSnapshots[.claude]?[0] = accountSnapshot(
            account: accounts[0], reset: now.addingTimeInterval(-3600))
        openOverview()
        #expect(try #require(menu.items.first?.view as? ProviderSwitcherView).providerIDs == [.claude, .codex])
        #expect(overviewRowIDs() == [claudeRowIDs[1], ProviderInstanceID.codex.rawValue, claudeRowIDs[0]])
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

    private func saveProofIfRequested(_ switcher: ProviderSwitcherView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_WEEKLY_SWITCHER_PROOF_DIR"] else { return }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: switcher.intrinsicContentSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = switcher
        defer { window.close() }
        window.layoutIfNeeded()
        switcher.layoutSubtreeIfNeeded()
        let bitmap = try #require(switcher.bitmapImageRepForCachingDisplay(in: switcher.bounds))
        switcher.cacheDisplay(in: switcher.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: output.appendingPathComponent("weekly-reset-switcher-\(name).png"), options: .atomic)
    }
}
