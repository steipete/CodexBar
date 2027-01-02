import Foundation

public enum MiniMaxProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: true,
        usesRegion: true,
        environmentProjections: MiniMaxAPISettingsReader.apiTokenEnvironmentKeys.map { .apiKey($0) },
        tokenResolver: { kind, environment, _ in
            let token: String? = switch kind {
            case .primary: MiniMaxAPISettingsReader.apiToken(environment: environment)
            case .secondary: MiniMaxSettingsReader.cookieHeader(environment: environment)
            case .projectID: nil
            }
            guard let token else { return nil }
            return ProviderTokenResolution(token: token, source: .environment)
        },
        tokenAccountSupport: TokenAccountSupport(
            title: "Session tokens",
            subtitle: "Store multiple MiniMax Cookie headers.",
            placeholder: "Cookie: …",
            injection: .cookieHeader,
            requiresManualCookieSource: true,
            cookieName: nil,
            environmentKeysToScrub: MiniMaxAPISettingsReader.apiTokenEnvironmentKeys
                + MiniMaxSettingsReader.cookieHeaderKeys),
        diagnosticSummary: { _, _, environment, settings in
            let apiToken = MiniMaxAPISettingsReader.apiToken(environment: environment)
            let cookie = Self.cookieOverride(environment: environment, settings: settings?.minimax)?.cookieHeader
            let mode = MiniMaxAuthMode.resolve(apiToken: apiToken, cookieHeader: cookie)
            return ProviderDiagnosticAuthSummary(
                configured: mode != .none,
                modes: mode == .none ? [] : [mode.description])
        },
        configValidator: ProviderCredentialAdapter.regionValidator(
            displayName: "MiniMax",
            isValid: { MiniMaxAPIRegion(rawValue: $0) != nil }),
        missingCredentialMessage: { _ in MiniMaxAPISettingsError.missingToken.errorDescription },
        selectedAccountSourceModeResolver: { base, account, _ in account == nil ? base : .web })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .minimax,
            settingsSection: .init(
                MiniMaxProviderSettingsKey.self,
                cookieSettings: { settings in
                    CookieProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader)
                },
                credentialSettings: { context in
                    let settings = context.cookieSettings(for: .minimax)
                    let region = context.config?.sanitizedRegion
                        .flatMap(MiniMaxAPIRegion.init(rawValue:)) ?? .global
                    return MiniMaxProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader,
                        apiRegion: region)
                }),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .minimax,
                displayName: "MiniMax",
                sessionLabel: "Prompts",
                weeklyLabel: "Window",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show MiniMax usage",
                cliName: "minimax",
                defaultEnabled: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                sharePlanLabels: [
                    "free": "Free", "pro": "Pro", "plus": "Plus", "max": "Max", "ultra": "Ultra",
                    "minimax star": "MiniMax Star", "combo star": "Combo Star", "coding plan pro": "Coding Plan Pro",
                    "token plan pro": "Token Plan Pro", "token plan · tokenplanplus-年度会员": "Token Plan Plus",
                    "tokenplanplus-年度会员": "Token Plan Plus", "tokenplanmax-年度会员": "Token Plan Max",
                    "tokenplanultra-年度会员": "Token Plan Ultra",
                ],
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://platform.minimax.io/user-center/payment/coding-plan?cycle_type=3",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .minimax),
                iconResourceName: "ProviderIcon-minimax",
                color: ProviderColor(red: 254 / 255, green: 96 / 255, blue: 60 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x181E25),
                    ProviderColor(hex: 0x86909C),
                    ProviderColor(hex: 0xF7F8FA),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "MiniMax cost summary is not supported." }),
            presentation: ProviderUsagePresentation(
                costPresenter: { snapshot in
                    let style: ProviderCostMenuCardStyle = snapshot.providerCost?.period == "MiniMax points balance"
                        ? .pointsBalance
                        : .generic
                    return ProviderCostPresentation(menuCardStyle: style)
                },
                automaticSelectionPrioritizesExhaustedWindow: false,
                menuBarWindowResolver: { context in
                    guard context.metric == .automatic else { return .unhandled }
                    return .automaticCandidates([
                        context.snapshot.primary,
                        context.snapshot.secondary,
                        context.snapshot.tertiary,
                    ].compactMap(\.self))
                },
                optionalDetails: ProviderOptionalDetailsPresentation(
                    hiddenTitlesWithoutOptionalUsage: ["Billing history"],
                    costSummaryTitles: ["Billing history"])),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "minimax",
                aliases: ["mini-max"],
                versionDetector: nil,
                allowsBrowserCookieImport: { MiniMaxCodingPlanFetchStrategy.allowsBrowserCookieImport(runtime: .cli) },
                browserSupportExemption: { sourceMode, environment, settings in
                    if Self.cookieOverride(environment: environment ?? [:], settings: settings?.minimax) != nil {
                        return true
                    }
                    // Standard sk-api keys select the Coding Plan web strategy; other tokens use HTTPS directly.
                    guard sourceMode == .auto, let environment,
                          let token = MiniMaxAPISettingsReader.apiToken(environment: environment) else { return false }
                    return MiniMaxAPISettingsReader.apiKeyKind(token: token) != .standard
                }))
    }

    static func cookieOverride(
        environment: [String: String],
        settings: MiniMaxProviderSettings?) -> MiniMaxCookieOverride?
    {
        switch settings?.cookieSource ?? .auto {
        case .off: nil
        case .manual: MiniMaxCookieHeader.override(from: settings?.manualCookieHeader)
        case .auto: MiniMaxCookieHeader.override(from: MiniMaxSettingsReader.cookieHeader(environment: environment))
        }
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .web:
            return [MiniMaxCodingPlanFetchStrategy()]
        case .api:
            return [MiniMaxAPIFetchStrategy()]
        case .cli, .oauth, .statusline:
            return []
        case .auto:
            break
        }
        if MiniMaxAPIFetchStrategy.acceptsToken(in: context) {
            return [MiniMaxAPIFetchStrategy(), MiniMaxCodingPlanFetchStrategy()]
        }
        return [MiniMaxCodingPlanFetchStrategy()]
    }
}

struct MiniMaxAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "minimax.api"
    let kind: ProviderFetchKind = .apiToken

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        Self.acceptsToken(in: context)
    }

    static func acceptsToken(in context: ProviderFetchContext) -> Bool {
        guard let token = ProviderTokenResolver.token(for: .minimax, environment: context.env) else { return false }
        return MiniMaxAPISettingsReader.apiKeyKind(token: token) != .standard
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let apiToken = ProviderTokenResolver.token(for: .minimax, environment: context.env) else {
            throw MiniMaxAPISettingsError.missingToken
        }
        let region = context.settings?.minimax?.apiRegion ?? .global
        let usage = try await MiniMaxUsageFetcher.fetchUsage(
            apiToken: apiToken,
            region: region,
            classifyPermissionDenial: true)
        return self.makeResult(
            usage: usage.toUsageSnapshot(),
            sourceLabel: "api")
    }

    func shouldFallback(on error: Error, context _: ProviderFetchContext) -> Bool {
        if let classified = error as? ProviderFetchClassifiedError {
            return switch classified.kind {
            case .permissionDenied, .networkFailure, .providerUnavailable, .apiFailure, .parseFailure:
                true
            case .authenticationExpired, .missingCredential, .rateLimited:
                false
            }
        }
        guard let minimaxError = error as? MiniMaxUsageError else { return false }
        switch minimaxError {
        case .invalidCredentials:
            return true
        case let .apiError(message):
            return message.contains("HTTP 404")
        case .networkError, .parseFailed:
            return false
        }
    }
}

struct MiniMaxCodingPlanFetchStrategy: ProviderFetchStrategy {
    let id: String = "minimax.web"
    let kind: ProviderFetchKind = .web
    private static let log = CodexBarLog.logger(LogCategories.provider(.minimax, scope: "web"))
    #if os(macOS)
    private let sessionCandidatesLoader: @Sendable (BrowserDetection) -> AnySequence<MiniMaxCookieImporter.SessionInfo>

    init(
        sessionCandidatesLoader: @escaping @Sendable (BrowserDetection) -> AnySequence<
            MiniMaxCookieImporter.SessionInfo,
        > = { browserDetection in
            (try? MiniMaxCookieImporter.sessionCandidates(
                browserDetection: browserDetection)) ?? AnySequence([])
        })
    {
        self.sessionCandidatesLoader = sessionCandidatesLoader
    }
    #endif

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        if MiniMaxProviderDescriptor
            .cookieOverride(environment: context.env, settings: context.settings?.minimax) != nil
        {
            return true
        }
        guard (context.settings?.minimax?.cookieSource ?? .auto) == .auto else { return false }
        #if os(macOS)
        if let cached = CookieHeaderCache.load(provider: .minimax),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return true
        }
        guard Self.allowsBrowserCookieImport(context: context) else {
            return false
        }
        return MiniMaxCookieImporter.hasSession(browserDetection: context.browserDetection)
        #else
        return false
        #endif
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let fetchContext = FetchContext(
            region: context.settings?.minimax?.apiRegion ?? .global,
            environment: context.env,
            includeBillingHistory: context.includeOptionalUsage)
        if let override = MiniMaxProviderDescriptor.cookieOverride(
            environment: context.env,
            settings: context.settings?.minimax)
        {
            Self.log.debug("Using MiniMax cookie header from settings/env")
            let snapshot: MiniMaxUsageSnapshot
            do {
                snapshot = try await MiniMaxUsageFetcher.fetchUsage(
                    cookieHeader: override.cookieHeader,
                    authorizationToken: override.authorizationToken,
                    groupID: override.groupID,
                    region: fetchContext.region,
                    environment: fetchContext.environment,
                    includeBillingHistory: context.includeOptionalUsage,
                    classifyPermissionDenial: true)
            } catch let billingRejected as MiniMaxBillingRejectedError {
                Self.log.debug(
                    "MiniMax billing history rejected bearer (HTTP \(billingRejected.statusCode)), " +
                        "keeping coding plan quota")
                snapshot = billingRejected.snapshot
            }
            return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "web")
        }

        guard (context.settings?.minimax?.cookieSource ?? .auto) == .auto else {
            throw MiniMaxSettingsError.missingCookie
        }
        #if os(macOS)
        let tokenContext = Self.loadTokenContext(browserDetection: context.browserDetection)

        var lastError: Error = MiniMaxSettingsError.missingCookie
        if let cached = CookieHeaderCache.load(provider: .minimax),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            do {
                let snapshot = try await Self.attemptFetch(
                    cookieHeader: cached.cookieHeader,
                    sourceLabel: cached.sourceLabel,
                    tokenContext: tokenContext,
                    logLabel: "cached",
                    fetchContext: fetchContext)
                return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "web")
            } catch let billingRejected as MiniMaxBillingRejectedError {
                Self.log.debug(
                    "MiniMax billing rejected bearer for cached \(cached.sourceLabel) " +
                        "(HTTP \(billingRejected.statusCode)), keeping coding plan quota")
                return self.makeResult(usage: billingRejected.snapshot.toUsageSnapshot(), sourceLabel: "web")
            } catch {
                guard Self.shouldTryNextBrowser(for: error) else { throw error }
                lastError = error
                CookieHeaderCache.clear(provider: .minimax)
            }
        }

        guard Self.allowsBrowserCookieImport(context: context) else {
            throw lastError
        }
        let sessions = self.sessionCandidatesLoader(context.browserDetection)

        for session in sessions {
            do {
                let snapshot = try await Self.attemptFetch(
                    cookieHeader: session.cookieHeader,
                    sourceLabel: session.sourceLabel,
                    tokenContext: tokenContext,
                    logLabel: "",
                    fetchContext: fetchContext)
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: session.cookieHeader,
                    sourceLabel: session.sourceLabel)
                return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "web")
            } catch let billingRejected as MiniMaxBillingRejectedError {
                Self.log.debug(
                    "MiniMax billing rejected bearer from \(session.sourceLabel) " +
                        "(HTTP \(billingRejected.statusCode)), keeping coding plan quota")
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: session.cookieHeader,
                    sourceLabel: session.sourceLabel)
                return self.makeResult(usage: billingRejected.snapshot.toUsageSnapshot(), sourceLabel: "web")
            } catch {
                if Self.isCancellationError(error) { throw error }
                guard Self.shouldTryNextBrowser(for: error) else { throw error }
                lastError = error
                Self.log.debug("MiniMax cookies invalid from \(session.sourceLabel), trying next browser")
            }
        }
        throw lastError
        #else
        throw MiniMaxSettingsError.missingCookie
        #endif
    }

    static func allowsBrowserCookieImport(context: ProviderFetchContext) -> Bool {
        self.allowsBrowserCookieImport(runtime: context.runtime) &&
            (context.settings?.minimax?.cookieSource ?? .auto) == .auto
    }

    static func allowsBrowserCookieImport(runtime: ProviderRuntime) -> Bool {
        // The shared cookie gate keeps automatic app recovery noninteractive.
        runtime == .app
    }

    private struct TokenContext {
        let tokensByLabel: [String: [String]]
        let groupIDByLabel: [String: String]
    }

    private struct FetchContext {
        let region: MiniMaxAPIRegion
        @ProcessEnvironment private(set) var environment: [String: String]
        let includeBillingHistory: Bool
    }

    private static func normalizeStorageLabel(_ label: String) -> String {
        let suffixes = [" (Session Storage)", " (IndexedDB)"]
        for suffix in suffixes where label.hasSuffix(suffix) {
            return String(label.dropLast(suffix.count))
        }
        return label
    }

    private static func loadTokenContext(browserDetection: BrowserDetection) -> TokenContext {
        #if os(macOS)
        let (accessTokens, groupIDs) = MiniMaxLocalStorageImporter.importCredentials(
            browserDetection: browserDetection, logger: { Self.log.debug($0) })
        var tokensByLabel: [String: [String]] = [:]
        var groupIDByLabel: [String: String] = [:]
        for token in accessTokens {
            let normalized = Self.normalizeStorageLabel(token.sourceLabel)
            tokensByLabel[normalized, default: []].append(token.accessToken)
            if let groupID = token.groupID, groupIDByLabel[normalized] == nil {
                groupIDByLabel[normalized] = groupID
            }
        }
        for (label, groupID) in groupIDs {
            let normalized = Self.normalizeStorageLabel(label)
            if groupIDByLabel[normalized] == nil {
                groupIDByLabel[normalized] = groupID
            }
        }
        return TokenContext(tokensByLabel: tokensByLabel, groupIDByLabel: groupIDByLabel)
        #else
        _ = browserDetection
        return TokenContext(tokensByLabel: [:], groupIDByLabel: [:])
        #endif
    }

    private static func attemptFetch(
        cookieHeader: String,
        sourceLabel: String,
        tokenContext: TokenContext,
        logLabel: String,
        fetchContext: FetchContext) async throws -> MiniMaxUsageSnapshot
    {
        let normalizedLabel = Self.normalizeStorageLabel(sourceLabel)
        let tokenCandidates = tokenContext.tokensByLabel[normalizedLabel] ?? []
        let groupID = tokenContext.groupIDByLabel[normalizedLabel]
        let cookieToken = Self.cookieValue(named: "HERTZ-SESSION", in: cookieHeader)
        var attempts: [String?] = tokenCandidates.map(\.self)
        if let cookieToken, !tokenCandidates.contains(cookieToken) {
            attempts.append(cookieToken)
        }
        attempts.append(nil)

        let prefix = logLabel.isEmpty ? "" : "\(logLabel) "
        var lastError: Error = MiniMaxSettingsError.missingCookie
        var billingFallback: MiniMaxBillingRejectedError?
        for token in attempts {
            let tokenLabel: String = {
                guard let token else { return "" }
                if token == cookieToken {
                    return " + HERTZ-SESSION bearer"
                }
                return " + access token"
            }()
            Self.log.debug("Trying MiniMax \(prefix)cookies from \(sourceLabel)\(tokenLabel)")
            do {
                let snapshot = try await MiniMaxUsageFetcher.fetchUsage(
                    cookieHeader: cookieHeader,
                    authorizationToken: token,
                    groupID: groupID,
                    region: fetchContext.region,
                    environment: fetchContext.environment,
                    includeBillingHistory: fetchContext.includeBillingHistory,
                    classifyPermissionDenial: true)
                Self.log.debug("MiniMax \(prefix)cookies valid from \(sourceLabel)")
                return snapshot
            } catch let billingRejected as MiniMaxBillingRejectedError {
                if billingFallback == nil {
                    billingFallback = billingRejected
                }
                lastError = billingRejected
            } catch {
                if Self.isCancellationError(error) { throw error }
                guard Self.shouldTryNextBrowser(for: error) else {
                    if billingFallback != nil {
                        break
                    }
                    throw error
                }
                lastError = error
            }
        }
        if let billingFallback {
            throw billingFallback
        }
        throw lastError
    }

    private static func cookieValue(named name: String, in header: String) -> String? {
        let parts = header.split(separator: ";")
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("\(name.lowercased())=") else { continue }
            return String(trimmed.dropFirst(name.count + 1))
        }
        return nil
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if (error as? URLError)?.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private static func shouldTryNextBrowser(for error: Error) -> Bool {
        switch error {
        case MiniMaxUsageError.invalidCredentials, MiniMaxUsageError.parseFailed:
            true
        case let error as ProviderFetchClassifiedError where error.kind == .permissionDenied:
            true
        default:
            false
        }
    }
}
