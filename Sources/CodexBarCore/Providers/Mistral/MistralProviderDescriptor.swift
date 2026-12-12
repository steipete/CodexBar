import Foundation

public enum MistralProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: MistralBudgetFetchStrategy.environmentKey,
        resolve: { SettingsValue.cleaned($0[MistralBudgetFetchStrategy.environmentKey]) },
        tokenAccountSupport: TokenAccountSupport(
            title: "Session tokens",
            subtitle: "Store multiple Mistral Cookie headers.",
            placeholder: "Cookie: …",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: nil,
            passiveSourceModes: [.api]))

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .mistral,
            menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary, .monthlyPlan]),
            settingsSection: .init(MistralProviderSettingsKey.self, cookieSettings: MistralProviderSettings.self),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .mistral,
                displayName: "Mistral",
                sessionLabel: "Balance",
                weeklyLabel: "",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Mistral usage",
                cliName: "mistral",
                defaultEnabled: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                usesDetailBackedWindow: true,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://admin.mistral.ai/organization/usage",
                statusPageURL: nil,
                statusLinkURL: "https://status.mistral.ai"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .mistral),
                iconResourceName: "ProviderIcon-mistral",
                color: ProviderColor(hex: 0xFF5229),
                confettiPalette: [
                    ProviderColor(hex: 0xFF5229),
                    ProviderColor(hex: 0xFFAF01),
                    ProviderColor(hex: 0xFFE000),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: { "Mistral cost history needs a billing web session." },
                isUsageUnavailable: { $0.mistralUsage == nil },
                menuHintLines: [.literal("Reported by Mistral billing usage.")],
                showsCostMenuSection: false,
                primaryValue: .latestDaily,
                chartCalendar: CostUsageBucketTimeZone.calendar(identifier: "UTC")),
            presentation: ProviderUsagePresentation(
                rateWindowLabeler: { metadata, snapshot, _ in
                    ProviderRateWindowLabels(
                        primary: snapshot.primary == nil ? metadata.sessionLabel : "Included API",
                        secondary: metadata.weeklyLabel,
                        tertiary: metadata.opusLabel ?? "Sonnet",
                        showsTertiary: metadata.supportsOpus)
                },
                extraRateWindowSelector: { snapshot in
                    (snapshot.extraRateWindows ?? []).filter { $0.id == "mistral-monthly-plan" }
                },
                menuBarLayoutPrimaryLabel: "Included API",
                menuBarWindowResolver: { context in
                    switch context.metric {
                    case .automatic:
                        .resolved(nil)
                    case .monthlyPlan:
                        .resolved(context.snapshot.extraRateWindows?.first { $0.id == "mistral-monthly-plan" }?.window)
                    default:
                        .unhandled
                    }
                },
                widgetRowResolver: self.widgetRows,
                menuCard: ProviderMenuCardPresentation(
                    usageNotesResolver: { context in
                        guard context.showOptionalUsage, !context.isRefreshing,
                              let snapshot = context.snapshot, snapshot.mistralUsage == nil
                        else { return .unhandled }
                        return .localized(["Detailed usage unavailable."])
                    },
                    usesProviderCostHistoryAsPrimaryDashboard: true,
                    primaryCostHistoryResolver: { snapshot, tokenSnapshot in
                        if let projected = snapshot?.mistralUsage?.toCostUsageTokenSnapshot() {
                            return projected
                        }
                        return snapshot == nil ? tokenSnapshot : nil
                    },
                    showsPrimaryBalanceDescription: true,
                    hidesPrimaryResetWithoutDate: true,
                    extraRateWindowUsesResetDescriptionAsDetail: { $0.id == "mistral-monthly-plan" }),
                menu: ProviderMenuDescriptorPresentation(primaryDescriptionIsDetail: { _ in true }),
                optionalDetails: .init(hiddenTitlesWithoutOptionalUsage: [MistralWebFetchStrategy.creditDetailTitle])),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                    switch context.sourceMode {
                    case .api: [MistralBudgetFetchStrategy()]
                    case .auto, .web: [MistralWebFetchStrategy()]
                    default: []
                    }
                })),
            cli: ProviderCLIConfig(
                name: "mistral",
                aliases: ["mistral-ai"],
                versionDetector: nil,
                browserSupportExemption: { _, _, settings in
                    // A pasted Cookie header needs no browser import, so it works on Linux too.
                    settings?.mistral?.cookieSource == .manual &&
                        CookieHeaderNormalizer.normalize(settings?.mistral?.manualCookieHeader) != nil
                }))
    }

    private static func widgetRows(
        _ rows: [WidgetSnapshot.WidgetUsageRowSnapshot],
        snapshot: UsageSnapshot,
        metric: ProviderMenuBarMetric) -> [WidgetSnapshot.WidgetUsageRowSnapshot]
    {
        guard metric == .monthlyPlan,
              let plan = snapshot.extraRateWindows?.first(where: { $0.id == "mistral-monthly-plan" }),
              plan.usageKnown
        else { return rows }
        return [WidgetSnapshot.WidgetUsageRowSnapshot(
            id: plan.id,
            title: plan.title,
            percentLeft: plan.window.remainingPercent,
            window: plan.window)]
    }
}

struct MistralWebFetchStrategy: ProviderFetchStrategy {
    static let creditDetailTitle = "Credits"
    let id: String = "mistral.web"
    let kind: ProviderFetchKind = .web

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.settings?.mistral?.cookieSource != .off
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let cookieSource = context.settings?.mistral?.cookieSource ?? .auto
        let session = try Self.resolveCookieSession(context: context)
        do {
            let usage = try await Self.fetchUsageWithVibe(
                cookieHeader: session.cookieHeader,
                csrfToken: session.csrfToken,
                timeout: context.webTimeout)
            return self.makeResult(
                usage: usage,
                sourceLabel: "web")
        } catch MistralUsageError.invalidCredentials where cookieSource != .manual {
            #if os(macOS)
            CookieHeaderCache.clear(provider: .mistral)
            let excludedSourceLabels = if session.wasCached {
                Set<String>()
            } else {
                Set([session.sourceLabel].compactMap(\.self))
            }
            let sessions: AnySequence<MistralCookieImporter.SessionInfo>
            do {
                sessions = try MistralCookieImporter.sessionCandidates(
                    browserDetection: context.browserDetection,
                    excludingSourceLabels: excludedSourceLabels)
            } catch MistralCookieImportError.noCookies {
                throw MistralUsageError.invalidCredentials
            }
            let (usage, session) = try await Self.fetchUsageFromSessions(
                sessions,
                timeout: context.webTimeout)
            CookieHeaderCache.store(
                provider: .mistral,
                cookieHeader: session.cookieHeader,
                sourceLabel: session.sourceLabel)
            return self.makeResult(
                usage: usage,
                sourceLabel: "web")
            #else
            throw MistralUsageError.invalidCredentials
            #endif
        }
    }

    #if os(macOS)
    static func fetchUsageFromSessions(
        _ sessions: some Sequence<MistralCookieImporter.SessionInfo>,
        timeout: TimeInterval,
        transport: ProviderHTTPTransport = ProviderHTTPClient.shared) async throws
        -> (usage: UsageSnapshot, session: MistralCookieImporter.SessionInfo)
    {
        for session in sessions {
            do {
                let usage = try await Self.fetchUsageWithVibe(
                    cookieHeader: session.cookieHeader,
                    csrfToken: session.csrfToken,
                    timeout: timeout,
                    transport: transport)
                return (usage, session)
            } catch MistralUsageError.invalidCredentials {
                continue
            }
        }
        throw MistralUsageError.invalidCredentials
    }
    #endif

    static func fetchUsageWithVibe(
        cookieHeader: String,
        csrfToken: String?,
        timeout: TimeInterval,
        transport: ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> UsageSnapshot
    {
        let now = Date()
        let deadline = now.addingTimeInterval(timeout)
        let billing: Result<MistralUsageSnapshot, MistralUsageError>
        do {
            billing = try await .success(MistralUsageFetcher.fetchUsage(
                cookieHeader: cookieHeader,
                csrfToken: csrfToken,
                timeout: timeout,
                transport: transport))
        } catch let error as MistralUsageError where error.allowsPartialBilling {
            billing = .failure(error)
        }
        try Task.checkCancellation()
        // Authorization failures still leave through the existing alternate-session recovery path.
        let snapshot = try? billing.get()
        var sessionRejection: MistralUsageError?
        var remaining = deadline.timeIntervalSinceNow
        let budgetTimeout = min(remaining, 4)
        let budgetProbe = if remaining > 0 {
            try await Self.runOptionalProbe {
                try await MistralUsageFetcher.fetchSubscriptionBudgets(
                    cookieHeader: cookieHeader,
                    timeout: budgetTimeout,
                    transport: transport)
            }
        } else {
            OptionalProbe<MistralSubscriptionBudgets>.skipped
        }
        let budgets = budgetProbe.value
        sessionRejection = budgetProbe.sessionRejection
        remaining = deadline.timeIntervalSinceNow
        let vibeTimeout = min(remaining, 4)
        // Require usable data from Admin before calling the separate console origin.
        let vibeProbe = if budgets?.vibe == nil,
                           snapshot != nil || budgets != nil,
                           let csrfToken,
                           remaining > 0
        {
            try await Self.runOptionalProbe {
                try await MistralUsageFetcher.fetchVibeUsage(
                    csrfToken: csrfToken,
                    cookieHeader: cookieHeader,
                    timeout: vibeTimeout,
                    transport: transport)
            }
        } else {
            OptionalProbe<MistralUsageFetcher.MistralVibeUsageResult>.skipped
        }
        let vibeResult = vibeProbe.value
        sessionRejection = sessionRejection ?? vibeProbe.sessionRejection
        remaining = deadline.timeIntervalSinceNow
        let creditTimeout = min(remaining, 4)
        let creditProbe = if remaining > 0 {
            try await Self.runOptionalProbe {
                try await MistralUsageFetcher.fetchCredits(
                    cookieHeader: cookieHeader,
                    csrfToken: csrfToken,
                    timeout: creditTimeout,
                    transport: transport)
            }
        } else {
            OptionalProbe<MistralCreditsSnapshot>.skipped
        }
        let credits = creditProbe.value
        sessionRejection = sessionRejection ?? creditProbe.sessionRejection
        var result: UsageSnapshot
        switch billing {
        case let .success(billed):
            result = billed.with(credits: credits).toUsageSnapshot()
        case let .failure(error):
            let details = credits.flatMap { Self.partialCreditDetail($0) }.map { [$0] } ?? []
            guard budgets != nil || !details.isEmpty else {
                // `fetch` only retries another browser session for `.invalidCredentials`. If the rejected
                // session surfaced on a supplemental probe, rethrow that instead of the billing error so an
                // expired cached session cannot hide a valid login in a later browser.
                throw sessionRejection ?? error
            }
            result = UsageSnapshot(primary: nil, secondary: nil, details: details, updatedAt: now)
        }
        if let budgets {
            result = Self.attachSubscriptionBudgets(to: result, budgets: budgets)
        }
        return Self.attachVibeWindow(to: result, vibeResult: vibeResult)
    }

    private static func partialCreditDetail(_ credits: MistralCreditsSnapshot) -> ProviderDetailSection? {
        try? ProviderDetailSection(title: self.creditDetailTitle, rows: [
            .init(label: "Balance", value: credits.formattedAvailableAmount, usageValue: credits.availableAmount),
        ])
    }

    /// Preserve rejected sessions for recovery when none of the optional probes succeeds.
    private struct OptionalProbe<Value> {
        let value: Value?
        let sessionRejection: MistralUsageError?

        static var skipped: Self {
            Self(value: nil, sessionRejection: nil)
        }
    }

    private static func runOptionalProbe<Value>(
        _ operation: () async throws -> Value) async throws -> OptionalProbe<Value>
    {
        do {
            try Task.checkCancellation()
            let value = try await operation()
            try Task.checkCancellation()
            return OptionalProbe(value: value, sessionRejection: nil)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            if case MistralUsageError.invalidCredentials = error {
                return OptionalProbe(value: nil, sessionRejection: .invalidCredentials)
            }
            return OptionalProbe(value: nil, sessionRejection: nil)
        }
    }

    static func fetchOptionalSubscriptionBudgets(
        cookieHeader: String,
        timeout: TimeInterval,
        transport: ProviderHTTPTransport = ProviderHTTPClient.shared) async throws
        -> MistralSubscriptionBudgets?
    {
        try await self.runOptionalProbe {
            try await MistralUsageFetcher.fetchSubscriptionBudgets(
                cookieHeader: cookieHeader,
                timeout: timeout,
                transport: transport)
        }.value
    }

    static func fetchOptionalCredits(
        cookieHeader: String,
        csrfToken: String?,
        timeout: TimeInterval,
        transport: ProviderHTTPTransport = ProviderHTTPClient.shared) async throws
        -> MistralCreditsSnapshot?
    {
        try await self.runOptionalProbe {
            try await MistralUsageFetcher.fetchCredits(
                cookieHeader: cookieHeader,
                csrfToken: csrfToken,
                timeout: timeout,
                transport: transport)
        }.value
    }

    static func fetchOptionalVibeUsage(
        csrfToken: String,
        cookieHeader: String? = nil,
        timeout: TimeInterval,
        transport: ProviderHTTPTransport = ProviderHTTPClient.shared) async throws
        -> MistralUsageFetcher.MistralVibeUsageResult?
    {
        try await self.runOptionalProbe {
            try await MistralUsageFetcher.fetchVibeUsage(
                csrfToken: csrfToken,
                cookieHeader: cookieHeader,
                timeout: timeout,
                transport: transport)
        }.value
    }

    static func attachSubscriptionBudgets(
        to usageSnapshot: UsageSnapshot,
        budgets: MistralSubscriptionBudgets) -> UsageSnapshot
    {
        let apiWindow = budgets.api.map { budget in
            RateWindow(
                usedPercent: budget.usagePercentage,
                windowMinutes: nil,
                resetsAt: budget.resetsAt,
                resetDescription: Self.budgetDescription(budget))
        }
        var extraWindows = usageSnapshot.extraRateWindows?.filter { $0.id != "mistral-monthly-plan" } ?? []
        if let vibe = budgets.vibe {
            let vibeWindow = RateWindow(
                usedPercent: vibe.usagePercentage,
                windowMinutes: nil,
                resetsAt: vibe.resetsAt,
                resetDescription: Self.budgetDescription(vibe))
            extraWindows.append(NamedRateWindow(
                id: "mistral-monthly-plan",
                title: "Monthly Plan",
                window: vibeWindow))
        }
        return usageSnapshot
            .with(primary: apiWindow, secondary: usageSnapshot.secondary)
            .with(extraRateWindows: extraWindows)
    }

    private static func budgetDescription(_ budget: MistralSubscriptionBudget) -> String {
        let used = UsageFormatter.currencyString(budget.usedAmount, currencyCode: budget.currencyCode)
        let limit = UsageFormatter.currencyString(budget.limit, currencyCode: budget.currencyCode)
        let remaining = UsageFormatter.currencyString(budget.remainingAmount, currencyCode: budget.currencyCode)
        return "\(used) / \(limit) · \(UsageFormatter.remainingString(from: remaining))"
    }

    static func attachVibeWindow(
        to usageSnapshot: UsageSnapshot,
        vibeResult: MistralUsageFetcher.MistralVibeUsageResult?) -> UsageSnapshot
    {
        guard let vibeResult else { return usageSnapshot }
        let window = RateWindow(
            usedPercent: vibeResult.usagePercentage,
            windowMinutes: nil,
            resetsAt: vibeResult.resetAt,
            resetDescription: nil)
        let named = NamedRateWindow(id: "mistral-monthly-plan", title: "Monthly Plan", window: window)
        let existing = usageSnapshot.extraRateWindows?.filter { $0.id != named.id } ?? []
        return usageSnapshot.with(extraRateWindows: existing + [named])
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }

    private static func resolveCookieSession(context: ProviderFetchContext) throws
        -> (cookieHeader: String, csrfToken: String?, sourceLabel: String?, wasCached: Bool)
    {
        if let settings = context.settings?.mistral, settings.cookieSource == .manual {
            if let header = CookieHeaderNormalizer.normalize(settings.manualCookieHeader) {
                let pairs = CookieHeaderNormalizer.pairs(from: header)
                let hasSessionCookie = pairs.contains { $0.name.hasPrefix("ory_session_") }
                if hasSessionCookie {
                    let csrfToken = pairs.first { $0.name == "csrftoken" }?.value
                    return (header, csrfToken, nil, false)
                }
            }
            throw MistralSettingsError.invalidCookie
        }

        #if os(macOS)
        if let cached = CookieHeaderCache.load(provider: .mistral),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let pairs = CookieHeaderNormalizer.pairs(from: cached.cookieHeader)
            let csrfToken = pairs.first { $0.name == "csrftoken" }?.value
            return (cached.cookieHeader, csrfToken, cached.sourceLabel, true)
        }
        let session = try MistralCookieImporter.importSession(browserDetection: context.browserDetection)
        CookieHeaderCache.store(
            provider: .mistral,
            cookieHeader: session.cookieHeader,
            sourceLabel: session.sourceLabel)
        return (session.cookieHeader, session.csrfToken, session.sourceLabel, false)
        #else
        throw MistralSettingsError.missingCookie
        #endif
    }
}
