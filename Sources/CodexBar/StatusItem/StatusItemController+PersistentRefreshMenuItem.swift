import AppKit

extension StatusItemController {
    func isPersistentRefreshItem(_ item: NSMenuItem) -> Bool {
        item.representedObject as? String == Self.persistentRefreshMenuItemID
    }

    func makePersistentRefreshItem(title: String, menu: NSMenu, width: CGFloat) -> NSMenuItem {
        let metrics = PersistentRefreshRowMetrics.defaults
        let view = PersistentRefreshMenuView(
            title: title,
            systemImageName: nil,
            shortcutText: PersistentRefreshMenuView.shortcutText,
            onClick: { [weak self, weak menu] in
                guard let self, let menu else { return }
                if let menu = menu as? StatusItemMenu {
                    menu.requestPersistentRefreshAction()
                } else {
                    self.performPersistentRefreshAction(in: ObjectIdentifier(menu))
                }
            })
        let enabled = !self.isRefreshActionInFlight(for: menu)
        view.setEnabled(enabled)
        view.applySize(width: width, height: metrics.rowHeight)

        let item = NSMenuItem()
        item.title = title
        item.representedObject = Self.persistentRefreshMenuItemID
        item.view = view
        item.isEnabled = enabled
        item.keyEquivalentModifierMask = []
        // No toolTip: the row already reads "Refresh" with its shortcut badge, and
        // during tab switches the churn under a stationary cursor makes AppKit pop
        // the tooltip instantly — a stray floating "Refresh" box beside the menu.
        return item
    }
}
