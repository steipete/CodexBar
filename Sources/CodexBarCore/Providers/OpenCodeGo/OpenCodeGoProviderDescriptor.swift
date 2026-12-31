import Foundation

public enum OpenCodeGoProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: OpenCodeGoSettingsReader.apiKeyEnvironmentKey,
        apiKeyDebugLabel: OpenCodeGoSettingsReader.apiKeyEnvironmentKey,
        requiresAPIKeyForAPISource: false,
        resolve: OpenCodeGoSettingsReader.apiKey,
        tokenAccountSupport: TokenAccountSupport(
            title: "OpenCode Go accounts",
            subtitle: "Store multiple OpenCode Go API keys or Cookie headers.",
            placeholder: "API key or Cookie: …",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: nil,
            environmentOverride: { token in
                guard let key = OpenCodeGoSettingsReader.tokenAccountAPIKey(token) else { return nil }
                return [OpenCodeGoSettingsReader.apiKeyEnvironmentKey: key]
            },
            environmentScrubber: { environment, _ in
                environment.removeValue(forKey: OpenCodeGoSettingsReader.apiKeyEnvironmentKey)
            }),
        selectedAccountSourceModeResolver: { base, account, _ in
            guard base == .auto, let account,
                  OpenCodeGoSettingsReader.tokenAccountAPIKey(account.token) != nil else { return base }
            return .api
        })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .opencodego,
            menuBarMetrics: ProviderMenuBarMetricCapabilities(
                supported: [.automatic, .primary, .secondary, .tertiary]),
            settingsSection: .init(
                OpenCodeGoProviderSettingsKey.self,
                cookieSettings: { settings in
                    CookieProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader)
                },
                credentialSettings: { context in
                    let settings = context.cookieSettings(for: .opencodego)
                    return OpenCodeProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader,
                        workspaceID: context.config?.workspaceID)
                }),
            credentials: self.credentials,
            config: ProviderConfigCapabilities(workspaceIDValidationOrder: 3),
            metadata: ProviderMetadata(
                id: .opencodego,
                displayName: "OpenCode Go",
                sessionLabel: "5-hour",
                weeklyLabel: "Weekly",
                opusLabel: "Monthly",
                supportsOpus: true,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show OpenCode Go usage",
                cliName: "opencodego",
                defaultEnabled: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://opencode.ai/auth",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .opencodego),
                iconResourceName: "ProviderIcon-opencodego",
                color: ProviderColor(red: 59 / 255, green: 130 / 255, blue: 246 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x211E1E),
                    ProviderColor(hex: 0xA3BE8C),
                    ProviderColor(hex: 0xCFCECD),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: {
                    "No OpenCode Go local usage history found in ~/.local/share/opencode/opencode.db."
                },
                supportsTokenSnapshot: true),
            pace: ProviderPaceCapability(
                resetWindowPace: .windowDuration(minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes),
                inferredMonthlyDuration: .windowDuration(minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes),
                primary: .session(maximumMinutes: 300),
                secondary: .weekly,
                // Device-local costs cannot establish the account's quota usage or billing-cycle boundaries.
                allowsEstimatedUsage: false),
            history: .alwaysTracked,
            presentation: ProviderUsagePresentation(
                costPresenter: { snapshot in
                    let style: ProviderCostMenuCardStyle = snapshot.providerCost?.period == "Zen balance"
                        ? .zenBalance
                        : .generic
                    return ProviderCostPresentation(menuCardStyle: style)
                },
                estimatedResetsAreInferred: true,
                switcherUsesAutomaticMenuBarWindow: true,
                menuBarWindowResolver: { context in
                    guard context.metric == .automatic else { return .unhandled }
                    return .automaticCandidates([
                        context.snapshot.primary,
                        context.snapshot.secondary,
                        context.snapshot.tertiary,
                    ].compactMap(\.self))
                },
                planUtilizationSeriesResolver: { snapshot in
                    var series: Set<ProviderPlanUtilizationSeries> = []
                    if snapshot.primary != nil {
                        series.insert(.session)
                    }
                    if snapshot.secondary != nil {
                        series.insert(.weekly)
                    }
                    if snapshot.tertiary != nil {
                        series.insert(.monthly)
                    }
                    return series
                },
                menuCard: ProviderMenuCardPresentation(
                    costVisibilityResolver: { context in
                        context.showOptionalUsage ||
                            (context.snapshot?.primary == nil &&
                                context.snapshot?.secondary == nil &&
                                context.snapshot?.providerCost?.period == "Zen balance")
                    },
                    supportsInlineTokenCostDashboard: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .api, .web],
                pipeline: ProviderFetchPipeline(
                    resolveStrategies: self.resolveStrategies,
                    resolveFallbackError: self.resolveFallbackError)),
            cli: ProviderCLIConfig(
                name: "opencodego",
                versionDetector: nil,
                supportsCostCommand: true,
                browserSupportExemption: { sourceMode, _, settings in
                    sourceMode == .auto || settings?.opencodego?.cookieSource == .manual
                }))
    }

    /// Keeps an observed API key rejection visible when later fallback strategies fail for other reasons.
    static func resolveFallbackError(previous: Error?, current: Error) -> Error {
        guard let previous,
              previous is OpenCodeGoRejectedKeyError,
              !(current is OpenCodeGoRejectedKeyError)
        else { return current }
        return previous
    }

    /// CLI-only installs cannot open Settings, so the CLI diagnostic names the terminal commands.
    public static func cliDiagnostic(for provider: UsageProvider, diagnostic: String?) -> String? {
        guard provider == .opencodego else { return diagnostic }
        return switch diagnostic {
        case OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning:
            OpenCodeGoAPIUsageFetchStrategy.rejectedKeyCLIWarning
        case OpenCodeGoAPIUsageFetchStrategy.scopedRejectedKeyWarning:
            OpenCodeGoAPIUsageFetchStrategy.scopedRejectedKeyCLIWarning
        default:
            diagnostic
        }
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        if context.sourceMode == .api {
            return [OpenCodeGoAPIUsageFetchStrategy()]
        }
        if context.sourceMode == .web {
            return [OpenCodeGoUsageFetchStrategy()]
        }
        if context.sourceMode == .auto, OpenCodeGoSettingsReader.isExplicitlyScoped(context: context) {
            return [
                OpenCodeGoUsageFetchStrategy(),
                OpenCodeGoLocalUsageFetchStrategy(),
                OpenCodeGoAPIUsageFetchStrategy(),
            ]
        }
        let api = OpenCodeGoAPIUsageFetchStrategy()
        let web = OpenCodeGoUsageFetchStrategy()
        let remote: [any ProviderFetchStrategy] = OpenCodeGoSettingsReader.apiKey(environment: context.env) != nil
            ? [api, web] : [web, api]
        return [OpenCodeGoLocalUsageFetchStrategy()] + remote
    }
}

/// A configured API key rejection observed before a late local-history failure.
struct OpenCodeGoRejectedKeyError: LocalizedError, Sendable, Equatable {
    let diagnostic: String

    var errorDescription: String? {
        self.diagnostic
    }
}

struct OpenCodeGoLocalUsageFetchStrategy: ProviderFetchStrategy {
    let id: String = "opencodego.local"
    let kind: ProviderFetchKind = .localProbe

    typealias LocalSnapshotLoader = @Sendable (ProviderFetchContext) async throws -> OpenCodeGoUsageSnapshot
    typealias WebUsageOverlayFetcher = @Sendable (ProviderFetchContext, String) async throws
        -> OpenCodeGoUsageSnapshot?
    typealias APIUsageOverlayFetcher = @Sendable (ProviderFetchContext, String) async throws
        -> OpenCodeGoUsageSnapshot

    private let cookieHeaderResolver: @Sendable (ProviderFetchContext, Bool) throws -> String
    private let localSnapshotLoader: LocalSnapshotLoader
    private let webUsageOverlayFetcher: WebUsageOverlayFetcher
    private let apiUsageOverlayFetcher: APIUsageOverlayFetcher
    private let cliCredentialLoader: OpenCodeGoSettingsReader.CLICredentialLoader
    private let localHistoryJoinTimeout: Duration
    static let localHistoryScanBudget: Duration = .seconds(5)

    private struct OverlayCookie {
        let header: String
        let cachedEntry: CookieHeaderCache.Entry?
    }

    private struct SnapshotResult {
        let snapshot: OpenCodeGoUsageSnapshot
        let sourceLabel: String
        var quotaIsAuthoritative: Bool {
            !self.snapshot.isBalanceOnly
        }
    }

    init(
        cookieHeaderResolver: @escaping @Sendable (ProviderFetchContext, Bool) throws -> String =
            OpenCodeGoUsageFetchStrategy.resolveCookieHeader,
        localSnapshotLoader: @escaping LocalSnapshotLoader = { context in
            try await CostUsageScanExecutor.run { _ in
                try OpenCodeGoLocalUsageReader().fetch(historyDays: context.costUsageHistoryDays)
            }
        },
        webUsageOverlayFetcher: @escaping WebUsageOverlayFetcher = Self.liveWebUsageOverlay,
        apiUsageOverlayFetcher: @escaping APIUsageOverlayFetcher = { context, apiKey in
            try await OpenCodeGoUsageFetcher.fetchAPIUsage(
                apiKey: apiKey,
                timeout: context.webTimeout)
        },
        cliCredentialLoader: @escaping OpenCodeGoSettingsReader.CLICredentialLoader =
            OpenCodeGoSettingsReader.loadCLICredential,
        localHistoryJoinTimeout: Duration = Self.localHistoryScanBudget)
    {
        self.cookieHeaderResolver = cookieHeaderResolver
        self.localSnapshotLoader = localSnapshotLoader
        self.webUsageOverlayFetcher = webUsageOverlayFetcher
        self.apiUsageOverlayFetcher = apiUsageOverlayFetcher
        self.cliCredentialLoader = cliCredentialLoader
        self.localHistoryJoinTimeout = localHistoryJoinTimeout
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try Task.checkCancellation()
        let scan = Task { try await self.localSnapshotLoader(context) }
        // Running reads finish warming the cache; obsolete queued reads are discarded.
        defer { scan.cancel() }
        var local = try await Self.join(scan, timeout: self.localHistoryJoinTimeout)
        let remote: SnapshotResult?
        let diagnostic: String?
        do {
            (remote, diagnostic) = try await self.snapshot(context: context)
        } catch {
            try Self.checkCancellation(error)
            if local == nil { _ = try await Self.join(scan) }
            throw error
        }
        if local == nil, remote?.quotaIsAuthoritative != true {
            do {
                local = try await Self.join(scan)
            } catch {
                try Self.checkCancellation(error)
                if let diagnostic {
                    throw OpenCodeGoRejectedKeyError(diagnostic: diagnostic)
                }
                throw error
            }
        }
        if let remote {
            var snapshot = local.map {
                remote.sourceLabel == "cli" ? remote.snapshot.withDaily($0.daily) : $0.applyingWebUsage(remote.snapshot)
            } ?? remote.snapshot
            snapshot.localHistoryPending = local == nil
            let source = local == nil ? remote.sourceLabel
                : (remote.sourceLabel.isEmpty ? "local" : "local+\(remote.sourceLabel)")
            let usage = snapshot.toUsageSnapshot()
            return self.makeResult(
                usage: remote.quotaIsAuthoritative ? usage : usage.withDataConfidence(.estimated),
                sourceLabel: source,
                diagnostic: diagnostic)
        }
        guard let local else { throw OpenCodeGoLocalUsageError.notDetected }
        return self.makeResult(
            usage: local.toUsageSnapshot().withDataConfidence(.estimated),
            sourceLabel: "local",
            diagnostic: diagnostic)
    }

    func shouldFallback(on error: Error, context _: ProviderFetchContext) -> Bool {
        error is OpenCodeGoLocalUsageError || error is OpenCodeGoRejectedKeyError
    }

    private static func join(
        _ scan: Task<OpenCodeGoUsageSnapshot, Error>,
        timeout: Duration? = nil) async throws -> OpenCodeGoUsageSnapshot?
    {
        // Cancel only the waiting proxy: the serialized scan can finish warming the reader cache.
        switch await BoundedTaskJoin(sourceTask: Task { try await scan.value }).value(joinGrace: timeout) {
        case let .value(snapshot): return snapshot
        case let .failure(error): throw error
        case .timedOut: return nil
        }
    }

    private static func checkCancellation(_ error: Error) throws {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        }
    }

    private func snapshot(context: ProviderFetchContext) async throws -> (SnapshotResult?, String?) {
        var diagnostic: String?
        var result: SnapshotResult?
        let apiKey = OpenCodeGoSettingsReader.apiKey(environment: context.env)
        if let apiKey {
            do {
                result = try await SnapshotResult(
                    snapshot: self.apiUsageOverlayFetcher(context, apiKey),
                    sourceLabel: "api")
            } catch OpenCodeGoUsageError.invalidCredentials {
                try Task.checkCancellation()
                diagnostic = OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning(for: context)
            } catch {
                try Self.checkCancellation(error)
                // A session can still provide authoritative quota when the API is unavailable.
            }
        }
        let fallback = try await self.overlayWebUsage(context: context, apiResult: result)
        // Configured keys and usable browser sessions retain precedence over the ambient CLI account.
        guard fallback == nil, apiKey == nil else {
            return (fallback, diagnostic)
        }
        do {
            if let credential = try OpenCodeGoSettingsReader.usageCredential(
                context: context, cliCredentialLoader: self.cliCredentialLoader)
            {
                let cli = try await SnapshotResult(
                    snapshot: self.apiUsageOverlayFetcher(context, credential.token), sourceLabel: "cli")
                return (cli, nil)
            }
        } catch {
            try Self.checkCancellation(error)
        }
        return (nil, nil)
    }

    private func overlayWebUsage(
        context: ProviderFetchContext,
        apiResult result: SnapshotResult?) async throws -> SnapshotResult?
    {
        guard context.settings?.opencodego?.cookieSource != .off else { return result }
        var cookie = Self.cachedOrManualCookie(context: context)
        do {
            if cookie == nil, result == nil, context.sourceMode == .auto,
               (context.settings?.opencodego?.cookieSource ?? .auto) == .auto
            {
                let header = try self.cookieHeaderResolver(context, false)
                let cached = Self.cachedOrManualCookie(context: context)
                cookie = OverlayCookie(
                    header: header,
                    cachedEntry: cached?.header == header ? cached?.cachedEntry : nil)
            }
            guard let cookie else { return result }
            if let web = try await self.webUsageOverlayFetcher(context, cookie.header) {
                if let result {
                    return SnapshotResult(
                        snapshot: result.snapshot.withZenBalanceUSD(web.zenBalanceUSD ?? result.snapshot.zenBalanceUSD),
                        sourceLabel: result.sourceLabel)
                }
                return SnapshotResult(snapshot: web, sourceLabel: "web")
            }
            guard result == nil, context.includeOptionalUsage else { return result }
            let workspaceOverride = OpenCodeGoSettingsReader.workspaceID(context: context)
            let zenBalanceStart = ContinuousClock.now
            let zenBalanceTask = Task {
                try await OpenCodeGoUsageFetcher.fetchOptionalZenBalance(
                    cookieHeader: cookie.header, timeout: context.webTimeout, workspaceIDOverride: workspaceOverride)
            }
            let balance = try await OpenCodeGoUsageFetcher.completedOptionalZenBalance(
                from: zenBalanceTask,
                timeout: OpenCodeGoUsageFetcher.optionalZenBalanceJoinTimeout(
                    since: zenBalanceStart,
                    waitForZenBalance: OpenCodeGoUsageFetchStrategy.shouldWaitForZenBalance(context: context)))
            return balance.map { SnapshotResult(
                snapshot: .zenBalanceOnly(balanceUSD: $0, updatedAt: Date()),
                sourceLabel: "") }
        } catch OpenCodeGoUsageError.invalidCredentials {
            #if os(macOS)
            if let cached = cookie?.cachedEntry {
                _ = CookieHeaderCache.clearIfCurrent(provider: .opencodego, expected: cached)
            }
            #endif
            // A manually configured credential is an explicit account selection.
            if result == nil, context.settings?.opencodego?.cookieSource == .manual {
                throw OpenCodeGoUsageError.invalidCredentials
            }
        } catch {
            try Self.checkCancellation(error)
        }
        return result
    }

    static func liveWebUsageOverlay(
        context: ProviderFetchContext,
        cookieHeader: String) async throws -> OpenCodeGoUsageSnapshot?
    {
        let workspaceOverride = OpenCodeGoSettingsReader.workspaceID(context: context)
        do {
            return try await OpenCodeGoUsageFetcher.fetchUsage(
                cookieHeader: cookieHeader,
                timeout: context.webTimeout,
                workspaceIDOverride: workspaceOverride,
                includeZenBalance: context.includeOptionalUsage,
                waitForZenBalance: OpenCodeGoUsageFetchStrategy.shouldWaitForZenBalance(context: context))
        } catch OpenCodeGoUsageError.invalidCredentials {
            throw OpenCodeGoUsageError.invalidCredentials
        } catch {
            try Self.checkCancellation(error)
            return nil
        }
    }

    private static func cachedOrManualCookie(context: ProviderFetchContext) -> OverlayCookie? {
        if let settings = context.settings?.opencodego, settings.cookieSource == .manual {
            guard let header = OpenCodeWebCookieSupport.requestCookieHeader(from: settings.manualCookieHeader) else {
                return nil
            }
            return OverlayCookie(header: header, cachedEntry: nil)
        }

        #if os(macOS)
        let observation = CookieHeaderCache.observeForConditionalMutation(provider: .opencodego)
        guard let cached = observation.entry,
              let header = OpenCodeWebCookieSupport.requestCookieHeader(from: cached.cookieHeader)
        else { return nil }
        return OverlayCookie(header: header, cachedEntry: cached)
        #else
        return nil
        #endif
    }
}

struct OpenCodeGoAPIUsageFetchStrategy: ProviderFetchStrategy {
    static let rejectedKeyWarning =
        "API key rejected. Replace or clear it in Settings or unset OPENCODE_API_KEY. " +
        "Auto can then use your CLI login."
    static let scopedRejectedKeyWarning =
        "API key rejected. Replace or clear it in Settings or unset OPENCODE_API_KEY."
    static let rejectedKeyCLIWarning =
        "API key rejected. Replace a saved key with codexbar config set-api-key --provider opencodego --stdin, " +
        "clear it with codexbar config clear-credential --provider opencodego --api-key or in Settings, " +
        "or unset OPENCODE_API_KEY. After clearing it, Auto can use your active OpenCode CLI login."
    static let scopedRejectedKeyCLIWarning =
        "API key rejected. Replace a saved key with codexbar config set-api-key --provider opencodego --stdin, " +
        "clear it with codexbar config clear-credential --provider opencodego --api-key or in Settings, " +
        "or unset OPENCODE_API_KEY."

    static func rejectedKeyWarning(for context: ProviderFetchContext) -> String {
        OpenCodeGoSettingsReader.isExplicitlyScoped(context: context)
            ? self.scopedRejectedKeyWarning
            : self.rejectedKeyWarning
    }

    let id: String = "opencodego.api"
    let kind: ProviderFetchKind = .apiToken

    private let cliCredentialLoader: OpenCodeGoSettingsReader.CLICredentialLoader
    private let usageFetcher: OpenCodeGoLocalUsageFetchStrategy.APIUsageOverlayFetcher

    init(
        cliCredentialLoader: @escaping OpenCodeGoSettingsReader.CLICredentialLoader =
            OpenCodeGoSettingsReader.loadCLICredential,
        usageFetcher: @escaping OpenCodeGoLocalUsageFetchStrategy.APIUsageOverlayFetcher = { context, token in
            try await OpenCodeGoUsageFetcher.fetchAPIUsage(apiKey: token, timeout: context.webTimeout)
        })
    {
        self.cliCredentialLoader = cliCredentialLoader
        self.usageFetcher = usageFetcher
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let credential = try OpenCodeGoSettingsReader.usageCredential(
            context: context,
            cliCredentialLoader: self.cliCredentialLoader)
        else {
            throw OpenCodeGoSettingsError.missingAPIKey
        }
        let snapshot: OpenCodeGoUsageSnapshot
        do {
            snapshot = try await self.usageFetcher(context, credential.token)
        } catch OpenCodeGoUsageError.invalidCredentials {
            if context.sourceMode == .auto, credential.source == "api" {
                throw OpenCodeGoRejectedKeyError(diagnostic: Self.rejectedKeyWarning(for: context))
            }
            throw OpenCodeGoUsageError.invalidCredentials
        }
        return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: credential.source)
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto && !(error is CancellationError) && (error as? URLError)?.code != .cancelled
    }
}

struct OpenCodeGoUsageFetchStrategy: ProviderFetchStrategy {
    let id: String = "opencodego.web"
    let kind: ProviderFetchKind = .web

    func diagnostic(forPriorFailure error: Error) -> String? {
        if let rejection = error as? OpenCodeGoRejectedKeyError {
            return rejection.diagnostic
        }
        // Only a configured API key puts the API strategy before Web in Auto.
        guard case OpenCodeGoUsageError.invalidCredentials = error else { return nil }
        return OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning
    }

    /// Usage-snapshot reads (`codexbar usage`, `codexbar serve`) are foreground commands, so a
    /// Zen balance that is merely slower than the subscription page is worth waiting for, bounded
    /// by the optional-balance timeout. Guard and diagnostic commands keep the short optional join
    /// grace so a slow balance cannot consume their deadline.
    static func shouldWaitForZenBalance(context: ProviderFetchContext) -> Bool {
        context.requiresOptionalUsageCompleteness
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.settings?.opencodego?.cookieSource != .off
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let workspaceOverride = OpenCodeGoSettingsReader.workspaceID(context: context)
        let cookieSource = context.settings?.opencodego?.cookieSource ?? .auto
        func fetch(allowCached: Bool) async throws -> ProviderFetchResult {
            let cookieHeader = try Self.resolveCookieHeader(context: context, allowCached: allowCached)
            let snapshot = try await OpenCodeGoUsageFetcher.fetchUsage(
                cookieHeader: cookieHeader,
                timeout: context.webTimeout,
                workspaceIDOverride: workspaceOverride,
                includeZenBalance: context.includeOptionalUsage,
                waitForZenBalance: Self.shouldWaitForZenBalance(context: context))
            return self.makeResult(
                usage: snapshot.toUsageSnapshot(),
                sourceLabel: "web")
        }
        do {
            return try await fetch(allowCached: true)
        } catch OpenCodeGoUsageError.invalidCredentials where cookieSource != .manual {
            #if os(macOS)
            CookieHeaderCache.clear(provider: .opencodego)
            return try await fetch(allowCached: false)
            #else
            throw OpenCodeGoUsageError.invalidCredentials
            #endif
        }
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto else { return false }
        // Manual cookies include selected token accounts. Their authentication failures must be
        // surfaced instead of silently falling through to an account-agnostic local estimate.
        guard context.settings?.opencodego?.cookieSource != .manual,
              context.selectedTokenAccountID == nil
        else {
            return false
        }
        return switch error {
        case OpenCodeGoSettingsError.missingCookie,
             OpenCodeGoSettingsError.invalidCookie,
             OpenCodeGoUsageError.invalidCredentials:
            true
        default:
            false
        }
    }

    static func resolveCookieHeader(context: ProviderFetchContext, allowCached: Bool) throws -> String {
        try OpenCodeWebCookieSupport.resolveCookieHeader(
            context: OpenCodeWebCookieSupport.Context(
                settings: context.settings?.opencodego,
                provider: .opencodego,
                browserDetection: context.browserDetection,
                allowCached: allowCached),
            invalidCookie: OpenCodeGoSettingsError.invalidCookie,
            missingCookie: OpenCodeGoSettingsError.missingCookie)
    }
}

enum OpenCodeGoSettingsError: LocalizedError {
    case missingAPIKey
    case missingCookie
    case invalidCookie

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "No OpenCode Go API key configured. Set OPENCODE_API_KEY or add apiKey to the CodexBar config."
        case .missingCookie:
            "No OpenCode Go session cookies found in browsers."
        case .invalidCookie:
            "OpenCode Go cookie header is invalid."
        }
    }
}
