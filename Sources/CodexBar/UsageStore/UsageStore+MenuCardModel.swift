import CodexBarCore
import Foundation

enum UsageMenuCardContext {
    case menu
    case settings
    case account(Account)
    case settingsAccount(Account)

    struct Account {
        var snapshot: UsageSnapshot?
        var error: String?
        var quotaRefreshFailed: Bool?
        var info: AccountInfo?
        var privacyOrdinal: PersonalInfoRedactor.AccountOrdinal?
        var historySelection: PlanUtilizationHistorySelection?
        var plan: UsageMenuCardView.Model.PlanOverride = .automatic
        var planEmphasis: UsageMenuCardView.Model.PlanEmphasis = .none
        var lastKnownUsageCapturedAt: Date?
        var subtitle: String?
        var sourceLabel: String?
        var credits: CreditsSnapshot?
        var tokenAccountID: UUID?
        var localCostAccountKey: String?
        /// Shows the provider's stored local costs on this account card, for cards that stand in for the provider row.
        var includesStoredTokenCosts = false
    }

    var account: Account? {
        switch self {
        case let .account(account), let .settingsAccount(account): account
        case .menu, .settings: nil
        }
    }

    var isSettings: Bool {
        switch self {
        case .settings, .settingsAccount: true
        case .menu, .account: false
        }
    }
}

extension UsageStore {
    func menuCardModel(
        for provider: UsageProvider,
        context: UsageMenuCardContext = .menu,
        now: Date = Date()) -> UsageMenuCardView.Model
    {
        var model = UsageMenuCardView.Model.make(self.menuCardInput(for: provider, context: context, now: now))
            .applyingUsageItemVisibility(hiddenItemIDs: self.settings.hiddenUsageItemIDs(for: provider))
        if let name = self.codexMenuAccountName(for: provider, context: context) {
            model.providerName = name
        }
        return model
    }

    func menuCardInput(
        for provider: UsageProvider,
        context: UsageMenuCardContext,
        now: Date = Date(),
        optionalUsageOverride: Bool? = nil) -> UsageMenuCardView.Model.Input
    {
        let account = context.account
        let isSettings = context.isSettings
        let isLive = account == nil
        // Provider-specific by design: an explicit Claude mapping gives only the active token card local costs.
        let ownsMappedCosts = provider == .claude && self.claudeTokenCostConfigDirectory != nil &&
            account?.tokenAccountID == self.settings.effectiveSelectedTokenAccount(for: provider)?.id
        let usesStoredCosts = isLive || ownsMappedCosts || account?.includesStoredTokenCosts == true
        let metadata = self.metadata(for: provider)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        // An explicitly empty account stays empty; live data may belong to another account.
        let snapshot = isLive ? self.presentationSnapshot(for: provider) : account?.snapshot
        let codexProjection = self.codexConsumerProjectionIfNeeded(
            for: provider,
            surface: isLive ? .liveCard : .overrideCard,
            snapshotOverride: account?.snapshot,
            errorOverride: account?.error,
            creditsOverride: account?.credits,
            optionalUsageOverride: optionalUsageOverride,
            now: now)
        let supportsTokenCost = codexProjection != nil || descriptor.tokenCost.supportsTokenCost
        let stored = usesStoredCosts && supportsTokenCost &&
            (isSettings || !Self.tokenCostRequiresProviderSnapshot(provider))
            ? self.tokenSnapshot(for: provider) : nil
        let projected = !isSettings && (isLive || snapshot != nil)
            ? self.tokenSnapshot(fromProviderSnapshot: snapshot, provider: provider) : nil
        let exclusive = account?.localCostAccountKey.flatMap { key in
            self.tokenSnapshot(for: provider)?.claudeAccountCost(
                for: key, now: now, calendar: self.settings.costUsageBucketCalendar)
        }
        let tokenSnapshot = exclusive ?? projected ?? stored
        let weeklyWindow = codexProjection?.rateWindow(for: .weekly)
            ?? snapshot.flatMap { descriptor.presentation.semanticWindows(snapshot: $0).weekly }
        let weeklyPace = weeklyWindow.flatMap {
            self.weeklyPace(
                provider: provider,
                window: $0,
                dataConfidence: snapshot?.dataConfidence ?? .unknown,
                now: now)
        }
        let forecast = isSettings ? nil : self.menuCardSessionEquivalentForecast(
            provider: provider,
            snapshot: snapshot,
            codexProjection: codexProjection,
            account: account,
            now: now)
        let presentation = isLive ? self.userFacingErrorPresentation(for: provider) : nil
        let lastError = account?.error ?? codexProjection?.userFacingErrors.usage
            ?? (isLive && isSettings ? self.userFacingError(for: provider) : presentation?.message)
        // Settings keeps its error preview intact; menu cards have a dedicated secondary stale-usage line.
        let lastKnownUsageCapturedAt = isSettings ? nil : presentation?.lastKnownUsageCapturedAt
        let throughputScope: ProviderModelRateLimitScope? = isLive
            ? self.settings.modelRateLimitScope(for: provider)
            : account?.tokenAccountID.map { .tokenAccount($0) }
        return UsageMenuCardView.Model.Input(
            provider: provider,
            throughputPresentation: snapshot?.throughput.flatMap {
                var presentation = ProviderCatalog.implementation(for: provider)?.throughputPresentation(
                    snapshot: $0,
                    settings: self.settings,
                    limitScope: throughputScope)
                if !isLive, throughputScope != self.settings.modelRateLimitScope(for: provider) {
                    presentation?.action = nil
                }
                return presentation
            },
            metadata: metadata,
            snapshot: snapshot,
            codexProjection: codexProjection,
            credits: isSettings && !isLive ? account?.credits : codexProjection?.credits?.snapshot,
            creditsError: isSettings ? codexProjection?.credits?.userFacingError : nil,
            dashboardError: isSettings ? codexProjection?.userFacingErrors.dashboard : nil,
            tokenSnapshot: tokenSnapshot,
            tokenError: usesStoredCosts && supportsTokenCost ? self.tokenError(for: provider) : nil,
            account: account?.info ?? (isLive && metadata.usesAccountFallback
                ? self.accountInfo(for: provider)
                : AccountInfo(email: nil, plan: nil)),
            accountIsAuthoritative: account?.info != nil,
            accountPrivacyOrdinal: account?.privacyOrdinal,
            planOverride: account?.plan ?? .automatic,
            planEmphasis: account?.planEmphasis ?? .none,
            lastKnownUsageCapturedAt: account?.lastKnownUsageCapturedAt
                ?? lastKnownUsageCapturedAt
                ?? (isLive ? self.browserSessionLastKnownUsageCapturedAt(for: provider, snapshot: snapshot) : nil),
            isRefreshing: isSettings ? self.refreshingProviders.contains(provider.instanceID)
                : self.shouldShowRefreshingMenuCardIndicator(for: provider),
            lastError: lastError,
            quotaRefreshFailed: isLive ? self.errors[provider.instanceID] != nil
                : (account?.quotaRefreshFailed ?? (account?.error != nil)),
            dashboardRefreshFailed: isLive && self.lastOpenAIDashboardError != nil,
            limitsAvailability: isSettings && !isLive ? nil : self.knownLimitsAvailability(for: provider),
            usageBarsShowUsed: self.settings.usageBarsShowUsed,
            resetTimeDisplayStyle: isSettings
                ? self.settings.resetTimeDisplayStyle : self.settings.menuResetTimeDisplayStyle,
            tokenCostUsageEnabled: self.settings.isCostUsageEffectivelyEnabled(for: provider),
            tokenCostIsRefreshing: !isSettings && self.tokenCostRefreshIsActive(for: provider),
            codexLocalSessionCostLedgerEnabled: self.settings.codexLocalSessionCostLedgerEnabled,
            // Settings exposes available costs regardless of the menu's display style.
            costSummaryInlineEnabled: isSettings || self.settings.costSummaryShowsInline(for: provider),
            tokenCostMenuSectionEnabled: isSettings
                ? self.settings.isCostUsageEffectivelyEnabled(for: provider)
                : descriptor.tokenCost.showsCostMenuSection && self.settings.costSummaryShowsSubmenu(for: provider),
            costComparisonPeriodsEnabled: !isSettings && self.settings.costComparisonPeriodsEnabled,
            costChartSpikeCapEnabled: self.settings.costChartSpikeCapEnabled,
            showOptionalCreditsAndExtraUsage: optionalUsageOverride ?? self.settings.showOptionalCreditsAndExtraUsage,
            copilotBudgetExtrasEnabled: self.settings.copilotBudgetExtrasEnabled,
            showsAllUsageLanes: isSettings,
            sourceLabel: account?.sourceLabel ?? (!isSettings && isLive ? self.sourceLabel(for: provider) : nil),
            subtitleOverride: account?.subtitle,
            // Provider-specific by design: Kilo's menu explains its automatic source fallback.
            kiloAutoMode: !isSettings && provider == .kilo && self.settings.kiloUsageDataSource == .auto,
            hidePersonalInfo: self.settings.hidePersonalInfo,
            weeklyPace: weeklyPace,
            sessionEquivalentForecast: forecast,
            quotaWarningThresholds: [
                .session: self.quotaWarningMarkerThresholds(provider: provider, window: .session),
                .weekly: self.quotaWarningMarkerThresholds(provider: provider, window: .weekly),
            ],
            workDaysPerWeek: self.settings.weeklyProgressWorkDays,
            workdayTickAppearance: self.settings.workdayTickAppearance,
            paceVisible: self.settings.paceVisible,
            usesLiveSubtitle: !isSettings && isLive,
            preferredCurrencyCode: isSettings ? "auto" : self.settings.preferredCurrencyCode,
            costUsageBucketCalendar: self.settings.costUsageBucketCalendar,
            now: now,
            observedWeeklyResets: descriptor.presentation.menuCard.showsQuotaWeekCost
                ? self.weeklyQuotaWindowResetObservations(
                    for: provider,
                    snapshot: snapshot,
                    historySelection: account?.historySelection,
                    usesLiveAccount: isLive)
                : [])
    }

    private func menuCardSessionEquivalentForecast(
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        codexProjection: CodexConsumerProjection?,
        account: UsageMenuCardContext.Account?,
        now: Date) -> SessionEquivalentForecast?
    {
        let historySelection = account.map { account in
            account.historySelection ?? snapshot.map {
                self.planUtilizationHistorySelection(for: provider, snapshotOverride: $0)
            } ?? .unavailable
        }
        let windows: (
            session: RateWindow,
            weekly: RateWindow,
            weeklyWindowID: String?,
            historyIdentity: String?)? = if let session = codexProjection?.rateWindow(for: .session),
                                        let weekly = codexProjection?.rateWindow(for: .weekly)
        {
            (session, weekly, nil, nil)
        } else {
            snapshot.flatMap { self.sessionEquivalentWindows(provider: provider, snapshot: $0) }
        }
        guard let windows else { return nil }
        return self.sessionEquivalentForecast(
            provider: provider,
            sessionWindow: windows.session,
            weeklyWindow: windows.weekly,
            weeklyWindowID: windows.weeklyWindowID,
            historyIdentity: windows.historyIdentity,
            historySelection: historySelection,
            now: now)
    }

    private func quotaWarningMarkerThresholds(provider: UsageProvider, window: QuotaWarningWindow) -> [Int] {
        guard self.settings.quotaWarningMarkersVisible,
              self.settings.quotaWarningEnabled(provider: provider, window: window)
        else { return [] }
        return self.settings.resolvedQuotaWarningThresholds(provider: provider.instanceID, window: window)
    }
}
