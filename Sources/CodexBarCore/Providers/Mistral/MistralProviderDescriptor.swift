import Foundation

public enum MistralProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: MistralBudgetFetchStrategy.environmentKey,
        requiresAPIKeyForAPISource: false,
        additionalProjections: [
            ProviderCredentialEnvironmentProjection(
                key: MistralVibeCredentialResolver.configuredAPIKeyEnvironmentKey,
                value: { $0.sanitizedAPIKey }),
        ],
        resolve: MistralBudgetFetchStrategy.apiKey,
        tokenAccountSupport: TokenAccountSupport(
            title: "Session tokens",
            subtitle: "Store multiple Mistral Cookie headers.",
            placeholder: "Cookie: …",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: nil,
            passiveSourceModes: [.api]))

    static func makeDescriptor(
        web: MistralWebFetchStrategy = .init(),
        budget: MistralBudgetFetchStrategy = .init()) -> ProviderDescriptor
    {
        let resolver = budget.credentialResolver
        let webStrategy = MistralWebFetchStrategy(transport: web.transport, credentialResolver: resolver)
        return ProviderDescriptor(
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
                        guard let snapshot else { return tokenSnapshot }
                        return snapshot.mistralUsage?.toCostUsageTokenSnapshot()
                    },
                    showsPrimaryBalanceDescription: true,
                    hidesPrimaryResetWithoutDate: true,
                    extraRateWindowUsesResetDescriptionAsDetail: { $0.id == "mistral-monthly-plan" }),
                optionalDetails: .init(hiddenTitlesWithoutOptionalUsage: [MistralWebFetchStrategy.creditDetailTitle])),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                    switch context.sourceMode {
                    case .api: [budget]
                    case .auto: [webStrategy, budget]
                    case .web: [webStrategy]
                    default: []
                    }
                }, resolveFallbackError: { previous, current in
                    guard let previous, let error = current as? MistralBudgetError, !error.supersedesWebFallback else {
                        return current
                    }
                    return previous
                })),
            cli: ProviderCLIConfig(
                name: "mistral",
                aliases: ["mistral-ai"],
                versionDetector: { _ in ProviderVersionDetector.mistralVibeVersion() },
                browserSupportExemption: { source, environment, settings in
                    if source == .auto, let environment,
                       MistralBudgetFetchStrategy.hasCredential(in: environment, resolver: resolver)
                    {
                        return true
                    }
                    // A pasted Cookie header needs no browser import, so it works on Linux too.
                    return settings?.mistral?.cookieSource == .manual &&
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
    var transport: any ProviderHTTPTransport = ProviderHTTPClient.shared
    var credentialResolver: MistralVibeCredentialResolver = .init()

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        MistralBudgetFetchStrategy.canFallback(context, resolver: self.credentialResolver) &&
            !(error is CancellationError) && (error as? URLError)?.code != .cancelled
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        let source = context.settings?.mistral?.cookieSource ?? .auto
        #if !os(macOS)
        if source == .auto, MistralBudgetFetchStrategy.canFallback(context, resolver: self.credentialResolver) {
            return false
        }
        #endif
        return source != .off
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let cookieSource = context.settings?.mistral?.cookieSource ?? .auto
        let session = try Self.resolveCookieSession(context: context)
        do {
            let usage = try await Self.fetchUsageWithVibe(
                cookieHeader: session.cookieHeader,
                csrfToken: session.csrfToken,
                timeout: context.webTimeout,
                transport: self.transport)
            return self.makeResult(usage: usage, sourceLabel: "web")
        } catch MistralUsageError.invalidCredentials where cookieSource != .manual {
            #if os(macOS)
            CookieHeaderCache.clear(provider: .mistral)
            let excludedSourceLabels = if session.wasCached {
                Set<String>()
            } else {
                Set([session.sourceLabel].compactMap(\.self))
            }
            let accessFailures = BrowserCookieAccessGate.AccessFailureCollector()
            let sessions: AnySequence<MistralCookieImporter.SessionInfo>
            do {
                sessions = try MistralCookieImporter.sessionCandidates(
                    browserDetection: context.browserDetection,
                    excludingSourceLabels: excludedSourceLabels,
                    accessFailures: accessFailures)
            } catch MistralCookieImportError.noCookies {
                throw MistralUsageError.invalidCredentials
            }
            let (usage, session) = try await Self.fetchUsageFromSessions(
                sessions,
                timeout: context.webTimeout,
                transport: self.transport,
                accessFailures: accessFailures)
            CookieHeaderCache.store(
                provider: .mistral,
                cookieHeader: session.cookieHeader,
                sourceLabel: session.sourceLabel)
            return self.makeResult(usage: usage, sourceLabel: "web")
            #else
            throw MistralUsageError.invalidCredentials
            #endif
        }
    }

    #if os(macOS)
    static func fetchUsageFromSessions(
        _ sessions: some Sequence<MistralCookieImporter.SessionInfo>,
        timeout: TimeInterval,
        transport: ProviderHTTPTransport = ProviderHTTPClient.shared,
        accessFailures: BrowserCookieAccessGate.AccessFailureCollector = .init()) async throws
        -> (usage: UsageSnapshot, session: MistralCookieImporter.SessionInfo)
    {
        var iterator = sessions.makeIterator()
        // Each advance can try another browser after a rejected session.
        while let session = accessFailures.observe({ iterator.next() }) {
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
        if let permissionError = accessFailures.classifiedError {
            throw permissionError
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
        var sessionRejection: MistralUsageError?
        func runOptionalProbe<Value>(_ operation: (TimeInterval) async throws -> Value) async throws -> Value? {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return nil }
            do {
                try Task.checkCancellation()
                let value = try await operation(min(remaining, 4))
                try Task.checkCancellation()
                return value
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                    throw CancellationError()
                }
                if case MistralUsageError.invalidCredentials = error { sessionRejection = .invalidCredentials }
                return nil
            }
        }

        let budgets = try await runOptionalProbe {
            try await MistralUsageFetcher.fetchSubscriptionBudgets(
                cookieHeader: cookieHeader, timeout: $0, transport: transport)
        }
        // Require usable data from Admin before calling the separate console origin.
        var vibe: MistralUsageFetcher.MistralVibeUsageResult?
        if budgets?.vibe == nil, budgets != nil || (try? billing.get()) != nil, let csrfToken {
            vibe = try await runOptionalProbe {
                try await MistralUsageFetcher.fetchVibeUsage(
                    csrfToken: csrfToken, cookieHeader: cookieHeader, timeout: $0, transport: transport)
            }
        }
        let credits = try await runOptionalProbe {
            try await MistralUsageFetcher.fetchCredits(
                cookieHeader: cookieHeader, csrfToken: csrfToken, timeout: $0, transport: transport)
        }

        var result: UsageSnapshot
        switch billing {
        case let .success(billed):
            result = billed.with(credits: credits).toUsageSnapshot()
        case let .failure(error):
            let details = credits.flatMap(Self.partialCreditDetail).map { [$0] } ?? []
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
        return Self.attachVibeWindow(to: result, vibeResult: vibe)
    }

    private static func partialCreditDetail(_ credits: MistralCreditsSnapshot) -> ProviderDetailSection? {
        try? ProviderDetailSection(title: self.creditDetailTitle, rows: [
            .init(label: "Balance", value: credits.formattedAvailableAmount, usageValue: credits.availableAmount),
        ])
    }

    static func attachSubscriptionBudgets(
        to usageSnapshot: UsageSnapshot,
        budgets: MistralSubscriptionBudgets) -> UsageSnapshot
    {
        let snapshot = usageSnapshot.with(primary: budgets.api.map(Self.window), secondary: usageSnapshot.secondary)
        return Self.replacingMonthlyPlan(in: snapshot, with: budgets.vibe.map(Self.window))
    }

    private static func window(for budget: MistralSubscriptionBudget) -> RateWindow {
        let resetDescription: String?
        if let limit = budget.limit,
           let usedAmount = budget.usedAmount,
           let remainingAmount = budget.remainingAmount,
           let currencyCode = budget.currencyCode
        {
            let used = UsageFormatter.currencyString(usedAmount, currencyCode: currencyCode)
            let limitText = UsageFormatter.currencyString(limit, currencyCode: currencyCode)
            let remaining = UsageFormatter.currencyString(remainingAmount, currencyCode: currencyCode)
            resetDescription = "\(used) / \(limitText) · \(UsageFormatter.remainingString(from: remaining))"
        } else {
            resetDescription = nil
        }
        return RateWindow(
            usedPercent: budget.usagePercentage,
            windowMinutes: nil,
            resetsAt: budget.resetsAt,
            resetDescription: resetDescription)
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
        return Self.replacingMonthlyPlan(in: usageSnapshot, with: window)
    }

    private static func replacingMonthlyPlan(in snapshot: UsageSnapshot, with window: RateWindow?) -> UsageSnapshot {
        var extras = snapshot.extraRateWindows?.filter { $0.id != "mistral-monthly-plan" } ?? []
        if let window {
            extras.append(NamedRateWindow(id: "mistral-monthly-plan", title: "Monthly Plan", window: window))
        }
        return snapshot.with(extraRateWindows: extras)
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
