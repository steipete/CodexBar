import AppKit
import CodexBarCore

enum ClaudeSwapMenuPrecedence {
    static func prefersClaudeSwap(
        provider: UsageProvider,
        accountCount: Int,
        showSingleAccount: Bool) -> Bool
    {
        // Provider-specific by design: claude-swap subprocess discovery owns Claude account presentation.
        provider == .claude && ClaudeSwapAccountProjection.shouldPresentAccounts(
            accountCount: accountCount,
            showSingleAccount: showSingleAccount)
    }
}

extension StatusItemController {
    /// Activates a saved token account and refreshes it. Shared by the segmented switcher chips
    /// and the account cards in the compact/stacked layouts.
    @discardableResult
    func activateTokenAccount(
        _ account: ProviderTokenAccount,
        provider: UsageProvider,
        menu: NSMenu?) -> Task<Void, Never>?
    {
        guard let index = self.settings.tokenAccounts(for: provider).firstIndex(where: { $0.id == account.id })
        else { return nil }
        if let menu {
            self.advanceMenuInteraction(for: menu)
        }
        self.settings.setActiveTokenAccountIndex(index, for: provider)
        self.store.activateCachedTokenAccountSnapshot(provider: provider, accountID: account.id)
        self.applyIcon(phase: nil)
        if let menu {
            self.deferSwitcherMenuRebuildIfStillVisible(menu, provider: provider)
        }
        return Task { @MainActor [weak self, weak menu] in
            guard let self else { return }
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await self.store.refreshProvider(provider)
            }
            guard let menu else { return }
            self.deferSwitcherMenuRebuildIfStillVisible(menu, provider: provider)
        }
    }

    private static let defaultCodexAccountMenuProjectionRevalidationEnabled = !SettingsStore.isRunningTests

    #if DEBUG
    private static var codexAccountMenuProjectionRevalidationEnabledForTesting =
        defaultCodexAccountMenuProjectionRevalidationEnabled

    static func setCodexAccountMenuProjectionRevalidationEnabledForTesting(_ enabled: Bool) {
        self.codexAccountMenuProjectionRevalidationEnabledForTesting = enabled
    }

    static func resetCodexAccountMenuProjectionRevalidationEnabledForTesting() {
        self.codexAccountMenuProjectionRevalidationEnabledForTesting =
            self.defaultCodexAccountMenuProjectionRevalidationEnabled
    }
    #endif

    private static var codexAccountMenuProjectionRevalidationEnabled: Bool {
        #if DEBUG
        self.codexAccountMenuProjectionRevalidationEnabledForTesting
        #else
        self.defaultCodexAccountMenuProjectionRevalidationEnabled
        #endif
    }

    func tokenAccountMenuDisplay(for provider: UsageProvider) -> TokenAccountMenuDisplay? {
        guard TokenAccountSupportCatalog.support(for: provider) != nil else { return nil }
        // Retained Cursor manual accounts are dormant while Automatic browser discovery owns the live snapshot.
        guard self.settings.effectiveSelectedTokenAccount(for: provider) != nil else { return nil }
        // Eligible claude-swap rows are the selected Claude account source, so do not mix them
        // with token-account cards or the segmented token-account switcher.
        if ClaudeSwapMenuPrecedence.prefersClaudeSwap(
            provider: provider,
            accountCount: self.store.claudeSwapAccountSnapshots.count,
            showSingleAccount: self.settings.claudeSwapShowSingleAccount)
        {
            return nil
        }
        let accounts = self.settings.tokenAccounts(for: provider)
        guard accounts.count > 1 else { return nil }
        let activeIndex = self.settings.tokenAccountsData(for: provider)?.clampedActiveIndex() ?? 0
        let showAll = self.settings.multiAccountMenuLayout != .segmented
        self.resetAccountOverviewIfAccountsChanged(for: provider, accountIDs: accounts.map(\.id.uuidString))
        let overviewSelected = self.isAccountOverviewSelected(for: provider)
        let displayAccounts = showAll
            ? self.store.limitedTokenAccounts(accounts, selected: self.settings.selectedTokenAccount(for: provider))
            : accounts
        let snapshots = showAll || overviewSelected
            ? self.tokenAccountSnapshots(for: provider, matching: displayAccounts)
            : []
        return TokenAccountMenuDisplay(
            provider: provider,
            accounts: displayAccounts,
            snapshots: snapshots,
            activeIndex: activeIndex,
            layout: self.settings.multiAccountMenuLayout,
            overviewSelected: overviewSelected)
    }

    private func tokenAccountSnapshots(
        for provider: UsageProvider,
        matching accounts: [ProviderTokenAccount]) -> [TokenAccountUsageSnapshot]
    {
        var snapshotsByID: [UUID: TokenAccountUsageSnapshot] = [:]
        for snapshot in self.store.validTokenAccountSnapshots(provider: provider, accounts: accounts) {
            snapshotsByID[snapshot.account.id] = snapshot
        }
        return accounts.compactMap { snapshotsByID[$0.id] }
    }

    func codexAccountMenuDisplay(for provider: UsageProvider) -> CodexAccountMenuDisplay? {
        // Provider-specific by design: managed Codex profiles use reconciled visible-account projection state.
        guard provider == .codex else { return nil }
        guard let projection = self.settings.codexVisibleAccountProjectionForMenuDisplay else { return nil }
        guard projection.visibleAccounts.count > 1 else { return nil }
        let showAll = self.settings.multiAccountMenuLayout != .segmented
        let accounts = showAll
            ? self.store.limitedCodexVisibleAccounts(
                projection.visibleAccounts,
                snapshots: self.store.codexAccountSnapshots,
                activeVisibleAccountID: projection.activeVisibleAccountID)
            : projection.visibleAccounts
        self.resetAccountOverviewIfAccountsChanged(for: .codex, accountIDs: projection.visibleAccounts.map(\.id))
        let overviewSelected = self.isAccountOverviewSelected(for: .codex)
        let snapshots = showAll || overviewSelected ? self.codexAccountSnapshots(matching: accounts) : []
        return CodexAccountMenuDisplay(
            accounts: accounts,
            snapshots: snapshots,
            activeVisibleAccountID: projection.activeVisibleAccountID,
            layout: self.settings.multiAccountMenuLayout,
            overviewSelected: overviewSelected)
    }

    /// Overall is remembered per provider until its account list changes (added, removed or reordered).
    func resetAccountOverviewIfAccountsChanged(for provider: UsageProvider, accountIDs: [String]) {
        guard self.store.accountOverviewProviders.contains(provider) else { return }
        guard let known = self.store.accountOverviewAccountIDs[provider] else {
            self.store.accountOverviewAccountIDs[provider] = accountIDs
            return
        }
        guard known != accountIDs else { return }
        self.store.accountOverviewProviders.remove(provider)
        self.store.accountOverviewAccountIDs[provider] = nil
    }

    /// The segmented switcher's Overall tab; other layouts already list every account.
    func isAccountOverviewSelected(for provider: UsageProvider) -> Bool {
        self.settings.multiAccountMenuLayout == .segmented && self.store.accountOverviewProviders.contains(provider)
    }

    /// Shared by the Overall chip and the account chips of every segmented switcher.
    func setAccountOverviewSelected(_ selected: Bool, for provider: UsageProvider, menu: NSMenu?) {
        guard self.store.accountOverviewProviders.contains(provider) != selected else { return }
        self.advanceMenuInteraction(for: menu)
        if selected {
            self.store.accountOverviewProviders.insert(provider)
            // Fetch the accounts the segmented layout skipped so the summary rows fill in.
            Task { @MainActor [weak self, weak menu] in
                guard let self else { return }
                await ProviderInteractionContext.$current.withValue(.userInitiated) {
                    await self.store.refreshProvider(provider)
                }
                guard let menu else { return }
                self.deferSwitcherMenuRebuildIfStillVisible(menu, provider: provider)
            }
        } else {
            self.store.accountOverviewProviders.remove(provider)
            self.store.accountOverviewAccountIDs[provider] = nil
        }
        self.invalidateMenus(refreshOpenMenus: true)
    }

    func scheduleCodexAccountMenuProjectionRevalidationIfNeeded(for providers: [UsageProvider]) {
        guard Self.codexAccountMenuProjectionRevalidationEnabled else { return }
        guard providers.contains(.codex) else { return }
        guard self.settings.codexAccountMenuProjectionNeedsRevalidation else { return }
        guard self.codexAccountMenuProjectionRevalidationTask == nil else { return }

        self.codexAccountMenuProjectionRevalidationTask = Task { @MainActor [weak self] in
            guard let settings = self?.settings else { return }
            let result = await settings.revalidateCodexAccountMenuProjection()
            guard let self else { return }
            guard !Task.isCancelled else {
                self.codexAccountMenuProjectionRevalidationTask = nil
                return
            }
            self.codexAccountMenuProjectionRevalidationTask = nil

            switch result {
            case .updated:
                self.invalidateMenus(refreshOpenMenus: false)
            case .discarded, .skipped, .unchanged:
                break
            }
        }
    }

    private func codexAccountSnapshots(matching accounts: [CodexVisibleAccount]) -> [CodexAccountUsageSnapshot] {
        accounts.compactMap { account in
            self.store.codexAccountSnapshots.first { snapshot in
                snapshot.id == account.id &&
                    UsageStore.codexPriorSnapshotAccountMatches(snapshot.account, account: account)
            }
        }
    }

    func stableCodexAccountMenuDisplay(
        _ display: CodexAccountMenuDisplay?,
        menu: NSMenu,
        provider: UsageProvider) -> CodexAccountMenuDisplay?
    {
        guard provider == .codex else { return display }
        guard display == nil else { return display }
        guard self.openMenus[ObjectIdentifier(menu)] != nil else { return display }
        guard menu.items.contains(where: { $0.view is CodexAccountSwitcherView }) else { return display }
        guard let previous = self.lastCodexAccountMenuDisplay, previous.showSwitcher else { return display }
        return previous
    }
}
