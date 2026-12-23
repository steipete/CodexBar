import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

extension StatusMenuTests {
    @Test
    func `fresh split menu does not schedule a delayed rebuild`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = false
        enableTestProviders([.codex], settings: settings)
        let controller = StatusItemController(
            store: self.makeCodexStore(settings: settings, dashboardAuthorized: false),
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        controller.menuRefreshEnabledOverrideForTesting = true
        let menu = try #require(controller.providerMenus[.codex])
        controller.markMenuFresh(menu)
        controller.cancelAllClosedMenuRebuilds()

        controller.prepareAttachedClosedMenusIfNeeded()

        #expect(controller.closedMenuRebuildTasks.isEmpty)
    }

    @Test
    func `stale data refresh suppresses icon attached closed menu preparation`() async {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        enableTestProviders([.codex], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        StatusItemController.setClosedMenuPreparationDelayForTesting(.zero)
        defer { StatusItemController.resetClosedMenuPreparationDelayForTesting() }

        controller.menuRefreshEnabledOverrideForTesting = true
        await yieldForPendingTasks(20)
        let menu = controller.makeMenu()
        // Simulate a closed menu that was attached by an icon update but has never been opened.
        controller.fallbackMenu = menu
        controller.statusItem.menu = menu
        let key = ObjectIdentifier(menu)

        controller.invalidateMenus(allowStaleContentDuringDataRefresh: true)
        controller.prepareAttachedClosedMenusIfNeeded()
        await yieldForPendingTasks(40)

        #expect(controller.openMenus.isEmpty)
        #expect(controller.menuVersions[key] == nil)

        controller.menuWillOpen(menu)
        defer { controller.menuDidClose(menu) }

        #expect(controller.menuVersions[key] == controller.menuContentVersion)
    }

    @Test
    func `stale refresh completion requeues required closed menu preparation blocked by refresh`() async {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        enableTestProviders([.codex], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        StatusItemController.setClosedMenuPreparationDelayForTesting(.zero)
        defer { StatusItemController.resetClosedMenuPreparationDelayForTesting() }

        controller.menuRefreshEnabledOverrideForTesting = true
        await yieldForPendingTasks(20)
        let menu = controller.makeMenu()
        controller.fallbackMenu = menu
        controller.statusItem.menu = menu

        controller.populateMenu(menu, provider: nil)
        controller.markMenuFresh(menu)
        let key = ObjectIdentifier(menu)
        let openedVersion = controller.menuVersions[key]

        controller.invalidateMenus()
        let requiredVersion = controller.latestRequiredMenuRebuildVersion
        store.isRefreshing = true
        await expectEventually { controller.closedMenuRebuildTasks[key] == nil }

        #expect(requiredVersion > (openedVersion ?? -1))
        #expect(controller.closedMenuRebuildTasks[key] == nil)
        #expect(controller.menuVersions[key] == openedVersion)

        store.isRefreshing = false
        controller.fallbackMenu = menu
        controller.statusItem.menu = menu
        controller.invalidateMenus(allowStaleContentDuringDataRefresh: true)
        await expectEventually { controller.menuVersions[key] != openedVersion }

        #expect(controller.openMenus.isEmpty)
        #expect(controller.menuVersions[key] == controller.menuContentVersion)
    }

    @Test
    func `manual refresh completion requeues required closed menu preparation`() async throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        enableTestProviders([.codex], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        StatusItemController.setClosedMenuPreparationDelayForTesting(.zero)
        defer { StatusItemController.resetClosedMenuPreparationDelayForTesting() }

        controller.menuRefreshEnabledOverrideForTesting = true
        let menu = controller.makeMenu()
        controller.fallbackMenu = menu
        controller.statusItem.menu = menu
        controller.populateMenu(menu, provider: nil)
        controller.markMenuFresh(menu)
        let key = ObjectIdentifier(menu)
        let initialVersion = controller.menuVersions[key]

        let gate = ManualRefreshGate()
        controller._test_manualRefreshOperation = { await gate.wait() }
        defer {
            gate.resume()
            controller._test_manualRefreshOperation = nil
        }
        controller.refreshNow()
        let task = try #require(controller.manualRefreshTasks[.global])

        controller.invalidateMenus()
        await yieldForPendingTasks(40)

        #expect(controller.menuVersions[key] == initialVersion)

        gate.resume()
        await task.value
        await expectEventually { controller.menuVersions[key] != initialVersion }

        #expect(controller.openMenus.isEmpty)
        #expect(controller.menuVersions[key] == controller.menuContentVersion)
    }

    @Test
    func `closed menu prewarm waits for other menu tracking to end`() async {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = false

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        StatusItemController.setClosedMenuPreparationDelayForTesting(.milliseconds(50))
        defer { StatusItemController.resetClosedMenuPreparationDelayForTesting() }

        controller.menuRefreshEnabledOverrideForTesting = true
        let closedMenu = controller.makeMenu(for: .claude)
        controller.providerMenus[.claude] = closedMenu
        controller.populateMenu(closedMenu, provider: .claude)
        controller.markMenuFresh(closedMenu)
        let closedKey = ObjectIdentifier(closedMenu)
        let closedVersion = controller.menuVersions[closedKey]

        controller.invalidateMenus()
        controller.rebuildClosedMenuIfNeeded(closedMenu)
        #expect(controller.closedMenuRebuildTasks[closedKey] != nil)

        let visibleMenu = controller.makeMenu(for: .codex)
        controller.menuWillOpen(visibleMenu)
        try? await Task.sleep(for: .milliseconds(80))
        await expectEventually { controller.closedMenuRebuildTasks[closedKey] == nil }

        #expect(controller.menuVersions[closedKey] == closedVersion)
        #expect(controller.openMenus[ObjectIdentifier(visibleMenu)] != nil)

        controller.menuDidClose(visibleMenu)
        try? await Task.sleep(for: .milliseconds(80))
        await expectEventually { controller.menuVersions[closedKey] != closedVersion }

        #expect(controller.openMenus.isEmpty)
        #expect(controller.menuVersions[closedKey] == controller.menuContentVersion)
    }

    @Test
    func `data refresh while persistent menu is open rebuilds on close`() async {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        enableTestProviders([.codex], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }
        StatusItemController.setClosedMenuPreparationDelayForTesting(.zero)
        defer { StatusItemController.resetClosedMenuPreparationDelayForTesting() }

        controller.menuRefreshEnabledOverrideForTesting = true
        let menu = controller.makeMenu()
        controller.fallbackMenu = menu
        controller.statusItem.menu = menu

        controller.menuWillOpen(menu)
        let key = ObjectIdentifier(menu)
        let openedVersion = controller.menuVersions[key]

        controller.invalidateMenus(allowStaleContentDuringDataRefresh: true)
        #expect(controller.menuContentVersion != openedVersion)
        #expect(controller.menuVersions[key] == openedVersion)

        controller.menuDidClose(menu)
        await expectEventually { controller.menuVersions[key] != openedVersion }

        #expect(controller.openMenus.isEmpty)
        #expect(controller.menuVersions[key] == controller.menuContentVersion)
        #expect(controller.menuVersions[key] != openedVersion)
    }
}
