import Foundation

public enum StepFunProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(
        tokenResolver: { kind, environment, _ in
            guard kind == .primary, let token = StepFunSettingsReader.token(environment: environment) else {
                return nil
            }
            return ProviderTokenResolution(token: token, source: .environment)
        },
        tokenAccountSupport: TokenAccountSupport(
            title: "Session tokens",
            subtitle: "Store multiple StepFun Oasis-Token values.",
            placeholder: "Oasis-Token=…",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: nil),
        authDetector: { environment, settings in
            let saved = settings?.stepfun
            switch saved?.cookieSource ?? .auto {
            case .off: return []
            case .manual: return StepFunTokenNormalizer.normalize(saved?.manualToken ?? "").isEmpty ? [] : ["web"]
            case .auto:
                let login = saved?.username.isEmpty == false && saved?.password.isEmpty == false
                let envLogin = StepFunSettingsReader.username(environment: environment) != nil &&
                    StepFunSettingsReader.password(environment: environment) != nil
                if !login, StepFunSettingsReader.token(environment: environment) != nil { return ["api"] }
                return login || envLogin ? ["web"] : []
            }
        },
        manualTokenField: \ProviderConfig.region)

    public static func settings(_ context: ProviderCredentialSettingsContext) -> StepFunProviderSettings {
        let config = context.config
        let username = config?.sanitizedAPIKey
        let token = config?.sanitizedRegion ?? config?.stepfunLegacyToken
        let cookies = ProviderCookieSettingsResolver.resolve(
            provider: .stepfun,
            configuredSource: config?.cookieSource ?? (token == nil ? .auto : .manual),
            configuredHeader: token,
            selectedAccount: config?.cookieSource == .off ? nil : context.account)
        let region = config?.stepfunRegion ?? .chinaMainland
        var settings = StepFunProviderSettings(
            region: region,
            cookieSource: cookies.cookieSource,
            manualToken: cookies.manualCookieHeader ?? "",
            username: username ?? "",
            password: username == nil ? "" : config?.stepfunPassword ?? "")
        if let config { settings.cacheScope = config.stepfunCacheScope(for: region) }
        return settings
    }

    /// Credit plans populate only the primary lane, including balances without a reset timestamp.
    public static func rateWindowLabels(
        metadata: ProviderMetadata,
        snapshot: UsageSnapshot) -> ProviderRateWindowLabels
    {
        let isCreditPlan = snapshot.primary != nil && snapshot.secondary == nil
        return ProviderRateWindowLabels(
            primary: isCreditPlan ? "Credit" : metadata.sessionLabel,
            secondary: metadata.weeklyLabel,
            tertiary: metadata.opusLabel ?? "Sonnet",
            showsTertiary: metadata.supportsOpus)
    }

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .stepfun,
            settingsSection: .init(
                StepFunProviderSettingsKey.self,
                cookieSettings: { settings in
                    CookieProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualToken)
                },
                credentialSettings: self.settings),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .stepfun,
                displayName: "StepFun",
                sessionLabel: "5h Window",
                weeklyLabel: "Weekly Window",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show StepFun usage",
                cliName: "stepfun",
                defaultEnabled: false,
                widgetSelectable: false,
                debugLogUnavailableMessage: "StepFun debug log not yet implemented",
                dashboardURL: StepFunRegion.chinaMainland.dashboardURL.absoluteString,
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .stepfun),
                iconResourceName: "ProviderIcon-stepfun",
                color: ProviderColor(red: 0.13, green: 0.59, blue: 0.95),
                confettiPalette: [
                    ProviderColor(hex: 0x000000),
                    ProviderColor(hex: 0xFFFFFF),
                    ProviderColor(hex: 0x858585),
                ],
                widgetColor: ProviderColor(red: 255 / 255, green: 140 / 255, blue: 0 / 255)),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "StepFun per-day cost history is not available via API." }),
            pace: .calendarMonthResetWindow,
            presentation: ProviderUsagePresentation(
                rateWindowLabeler: { metadata, snapshot, _ in
                    Self.rateWindowLabels(metadata: metadata, snapshot: snapshot)
                },
                primaryBindingQuotaLanes: [.secondary]),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web],
                hasDirectWebSource: StepFunWebFetchStrategy.isEnabled,
                pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [StepFunWebFetchStrategy()] })),
            cli: ProviderCLIConfig(
                name: "stepfun",
                aliases: ["step-fun", "sf"],
                versionDetector: nil),
            configNormalizer: { config in
                // Preserve the token's role before an auth source or username edit changes its meaning.
                guard let legacy = config.stepfunLegacyToken else { return }
                config.region = config.sanitizedRegion ?? legacy
                config.cookieHeader = nil
            })
    }
}

extension ProviderFetchContext {
    fileprivate var stepfunRegion: StepFunRegion {
        self.settings?.stepfun?.region ?? .chinaMainland
    }
}

struct StepFunWebFetchStrategy: ProviderFetchStrategy {
    let id: String = "stepfun.web"
    let kind: ProviderFetchKind = .web

    static func isEnabled(_ context: ProviderFetchContext) -> Bool {
        context.settings?.stepfun?.cookieSource != .off
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        Self.isEnabled(context)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let resolved = try await Self.resolveToken(context)
        let usage: StepFunUsageSnapshot
        do {
            usage = try await StepFunUsageFetcher.fetchUsageStructured(
                token: resolved.token, region: context.stepfunRegion)
        } catch let failure as StepFunStructuredUsageError {
            guard Self.shouldAttemptRecovery(failure) else {
                throw failure.underlying
            }
            usage = try await Self.recover(context, resolved: resolved, failure: failure)
        }
        return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "web")
    }

    private enum TokenSource {
        case manual
        case cached
        case login
        case environmentToken
    }

    private typealias ResolvedToken = (token: String, source: TokenSource)

    private static func resolveToken(_ context: ProviderFetchContext) async throws -> ResolvedToken {
        if let settings = context.settings?.stepfun, settings.cookieSource == .manual {
            guard !settings.manualToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw StepFunUsageError.missingToken
            }
            return (StepFunTokenNormalizer.normalize(settings.manualToken), .manual)
        }
        if let cached = CookieHeaderCache.load(provider: .stepfun, scope: context.settings?.stepfun?.cacheScope) {
            return (StepFunTokenNormalizer.normalize(cached.cookieHeader), .cached)
        }
        guard let configured = try await self.configuredToken(context) else {
            throw StepFunUsageError.missingCredentials
        }
        return configured
    }

    /// Saved credentials take precedence over the environment. A final login skips rejected tokens.
    private static func configuredToken(
        _ context: ProviderFetchContext,
        loginOnly: Bool = false) async throws -> ResolvedToken?
    {
        let username: String
        let password: String
        if let settings = context.settings?.stepfun, !settings.username.isEmpty, !settings.password.isEmpty {
            username = settings.username
            password = settings.password
        } else if !loginOnly, let token = StepFunSettingsReader.token(environment: context.env) {
            return (token, .environmentToken)
        } else if let user = StepFunSettingsReader.username(environment: context.env),
                  let secret = StepFunSettingsReader.password(environment: context.env)
        {
            username = user
            password = secret
        } else {
            return nil
        }

        if loginOnly { CookieHeaderCache.clear(provider: .stepfun, scope: context.settings?.stepfun?.cacheScope) }
        let token: String
        do {
            token = try await StepFunUsageFetcher.loginStructured(
                username: username, password: password, region: context.stepfunRegion)
        } catch let failure as StepFunStructuredUsageError {
            if Self.isExplicitCredentialRejection(failure) {
                throw ProviderFetchClassifiedError(
                    kind: .authenticationExpired,
                    message: "StepFun rejected the sign-in (\(failure.detailMessage)). " +
                        "Update your credentials in Settings → Providers → StepFun.")
            }
            throw failure.underlying
        }
        CookieHeaderCache.store(
            provider: .stepfun,
            scope: context.settings?.stepfun?.cacheScope,
            cookieHeader: token,
            sourceLabel: "login")
        return (token, .login)
    }

    private static func recover(
        _ context: ProviderFetchContext,
        resolved: ResolvedToken,
        failure: StepFunStructuredUsageError) async throws -> StepFunUsageSnapshot
    {
        let refreshed: String?
        var refreshTransientError: Error?
        do {
            refreshed = try await StepFunUsageFetcher.refreshTokenStructured(
                token: resolved.token, region: context.stepfunRegion)
        } catch let refreshFailure as StepFunStructuredUsageError {
            if !self.isExplicitCredentialRejection(refreshFailure) {
                refreshTransientError = refreshFailure.underlying
            }
            refreshed = nil
        } catch {
            if (error as? URLError)?.code == .cancelled { throw error }
            // URLSession can bridge a Swift cancellation into an NSError.
            if (error as NSError).domain == (CancellationError() as NSError).domain { throw CancellationError() }
            refreshTransientError = error
            refreshed = nil
        }
        try Task.checkCancellation()
        let retry: ResolvedToken?
        if let refreshed {
            await self.persistRecoveredToken(refreshed, source: resolved.source, context: context)
            retry = (refreshed, resolved.source)
        } else if resolved.source == .cached {
            CookieHeaderCache.clear(provider: .stepfun, scope: context.settings?.stepfun?.cacheScope)
            retry = try await self.configuredToken(context)
        } else {
            retry = nil
        }

        var lastFailure = failure
        if let retry {
            do {
                let usage = try await StepFunUsageFetcher.fetchUsageStructured(
                    token: retry.token, region: context.stepfunRegion)
                if refreshed == nil {
                    await self.persistRecoveredToken(retry.token, source: retry.source, context: context)
                }
                return usage
            } catch let retryFailure as StepFunStructuredUsageError {
                guard self.shouldAttemptRecovery(retryFailure) else {
                    throw retryFailure.underlying
                }
                // Only a rejected credential can fall through to a fresh login.
                lastFailure = retryFailure
            }
        }

        if resolved.source != .manual, let login = try await self.configuredToken(context, loginOnly: true) {
            do {
                return try await StepFunUsageFetcher.fetchUsageStructured(
                    token: login.token, region: context.stepfunRegion)
            } catch let loginUsageFailure as StepFunStructuredUsageError {
                if self.isExplicitCredentialRejection(loginUsageFailure) {
                    throw ProviderFetchClassifiedError(
                        kind: .authenticationExpired,
                        message: "StepFun authentication failed: \(loginUsageFailure.detailMessage). " +
                            "Refresh the StepFun credentials and try again.")
                }
                throw loginUsageFailure.underlying
            }
        }
        let suffix = switch resolved.source {
        case .manual:
            "Refresh the Oasis-Token, or switch StepFun to auto auth with username/password."
        case .environmentToken:
            "Refresh STEPFUN_TOKEN, or configure STEPFUN_USERNAME and STEPFUN_PASSWORD."
        case .cached, .login:
            "Refresh the StepFun credentials and try again."
        }
        if self.isExplicitCredentialRejection(lastFailure) {
            if let refreshTransientError, retry == nil || retry?.source == .environmentToken {
                throw refreshTransientError
            }
            throw ProviderFetchClassifiedError(
                kind: .authenticationExpired,
                message: "StepFun authentication failed: \(lastFailure.detailMessage). \(suffix)")
        }
        throw StepFunUsageError.apiError("\(lastFailure.detailMessage). \(suffix)")
    }

    private static func persistRecoveredToken(
        _ token: String,
        source: TokenSource,
        context: ProviderFetchContext) async
    {
        switch source {
        case .cached, .login:
            CookieHeaderCache.store(
                provider: .stepfun,
                scope: context.settings?.stepfun?.cacheScope,
                cookieHeader: token,
                sourceLabel: "refresh")
        case .manual, .environmentToken:
            if let accountID = context.selectedTokenAccountID, let updater = context.tokenAccountTokenUpdater {
                await updater(.stepfun, accountID, token)
            } else if source == .manual {
                await context.providerManualTokenUpdater?(.stepfun, token)
            }
        }
    }

    private static func isSuccessHTTPStatus(_ statusCode: Int?) -> Bool {
        guard let statusCode else { return false }
        return (200..<300).contains(statusCode)
    }

    private static func shouldAttemptRecovery(_ failure: StepFunStructuredUsageError) -> Bool {
        if self.isExplicitCredentialRejection(failure) || failure.httpStatusCode == 403 {
            return true
        }
        guard self.isSuccessHTTPStatus(failure.httpStatusCode) else { return false }
        if failure.providerCode == 403 {
            return true
        }
        guard case let .apiError(message) = failure.underlying else { return false }
        let lower = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("unauthorized") ||
            lower.contains("unauthenticated") ||
            lower.contains("invalid credentials") ||
            lower.contains("invalid token") ||
            lower.contains("token expired") ||
            lower.contains("expired token")
    }

    private static func isExplicitCredentialRejection(_ failure: StepFunStructuredUsageError) -> Bool {
        if failure.httpStatusCode == 401 {
            return true
        }
        return self.isSuccessHTTPStatus(failure.httpStatusCode) && failure.providerCode == 401
    }
}

// MARK: - Token Normalizer

public enum StepFunTokenNormalizer {
    /// Normalize a StepFun token value — extracts the Oasis-Token from a cookie header
    /// or returns the raw token value if it's not a cookie header.
    public static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.components(separatedBy: "Oasis-Token=")
        guard parts.count > 1 else { return trimmed }
        return parts[1].components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces)
    }
}
