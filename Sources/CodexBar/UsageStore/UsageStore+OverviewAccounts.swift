import CodexBarCore
import Foundation

struct MergedOverviewRow {
    let provider: ProviderInstanceID
    let accountID: String?
    let model: UsageMenuCardView.Model?
    let weeklyResetAt: Date?

    var id: String {
        self.provider.rawValue + (self.accountID.map { "/account/" + $0 } ?? "")
    }

    static func providerID(from rowID: String) -> ProviderInstanceID? {
        ProviderInstanceID(rawValue: rowID.components(separatedBy: "/account/")[0])
    }
}

extension UsageStore {
    func tokenAccountMenuCardModel(
        for provider: UsageProvider,
        accountSnapshot: TokenAccountUsageSnapshot) -> UsageMenuCardView.Model?
    {
        let label = accountSnapshot.account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return self.menuCardModel(
            for: provider,
            context: .account(.init(
                snapshot: accountSnapshot.snapshot,
                error: accountSnapshot.error,
                info: AccountInfo(email: label.isEmpty ? nil : label, plan: nil),
                historySelection: self.planUtilizationHistorySelection(
                    for: provider,
                    account: accountSnapshot.account),
                tokenAccountID: accountSnapshot.account.id)))
    }

    /// Expand the visible providers; account rows do not consume provider slots.
    func mergedOverviewRows(
        for providers: [ProviderInstanceID],
        claudeSwapInspectedAccountID: ProviderAccountIdentity? = nil,
        now: Date = .now) -> [MergedOverviewRow]
    {
        let sortByWeeklyReset = self.settings.providersSortedByWeeklyReset
        let rows = providers.flatMap { instanceID -> [MergedOverviewRow] in
            guard let provider = instanceID.activeFirstPartyProvider else {
                guard UserProviderPluginRegistry.plugin(for: instanceID) != nil else { return [] }
                return [MergedOverviewRow(
                    provider: instanceID,
                    accountID: nil,
                    model: nil,
                    weeklyResetAt: WeeklyResetOrder.nextReset(in: self.snapshot(for: instanceID), now: now))]
            }
            let accounts = self.mergedOverviewAccountRows(
                for: provider, inspectedAccountID: claudeSwapInspectedAccountID, now: now)
            if !accounts.isEmpty { return accounts }
            let model = self.menuCardModel(for: provider)
            guard !model.isOverviewErrorOnly else { return [] }
            return [MergedOverviewRow(
                provider: instanceID,
                accountID: nil,
                model: model,
                weeklyResetAt: sortByWeeklyReset
                    ? WeeklyResetOrder.nextReset(in: self.presentationSnapshot(for: provider), now: now)
                    : nil)]
        }
        return sortByWeeklyReset ? WeeklyResetOrder.sorted(rows, nextReset: \.weeklyResetAt) : rows
    }

    private func mergedOverviewAccountRows(
        for provider: UsageProvider,
        inspectedAccountID: ProviderAccountIdentity?,
        now: Date) -> [MergedOverviewRow]
    {
        func row(id: String?, model: UsageMenuCardView.Model?, snapshot: UsageSnapshot?) -> MergedOverviewRow {
            MergedOverviewRow(
                provider: provider.instanceID,
                accountID: id,
                model: model,
                weeklyResetAt: WeeklyResetOrder.nextReset(in: snapshot, now: now))
        }

        let allAccounts = self.settings.mergedOverviewAllAccounts
        if let display = self.claudeSwapMenuDisplay(for: provider, inspectedAccountID: inspectedAccountID) {
            let accounts = allAccounts ? display.accounts : display.displayedAccount.map { [$0] } ?? []
            let includeCosts = !allAccounts && self.settings.claudeSwapCostDeclarations.isEmpty
            var rows = accounts.map { account in
                // Provider-specific by design: claude-swap and tcr expose the same Claude account projection.
                let model = self.menuCardModel(for: .claude, context: ClaudeSwapAccountMenuDisplay.cardContext(
                    for: account,
                    planLabel: nil,
                    adapterError: self.claudeSwapLastError,
                    switchError: self.claudeSwapTransientState.lastErrorAccountID == account.id
                        ? self.claudeSwapTransientState.lastError : nil,
                    historySelection: self.claudeSwapPlanUtilizationHistorySelection(for: account),
                    includesStoredTokenCosts: includeCosts))
                let id = allAccounts ? account.id.source + ":" + account.id.opaqueID : nil
                return row(id: id, model: model, snapshot: account.snapshot)
            }
            if allAccounts || accounts.isEmpty,
               let current = self.claudeCurrentLoginCard(for: display, includesStoredTokenCosts: includeCosts)
            {
                rows.insert(row(id: nil, model: current, snapshot: self.presentationSnapshot(for: provider)), at: 0)
            }
            return rows
        }
        guard allAccounts else { return [] }
        // Provider-specific by design: managed Codex accounts use the cached visible-account inventory.
        if provider == .codex,
           let projection = self.settings.codexVisibleAccountProjectionForMenuDisplay,
           projection.visibleAccounts.count > 1
        {
            let labels = CodexAccountSwitcherLabeling.labels(
                for: projection.visibleAccounts, hidePersonalInfo: self.settings.hidePersonalInfo)
            return projection.visibleAccounts.map { account in
                let record = self.codexAccountSnapshots.first {
                    $0.id == account.id && Self.codexPriorSnapshotAccountMatches($0.account, account: account)
                }
                var model = self.codexAccountMenuCardModel(for: account, accountSnapshot: record)
                if let label = labels[account.id] { model?.email = label }
                return row(id: account.id, model: model, snapshot: record?.snapshot)
            }
        }
        let accounts = self.settings.tokenAccounts(for: provider)
        guard accounts.count > 1, self.settings.effectiveSelectedTokenAccount(for: provider) != nil else { return [] }
        let cached = self.validTokenAccountSnapshots(provider: provider, accounts: accounts)
        return accounts.map { account in
            let record = cached.first { $0.id == account.id } ?? TokenAccountUsageSnapshot(
                account: account, snapshot: nil, error: nil, sourceLabel: nil, cacheKey: "")
            let model = self.tokenAccountMenuCardModel(for: provider, accountSnapshot: record)
            return row(id: account.id.uuidString, model: model, snapshot: record.snapshot)
        }
    }
}
