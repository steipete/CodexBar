import Foundation
import SweetCookieKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ClaudeWebHTTPTransport {
    @TaskLocal static var callerDeadline: ContinuousClock.Instant?
    /// Secondary organization requests share a budget that leaves the successful primary result returnable.
    @TaskLocal static var fallbackDeadline: ContinuousClock.Instant?

    static func timeoutDuration(_ timeout: TimeInterval) -> Duration? {
        guard timeout.isFinite, timeout >= 0, timeout <= TimeInterval(Int64.max) else { return nil }
        return .seconds(timeout)
    }

    static func checkCancellation(_ error: Error) throws {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        }
    }

    static func response(
        for request: URLRequest,
        timeout: Duration? = nil,
        uncached: Bool = false) async throws -> ProviderHTTPResponse
    {
        var budget = timeout
        if let deadline = self.fallbackDeadline {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw URLError(.timedOut) }
            budget = min(budget ?? remaining, remaining)
        }
        let transport = self.transport(uncached: uncached)
        guard let budget else { return try await transport.response(for: request) }
        let source = Task { try await transport.response(for: request) }
        switch await BoundedTaskJoin(sourceTask: source).value(joinGrace: budget) {
        case let .value(response):
            try Task.checkCancellation()
            return response
        case let .failure(error): throw error
        case .timedOut:
            try Task.checkCancellation()
            throw URLError(.timedOut)
        }
    }

    #if DEBUG
    @TaskLocal static var overrideForTesting: (any ProviderHTTPTransport)?
    #endif

    static var current: any ProviderHTTPTransport {
        self.transport(uncached: false)
    }

    private static func transport(uncached: Bool) -> any ProviderHTTPTransport {
        #if DEBUG
        if let override = self.overrideForTesting { return override }
        #endif
        return uncached ? self.uncachedClient : ProviderHTTPClient.shared
    }

    // Usage responses carry grant identifiers in cedar_ember. Never store the raw body in URLCache.

    private static let uncachedClient: ProviderHTTPClient = {
        let configuration = ProviderHTTPClient.defaultConfiguration()
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return ProviderHTTPClient(session: ProviderHTTPClient.sharedSession(configuration: configuration))
    }()
}

enum ClaudeWebPrepaidCreditsRequest {
    private static let requestTimeout: Duration = .seconds(2)
    #if DEBUG
    @TaskLocal static var timeoutOverrideForTesting: Duration?
    #endif

    static var timeout: Duration {
        #if DEBUG
        self.timeoutOverrideForTesting ?? self.requestTimeout
        #else
        self.requestTimeout
        #endif
    }
}

enum ClaudeWebSessionKeyImport {
    @TaskLocal static var desktopApp = false
    #if DEBUG
    @TaskLocal static var overrideForTesting: ClaudeWebAPIFetcher.SessionKeyInfo?
    @TaskLocal static var browserOverrideForTesting:
        (@Sendable (Browser) throws -> ClaudeWebAPIFetcher.SessionKeyInfo?)?
    #endif
}

private enum ClaudeWebBrowserFetchSerialization {
    private static let gate = AsyncOperationGate()

    static func run<T>(_ operation: () async throws -> T) async throws -> T {
        let id = UUID()
        let acquired = await withTaskCancellationHandler {
            await self.gate.acquire(id: id)
        } onCancel: {
            Task { await self.gate.cancel(id: id) }
        }
        guard acquired else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            let value = try await operation()
            await self.gate.release(id: id)
            return value
        } catch {
            await self.gate.release(id: id)
            throw error
        }
    }
}

/// Fetches Claude usage data directly from the claude.ai API using browser session cookies.
///
/// This approach mirrors what Claude Usage Tracker does, but automatically extracts the session key
/// from browser cookies instead of requiring manual setup.
///
/// API endpoints used:
/// - `GET https://claude.ai/api/organizations` → get org UUID
/// - `GET https://claude.ai/api/organizations/{org_id}/usage` → usage percentages + reset times
/// - `GET https://claude.ai/api/organizations/{org_id}/prepaid/credits` → remaining Extra usage balance
public enum ClaudeWebAPIFetcher {
    private static let baseURL = "https://claude.ai/api"
    private static let maxProbeBytes = 200_000
    #if os(macOS)
    private static let cookieClient = BrowserCookieClient()
    static var cookieImportOrder: BrowserCookieImportOrder {
        // Desktop cookies are an explicit account choice, never a fallback to another browser account.
        ClaudeWebSessionKeyImport.desktopApp ? [.claudeDesktop] :
            (ProviderDefaults.metadata[.claude]?.browserCookieOrder ?? Browser.defaultImportOrder)
            .filter { $0 != .claudeDesktop }
    }
    #else
    private static let cookieImportOrder: BrowserCookieImportOrder = []
    #endif

    public struct OrganizationInfo: Sendable {
        public let id: String
        public let name: String?

        public init(id: String, name: String?) {
            self.id = id
            self.name = name
        }
    }

    public struct SessionKeyInfo: Sendable {
        public let key: String
        public let sourceLabel: String
        public let cookieCount: Int

        public init(key: String, sourceLabel: String, cookieCount: Int) {
            self.key = key
            self.sourceLabel = sourceLabel
            self.cookieCount = cookieCount
        }
    }

    public enum FetchError: LocalizedError, Sendable {
        case noSessionKeyFound
        case noDesktopSessionKeyFound
        case invalidSessionKey
        case notSupportedOnThisPlatform
        case networkError(Error)
        case invalidResponse
        case unauthorized
        case cloudflareChallenge
        case serverError(statusCode: Int)
        case noOrganization
        case organizationNotFound(String)

        public var errorDescription: String? {
            switch self {
            case .noSessionKeyFound:
                "No Claude session key found in browser cookies."
            case .noDesktopSessionKeyFound:
                "No readable Claude desktop session found. Sign in to Claude.app and check cookie access."
            case .invalidSessionKey:
                "Invalid Claude session key format."
            case .notSupportedOnThisPlatform:
                "Claude web fetching is only supported on macOS."
            case let .networkError(error):
                "Network error: \(error.localizedDescription)"
            case .invalidResponse:
                "Invalid response from Claude API."
            case .unauthorized:
                "Sign in to claude.ai (or refresh Claude cookies) to load usage data."
            case .cloudflareChallenge:
                "claude.ai is behind a Cloudflare challenge, often caused by VPN or datacenter networks. " +
                    "Re-authenticating will not help. Switch Claude Usage source to OAuth in Settings " +
                    "(Usage credits balance will be unavailable), or try a different network."
            case let .serverError(code):
                "Claude API error: HTTP \(code)"
            case .noOrganization:
                "No Claude organization found for this account."
            case let .organizationNotFound(id):
                "Claude organization '\(id)' was not found for this session."
            }
        }
    }

    /// Claude usage data from the API
    public struct WebUsageData: Sendable {
        public let sessionPercentUsed: Double?
        public let sessionResetsAt: Date?
        public let weeklyPercentUsed: Double?
        public let weeklyResetsAt: Date?
        public let opusPercentUsed: Double?
        public let extraRateWindows: [NamedRateWindow]
        public fileprivate(set) var extraUsageCost: ProviderCostSnapshot?
        public let resetCredits: ClaudeRateLimitResetCreditsSnapshot?
        public let cloudCredits: ClaudeCloudCreditsSnapshot?
        public let duetCredit: ClaudeDuetCreditSnapshot?
        public let weeklyProductBreakdown: ClaudeWeeklyProductBreakdown?
        public fileprivate(set) var accountOrganization: String?
        public fileprivate(set) var accountOrganizationID: String?
        public fileprivate(set) var accountEmail: String?
        public fileprivate(set) var loginMethod: String?
        public init(
            sessionPercentUsed: Double?,
            sessionResetsAt: Date?,
            weeklyPercentUsed: Double?,
            weeklyResetsAt: Date?,
            opusPercentUsed: Double?,
            extraRateWindows: [NamedRateWindow],
            extraUsageCost: ProviderCostSnapshot?,
            accountOrganization: String?,
            accountOrganizationID: String? = nil,
            accountEmail: String?,
            loginMethod: String?,
            resetCredits: ClaudeRateLimitResetCreditsSnapshot? = nil,
            cloudCredits: ClaudeCloudCreditsSnapshot? = nil,
            duetCredit: ClaudeDuetCreditSnapshot? = nil,
            weeklyProductBreakdown: ClaudeWeeklyProductBreakdown? = nil)
        {
            self.sessionPercentUsed = sessionPercentUsed
            self.sessionResetsAt = sessionResetsAt
            self.weeklyPercentUsed = weeklyPercentUsed
            self.weeklyResetsAt = weeklyResetsAt
            self.opusPercentUsed = opusPercentUsed
            self.extraRateWindows = extraRateWindows
            self.extraUsageCost = extraUsageCost
            self.accountOrganization = accountOrganization
            self.accountOrganizationID = accountOrganizationID
            self.accountEmail = accountEmail
            self.loginMethod = loginMethod
            self.resetCredits = resetCredits
            self.cloudCredits = cloudCredits
            self.duetCredit = duetCredit
            self.weeklyProductBreakdown = weeklyProductBreakdown
        }

        fileprivate var hasUsableUsage: Bool {
            self.sessionPercentUsed != nil
                || self.weeklyPercentUsed != nil
                || self.opusPercentUsed != nil
                || !self.extraRateWindows.isEmpty
                || self.extraUsageCost != nil
                || self.resetCredits != nil
                || self.cloudCredits != nil
                || (self.duetCredit.map { $0.deadline > Date() } ?? false)
                || self.weeklyProductBreakdown != nil
        }
    }

    public struct ProbeResult: Sendable {
        public let url: String
        public let statusCode: Int?
        public let contentType: String?
        public let topLevelKeys: [String]
        public let emails: [String]
        public let planHints: [String]
        public let notableFields: [String]
        public let bodyPreview: String?
    }

    private struct CachePersistence {
        let sourceLabel: String
        let expectedObservation: CookieHeaderCache.ConditionalMutationObservation
        let persistInitialSessionKey: Bool

        func persist(initialKey: String, renewedCookieHeader: String?, logger: (String) -> Void) {
            let initial = self.persistInitialSessionKey ? "sessionKey=\(initialKey)" : nil
            guard let cookieHeader = renewedCookieHeader ?? initial else { return }
            let stored = CookieHeaderCache.storeIfObservationCurrent(
                provider: .claude,
                expected: self.expectedObservation,
                cookieHeader: cookieHeader,
                sourceLabel: self.sourceLabel)
            if renewedCookieHeader != nil {
                logger(stored ? "Stored renewed Claude session key" : "Skipped renewal because the cache changed")
            }
        }
    }

    private struct FetchOptions {
        let targetOrganizationID: String?
        let includeUsageDetails: Bool
        let includePrepaidBalance: Bool
    }
}

extension ClaudeWebAPIFetcher {
    // MARK: - Public API

    /// Attempts to fetch Claude usage data using cookies extracted from browsers.
    /// Tries browser cookies using the standard import order.
    public static func fetchUsage(
        browserDetection: BrowserDetection,
        targetOrganizationID: String? = nil,
        includeUsageDetails: Bool = true,
        includePrepaidBalance: Bool = true,
        logger: ((String) -> Void)? = nil) async throws -> WebUsageData
    {
        #if os(macOS)
        try await ClaudeWebBrowserFetchSerialization.run {
            try await self.fetchUsageSerialized(
                browserDetection: browserDetection,
                options: FetchOptions(
                    targetOrganizationID: targetOrganizationID,
                    includeUsageDetails: includeUsageDetails,
                    includePrepaidBalance: includePrepaidBalance),
                logger: logger)
        }
        #else
        throw FetchError.notSupportedOnThisPlatform
        #endif
    }

    public static func fetchUsage(
        cookieHeader: String,
        targetOrganizationID: String? = nil,
        includeUsageDetails: Bool = true,
        includePrepaidBalance: Bool = true,
        logger: ((String) -> Void)? = nil) async throws -> WebUsageData
    {
        let log: (String) -> Void = { msg in logger?("[claude-web] \(msg)") }
        let sessionInfo = try self.sessionKeyInfo(cookieHeader: cookieHeader)
        log("Using manual session key (\(sessionInfo.cookieCount) cookies)")
        return try await self.fetchUsage(
            using: sessionInfo,
            targetOrganizationID: targetOrganizationID,
            includeUsageDetails: includeUsageDetails,
            includePrepaidBalance: includePrepaidBalance,
            logger: log)
    }

    public static func fetchUsage(
        using sessionKeyInfo: SessionKeyInfo,
        targetOrganizationID: String? = nil,
        includeUsageDetails: Bool = true,
        includePrepaidBalance: Bool = true,
        logger: ((String) -> Void)? = nil) async throws -> WebUsageData
    {
        try await self.fetchUsage(
            using: sessionKeyInfo,
            options: FetchOptions(
                targetOrganizationID: targetOrganizationID,
                includeUsageDetails: includeUsageDetails,
                includePrepaidBalance: includePrepaidBalance),
            logger: logger ?? { _ in })
    }

    private static func fetchUsage(
        using sessionKeyInfo: SessionKeyInfo,
        options: FetchOptions,
        logger log: @escaping (String) -> Void,
        cachePersistence: CachePersistence? = nil) async throws -> WebUsageData
    {
        let sessionKey = sessionKeyInfo.key
        let renewalTracker = ClaudeWebSessionKeyRenewalTracker(initialSessionKey: sessionKey)

        let candidates = try await fetchOrganizationCandidates(
            sessionKey: sessionKey,
            targetOrganizationID: options.targetOrganizationID,
            logger: log,
            renewalTracker: renewalTracker)
        var organization = candidates[0]
        let primary = try await self.fetchOrganizationUsage(
            orgId: organization.id,
            options: options,
            renewalTracker: renewalTracker,
            logger: log)
        var usage = primary.usage
        // Fetch once, then resolve the membership for whichever organization actually supplies usage.
        let accountData = try await fetchAccountData(logger: log, renewalTracker: renewalTracker)
        if !primary.rateLimited, !usage.hasUsableUsage, candidates.count > 1 {
            let now = ContinuousClock.now
            let deadline = min(
                now.advanced(by: .seconds(5)),
                ClaudeWebHTTPTransport.callerDeadline?.advanced(by: .milliseconds(-250))
                    ?? now.advanced(by: .seconds(5)))
            try await ClaudeWebHTTPTransport.$fallbackDeadline.withValue(deadline) {
                for candidate in candidates.dropFirst() {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { break }
                    do {
                        let next = try await self.fetchOrganizationUsage(
                            orgId: candidate.id,
                            options: options,
                            renewalTracker: renewalTracker,
                            logger: log)
                        if next.usage.hasUsableUsage {
                            organization = candidate
                            usage = next.usage
                            break
                        }
                        if next.rateLimited { break }
                    } catch {
                        try ClaudeWebHTTPTransport.checkCancellation(error)
                        if case FetchError.cloudflareChallenge = error { throw error }
                        if case FetchError.serverError(statusCode: 429) = error { break }
                        log("Skipped unavailable fallback organization")
                    }
                }
            }
        }
        if let accountData, let account = self.parseAccountInfo(accountData, orgId: organization.id) {
            usage.accountEmail = account.email
            usage.loginMethod = account.loginMethod
        }
        if usage.accountOrganization == nil { usage.accountOrganization = organization.name }
        cachePersistence?.persist(
            initialKey: sessionKey,
            renewedCookieHeader: renewalTracker.renewedCookieHeader,
            logger: log)
        try Task.checkCancellation()
        return usage
    }

    #if os(macOS)
    /// Probes a list of endpoints using the current claude.ai session cookies.
    /// - Parameters:
    ///   - endpoints: Absolute URLs or "/api/..." paths. Supports "{orgId}" placeholder.
    ///   - includePreview: When true, includes a truncated response preview in results.
    public static func probeEndpoints(
        _ endpoints: [String],
        browserDetection: BrowserDetection,
        includePreview: Bool = false,
        logger: ((String) -> Void)? = nil) async throws -> [ProbeResult]
    {
        let log: (String) -> Void = { msg in logger?("[claude-probe] \(msg)") }
        let sessionKey = try self.sessionKeyInfo(browserDetection: browserDetection, logger: log).key
        let organization = try? await fetchOrganizationCandidates(sessionKey: sessionKey, logger: log)[0]
        var results: [ProbeResult] = []
        results.reserveCapacity(endpoints.count)

        for path in endpoints {
            var endpoint = path
            if let orgId = organization?.id {
                endpoint = endpoint.replacingOccurrences(of: "{orgId}", with: orgId)
            }
            if endpoint.hasPrefix("/") { endpoint = "https://claude.ai\(endpoint)" }
            guard let url = URL(string: endpoint) else { continue }
            var request = self.jsonRequest(url: url, sessionKey: sessionKey)
            request.setValue("application/json, text/html;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 20

            do {
                let (data, response) = try await ClaudeWebHTTPTransport.current.data(for: request)
                results.append(Self.parseProbeBody(
                    data: data,
                    response: response as? HTTPURLResponse,
                    endpoint: endpoint,
                    includePreview: includePreview))
            } catch {
                results.append(ProbeResult(
                    url: endpoint,
                    statusCode: nil,
                    contentType: nil,
                    topLevelKeys: [],
                    emails: [],
                    planHints: [],
                    notableFields: [],
                    bodyPreview: "Error: \(error.localizedDescription)"))
            }
        }

        return results
    }
    #endif

    /// Checks if we can find a Claude session key in browser cookies without making API calls.
    public static func hasSessionKey(browserDetection: BrowserDetection, logger: ((String) -> Void)? = nil) -> Bool {
        #if os(macOS)
        if !ClaudeWebSessionKeyImport.desktopApp, let cached = CookieHeaderCache.load(provider: .claude),
           self.hasSessionKey(cookieHeader: cached.cookieHeader)
        {
            return true
        }
        return (try? self.sessionKeyInfo(browserDetection: browserDetection, logger: logger)) != nil
        #else
        return false
        #endif
    }

    public static func hasSessionKey(cookieHeader: String?) -> Bool {
        guard let cookieHeader else { return false }
        return (try? self.sessionKeyInfo(cookieHeader: cookieHeader)) != nil
    }

    public static func sessionKeyInfo(cookieHeader: String) throws -> SessionKeyInfo {
        let pairs = CookieHeaderNormalizer.pairs(from: cookieHeader)
        if let sessionKey = self.findSessionKey(in: pairs) {
            return SessionKeyInfo(
                key: sessionKey,
                sourceLabel: "Manual",
                cookieCount: pairs.count)
        }
        throw FetchError.noSessionKeyFound
    }

    // MARK: - Session Key Extraction

    #if os(macOS)
    public static func sessionKeyInfo(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) throws -> SessionKeyInfo
    {
        #if DEBUG
        if let override = ClaudeWebSessionKeyImport.overrideForTesting { return override }
        #endif
        let log: (String) -> Void = { msg in logger?(msg) }

        let cookieDomains = ["claude.ai"]

        return try KeychainAccessPreflight.withMemoizedGenericPasswordChecks {
            // Evaluate sources on demand so a successful preferred browser avoids later Keychain preflights.
            let installedBrowsers = Self.cookieImportOrder.lazyCookieImportCandidates(using: browserDetection)
            for browserSource in installedBrowsers {
                do {
                    #if DEBUG
                    if let override = ClaudeWebSessionKeyImport.browserOverrideForTesting {
                        if let sessionInfo = try override(browserSource) {
                            log("Found sessionKey in \(sessionInfo.sourceLabel)")
                            return sessionInfo
                        }
                        continue
                    }
                    #endif
                    let query = BrowserCookieQuery(domains: cookieDomains)
                    let sources = try Self.cookieClient.codexBarRecords(
                        matching: query,
                        in: browserSource,
                        logger: log)
                    for source in sources {
                        if let sessionKey = findSessionKey(in: source.records.map { record in
                            (name: record.name, value: record.value)
                        }) {
                            log("Found sessionKey in \(source.label)")
                            return SessionKeyInfo(
                                key: sessionKey,
                                sourceLabel: source.label,
                                cookieCount: source.records.count)
                        }
                    }
                } catch {
                    BrowserCookieAccessGate.recordIfNeeded(error)
                    log("\(browserSource.displayName) cookie load failed: \(error.localizedDescription)")
                }
            }

            throw ClaudeWebSessionKeyImport.desktopApp ? FetchError.noDesktopSessionKeyFound : .noSessionKeyFound
        }
    }
    #endif

    private static func findSessionKey(in cookies: [(name: String, value: String)]) -> String? {
        for cookie in cookies where cookie.name == "sessionKey" {
            let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Validate it looks like a Claude session key
            if value.hasPrefix("sk-ant-") {
                return value
            }
        }
        return nil
    }

    // MARK: - API Calls

    private static func fetchOrganizationUsage(
        orgId: String,
        options: FetchOptions,
        renewalTracker: ClaudeWebSessionKeyRenewalTracker,
        logger: @escaping (String) -> Void) async throws -> (usage: WebUsageData, rateLimited: Bool)
    {
        var usage = try await fetchUsageData(
            orgId: orgId,
            sessionKey: renewalTracker.sessionKey,
            logger: logger,
            renewalTracker: renewalTracker)
        usage.accountOrganizationID = orgId
        do {
            if options.includeUsageDetails,
               usage.extraUsageCost == nil,
               let data = try await self.fetchBillingData(
                   path: "\(orgId)/overage_spend_limit",
                   logLabel: "Overage",
                   timeout: .seconds(15),
                   renewalTracker: renewalTracker,
                   logger: logger)
            {
                usage.extraUsageCost = ClaudeWebExtraUsageCost.parseOverageSpendLimit(data)
            }
            if options.includePrepaidBalance,
               let data = try await self.fetchBillingData(
                   path: "\(orgId)/prepaid/credits",
                   logLabel: "Prepaid credits",
                   timeout: ClaudeWebPrepaidCreditsRequest.timeout,
                   renewalTracker: renewalTracker,
                   logger: logger),
               let balance = ClaudeWebExtraUsageCost.parsePrepaidBalance(data)
            {
                usage.extraUsageCost = ClaudeWebExtraUsageCost.applyingPrepaidBalance(
                    balance,
                    to: usage.extraUsageCost)
            }
        } catch FetchError.serverError(statusCode: 429) {
            // Stop billing and organization probes without discarding this organization's response.
            return (usage, true)
        }
        return (usage, false)
    }

    private static func jsonRequest(url: URL, sessionKey: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("sessionKey=\(sessionKey)", forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        return request
    }

    private static func fetchBillingData(
        path: String,
        logLabel: String,
        timeout: Duration,
        renewalTracker: ClaudeWebSessionKeyRenewalTracker,
        logger: (String) -> Void) async throws -> Data?
    {
        guard let url = URL(string: "\(baseURL)/organizations/\(path)") else { return nil }
        let request = self.jsonRequest(url: url, sessionKey: renewalTracker.sessionKey)

        do {
            let payload = try await ClaudeWebHTTPTransport.response(for: request, timeout: timeout)
            renewalTracker.observe(response: payload.response)
            logger("\(logLabel) API status: \(payload.statusCode)")
            if payload.statusCode == 200 { return payload.data }
            if payload.statusCode == 429 { throw FetchError.serverError(statusCode: 429) }
            if ClaudeWebHTTPTransport.fallbackDeadline != nil {
                let error = self.fetchError(response: payload.response, data: payload.data)
                if case .cloudflareChallenge = error { throw error }
            }
            return nil
        } catch {
            try ClaudeWebHTTPTransport.checkCancellation(error)
            if case FetchError.cloudflareChallenge = error { throw error }
            if case FetchError.serverError(statusCode: 429) = error { throw error }
            // Optional billing timeouts must not discard quotas already recovered from this organization.
            return nil
        }
    }

    private static func fetchOrganizationCandidates(
        sessionKey: String,
        targetOrganizationID: String? = nil,
        logger: ((String) -> Void)? = nil,
        renewalTracker: ClaudeWebSessionKeyRenewalTracker? = nil) async throws -> [OrganizationInfo]
    {
        let url = URL(string: "\(baseURL)/organizations")!
        let request = self.jsonRequest(url: url, sessionKey: sessionKey)

        let (data, response) = try await ClaudeWebHTTPTransport.current.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw FetchError.invalidResponse
        }
        renewalTracker?.observe(response: httpResponse)

        logger?("Organizations API status: \(httpResponse.statusCode)")

        if httpResponse.statusCode == 200 {
            return try self.parseOrganizationCandidates(data, targetOrganizationID: targetOrganizationID)
        }
        throw self.fetchError(response: httpResponse, data: data)
    }

    private static func fetchUsageData(
        orgId: String,
        sessionKey: String,
        logger: @escaping (String) -> Void,
        renewalTracker: ClaudeWebSessionKeyRenewalTracker) async throws -> WebUsageData
    {
        /// `cedar_ember=1` asks this usage response to include limit-reset grants in a `cedar_ember` block.
        func requestUsage(includeResets: Bool) async throws -> ProviderHTTPResponse {
            let query = includeResets ? "?cedar_ember=1" : ""
            let url = URL(string: "\(baseURL)/organizations/\(orgId)/usage\(query)")!
            let request = self.jsonRequest(url: url, sessionKey: sessionKey)
            let result = try await ClaudeWebHTTPTransport.response(for: request, uncached: true)
            renewalTracker.observe(response: result.response)
            let suffix = includeResets ? "" : " without reset opt-in"
            logger("Usage API status\(suffix): \(result.statusCode)")
            return result
        }

        // Retry once without the opt-in, except for expired sessions, rate limits and challenges.
        var result = try await requestUsage(includeResets: true)
        switch result.statusCode {
        case 200, 401, 429: break
        case 403 where self.isCloudflareChallenge(response: result.response, data: result.data): break
        default: result = try await requestUsage(includeResets: false)
        }

        guard result.statusCode == 200 else {
            throw self.fetchError(response: result.response, data: result.data)
        }
        return try self.parseUsageResponse(result.data, logger: logger)
    }

    private static func fetchError(response: HTTPURLResponse, data: Data) -> FetchError {
        switch response.statusCode {
        case 403 where self.isCloudflareChallenge(response: response, data: data):
            .cloudflareChallenge
        case 401, 403:
            .unauthorized
        default:
            .serverError(statusCode: response.statusCode)
        }
    }

    private static func isCloudflareChallenge(response: HTTPURLResponse, data: Data) -> Bool {
        if response.value(forHTTPHeaderField: "cf-mitigated")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("challenge") == .orderedSame
        {
            return true
        }

        guard let bodyPrefix = String(bytes: data.prefix(64 * 1024), encoding: .utf8) else { return false }
        return bodyPrefix.localizedCaseInsensitiveContains("Just a moment")
    }

    static func parseUsageResponse(_ data: Data, logger: ((String) -> Void)? = nil) throws -> WebUsageData {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse
        }

        let session = json["five_hour"] as? [String: Any]
        let weekly = json["seven_day"] as? [String: Any]
        // A present Sonnet object takes precedence even when it lacks a utilization.
        let model = json["seven_day_sonnet"] as? [String: Any] ?? json["seven_day_opus"] as? [String: Any]
        let extraRateParse = ClaudeWebExtraRateWindowParser.parse(from: json)
        if let sourceKey = extraRateParse.routineKey {
            logger?("Usage API extra window key matched: routines=\(sourceKey)")
        }
        let extraUsageCost = ClaudeWebExtraUsageCost.parse(from: json["extra_usage"])
        let resetCredits = Self.parseResetCredits(from: json["cedar_ember"])

        return WebUsageData(
            sessionPercentUsed: Self.numericValue(from: session?["utilization"]),
            sessionResetsAt: ISO8601DateParser.parse(session?["resets_at"] as? String),
            weeklyPercentUsed: Self.numericValue(from: weekly?["utilization"]),
            weeklyResetsAt: ISO8601DateParser.parse(weekly?["resets_at"] as? String),
            opusPercentUsed: Self.numericValue(from: model?["utilization"]),
            extraRateWindows: extraRateParse.windows,
            extraUsageCost: extraUsageCost,
            accountOrganization: nil,
            accountEmail: nil,
            loginMethod: nil,
            resetCredits: resetCredits,
            cloudCredits: ClaudeCloudCreditsSnapshot.parse(json["iguana_necktie"]),
            duetCredit: ClaudeDuetCreditSnapshot.parse(json["maple_sundial"]),
            weeklyProductBreakdown: ClaudeWeeklyProductBreakdown.parse(json["seven_day_breakdown"]))
    }

    /// Reuse the typed decoders for optional blocks without failing the surrounding usage response.
    static func usageBlockData(_ value: Any?) -> Data? {
        guard let object = value as? [String: Any], JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object)
    }

    /// Anything unreadable in the `cedar_ember` block yields no inventory and leaves the usage windows intact.
    private static func parseResetCredits(from value: Any?) -> ClaudeRateLimitResetCreditsSnapshot? {
        guard let block = value as? [String: Any],
              (block["grants"] as? [Any])?.count ?? 0 <= ClaudeLimitResetStatusResponse.maximumGrantRecords,
              let data = self.usageBlockData(block),
              let status = try? JSONDecoder().decode(ClaudeLimitResetStatusResponse.self, from: data)
        else { return nil }
        return status.snapshot(updatedAt: Date())
    }

    fileprivate static func numericValue(from value: Any?) -> Double? {
        (value as? Int).map(Double.init) ?? value as? Double
    }

    static func parseOrganizationCandidates(
        _ data: Data,
        targetOrganizationID: String? = nil) throws -> [OrganizationInfo]
    {
        guard let organizations = try? JSONDecoder().decode([ClaudeWebOrganizationResponse].self, from: data) else {
            throw FetchError.invalidResponse
        }
        if let target = targetOrganizationID?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            guard let selected = organizations.first(where: { $0.uuid == target }) else {
                throw FetchError.organizationNotFound(target)
            }
            return [self.organizationInfo(from: selected)]
        }
        guard let first = organizations.first else { throw FetchError.noOrganization }
        var chat: [ClaudeWebOrganizationResponse] = []
        var other: [ClaudeWebOrganizationResponse] = []
        for organization in organizations {
            let capabilities = organization.capabilities?.map { $0.lowercased() } ?? []
            if capabilities.contains("chat") {
                chat.append(organization)
            } else if !capabilities.contains("api") {
                other.append(organization)
            }
        }
        let eligible = chat + other
        var seen = Set<String>()
        return (eligible.isEmpty ? [first] : eligible)
            .filter { seen.insert($0.uuid).inserted }.prefix(5).map { self.organizationInfo(from: $0) }
    }

    private static func organizationInfo(from selected: ClaudeWebOrganizationResponse) -> OrganizationInfo {
        let name = selected.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return OrganizationInfo(id: selected.uuid, name: name?.isEmpty == false ? name : nil)
    }

    public struct WebAccountInfo: Sendable {
        public let email: String?
        public let loginMethod: String?

        public init(email: String?, loginMethod: String?) {
            self.email = email
            self.loginMethod = loginMethod
        }
    }

    private struct AccountResponse: Decodable {
        let emailAddress: String?
        let memberships: [Membership]?

        enum CodingKeys: String, CodingKey {
            case emailAddress = "email_address"
            case memberships
        }

        struct Membership: Decodable {
            let organization: Organization
            let seatTier: String?

            enum CodingKeys: String, CodingKey {
                case organization
                case seatTier = "seat_tier"
            }

            struct Organization: Decodable {
                let uuid: String?
                let name: String?
                let rateLimitTier: String?
                let billingType: String?

                enum CodingKeys: String, CodingKey {
                    case uuid
                    case name
                    case rateLimitTier = "rate_limit_tier"
                    case billingType = "billing_type"
                }
            }
        }
    }

    private static func fetchAccountData(
        logger: (String) -> Void,
        renewalTracker: ClaudeWebSessionKeyRenewalTracker) async throws -> Data?
    {
        let url = URL(string: "\(baseURL)/account")!
        let request = self.jsonRequest(url: url, sessionKey: renewalTracker.sessionKey)

        do {
            let response = try await ClaudeWebHTTPTransport.current.response(for: request)
            renewalTracker.observe(response: response.response)
            logger("Account API status: \(response.statusCode)")
            return response.statusCode == 200 ? response.data : nil
        } catch {
            try ClaudeWebHTTPTransport.checkCancellation(error)
            return nil
        }
    }

    static func parseAccountInfo(_ data: Data, orgId: String?) -> WebAccountInfo? {
        guard let response = try? JSONDecoder().decode(AccountResponse.self, from: data) else { return nil }
        let email = response.emailAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
        let membership = response.memberships?.first { membership in
            orgId == nil || membership.organization.uuid == orgId
        }
        let plan = ClaudePlan.webLoginMethod(
            rateLimitTier: membership?.organization.rateLimitTier,
            billingType: membership?.organization.billingType,
            seatTier: membership?.seatTier)
        return WebAccountInfo(email: email, loginMethod: plan)
    }

    #if os(macOS)
    private static func parseProbeBody(
        data: Data,
        response: HTTPURLResponse?,
        endpoint: String,
        includePreview: Bool) -> ProbeResult
    {
        let contentType = response?.allHeaderFields["Content-Type"] as? String
        let body = String(data: data.prefix(Self.maxProbeBytes), encoding: .utf8) ?? ""
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksJSON = (contentType?.lowercased().contains("application/json") ?? false) ||
            trimmed.hasPrefix("{") || trimmed.hasPrefix("[")

        var keys: [String] = []
        var notableFields: [String] = []
        if looksJSON, let json = try? JSONSerialization.jsonObject(with: data) {
            if let dict = json as? [String: Any] {
                keys = dict.keys.sorted()
            } else if let array = json as? [[String: Any]], let first = array.first {
                keys = first.keys.sorted()
            }
            notableFields = Self.extractNotableFields(from: json)
        }

        let emails = Self.probeMatches(#"(?i)[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, in: trimmed)
        let planHints = Self.probeMatches(#"(?i)\b(max|pro|team|ultra|enterprise)\b"#, in: trimmed)
        return ProbeResult(
            url: endpoint,
            statusCode: response?.statusCode,
            contentType: contentType,
            topLevelKeys: keys,
            emails: emails,
            planHints: planHints,
            notableFields: notableFields,
            bodyPreview: includePreview && !trimmed.isEmpty ? String(trimmed.prefix(500)) : nil)
    }

    private static func probeMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var values = Set<String>()
        regex.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, _ in
            guard let match, let range = Range(match.range, in: text) else { return }
            values.insert(String(text[range]))
        }
        return values.sorted()
    }

    private static func extractNotableFields(from json: Any) -> [String] {
        let pattern = #"(?i)(plan|tier|subscription|seat|billing|product)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        var results: [String] = []

        func keyMatches(_ key: String) -> Bool {
            let range = NSRange(key.startIndex..<key.endIndex, in: key)
            return regex.firstMatch(in: key, options: [], range: range) != nil
        }

        func appendValue(_ keyPath: String, value: Any) {
            guard let rendered = value as? String ?? (value as? NSNumber)?.stringValue else { return }
            let trimmed = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            results.append("\(keyPath)=\(trimmed)")
        }

        func walk(_ value: Any, path: String) {
            if let dict = value as? [String: Any] {
                for (key, nested) in dict {
                    guard results.count < 40 else { return }
                    let nextPath = path.isEmpty ? key : "\(path).\(key)"
                    if keyMatches(key) {
                        appendValue(nextPath, value: nested)
                    }
                    walk(nested, path: nextPath)
                }
            } else if let array = value as? [Any] {
                for (idx, nested) in array.enumerated() {
                    guard results.count < 40 else { return }
                    let nextPath = "\(path)[\(idx)]"
                    walk(nested, path: nextPath)
                }
            }
        }

        walk(json, path: "")
        return results
    }
    #endif
}

#if !os(macOS)
extension ClaudeWebAPIFetcher {
    /// Browser cookie import is unavailable off macOS; the manual-cookie path is supported.
    public static func fetchUsage(logger: ((String) -> Void)? = nil) async throws -> WebUsageData {
        throw FetchError.notSupportedOnThisPlatform
    }

    public static func probeEndpoints(
        _ endpoints: [String],
        includePreview: Bool = false,
        logger: ((String) -> Void)? = nil) async throws -> [ProbeResult]
    {
        throw FetchError.notSupportedOnThisPlatform
    }

    public static func sessionKeyInfo(logger: ((String) -> Void)? = nil) throws -> SessionKeyInfo {
        throw FetchError.notSupportedOnThisPlatform
    }
}
#endif

private final class ClaudeWebSessionKeyRenewalTracker: @unchecked Sendable {
    private let initialSessionKey: String
    private let lock = NSLock()
    private var currentSessionKey: String

    init(initialSessionKey: String) {
        self.initialSessionKey = initialSessionKey
        self.currentSessionKey = initialSessionKey
    }

    var sessionKey: String {
        self.lock.withLock { self.currentSessionKey }
    }

    var renewedCookieHeader: String? {
        let current = self.sessionKey
        return current == self.initialSessionKey ? nil : "sessionKey=\(current)"
    }

    func observe(response: HTTPURLResponse) {
        guard response.statusCode == 200,
              let sessionKey = Self.sessionKey(fromSetCookieHeaders: response.allHeaderFields)
        else {
            return
        }
        self.lock.withLock { self.currentSessionKey = sessionKey }
    }

    private static func sessionKey(fromSetCookieHeaders fields: [AnyHashable: Any]) -> String? {
        guard let value = fields.first(where: {
            String(describing: $0.key).caseInsensitiveCompare("Set-Cookie") == .orderedSame
        })?.value else {
            return nil
        }
        let headers = (value as? [Any]) ?? [value]
        for header in headers.reversed() {
            if let key = self.sessionKey(fromSetCookieHeader: String(describing: header)) { return key }
        }
        return nil
    }

    private static let sessionPattern = try? NSRegularExpression(
        pattern: #"(?i)(?:^|[,\r\n])\s*sessionKey=([^;,\r\n]+)"#)

    private static func sessionKey(fromSetCookieHeader header: String) -> String? {
        guard let regex = self.sessionPattern else { return nil }
        let range = NSRange(header.startIndex..<header.endIndex, in: header)
        for match in regex.matches(in: header, range: range).reversed() {
            guard let valueRange = Range(match.range(at: 1), in: header) else { continue }
            let value = header[valueRange].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("sk-ant-") { return value }
        }
        return nil
    }
}

enum ClaudeWebExtraUsageCost {
    // MARK: - Extra usage cost (Claude "Extra")

    struct PrepaidBalance: Equatable, Sendable {
        let amount: Double
        let currencyCode: String
    }

    private struct PrepaidCreditsResponse: Decodable {
        let amount: Double
        let currency: String
    }

    static func parse(from value: Any?) -> ProviderCostSnapshot? {
        guard let extraUsage = value as? [String: Any],
              let used = doubleValue(extraUsage["used_credits"]),
              let limit = doubleValue(extraUsage["monthly_limit"] ?? extraUsage["monthly_credit_limit"]),
              limit > 0 else { return nil }
        let currency = (extraUsage["currency"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let currencyCode = currency.flatMap { $0.isEmpty ? nil : $0 } ?? "USD"
        return Self.makeExtraUsageCost(
            usedCredits: used,
            monthlyCreditLimit: limit,
            currencyCode: currencyCode)
    }

    struct OverageSpendLimitResponse: Decodable {
        let monthlyCreditLimit: Double?
        let currency: String?
        let usedCredits: Double?
        let isEnabled: Bool?

        enum CodingKeys: String, CodingKey {
            case monthlyCreditLimit = "monthly_credit_limit"
            case currency
            case usedCredits = "used_credits"
            case isEnabled = "is_enabled"
        }
    }

    static func parseOverageSpendLimit(_ data: Data) -> ProviderCostSnapshot? {
        guard let decoded = try? JSONDecoder().decode(OverageSpendLimitResponse.self, from: data),
              decoded.isEnabled == true,
              let used = decoded.usedCredits,
              let limit = decoded.monthlyCreditLimit,
              let currency = decoded.currency,
              !currency.isEmpty else { return nil }

        return Self.makeExtraUsageCost(
            usedCredits: used,
            monthlyCreditLimit: limit,
            currencyCode: currency)
    }

    static func parsePrepaidBalance(_ data: Data) -> PrepaidBalance? {
        guard let response = try? JSONDecoder().decode(PrepaidCreditsResponse.self, from: data),
              response.amount.isFinite,
              response.amount >= 0
        else { return nil }
        let currency = response.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !currency.isEmpty else { return nil }
        return PrepaidBalance(amount: response.amount / 100.0, currencyCode: currency)
    }

    static func applyingPrepaidBalance(
        _ balance: PrepaidBalance,
        to cost: ProviderCostSnapshot?) -> ProviderCostSnapshot
    {
        if let cost {
            guard cost.currencyCode.caseInsensitiveCompare(balance.currencyCode) == .orderedSame else {
                return cost
            }
            return cost.replacing(balance: balance.amount)
        }
        return ProviderCostSnapshot(
            used: 0,
            limit: 0,
            currencyCode: balance.currencyCode,
            period: "Extra usage",
            balance: balance.amount,
            updatedAt: Date())
    }

    static func makeExtraUsageCost(
        usedCredits: Double,
        monthlyCreditLimit: Double,
        currencyCode: String) -> ProviderCostSnapshot
    {
        ProviderCostSnapshot(
            used: usedCredits / 100,
            limit: monthlyCreditLimit / 100,
            currencyCode: currencyCode,
            period: "Monthly cap",
            resetsAt: nil,
            updatedAt: Date())
    }

    static func doubleValue(_ value: Any?) -> Double? {
        ClaudeWebAPIFetcher.numericValue(from: value) ?? (value as? String).flatMap(Double.init)
    }
}

#if os(macOS)
extension ClaudeWebAPIFetcher {
    private static func fetchUsageSerialized(
        browserDetection: BrowserDetection,
        options: FetchOptions,
        logger: ((String) -> Void)?) async throws -> WebUsageData
    {
        let log: (String) -> Void = { msg in logger?("[claude-web] \(msg)") }
        if ClaudeWebSessionKeyImport.desktopApp {
            // Reimport on each refresh so a desktop account switch cannot reuse a still-valid old session.
            let session = try self.sessionKeyInfo(browserDetection: browserDetection, logger: log)
            return try await self.fetchUsage(using: session, options: options, logger: log)
        }
        var cacheObservation = CookieHeaderCache.observeForConditionalMutation(provider: .claude)
        var invalidatedCacheError: FetchError?

        if let cached = cacheObservation.entry,
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            log("Using cached cookie header from \(cached.sourceLabel)")
            do {
                return try await self.fetchUsage(
                    using: self.sessionKeyInfo(cookieHeader: cached.cookieHeader),
                    options: options,
                    logger: log,
                    cachePersistence: CachePersistence(
                        sourceLabel: cached.sourceLabel,
                        expectedObservation: .authoritative(cached),
                        persistInitialSessionKey: false))
            } catch let error as FetchError {
                switch error {
                case .unauthorized, .noSessionKeyFound, .invalidSessionKey:
                    let cleared = CookieHeaderCache.clearIfCurrent(provider: .claude, expected: cached)
                    cacheObservation = .authoritative(cleared ? nil : cached)
                    invalidatedCacheError = error
                default:
                    throw error
                }
            }
        }

        // Cookie rotation can invalidate the cache while the browser remains signed in. The access gate
        // keeps recovery noninteractive in the background. Preserve the cached error if discovery fails.
        let sessionInfo: SessionKeyInfo
        do {
            sessionInfo = try self.sessionKeyInfo(browserDetection: browserDetection, logger: log)
        } catch {
            throw invalidatedCacheError ?? error
        }
        log("Found session key (\(sessionInfo.cookieCount) cookies)")

        // Recovery found a new session: report that request's failure, not the invalidated cookie's error.
        return try await self.fetchUsage(
            using: sessionInfo,
            options: options,
            logger: log,
            cachePersistence: CachePersistence(
                sourceLabel: sessionInfo.sourceLabel,
                expectedObservation: cacheObservation,
                persistInitialSessionKey: true))
    }
}
#endif

private struct ClaudeWebOrganizationResponse: Decodable {
    let uuid: String
    let name: String?
    let capabilities: [String]?
}
