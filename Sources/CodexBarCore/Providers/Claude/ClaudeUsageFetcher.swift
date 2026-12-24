import Foundation

public protocol ClaudeUsageFetching: Sendable {
    func loadLatestUsage(model: String) async throws -> ClaudeUsageSnapshot
    func debugRawProbe(model: String) async -> String
    func detectVersion() -> String?
}

public struct ClaudeUsageSnapshot: Sendable {
    public let primary: RateWindow?
    public let secondary: RateWindow?
    public let opus: RateWindow?
    public internal(set) var extraRateWindows: [NamedRateWindow]
    public internal(set) var providerCost: ProviderCostSnapshot?
    public let resetCredits: ClaudeRateLimitResetCreditsSnapshot?
    public let cloudCredits: ClaudeCloudCreditsSnapshot?
    public let duetCredit: ClaudeDuetCreditSnapshot?
    public let weeklyProductBreakdown: ClaudeWeeklyProductBreakdown?
    public let updatedAt: Date
    public internal(set) var accountEmail: String?
    public let accountOrganization: String?
    /// Verified principal and organization from the same credential that produced this usage.
    public internal(set) var accountID: String?
    public internal(set) var subscriptionMetadata: ClaudeSubscriptionMetadata?
    public let loginMethod: String?
    public let rawText: String?
    /// Present only when the credential used for this OAuth fetch matches the current Claude Keychain item.
    public let oauthKeychainPersistentRefHash: String?
    /// One-way, high-entropy ownership evidence derived from the exact credential used for this OAuth fetch.
    public let oauthHistoryOwnerIdentifier: String?
    /// The authority that owned the credential used for this OAuth fetch.
    public let oauthCredentialOwner: ClaudeOAuthCredentialOwner?
    /// True when a prompt-free comparison proved this credential differs from Claude Code's Keychain entry.
    public let oauthKeychainCredentialMismatch: Bool
    /// True when a prompt-free probe proved Claude Code has no Keychain credential.
    public let oauthKeychainCredentialAbsent: Bool
    /// True when a Claude CLI credential won routing but the prompt-free Keychain comparison was unavailable.
    public let oauthKeychainCredentialUnavailable: Bool

    public init(
        primary: RateWindow?,
        secondary: RateWindow?,
        opus: RateWindow?,
        extraRateWindows: [NamedRateWindow] = [],
        providerCost: ProviderCostSnapshot? = nil,
        resetCredits: ClaudeRateLimitResetCreditsSnapshot? = nil,
        cloudCredits: ClaudeCloudCreditsSnapshot? = nil,
        duetCredit: ClaudeDuetCreditSnapshot? = nil,
        weeklyProductBreakdown: ClaudeWeeklyProductBreakdown? = nil,
        updatedAt: Date,
        accountEmail: String?,
        accountOrganization: String?,
        loginMethod: String?,
        rawText: String?,
        oauthKeychainPersistentRefHash: String? = nil,
        oauthHistoryOwnerIdentifier: String? = nil,
        oauthCredentialOwner: ClaudeOAuthCredentialOwner? = nil,
        oauthKeychainCredentialMismatch: Bool = false,
        oauthKeychainCredentialAbsent: Bool = false,
        oauthKeychainCredentialUnavailable: Bool = false,
        accountID: String? = nil)
    {
        self.primary = primary
        self.secondary = secondary
        self.opus = opus
        self.extraRateWindows = extraRateWindows
        self.providerCost = providerCost
        self.resetCredits = resetCredits
        self.cloudCredits = cloudCredits
        self.duetCredit = duetCredit
        self.weeklyProductBreakdown = weeklyProductBreakdown
        self.updatedAt = updatedAt
        self.accountEmail = accountEmail
        self.accountOrganization = accountOrganization
        self.accountID = accountID
        self.loginMethod = loginMethod
        self.rawText = rawText
        self.oauthKeychainPersistentRefHash = oauthKeychainPersistentRefHash
        self.oauthHistoryOwnerIdentifier = oauthHistoryOwnerIdentifier
        self.oauthCredentialOwner = oauthCredentialOwner
        self.oauthKeychainCredentialMismatch = oauthKeychainCredentialMismatch
        self.oauthKeychainCredentialAbsent = oauthKeychainCredentialAbsent
        self.oauthKeychainCredentialUnavailable = oauthKeychainCredentialUnavailable
    }
}

public enum ClaudeUsageError: LocalizedError, Sendable, ProviderAuthenticationFailure {
    case claudeNotInstalled
    case signedOut
    case parseFailed(String)
    case oauthFailed(String)

    public static func isClaudeOAuthUsageRateLimit(_ error: Error) -> Bool {
        if let fetchError = error as? ClaudeOAuthFetchError,
           case .rateLimited = fetchError
        {
            return true
        }
        guard case let ClaudeUsageError.oauthFailed(message) = error else { return false }
        return ClaudeOAuthFetchError.isUsageRateLimitDescription(message)
    }

    public var errorDescription: String? {
        switch self {
        case .signedOut:
            "Claude Code is signed out. Run `claude auth login`."
        case .claudeNotInstalled:
            "Claude CLI is not installed. Install it from https://code.claude.com/docs/en/overview."
        case let .parseFailed(details):
            "Could not parse Claude usage: \(details)"
        case let .oauthFailed(details):
            details
        }
    }

    package var isAuthenticationFailure: Bool {
        // This legacy wrapper erases the type. Match only our own authentication messages.
        guard case let .oauthFailed(message) = self else { return false }
        return (message.hasPrefix("Claude OAuth token refresh failed:") &&
            ClaudeOAuthCredentialsError.isRejectedRefresh(message)) ||
            message == ClaudeOAuthFetchError.unauthorized.localizedDescription ||
            message == ClaudeOAuthCredentialsError.notFound.localizedDescription ||
            message == ClaudeOAuthCredentialsError.noRefreshToken.localizedDescription ||
            message.hasPrefix("Claude OAuth token expired") ||
            message.hasPrefix("Claude OAuth token is still unavailable after delegated Claude CLI refresh.")
    }
}

public struct ClaudeUsageFetcher: ClaudeUsageFetching, Sendable {
    private static let sessionWindowMinutes = 5 * 60
    private static let weeklyWindowMinutes = 7 * 24 * 60
    private static let cliAutoProbeTimeout: TimeInterval = 12
    private static let cliProbeTimeout: TimeInterval = 24
    private static let cliRetryProbeTimeout: TimeInterval = 60
    @ProcessEnvironment private var environment: [String: String]
    private let runtime: ProviderRuntime
    private let dataSource: ClaudeUsageDataSource
    private let oauthKeychainPromptCooldownEnabled: Bool
    private let safeCredentialSourcesOnly: Bool
    private let preserveInvalidOAuthCache: Bool
    private let allowBackgroundDelegatedRefresh: Bool
    private let useDesktopCookies: Bool
    private let useWebExtras: Bool
    private let manualCookieHeader: String?
    private let webOrganizationID: String?
    private let webExtrasTimeout: TimeInterval
    private let includePrepaidBalance: Bool
    private let includeAccountIdentity: Bool
    private let includeSubscriptionMetadata: Bool
    private let keepCLISessionsAlive: Bool
    private let browserDetection: BrowserDetection
    @TaskLocal static var displayProfileCache = ClaudeOAuthDisplayProfileCache()
    private static let log = CodexBarLog.logger(LogCategories.provider(.claude, scope: "usage"))
    private static var isClaudeOAuthFlowDebugEnabled: Bool {
        ProcessInfo.processInfo.environment["CODEXBAR_DEBUG_CLAUDE_OAUTH_FLOW"] == "1"
    }

    private struct ClaudeOAuthKeychainPromptPolicy {
        let mode: ClaudeOAuthKeychainPromptMode
        let interaction: ProviderInteraction

        var canRepairOnUserAction: Bool {
            self.interaction == .userInitiated && self.mode != .never
        }

        /// Respect the Keychain prompt cooldown for background operations to avoid spamming system dialogs.
        /// User actions (menu open / refresh / settings) are allowed to bypass the cooldown.
        var shouldRespectKeychainPromptCooldown: Bool {
            self.interaction != .userInitiated
        }

        var interactionLabel: String {
            self.interaction == .userInitiated ? "user" : "background"
        }
    }

    private static func currentClaudeOAuthInteractivePromptPolicy() -> ClaudeOAuthKeychainPromptPolicy {
        let policy = ClaudeOAuthKeychainPromptPolicy(
            mode: ClaudeOAuthKeychainPromptPreference.securityFrameworkFallbackMode(),
            interaction: ProviderInteractionContext.current)

        // User actions should be able to immediately retry a Security.framework fallback repair after a background
        // cooldown was recorded, even when /usr/bin/security is the primary reader.
        if policy.interaction == .userInitiated, ClaudeOAuthKeychainAccessGate.clearDenied() {
            Self.log.info("Claude OAuth keychain cooldown cleared by user action")
        }
        return policy
    }

    private func checkDelegatedRefreshPolicy() throws {
        // Delegated refresh honors the stored prompt mode even for the experimental security CLI reader.
        let mode = ClaudeOAuthKeychainPromptPreference.storedMode()
        let interaction = ProviderInteractionContext.current
        if mode == .never {
            throw ClaudeUsageError.oauthFailed("Delegated refresh is disabled by 'never' keychain policy.")
        }
        if mode == .onlyOnUserAction, interaction != .userInitiated, !self.allowBackgroundDelegatedRefresh {
            throw ClaudeUsageError.oauthFailed(
                "Claude OAuth token expired, but background repair is suppressed when Keychain prompt policy "
                    + "is set to only prompt on user action. Click Refresh in the CodexBar menu to retry.")
        }
    }

    #if DEBUG
    @TaskLocal static var loadOAuthCredentialsOverride: (@Sendable (
        [String: String],
        Bool,
        Bool) async throws -> ClaudeOAuthCredentials)?
    @TaskLocal static var fetchOAuthUsageOverride: (@Sendable (
        String,
        Bool) async throws -> OAuthUsageResponse)?
    @TaskLocal static var fetchOAuthProfileOverride: (@Sendable (String) async throws -> OAuthProfileResponse)?
    @TaskLocal static var delegatedRefreshAttemptOverride: (@Sendable (
        Date,
        TimeInterval,
        [String: String]) async -> ClaudeOAuthDelegatedRefreshCoordinator.Outcome)?
    #endif

    /// Creates a new ClaudeUsageFetcher.
    /// - Parameters:
    ///   - environment: Process environment (default: current process environment)
    ///   - dataSource: Usage data source (default: OAuth API).
    ///   - useWebExtras: If true, attempts to enrich usage with Claude web data (cookies).
    public init(
        browserDetection: BrowserDetection,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        runtime: ProviderRuntime = .app,
        dataSource: ClaudeUsageDataSource = .oauth,
        oauthKeychainPromptCooldownEnabled: Bool = false,
        oauthSafeCredentialSourcesOnly: Bool = false,
        preserveInvalidOAuthCache: Bool = false,
        allowBackgroundDelegatedRefresh: Bool = false,
        useDesktopCookies: Bool = false,
        useWebExtras: Bool = false,
        manualCookieHeader: String? = nil,
        webOrganizationID: String? = nil,
        webExtrasTimeout: TimeInterval = 15,
        includePrepaidBalance: Bool = false,
        includeAccountIdentity: Bool = false,
        includeSubscriptionMetadata: Bool = false,
        keepCLISessionsAlive: Bool = false)
    {
        self.environment = environment
        self.runtime = runtime
        self.dataSource = dataSource
        self.oauthKeychainPromptCooldownEnabled = oauthKeychainPromptCooldownEnabled
        self.safeCredentialSourcesOnly = oauthSafeCredentialSourcesOnly
        self.preserveInvalidOAuthCache = preserveInvalidOAuthCache
        self.allowBackgroundDelegatedRefresh = allowBackgroundDelegatedRefresh
        self.useDesktopCookies = useDesktopCookies
        self.useWebExtras = useWebExtras
        self.manualCookieHeader = manualCookieHeader
        self.webOrganizationID = webOrganizationID
        self.webExtrasTimeout = webExtrasTimeout
        self.includePrepaidBalance = includePrepaidBalance
        self.includeAccountIdentity = includeAccountIdentity
        self.includeSubscriptionMetadata = includeSubscriptionMetadata
        self.keepCLISessionsAlive = keepCLISessionsAlive
        self.browserDetection = browserDetection
    }

    private struct OAuthExecutor {
        let fetcher: ClaudeUsageFetcher
        private static let scopeRecoveryMessage =
            "Use a Claude Code sign-in token that includes 'user:profile'. "
                + "To use Web/CLI instead, remove any configured OAuth token override and switch Claude Source."

        func load() async throws -> ClaudeUsageSnapshot {
            do {
                let promptPolicy = ClaudeUsageFetcher.currentClaudeOAuthInteractivePromptPolicy()
                let credentialRecord = try await self.fetcher.loadOAuthCredentialRecord(policy: promptPolicy)
                return try await self.loadUsage(credentialRecord)
            } catch let error where ClaudeOAuthFetchError.isCancellation(error) ||
                error is ClaudeUsageError || error is ClaudeOAuthUnreadableCredentialsError
            {
                throw error
            } catch let error as ClaudeOAuthCredentialsError {
                switch error {
                case .refreshDelegatedToClaudeCLI:
                    return try await self.loadAfterDelegatedRefresh()
                // Metadata changes retain the same owner-CLI fallback as absence.
                case .notFound, .credentialsChanged, .mcpOAuthOnlyKeychain:
                    throw error
                default:
                    throw ClaudeUsageError.oauthFailed(error.localizedDescription)
                }
            } catch let error as ClaudeOAuthFetchError {
                if case .rateLimited = error {
                    throw ClaudeUsageError.oauthFailed(error.localizedDescription)
                }
                // Explicit OAuth is an authority boundary. Retain a credential that reached the
                // service but failed so a later retry cannot reinterpret it as absence and fall
                // through to the ambient CLI. Auto retains its existing invalidation behavior.
                if !self.fetcher.preserveInvalidOAuthCache {
                    ClaudeOAuthCredentialsStore.invalidateCache(environment: self.fetcher.environment)
                }
                if case let .serverError(statusCode, body) = error,
                   statusCode == 403,
                   body?.contains("user:profile") ?? false
                {
                    throw ClaudeUsageError.oauthFailed(
                        "Claude OAuth token does not meet scope requirement 'user:profile'. "
                            + Self.scopeRecoveryMessage)
                }
                let failure = ClaudeUsageError.oauthFailed(error.localizedDescription)
                if case let .networkError(underlyingError) = error {
                    throw ProviderTransportError.preservingIdentity(of: underlyingError, describedBy: failure)
                }
                throw failure
            } catch {
                throw ClaudeUsageError.oauthFailed(error.localizedDescription)
            }
        }

        private func loadAfterDelegatedRefresh() async throws -> ClaudeUsageSnapshot {
            guard self.fetcher.runtime == .app else {
                throw ClaudeUsageError.oauthFailed(
                    "Claude OAuth token expired. CodexBar CLI does not launch Claude to refresh credentials. "
                        + "Run `claude login`, then retry.")
            }

            try Task.checkCancellation()

            try self.fetcher.checkDelegatedRefreshPolicy()

            let delegatedResult = await ClaudeUsageFetcher.attemptDelegatedRefresh(
                environment: self.fetcher.environment)
            let delegatedOutcome = delegatedResult.outcome
            ClaudeUsageFetcher.log.info(
                "Claude OAuth delegated refresh attempted",
                metadata: [
                    "outcome": ClaudeUsageFetcher.delegatedRefreshOutcomeLabel(delegatedOutcome),
                    "unreadableAfterRefresh": "\(delegatedResult.isUnreadableAfterRefresh)",
                ])

            do {
                if self.fetcher.oauthKeychainPromptCooldownEnabled {
                    switch delegatedOutcome {
                    case .skippedByCooldown, .skippedByPromptPolicy, .cliUnavailable:
                        throw ClaudeUsageError.oauthFailed(
                            "Claude OAuth token expired; delegated refresh is unavailable (outcome="
                                + "\(ClaudeUsageFetcher.delegatedRefreshOutcomeLabel(delegatedOutcome))).")
                    case .attemptedSucceeded, .attemptedFailed:
                        break
                    }
                }

                try Task.checkCancellation()

                _ = ClaudeOAuthCredentialsStore.invalidateCacheIfCredentialsFileChanged(
                    environment: self.fetcher.environment)

                let didSyncSilently = delegatedOutcome == .attemptedSucceeded
                    && ClaudeOAuthCredentialsStore.syncFromClaudeKeychainWithoutPrompt(
                        now: Date(),
                        environment: self.fetcher.environment)

                let promptPolicy = ClaudeUsageFetcher.currentClaudeOAuthInteractivePromptPolicy()
                ClaudeUsageFetcher.logDeferredBackgroundDelegatedRecoveryIfNeeded(
                    delegatedOutcome: delegatedOutcome,
                    didSyncSilently: didSyncSilently,
                    policy: promptPolicy)
                func logRetry(_ message: String) {
                    guard ClaudeUsageFetcher.isClaudeOAuthFlowDebugEnabled else { return }
                    ClaudeUsageFetcher.log.debug(
                        message,
                        metadata: [
                            "cooldownEnabled": "\(self.fetcher.oauthKeychainPromptCooldownEnabled)",
                            "didSyncSilently": "\(didSyncSilently)",
                            "allowKeychainPrompt": "\(promptPolicy.canRepairOnUserAction)",
                            "delegatedOutcome": ClaudeUsageFetcher.delegatedRefreshOutcomeLabel(delegatedOutcome),
                            "interaction": promptPolicy.interactionLabel,
                            "promptMode": promptPolicy.mode.rawValue,
                            "promptPolicyApplicable": "true",
                        ])
                }

                logRetry("Claude OAuth credential load (post-delegation retry start)")
                let refreshedRecord = try await ProviderRefreshRequestContext.withNewRequest {
                    try await self.fetcher.loadOAuthCredentialRecord(policy: promptPolicy)
                }
                logRetry("Claude OAuth credential load (post-delegation retry)")

                return try await self.loadUsage(refreshedRecord)
            } catch let error where ClaudeOAuthFetchError.isCancellation(error) {
                throw error
            } catch let error as ClaudeOAuthCredentialsError
                where self.shouldPreserveOwnerCLIHandoff(error)
            {
                // Claude still owns the expired credential, and no attributable safe source changed after its
                // delegated refresh. Preserve the typed handoff so the app's explicit OAuth pipeline can fetch
                // usage through the credential-owning CLI instead of trapping the user on the stale cache. Keep
                // background recovery fail-closed so this handoff cannot introduce authentication UI.
                throw error
            } catch {
                ClaudeUsageFetcher.log.debug(
                    "Claude OAuth post-delegation retry failed",
                    metadata: ClaudeUsageFetcher.delegatedRetryFailureMetadata(
                        error: error,
                        oauthKeychainPromptCooldownEnabled: self.fetcher.oauthKeychainPromptCooldownEnabled,
                        delegatedOutcome: delegatedOutcome))
                throw ClaudeUsageFetcher.delegatedRefreshFailureError(
                    for: delegatedResult,
                    retryError: error)
            }
        }

        private func loadUsage(_ credentialRecord: ClaudeOAuthCredentialRecord) async throws -> ClaudeUsageSnapshot {
            let credentials = credentialRecord.credentials

            try self.validateRequiredOAuthScope(credentials)
            if !self.fetcher.includeAccountIdentity {
                _ = await ClaudeUsageFetcher.displayProfileCache.email(
                    accessToken: credentials.accessToken, fetch: ClaudeUsageFetcher.fetchOAuthProfile)
            }
            let usage = try await self.fetcher.fetchOAuthUsage(accessToken: credentials.accessToken)
            // History is scoped by the credential's one-way owner identifier. Do not compare the winning
            // credential with Claude Code's foreign Keychain item after a successful request.
            let snapshot = try ClaudeUsageFetcher.mapOAuthUsage(
                usage,
                credentials: credentials,
                oauthHistoryOwnerIdentifier: credentialRecord.historyOwnerIdentifier,
                oauthCredentialOwner: credentialRecord.owner,
                oauthKeychainCredentialUnavailable: credentialRecord.owner == .claudeCLI)
            return try await self.fetcher.enrichingOAuthSnapshot(snapshot, accessToken: credentials.accessToken)
        }

        private func validateRequiredOAuthScope(_ credentials: ClaudeOAuthCredentials) throws {
            guard credentials.scopes.contains("user:profile") else {
                let scopes = credentials.scopes.joined(separator: ", ")
                let detail = scopes.isEmpty
                    ? "Claude OAuth token missing 'user:profile' scope."
                    : "Claude OAuth token missing 'user:profile' scope (has: \(scopes))."
                throw ClaudeUsageError.oauthFailed(
                    detail + " " + Self.scopeRecoveryMessage)
            }
        }

        private func shouldPreserveOwnerCLIHandoff(_ error: ClaudeOAuthCredentialsError) -> Bool {
            #if os(macOS)
            guard case .refreshDelegatedToClaudeCLI = error else { return false }
            #if DEBUG
            // The credentials-only test loader cannot provide source/owner provenance. Only the real repository
            // can prove that this handoff came from an unchanged Claude-owned cache.
            guard ClaudeUsageFetcher.loadOAuthCredentialsOverride == nil else { return false }
            #endif
            return ProviderInteractionContext.current == .userInitiated
            #else
            return false
            #endif
        }
    }

    private struct StepExecutor {
        let fetcher: ClaudeUsageFetcher

        func executeAuto() async throws -> ClaudeUsageSnapshot {
            let plan = self.makeAutoFetchPlan()
            self.logAutoPlan(plan)

            let executionSteps = plan.executionSteps
            for (index, step) in executionSteps.enumerated() {
                do {
                    return try await self.execute(step.dataSource)
                } catch {
                    guard !Task.isCancelled, !ClaudeOAuthFetchError.isCancellation(error),
                          index + 1 < executionSteps.count else { throw error }
                    ClaudeUsageFetcher.log.debug(
                        "Claude planner step failed; falling back to next step",
                        metadata: [
                            "step": step.dataSource.rawValue,
                            "reason": step.inclusionReason.rawValue,
                            "errorType": String(describing: type(of: error)),
                        ])
                }
            }
            throw ClaudeUsageError.parseFailed("Claude planner produced no executable steps.")
        }

        private func makeAutoFetchPlan() -> ClaudeFetchPlan {
            let hasWebSession =
                if let header = self.fetcher.manualCookieHeader {
                    ClaudeWebAPIFetcher.hasSessionKey(cookieHeader: header)
                } else {
                    ClaudeWebAPIFetcher.hasSessionKey(browserDetection: self.fetcher.browserDetection)
                }
            let hasCLI = ClaudeCLIResolver.isAvailable(environment: self.fetcher.environment)
            return ClaudeSourcePlanner.resolve(input: ClaudeSourcePlanningInput(
                runtime: self.fetcher.runtime,
                selectedDataSource: .auto,
                webExtrasEnabled: self.fetcher.useWebExtras,
                hasWebSession: hasWebSession,
                hasCLI: hasCLI,
                // App Auto performs one real OAuth attempt; credential loading is execution, not planning.
                hasOAuthCredentials: self.fetcher.runtime == .app))
        }

        private func logAutoPlan(_ plan: ClaudeFetchPlan) {
            var metadata: [String: String] = [
                "plannerOrder": plan.orderLabel,
                "selected": plan.preferredStep?.dataSource.rawValue ?? "none",
                "noSourceAvailable": "\(plan.isNoSourceAvailable)",
                "webExtrasEnabled": "\(self.fetcher.useWebExtras)",
                "oauthReadStrategy": ClaudeOAuthKeychainReadStrategyPreference.current().rawValue,
            ]
            for (index, step) in plan.orderedSteps.enumerated() {
                metadata["step\(index)"] =
                    "\(step.dataSource.rawValue):\(step.inclusionReason.rawValue):\(step.isPlausiblyAvailable)"
            }
            ClaudeUsageFetcher.log.debug("Claude auto source planner", metadata: metadata)
        }

        func execute(_ source: ClaudeUsageDataSource) async throws -> ClaudeUsageSnapshot {
            switch source {
            case .api where self.fetcher.dataSource != .auto:
                throw ClaudeUsageError.parseFailed("Claude Admin API usage is handled by the provider descriptor.")
            case .api:
                throw ClaudeUsageError.parseFailed("Planner emitted invalid api execution step.")
            case .oauth:
                try await OAuthExecutor(fetcher: self.fetcher).load()
            case .web:
                try await self.fetcher.loadViaWebAPI()
            case .cli where self.fetcher.dataSource == .auto:
                try await self.loadViaAutoCLI()
            case .cli:
                try await self.loadViaCLIWithRetry(timeout: ClaudeUsageFetcher.cliProbeTimeout)
            case .auto:
                throw ClaudeUsageError.parseFailed("Planner emitted invalid auto execution step.")
            }
        }

        private func loadViaAutoCLI() async throws -> ClaudeUsageSnapshot {
            let binary = try self.fetcher.requiredCLIBinary()
            switch await ClaudeCLIAuthStatusProbe.authenticationStatus(
                binary: binary, environment: self.fetcher.environment)
            {
            case .loggedIn: break
            case .loggedOut: throw ClaudeUsageError.signedOut
            case .unavailable: throw ClaudeUsageError.parseFailed("Claude CLI sign-in status unavailable.")
            }
            return try await self.loadViaCLIWithRetry(timeout: ClaudeUsageFetcher.cliAutoProbeTimeout)
        }

        private func loadViaCLIWithRetry(timeout: TimeInterval) async throws -> ClaudeUsageSnapshot {
            do {
                return try await self.loadViaCLI(timeout: timeout)
            } catch {
                guard ClaudeUsageFetcher.isRetryableCLIProbeError(error) else { throw error }
                return try await self.loadViaCLI(timeout: ClaudeUsageFetcher.cliRetryProbeTimeout)
            }
        }

        private func loadViaCLI(timeout: TimeInterval) async throws -> ClaudeUsageSnapshot {
            if ClaudeCLIRateLimitGate.blockedUntil() != nil {
                throw ClaudeUsageError.parseFailed(ClaudeCLIRateLimitGate.message)
            }

            let snapshot: ClaudeUsageSnapshot
            do {
                snapshot = try await self.fetcher.loadViaPTY(timeout: timeout)
            } catch {
                try Self.checkCLIProbeFailure(error)
                guard Self.shouldTryDirectCLIUsage(after: error) else { throw error }
                let ptyError = error
                ClaudeUsageFetcher.log.debug(
                    "Claude PTY usage failed; trying direct usage",
                    metadata: ["error": error.localizedDescription])
                do {
                    snapshot = try await self.fetcher.loadViaDirectCLI(
                        timeout: Self.directCLIUsageTimeout(for: timeout))
                } catch let directError {
                    try Self.checkCLIProbeFailure(directError)
                    guard ClaudeStatusProbe.isSubscriptionQuotaUnavailableDescription(directError.localizedDescription)
                    else { throw ptyError }
                    throw directError
                }
            }
            ClaudeCLIRateLimitGate.recordSuccess()
            return try await self.fetcher.applyWebExtrasIfNeeded(to: snapshot)
        }

        private static func checkCLIProbeFailure(_ error: Error) throws {
            if error is CancellationError { throw error }
            if ClaudeUsageFetcher.isCLIRateLimitError(error) {
                ClaudeCLIRateLimitGate.recordRateLimit()
                throw error
            }
        }

        private static func directCLIUsageTimeout(for ptyTimeout: TimeInterval) -> TimeInterval {
            min(max(ptyTimeout / 3, 6), 8)
        }

        private static func shouldTryDirectCLIUsage(after error: Error) -> Bool {
            if case let ClaudeStatusProbeError.parseFailed(message) = error,
               message.lowercased().contains("could not load usage data")
            {
                return true
            }
            return ClaudeUsageFetcher.isRetryableCLIProbeError(error)
        }
    }
}

extension ClaudeUsageFetcher {
    // MARK: - Parsing helpers

    public static func parse(json: Data) -> ClaudeUsageSnapshot? {
        self.parse(json: json, now: .init())
    }

    package static func parse(json: Data, now: Date) -> ClaudeUsageSnapshot? {
        guard let output = String(data: json, encoding: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              obj["ok"] as? Bool != false else { return nil }

        func makeWindow(_ keys: [String], minutes windowMinutes: Int) -> RateWindow? {
            guard let dict = keys.lazy.compactMap({ obj[$0] as? [String: Any] }).first else { return nil }
            let pct = (dict["pct_used"] as? NSNumber)?.doubleValue ?? 0
            let resetText = dict["resets"] as? String
            return Self.cliWindow(used: pct, minutes: windowMinutes, reset: resetText, now: now)
        }

        let session = makeWindow(["session_5h"], minutes: Self.sessionWindowMinutes)
        let weekAll = makeWindow(["week_all_models", "week_all"], minutes: Self.weeklyWindowMinutes)
        let opusWindow = makeWindow(["week_sonnet", "week_sonnet_only", "week_opus"], minutes: Self.weeklyWindowMinutes)
        guard session != nil || weekAll != nil || opusWindow != nil else { return nil }

        func accountField(_ key: String) -> String? {
            let value = (obj[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        return ClaudeUsageSnapshot(
            primary: session,
            secondary: weekAll,
            opus: opusWindow,
            updatedAt: now,
            accountEmail: accountField("account_email"),
            accountOrganization: accountField("account_org"),
            loginMethod: (obj["login_method"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            rawText: output)
    }

    // MARK: - Public API

    public func detectVersion() -> String? {
        ProviderVersionDetector.claudeVersion(environment: self.environment)
    }

    public func debugRawProbe(model _: String = "sonnet") async -> String {
        do {
            let snap = try await self.loadViaPTY(timeout: Self.cliProbeTimeout)
            let opus = snap.opus?.remainingPercent ?? -1
            let email = snap.accountEmail ?? "nil"
            let org = snap.accountOrganization ?? "nil"
            let weekly = snap.secondary?.remainingPercent ?? -1
            let primary = snap.primary?.remainingPercent ?? -1
            return """
            session_left=\(primary) weekly_left=\(weekly)
            opus_left=\(opus) email \(email) org \(org)
            \(snap)
            """
        } catch {
            return "Probe failed: \(error)"
        }
    }

    public func loadLatestUsage(model _: String = "sonnet") async throws -> ClaudeUsageSnapshot {
        try await ClaudeWebSessionKeyImport.$desktopApp.withValue(self.useDesktopCookies) {
            let executor = StepExecutor(fetcher: self)
            if self.dataSource == .auto { return try await executor.executeAuto() }
            return try await executor.execute(self.dataSource)
        }
    }

    static func isRetryableCLIProbeError(_ error: Error) -> Bool {
        guard !(error is CancellationError), !self.isCLIAuthenticationError(error) else { return false }
        if case ClaudeStatusProbeError.timedOut = error { return true }
        if case let ClaudeStatusProbeError.parseFailed(message) = error {
            return message.lowercased().contains("still loading usage")
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("timed out") || message.contains("timeout")
    }

    /// The CLI reported a signed-out or unauthorized account, which only the user can fix.
    static func isCLIAuthenticationError(_ error: Error) -> Bool {
        if case ClaudeStatusProbeError.authenticationFailed = error { return true }
        return false
    }

    public static func isCLIRateLimitError(_ error: Error) -> Bool {
        ClaudeCLIRateLimitGate.isRateLimitError(error)
    }
}

extension ClaudeUsageFetcher {
    // MARK: - OAuth API path

    private static func logDeferredBackgroundDelegatedRecoveryIfNeeded(
        delegatedOutcome: ClaudeOAuthDelegatedRefreshCoordinator.Outcome,
        didSyncSilently: Bool,
        policy: ClaudeOAuthKeychainPromptPolicy)
    {
        guard delegatedOutcome == .attemptedSucceeded, !didSyncSilently, policy.mode == .onlyOnUserAction,
              policy.interaction == .background else { return }
        self.log.info(
            "Claude OAuth delegated refresh completed; background recovery deferred until user action",
            metadata: [
                "interaction": policy.interactionLabel,
                "promptMode": policy.mode.rawValue,
                "delegatedOutcome": self.delegatedRefreshOutcomeLabel(delegatedOutcome),
            ])
    }

    private func loadOAuthCredentialRecord(
        policy: ClaudeOAuthKeychainPromptPolicy) async throws -> ClaudeOAuthCredentialRecord
    {
        #if DEBUG
        if let override = Self.loadOAuthCredentialsOverride {
            return try await ClaudeOAuthCredentialRecord(
                credentials: override(
                    self.environment,
                    policy.canRepairOnUserAction,
                    policy.shouldRespectKeychainPromptCooldown),
                owner: .environment,
                source: .environment)
        }
        #endif
        return try await ClaudeOAuthCredentialsStore.loadRecordWithAutoRefresh(
            environment: self.environment,
            allowKeychainPrompt: policy.canRepairOnUserAction,
            respectKeychainPromptCooldown: policy.shouldRespectKeychainPromptCooldown,
            allowClaudeKeychainRepairWithoutPrompt: self.dataSource != .auto && !self.safeCredentialSourcesOnly,
            // Explicit OAuth is an authority boundary. Retain malformed safe credentials so a
            // retry remains terminal instead of turning corruption into ambient CLI fallback.
            clearInvalidCache: !self.preserveInvalidOAuthCache)
    }

    private func fetchOAuthUsage(accessToken: String) async throws -> OAuthUsageResponse {
        let detectClaudeVersion = self.runtime == .app
        #if DEBUG
        if let override = Self.fetchOAuthUsageOverride {
            return try await override(accessToken, detectClaudeVersion)
        }
        #endif
        return try await ClaudeOAuthUsageFetcher.fetchUsage(
            accessToken: accessToken,
            detectClaudeVersion: detectClaudeVersion,
            environment: self.environment)
    }

    private static func fetchOAuthProfile(accessToken: String) async throws -> OAuthProfileResponse {
        #if DEBUG
        if let override = fetchOAuthProfileOverride {
            return try await override(accessToken)
        }
        // Injected usage must never cause a real profile request in fixture tests.
        if self.fetchOAuthUsageOverride != nil { throw ClaudeOAuthFetchError.invalidResponse }
        #endif
        return try await ClaudeOAuthUsageFetcher.fetchProfile(accessToken: accessToken)
    }

    private func enrichingOAuthSnapshot(
        _ snapshot: ClaudeUsageSnapshot, accessToken: String) async throws -> ClaudeUsageSnapshot
    {
        let identified = try await self.appendingAccountIdentity(to: snapshot, accessToken: accessToken)
        var enriched = try await self.applyWebExtrasIfNeeded(to: identified, oauthAccessToken: accessToken)
        if self.includeSubscriptionMetadata, let cookie = self.manualCookieHeader,
           case let .available(metadata) = await ClaudeSubscriptionMetadataFetcher.fetch(
               cookieHeader: cookie, expectedOwnerID: enriched.accountID, oauthAccessToken: accessToken)
        {
            enriched.subscriptionMetadata = metadata
        }
        try Task.checkCancellation()
        return enriched
    }

    private func appendingAccountIdentity(
        to snapshot: ClaudeUsageSnapshot,
        accessToken: String) async throws -> ClaudeUsageSnapshot
    {
        guard self.includeAccountIdentity else {
            return await snapshot.withAccountIdentity(snapshot.accountID, email: Self.displayProfileCache.email(
                accessToken: accessToken, fetch: Self.fetchOAuthProfile))
        }
        do {
            let profile = try await Self.fetchOAuthProfile(accessToken: accessToken)
            try Task.checkCancellation()
            let owner = ClaudeVerifiedAccountOwner.ownerID(
                accountUUID: profile.accountUuid,
                email: profile.emailAddress,
                organizationUUID: profile.organizationUuid)
            return snapshot.withAccountIdentity(owner, email: profile.emailAddress)
        } catch {
            try Task.checkCancellation()
            if ClaudeOAuthFetchError.isCancellation(error) { throw error }
            // Optional identity failure must not invalidate successful usage or trigger credential repair.
            return snapshot
        }
    }

    private static func attemptDelegatedRefresh(
        now: Date = Date(),
        timeout: TimeInterval = 15,
        environment: [String: String] = ProcessInfo.processInfo.environment)
        async -> ClaudeOAuthDelegatedRefreshCoordinator.AttemptResult
    {
        #if DEBUG
        if let override = delegatedRefreshAttemptOverride {
            return await .init(override(now, timeout, environment))
        }
        #endif
        return await ClaudeOAuthDelegatedRefreshCoordinator.attemptDetailed(
            now: now,
            timeout: timeout,
            environment: environment)
    }

    private static func delegatedRetryFailureMetadata(
        error: Error,
        oauthKeychainPromptCooldownEnabled: Bool,
        delegatedOutcome: ClaudeOAuthDelegatedRefreshCoordinator.Outcome) -> [String: String]
    {
        var metadata: [String: String] = [
            "errorType": String(describing: type(of: error)),
            "cooldownEnabled": "\(oauthKeychainPromptCooldownEnabled)",
            "delegatedOutcome": Self.delegatedRefreshOutcomeLabel(delegatedOutcome),
        ]

        // Avoid `localizedDescription` here: some error types include server response bodies in their
        // `errorDescription`, which can leak potentially identifying information into logs.
        if let oauthError = error as? ClaudeOAuthFetchError {
            switch oauthError {
            case .unauthorized:
                metadata["oauthError"] = "unauthorized"
            case let .rateLimited(retryAfter):
                metadata["oauthError"] = "rateLimited"
                metadata["retryAfter"] = retryAfter.map { "\($0.timeIntervalSince1970)" } ?? "nil"
            case .invalidResponse:
                metadata["oauthError"] = "invalidResponse"
            case let .serverError(statusCode, body):
                metadata["oauthError"] = "serverError"
                metadata["httpStatus"] = "\(statusCode)"
                metadata["bodyLength"] = "\(body?.utf8.count ?? 0)"
            case let .networkError(underlying):
                metadata["oauthError"] = "networkError"
                metadata["underlyingType"] = String(describing: type(of: underlying))
            }
        }

        return metadata
    }

    private static func mapOAuthUsage(
        _ usage: OAuthUsageResponse,
        credentials: ClaudeOAuthCredentials,
        oauthHistoryOwnerIdentifier: String? = nil,
        oauthCredentialOwner: ClaudeOAuthCredentialOwner? = nil,
        oauthKeychainCredentialUnavailable: Bool = false) throws -> ClaudeUsageSnapshot
    {
        let oauthHistoryOwnerIdentifier = ClaudeOAuthCredentials.normalizedHistoryOwnerIdentifier(
            oauthHistoryOwnerIdentifier) ?? credentials.historyOwnerIdentifier

        func makeWindow(_ window: OAuthUsageWindow?, windowMinutes: Int = Self.weeklyWindowMinutes) -> RateWindow? {
            Self.apiWindow(
                window?.utilization,
                minutes: windowMinutes,
                reset: ISO8601DateParser.parse(window?.resetsAt))
        }

        let loginMethod = ClaudePlan.oauthLoginMethod(
            subscriptionType: credentials.subscriptionType,
            rateLimitTier: credentials.rateLimitTier)
        // Missing five-hour data stays absent; weekly quotas retain their own lanes.
        let primary = makeWindow(usage.fiveHour, windowMinutes: Self.sessionWindowMinutes)
        let weekly = makeWindow(usage.sevenDay) ?? makeWindow(usage.sevenDayOAuthApps)
        let modelSpecific = makeWindow(usage.sevenDaySonnet) ?? makeWindow(usage.sevenDayOpus)
        // Keep scoped limits first, including enforceable limits that report is_active=false.
        var extraRateWindows = ClaudeScopedWeeklyLimitMapper.extraRateWindows(
            from: usage.limits,
            resetDescription: Self.formatResetDate)
        if let routinesKey = usage.sevenDayRoutinesSourceKey {
            Self.log.debug("Claude OAuth extra usage key matched: routines=\(routinesKey)")
        }
        if let routines = makeWindow(usage.sevenDayRoutines) {
            extraRateWindows.append(NamedRateWindow(id: "claude-routines", title: "Daily Routines", window: routines))
        }
        let hasUsageWindow = primary != nil || weekly != nil || modelSpecific != nil
            || extraRateWindows.contains { $0.id.hasPrefix("claude-weekly-scoped-") && $0.usageKnown }
        let treatAsSpendLimit = !hasUsageWindow && usage.extraUsage?.isEnabled == true
        let providerCost = Self.oauthExtraUsageCost(
            usage.extraUsage,
            loginMethod: loginMethod,
            treatAsSpendLimit: treatAsSpendLimit)

        guard hasUsageWindow || providerCost?.spendLimitWindow != nil
            || (treatAsSpendLimit && usage.extraUsage?.monthlyLimit == nil && providerCost != nil)
        else {
            throw ClaudeUsageError.parseFailed("missing session data")
        }

        let updatedAt = Date()
        return ClaudeUsageSnapshot(
            primary: primary,
            secondary: weekly,
            opus: modelSpecific,
            extraRateWindows: extraRateWindows,
            providerCost: providerCost,
            resetCredits: usage.resetStatus?.snapshot(updatedAt: updatedAt),
            cloudCredits: usage.cloudCredits,
            weeklyProductBreakdown: usage.sevenDay?.utilization == nil ? nil : usage.weeklyProductBreakdown,
            updatedAt: updatedAt,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: loginMethod,
            rawText: nil,
            oauthHistoryOwnerIdentifier: oauthHistoryOwnerIdentifier,
            oauthCredentialOwner: oauthCredentialOwner,
            oauthKeychainCredentialUnavailable: oauthKeychainCredentialUnavailable)
    }

    private static func oauthExtraUsageCost(
        _ extra: OAuthExtraUsage?,
        loginMethod: String?,
        treatAsSpendLimit: Bool) -> ProviderCostSnapshot?
    {
        guard let extra, extra.isEnabled == true,
              let used = extra.usedCredits,
              let limit = extra.monthlyLimit ?? (treatAsSpendLimit ? 0 : nil)
        else { return nil }
        let currency = extra.currency?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = currency.flatMap { $0.isEmpty ? nil : $0 } ?? "USD"
        let isSpendLimit = treatAsSpendLimit || ClaudePlan.fromCompatibilityLoginMethod(loginMethod) == .enterprise
        // OAuth extra usage is always in cents, including Enterprise spend-only responses.
        return ProviderCostSnapshot(
            used: used / 100,
            limit: limit / 100,
            currencyCode: code,
            period: treatAsSpendLimit && extra.monthlyLimit == nil
                ? "This month" : (isSpendLimit ? "Spend limit" : "Monthly cap"),
            resetsAt: nil,
            updatedAt: Date())
    }

    private static func apiWindow(_ percent: Double?, minutes: Int, reset: Date?) -> RateWindow? {
        guard let percent else { return nil }
        return RateWindow(
            usedPercent: percent,
            windowMinutes: minutes,
            resetsAt: reset,
            resetDescription: reset.map(Self.formatResetDate))
    }

    // MARK: - Web API path (uses browser cookies)

    /// A missing Web session stays absent rather than becoming a synthetic 0% window.
    static func webPrimaryWindow(from webData: ClaudeWebAPIFetcher.WebUsageData) -> RateWindow? {
        self.apiWindow(webData.sessionPercentUsed, minutes: self.sessionWindowMinutes, reset: webData.sessionResetsAt)
    }

    /// The model-specific weekly window borrows the shared weekly reset only when it reports none of its own.
    static func webModelWindow(from webData: ClaudeWebAPIFetcher.WebUsageData) -> RateWindow? {
        self.apiWindow(
            webData.opusPercentUsed,
            minutes: self.weeklyWindowMinutes,
            reset: webData.opusResetsAt ?? webData.weeklyResetsAt)
    }

    private func fetchWebUsage(includeUsageDetails: Bool) async throws -> ClaudeWebAPIFetcher.WebUsageData {
        let log: (String) -> Void = { Self.log.debug($0) }
        if let header = self.manualCookieHeader {
            return try await ClaudeWebAPIFetcher.fetchUsage(
                cookieHeader: header,
                targetOrganizationID: self.webOrganizationID,
                includeUsageDetails: includeUsageDetails,
                includePrepaidBalance: self.includePrepaidBalance,
                logger: log)
        }
        return try await ClaudeWebAPIFetcher.fetchUsage(
            browserDetection: self.browserDetection,
            targetOrganizationID: self.webOrganizationID,
            includeUsageDetails: includeUsageDetails,
            includePrepaidBalance: self.includePrepaidBalance,
            logger: log)
    }

    private func loadViaWebAPI() async throws -> ClaudeUsageSnapshot {
        let webData = try await self.fetchWebUsage(includeUsageDetails: true)
        return ClaudeUsageSnapshot(
            primary: Self.webPrimaryWindow(from: webData),
            secondary: Self.apiWindow(
                webData.weeklyPercentUsed,
                minutes: Self.weeklyWindowMinutes,
                reset: webData.weeklyResetsAt),
            opus: Self.webModelWindow(from: webData),
            extraRateWindows: webData.extraRateWindows,
            providerCost: webData.extraUsageCost,
            resetCredits: webData.resetCredits,
            cloudCredits: webData.cloudCredits,
            duetCredit: webData.duetCredit,
            weeklyProductBreakdown: webData.weeklyProductBreakdown,
            updatedAt: Date(),
            accountEmail: webData.accountEmail,
            accountOrganization: webData.accountOrganization,
            loginMethod: webData.loginMethod,
            rawText: nil,
            accountID: self.includeAccountIdentity ? ClaudeVerifiedAccountOwner.ownerID(
                accountUUID: nil,
                email: webData.accountEmail,
                organizationUUID: webData.accountOrganizationID) : nil)
    }

    private static func formatResetDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d 'at' h:mma"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }

    // MARK: - PTY-based probe (no tmux)

    private func requiredCLIBinary() throws -> String {
        guard let path = ClaudeCLIResolver.resolvedBinaryPath(environment: self.environment) else {
            throw ClaudeUsageError.claudeNotInstalled
        }
        return path
    }

    private func loadViaPTY(timeout: TimeInterval) async throws -> ClaudeUsageSnapshot {
        let claudeBinary = try self.requiredCLIBinary()
        let probe = ClaudeStatusProbe(
            claudeBinary: claudeBinary,
            timeout: timeout,
            keepCLISessionsAlive: self.keepCLISessionsAlive,
            environment: self.environment)
        let snap = try await probe.fetch()

        return try Self.makeSnapshot(from: snap)
    }

    private func loadViaDirectCLI(timeout: TimeInterval) async throws -> ClaudeUsageSnapshot {
        let claudeBinary = try self.requiredCLIBinary()

        let workingDirectory = try ClaudeCLISession.isolatedProbeWorkingDirectoryURL()
        var environment = ClaudeCLISession.launchEnvironment(baseEnv: self.environment)
        environment["PWD"] = workingDirectory.path
        let launchEnvironment = environment
        let command = try await ClaudeCLISession.current.startDirectUsage {
            defer {
                ClaudeProbeSessionArtifactCleaner.cleanupProbeSessionArtifacts(
                    probeDirectory: workingDirectory,
                    environment: launchEnvironment)
            }

            return try await SubprocessRunner.run(
                binary: claudeBinary,
                arguments: ["--strict-mcp-config"] + ClaudeCLISession.probeSettingsArguments + ["/usage"],
                environment: launchEnvironment,
                timeout: timeout + TTYCommandRunner.exitGrace,
                standardInput: FileHandle.nullDevice,
                currentDirectoryURL: workingDirectory,
                label: "claude-direct-usage")
        }
        // Only the waiting ends early, also when the caller cancels: the command may be saving a renewed sign-in.
        let waiter = Task { try await command.value }
        let result: SubprocessResult
        switch await BoundedTaskJoin(sourceTask: waiter).value(joinGrace: .seconds(timeout)) {
        case let .value(value): result = value
        case let .failure(error): throw error
        case .timedOut: throw SubprocessRunnerError.timedOut("claude-direct-usage")
        }
        return try Self.makeSnapshot(from: ClaudeStatusProbe.parse(text: result.stdout))
    }

    private static func cliWindow(used: Double, minutes: Int, reset: String?, now: Date) -> RateWindow {
        RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: ClaudeStatusProbe.parseResetDate(
                from: reset,
                now: now,
                expectedWindow: TimeInterval(minutes * 60)),
            resetDescription: reset)
    }

    static func makeSnapshot(
        from snap: ClaudeStatusSnapshot,
        now: Date = .init()) throws -> ClaudeUsageSnapshot
    {
        let providerCost = snap.providerCost ?? {
            let rendered = ClaudeCLIScreen.render(snap.rawText, preservePlainReports: true)
            return ClaudeCLISpendCapParser.parse(ClaudeStatusProbe.trimToLatestUsagePanel(rendered) ?? rendered)
        }()
        guard snap.sessionPercentLeft != nil || snap.weeklyPercentLeft != nil || snap.opusPercentLeft != nil
            || snap.extraRateWindows.contains(where: { $0.usageKnown && !$0.window.isSyntheticPlaceholder })
            || providerCost != nil
        else {
            throw ClaudeUsageError.parseFailed("missing session data")
        }

        func window(_ left: Int?, reset: String?, minutes: Int) -> RateWindow? {
            guard let left else { return nil }
            return Self.cliWindow(
                used: max(0, min(100, 100 - Double(left))),
                minutes: minutes,
                reset: reset?.trimmingCharacters(in: .whitespacesAndNewlines),
                now: now)
        }

        return ClaudeUsageSnapshot(
            primary: window(
                snap.sessionPercentLeft,
                reset: snap.primaryResetDescription,
                minutes: Self.sessionWindowMinutes),
            secondary: window(
                snap.weeklyPercentLeft,
                reset: snap.secondaryResetDescription,
                minutes: Self.weeklyWindowMinutes),
            opus: window(snap.opusPercentLeft, reset: snap.opusResetDescription, minutes: Self.weeklyWindowMinutes),
            extraRateWindows: snap.extraRateWindows,
            providerCost: providerCost,
            updatedAt: now,
            accountEmail: snap.accountEmail,
            accountOrganization: snap.accountOrganization,
            loginMethod: snap.loginMethod,
            rawText: snap.rawText)
    }

    private struct WebExtrasCandidate: Sendable {
        let webData: ClaudeWebAPIFetcher.WebUsageData
        let oauthProfile: OAuthProfileResponse?
    }

    private func applyWebExtrasIfNeeded(
        to snapshot: ClaudeUsageSnapshot,
        oauthAccessToken: String? = nil) async throws -> ClaudeUsageSnapshot
    {
        guard self.useWebExtras || self.includePrepaidBalance,
              self.dataSource != .web,
              let timeout = ClaudeWebHTTPTransport.timeoutDuration(self.webExtrasTimeout) else { return snapshot }

        let sourceTask = Task<WebExtrasCandidate, Error> {
            let oauthProfile: OAuthProfileResponse? = if let oauthAccessToken {
                try await Self.fetchOAuthProfile(accessToken: oauthAccessToken)
            } else {
                nil
            }
            let webData = try await self.fetchWebUsage(includeUsageDetails: self.useWebExtras)
            return WebExtrasCandidate(webData: webData, oauthProfile: oauthProfile)
        }

        let race = BoundedTaskJoin(sourceTask: sourceTask)
        switch await race.value(joinGrace: timeout) {
        case let .value(candidate):
            try Task.checkCancellation()
            let snapshot = snapshot.withAccountIdentity(
                snapshot.accountID, email: candidate.oauthProfile?.emailAddress)
            let webData = candidate.webData
            guard Self.webExtrasAccountMatches(
                snapshot: snapshot,
                webData: webData,
                oauthProfile: candidate.oauthProfile)
            else {
                Self.log.debug("Claude web extras account did not match primary usage account")
                return snapshot
            }
            // Only merge usage/cost extras; keep identity fields from the primary data source.
            let mergedExtraRateWindows = self.useWebExtras
                ? Self.mergeExtraRateWindows(
                    primary: snapshot.extraRateWindows,
                    web: webData.extraRateWindows)
                : snapshot.extraRateWindows
            let mergedProviderCost = Self.mergeProviderCost(
                primary: snapshot.providerCost,
                web: webData.extraUsageCost,
                includeUsageDetails: self.useWebExtras)
            return snapshot.replacingWebExtras(
                extraRateWindows: mergedExtraRateWindows,
                providerCost: mergedProviderCost)
        case let .failure(error):
            try ClaudeWebHTTPTransport.checkCancellation(error)
            Self.log.debug("Claude web extras fetch failed: \(error.localizedDescription)")
        case .timedOut:
            try Task.checkCancellation()
            Self.log.debug("Claude web extras fetch timed out")
        }
        return snapshot
    }

    static func webExtrasAccountMatches(
        snapshot: ClaudeUsageSnapshot,
        webData: ClaudeWebAPIFetcher.WebUsageData,
        oauthProfile: OAuthProfileResponse?) -> Bool
    {
        let primaryEmail = Self.normalizedAccountField(oauthProfile?.emailAddress ?? snapshot.accountEmail)
        let webEmail = Self.normalizedAccountField(webData.accountEmail)
        if let primaryEmail, let webEmail, primaryEmail != webEmail {
            return false
        }

        let primaryOrganization = Self.normalizedAccountField(
            oauthProfile?.organizationUuid ?? snapshot.accountOrganization)
        let webOrganization = Self.normalizedAccountField(
            oauthProfile == nil ? webData.accountOrganization : webData.accountOrganizationID)
        if let primaryOrganization, let webOrganization, primaryOrganization != webOrganization {
            return false
        }

        let emailMatches = primaryEmail != nil && primaryEmail == webEmail
        let oauthOrganization = Self.normalizedAccountField(oauthProfile?.organizationUuid)
        let organizationMatches = oauthOrganization != nil && oauthOrganization == webOrganization
        return emailMatches || organizationMatches
    }

    private static func normalizedAccountField(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    static func mergeProviderCost(
        primary: ProviderCostSnapshot?,
        web: ProviderCostSnapshot?,
        includeUsageDetails: Bool = true) -> ProviderCostSnapshot?
    {
        guard let web else { return primary }
        guard let primary else {
            if includeUsageDetails { return web }
            guard let balance = web.balance else { return nil }
            return ProviderCostSnapshot(
                used: 0,
                limit: 0,
                currencyCode: web.currencyCode,
                period: web.period,
                balance: balance,
                updatedAt: web.updatedAt)
        }
        guard let balance = web.balance,
              primary.currencyCode.caseInsensitiveCompare(web.currencyCode) == .orderedSame
        else { return primary }
        return primary.replacing(balance: balance)
    }

    static func mergeExtraRateWindows(
        primary: [NamedRateWindow],
        web: [NamedRateWindow]) -> [NamedRateWindow]
    {
        guard !primary.isEmpty else { return web }
        guard !web.isEmpty else { return primary }

        let primaryScopedKeys = Set(primary.compactMap(self.scopedExtraRateWindowMergeKey))
        var seenIDs = Set(primary.map(\.id))
        guard !primaryScopedKeys.isEmpty else {
            return primary + web.filter { seenIDs.insert($0.id).inserted }
        }

        // Suppress a matching CLI title only when it identifies a single Web limit.
        let webKeys = web.map(self.scopedExtraRateWindowMergeKey)
        var matchingIDs: [String: Set<String>] = [:]
        for (window, key) in zip(web, webKeys) {
            if let key, primaryScopedKeys.contains(key) {
                matchingIDs[key, default: []].insert(window.id)
            }
        }
        var merged = primary
        for (window, key) in zip(web, webKeys) where seenIDs.insert(window.id).inserted {
            if let key, matchingIDs[key]?.count == 1 { continue }
            merged.append(window)
        }
        return merged
    }

    private static func scopedExtraRateWindowMergeKey(_ window: NamedRateWindow) -> String? {
        guard window.id.hasPrefix("claude-weekly-scoped-") else { return nil }

        let modelName = window.title.replacingOccurrences(
            of: #"\s+only\s*$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive])
        let normalizedName = String(modelName.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
        guard !normalizedName.isEmpty else { return nil }
        return normalizedName
    }
}

#if DEBUG
extension ClaudeUsageFetcher {
    public static func _mapOAuthUsageForTesting(
        _ data: Data,
        rateLimitTier: String? = nil,
        subscriptionType: String? = nil) throws -> ClaudeUsageSnapshot
    {
        let usage = try ClaudeOAuthUsageFetcher.decodeUsageResponse(data)
        let creds = ClaudeOAuthCredentials(
            accessToken: "test",
            refreshToken: nil,
            expiresAt: Date().addingTimeInterval(3600),
            scopes: [],
            rateLimitTier: rateLimitTier,
            subscriptionType: subscriptionType)
        return try Self.mapOAuthUsage(usage, credentials: creds)
    }
}
#endif
