import AppKit
import CodexBarCore
import SwiftUI

extension StatusItemController {
    struct MenuUpdateContext {
        let provider: UsageProvider?
        let currentProvider: UsageProvider
        let switcherSelection: ProviderSwitcherSelection
        let menuWidth: CGFloat
        let codexAccountDisplay: CodexAccountMenuDisplay?
        let tokenAccountDisplay: TokenAccountMenuDisplay?
        let openAIContext: OpenAIWebContext
        let descriptor: MenuDescriptor
    }

    /// Smart update: rebuild everything below the provider switcher while keeping the switcher view intact.
    func updateMenuContentPreservingSwitcher(
        _ menu: NSMenu,
        context: MenuUpdateContext)
    {
        self.performMenuMutationWithoutAnimation {
            defer { self.flushHostedMenuRowRendering(in: menu) }
            let contentStartIndex = self.providerSwitcherContentStartIndex(in: menu)
            if let switcherView = menu.items.first?.view as? ProviderSwitcherView {
                switcherView.updateSelection(context.switcherSelection)
                switcherView.updateQuotaIndicators()
            }
            let outgoingSelection = self.lastMergedMenuContentSelection
            let outgoing = MergedSwitcherContentCacheContext(
                menuWidth: context.menuWidth,
                codexAccountDisplay: self.lastCodexAccountMenuDisplay,
                tokenAccountDisplay: self.lastTokenAccountMenuDisplay,
                contentVersion: nil,
                overviewTrendValidity: outgoingSelection == .overview
                    ? self.menuOverviewTrendValidity[ObjectIdentifier(menu)] : nil)
            self.lastCodexAccountMenuDisplay = context.codexAccountDisplay
            self.lastTokenAccountMenuDisplay = context.tokenAccountDisplay
            self.rememberMergedSwitcherState(
                context.switcherSelection,
                includesOverview: self.lastSwitcherIncludesOverview)
            defer {
                self.reconcileOverviewTrendValidity(for: menu)
                self.refreshMenuCardHeights(in: menu)
                self.cacheVisibleMergedSwitcherContent(
                    in: menu,
                    selection: context.switcherSelection,
                    contentStartIndex: contentStartIndex,
                    menuWidth: context.menuWidth,
                    contentVersion: self.menuSession.contentVersion)
            }

            if let outgoingSelection, outgoingSelection != context.switcherSelection,
               let cachedEntry = self.reusableMergedSwitcherEntry(
                   for: context.switcherSelection,
                   in: menu,
                   menuWidth: context.menuWidth,
                   codexAccountDisplay: context.codexAccountDisplay,
                   tokenAccountDisplay: context.tokenAccountDisplay)
            {
                MenuSwitchFlickerProbe.debugLog("cached-swap begin \(context.switcherSelection)")
                defer { MenuSwitchFlickerProbe.debugLog("cached-swap end") }
                // Park the outgoing payloads for an equally instant switch-back. Compatible
                // menu-item shells stay attached, avoiding the empty intermediate layout that
                // AppKit can visibly render when the whole content block is removed first.
                let displacedItems = self.replaceMenuContentKeepingRowsVisible(
                    menu,
                    fromIndex: contentStartIndex,
                    with: cachedEntry.items)
                if context.switcherSelection == .overview, let validity = cachedEntry.overviewTrendValidity {
                    self.menuOverviewTrendValidity[ObjectIdentifier(menu)] = validity
                } else {
                    self.menuOverviewTrendValidity.removeValue(forKey: ObjectIdentifier(menu))
                }
                // Cached items may have changed refresh state while detached from a menu.
                self.updatePersistentRefreshItemsEnabled()
                self.cacheMergedSwitcherContent(
                    displacedItems, in: menu, selection: outgoingSelection, context: outgoing)
                return
            }

            // Rebuild path (data tick, or switch whose incoming tab must be built): recycle
            // the outgoing hosting views and reconcile in place when the row skeleton is
            // unchanged, so an open tracked menu sees content mutations instead of item
            // churn. The fresh content is built into a detached scratch menu while its
            // interaction closures capture the live menu they will serve.
            MenuSwitchFlickerProbe.debugLog("reconcile-path \(context.switcherSelection)")
            let shapes = self.menuContentShapes(in: menu, fromIndex: contentStartIndex)
            self.harvestRecyclableMenuCardViews(
                in: menu,
                fromIndex: contentStartIndex,
                displacedSelection: outgoingSelection,
                preserveHighlightedItem: true)
            defer { self.clearMenuCardViewRecyclePool() }
            let scratch = NSMenu()
            scratch.autoenablesItems = false
            self.addSwitcherScopedMenuContent(into: scratch, captureMenu: menu, context: context)
            let scratchValidity = self.menuOverviewTrendValidity.removeValue(forKey: ObjectIdentifier(scratch))
            self.reconcileMenuContent(menu, fromIndex: contentStartIndex, shapes: shapes, with: scratch)
            if let scratchValidity {
                self.menuOverviewTrendValidity[ObjectIdentifier(menu)] = scratchValidity
            } else {
                self.menuOverviewTrendValidity.removeValue(forKey: ObjectIdentifier(menu))
            }
        }
    }

    /// Adds everything below the provider switcher (account switchers, card content, and
    /// actionable sections) to `target`, which may be a detached scratch menu; interaction
    /// closures always capture `captureMenu`, the live menu the rows will serve.
    func addSwitcherScopedMenuContent(
        into target: NSMenu,
        captureMenu: NSMenu,
        context: MenuUpdateContext)
    {
        if let display = context.codexAccountDisplay, display.showSwitcher {
            self.addSwitcher(
                self.makeCodexAccountSwitcherView(display: display, menu: captureMenu, width: context.menuWidth),
                to: target)
        }
        if let display = context.tokenAccountDisplay, display.showSwitcher {
            self.addSwitcher(
                self.makeTokenAccountSwitcherView(display: display, menu: captureMenu, width: context.menuWidth),
                to: target)
        }
        let menuContext = MenuCardContext(
            currentProvider: context.currentProvider,
            selectedProvider: context.provider,
            menuWidth: context.menuWidth,
            codexAccountDisplay: context.codexAccountDisplay,
            tokenAccountDisplay: context.tokenAccountDisplay,
            openAIContext: context.openAIContext)
        self.addPrimaryMenuContent(
            to: target,
            context: menuContext,
            switcherSelection: context.switcherSelection,
            captureMenu: captureMenu)
        self.addActionableSections(
            context.descriptor.sections,
            to: target,
            width: context.menuWidth,
            provider: context.currentProvider,
            captureMenu: captureMenu)
    }
}
