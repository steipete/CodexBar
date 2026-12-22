import Foundation

public enum OllamaProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: OllamaAPISettingsReader.apiKeyEnvironmentKeys[0],
        resolve: OllamaAPISettingsReader.apiKey,
        tokenAccountSupport: TokenAccountSupport(
            title: "Session tokens",
            subtitle: "Store multiple Ollama Cookie headers or session values.",
            placeholder: "Cookie header or bare session value",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: ollamaDefaultSessionCookieName,
            cookieHeaderNormalizer: normalizedOllamaTokenAccountHeader))

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .ollama,
            settingsSection: .init(OllamaProviderSettingsKey.self, cookieSettings: OllamaProviderSettings.self),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .ollama,
                displayName: "Ollama",
                sessionLabel: "Session",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Ollama usage",
                cliName: "ollama",
                defaultEnabled: false,
                widgetSelectable: false,
                debugPane: ProviderDebugPaneCapabilities(probeLogOrder: 5, errorSimulationOrder: 8),
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://ollama.com/settings",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .ollama),
                iconResourceName: "ProviderIcon-ollama",
                color: ProviderColor(red: 136 / 255, green: 136 / 255, blue: 136 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x000000),
                    ProviderColor(hex: 0xFFFFFF),
                ],
                widgetColor: ProviderColor(red: 32 / 255, green: 32 / 255, blue: 32 / 255)),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Ollama cost summary is not supported." }),
            // Resolve monthly pace from calendar reset boundaries, not a fixed 30-day session.
            pace: ProviderPaceCapability(
                resetWindowPace: .windowDuration(minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes),
                inferredMonthlyDuration: .windowDuration(minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes),
                primary: .session(maximumMinutes: 300, requiresDuration: true),
                secondary: .weeklyWithDuration,
                sessionPaceWindowRule: .custom { window, _ in
                    guard let minutes = window.windowMinutes else { return false }
                    return minutes <= 300
                }),
            presentation: ProviderUsagePresentation(
                rateWindowLabeler: { metadata, snapshot, _ in
                    ProviderRateWindowLabels(
                        primary: Self.primaryLabel(window: snapshot.primary) ?? metadata.sessionLabel,
                        secondary: metadata.weeklyLabel,
                        tertiary: metadata.opusLabel ?? "Sonnet",
                        showsTertiary: metadata.supportsOpus)
                },
                menuBarBalanceDetailLabels: ["Credit balance"],
                // Retain saved history, but chart only currently reported quota periods.
                planUtilizationSeriesResolver: { snapshot in
                    guard snapshot.primary?.windowMinutes == ProviderPaceCapability.monthlyWindowSentinelMinutes else {
                        return ProviderUsagePresentation.standardPlanUtilizationSeries(snapshot: snapshot)
                    }
                    return snapshot.secondary == nil ? [.monthly] : [.monthly, .weekly]
                },
                optionalDetails: .init(hiddenTitlesWithoutOptionalUsage: [
                    "Models (last 24 hours)", "Models (last 30 days)", "Daily requests (UTC)",
                ])),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "ollama",
                versionDetector: nil,
                browserSupportExemption: { sourceMode, environment, settings in
                    let hasManualCookie = settings?.ollama?.cookieSource == .manual
                        && !(settings?.ollama?.manualCookieHeader?
                            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    if hasManualCookie {
                        return sourceMode == .auto || sourceMode == .web
                    }
                    guard sourceMode == .auto else { return false }
                    let hasEnvironmentToken = environment.map {
                        ProviderTokenResolver.token(for: .ollama, environment: $0) != nil
                    } == true
                    return settings?.ollama?.cookieSource == .off || hasEnvironmentToken
                }))
    }

    /// Keep legacy labels unless the primary window carries the monthly sentinel.
    public static func primaryLabel(window: RateWindow?) -> String? {
        guard window?.windowMinutes == ProviderPaceCapability.monthlyWindowSentinelMinutes else { return nil }
        return "Monthly"
    }

    static func apiStrategy(
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) -> ScriptFetchStrategy
    {
        ScriptFetchStrategy(
            id: "ollama.api",
            provider: .ollama,
            bundledPlugin: "ollama-api",
            secretKey: "OLLAMA_API_KEY",
            sourceLabel: "api",
            transport: transport,
            validateContext: { context in
                guard ProviderTokenResolver.token(for: .ollama, environment: context.env) != nil else {
                    throw OllamaUsageError.missingAPIKey
                }
            },
            resolveValues: { context in
                guard let key = ProviderTokenResolver.token(for: .ollama, environment: context.env) else { return nil }
                let requested = context.runtime == .cli
                    ? context.requiresOptionalUsageCompleteness
                    : ProviderInteractionContext.current == .userInitiated
                return .init(
                    settings: ["OPTIONAL_USAGE": String(context.includeOptionalUsage && requested)],
                    secrets: ["OLLAMA_API_KEY": key])
            },
            isEnabled: { _ in true })
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .web:
            return [OllamaStatusFetchStrategy()]
        case .api:
            return [self.apiStrategy()]
        case .cli, .oauth, .statusline:
            return []
        case .auto:
            break
        }
        if context.settings?.ollama?.cookieSource == .off {
            return [self.apiStrategy()]
        }
        if ProviderTokenResolver.token(for: .ollama, environment: context.env) != nil {
            return [OllamaStatusFetchStrategy(), self.apiStrategy()]
        }
        return [OllamaStatusFetchStrategy()]
    }
}

struct OllamaStatusFetchStrategy: ProviderFetchStrategy {
    let id: String = "ollama.web"
    let kind: ProviderFetchKind = .web

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.settings?.ollama?.cookieSource != .off
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let fetcher = OllamaUsageFetcher(browserDetection: context.browserDetection)
        let settings = context.settings?.ollama
        let logger: ((String) -> Void)? = context.verbose
            ? { msg in CodexBarLog.logger(LogCategories.provider(.ollama)).verbose(msg) }
            : nil
        let snap: OllamaUsageSnapshot = if settings?.cookieSource == .manual {
            try await fetcher.fetch(
                cookieHeaderOverride: settings?.manualCookieHeader,
                manualCookieMode: true,
                logger: logger)
        } else {
            try await Self.fetchAutomatic(
                cached: CookieHeaderCache.load(provider: .ollama),
                fetchCached: { cached in
                    try await fetcher.fetchResolvedCookie(
                        cookieHeaderOverride: cached.cookieHeader,
                        cookieHeaderOverrideSourceLabel: "cached \(cached.sourceLabel)",
                        logger: logger).snapshot
                },
                fetchBrowser: {
                    try await fetcher.fetchResolvedCookie(logger: logger)
                },
                clearCached: { cached in
                    _ = CookieHeaderCache.clearIfCurrent(provider: .ollama, expected: cached)
                },
                storeResolved: { resolved in
                    CookieHeaderCache.store(
                        provider: .ollama,
                        cookieHeader: resolved.cookieHeader,
                        sourceLabel: resolved.sourceLabel)
                })
        }
        return self.makeResult(
            usage: snap.toUsageSnapshot(),
            sourceLabel: "web")
    }

    func shouldFallback(on _: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto
            && ProviderTokenResolver.token(for: .ollama, environment: context.env) != nil
    }

    static func fetchAutomatic(
        cached: CookieHeaderCache.Entry?,
        fetchCached: (CookieHeaderCache.Entry) async throws -> OllamaUsageSnapshot,
        fetchBrowser: () async throws -> OllamaUsageFetcher.ResolvedCookieFetch,
        clearCached: (CookieHeaderCache.Entry) -> Void,
        storeResolved: (OllamaUsageFetcher.ResolvedCookieFetch) -> Void) async throws -> OllamaUsageSnapshot
    {
        var cachedFailure: Error?
        if let cached {
            do {
                return try await fetchCached(cached)
            } catch {
                if OllamaUsageError.isAuthenticationFailure(error) {
                    clearCached(cached)
                } else {
                    // Missing usage permits retry without discarding a potentially valid session.
                    guard case OllamaUsageError.parseFailed(OllamaUsageParser.missingUsageMessage) = error else {
                        throw error
                    }
                }
                cachedFailure = error
            }
        }

        // The browser gate allows noninteractive recovery even on a background refresh.
        do {
            let resolved = try await fetchBrowser()
            storeResolved(resolved)
            return resolved.snapshot
        } catch {
            if let cachedFailure, !self.isActionableBrowserAccessError(error) { throw cachedFailure }
            throw error
        }
    }

    static func isActionableBrowserAccessError(_ error: Error) -> Bool {
        switch error {
        case OllamaUsageError.safariCookieAccessDenied,
             OllamaUsageError.browserCookieDecryptionDenied,
             OllamaUsageError.browserCookieDecryptionDisabled:
            true
        default:
            false
        }
    }
}
