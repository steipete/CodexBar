import Foundation
import SweetCookieKit

extension ProviderFetchContext {
    /// The managed Codex workspace identity is app metadata, not a mutation of Codex's auth file.
    public var codexWorkspaceID: String? {
        self.settings?.codex?.managedWorkspaceAccountID
    }
}

public enum CodexProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()

    /// Preserve the legacy prompt behavior before probing Chromium variants that may trigger Safe Storage prompts.
    private static var browserCookieOrder: BrowserCookieImportOrder? {
        #if os(macOS)
        let preferredPrefix: [Browser] = [.safari, .chrome, .firefox]
        return preferredPrefix + Browser.defaultImportOrder.filter { !preferredPrefix.contains($0) }
        #else
        return nil
        #endif
    }

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .codex,
            menuBarMetrics: ProviderMenuBarMetricCapabilities(
                supported: [.automatic, .primary, .secondary, .primaryAndSecondary, .extraUsage]),
            settingsSection: .init(CodexProviderSettingsKey.self, supportsConfigCookieHeader: true),
            // PAT lives in Codex CLI `auth.json`, not ProviderConfig.apiKey.
            credentials: ProviderCredentialAdapter(requiresAPIKeyForAPISource: false),
            metadata: ProviderMetadata(
                id: .codex,
                displayName: "Codex",
                sessionLabel: "Session",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: true,
                creditsHint: "Credits unavailable; keep Codex running to refresh.",
                toggleTitle: "Show Codex usage",
                cliName: "codex",
                defaultEnabled: true,
                isPrimaryProvider: true,
                usesAccountFallback: true,
                sharePlanLabels: [
                    "guest": "Guest", "free": "Free", "go": "Go", "plus": "Plus", "plus plan": "Plus",
                    "chatgpt plus": "Plus", "chatgpt-plus": "Plus", "chatgpt_plus": "Plus",
                    "pro": "Pro", "codex pro": "Pro",
                    "prolite": "Pro Lite", "pro_lite": "Pro Lite", "pro-lite": "Pro Lite",
                    "pro lite": "Pro Lite", "codex pro lite": "Pro Lite",
                    "free_workspace": "Free Workspace", "team": "Team", "business": "Business",
                    "education": "Education", "quorum": "Quorum", "k12": "K12",
                    "enterprise": "Enterprise", "edu": "Edu",
                ],
                debugPane: ProviderDebugPaneCapabilities(
                    probeLogOrder: 0,
                    notificationSimulationOrder: 0,
                    errorSimulationOrder: 0),
                browserCookieOrder: self.browserCookieOrder
                    ?? ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://chatgpt.com/settings/usage?tab=overview",
                changelogURL: "https://github.com/openai/codex/releases",
                statusPageURL: "https://status.openai.com/"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .codex),
                iconResourceName: "ProviderIcon-codex",
                color: ProviderColor(red: 73 / 255, green: 163 / 255, blue: 176 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x736BD4),
                    ProviderColor(hex: 0x97A9F7),
                    ProviderColor(hex: 0xCFD4F7),
                ],
                burnDownWidgetColor: ProviderColor(red: 0.120, green: 0.780, blue: 0.598)),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: { self.noDataMessage(env: ProcessInfo.processInfo.environment) },
                menuHintLines: [.localized("codex_api_estimate_hint")],
                supportsTokenSnapshot: true,
                settingsStatusOrder: 1,
                showsHintInProviderDetails: true,
                historyTitleStyle: .compact,
                hintPlacement: .beforeRequestHistory,
                chartEstimateDisclaimer: .localized("codex_api_estimate_hint")),
            pace: ProviderPaceCapability(
                // Use the reported fixed duration; calendar-month inference would change the pace.
                resetWindowPace: .windowDuration(minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes),
                primary: .session(maximumMinutes: 300),
                secondary: .weekly,
                showsHeadroomHint: true,
                sessionPaceWindowRule: .custom { window, _ in
                    guard let minutes = window.windowMinutes else { return true }
                    return minutes != 7 * 24 * 60 && minutes != 30 * 24 * 60
                }),
            history: .alwaysTracked,
            presentation: ProviderUsagePresentation(
                identityPresenter: { provider, snapshot in
                    guard let plan = snapshot.loginMethod(for: provider), !plan.isEmpty else {
                        return ProviderIdentityPresentation(badge: nil, plan: nil)
                    }
                    let display = CodexPlanFormatting.displayName(plan) ?? plan
                    return ProviderIdentityPresentation(badge: display, plan: display)
                },
                costPresenter: { snapshot in
                    guard let cost = snapshot.providerCost,
                          cost.currencyCode == CodexExtraUsageCost.currencyCode
                    else {
                        return ProviderCostPresentation()
                    }
                    let balances = cost.balance.map {
                        [ProviderCostPresentation.Balance(
                            label: "Extra usage balance",
                            amount: $0,
                            currencyCode: cost.currencyCode)]
                    } ?? []
                    return ProviderCostPresentation(
                        showsGenericFallback: !(cost.used == 0 && cost.limit == 0),
                        balances: balances,
                        menuCardStyle: .creditsUsage)
                },
                creditResolver: { $0.displayRemaining },
                iconWindowResolver: self.iconWindows,
                iconDecorations: [.face],
                automaticSelectionPrioritizesExhaustedWindow: false,
                planUtilizationSeriesResolver: { Set(self.slottedWindows($0).map(\.lane)) },
                planUtilizationSeriesNormalizer: { series, windowMinutes in
                    guard windowMinutes == 30 * 24 * 60,
                          series == .session || series == .weekly
                    else { return series }
                    return .monthly
                },
                secondaryGloballyCapsPrimary: true,
                menuCard: ProviderMenuCardPresentation(
                    creditsVisibility: .requiresValueOrError,
                    costVisibilityResolver: { $0.showOptionalUsage },
                    supportsInlineTokenCostDashboard: true,
                    showsQuotaWeekCost: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .cli, .oauth, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "codex",
                binaryLocator: { BinaryLocator.resolveCodexBinary(env: $0) },
                versionDetector: { _ in ProviderVersionDetector.codexVersion() },
                supportsCostCommand: true,
                prefersBinaryLocatorForWhich: true,
                ttyStatusCommand: "/status",
                browserSupportExemption: { sourceMode, _, _ in sourceMode == .auto }),
            nativeAppBundleIdentifiers: ["com.openai.codex"])
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .oauth: [CodexOAuthFetchStrategy(), CodexOAuthNativeRefreshCLIStrategy()]
        case .web: [CodexWebDashboardStrategy()]
        case .cli: [CodexCLIUsageStrategy()]
        case .api: [CodexPATFetchStrategy()]
        case .auto:
            if context.codexWorkspaceID == nil {
                [CodexPATFetchStrategy(), CodexOAuthFetchStrategy(), CodexCLIUsageStrategy()]
            } else {
                [CodexPATFetchStrategy(), CodexOAuthFetchStrategy()]
            }
        case .statusline: []
        }
    }

    private static func iconWindows(context: ProviderIconWindowContext) -> ProviderUsageWindowPair {
        let now = context.now
        let slots = self.slottedWindows(context.snapshot)
        let weekly = slots.first { $0.lane == .weekly }?.window
        let windows = slots.compactMap { lane, original -> RateWindow? in
            var window = original
            if lane == .session, self.weeklyCapsSession(weekly, now: now) {
                window = RateWindow(
                    usedPercent: 100,
                    windowMinutes: window.windowMinutes,
                    resetsAt: window.resetsAt,
                    resetDescription: window.resetDescription,
                    nextRegenPercent: window.nextRegenPercent,
                    isSyntheticPlaceholder: window.isSyntheticPlaceholder)
            }
            guard window.remainingPercent > 0 || window.resetsAt.map({ $0 > now }) != false else { return nil }
            return window
        }
        return ProviderUsageWindowPair(primary: windows.first, secondary: windows.dropFirst().first)
    }

    private static func slottedWindows(_ snapshot: UsageSnapshot)
        -> [(lane: ProviderPlanUtilizationSeries, window: RateWindow)]
    {
        let primary = self.classified(snapshot.primary, fallback: .session)
        let secondary = self.classified(snapshot.secondary, fallback: .weekly)
        // The secondary slot wins when both windows describe the same lane.
        return [primary?.lane == secondary?.lane ? nil : primary, secondary].compactMap(\.self)
    }

    private static func classified(_ window: RateWindow?, fallback: ProviderPlanUtilizationSeries)
        -> (lane: ProviderPlanUtilizationSeries, window: RateWindow)?
    {
        guard let window else { return nil }
        let lane: ProviderPlanUtilizationSeries = switch window.windowMinutes {
        case 5 * 60: .session
        case 7 * 24 * 60: .weekly
        case 30 * 24 * 60: .monthly
        default: fallback
        }
        return (lane, window)
    }

    private static func weeklyCapsSession(_ weekly: RateWindow?, now: Date) -> Bool {
        guard let weekly, weekly.remainingPercent <= 0 else { return false }
        return weekly.resetsAt.map { $0 > now } ?? true
    }

    private static func noDataMessage(env: [String: String]) -> String {
        let base = CodexHomeScope.ambientHomeURL(env: env).path
        let sessions = "\(base)/sessions"
        let archived = "\(base)/archived_sessions"
        return "No Codex sessions found in \(sessions) or \(archived)."
    }

    public static func resolveUsageStrategy(
        selectedDataSource: CodexUsageDataSource,
        hasOAuthCredentials: Bool,
        hasPATCredentials: Bool = false) -> CodexUsageStrategy
    {
        guard selectedDataSource == .auto else { return CodexUsageStrategy(dataSource: selectedDataSource) }
        if hasPATCredentials { return CodexUsageStrategy(dataSource: .pat) }
        return CodexUsageStrategy(dataSource: hasOAuthCredentials ? .oauth : .cli)
    }
}

public struct CodexUsageStrategy: Equatable, Sendable {
    public let dataSource: CodexUsageDataSource
}

struct CodexCLIUsageStrategy: ProviderFetchStrategy {
    let id: String = "codex.cli"
    let kind: ProviderFetchKind = .cli

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        BinaryLocator.resolveCodexBinary(env: context.env) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let snapshot = try await context.fetcher.loadLatestCLIAccountSnapshot()
        let credits = context.includeCredits ? snapshot.credits : nil
        let usage: UsageSnapshot
        if let snapshotUsage = snapshot.usage {
            usage = snapshotUsage
        } else if let credits {
            // RPC may return credits without rate-limit windows.
            usage = UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: credits.updatedAt,
                identity: snapshot.identity,
                planObservation: snapshot.planObservation)
        } else {
            throw UsageError.noRateLimitsFound
        }
        return self.makeResult(
            usage: CodexExtraUsageCost.attaching(to: usage, credits: credits),
            credits: credits,
            sourceLabel: "codex-cli")
    }
}

/// Explicit OAuth may recover stale native credentials through the Codex CLI, without allowing
/// missing or external credentials to silently switch sources.
struct CodexOAuthNativeRefreshCLIStrategy: ProviderFetchStrategy {
    let id: String = "codex.oauth-native-refresh-cli"
    let kind: ProviderFetchKind = .cli
    var binaryResolver: @Sendable (ProviderFetchContext) -> String? = {
        BinaryLocator.resolveCodexBinary(env: $0.env)
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        // The Codex CLI app-server has no supported way to receive CodexBar's selected managed
        // workspace account header. Falling back to it would therefore report the auth.json
        // workspace under a different selected workspace. Keep this path unavailable until the
        // owner CLI can carry that scope explicitly.
        guard context.codexWorkspaceID == nil,
              context.sourceMode == .oauth,
              self.binaryResolver(context) != nil,
              let credentials = try? CodexOAuthCredentialsStore.loadForUsage(
                  env: context.env,
                  allowExternalSources: context.settings?.codex?.allowExternalOAuthSources == true)
        else { return false }
        return credentials.source == .codexHome && !credentials.refreshToken.isEmpty && credentials.needsRefresh
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try await CodexCLIUsageStrategy().fetch(context)
    }
}

struct CodexOAuthFetchStrategy: ProviderFetchStrategy {
    let id: String = "codex.oauth"
    let kind: ProviderFetchKind = .oauth

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        await (try? Self.loadCredentials(context, retryStale: false)) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let credentials = try await Self.loadCredentials(context, retryStale: true)
        return try await Self.fetch(context: context, credentials: credentials)
    }

    private static func loadCredentials(
        _ context: ProviderFetchContext,
        retryStale: Bool) async throws -> CodexOAuthCredentials
    {
        var retriesRemaining = 2
        while true {
            try Task.checkCancellation()
            do {
                let credentials = try CodexOAuthCredentialsStore.loadForUsage(
                    env: context.env,
                    allowExternalSources: context.settings?.codex?.allowExternalOAuthSources == true)
                if !retryStale || credentials.source != .codexHome || !credentials
                    .needsRefresh || retriesRemaining == 0
                {
                    return credentials
                }
            } catch {
                guard retriesRemaining > 0 else { throw error }
            }
            // The owner may be publishing replacement credentials. Reread without redeeming its token.
            retriesRemaining -= 1
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func fetch(
        context: ProviderFetchContext,
        credentials initialCredentials: CodexOAuthCredentials) async throws -> ProviderFetchResult
    {
        var credentials = try Self.prepareCredentialsForUsage(initialCredentials)
        if let managedWorkspaceAccountID = context.settings?.codex?.managedWorkspaceAccountID,
           !managedWorkspaceAccountID.isEmpty
        {
            credentials = CodexOAuthCredentials(
                accessToken: credentials.accessToken,
                refreshToken: credentials.refreshToken,
                idToken: credentials.idToken,
                accountId: managedWorkspaceAccountID,
                lastRefresh: credentials.lastRefresh,
                expiresAt: credentials.expiresAt,
                source: credentials.source,
                isAPIKey: credentials.isAPIKey)
        }

        let usage: CodexUsageResponse
        do {
            usage = try await CodexOAuthUsageFetcher.fetchUsage(
                accessToken: credentials.accessToken,
                accountId: credentials.accountId,
                env: context.env)
        } catch CodexOAuthFetchError.unauthorized where credentials.isNativeAccessOnly {
            throw self.accessOnlySignInRequired
        }
        let resetCreditsAttempted = Self.shouldFetchResetCredits(context)
        let resetCredits = try await Self.fetchResetCreditsIfRequested(
            context: context,
            credentials: credentials)
        let updatedAt = Date()
        let oauthResult = Self.makeResult(
            usageResponse: usage,
            resetCredits: resetCredits,
            credentials: credentials,
            updatedAt: updatedAt,
            includeCredits: context.includeCredits,
            codexResetCreditsAttempted: resetCreditsAttempted)
        let workspaceBalanceResult = try await Self.applyingWorkspaceRemainingBalance(
            oauthResult,
            usage: usage,
            credentials: credentials,
            context: context)
        let spendControlsResult = try await Self.applyingSpendControlsMonthlyLimit(
            workspaceBalanceResult,
            usage: usage,
            credentials: credentials,
            context: context)
        if context.runtime == .cli {
            try Self.requireUsage(spendControlsResult)
        }
        guard !credentials.isNativeAccessOnly else { return spendControlsResult }
        return try await Self.replacingWithCLIMonthlyLimitIfAvailable(
            oauthResult: spendControlsResult,
            context: context)
    }

    private static let accessOnlySignInRequired = ProviderFetchClassifiedError(
        kind: .authenticationExpired,
        message: "Renew this access token in its app or run `codex login` in the same Codex home.")

    static func prepareCredentialsForUsage(
        _ credentials: CodexOAuthCredentials) throws -> CodexOAuthCredentials
    {
        guard credentials.needsRefresh else { return credentials }
        if credentials.isNativeAccessOnly { throw self.accessOnlySignInRequired }
        // Native Codex CLI and external applications own their refresh tokens. Redeeming a
        // shared token without publishing the rotated response strands its owner with the old
        // token. No source has a safe writer handoff from the usage path.
        throw credentials.source == .codexHome
            ? CodexOAuthCredentialsError.nativeRefreshRequired
            : CodexOAuthCredentialsError.readOnlySource
    }

    static func shouldFetchResetCredits(_ context: ProviderFetchContext) -> Bool {
        // The app uses the winning credentials before generic enrichment could reload a different account.
        context.runtime == .app || context.includeCredits
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        if case .nativeRefreshRequired = error as? CodexOAuthCredentialsError {
            return context.sourceMode == .auto || context.sourceMode == .oauth
        }
        guard context.sourceMode == .auto else { return false }
        // Auto mode may launch the CLI as the next strategy. Keep that fallback
        // limited to OAuth states the CLI can actually repair, otherwise
        // transient API or decode failures can spawn `codex app-server`
        // repeatedly instead of surfacing the original OAuth failure.
        switch error as? CodexTokenRefresher.RefreshError {
        case .expired, .revoked, .reused:
            return true
        case .networkError, .invalidResponse:
            return false
        case .none:
            return CodexOAuthFetchError.allowsCredentialFallback(error)
        }
    }

    private static func replacingCredits(
        in result: ProviderFetchResult,
        with credits: CreditsSnapshot?) -> ProviderFetchResult
    {
        ProviderFetchResult(
            usage: CodexExtraUsageCost.attaching(to: result.usage, credits: credits),
            credits: credits,
            dashboard: result.dashboard,
            sourceLabel: result.sourceLabel,
            strategyID: result.strategyID,
            strategyKind: result.strategyKind,
            codexResetCreditsAttempted: result.codexResetCreditsAttempted,
            codexMonthlyLimitEnrichmentFailed: result.codexMonthlyLimitEnrichmentFailed,
            diagnostic: result.diagnostic,
            claudeOAuthKeychainPersistentRefHash: result.claudeOAuthKeychainPersistentRefHash,
            claudeOAuthHistoryOwnerIdentifier: result.claudeOAuthHistoryOwnerIdentifier,
            claudeOAuthCredentialOwner: result.claudeOAuthCredentialOwner,
            claudeOAuthKeychainCredentialMismatch: result.claudeOAuthKeychainCredentialMismatch,
            claudeOAuthKeychainCredentialAbsent: result.claudeOAuthKeychainCredentialAbsent,
            claudeOAuthKeychainCredentialUnavailable: result.claudeOAuthKeychainCredentialUnavailable)
    }

    static func applyingWorkspaceRemainingBalance(
        _ result: ProviderFetchResult,
        usage: CodexUsageResponse,
        credentials: CodexOAuthCredentials,
        context: ProviderFetchContext,
        fetcher: (@Sendable (String) async throws -> CodexWorkspaceRemainingBalanceResponse)? = nil) async throws
        -> ProviderFetchResult
    {
        guard context.includeCredits,
              usage.credits?.hasCredits == true,
              usage.credits?.unlimited != true,
              usage.credits?.balance == nil,
              let accountId = CodexIdentityResolver.normalizeAccountID(usage.accountId)
        else { return result }

        if let credentialAccount = CodexIdentityResolver.normalizeAccountID(credentials.accountId),
           credentialAccount != accountId
        {
            return result
        }

        let fetcher = fetcher ?? { accountId in
            try await CodexOAuthUsageFetcher.fetchWorkspaceRemainingBalance(
                accessToken: credentials.accessToken,
                accountId: accountId,
                env: context.env)
        }
        do {
            guard let balance = try await fetcher(accountId).balance else { return result }
            let existing = result.credits
            let credits = CreditsSnapshot(
                remaining: balance,
                events: existing?.events ?? [],
                updatedAt: Date(),
                codexCreditLimit: existing?.codexCreditLimit,
                balanceReadSucceeded: true,
                creditsAvailable: true,
                balanceIsWorkspace: true)
            return self.replacingCredits(in: result, with: credits)
        } catch {
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            // This endpoint is owner-scoped. A member response or an endpoint change must not discard usage data.
            return result
        }
    }

    /// Windowless accounts can receive their only usage from spend controls. The app also
    /// has a later reset-credit rescue path, so only validate CLI results here.
    private static func requireUsage(_ result: ProviderFetchResult) throws {
        guard result.usage.hasRateLimitWindows || result.credits != nil
            || (result.usage.codexResetCredits?.availableInventory(at: result.usage.updatedAt).count ?? 0) > 0
        else { throw UsageError.noRateLimitsFound }
    }

    private static func makeResult(
        usageResponse: CodexUsageResponse,
        resetCredits: CodexRateLimitResetCreditsSnapshot? = nil,
        credentials: CodexOAuthCredentials,
        updatedAt: Date,
        includeCredits: Bool,
        codexResetCreditsAttempted: Bool = false) -> ProviderFetchResult
    {
        let credits = usageResponse.creditsSnapshot(updatedAt: updatedAt, includeCredits: includeCredits)
        let reconciled = CodexReconciledState.fromOAuth(
            response: usageResponse,
            credentials: credentials,
            updatedAt: updatedAt)

        let usage: UsageSnapshot = if let reconciled {
            reconciled.toUsageSnapshot()
                .withCodexResetCredits(resetCredits)
                .withDataConfidence(usageResponse.dataConfidence)
        } else {
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                codexResetCredits: resetCredits,
                updatedAt: updatedAt,
                identity: CodexReconciledState.oauthIdentity(
                    response: usageResponse,
                    credentials: credentials),
                planObservation: CodexReconciledState.oauthPlanObservation(
                    response: usageResponse,
                    credentials: credentials,
                    observedAt: updatedAt))
        }
        let strategy = Self()
        return ProviderFetchResult(
            usage: CodexExtraUsageCost.attaching(to: usage, credits: credits),
            credits: credits,
            dashboard: nil,
            sourceLabel: "oauth",
            strategyID: strategy.id,
            strategyKind: strategy.kind,
            codexResetCreditsAttempted: codexResetCreditsAttempted)
    }

    static func replacingWithCLIMonthlyLimitIfAvailable(
        oauthResult: ProviderFetchResult,
        context: ProviderFetchContext,
        cliStrategy: any ProviderFetchStrategy = CodexCLIUsageStrategy()) async throws -> ProviderFetchResult
    {
        guard context.sourceMode == .auto,
              context.codexWorkspaceID == nil,
              context.includeCredits,
              self.shouldTryCLIForMonthlyLimit(oauthResult)
        else { return oauthResult }
        guard await cliStrategy.isAvailable(context) else { return oauthResult }
        let cliResult: ProviderFetchResult
        do {
            cliResult = try await cliStrategy.fetch(context)
        } catch {
            if error is CancellationError {
                throw error
            }
            return oauthResult
        }
        guard let cliLimit = cliResult.credits?.codexCreditLimit,
              self.identitiesAreCompatible(oauth: oauthResult.usage.identity, cli: cliResult.usage.identity),
              let oauthCredits = oauthResult.credits
        else { return oauthResult }
        return self.replacingCredits(in: oauthResult, with: oauthCredits.withMonthlyUsage(limit: cliLimit))
    }

    static func applyingSpendControlsMonthlyLimit(
        _ result: ProviderFetchResult,
        usage: CodexUsageResponse,
        credentials: CodexOAuthCredentials,
        context: ProviderFetchContext,
        fetcher: (@Sendable (String) async throws -> CodexSpendControlsMonthlyUsageResponse)? = nil) async throws
        -> ProviderFetchResult
    {
        guard context.includeCredits,
              CodexSpendControlsMonthlyUsageGate.shouldFetch(response: usage)
        else { return result }
        guard let accountId = CodexIdentityResolver.normalizeAccountID(credentials.accountId)
            ?? CodexIdentityResolver.normalizeAccountID(usage.accountId)
        else {
            return result.markingMonthlyLimitEnrichmentFailed()
        }

        let fetcher = fetcher ?? { accountId in
            try await CodexOAuthUsageFetcher.fetchSpendControlsMonthlyUsage(
                accessToken: credentials.accessToken,
                accountId: accountId,
                env: context.env)
        }
        do {
            let response = try await fetcher(accountId)
            if response.monthlyLimitMappingFailed {
                return result.markingMonthlyLimitEnrichmentFailed()
            }
            let updatedAt = result.credits?.updatedAt ?? result.usage.updatedAt
            let limit = response.codexCreditLimitSnapshot(updatedAt: updatedAt)
            let used = response.uncappedCreditsUsed
            guard limit != nil || used != nil else { return result }
            let existing = result.credits ?? CreditsSnapshot(
                remaining: 0, events: [], updatedAt: updatedAt, balanceReadSucceeded: false)
            let credits = existing.withMonthlyUsage(limit: limit, uncappedUsed: used)
            return Self.replacingCredits(in: result, with: credits)
        } catch {
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            return result.markingMonthlyLimitEnrichmentFailed()
        }
    }

    static func fetchResetCreditsIfRequested(
        context: ProviderFetchContext,
        credentials: CodexOAuthCredentials,
        fetcher: (@Sendable (CodexOAuthCredentials) async throws -> CodexRateLimitResetCreditsSnapshot)? = nil)
        async throws -> CodexRateLimitResetCreditsSnapshot?
    {
        guard self.shouldFetchResetCredits(context) else { return nil }
        let fetcher = fetcher ?? { credentials in
            try await CodexOAuthUsageFetcher.fetchRateLimitResetCredits(
                accessToken: credentials.accessToken,
                accountId: credentials.accountId,
                env: context.env)
        }
        do {
            return try await fetcher(credentials)
        } catch {
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            return nil
        }
    }

    private static func identitiesAreCompatible(
        oauth: ProviderIdentitySnapshot?,
        cli: ProviderIdentitySnapshot?) -> Bool
    {
        guard let cliEmail = CodexIdentityResolver.normalizeEmail(cli?.accountEmail),
              let oauthEmail = CodexIdentityResolver.normalizeEmail(oauth?.accountEmail)
        else { return false }
        return cliEmail == oauthEmail
    }

    static func shouldTryCLIForMonthlyLimit(_ result: ProviderFetchResult) -> Bool {
        guard let credits = result.credits else { return false }
        return credits.remaining == 0
            && credits.codexCreditLimit == nil
            && credits.codexMonthlyCreditsUsed == nil
            && (result.usage.codexResetCredits?.availableInventory(at: result.usage.updatedAt).count ?? 0) == 0
    }
}

extension CreditsSnapshot {
    fileprivate func withMonthlyUsage(limit: CodexCreditLimitSnapshot?, uncappedUsed: Double? = nil) -> Self {
        Self(
            remaining: self.remaining,
            events: self.events,
            updatedAt: self.updatedAt,
            codexCreditLimit: limit,
            codexMonthlyCreditsUsed: uncappedUsed,
            balanceReadSucceeded: self.balanceReadSucceeded,
            creditsAvailable: self.creditsAvailable,
            balanceIsWorkspace: self.balanceIsWorkspace)
    }
}

#if DEBUG
extension CodexOAuthFetchStrategy {
    static func _mapUsageForTesting(_ data: Data, credentials: CodexOAuthCredentials) throws -> UsageSnapshot? {
        let usage = try JSONDecoder().decode(CodexUsageResponse.self, from: data)
        return CodexReconciledState.fromOAuth(response: usage, credentials: credentials)?.toUsageSnapshot()
    }

    static func _mapResultForTesting(
        _ data: Data,
        credentials: CodexOAuthCredentials,
        resetCredits: CodexRateLimitResetCreditsSnapshot? = nil,
        allowEmptyUsageForResetCreditEnrichment: Bool = false,
        includeCredits: Bool = true) throws -> ProviderFetchResult
    {
        let usageResponse = try JSONDecoder().decode(CodexUsageResponse.self, from: data)
        let result = Self.makeResult(
            usageResponse: usageResponse,
            resetCredits: resetCredits,
            credentials: credentials,
            updatedAt: Date(),
            includeCredits: includeCredits)
        if !allowEmptyUsageForResetCreditEnrichment {
            try Self.requireUsage(result)
        }
        return result
    }
}

extension CodexProviderDescriptor {
    static func _noDataMessageForTesting(env: [String: String]) -> String {
        self.noDataMessage(env: env)
    }
}
#endif
