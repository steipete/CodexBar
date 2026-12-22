import AppKit

extension StatusItemController {
    /// Collects the card hosting views of items the current populate pass is about to discard
    /// so `makeMenuCardItem` can reuse them for cards with the same identifier (or, failing
    /// that, any other card row) instead of building fresh container views.
    ///
    /// Safety: live menu items can alias one merged-switcher cache entry — the one for the
    /// selection currently displayed, re-cached at the end of every populate. Consuming that
    /// entry up front (`displacedSelection`) guarantees no cache entry can still reference a
    /// harvested view; entries for other selections only hold items already detached from the
    /// menu. Harvested views are detached from their outgoing items; whatever the pass does
    /// not consume is released by `clearMenuCardViewRecyclePool`.
    func harvestRecyclableMenuCardViews(
        in menu: NSMenu,
        fromIndex: Int,
        displacedSelection: ProviderSwitcherSelection?,
        preserveHighlightedItem: Bool = false)
    {
        self.menuCardViewRecyclePool.removeAll(keepingCapacity: true)
        let menuKey = ObjectIdentifier(menu)
        if let displacedSelection {
            self.mergedSwitcherContentCaches[menuKey]?.removeValue(forKey: displacedSelection)
        }
        guard self.menuCardRenderingEnabledForController else { return }
        let items = menu.items
        guard items.indices.contains(fromIndex) else { return }
        for item in items[fromIndex...] {
            guard let id = item.representedObject as? String else { continue }
            guard let view = item.view as? MenuRowContainerView else { continue }
            guard self.menuCardViewRecyclePool[id] == nil else { continue }
            // Unhighlight before detaching: the highlight tracker unwinds through the
            // outgoing item's `view`, which is about to become nil, so a recycled view
            // would otherwise re-attach visibly highlighted with no path to clear it.
            if !preserveHighlightedItem, self.highlightedMenuItems[menuKey] === item {
                self.highlightedMenuItems.removeValue(forKey: menuKey)
            }
            view.setHighlighted(false)
            item.view = nil
            self.menuCardViewRecyclePool[id] = view
        }
    }

    func takeRecyclableMenuCardView(for id: String) -> MenuRowContainerView? {
        let view = self.menuCardViewRecyclePool.removeValue(forKey: id) ?? self.menuCardViewRecyclePool.popFirst()?
            .value
        return view as? MenuRowContainerView
    }

    func clearMenuCardViewRecyclePool() {
        self.menuCardViewRecyclePool.removeAll(keepingCapacity: true)
    }
}
