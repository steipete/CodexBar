import Foundation
import SweetCookieKit

#if os(macOS)

private let augmentCookieImportOrder: BrowserCookieImportOrder =
    ProviderDefaults.metadata[.augment]?.browserCookieOrder ?? Browser.defaultImportOrder

// MARK: - Augment Cookie Importer

/// Imports Augment session cookies from browser cookies.
public enum AugmentCookieImporter {
    private static let cookieClient = BrowserCookieClient()
    /// Auth0 session cookies used by Augment
    /// NOTE: This list may not be exhaustive. If authentication fails with cookies present,
    /// check debug logs for cookie names and report them.
    private static let sessionCookieNames: Set<String> = [
        "session", // Augment auth session (auth.augmentcode.com)
        "_session", // Legacy session cookie (app.augmentcode.com)
        "web_rpc_proxy_session", // Augment RPC proxy session
        "auth0", // Auth0 session
        "auth0.is.authenticated", // Auth0 authentication flag
        "a0.spajs.txs", // Auth0 SPA transaction state
        "__Secure-next-auth.session-token", // NextAuth secure session
        "next-auth.session-token", // NextAuth session
        "__Secure-authjs.session-token", // AuthJS secure session
        "__Host-authjs.csrf-token", // AuthJS CSRF token
        "authjs.session-token", // AuthJS session
    ]

    public struct SessionInfo: Sendable {
        public let cookies: [HTTPCookie]
        public let sourceLabel: String

        public init(cookies: [HTTPCookie], sourceLabel: String) {
            self.cookies = cookies
            self.sourceLabel = sourceLabel
        }

        public var cookieHeader: String {
            self.cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }

    /// Attempts to import Augment cookies using the standard browser import order.
    public static func importSession(logger: ((String) -> Void)? = nil) throws -> SessionInfo {
        let log: (String) -> Void = { msg in logger?("[augment-cookie] \(msg)") }

        for browserSource in augmentCookieImportOrder {
            do {
                let query = BrowserCookieQuery(domains: ["augmentcode.com", "app.augmentcode.com"])
                let sources = try Self.cookieClient.codexBarRecords(
                    matching: query,
                    in: browserSource,
                    logger: log)
                for source in sources where !source.records.isEmpty {
                    let httpCookies = BrowserCookieClient.makeHTTPCookies(source.records, origin: query.origin)

                    // Log all cookies found for debugging
                    let cookieNames = httpCookies.map(\.name).joined(separator: ", ")
                    log("Found \(httpCookies.count) cookies in \(source.label): \(cookieNames)")

                    // Check if we have any session cookies
                    let matchingCookies = httpCookies.filter { Self.sessionCookieNames.contains($0.name) }
                    if !matchingCookies.isEmpty {
                        let matchingCookieNames = matchingCookies.map(\.name).joined(separator: ", ")
                        log("✓ Found Augment session cookies in \(source.label): \(matchingCookieNames)")
                        return SessionInfo(cookies: httpCookies, sourceLabel: source.label)
                    } else if !httpCookies.isEmpty {
                        // Log unrecognized cookies to help discover missing session cookie names
                        log(
                            "⚠️ \(source.label) has \(httpCookies.count) cookies but none match known session cookies")
                        log("   Cookie names found: \(cookieNames)")
                        log("   If you're logged into Augment, please report these cookie names")
                        log("   to help improve detection")
                    }
                }
            } catch {
                BrowserCookieAccessGate.recordIfNeeded(error)
                log("\(browserSource.displayName) cookie import failed: \(error.localizedDescription)")
            }
        }

        throw AugmentStatusProbeError.noSessionCookie
    }
}

// MARK: - Augment API Models

public struct AugmentCreditsResponse: Codable, Sendable {
    public let usageUnitsRemaining: Double?
    public let usageUnitsConsumedThisBillingCycle: Double?
    public let usageUnitsAvailable: Double?
    public let usageBalanceStatus: String?

    /// Computed properties for compatibility with existing code
    public var credits: Double? {
        self.usageUnitsRemaining
    }

    public var creditsUsed: Double? {
        self.usageUnitsConsumedThisBillingCycle
    }

    public var creditsLimit: Double? {
        if let available = self.usageUnitsAvailable, available > 0 {
            return available
        }

        guard let remaining = self.usageUnitsRemaining,
              let consumed = self.usageUnitsConsumedThisBillingCycle
        else {
            return nil
        }
        return remaining + consumed
    }
}

public struct AugmentSubscriptionResponse: Codable, Sendable {
    public let planName: String?
    public let billingPeriodEnd: String?
    public let email: String?
    public let organization: String?
}

// MARK: - Augment Status Snapshot

public struct AugmentStatusSnapshot: Sendable {
    public let creditsRemaining: Double?
    public let creditsUsed: Double?
    public let creditsLimit: Double?
    public let billingCycleEnd: Date?
    public let accountEmail: String?
    public let accountPlan: String?
    public let rawJSON: String?

    public init(
        creditsRemaining: Double?,
        creditsUsed: Double?,
        creditsLimit: Double?,
        billingCycleEnd: Date?,
        accountEmail: String?,
        accountPlan: String?,
        rawJSON: String?)
    {
        self.creditsRemaining = creditsRemaining
        self.creditsUsed = creditsUsed
        self.creditsLimit = creditsLimit
        self.billingCycleEnd = billingCycleEnd
        self.accountEmail = accountEmail
        self.accountPlan = accountPlan
        self.rawJSON = rawJSON
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        let percentUsed: Double = if let used = self.creditsUsed, let limit = self.creditsLimit, limit > 0 {
            (used / limit) * 100.0
        } else if let remaining = self.creditsRemaining, let limit = self.creditsLimit, limit > 0 {
            ((limit - remaining) / limit) * 100.0
        } else {
            0
        }

        let primary = RateWindow(
            usedPercent: percentUsed,
            windowMinutes: nil,
            resetsAt: self.billingCycleEnd,
            resetDescription: self.billingCycleEnd.map { "Resets \(Self.formatResetDate($0))" })

        let identity = ProviderIdentitySnapshot(
            providerID: .augment,
            accountEmail: self.accountEmail,
            accountOrganization: nil,
            loginMethod: self.accountPlan)

        return UsageSnapshot(
            primary: primary,
            secondary: nil,
            updatedAt: Date(),
            identity: identity)
    }

    private static func formatResetDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Augment Status Probe Error

public enum AugmentStatusProbeError: LocalizedError, Sendable {
    case notLoggedIn
    case networkError(String)
    case parseFailed(String)
    case noSessionCookie
    case sessionExpired

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            "Not logged in to Augment. Please log in via the CodexBar menu."
        case let .networkError(msg):
            "Augment API error: \(msg)"
        case let .parseFailed(msg):
            "Could not parse Augment usage: \(msg)"
        case .noSessionCookie:
            "No Augment session found. Please log in to app.augmentcode.com in \(augmentCookieImportOrder.loginHint)."
        case .sessionExpired:
            "Augment session expired. Please log in again."
        }
    }
}

// MARK: - Augment Session Store

public actor AugmentSessionStore {
    public static let shared = AugmentSessionStore()

    private var sessionCookies: [HTTPCookie] = []
    private var hasLoadedFromDisk = false
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? ProviderSessionStoreFile.url(for: "augment-session.json")
        guard fileURL == nil else { return }
        try? FileManager.default.createDirectory(
            at: self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Load saved cookies on init
        Task { await self.loadFromDiskIfNeeded() }
    }

    public func setCookies(_ cookies: [HTTPCookie]) {
        guard !Task.isCancelled else { return }
        self.hasLoadedFromDisk = true
        self.sessionCookies = cookies
        self.saveToDisk()
    }

    public func getCookies() -> [HTTPCookie] {
        self.loadFromDiskIfNeeded()
        return self.sessionCookies
    }

    public func clearCookies() {
        self.hasLoadedFromDisk = true
        self.sessionCookies = []
        try? FileManager.default.removeItem(at: self.fileURL)
    }

    private func loadFromDiskIfNeeded() {
        guard !self.hasLoadedFromDisk else { return }
        self.hasLoadedFromDisk = true
        CredentialFileWriter.repairPermissions(at: self.fileURL)
        guard let data = try? Data(contentsOf: self.fileURL),
              let cookieArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return }
        self.sessionCookies = CookiePropertyJSON.decode(cookieArray)
    }

    private func saveToDisk() {
        // Convert cookie properties to JSON-serializable format
        // Date values must be converted to TimeInterval (Double)
        let cookieData = CookiePropertyJSON.encode(self.sessionCookies)
        guard !cookieData.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: cookieData, options: [.prettyPrinted])
        else {
            return
        }
        try? CredentialFileWriter.writePrivate(data, to: self.fileURL)
    }
}

// MARK: - Augment Status Probe

public struct AugmentStatusProbe: Sendable {
    public let baseURL: URL
    public var timeout: TimeInterval

    public init(baseURL: URL = URL(string: "https://app.augmentcode.com")!, timeout: TimeInterval = 15.0) {
        self.baseURL = baseURL
        self.timeout = timeout
    }

    /// Fetch Augment usage using browser cookies with fallback to stored session.
    public func fetch(cookieHeaderOverride: String? = nil, logger: ((String) -> Void)? = nil)
        async throws -> AugmentStatusSnapshot
    {
        let log: (String) -> Void = { msg in logger?("[augment] \(msg)") }

        if let override = CookieHeaderNormalizer.normalize(cookieHeaderOverride) {
            log("Using manual cookie header")
            return try await self.fetchWithCookieHeader(override)
        }

        if let cached = CookieHeaderCache.load(provider: .augment),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            log("Using cached cookie header from \(cached.sourceLabel)")
            do {
                return try await self.fetchWithCookieHeader(cached.cookieHeader)
            } catch AugmentStatusProbeError.notLoggedIn, AugmentStatusProbeError.sessionExpired {
                CookieHeaderCache.clear(provider: .augment)
            }
        }

        // Try importing cookies from the configured browser order first.
        do {
            let session = try AugmentCookieImporter.importSession(logger: log)
            log("Using cookies from \(session.sourceLabel)")
            let header = session.cookieHeader
            let snapshot = try await self.fetchWithCookieHeader(header)

            // SUCCESS: Save cookies to fallback store for future use
            await AugmentSessionStore.shared.setCookies(session.cookies)
            log("Saved session cookies to fallback store")
            CookieHeaderCache.store(
                provider: .augment,
                cookieHeader: header,
                sourceLabel: session.sourceLabel)

            return snapshot
        } catch {
            BrowserCookieAccessGate.recordIfNeeded(error)
            log("Browser cookie import failed: \(error.localizedDescription)")
        }

        // Fall back to stored session cookies (from previous successful fetch or "Add Account" login flow)
        let storedCookies = await AugmentSessionStore.shared.getCookies()
        if !storedCookies.isEmpty {
            log("Using stored session cookies")
            let cookieHeader = storedCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            do {
                return try await self.fetchWithCookieHeader(cookieHeader)
            } catch {
                if case AugmentStatusProbeError.notLoggedIn = error {
                    // Clear only when auth is invalid; keep for transient failures.
                    await AugmentSessionStore.shared.clearCookies()
                    log("Stored session invalid, cleared")
                } else if case AugmentStatusProbeError.sessionExpired = error {
                    await AugmentSessionStore.shared.clearCookies()
                    log("Stored session expired, cleared")
                } else {
                    log("Stored session failed: \(error.localizedDescription)")
                }
            }
        }

        throw AugmentStatusProbeError.noSessionCookie
    }

    private func fetchWithCookieHeader(_ cookieHeader: String) async throws -> AugmentStatusSnapshot {
        let data = try await self.fetchData(path: "/api/credits", cookieHeader: cookieHeader)
        let decoder = JSONDecoder()
        let credits: AugmentCreditsResponse
        do {
            credits = try decoder.decode(AugmentCreditsResponse.self, from: data)
        } catch {
            throw AugmentStatusProbeError.parseFailed("Credits response: \(error.localizedDescription)")
        }

        var combinedJSON = "Credits API:\n\(String(data: data, encoding: .utf8) ?? "")"
        // Enrich only a successful credit response, and keep it if subscription lookup fails.
        var subscription: AugmentSubscriptionResponse?
        if let data = try? await self.fetchData(path: "/api/subscription", cookieHeader: cookieHeader),
           let response = try? decoder.decode(AugmentSubscriptionResponse.self, from: data)
        {
            subscription = response
            combinedJSON += "\n\nSubscription API:\n\(String(data: data, encoding: .utf8) ?? "")"
        }

        return AugmentStatusSnapshot(
            creditsRemaining: credits.credits,
            creditsUsed: credits.creditsUsed,
            creditsLimit: credits.creditsLimit,
            billingCycleEnd: subscription?.billingPeriodEnd.flatMap { ISO8601DateFormatter().date(from: $0) },
            accountEmail: subscription?.email,
            accountPlan: subscription?.planName,
            rawJSON: combinedJSON)
    }

    private func fetchData(path: String, cookieHeader: String) async throws -> Data {
        let url = self.baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.timeoutInterval = self.timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let (data, response) = try await ProviderHTTPClient.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AugmentStatusProbeError.networkError("Invalid response")
        }
        if httpResponse.statusCode == 401 { throw AugmentStatusProbeError.sessionExpired }
        guard httpResponse.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw AugmentStatusProbeError.networkError("HTTP \(httpResponse.statusCode): \(body)")
        }
        return data
    }

    /// Debug probe that returns raw API responses
    public func debugRawProbe(cookieHeaderOverride: String? = nil) async -> String {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines: [String] = []
        lines.append("=== Augment Debug Probe @ \(stamp) ===")
        lines.append("")

        do {
            let snapshot = try await self.fetch(
                cookieHeaderOverride: cookieHeaderOverride,
                logger: { msg in lines.append("[log] \(msg)") })
            lines.append("")
            lines.append("Probe Success")
            lines.append("")
            lines.append("Credits Balance:")
            lines.append("  Remaining: \(snapshot.creditsRemaining?.description ?? "nil")")
            lines.append("  Used: \(snapshot.creditsUsed?.description ?? "nil")")
            lines.append("  Limit: \(snapshot.creditsLimit?.description ?? "nil")")
            lines.append("")
            lines.append("Billing Cycle End: \(snapshot.billingCycleEnd?.description ?? "nil")")
            lines.append("Account Email: \(snapshot.accountEmail ?? "nil")")
            lines.append("Account Plan: \(snapshot.accountPlan ?? "nil")")

            if let rawJSON = snapshot.rawJSON {
                lines.append("")
                lines.append("Raw API Response:")
                lines.append(rawJSON)
            }
        } catch {
            lines.append("")
            lines.append("Probe Failed: \(error.localizedDescription)")
        }
        let output = lines.joined(separator: "\n")
        await Self.recordDump(output)
        return output
    }

    // MARK: - Dump storage (in-memory ring buffer)

    @MainActor private static var recentDumps: [String] = []

    @MainActor private static func recordDump(_ text: String) {
        if self.recentDumps.count >= 5 {
            self.recentDumps.removeFirst()
        }
        self.recentDumps.append(text)
    }

    public static func latestDumps() async -> String {
        await MainActor.run {
            let result = Self.recentDumps.joined(separator: "\n\n---\n\n")
            return result.isEmpty ? "No Augment probe dumps captured yet." : result
        }
    }
}

#else

// MARK: - Augment (Unsupported)

public enum AugmentStatusProbeError: LocalizedError, Sendable {
    case notSupported

    public var errorDescription: String? {
        "Augment is only supported on macOS."
    }
}

public struct AugmentStatusSnapshot: Sendable {
    public init() {}

    public func toUsageSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 0, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date(),
            identity: nil)
    }
}

public struct AugmentStatusProbe: Sendable {
    public init(baseURL: URL = URL(string: "https://app.augmentcode.com")!, timeout: TimeInterval = 15.0) {
        _ = baseURL
        _ = timeout
    }

    public func fetch(cookieHeaderOverride: String? = nil, logger: ((String) -> Void)? = nil)
        async throws -> AugmentStatusSnapshot
    {
        _ = cookieHeaderOverride
        _ = logger
        throw AugmentStatusProbeError.notSupported
    }
}

#endif
