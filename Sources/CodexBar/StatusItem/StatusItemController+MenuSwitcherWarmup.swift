import AppKit
import CodexBarCore

/// Pre-builds the merged switcher's sibling tab content shortly after the menu
/// opens (and after each open-menu rebuild), so switching tabs attaches fully
/// laid-out cached rows instead of rendering fresh hosting views mid-click.
/// `NSHostingView` commits SwiftUI content asynchronously; a freshly built card
/// swapped in during a switch paints a frame late, which reads as a flicker.
extension StatusItemController {
    private static let mergedSwitcherWarmupDelaySeconds: TimeInterval = 0.12

    /// Scheduled via a common-modes `Timer`, NOT Swift Concurrency: the menu is
    /// open (tracking mode) for the entire window where warm caches matter, and
    /// main-actor tasks do not run during NSMenu tracking — a `Task.sleep`-based
    /// warmup would only ever fire after the menu closed, i.e. never usefully.
    func scheduleMergedSwitcherSiblingWarmup(for menu: NSMenu) {
        guard self.isMenuRefreshEnabled else { return }
        let menuKey = ObjectIdentifier(menu)
        guard menu === self.mergedMenu, self.menuSession.menuInteractionGeneration(for: menuKey) != nil,
              self.shouldMergeIcons, menu.items.first?.view is ProviderSwitcherView else { return }
        self.mergedSwitcherWarmupTimer?.invalidate()
        let timer = Timer(
            timeInterval: Self.mergedSwitcherWarmupDelaySeconds,
            repeats: false)
        { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.mergedSwitcherWarmupTimer = nil
                guard let menu = self.openMenus[menuKey] else { return }
                self.warmMergedSwitcherSiblingContent(in: menu)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.mergedSwitcherWarmupTimer = timer
    }

    func cancelMergedSwitcherSiblingWarmup() {
        self.mergedSwitcherWarmupTimer?.invalidate()
        self.mergedSwitcherWarmupTimer = nil
    }

    func warmMergedSwitcherSiblingContent(in menu: NSMenu) {
        guard menu.items.first?.view is ProviderSwitcherView else { return }
        let enabledProviders = self.store.enabledFirstPartyProvidersForDisplay()
        let switcher = self.mergedSwitcherState(enabledProviders: enabledProviders)
        guard switcher.ids.count > 1 else { return }
        var selections: [ProviderSwitcherSelection] = switcher.ids.map { .provider($0) }
        if switcher.includesOverview {
            selections.insert(.overview, at: 0)
        }
        // Only skip speculative work. Attaching a tab still checks its live width and account display.
        let cached = self.mergedSwitcherContentCaches[ObjectIdentifier(menu)]
        let localization = self.menuLocalizationSignature()
        let overviewNow = self.overviewTrendNow()
        selections.removeAll { selection in
            if selection == switcher.selection { return true }
            guard let entry = cached?[selection] else { return false }
            let overviewTrendValid = selection != .overview ||
                entry.overviewTrendValidity.map { $0.contains(overviewNow) } ?? true
            return entry.requiredMenuContentVersion == self.menuSession.contentVersion &&
                entry.localizationSignature == localization &&
                overviewTrendValid
        }
        guard !selections.isEmpty else { return }
        // Provider tabs measure the same set of contextual actions. Overview substitutes
        // its own actions for the selected provider, so it must still measure separately.
        var descriptors: [UsageProvider: MenuDescriptor] = [:]
        for provider in enabledProviders {
            descriptors[provider] = self.makeMenuDescriptor(provider: provider, includeContextualActions: true)
        }
        let providerWidth = self.measuredMenuCardWidth(for: descriptors.map { ($0.key, $0.value.sections) })
        for selection in selections {
            let context = self.menuUpdateContext(
                selection: selection,
                enabledProviders: enabledProviders,
                descriptors: descriptors,
                width: selection == .overview || descriptors.isEmpty ? nil : providerWidth)
            self.warmMergedSwitcherContentIfMissing(in: menu, context: context)
        }
    }

    func menuUpdateContext(
        selection: ProviderSwitcherSelection?,
        enabledProviders: [UsageProvider],
        provider: UsageProvider? = nil,
        liveMenu: NSMenu? = nil,
        descriptors: [UsageProvider: MenuDescriptor] = [:],
        width: CGFloat? = nil) -> MenuUpdateContext
    {
        let selectedProvider: UsageProvider? = switch selection {
        case .overview: self.resolvedMenuProvider(enabledProviders: enabledProviders)
        case let .provider(id): id.firstPartyProvider
        case nil: provider
        }
        let currentProvider = selectedProvider ?? enabledProviders.first ?? .codex
        let contextual = selection != .overview && !Self.isUserPluginSelection(selection)
        var codex = contextual ? self.codexAccountMenuDisplay(for: currentProvider) : nil
        if contextual, let liveMenu {
            codex = self.stableCodexAccountMenuDisplay(codex, menu: liveMenu, provider: currentProvider)
        }
        let token = contextual ? self.tokenAccountMenuDisplay(for: currentProvider) : nil
        let descriptor = selection?.provider.flatMap { descriptors[$0] } ?? self.makeMenuDescriptor(
            provider: selectedProvider, includeContextualActions: contextual, selection: selection)
        return MenuUpdateContext(
            provider: selectedProvider,
            currentProvider: currentProvider,
            switcherSelection: selection ?? .provider(currentProvider.instanceID),
            menuWidth: width ?? self.menuCardWidth(
                for: enabledProviders,
                selectedProvider: selectedProvider,
                descriptor: descriptor,
                siblings: descriptors),
            codexAccountDisplay: codex,
            tokenAccountDisplay: token,
            openAIContext: self.openAIWebContext(
                currentProvider: currentProvider, showAllAccounts: token?.showAll == true || codex?.showAll == true),
            descriptor: descriptor)
    }

    private func warmMergedSwitcherContentIfMissing(in menu: NSMenu, context: MenuUpdateContext) {
        guard self.reusableMergedSwitcherContent(
            for: context.switcherSelection,
            in: menu,
            menuWidth: context.menuWidth,
            codexAccountDisplay: context.codexAccountDisplay,
            tokenAccountDisplay: context.tokenAccountDisplay) == nil
        else { return }

        let scratch = NSMenu()
        scratch.autoenablesItems = false
        self.addSwitcherScopedMenuContent(into: scratch, captureMenu: menu, context: context)
        let scratchValidity = self.menuOverviewTrendValidity.removeValue(forKey: ObjectIdentifier(scratch))
        let items = scratch.items
        scratch.removeAllItems()
        guard !items.isEmpty else { return }
        // Force SwiftUI layout now so the first attach draws in the same transaction
        // as the menu mutation instead of one frame later.
        for item in items {
            item.view?.layoutSubtreeIfNeeded()
        }
        self.cacheMergedSwitcherContent(
            items,
            in: menu,
            selection: context.switcherSelection,
            context: MergedSwitcherContentCacheContext(
                menuWidth: context.menuWidth,
                codexAccountDisplay: context.codexAccountDisplay,
                tokenAccountDisplay: context.tokenAccountDisplay,
                contentVersion: self.menuSession.contentVersion,
                overviewTrendValidity: scratchValidity))
    }
}
