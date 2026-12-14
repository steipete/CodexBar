import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches live billing data from `api.commandcode.ai` using either a better-auth session
/// cookie scraped from the user's browser or a Command Code API key.
public enum CommandCodeUsageFetcher {
    /// Browser sessions use the web app's `/internal` routes; API keys use the CLI's `/alpha` routes.
    enum Credential {
        case cookieHeader(String)
        case apiKey(String)

        var value: String {
            switch self {
            case let .cookieHeader(value), let .apiKey(value): value
            }
        }

        var pathPrefix: String {
            switch self {
            case .cookieHeader: "/internal"
            case .apiKey: "/alpha"
            }
        }
    }

    private static let log = CodexBarLog.logger(LogCategories.provider(.commandcode, scope: "usage"))
    private static let requestTimeoutSeconds: TimeInterval = 15
    private static let defaultAPIBase = URL(string: "https://api.commandcode.ai")!
    #if DEBUG
    /// Debug-only loopback endpoint for synthetic transport proof.
    static let apiURLEnvironmentKey = "COMMANDCODE_API_URL"
    #endif
    private static let creditsPath = "/billing/credits"
    private static let subscriptionsPath = "/billing/subscriptions"
    private static let webOrigin = "https://commandcode.ai"
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"

    @TaskLocal static var planCache: CommandCodePlanCache = .init()

    public static func fetchUsage(
        cookieHeader: String,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        now: Date = Date()) async throws -> CommandCodeUsageSnapshot
    {
        try await self.fetchUsage(
            credential: .cookieHeader(cookieHeader),
            transport: transport,
            now: now)
    }

    public static func fetchUsage(
        apiKey: String,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        now: Date = Date()) async throws -> CommandCodeUsageSnapshot
    {
        try await self.fetchUsage(
            credential: .apiKey(apiKey),
            transport: transport,
            now: now)
    }

    static func fetchUsage(
        credential: Credential,
        transport: any ProviderHTTPTransport,
        now: Date = Date(),
        subscriptionGrace: Duration = .seconds(2)) async throws -> CommandCodeUsageSnapshot
    {
        let (credits, subscription, subscriptionEnrichmentUnavailable) = try await self.fetchPayloads(
            credential: credential,
            transport: transport,
            subscriptionGrace: subscriptionGrace)

        let resolved = await self.resolveSubscription(
            subscription: subscription,
            enrichmentUnavailable: subscriptionEnrichmentUnavailable,
            credential: credential,
            now: now)

        return CommandCodeUsageSnapshot(
            monthlyCreditsRemaining: credits.monthlyCredits,
            purchasedCredits: credits.purchasedCredits,
            premiumMonthlyCredits: credits.premiumMonthlyCredits,
            opensourceMonthlyCredits: credits.opensourceMonthlyCredits,
            monthlyCreditsGranted: credits.monthlyCreditsGranted,
            fiveHourWindow: credits.fiveHourWindow,
            weeklyWindow: credits.weeklyWindow,
            plan: resolved.plan,
            billingPeriodEnd: resolved.periodEnd,
            subscriptionStatus: resolved.status,
            subscriptionEnrichmentUnavailable: subscriptionEnrichmentUnavailable,
            updatedAt: now)
    }

    /// Only the grant size and period are remembered. Spend and status belong to this refresh.
    private static func resolveSubscription(
        subscription: SubscriptionPayload?,
        enrichmentUnavailable: Bool,
        credential: Credential,
        now: Date) async -> (plan: CommandCodePlanCatalog.Plan?, periodEnd: Date?, status: String?)
    {
        let fingerprint = CookieHeaderCache.credentialFingerprint(credential.value)
        if enrichmentUnavailable {
            let remembered = await self.planCache.entry(fingerprint: fingerprint, now: now)
            if remembered != nil { Self.log.debug("Command Code monthly grant sized from the remembered plan") }
            return (remembered?.plan, remembered?.periodEnd, nil)
        }

        let plan = subscription.flatMap { CommandCodePlanCatalog.plan(forID: $0.planID) }
        if let plan {
            await self.planCache.store(
                plan: plan, periodEnd: subscription?.currentPeriodEnd, fingerprint: fingerprint, now: now)
        } else {
            // A free tier or unknown plan supersedes the remembered allowance.
            await self.planCache.clear(fingerprint: fingerprint, now: now)
        }
        let displayPlan = plan ?? subscription.map {
            CommandCodePlanCatalog.Plan(id: $0.planID, displayName: $0.planID, monthlyCreditsUSD: nil)
        }
        return (displayPlan, subscription?.currentPeriodEnd, subscription?.status)
    }

    private static func fetchPayloads(
        credential: Credential,
        transport: any ProviderHTTPTransport,
        subscriptionGrace: Duration) async throws -> (CreditsPayload, SubscriptionPayload?, Bool)
    {
        let subscriptionTask = Task<SubscriptionPayload?, Error> {
            let data = try await self.send(path: self.subscriptionsPath, credential: credential, transport: transport)
            return try self.parseSubscription(data: data)
        }
        let credits: CreditsPayload
        do {
            credits = try await withTaskCancellationHandler {
                let data = try await self.send(path: self.creditsPath, credential: credential, transport: transport)
                return try self.parseCredits(data: data)
            } onCancel: {
                subscriptionTask.cancel()
            }
            try Task.checkCancellation()
        } catch {
            subscriptionTask.cancel()
            throw error
        }
        let outcome = await BoundedTaskJoin(sourceTask: subscriptionTask).value(joinGrace: subscriptionGrace)
        if case .failure = outcome { subscriptionTask.cancel() }
        try Task.checkCancellation()
        switch outcome {
        case let .value(subscription):
            return (credits, subscription, false)
        case .timedOut:
            Self.log.warning("Command Code subscription enrichment timed out")
        case let .failure(error):
            Self.log.warning("Command Code subscription enrichment failed: \(error.localizedDescription)")
        }
        return (credits, nil, true)
    }

    // MARK: - Endpoints

    struct CreditsPayload {
        let monthlyCredits: Double
        let purchasedCredits: Double
        let premiumMonthlyCredits: Double
        let opensourceMonthlyCredits: Double
        let monthlyCreditsGranted: Double?
        let fiveHourWindow: RateWindow?
        let weeklyWindow: RateWindow?
    }

    struct SubscriptionPayload {
        let planID: String
        let status: String
        let currentPeriodEnd: Date?
    }

    static func apiBase(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        #if DEBUG
        guard let raw = environment[self.apiURLEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            let url = ProviderEndpointOverrideValidator().validatedURLAllowingLoopbackHTTP(raw),
            let host = url.host(percentEncoded: false)?.lowercased(),
            ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
            url.path.isEmpty || url.path == "/",
            url.query == nil,
            url.fragment == nil
        else {
            return self.defaultAPIBase
        }
        return url
        #else
        return self.defaultAPIBase
        #endif
    }

    private static func send(
        path: String,
        credential: Credential,
        transport: any ProviderHTTPTransport) async throws -> Data
    {
        let url = self.apiBase().appendingPathComponent(credential.pathPrefix + path)
        var request = URLRequest(url: url, timeoutInterval: self.requestTimeoutSeconds)
        switch credential {
        case let .cookieHeader(cookieHeader):
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            request.setValue(self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(self.webOrigin, forHTTPHeaderField: "Origin")
            request.setValue("\(self.webOrigin)/", forHTTPHeaderField: "Referer")
        case let .apiKey(apiKey):
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }

        let response: ProviderHTTPResponse
        do {
            response = try await transport.response(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            throw CommandCodeUsageError.networkError(error.localizedDescription)
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            if case .apiKey = credential { throw CommandCodeUsageError.invalidAPIKey }
            throw CommandCodeUsageError.invalidCredentials
        }
        guard (200..<300).contains(response.statusCode) else {
            Self.log.error("CommandCode \(url.path) → \(response.statusCode)")
            throw CommandCodeUsageError.apiError(response.statusCode)
        }
        return response.data
    }

    // MARK: - Parsing

    static func parseCredits(data: Data) throws -> CreditsPayload {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CommandCodeUsageError.parseFailed("Credits: invalid JSON")
        }
        guard let credits = root["credits"] as? [String: Any] else {
            throw CommandCodeUsageError.parseFailed("Credits: missing 'credits' object")
        }
        guard let monthly = self.double(from: credits["monthlyCredits"]) else {
            throw CommandCodeUsageError.parseFailed("Credits: missing monthlyCredits")
        }
        let windowLimits = (root["windowLimits"] as? [String: Any])
            ?? (credits["windowLimits"] as? [String: Any])
        return CreditsPayload(
            monthlyCredits: monthly,
            purchasedCredits: self.double(from: credits["purchasedCredits"]) ?? 0,
            premiumMonthlyCredits: self.double(from: credits["premiumMonthlyCredits"]) ?? 0,
            opensourceMonthlyCredits: self.double(from: credits["opensourceMonthlyCredits"]) ?? 0,
            monthlyCreditsGranted: self.double(from: credits["monthlyCreditsGranted"]),
            fiveHourWindow: self.rateWindow(
                from: windowLimits?["fiveHour"],
                windowMinutes: 5 * 60),
            weeklyWindow: self.rateWindow(
                from: windowLimits?["weekly"],
                windowMinutes: 7 * 24 * 60))
    }

    static func parseSubscription(data: Data) throws -> SubscriptionPayload? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CommandCodeUsageError.parseFailed("Subscriptions: invalid JSON")
        }
        // Only an explicit successful null response identifies the free tier. Failure envelopes are transient.
        guard let success = root["success"] as? Bool else {
            throw CommandCodeUsageError.parseFailed("Subscriptions: missing success flag")
        }
        guard success else {
            throw CommandCodeUsageError.parseFailed("Subscriptions: unsuccessful response")
        }
        guard let dataValue = root["data"] else {
            throw CommandCodeUsageError.parseFailed("Subscriptions: missing data")
        }
        if dataValue is NSNull {
            return nil
        }
        guard let data = dataValue as? [String: Any] else {
            throw CommandCodeUsageError.parseFailed("Subscriptions: invalid data")
        }
        guard let planID = data["planId"] as? String, !planID.isEmpty else {
            throw CommandCodeUsageError.parseFailed("Subscriptions: missing planId")
        }
        let status = (data["status"] as? String) ?? "unknown"
        let periodEnd = self.date(from: data["currentPeriodEnd"])
        return SubscriptionPayload(planID: planID, status: status, currentPeriodEnd: periodEnd)
    }

    private static func rateWindow(from value: Any?, windowMinutes: Int) -> RateWindow? {
        guard let limit = value as? [String: Any],
              let cap = self.double(from: limit["cap"]),
              cap > 0
        else {
            return nil
        }
        let used = self.double(from: limit["used"]) ?? 0
        return RateWindow(
            usedPercent: UsagePercent(used: used, limit: cap).displayClamped,
            windowMinutes: windowMinutes,
            resetsAt: self.date(from: limit["resetAt"]),
            resetDescription: nil)
    }

    // MARK: - Value coercion

    private static func double(from value: Any?) -> Double? {
        switch value {
        case let n as NSNumber:
            let d = n.doubleValue
            return d.isFinite ? d : nil
        case let s as String:
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(trimmed)
        default:
            return nil
        }
    }

    private static func date(from value: Any?) -> Date? {
        if let timestamp = self.double(from: value), timestamp > 0 {
            let seconds = timestamp > 10_000_000_000 ? timestamp / 1000 : timestamp
            return Date(timeIntervalSince1970: seconds)
        }
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return ISO8601DateParser.parse(trimmed)
    }
}
