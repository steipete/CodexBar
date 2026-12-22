import AppKit
import CodexBarCore

extension StatusItemController {
    func addClaudeSwapMenuCards(
        to menu: NSMenu,
        captureMenu: NSMenu,
        context: MenuCardContext)
    {
        defer {
            self.addAccountAgnosticCostMenuSection(to: menu, context: context) { self.addClaudeCostBuckets(to: $0) }
        }
        guard let display = self.store.claudeSwapMenuDisplay(
            for: .claude, inspectedAccountID: self.claudeSwapInspectedAccountID)
        else { return }
        let accounts = display.accounts
        if display.showsSwitcher {
            let headingTitle = display.readsFromTcr ? L("Claude accounts in tcr") : L("Switch Claude Code account")
            let switcherHeading = NSMenuItem(title: headingTitle, action: nil, keyEquivalent: "")
            switcherHeading.isEnabled = false
            menu.addItem(switcherHeading)
            let item = NSMenuItem()
            item.view = ClaudeSwapAccountSwitcherView(
                display: display,
                hidePersonalInfo: self.settings.hidePersonalInfo,
                width: context.menuWidth,
                onSelect: { [weak self, weak captureMenu] id in
                    self?.handleClaudeSwapAccountSelection(id, menu: captureMenu)
                })
            item.isEnabled = false
            menu.addItem(item)
            menu.addItem(.separator())
            if !display.readsFromTcr, !accounts.contains(where: \.isActive) {
                let notice = NSMenuItem(title: L("No active account"), action: nil, keyEquivalent: "")
                notice.isEnabled = false
                menu.addItem(notice)
            }
            if let account = display.displayedAccount, !account.isActive {
                let label = ClaudeSwapAccountMenuDisplay.label(
                    for: account, hidePersonalInfo: self.settings.hidePersonalInfo)
                let heading = NSMenuItem(
                    title: String(format: L("Details for %@"), label),
                    action: nil,
                    keyEquivalent: "")
                heading.isEnabled = false
                menu.addItem(heading)
            }
            if let account = display.displayedAccount {
                self.addStackedClaudeSwapMenuCards(
                    accounts: [account],
                    to: menu,
                    captureMenu: captureMenu,
                    context: context)
                return
            }
        }
        if let model = self.store.claudeCurrentLoginCard(for: display) {
            menu.addItem(self.makeMenuCardItem(
                UsageMenuCardView(model: model, width: context.menuWidth),
                id: "menuCard-current",
                width: context.menuWidth,
                heightCacheFingerprint: model.heightFingerprint(section: "card"),
                containsInteractiveControls: true))
            menu.addItem(.separator())
        }
        if display.showsSwitcher {
            if self.addStorageMenuCardSection(to: menu, provider: .claude, width: context.menuWidth) {
                menu.addItem(.separator())
            }
            return
        }
        let plan = self.compactAccountPlan(for: .claude, accounts: accounts)
        guard plan.usesCompactLayout else {
            self.addStackedClaudeSwapMenuCards(accounts: accounts, to: menu, captureMenu: captureMenu, context: context)
            return
        }
        self.addCompactAccountMenuRows(
            CompactAccountMenuRendering(
                plan: plan,
                accounts: accounts,
                idPrefix: "claudeSwap",
                cardModel: { [weak self] account in
                    self?.claudeSwapCardModel(for: account)
                },
                planAction: { [weak self] account in
                    self?.claudeSwapAccountSwitchAction(account, menu: captureMenu)
                },
                privacyOrdinal: ClaudeSwapAccountMenuDisplay.privacyOrdinal),
            to: menu,
            captureMenu: captureMenu,
            context: context)
    }

    private func addClaudeCostBuckets(to menu: NSMenu) {
        guard self.settings.isCostUsageEffectivelyEnabled(for: .claude),
              let snapshot = self.store.tokenSnapshot(for: .claude),
              !self.settings.claudeSwapCostDeclarations.isEmpty else { return }
        var buckets = [(ClaudeCostDeclaration.shared, L("Shared")), (ClaudeCostDeclaration.unassigned, L("Unassigned"))]
        for (index, declaration) in self.settings.claudeSwapCostDeclarations.enumerated() {
            let label = ClaudeSwapAccountMenuDisplay.costAccountLabel(
                for: declaration.accountKey,
                ordinal: index + 1,
                accounts: self.store.claudeSwapAccountSnapshots,
                hidePersonalInfo: self.settings.hidePersonalInfo)
            buckets.append((declaration.accountKey, label))
        }
        for (key, label) in buckets {
            guard let cost = snapshot.claudeAccountCost(
                for: key, calendar: self.settings.costUsageBucketCalendar) else { continue }
            let amount = cost.last30DaysCostUSD.map {
                "≈ " + UsageFormatter.convertedCostString(
                    $0, preferredCurrency: self.settings.preferredCurrencyCode, providerCurrency: cost.currencyCode)
            } ?? L("Unavailable")
            let period = cost.historyLabel.map { L($0) } ?? CostHistoryChartMenuView.windowLabel(days: cost.historyDays)
            let item = NSMenuItem(title: "\(label): \(amount) · \(period)", action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.toolTip = L(UsageFormatter.costEstimateHint)
            menu.addItem(item)
        }
    }

    func resetClaudeSwapAccountInspection() {
        guard self.claudeSwapInspectedAccountID != nil else { return }
        self.claudeSwapInspectedAccountID = nil
        self.invalidateMenus()
    }

    func handleClaudeSwapAccountSelection(_ id: ProviderAccountIdentity, menu: NSMenu?) {
        guard self.store.claudeSwapTransientState.task == nil,
              let account = self.store.claudeSwapAccountSnapshots.first(where: { $0.id == id })
        else { return }
        if !ClaudeSwapAccountMenuDisplay.activatesAccount(account) {
            // Inspect sentinel diagnostics without asking the adapter to activate that slot.
            self.advanceMenuInteraction(for: menu)
            self.claudeSwapInspectedAccountID = id
            self.invalidateMenus()
        } else {
            self.startClaudeSwapAccountSwitch(id, menu: menu)
        }
        if let menu {
            self.deferSwitcherMenuRebuildIfStillVisible(menu, provider: .claude)
        }
    }

    private func startClaudeSwapAccountSwitch(_ accountID: ProviderAccountIdentity, menu: NSMenu?) {
        guard self.store.claudeSwapTransientState.task == nil,
              self.store.shouldFetchClaudeSwapAccounts(),
              self.store.claudeSwapAccountSnapshots.contains(where: { $0.id == accountID && $0.canActivate })
        else { return }
        self.advanceMenuInteraction(for: menu)
        self.claudeSwapInspectedAccountID = nil
        let executablePath = self.settings.claudeSwapExecutablePath
        let configurationGeneration = self.store.claudeSwapTransientState.configurationGeneration
        let interactionGeneration = menu.flatMap {
            self.menuSession.menuInteractionGeneration(for: ObjectIdentifier($0))
        }
        self.store.switchClaudeSwapAccount(accountID, progressDidChange: { [weak self, weak menu] in
            guard let self, let menu, let interactionGeneration else { return }
            self.scheduleOpenRootMenuDataRebuildIfStillVisible(menu, provider: .claude) { [weak self, weak menu] in
                guard let self, let menu else { return false }
                return self.store.isCurrentClaudeSwapConfiguration(
                    executablePath: executablePath,
                    source: .claudeSwap,
                    configurationGeneration: configurationGeneration) &&
                    self.menuSession.isCurrentMenuInteraction(interactionGeneration, for: ObjectIdentifier(menu)) &&
                    self.claudeSwapInspectedAccountID == nil &&
                    (self.store.claudeSwapTransientState.switchingAccountID == accountID ||
                        self.store.claudeSwapTransientState.task == nil)
            }
        })
    }

    private func addStackedClaudeSwapMenuCards(
        accounts: [ProviderAccountUsageSnapshot],
        to menu: NSMenu,
        captureMenu: NSMenu,
        context: MenuCardContext)
    {
        self.addStackedMenuCards(
            accounts.map { self.claudeSwapCardModel(for: $0) },
            to: menu,
            context: context,
            planAction: { [weak self] index in
                self?.claudeSwapAccountSwitchAction(accounts[index], menu: captureMenu)
            })
    }

    private func claudeSwapCardModel(for account: ProviderAccountUsageSnapshot) -> UsageMenuCardView.Model {
        self.store.menuCardModel(
            for: .claude,
            context: ClaudeSwapAccountMenuDisplay.cardContext(
                for: account,
                planLabel: ClaudeSwapAccountMenuDisplay.actionLabel(
                    for: account,
                    switchingAccountID: self.store.claudeSwapTransientState.switchingAccountID,
                    switchInFlight: self.store.claudeSwapTransientState.task != nil,
                    switchPhase: self.store.claudeSwapTransientState.switchPhase),
                adapterError: self.store.claudeSwapLastError,
                switchError: self.store.claudeSwapTransientState.lastErrorAccountID == account.id
                    ? self.store.claudeSwapTransientState.lastError
                    : nil,
                historySelection: self.store.claudeSwapPlanUtilizationHistorySelection(for: account)))
    }

    func claudeSwapAccountSwitchAction(
        _ account: ProviderAccountUsageSnapshot,
        menu: NSMenu)
        -> (() -> Void)?
    {
        guard self.store.claudeSwapTransientState.task == nil, account.canActivate else { return nil }
        let accountID = account.id
        return { [weak self, weak menu] in
            guard let self else { return }
            self.startClaudeSwapAccountSwitch(accountID, menu: menu)
        }
    }
}
