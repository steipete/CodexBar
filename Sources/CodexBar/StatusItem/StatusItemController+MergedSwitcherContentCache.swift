import AppKit

struct CachedMergedSwitcherMenuContent {
    let requiredMenuContentVersion: Int
    let menuWidth: CGFloat
    let codexAccountDisplay: CodexAccountMenuDisplay?
    let tokenAccountDisplay: TokenAccountMenuDisplay?
    let localizationSignature: String
    var overviewTrendValidity: OverviewTokenTrend.ValidityWindow?
    let items: [NSMenuItem]

    func matches(
        requiredMenuContentVersion: Int,
        menuWidth: CGFloat,
        codexAccountDisplay: CodexAccountMenuDisplay?,
        tokenAccountDisplay: TokenAccountMenuDisplay?,
        localizationSignature: String)
        -> Bool
    {
        self.requiredMenuContentVersion >= requiredMenuContentVersion &&
            abs(self.menuWidth - menuWidth) <= 0.5 &&
            self.codexAccountDisplay == codexAccountDisplay &&
            self.tokenAccountDisplay == tokenAccountDisplay &&
            self.localizationSignature == localizationSignature
    }
}

struct MergedSwitcherContentCacheContext {
    let menuWidth: CGFloat
    let codexAccountDisplay: CodexAccountMenuDisplay?
    let tokenAccountDisplay: TokenAccountMenuDisplay?
    let contentVersion: Int?
    let overviewTrendValidity: OverviewTokenTrend.ValidityWindow?

    init(
        menuWidth: CGFloat,
        codexAccountDisplay: CodexAccountMenuDisplay?,
        tokenAccountDisplay: TokenAccountMenuDisplay?,
        contentVersion: Int?,
        overviewTrendValidity: OverviewTokenTrend.ValidityWindow? = nil)
    {
        self.menuWidth = menuWidth
        self.codexAccountDisplay = codexAccountDisplay
        self.tokenAccountDisplay = tokenAccountDisplay
        self.contentVersion = contentVersion
        self.overviewTrendValidity = overviewTrendValidity
    }
}

extension StatusItemController {
    func preservingMergedSwitcherContentCachesDuringInvalidation(_ body: () -> Void) {
        let previous = self.preservesMergedSwitcherContentCachesDuringInvalidation
        self.preservesMergedSwitcherContentCachesDuringInvalidation = true
        defer { self.preservesMergedSwitcherContentCachesDuringInvalidation = previous }
        body()
    }

    func clearMergedSwitcherContentCaches() {
        self.mergedSwitcherContentCaches.removeAll(keepingCapacity: true)
    }

    func clearMergedSwitcherContentCache(for menu: NSMenu) {
        self.mergedSwitcherContentCaches.removeValue(forKey: ObjectIdentifier(menu))
    }

    func cacheVisibleMergedSwitcherContent(
        in menu: NSMenu,
        selection: ProviderSwitcherSelection,
        contentStartIndex: Int,
        menuWidth: CGFloat,
        contentVersion: Int? = nil)
    {
        guard self.shouldMergeIcons else { return }
        guard menu.items.first?.view is ProviderSwitcherView else { return }
        guard contentStartIndex < menu.items.count else { return }
        let items = Array(menu.items[contentStartIndex...])
        self.cacheMergedSwitcherContent(
            items,
            in: menu,
            selection: selection,
            context: MergedSwitcherContentCacheContext(
                menuWidth: menuWidth,
                codexAccountDisplay: self.lastCodexAccountMenuDisplay,
                tokenAccountDisplay: self.lastTokenAccountMenuDisplay,
                contentVersion: contentVersion,
                overviewTrendValidity: selection == .overview
                    ? self.menuOverviewTrendValidity[ObjectIdentifier(menu)] : nil))
    }

    func cacheMergedSwitcherContent(
        _ items: [NSMenuItem],
        in menu: NSMenu,
        selection: ProviderSwitcherSelection,
        context: MergedSwitcherContentCacheContext)
    {
        guard !items.isEmpty else { return }

        let overviewTrendValidity = selection == .overview ? context.overviewTrendValidity : nil
        let entry = CachedMergedSwitcherMenuContent(
            requiredMenuContentVersion: context.contentVersion ??
                self.menuSession.renderedVersion(for: ObjectIdentifier(menu)) ??
                self.menuSession.latestRequiredRebuildVersion,
            menuWidth: context.menuWidth,
            codexAccountDisplay: context.codexAccountDisplay,
            tokenAccountDisplay: context.tokenAccountDisplay,
            localizationSignature: self.lastMenuLocalizationSignature,
            overviewTrendValidity: overviewTrendValidity,
            items: items)
        self.mergedSwitcherContentCaches[ObjectIdentifier(menu), default: [:]][selection] = entry
    }

    /// Returns a reusable cached entry, evicting stale entries without attaching them.
    func reusableMergedSwitcherEntry(
        for selection: ProviderSwitcherSelection,
        in menu: NSMenu,
        menuWidth: CGFloat,
        codexAccountDisplay: CodexAccountMenuDisplay?,
        tokenAccountDisplay: TokenAccountMenuDisplay?)
        -> CachedMergedSwitcherMenuContent?
    {
        let key = ObjectIdentifier(menu)
        guard let entry = self.mergedSwitcherContentCaches[key]?[selection] else { return nil }
        let overviewTrendValid = selection != .overview ||
            entry.overviewTrendValidity.map { $0.contains(self.overviewTrendNow()) } ?? true
        guard entry.matches(
            requiredMenuContentVersion: self.menuSession.latestRequiredRebuildVersion,
            menuWidth: menuWidth,
            codexAccountDisplay: codexAccountDisplay,
            tokenAccountDisplay: tokenAccountDisplay,
            localizationSignature: self.menuLocalizationSignature()),
            overviewTrendValid
        else {
            self.mergedSwitcherContentCaches[key]?.removeValue(forKey: selection)
            return nil
        }
        return entry
    }

    /// Returns a reusable cached content block, evicting stale entries without attaching them.
    func reusableMergedSwitcherContent(
        for selection: ProviderSwitcherSelection,
        in menu: NSMenu,
        menuWidth: CGFloat,
        codexAccountDisplay: CodexAccountMenuDisplay?,
        tokenAccountDisplay: TokenAccountMenuDisplay?)
        -> [NSMenuItem]?
    {
        self.reusableMergedSwitcherEntry(
            for: selection,
            in: menu,
            menuWidth: menuWidth,
            codexAccountDisplay: codexAccountDisplay,
            tokenAccountDisplay: tokenAccountDisplay)?.items
    }

    func addCachedMergedSwitcherContent(
        for selection: ProviderSwitcherSelection,
        to menu: NSMenu,
        menuWidth: CGFloat,
        codexAccountDisplay: CodexAccountMenuDisplay?,
        tokenAccountDisplay: TokenAccountMenuDisplay?)
        -> Bool
    {
        guard let entry = self.reusableMergedSwitcherEntry(
            for: selection,
            in: menu,
            menuWidth: menuWidth,
            codexAccountDisplay: codexAccountDisplay,
            tokenAccountDisplay: tokenAccountDisplay)
        else { return false }

        self.lastCodexAccountMenuDisplay = codexAccountDisplay
        self.lastTokenAccountMenuDisplay = tokenAccountDisplay
        if selection == .overview {
            if let validity = entry.overviewTrendValidity {
                self.menuOverviewTrendValidity[ObjectIdentifier(menu)] = validity
            } else {
                self.menuOverviewTrendValidity.removeValue(forKey: ObjectIdentifier(menu))
            }
        }
        for item in entry.items {
            menu.addItem(item)
        }
        // Detached Refresh items cannot observe a completed manual refresh. Recompute only
        // after AppKit has restored their menu so provider-scoped busy state is available.
        self.updatePersistentRefreshItemsEnabled()
        return true
    }
}
