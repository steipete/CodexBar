import AppKit
import SwiftUI

/// Card rows draw their own selection state. Keeping AppKit's parallel highlight hidden also
/// prevents newer menu implementations from painting a native selection behind the custom view.
final class MenuCardMenuItem: NSMenuItem {
    override var isHighlighted: Bool {
        false
    }
}

extension StatusItemController {
    func refreshMenuCardHeights(in menu: NSMenu) {
        let width = self.renderedMenuWidth(for: menu)
        lazy var provider = self.menuProvider(for: menu)?.rawValue
        for item in menu.items {
            if let view = item.view as? PersistentRefreshMenuView {
                guard abs(view.frame.width - width) > 0.5 else { continue }
                view.applySize(width: width, height: PersistentRefreshRowMetrics.defaults.rowHeight)
                continue
            }
            guard let view = item.view, let measuring = view as? any MenuCardMeasuring,
                  abs(view.frame.width - width) > 0.5 else { continue }
            let id = item.representedObject as? String ?? "menuCard"
            let scope = provider ?? id
            let height = self.cachedMenuCardHeight(for: id, scope: scope, width: width) {
                self.menuCardHeight(for: measuring, width: width)
            }
            measuring.applyMeasuredSize(width: width, height: height)
        }
    }

    func makeUsageCardItem(
        _ model: UsageMenuCardView.Model,
        context: MenuCardContext,
        id: String = "menuCard",
        scope: String? = nil,
        layoutModel: UsageMenuCardView.Model? = nil,
        planAction: (() -> Void)? = nil,
        onClick: (() -> Void)? = nil) -> NSMenuItem
    {
        self.makeMenuCardItem(
            UsageMenuCardView(model: model, layoutModel: layoutModel, width: context.menuWidth, planAction: planAction),
            id: id,
            width: context.menuWidth,
            heightCacheScope: scope ?? context.currentProvider.rawValue,
            heightCacheFingerprint: (layoutModel ?? model).heightFingerprint(section: "card"),
            containsInteractiveControls: true,
            onClick: onClick)
    }

    func makeMenuCardItem(
        _ view: some View,
        id: String,
        width: CGFloat,
        heightCacheScope: String? = nil,
        heightCacheFingerprint: String? = nil,
        submenu: NSMenu? = nil,
        submenuIndicatorAlignment: Alignment = .topTrailing,
        submenuIndicatorTopPadding: CGFloat = 8,
        containsInteractiveControls: Bool = false,
        usesGPUSelection: Bool = false,
        onClick: (() -> Void)? = nil) -> NSMenuItem
    {
        let allowsMenuHighlight = submenu != nil || onClick != nil
        let item = self.menuCardRenderingEnabledForController ? MenuCardMenuItem() : NSMenuItem()
        // Tahoe paints the default title during view swaps.
        item.title = ""
        item.isEnabled = allowsMenuHighlight
        item.representedObject = id
        item.submenu = submenu
        if submenu != nil {
            item.target = self
            item.action = #selector(self.menuCardNoOp(_:))
        }
        guard self.menuCardRenderingEnabledForController else { return item }

        // Content is erased so every row shares one outer AppKit class. Tab switches can replant
        // standard and GPU-selection payloads in place instead of detaching `item.view`.
        // Every hosted card row gets the action handler, so Overview and account layouts can open details too.
        let cardAction = ProviderCardAction(perform: { [weak self, weak item] action in
            guard let self else { return }
            item?.menu?.cancelTracking()
            let (selector, object) = self.selector(for: action)
            let sender = NSMenuItem()
            sender.representedObject = object
            NSApp.sendAction(selector, to: self, from: sender)
        })
        let payload = MenuCardRowPayload(
            content: AnyView(view
                .environment(\.providerMenuChartSettings, self.settings)
                .environment(\.providerCardAction, cardAction)),
            showsSubmenuIndicator: submenu != nil,
            submenuIndicatorAlignment: submenuIndicatorAlignment,
            submenuIndicatorTopPadding: submenuIndicatorTopPadding,
            allowsMenuHighlight: allowsMenuHighlight,
            containsInteractiveControls: containsInteractiveControls,
            usesGPUSelection: usesGPUSelection,
            onClick: onClick)
        let hosting: ErasedMenuCardHostingView
        if let recycled = self.takeRecyclableMenuCardView(for: id) {
            recycled.replant(payload, refreshMonitor: self.menuCardRefreshMonitor)
            hosting = recycled
        } else {
            hosting = MenuRowContainerView(
                payload: payload,
                refreshMonitor: self.menuCardRefreshMonitor)
        }
        let height = self.cachedMenuCardHeight(
            for: id,
            scope: heightCacheScope ?? id,
            width: width,
            fingerprint: heightCacheFingerprint)
        {
            self.menuCardHeight(for: hosting, width: width)
        }
        hosting.applyMeasuredSize(width: width, height: height)
        item.view = hosting
        item.isEnabled = allowsMenuHighlight || containsInteractiveControls
        return item
    }

    private func menuCardHeight(for view: any MenuCardMeasuring, width: CGFloat) -> CGFloat {
        let basePadding: CGFloat = 6
        let descenderSafety: CGFloat = 1

        return max(1, ceil(view.measuredHeight(width: width) + basePadding + descenderSafety))
    }
}
