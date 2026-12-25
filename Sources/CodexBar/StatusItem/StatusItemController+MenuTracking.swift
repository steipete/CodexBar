import AppKit
import CodexBarCore

extension StatusItemController {
    func beginMenuTrackingSession(for menu: NSMenu) {
        self.menuCardRefreshMonitor.isActive = true
        if menu.supermenu != nil, !self.isHostedSubviewMenu(menu) {
            self.advanceMenuInteraction(for: self.rootMenu(for: menu))
        }
        let menuID = ObjectIdentifier(menu)
        let generation = self.menuSession.beginTrackingSession(menuID)
        (menu as? StatusItemMenu)?.menuInteractionGeneration = generation
        self.refreshStatusItemContentForColorMode()
    }

    func endMenuTrackingSession(for menu: NSMenu) {
        (menu as? StatusItemMenu)?.menuInteractionGeneration = nil
        self.menuSession.endTrackingSession(ObjectIdentifier(menu))
        self.refreshStatusItemContentForColorMode()
    }

    private func rootMenu(for menu: NSMenu) -> NSMenu {
        var root = menu
        while let parent = root.supermenu {
            root = parent
        }
        return root
    }

    private static let defaultClosedMenuPreparationDelay: Duration = .milliseconds(350)

    var isMenuRefreshEnabled: Bool {
        #if DEBUG
        if let menuRefreshEnabledOverrideForTesting {
            return menuRefreshEnabledOverrideForTesting
        }
        #endif
        return self.menuRefreshEnabledForController
    }

    #if DEBUG
    private static var closedMenuPreparationDelay = defaultClosedMenuPreparationDelay
    static func setClosedMenuPreparationDelayForTesting(_ delay: Duration) {
        self.closedMenuPreparationDelay = delay
    }

    static func resetClosedMenuPreparationDelayForTesting() {
        self.closedMenuPreparationDelay = self.defaultClosedMenuPreparationDelay
    }
    #else
    private static let closedMenuPreparationDelay = defaultClosedMenuPreparationDelay
    #endif

    func invalidateMenus(
        refreshOpenMenus: Bool = false,
        deferOpenParentMenuRebuild: Bool = false,
        allowStaleContentDuringDataRefresh: Bool = false)
    {
        guard !self.hasPreparedForAppShutdown else { return }
        let preservesMergedSwitcherContentCaches = self.preservesMergedSwitcherContentCachesDuringInvalidation
        self.menuSession.invalidate(
            allowsStaleContent: allowStaleContentDuringDataRefresh,
            requiresRebuild: !preservesMergedSwitcherContentCaches)
        if !preservesMergedSwitcherContentCaches {
            self.clearMergedSwitcherContentCaches()
        }
        self.pruneVersionScopedMenuCardHeightCache()
        guard self.isMenuRefreshEnabled else { return }
        if !self.openMenus.isEmpty {
            guard refreshOpenMenus else { return }
            self.refreshOpenMenusAllowingParentRebuild(
                deferParentRebuildDuringTracking: deferOpenParentMenuRebuild)
            self.scheduleOpenMenuInvalidationRetry(
                deferParentRebuildDuringTracking: deferOpenParentMenuRebuild)
            return
        }
        self.prepareAttachedClosedMenusIfNeeded(dataRefresh: allowStaleContentDuringDataRefresh)
    }

    func prepareAttachedClosedMenusIfNeeded(dataRefresh: Bool = false) {
        guard self.isMenuRefreshEnabled, self.openMenus.isEmpty else { return }
        let refreshing = self.isMenuDataRefreshInFlight
        guard dataRefresh || !refreshing else { return }
        let menus = self.attachedMenusForClosedPreparation()
        let preparationPlan = self.menuSession.closedPreparationPlan(
            for: menus.lazy.map(ObjectIdentifier.init))
        guard preparationPlan != .none else {
            guard dataRefresh else { return }
            self.cancelAllClosedMenuRebuilds()
            for menu in menus {
                self.menuSession.clearNextOpenDeferral(ObjectIdentifier(menu))
            }
            return
        }
        guard !refreshing else { return }
        for menu in menus {
            let key = ObjectIdentifier(menu)
            switch preparationPlan {
            case .none:
                return
            case .nonDeferred:
                guard self.menuSession.needsRefresh(key),
                      !self.menuSession.isDeferredUntilNextOpen(key) else { continue }
            case let .required(requiredVersion):
                self.menuSession.clearNextOpenDeferral(key)
                guard self.menuSession.isRenderedVersion(key, olderThan: requiredVersion) else { continue }
            }
            self.handleClosedPersistentMenuNeedingRefresh(menu)
        }
    }

    var isMenuDataRefreshInFlight: Bool {
        self.store.isRefreshing ||
            !self.manualRefreshTasks.isEmpty ||
            !self.store.refreshingProviders.isEmpty ||
            !self.store.tokenRefreshInFlight.isEmpty
    }

    func removeMenuTrackingState(_ key: ObjectIdentifier) {
        self.menuProviders.removeValue(forKey: key)
        self.menuSession.removeMenu(key)
        self.menuReadinessSignatures.removeValue(forKey: key)
        self.menuIdentitySignatures.removeValue(forKey: key)
        self.menuOverviewTrendValidity.removeValue(forKey: key)
    }

    func cancelMenuWork(_ key: ObjectIdentifier) {
        self.menuRefreshTasks.removeValue(forKey: key)?.cancel()
        self.cancelClosedMenuRebuild(key)
        self.openMenuRebuildTasks.removeValue(forKey: key)?.cancel()
        self.openMenuRebuildRequests.cancel(for: key)
        self.openMenuRebuildsClosingHostedSubviewMenus.remove(key)
        self.pendingMenuBaselineResyncs.remove(key)
        self.cancelManualRefreshViewportRestore(for: key)
    }

    func clearMenuHighlight(_ key: ObjectIdentifier) {
        self.keyboardHighlightedMenus.remove(key)
        if let highlightedView = self.highlightedMenuItems.removeValue(forKey: key)?.view {
            (highlightedView as? MenuCardHighlighting)?.setHighlighted(false)
        }
        self.nativeHighlightDeferredMenuRebuilds.removeValue(forKey: key)
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        self.menu(menu, willHighlight: item, eventType: NSApp?.currentEvent?.type)
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?, eventType: NSEvent.EventType?) {
        let key = ObjectIdentifier(menu)
        let wasKeyboardHighlighted = self.keyboardHighlightedMenus.contains(key)
        switch eventType {
        case .keyDown:
            self.keyboardHighlightedMenus.insert(key)
        case .mouseMoved, .mouseEntered, .mouseExited, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
             .otherMouseDragged, .scrollWheel:
            self.keyboardHighlightedMenus.remove(key)
        default:
            break
        }
        let previous = self.highlightedMenuItems[key]
        guard previous !== item else {
            if wasKeyboardHighlighted != self.keyboardHighlightedMenus.contains(key), let item {
                self.applyMenuCardHighlight(item, highlighted: true)
            }
            return
        }
        let previousWasNative = self.isNativeMenuItemHighlighted(in: menu)

        if let previous {
            (previous.view as? MenuCardHighlighting)?.setHighlighted(false)
        }

        if let item,
           item.isEnabled,
           (item.view as? MenuCardHighlighting)?.allowsMenuHighlight != false
        {
            self.highlightedMenuItems[key] = item
            self.applyMenuCardHighlight(item, highlighted: true)
        } else {
            self.highlightedMenuItems.removeValue(forKey: key)
        }

        if previousWasNative, !self.isNativeMenuItemHighlighted(in: menu) {
            self.resumeMenuRebuildDeferredForNativeHighlightIfNeeded(menu)
        }
    }

    func applyMenuCardHighlight(_ item: NSMenuItem, highlighted: Bool) {
        let view = item.view as? MenuCardHighlighting
        // Keep native selection tracking intact; only pointer-driven custom-row rendering is optional.
        let keyboardSelected = item.menu.map { self.keyboardHighlightedMenus.contains(ObjectIdentifier($0)) } ?? false
        view?.setHighlighted(highlighted && item.isEnabled && view?.allowsMenuHighlight != false
            && (self.settings.highlightMenuCardsOnHover || keyboardSelected))
    }

    func removeMenuLifecycleState(_ key: ObjectIdentifier) {
        self.openMenus.removeValue(forKey: key)
        self.cancelMenuWork(key)
        self.clearMenuHighlight(key)
        self.removeMenuTrackingState(key)
    }

    func handleClosedPersistentMenuNeedingRefresh(_ menu: NSMenu) {
        if menu === self.mergedMenu {
            // menuWillOpen repopulates the merged menu. Avoid hosting-view layout on dismiss and store ticks (#1274).
            self.menuSession.deferUntilNextOpen(ObjectIdentifier(menu))
        } else {
            self.rebuildClosedMenuIfNeeded(menu)
        }
    }

    func refreshMenuForOpenIfNeeded(_ menu: NSMenu, provider: UsageProvider?) {
        self.menuSession.clearNextOpenDeferral(ObjectIdentifier(menu))
        let weeklyOrderChanged = self.weeklyMenuOrderChanged(in: menu)
        let overviewTrendExpired = self.overviewTrendWindowExpired(in: menu)
        guard weeklyOrderChanged || overviewTrendExpired || self.menuNeedsRefresh(menu) else { return }
        if !weeklyOrderChanged, !overviewTrendExpired, self.canPreserveStaleMenuContentForInstantOpen(menu) {
            #if DEBUG
            self.menuLogger.debug(
                "menu open kept existing content for instant render",
                metadata: [
                    "items": "\(menu.items.count)",
                    "provider": provider?.rawValue ?? "nil",
                    "storeRefreshing": self.store.isRefreshing ? "1" : "0",
                ])
            #endif
            if self.isMenuRefreshEnabled, !self.isMenuDataRefreshInFlight {
                self.scheduleOpenMenuRebuildIfStillVisible(
                    menu,
                    provider: provider,
                    resyncReadinessBaselineAfterRebuild: self.openMenus.isEmpty)
            }
            return
        }
        self.populateMenu(menu, provider: provider)
        self.markMenuFresh(menu)
    }

    private func weeklyMenuOrderChanged(in menu: NSMenu) -> Bool {
        guard self.settings.providersSortedByWeeklyReset,
              let switcher = menu.items.first?.view as? ProviderSwitcherView
        else { return false }
        let enabledProviders = self.store.enabledFirstPartyProvidersForDisplay()
        if switcher.providerIDs != self.switcherProviderIDs(enabledFirstPartyProviders: enabledProviders) {
            return true
        }
        guard self.lastMergedMenuContentSelection == .overview else { return false }
        let renderedRowIDs = menu.items.compactMap { $0.representedObject as? String }
            .filter { $0.hasPrefix(Self.overviewRowIdentifierPrefix) }
        let sortedRowIDs = self.store.mergedOverviewRows(
            for: self.visibleOverviewProviderIDs(enabledProviders: enabledProviders),
            claudeSwapInspectedAccountID: self.claudeSwapInspectedAccountID)
            .map { "\(Self.overviewRowIdentifierPrefix)\($0.id)" }
        return renderedRowIDs != sortedRowIDs
    }

    private func canPreserveStaleMenuContentForInstantOpen(_ menu: NSMenu) -> Bool {
        guard !menu.items.isEmpty else { return false }
        let key = ObjectIdentifier(menu)
        return self.menuSession.canPreserveStaleContent(for: key) &&
            self.menuIdentitySignatures[key] == self.menuIdentitySignature(
                for: self.renderedProviders(for: menu))
    }

    private func attachedMenusForClosedPreparation() -> [NSMenu] {
        var seen = Set<ObjectIdentifier>()
        var menus: [NSMenu] = []
        func append(_ menu: NSMenu?) {
            guard let menu, seen.insert(ObjectIdentifier(menu)).inserted else { return }
            menus.append(menu)
        }

        append(self.statusItem.menu)
        append(self.mergedMenu)
        append(self.fallbackMenu)
        for item in self.statusItems.values {
            append(item.menu)
        }
        for menu in self.providerMenus.values {
            append(menu)
        }
        return menus
    }

    func renderedMenuWidth(for menu: NSMenu) -> CGFloat {
        let menuKey = ObjectIdentifier(menu)
        let trackedWindowWidth: CGFloat? = if self.openMenus[menuKey] != nil {
            menu.items.lazy.compactMap { item -> CGFloat? in
                guard let window = item.view?.window else { return nil }
                let contentWidth = window.contentLayoutRect.width
                return contentWidth > 0 ? contentWidth : window.frame.width
            }.first
        } else {
            nil
        }
        return Self.resolvedRenderedMenuWidth(
            menuWidth: menu.size.width,
            trackedWindowWidth: trackedWindowWidth)
    }

    static func resolvedRenderedMenuWidth(
        menuWidth: CGFloat,
        trackedWindowWidth: CGFloat?) -> CGFloat
    {
        max(
            ceil(menuWidth),
            ceil(trackedWindowWidth ?? 0),
            menuCardBaseWidth)
    }

    func rebuildClosedMenuIfNeeded(_ menu: NSMenu) {
        guard !self.hasPreparedForAppShutdown else { return }
        guard !self.isMenuDataRefreshInFlight else { return }
        let key = ObjectIdentifier(menu)
        let rebuildToken = self.closedMenuRebuildRequests.replaceRequest(for: key)
        self.closedMenuRebuildTasks[key]?.cancel()
        self.closedMenuRebuildTasks[key] = Task { @MainActor [weak self, weak menu] in
            let delay = Self.closedMenuPreparationDelay
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard let self else { return }
            defer {
                if self.closedMenuRebuildRequests.finish(rebuildToken, for: key) {
                    self.closedMenuRebuildTasks.removeValue(forKey: key)
                }
            }
            guard let menu else { return }
            guard self.closedMenuRebuildRequests.isCurrent(rebuildToken, for: key) else { return }
            guard !self.hasPreparedForAppShutdown else { return }
            guard !self.isMenuDataRefreshInFlight else { return }
            // A delayed prewarm for one menu must never populate while another menu is tracking.
            guard self.openMenus.isEmpty else { return }
            guard self.menuNeedsRefresh(menu) else { return }
            let provider = self.menuProvider(for: menu)
            self.populateMenu(menu, provider: provider)
            self.markMenuFresh(menu)
            #if DEBUG
            if self.lastLoggedClosedMenuRebuildVersion != self.menuSession.contentVersion {
                self.lastLoggedClosedMenuRebuildVersion = self.menuSession.contentVersion
                self.menuLogger.debug(
                    "closed menu rebuild completed",
                    metadata: [
                        "items": "\(menu.items.count)",
                        "provider": provider?.rawValue ?? "nil",
                    ])
            }
            #endif
        }
    }

    func cancelClosedMenuRebuild(_ menu: NSMenu) {
        self.cancelClosedMenuRebuild(ObjectIdentifier(menu))
    }

    private func cancelClosedMenuRebuild(_ key: ObjectIdentifier) {
        self.closedMenuRebuildTasks.removeValue(forKey: key)?.cancel()
        self.closedMenuRebuildRequests.cancel(for: key)
    }

    func cancelAllClosedMenuRebuilds() {
        for task in self.closedMenuRebuildTasks.values {
            task.cancel()
        }
        self.closedMenuRebuildTasks.removeAll(keepingCapacity: false)
        self.closedMenuRebuildRequests.cancelAll()
    }

    func menuNeedsRefresh(_ menu: NSMenu) -> Bool {
        self.menuSession.needsRefresh(ObjectIdentifier(menu))
    }

    func markMenuFresh(_ menu: NSMenu) {
        let key = ObjectIdentifier(menu)
        self.menuSession.markFresh(key)
        self.menuReadinessSignatures[key] = self.menuAdjunctReadinessSignature()
        self.menuIdentitySignatures[key] = self.menuIdentitySignature(
            for: self.renderedProviders(for: menu))
        self.reconcileOverviewTrendValidity(for: menu)
    }

    func overviewTrendWindowExpired(in menu: NSMenu) -> Bool {
        guard let validity = self.menuOverviewTrendValidity[ObjectIdentifier(menu)] else { return false }
        return !validity.contains(self.overviewTrendNow())
    }

    func reconcileOverviewTrendValidity(for menu: NSMenu) {
        let key = ObjectIdentifier(menu)
        if !menu.items.contains(where: { ($0.representedObject as? String) == "overviewTokenTrend" }) {
            self.menuOverviewTrendValidity.removeValue(forKey: key)
        }
        self.scheduleOverviewTrendExpiryRefreshIfNeeded(for: menu)
    }

    func cancelOverviewTrendExpiryTimer() {
        self.overviewTrendExpiryTimer?.invalidate()
        self.overviewTrendExpiryTimer = nil
    }

    /// Schedules a common-modes timer so an open Overview menu reprojects cached token history
    /// when the displayed chart's validity window rolls over during AppKit menu tracking.
    func scheduleOverviewTrendExpiryRefreshIfNeeded(for menu: NSMenu) {
        self.cancelOverviewTrendExpiryTimer()
        guard self.isMenuRefreshEnabled, !self.hasPreparedForAppShutdown else { return }
        let key = ObjectIdentifier(menu)
        guard self.openMenus[key] != nil,
              let validity = self.menuOverviewTrendValidity[key]
        else { return }
        let delay = validity.end.timeIntervalSince(self.overviewTrendNow())
        guard delay > 0 else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let menu = self.openMenus[key] else { return }
                self.handleOverviewTrendExpiryTick(for: menu)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.overviewTrendExpiryTimer = timer
    }

    func handleOverviewTrendExpiryTick(for menu: NSMenu) {
        self.overviewTrendExpiryTimer = nil
        let key = ObjectIdentifier(menu)
        guard self.openMenus[key] != nil, !self.hasPreparedForAppShutdown else { return }
        guard self.overviewTrendWindowExpired(in: menu) else {
            self.scheduleOverviewTrendExpiryRefreshIfNeeded(for: menu)
            return
        }
        if self.hasOpenHostedSubviewMenu() {
            self.invalidateMenus(refreshOpenMenus: false)
            return
        }
        // `rebuildOpenMenuIfStillVisible` arms the next expiry via `markMenuFresh` once rebuilt,
        // or defers cleanly until a native menu highlight clears without spinning on an elapsed deadline.
        self.rebuildOpenMenuIfStillVisible(menu, provider: self.menuProvider(for: menu))
    }

    private func menuIdentitySignature(for providers: [UsageProvider]) -> String {
        var parts: [String] = []
        for target in providers {
            parts.append(target.rawValue)
            parts.append(self.providerIdentitySignature(
                self.store.snapshot(for: target.instanceID)?.identity(for: target.instanceID)))

            // Provider-specific by design: Codex managed profiles and Claude swap accounts contribute extra identity
            // sources beyond the generic provider snapshot/account fallback.
            if target != .codex, self.store.metadata(for: target).usesAccountFallback {
                let account = self.store.accountInfo(for: target)
                parts.append(Self.menuIdentityField(account.email))
                parts.append(Self.menuIdentityField(account.plan))
            }

            for accountSnapshot in self.store.accountSnapshots[target.instanceID] ?? [] {
                parts.append(accountSnapshot.account.id.uuidString)
                parts.append(Self.menuIdentityField(accountSnapshot.account.label))
                parts.append(self.providerIdentitySignature(accountSnapshot.snapshot?.identity(for: target.instanceID)))
            }

            if target == .codex {
                parts.append(Self.menuIdentityField(self.account.email))
                parts.append(Self.menuIdentityField(self.account.plan))
                for account in self.settings.codexVisibleAccountProjectionForMenuDisplay?.visibleAccounts ?? [] {
                    parts.append(Self.menuIdentityField(account.id))
                    parts.append(Self.menuIdentityField(account.email))
                    parts.append(Self.menuIdentityField(account.workspaceLabel))
                    parts.append(account.isActive ? "active" : "inactive")
                    parts.append(account.isLive ? "live" : "stored")
                }
                for accountSnapshot in self.store.codexAccountSnapshots {
                    parts.append(Self.menuIdentityField(accountSnapshot.id))
                    parts.append(self.providerIdentitySignature(
                        accountSnapshot.snapshot?.identity(for: target.instanceID)))
                }
            }

            if target == .kilo {
                for scopeSnapshot in self.store.kiloScopeSnapshots {
                    parts.append(Self.menuIdentityField(scopeSnapshot.id))
                    parts
                        .append(self
                            .providerIdentitySignature(scopeSnapshot.snapshot?.identity(for: target.instanceID)))
                }
            }

            if target == .claude {
                parts.append(Self.menuIdentityField(self.store.claudeSwapLastError ?? ""))
                for accountSnapshot in self.store.claudeSwapAccountSnapshots {
                    parts.append(Self.menuIdentityField(accountSnapshot.id.opaqueID))
                    parts.append(accountSnapshot.isActive ? "active" : "inactive")
                    parts.append(self.providerIdentitySignature(
                        accountSnapshot.snapshot?.identity(for: target.instanceID)))
                }
            }
        }
        return parts.joined(separator: "|")
    }

    private func providerIdentitySignature(_ identity: ProviderIdentitySnapshot?) -> String {
        [
            identity?.providerID?.rawValue ?? "",
            Self.menuIdentityField(identity?.accountEmail),
            Self.menuIdentityField(identity?.accountOrganization),
            Self.menuIdentityField(identity?.loginMethod),
        ].joined(separator: ":")
    }

    private static func menuIdentityField(_ value: String?) -> String {
        let value = value ?? ""
        return "\(value.utf8.count):\(value)"
    }

    func hasOpenHostedSubviewMenu() -> Bool {
        self.openMenus.values.contains { self.isHostedSubviewMenu($0) }
    }

    func hasOpenNonHostedChildMenu() -> Bool {
        self.openMenus.values.contains { $0.supermenu != nil && !self.isHostedSubviewMenu($0) }
    }

    /// Marks the open root menu stale and schedules one in-place rebuild that is allowed to run now.
    /// The rebuild is not deferred for the whole tracking session, so delayed updates (e.g. account-scoped
    /// refresh phases, #3709) reach the open menu. Unlike `rebuildOpenMenuIfStillVisible`, the content version
    /// is bumped so stale-state and hosted-submenu close reconciliation still observe the change.
    func scheduleOpenRootMenuDataRebuildIfStillVisible(
        _ menu: NSMenu,
        provider: UsageProvider,
        isCurrent: (@MainActor () -> Bool)? = nil)
    {
        let key = ObjectIdentifier(menu)
        guard self.openMenus[key] != nil else { return }
        guard !self.isHostedSubviewMenu(menu) else { return }
        let stillSelected: @MainActor () -> Bool = { [weak self, weak menu] in
            guard let self, let menu else { return false }
            guard isCurrent?() ?? true else { return false }
            if let selection = self.resolvedMergedMenuSelection(
                enabledProviders: self.store.enabledFirstPartyProvidersForDisplay())
            {
                return selection == .provider(provider.instanceID)
            }
            return self.menuProvider(for: menu) == provider
        }
        // Late account data must not replace a newer provider/Overview selection request.
        guard stillSelected() else { return }
        self.invalidateMenus(refreshOpenMenus: false, allowStaleContentDuringDataRefresh: true)
        self.scheduleTrackingMenuRebuildIfStillVisible(menu, provider: provider, beforeRebuild: stillSelected)
    }

    func rebuildOpenMenuIfStillVisible(_ menu: NSMenu, provider: UsageProvider?) {
        let key = ObjectIdentifier(menu)
        guard self.openMenus[key] != nil else { return }
        let isHostedSubviewMenu = self.isHostedSubviewMenu(menu)
        guard isHostedSubviewMenu || !self.hasOpenHostedSubviewMenu() else { return }
        guard !self.isNativeMenuItemHighlighted(in: menu) else {
            self.nativeHighlightDeferredMenuRebuilds[key] = NativeHighlightDeferredMenuRebuild(provider: provider)
            return
        }
        self.nativeHighlightDeferredMenuRebuilds.removeValue(forKey: key)
        if isHostedSubviewMenu {
            self.refreshHostedSubviewMenu(menu)
        } else {
            self.populateMenu(menu, provider: provider)
            self.markMenuFresh(menu)
            self.menuSession.clearParentRebuildDeferral(key)
            self.applyIcon(phase: nil)
            self.scheduleDeferredManualRefreshViewportRestoreAfterRebuild(for: menu)
        }
        #if DEBUG
        self._test_openMenuRebuildObserver?(menu)
        #endif
    }

    func isNativeMenuItemHighlighted(in menu: NSMenu) -> Bool {
        let key = ObjectIdentifier(menu)
        guard let item = self.highlightedMenuItems[key], item.menu === menu else { return false }
        return item.isEnabled && item.view == nil
    }

    func resumeMenuRebuildDeferredForNativeHighlightIfNeeded(_ menu: NSMenu) {
        let key = ObjectIdentifier(menu)
        guard let deferredRebuild = self.nativeHighlightDeferredMenuRebuilds[key] else { return }
        guard self.openMenus[key] === menu else {
            self.nativeHighlightDeferredMenuRebuilds.removeValue(forKey: key)
            self.pendingMenuBaselineResyncs.remove(key)
            return
        }
        let isHostedSubviewMenu = self.isHostedSubviewMenu(menu)
        guard isHostedSubviewMenu || !self.hasOpenHostedSubviewMenu() else { return }
        self.nativeHighlightDeferredMenuRebuilds.removeValue(forKey: key)
        self.scheduleOpenMenuRebuildIfStillVisible(
            menu,
            provider: deferredRebuild.provider,
            duringTracking: true)
    }

    func refreshOpenMenusAfterHostedSubviewClose() {
        guard self.isMenuRefreshEnabled else { return }
        guard !self.openMenus.isEmpty else { return }
        if self.isMenuDataRefreshInFlight {
            self.parentMenuRebuildPendingAfterHostedSubviewClose = true
            return
        }
        self.parentMenuRebuildPendingAfterHostedSubviewClose = false
        self.refreshOpenMenusIfNeeded(allowsParentRebuild: true, duringTracking: true)
        self.resumeParentMenuRebuildsDeferredForNativeHighlightAfterHostedSubviewClose()
    }

    private func resumeParentMenuRebuildsDeferredForNativeHighlightAfterHostedSubviewClose() {
        guard !self.hasOpenHostedSubviewMenu() else { return }
        let deferredParents = self.openMenus.values.filter { menu in
            let key = ObjectIdentifier(menu)
            return !self.isHostedSubviewMenu(menu) &&
                self.nativeHighlightDeferredMenuRebuilds[key] != nil
        }
        // Schedule the saved explicit request after the generic dirty-menu pass, even when the native
        // highlight is still active. The scheduled rebuild will defer again, preserving its provider.
        for menu in deferredParents {
            self.resumeMenuRebuildDeferredForNativeHighlightIfNeeded(menu)
        }
    }

    func completeParentMenuRebuildAfterHostedSubviewCloseIfNeeded() {
        guard self.parentMenuRebuildPendingAfterHostedSubviewClose else { return }
        guard !self.isMenuDataRefreshInFlight else { return }
        guard !self.hasOpenHostedSubviewMenu() else { return }
        self.refreshOpenMenusAfterHostedSubviewClose()
    }

    func refreshOpenMenusAllowingParentRebuild(deferParentRebuildDuringTracking: Bool = false) {
        self.refreshOpenMenusIfNeeded(
            allowsParentRebuild: true,
            deferParentRebuildDuringTracking: deferParentRebuildDuringTracking)
    }

    private func scheduleOpenMenuInvalidationRetry(deferParentRebuildDuringTracking: Bool) {
        self.openMenuInvalidationRetryTask?.cancel()
        self.openMenuInvalidationRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            #if DEBUG
            self.onOpenMenuInvalidationRetryForTesting?()
            #endif
            self.refreshOpenMenusAllowingParentRebuild(
                deferParentRebuildDuringTracking: deferParentRebuildDuringTracking)
            self.openMenuInvalidationRetryTask = nil
        }
    }

    func refreshOpenMenusIfNeeded(
        allowsParentRebuild: Bool = false,
        duringTracking: Bool = false,
        deferParentRebuildDuringTracking: Bool = false)
    {
        guard self.isMenuRefreshEnabled, !self.openMenus.isEmpty else { return }
        var orphanedKeys: [ObjectIdentifier] = []
        let hasOpenHostedSubviewMenu = self.hasOpenHostedSubviewMenu()
        for (key, menu) in self.openMenus {
            guard key == ObjectIdentifier(menu) else {
                orphanedKeys.append(key)
                continue
            }
            if self.isHostedSubviewMenu(menu) {
                self.scheduleOpenMenuRebuildIfStillVisible(menu, provider: self.menuProvider(for: menu))
                continue
            }
            guard allowsParentRebuild, self.menuNeedsRefresh(menu) else { continue }
            if deferParentRebuildDuringTracking {
                self.menuSession.deferParentRebuild(key)
                continue
            }
            self.menuSession.clearParentRebuildDeferral(key)
            guard !hasOpenHostedSubviewMenu else { continue }
            self.scheduleOpenMenuRebuildIfStillVisible(
                menu, provider: self.menuProvider(for: menu), duringTracking: duringTracking)
        }
        for key in orphanedKeys {
            self.removeMenuLifecycleState(key)
        }
    }
}
