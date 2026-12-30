import Foundation

public enum KimiProviderDescriptor {
    /// Note shown when neither the Code API nor a web session reports the shared monthly pool.
    static let monthlyUsageUnavailableNote =
        "Total usage is unavailable. Sign in to Kimi in a browser or the Desktop app, then refresh."
    public static let sessionWindowMinutes = 5 * 60
    public static let weeklyWindowMinutes = 7 * 24 * 60
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: true,
        usesRegion: true,
        environmentProjections: [
            .apiKey(KimiSettingsReader.apiKeyEnvironmentKeys[0]),
            .enterpriseHost(KimiSettingsReader.codeAPIBaseURLEnvironmentKey),
        ],
        tokenResolver: { kind, environment, _ in
            let token: String? = switch kind {
            case .primary: KimiSettingsReader.authToken(environment: environment)
            case .secondary: KimiSettingsReader.apiKey(environment: environment)
            case .projectID: nil
            }
            guard let token else { return nil }
            return ProviderTokenResolution(token: token, source: .environment)
        },
        tokenAccountSupport: TokenAccountSupport(
            title: "Kimi accounts",
            subtitle: "Store labeled web accounts for the selected region. Each uses its own cookie.",
            placeholder: "kimi-auth token or Cookie: …",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: "kimi-auth",
            environmentScrubber: { environment, _ in
                for key in ["KIMI_AUTH_TOKEN", "kimi_auth_token", "KIMI_MANUAL_COOKIE"]
                    + KimiSettingsReader.apiKeyEnvironmentKeys
                {
                    environment.removeValue(forKey: key)
                }
            }),
        diagnosticSummary: { account, config, environment, settings in
            var modes = account == nil ? [] : ["tokenAccount"]
            if config?.sanitizedAPIKey != nil || KimiSettingsReader.apiKey(environment: environment) != nil {
                modes.append("api")
            }
            if KimiCookieHeader.resolveCookieOverride(settings: settings?.kimi, environment: environment) != nil ||
                KimiCookieHeader.fallbackToken(settings: settings?.kimi, environment: environment) != nil
            {
                modes.append("web")
            }
            return ProviderDiagnosticAuthSummary(configured: !modes.isEmpty, modes: modes)
        },
        configValidator: ProviderCredentialAdapter.regionValidator(
            displayName: "Kimi", isValid: { KimiRegion(rawValue: $0) != nil }),
        missingCredentialMessage: { _ in KimiAPIError.missingToken.errorDescription },
        selectedAccountSourceModeResolver: { base, account, _ in account == nil ? base : .web })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .kimi,
            settingsSection: .init(
                KimiProviderSettingsKey.self,
                cookieSettings: {
                    CookieProviderSettings(cookieSource: $0.cookieSource, manualCookieHeader: $0.manualCookieHeader)
                },
                credentialSettings: { context in
                    let cookies = context.cookieSettings(for: .kimi)
                    return KimiProviderSettings(
                        cookieSource: cookies.cookieSource,
                        manualCookieHeader: cookies.manualCookieHeader,
                        region: context.config?.sanitizedRegion.flatMap(KimiRegion.init(rawValue:)) ?? .china)
                }),
            credentials: self.credentials,
            config: ProviderConfigCapabilities(supportsEnterpriseHost: true),
            metadata: ProviderMetadata(
                id: .kimi,
                displayName: "Kimi Code",
                sessionLabel: "7-day usage",
                weeklyLabel: "5-hour usage",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Kimi Code usage",
                cliName: "kimi",
                defaultEnabled: false,
                debugLogUnavailableMessage: "Kimi debug log not yet implemented",
                dashboardURL: KimiRegion.china.consoleURL.absoluteString,
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .kimi),
                iconResourceName: "ProviderIcon-kimi",
                color: ProviderColor(hex: 0xFE603C),
                confettiPalette: [
                    ProviderColor(hex: 0x000000),
                    ProviderColor(hex: 0x4E6EF2),
                    ProviderColor(hex: 0xFFFFFF),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Kimi Code cost summary is not supported." }),
            pace: ProviderPaceCapability(
                resetWindowPace: .windowDuration(minutes: self.weeklyWindowMinutes),
                primary: .exact(kind: .weekly, minutes: self.weeklyWindowMinutes),
                secondary: .exact(kind: .session, minutes: self.sessionWindowMinutes),
                tertiary: .exact(kind: .session, minutes: self.sessionWindowMinutes),
                sessionPaceWindowRule: .windowDuration(minutes: self.sessionWindowMinutes)),
            presentation: ProviderUsagePresentation(
                extraRateWindowSelector: { $0.extraRateWindows ?? [] },
                semanticWindowResolver: { snapshot in
                    let candidates = [snapshot.primary, snapshot.secondary, snapshot.tertiary]
                        + (snapshot.extraRateWindows ?? []).map(\.window)
                    let usable = candidates.compactMap(\.self).filter { !$0.isSyntheticPlaceholder }
                    let session = usable.first { (60...(12 * 60)).contains($0.windowMinutes ?? 0) }
                    let cadenceWeekly = usable.first { $0.windowMinutes == Self.weeklyWindowMinutes }
                    let primary = snapshot.primary.flatMap { $0.isSyntheticPlaceholder ? nil : $0 }
                    return ProviderSemanticWindows(session: session, weekly: primary ?? cadenceWeekly)
                },
                primarySemanticWindow: .weekly,
                secondarySemanticWindow: .session,
                menuBarWindowResolver: self.menuBarWindow,
                widgetRowLimitResolver: { _, _ in 3 },
                menuCard: ProviderMenuCardPresentation(
                    usageNotesResolver: { context in
                        // Unused Code windows do not establish monthly headroom when Total usage is missing.
                        guard let snapshot = context.snapshot,
                              snapshot.primary != nil || snapshot.secondary != nil,
                              snapshot.extraRateWindows?.contains(where: { $0.id == "kimi-monthly" }) != true
                        else { return .unhandled }
                        return .localized([KimiProviderDescriptor.monthlyUsageUnavailableNote])
                    },
                    resetWindowUsesWeeklyPace: true,
                    blockingQuota: ("kimi-monthly", "Blocked by monthly limit"))),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .api, .web],
                hasDirectWebSource: KimiWebFetchStrategy.hasDirectCredential,
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "kimi",
                aliases: ["kimi-ai"],
                versionDetector: { _ in ProviderVersionDetector.kimiVersion() },
                browserSupportExemption: { sourceMode, environment, settings in
                    if let source = settings?.kimi?.cookieSource, source != .auto { return true }
                    guard sourceMode == .auto else { return false }
                    return environment.map { environment in
                        ProviderTokenResolver.token(for: .kimi, kind: .secondary, environment: environment) != nil ||
                            KimiSettingsReader.hasKimiCodeCredential(
                                region: settings?.kimi?.region ?? .china, environment: environment)
                    } == true
                }))
    }

    private static func menuBarWindow(
        context: ProviderMenuBarWindowContext) -> ProviderMenuBarWindowResolution
    {
        guard context.metric == .automatic else { return .unhandled }
        let monthly = context.snapshot.extraRateWindows?.first {
            $0.id == "kimi-monthly" && $0.usageKnown && ($0.window.resetsAt ?? .distantFuture) > context.now
        }?.window
        return .resolved(
            ProviderUsagePresentation.exhausted(monthly, context.snapshot.primary, context.snapshot.secondary)
                ?? context.snapshot.secondary
                ?? context.snapshot.primary
                ?? monthly)
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .api:
            [KimiAPIFetchStrategy()]
        case .web:
            [KimiWebFetchStrategy()]
        case .auto:
            [KimiAPIFetchStrategy(), KimiCLICredentialFetchStrategy(), KimiWebFetchStrategy()]
        case .cli, .oauth, .statusline:
            []
        }
    }
}

struct KimiAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "kimi.api"
    let kind: ProviderFetchKind = .apiToken
    var transport: any ProviderHTTPTransport = ProviderHTTPClient.shared
    var resolveWebCredential: (@Sendable (ProviderFetchContext) -> KimiWebCredential?)?

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode == .api || KimiSettingsReader.apiKey(environment: context.env) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let apiKey = KimiSettingsReader.apiKey(environment: context.env) else {
            throw KimiAPIError.missingAPIKey
        }
        let region = context.settings?.kimi?.region ?? .china
        let baseURL = try KimiSettingsReader.codeAPIBaseURL(region: region, environment: context.env)
        let snapshot = try await KimiUsageFetcher.fetchCodeAPIUsage(
            apiKey: apiKey,
            region: region,
            baseURL: baseURL,
            webCredential: KimiWebEnrichmentTokenResolver.credential(context, resolve: self.resolveWebCredential),
            transport: self.transport)
        return self.makeResult(
            usage: snapshot.toUsageSnapshot(),
            sourceLabel: "Kimi Code API key")
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        KimiCodeAPIFallbackPolicy.shouldFallback(on: error, context: context)
    }
}

struct KimiCLICredentialFetchStrategy: ProviderFetchStrategy {
    let id: String = "kimi.cli"
    let kind: ProviderFetchKind = .oauth
    var transport: any ProviderHTTPTransport = ProviderHTTPClient.shared
    var resolveWebCredential: (@Sendable (ProviderFetchContext) -> KimiWebCredential?)?

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode == .auto &&
            KimiSettingsReader.hasKimiCodeCredential(
                region: context.settings?.kimi?.region ?? .china,
                environment: context.env)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let region = context.settings?.kimi?.region ?? .china
        guard let token = KimiSettingsReader.kimiCodeAccessToken(region: region, environment: context.env) else {
            throw KimiAPIError.expiredCodeCredential
        }
        let baseURL = try KimiSettingsReader.codeAPIBaseURL(region: region, environment: context.env)
        let identityHeaders = KimiSettingsReader.kimiCodeIdentityHeaders(environment: context.env)
        let snapshot: KimiUsageSnapshot
        do {
            snapshot = try await KimiUsageFetcher.fetchCodeAPIUsage(
                apiKey: token,
                region: region,
                baseURL: baseURL,
                identityHeaders: identityHeaders,
                webCredential: KimiWebEnrichmentTokenResolver.credential(context, resolve: self.resolveWebCredential),
                transport: self.transport)
        } catch {
            throw Self.normalizedCodeAPIError(error)
        }
        return self.makeResult(
            usage: snapshot.toUsageSnapshot(),
            sourceLabel: "Kimi Code CLI")
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        KimiCodeAPIFallbackPolicy.shouldFallback(on: error, context: context)
    }

    static func normalizedCodeAPIError(_ error: Error) -> Error {
        guard case KimiAPIError.invalidAPIKey = error else { return error }
        return KimiAPIError.invalidCodeCredential
    }
}

enum KimiWebEnrichmentTokenResolver {
    static func credential(
        _ context: ProviderFetchContext,
        resolve: (@Sendable (ProviderFetchContext) -> KimiWebCredential?)?,
        desktopCredential: @Sendable (KimiRegion) -> KimiWebCredential? = Self.defaultDesktopCredential,
        browserToken: @Sendable (KimiRegion, BrowserDetection) -> String? = Self.defaultBrowserToken)
        -> KimiWebCredential?
    {
        guard let settings = context.settings?.kimi, settings.cookieSource != .off else { return nil }
        if let resolve { return resolve(context) }
        if let override = KimiCookieHeader.resolveCookieOverride(context: context) {
            return KimiWebCredential(token: override.token)
        }
        guard KimiBrowserImportPolicy.allowsImport(context) else { return nil }
        #if os(macOS)
        if let token = desktopCredential(settings.region) {
            return token
        }
        return browserToken(settings.region, context.browserDetection)
            .map { KimiWebCredential(token: $0) }
        #else
        _ = (desktopCredential, browserToken)
        return nil
        #endif
    }

    private static func defaultDesktopCredential(region: KimiRegion) -> KimiWebCredential? {
        #if os(macOS)
        KimiCookieImporter.desktopCredential(region: region)
        #else
        _ = region
        return nil
        #endif
    }

    private static func defaultBrowserToken(region: KimiRegion, browserDetection: BrowserDetection) -> String? {
        #if os(macOS)
        (try? KimiCookieImporter.importSession(
            region: region,
            browserDetection: browserDetection).authToken)
            ?? KimiCookieImporter.localStorageTokens(
                region: region,
                browserDetection: browserDetection).first
        #else
        _ = (region, browserDetection)
        return nil
        #endif
    }
}

private enum KimiCodeAPIFallbackPolicy {
    static func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto else { return false }
        switch error {
        case is CancellationError:
            return false
        case let urlError as URLError:
            return urlError.code != .cancelled
        case KimiAPIError.missingAPIKey, KimiAPIError.expiredCodeCredential,
             KimiAPIError.invalidCodeCredential, KimiAPIError.invalidAPIKey, KimiAPIError.apiError:
            return true
        default:
            return error is DecodingError
        }
    }
}

struct KimiWebFetchStrategy: ProviderFetchStrategy {
    let id: String = "kimi.web"
    let kind: ProviderFetchKind = .web

    private final class BrowserTokenCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tokensByRegion: [KimiRegion: [String]] = [:]

        func resolve(for region: KimiRegion, load: () -> [String]) -> [String] {
            if let cached = self.lock.withLock({ self.tokensByRegion[region] }) {
                return cached
            }
            let loaded = load()
            return self.lock.withLock {
                if let existing = self.tokensByRegion[region] {
                    return existing
                }
                self.tokensByRegion[region] = loaded
                return loaded
            }
        }
    }

    private let fetchUsage: @Sendable (KimiWebCredential, KimiRegion) async throws -> KimiUsageSnapshot
    private let desktopCredential: @Sendable (KimiRegion) -> KimiWebCredential?
    private let browserTokens: @Sendable (KimiRegion, BrowserDetection) -> [String]
    private let browserTokenCache = BrowserTokenCache()

    private static func defaultDesktopCredential(region: KimiRegion) -> KimiWebCredential? {
        #if os(macOS)
        KimiCookieImporter.desktopCredential(region: region)
        #else
        _ = region
        return nil
        #endif
    }

    private static func defaultBrowserTokens(region: KimiRegion, browserDetection: BrowserDetection) -> [String] {
        #if os(macOS)
        ((try? KimiCookieImporter.importSessions(
            region: region,
            browserDetection: browserDetection).compactMap(\.authToken)) ?? []) +
            KimiCookieImporter.localStorageTokens(
                region: region,
                browserDetection: browserDetection)
        #else
        _ = (region, browserDetection)
        return []
        #endif
    }

    init(
        fetchUsage: (@Sendable (KimiWebCredential, KimiRegion) async throws -> KimiUsageSnapshot)? = nil,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        desktopCredential: @escaping @Sendable (KimiRegion) -> KimiWebCredential? = Self.defaultDesktopCredential,
        browserTokens: (@Sendable (KimiRegion) -> [String])? = nil)
    {
        self.fetchUsage = fetchUsage ?? {
            try await KimiUsageFetcher.fetchUsage(credential: $0, region: $1, transport: transport)
        }
        self.desktopCredential = desktopCredential
        if let browserTokens {
            self.browserTokens = { region, _ in browserTokens(region) }
        } else {
            self.browserTokens = Self.defaultBrowserTokens
        }
    }

    init(
        fetchUsage: (@Sendable (KimiWebCredential, KimiRegion) async throws -> KimiUsageSnapshot)? = nil,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        desktopCredential: @escaping @Sendable (KimiRegion) -> KimiWebCredential? = Self.defaultDesktopCredential,
        browserTokensWithDetection: @escaping @Sendable (KimiRegion, BrowserDetection) -> [String])
    {
        self.fetchUsage = fetchUsage ?? {
            try await KimiUsageFetcher.fetchUsage(credential: $0, region: $1, transport: transport)
        }
        self.desktopCredential = desktopCredential
        self.browserTokens = browserTokensWithDetection
    }

    private func resolvedBrowserTokens(for region: KimiRegion, context: ProviderFetchContext) -> [String] {
        self.browserTokenCache.resolve(for: region) {
            self.browserTokens(region, context.browserDetection)
        }
    }

    static func hasDirectCredential(_ context: ProviderFetchContext) -> Bool {
        KimiCookieHeader.resolveCookieOverride(context: context) != nil ||
            KimiCookieHeader.fallbackToken(settings: context.settings?.kimi, environment: context.env) != nil
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        if Self.hasDirectCredential(context) { return true }
        guard KimiBrowserImportPolicy.allowsImport(context) else { return context.sourceMode == .web }
        let region = context.settings?.kimi?.region ?? .china
        return self.desktopCredential(region) != nil ||
            !self.resolvedBrowserTokens(for: region, context: context).isEmpty
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try Task.checkCancellation()
        let region = context.settings?.kimi?.region ?? .china
        let snapshot: KimiUsageSnapshot
        if let override = KimiCookieHeader.resolveCookieOverride(context: context) {
            snapshot = try await self.fetchUsage(KimiWebCredential(token: override.token), region)
        } else {
            let automatic = KimiBrowserImportPolicy.allowsImport(context)
            let token = KimiCookieHeader.fallbackToken(settings: context.settings?.kimi, environment: context.env)
            if !automatic, token == nil, context.sourceMode == .web {
                let message = context.settings?.kimi?.cookieSource == .off
                    ? "Kimi Cookie source is Off. Choose Automatic or Manual to use Web."
                    : "Kimi Cookie source is Manual. Paste a valid kimi-auth token or Cookie header."
                throw ProviderFetchClassifiedError(kind: .missingCredential, message: message)
            }
            snapshot = try await Self.fetchWithFallback(
                desktopCredential: automatic ? self.desktopCredential(region) : nil,
                browserTokens: { automatic ? self.resolvedBrowserTokens(for: region, context: context) : [] },
                environmentToken: token,
                fetchUsage: { try await self.fetchUsage($0, region) })
        }
        return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "Kimi web cookie")
    }

    static func fetchWithFallback(
        desktopCredential: KimiWebCredential?,
        browserTokens: () -> [String],
        environmentToken: String?,
        fetchUsage: (KimiWebCredential) async throws -> KimiUsageSnapshot) async throws -> KimiUsageSnapshot
    {
        try Task.checkCancellation()
        var seen = Set<String>()
        if let desktopCredential {
            seen.insert(desktopCredential.token)
            do {
                return try await fetchUsage(desktopCredential)
            } catch KimiAPIError.invalidToken {
                // Try independent browser sessions only after the desktop token is rejected.
            }
        }
        try Task.checkCancellation()
        for token in browserTokens() + [environmentToken].compactMap(\.self) where seen.insert(token).inserted {
            try Task.checkCancellation()
            do {
                return try await fetchUsage(KimiWebCredential(token: token))
            } catch KimiAPIError.invalidToken {
                continue
            }
        }
        try Task.checkCancellation()
        throw seen.isEmpty ? KimiAPIError.missingToken : KimiAPIError.invalidToken
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        switch error {
        case is KimiDesktopSessionChanged, KimiAPIError.missingToken, KimiAPIError.invalidToken: false
        default: true
        }
    }
}

enum KimiBrowserImportPolicy {
    static func allowsImport(_ context: ProviderFetchContext) -> Bool {
        (context.settings?.kimi?.cookieSource ?? .auto) == .auto
    }
}
