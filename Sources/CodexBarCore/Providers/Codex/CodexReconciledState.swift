import Foundation

extension CodexUsageResponse {
    func creditsSnapshot(updatedAt: Date, includeCredits: Bool) -> CreditsSnapshot? {
        let balance = self.credits?.balance
        let creditLimit = self.resolvedIndividualLimit?.codexCreditLimitSnapshot(updatedAt: updatedAt)
        let creditsAvailable = self.credits.map { $0.hasCredits && !$0.unlimited }
        guard balance != nil || creditLimit != nil || creditsAvailable == true else { return nil }
        return CreditsSnapshot(
            remaining: balance ?? 0,
            events: [],
            updatedAt: updatedAt,
            codexCreditLimit: creditLimit,
            // A cap-only response omits the balance entirely; that placeholder zero is unread, not spent.
            balanceReadSucceeded: balance != nil,
            // Usage-only refreshes skip the workspace lookup, so a missing amount is not a failed balance read.
            creditsAvailable: includeCredits || balance != nil ? creditsAvailable : nil)
    }
}

public struct CodexReconciledState: Sendable {
    public let session: RateWindow?
    public let weekly: RateWindow?
    /// Named model-specific limits (e.g. Codex Spark) surfaced through `UsageSnapshot.extraRateWindows`.
    public let extraRateWindows: [NamedRateWindow]
    public let subscriptionExpiresAt: Date?
    public let subscriptionRenewsAt: Date?
    public let identity: ProviderIdentitySnapshot?
    /// Raw plan provenance observed by the fetch, when the winning source reported one.
    public let planObservation: ProviderPlanObservation?
    public let updatedAt: Date

    public init(
        session: RateWindow?,
        weekly: RateWindow?,
        extraRateWindows: [NamedRateWindow] = [],
        subscriptionExpiresAt: Date? = nil,
        subscriptionRenewsAt: Date? = nil,
        identity: ProviderIdentitySnapshot?,
        planObservation: ProviderPlanObservation? = nil,
        updatedAt: Date)
    {
        self.session = session
        self.weekly = weekly
        self.extraRateWindows = extraRateWindows
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.subscriptionRenewsAt = subscriptionRenewsAt
        self.identity = identity
        self.planObservation = planObservation
        self.updatedAt = updatedAt
    }

    public static func fromCLI(
        primary: RateWindow?,
        secondary: RateWindow?,
        identity: ProviderIdentitySnapshot?,
        planObservation: ProviderPlanObservation? = nil,
        updatedAt: Date = Date()) -> CodexReconciledState?
    {
        self.make(
            primary: primary,
            secondary: secondary,
            identity: identity,
            planObservation: planObservation,
            updatedAt: updatedAt)
    }

    public static func fromOAuth(
        response: CodexUsageResponse,
        credentials: CodexOAuthCredentials,
        updatedAt: Date = Date()) -> CodexReconciledState?
    {
        self.make(
            primary: self.makeWindow(response.rateLimit?.primaryWindow),
            secondary: self.makeWindow(response.rateLimit?.secondaryWindow),
            extraRateWindows: CodexAdditionalRateLimitMapper.extraRateWindows(
                from: response.additionalRateLimits,
                now: updatedAt),
            identity: self.oauthIdentity(response: response, credentials: credentials),
            planObservation: self.oauthPlanObservation(
                response: response,
                credentials: credentials,
                observedAt: updatedAt),
            updatedAt: updatedAt)
    }

    public static func fromPAT(
        response: CodexUsageResponse,
        whoami: CodexPATWhoami?,
        updatedAt: Date = Date()) -> CodexReconciledState?
    {
        self.make(
            primary: self.makeWindow(response.rateLimit?.primaryWindow),
            secondary: self.makeWindow(response.rateLimit?.secondaryWindow),
            extraRateWindows: CodexAdditionalRateLimitMapper.extraRateWindows(
                from: response.additionalRateLimits,
                now: updatedAt),
            identity: self.patIdentity(response: response, whoami: whoami),
            planObservation: self.patPlanObservation(
                response: response,
                whoami: whoami,
                observedAt: updatedAt),
            updatedAt: updatedAt)
    }

    public static func fromAttachedDashboard(
        snapshot: OpenAIDashboardSnapshot,
        provider: UsageProvider = .codex,
        accountEmail: String? = nil,
        accountPlan: String? = nil) -> CodexReconciledState?
    {
        let resolvedEmail = accountEmail ?? snapshot.signedInEmail
        let resolvedPlan = accountPlan ?? snapshot.accountPlan
        let identity = ProviderIdentitySnapshot(
            providerID: provider.instanceID,
            accountEmail: resolvedEmail,
            accountOrganization: nil,
            loginMethod: resolvedPlan)

        // The web dashboard plan mixes usage-API and page-scrape provenance, so it stays a display
        // value: leave planObservation nil instead of claiming an unverified source.
        return self.make(
            primary: snapshot.primaryLimit,
            secondary: snapshot.secondaryLimit,
            extraRateWindows: snapshot.extraRateWindows ?? [],
            subscriptionExpiresAt: snapshot.subscriptionExpiresAt,
            subscriptionRenewsAt: snapshot.subscriptionRenewsAt,
            identity: identity,
            updatedAt: snapshot.updatedAt)
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            primary: self.session,
            secondary: self.weekly,
            tertiary: nil,
            extraRateWindows: self.extraRateWindows.isEmpty ? nil : self.extraRateWindows,
            subscriptionExpiresAt: self.subscriptionExpiresAt,
            subscriptionRenewsAt: self.subscriptionRenewsAt,
            updatedAt: self.updatedAt,
            identity: self.identity,
            planObservation: self.planObservation)
    }

    public static func oauthIdentity(
        response: CodexUsageResponse,
        credentials: CodexOAuthCredentials) -> ProviderIdentitySnapshot
    {
        ProviderIdentitySnapshot(
            providerID: .codex,
            accountEmail: self.resolveAccountEmail(from: credentials),
            accountOrganization: nil,
            loginMethod: self.usageResponsePlan(response) ?? self.oauthClaimPlan(credentials))
    }

    public static func patIdentity(
        response: CodexUsageResponse,
        whoami: CodexPATWhoami?) -> ProviderIdentitySnapshot
    {
        ProviderIdentitySnapshot(
            providerID: .codex,
            accountEmail: whoami?.email,
            accountOrganization: nil,
            loginMethod: self.usageResponsePlan(response) ?? whoami?.planType)
    }

    /// The raw plan source chosen by OAuth resolution: the usage response first, then ID-token claims.
    public static func oauthPlanObservation(
        response: CodexUsageResponse,
        credentials: CodexOAuthCredentials,
        observedAt: Date) -> ProviderPlanObservation?
    {
        if let plan = self.usageResponsePlan(response) {
            return ProviderPlanObservation(rawPlan: plan, source: .usageResponse, observedAt: observedAt)
        }
        guard let plan = self.oauthClaimPlan(credentials) else { return nil }
        return ProviderPlanObservation(rawPlan: plan, source: .oauthClaims, observedAt: observedAt)
    }

    /// The raw plan source chosen by PAT resolution: the usage response first, then the whoami response.
    public static func patPlanObservation(
        response: CodexUsageResponse,
        whoami: CodexPATWhoami?,
        observedAt: Date) -> ProviderPlanObservation?
    {
        if let plan = self.usageResponsePlan(response) {
            return ProviderPlanObservation(rawPlan: plan, source: .usageResponse, observedAt: observedAt)
        }
        guard let plan = whoami?.planType else { return nil }
        return ProviderPlanObservation(rawPlan: plan, source: .patWhoami, observedAt: observedAt)
    }

    private static func make(
        primary: RateWindow?,
        secondary: RateWindow?,
        extraRateWindows: [NamedRateWindow] = [],
        subscriptionExpiresAt: Date? = nil,
        subscriptionRenewsAt: Date? = nil,
        identity: ProviderIdentitySnapshot?,
        planObservation: ProviderPlanObservation? = nil,
        updatedAt: Date) -> CodexReconciledState?
    {
        let normalized = CodexRateWindowNormalizer.normalize(primary: primary, secondary: secondary)
        // Extra windows are supplemental, so they never resurrect a snapshot on their own: keep the
        // existing primary/weekly gate to preserve current behavior when only extra limits are present.
        guard normalized.primary != nil || normalized.secondary != nil else {
            return nil
        }

        return CodexReconciledState(
            session: normalized.primary,
            weekly: normalized.secondary,
            extraRateWindows: extraRateWindows,
            subscriptionExpiresAt: subscriptionExpiresAt,
            subscriptionRenewsAt: subscriptionRenewsAt,
            identity: identity,
            planObservation: planObservation,
            updatedAt: updatedAt)
    }

    static func makeWindow(_ window: CodexUsageResponse.WindowSnapshot?) -> RateWindow? {
        guard let window else { return nil }
        let resetDate = Date(timeIntervalSince1970: TimeInterval(window.resetAt))
        let resetDescription = UsageFormatter.resetDescription(from: resetDate)
        return RateWindow(
            usedPercent: Double(window.usedPercent),
            windowMinutes: window.limitWindowSeconds / 60,
            resetsAt: resetDate,
            resetDescription: resetDescription)
    }

    private static func resolveAccountEmail(from credentials: CodexOAuthCredentials) -> String? {
        guard let idToken = credentials.idToken,
              let payload = UsageFetcher.parseJWT(idToken)
        else {
            return nil
        }

        let profileDict = payload["https://api.openai.com/profile"] as? [String: Any]
        let email = (payload["email"] as? String) ?? (profileDict?["email"] as? String)
        return email?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func usageResponsePlan(_ response: CodexUsageResponse) -> String? {
        guard let plan = response.planType?.rawValue, !plan.isEmpty else { return nil }
        return plan
    }

    private static func oauthClaimPlan(_ credentials: CodexOAuthCredentials) -> String? {
        guard let idToken = credentials.idToken,
              let payload = UsageFetcher.parseJWT(idToken)
        else {
            return nil
        }

        let authDict = payload["https://api.openai.com/auth"] as? [String: Any]
        let plan = (authDict?["chatgpt_plan_type"] as? String) ?? (payload["chatgpt_plan_type"] as? String)
        return plan?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
