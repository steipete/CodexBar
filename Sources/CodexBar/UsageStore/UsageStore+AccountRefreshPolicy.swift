import CodexBarCore

extension UsageStore {
    static let tokenAccountMenuSnapshotLimit = 6

    func refreshProviderIncludingOverviewAccounts(
        _ provider: UsageProvider,
        coalesceIfRefreshing: Bool,
        includeOverviewAccounts: Bool) async
    {
        // Provider-specific by design: Codex Overview expands beyond the account-tab layout and batch cap.
        if includeOverviewAccounts, provider == .codex, self.settings.mergedOverviewAllAccounts,
           !self.shouldUseAmbientCodexPATForUsage()
        {
            let accounts = self.freshCodexVisibleAccountProjectionForAccountRefresh().visibleAccounts
            if accounts.count > 1 {
                let requestedIDs = Set(accounts.map(\.id))
                // Keep the whole batch scope after the UI has cleared its completed account IDs.
                let coalescedBatch = coalesceIfRefreshing ? self.codexAccountRefreshBatch : nil
                var canReuseBatch = true
                while !self.codexSettingsRefreshingAccountIDs.isEmpty ||
                    (coalesceIfRefreshing && self.providerRefreshCoordinator
                        .coalescingState(for: provider.instanceID) != nil)
                {
                    guard !Task.isCancelled else { return }
                    if let running = self.providerRefreshCoordinator.coalescingState(for: provider.instanceID) {
                        if await self.providerRefreshCoordinator.wait(for: provider.instanceID, state: running)
                            == .retryRequired
                        {
                            canReuseBatch = false
                        }
                    } else {
                        // The batch owner still needs to clear its IDs or start the next batch.
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
                guard !Task.isCancelled else { return }
                if canReuseBatch, let coalescedBatch, coalescedBatch.completed,
                   requestedIDs.isSubset(of: coalescedBatch.accountIDs)
                {
                    return
                }
                await self.refreshCodexAccounts(requestedIDs)
                return
            }
        }
        await self.refreshProvider(provider, coalesceIfRefreshing: coalesceIfRefreshing)
    }

    func freshCodexVisibleAccountsForSnapshotHydration() -> [CodexVisibleAccount] {
        self.freshCodexVisibleAccountProjectionForAccountRefresh().visibleAccounts
    }

    func tokenAccounts(for provider: UsageProvider) -> [ProviderTokenAccount] {
        guard let support = TokenAccountSupportCatalog.support(for: provider) else { return [] }
        let source = self.settings.providerConfig(for: provider)?.cookieSource
        return self.settings.tokenAccounts(for: provider).filter { !support.isPassive($0, cookieSource: source) }
    }

    func shouldFetchAllTokenAccounts(provider: UsageProvider, accounts: [ProviderTokenAccount]) -> Bool {
        guard TokenAccountSupportCatalog.support(for: provider) != nil else { return false }
        guard self.settings.effectiveSelectedTokenAccount(for: provider) != nil else { return false }
        if provider == .claude, accounts.count > 1, ClaudeSessionBar.isEnabled { return true }
        return self.settings.accountWidgetsEnabled && !accounts.isEmpty
            || self.settings.multiAccountMenuLayout == .stacked && accounts.count > 1
    }

    func shouldFetchAllCodexVisibleAccounts() -> Bool {
        // PAT is not a per-visible-account credential. Fan-out would fetch the same token for
        // every row and then reject its whoami identity against other accounts.
        guard !self.shouldUseAmbientCodexPATForUsage() else { return false }
        let projection = self.freshCodexVisibleAccountProjectionForAccountRefresh()
        let needsRows = self.settings.multiAccountMenuLayout == .stacked || self.settings.accountWidgetsEnabled
        if needsRows, projection.visibleAccounts.count > 1 { return true }
        return !self.pinnedCodexAccountIDs(in: projection.visibleAccounts).isEmpty
    }

    func pinnedCodexAccountIDs(in accounts: [CodexVisibleAccount]) -> Set<String> {
        let pins = self.settings.activeCodexMenuBarPins
        guard !pins.isEmpty else { return [] }
        let unique = CodexMenuBarPin.uniqueAccounts(accounts)
        return Set(pins.compactMap { unique[$0.owner]?.id })
    }
}
