import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

public struct KiroBonusGrant: Equatable, Sendable {
    public let source: String
    public let used: Double
    public let total: Double
    public let expiresAt: Date?
}

/// Kiro credit usage read from the service the official CLI itself calls.
///
/// The CLI's `/usage` report states credits against the plan alone and omits the overage section
/// entirely for organization accounts, so it can never show how much overage has been spent or how
/// much remains. `GetUsageLimits` carries the overage allowance on top of the plan, which is the
/// ceiling an account actually spends against.
public struct KiroUsageLimits: Equatable, Sendable {
    /// Credits included in the plan.
    public let planLimit: Double
    /// Plan credits spent, excluding overage.
    public let planUsed: Double
    /// Credits used by a credit pool member without an individual limit, whose `planLimit` is 0.
    public let creditsUsedWithoutTotal: Double?
    /// Overage credits spent beyond the plan.
    public let overageUsed: Double
    /// Maximum overage credits the account may spend, or nil when overage is not enabled.
    public let overageCap: Double?
    /// `true`/`false` when the API stated ENABLED/DISABLED; `nil` when omitted, unrecognized, or ENABLED without a cap.
    public let overageEnabled: Bool?
    /// Charges accrued for `overageUsed`, in `currencyCode`.
    public let overageCharges: Double?
    /// Price per overage credit, in `currencyCode`.
    public let overageRate: Double?
    public let currencyCode: String
    public let resetsAt: Date
    /// The plan name the CLI prints, such as `KIRO POWER` or `KIRO CREDIT POOLING`.
    public let planTitle: String?
    /// True when `bonuses[]` was non-empty, so plan usage cannot be split from bonus spend.
    public let hasUnseparatedBonus: Bool
    public let bonuses: [KiroBonusGrant]

    public init(
        planLimit: Double,
        planUsed: Double,
        creditsUsedWithoutTotal: Double? = nil,
        overageUsed: Double,
        overageCap: Double?,
        overageEnabled: Bool? = nil,
        overageCharges: Double?,
        overageRate: Double?,
        currencyCode: String,
        resetsAt: Date,
        planTitle: String? = nil,
        hasUnseparatedBonus: Bool = false,
        bonuses: [KiroBonusGrant] = [])
    {
        self.planLimit = planLimit
        self.planUsed = planUsed
        self.creditsUsedWithoutTotal = creditsUsedWithoutTotal
        self.overageUsed = overageUsed
        self.overageCap = overageCap
        self.overageEnabled = overageEnabled
        self.overageCharges = overageCharges
        self.overageRate = overageRate
        self.currencyCode = currencyCode
        self.resetsAt = resetsAt
        self.planTitle = planTitle
        self.hasUnseparatedBonus = hasUnseparatedBonus || !bonuses.isEmpty
        self.bonuses = bonuses
    }

    var hasPlanMetrics: Bool {
        !self.hasUnseparatedBonus && self.planLimit > 0
    }

    /// The overage budget in currency terms, used as the denominator for accrued charges.
    public var overageChargeLimit: Double? {
        guard let overageCap, let overageRate, overageCap > 0, overageRate > 0 else { return nil }
        return overageCap * overageRate
    }
}

public enum KiroUsageLimitsError: LocalizedError, Sendable {
    case credentialsUnavailable(String)
    case requestFailed(String)
    case parseError(String)

    public var errorDescription: String? {
        switch self {
        case let .credentialsUnavailable(message):
            "Kiro CLI credentials unavailable: \(message)"
        case let .requestFailed(message):
            "Kiro usage API request failed: \(message)"
        case let .parseError(message):
            "Failed to parse Kiro usage API response: \(message)"
        }
    }
}

public enum KiroUsageLimitsAPI: Sendable {
    private static let profileEndpoints = [
        "us-east-1": URL(string: "https://codewhisperer.us-east-1.amazonaws.com/")!,
        "eu-central-1": URL(string: "https://q.eu-central-1.amazonaws.com/")!,
    ]
    private static let target = "AmazonCodeWhispererService.GetUsageLimits"
    private static let contentType = "application/x-amz-json-1.0"
    private static let creditResource = "CREDIT"
    /// The organization's balance, listed beside the `NON_POOLED` entry of a credit pool member.
    private static let poolDimension = "POOLED"
    private static let poolMemberDimension = "NON_POOLED"
    /// Kiro's stand-in for "no individual limit": https://kiro.dev/docs/enterprise/monitor-and-track/user-activity/csv/
    private static let noIndividualLimit: Double = 999_999
    private static let requestTimeout: TimeInterval = 10
    /// Plausible Unix seconds for a billing reset: 2001-09-09 through 2100-01-01. A value outside
    /// this range is a unit change, not a date — milliseconds would land far beyond any real reset.
    private static let resetRange: ClosedRange<Double> = 1_000_000_000...4_102_444_800

    public static func stateDatabaseURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        usesMacOSApplicationSupport: Bool = {
            #if os(macOS)
            true
            #else
            false
            #endif
        }()) -> URL
    {
        if let override = self.cleanedPath(environment["KIRO_DATA_DIR"]) {
            return URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("data.sqlite3", isDirectory: false)
        }
        if usesMacOSApplicationSupport {
            return homeDirectory
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
                .appendingPathComponent("kiro-cli", isDirectory: true)
                .appendingPathComponent("data.sqlite3", isDirectory: false)
        }
        let dataHome = self.cleanedPath(environment["XDG_DATA_HOME"]).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? homeDirectory
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
        return dataHome
            .appendingPathComponent("kiro-cli", isDirectory: true)
            .appendingPathComponent("data.sqlite3", isDirectory: false)
    }

    private static func cleanedPath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    public static func fetch(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) async throws -> KiroUsageLimits
    {
        try await self.fetch(
            databaseURL: self.stateDatabaseURL(homeDirectory: homeDirectory),
            transport: self.isolatedTransport)
    }

    static func fetch(
        databaseURL: URL,
        transport: any ProviderHTTPTransport) async throws -> KiroUsageLimits
    {
        let identity = try self.readIdentity(databaseURL: databaseURL)
        let endpoint = try self.usageEndpoint(profileARN: identity.profileARN)
        var request = URLRequest(url: endpoint, timeoutInterval: self.requestTimeout)
        request.httpMethod = "POST"
        request.setValue(self.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(self.target, forHTTPHeaderField: "X-Amz-Target")
        request.setValue("Bearer \(identity.accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: identity.profileARN.map { ["profileArn": $0] } ?? [:])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw KiroUsageLimitsError.requestFailed(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw KiroUsageLimitsError.requestFailed("HTTP \(http.statusCode)")
        }
        return try self.parse(data)
    }

    static func ensureReachable(
        databaseURL: URL = stateDatabaseURL(),
        transport: any ProviderHTTPTransport = isolatedTransport) async throws
    {
        try Task.checkCancellation()
        // Missing private CLI state must not bypass the background sign-in guard.
        let endpoint = (try? self.usageEndpoint(profileARN: self.readIdentity(databaseURL: databaseURL).profileARN))
            ?? self.profileEndpoints["us-east-1"]!
        var request = URLRequest(url: endpoint, timeoutInterval: 4)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Any HTTP response proves reachability; propagate transport failures for shared snapshot preservation.
        _ = try await transport.data(for: request)
    }

    private static func usageEndpoint(profileARN: String?) throws -> URL {
        // Builder ID logins can have a token without a persisted profile. A present but invalid
        // profile must still fail closed instead of sending credentials to a different region.
        guard let profileARN else { return self.profileEndpoints["us-east-1"]! }
        let arn = profileARN.split(separator: ":", maxSplits: 5, omittingEmptySubsequences: false)
        guard arn.count == 6, arn[0] == "arn", arn[1] == "aws", arn[2] == "codewhisperer",
              arn[5].hasPrefix("profile/"), arn[5].count > "profile/".count,
              profileARN.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let endpoint = self.profileEndpoints[String(arn[3])]
        else {
            throw KiroUsageLimitsError.credentialsUnavailable("unsupported profile ARN")
        }
        return endpoint
    }

    static func parse(_ data: Data) throws -> KiroUsageLimits {
        let response: UsageLimitsResponse
        do {
            response = try JSONDecoder().decode(UsageLimitsResponse.self, from: data)
        } catch {
            throw KiroUsageLimitsError.parseError(error.localizedDescription)
        }

        var credits = response.usageBreakdownList.lazy.compactMap(\.ownCredits).makeIterator()
        guard let credit = credits.next() else {
            throw KiroUsageLimitsError.parseError("no credit balance reported")
        }
        guard credits.next() == nil else {
            throw KiroUsageLimitsError.parseError("several credit balances reported")
        }

        // Validate each component rather than the sum: a negative one would otherwise hide inside a
        // positive total and produce an authoritative wrong percentage.
        let limits = [credit.usageLimitWithPrecision, credit.usageLimit].compactMap(\.?.value)
        // Neither 0 nor the stand-in hides a real limit in the other field, and an unreadable one is not "no limit".
        let ownLimit = limits.first { $0.isFinite && $0 != 0 && $0 != self.noIndividualLimit }
            ?? limits.first { !$0.isFinite }
        let hasNoLimit = ownLimit == nil
            && (limits.contains(self.noIndividualLimit) || credit.dimensionType == self.poolMemberDimension)
        let planLimit = try hasNoLimit ? 0 : self.usableCredits(ownLimit ?? limits.first, field: "plan limit")
        let used = [credit.currentUsageWithPrecision, credit.currentUsage].compactMap(\.?.value)
        let totalUsed = try self.usableCredits(used.first(where: \.isFinite), field: "usage")
        let overageUsed = try self.usableCredits(
            credit.currentOveragesWithPrecision ?? 0,
            field: "overage usage")
        // `currentUsage` is the total including overage. An overage larger than that total is
        // relationally impossible, and clamping it to zero would overwrite valid CLI plan usage.
        guard totalUsed >= overageUsed else {
            throw KiroUsageLimitsError.parseError("overage exceeds total usage")
        }
        let planUsed = totalUsed - overageUsed
        let entries = credit.bonuses ?? []
        let hasUnseparatedBonus = !entries.isEmpty
        let bonuses = entries.compactMap { bonus -> KiroBonusGrant? in
            guard let used = bonus.currentUsageWithPrecision ?? bonus.currentUsage,
                  let total = bonus.usageLimitWithPrecision ?? bonus.usageLimit,
                  used.isFinite, used >= 0, total.isFinite, total > 0
            else { return nil }
            let source = [bonus.displayName, bonus.bonusCode, bonus.description]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Bonus"
            return KiroBonusGrant(source: source, used: used, total: total, expiresAt: self.resetDate(bonus.expiresAt))
        }
        // Bonus spend is folded into currentUsage, so planUsed can exceed the plan ceiling.
        guard hasUnseparatedBonus || hasNoLimit || planUsed <= planLimit else {
            throw KiroUsageLimitsError.parseError("plan usage exceeds plan limit")
        }

        // ENABLED without a cap is incomplete, so keep CLI overage rows visible.
        let status = response.overageConfiguration?.overageStatus.uppercased()
        let overageCap: Double?
        let overageEnabled: Bool?
        if status == "ENABLED", let cap = credit.overageCapWithPrecision {
            overageCap = try self.usableCredits(cap, field: "overage cap")
            overageEnabled = true
        } else {
            overageCap = nil
            overageEnabled = status == "DISABLED" ? false : nil
        }
        guard let resetsAt = self.resetDate(credit.nextDateReset ?? response.nextDateReset) else {
            throw KiroUsageLimitsError.parseError("no plausible reset date reported")
        }

        return KiroUsageLimits(
            planLimit: planLimit,
            planUsed: planUsed,
            creditsUsedWithoutTotal: hasNoLimit && !hasUnseparatedBonus ? planUsed : nil,
            overageUsed: overageUsed,
            overageCap: overageCap,
            overageEnabled: overageEnabled,
            overageCharges: credit.overageCharges.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            overageRate: credit.overageRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            currencyCode: credit.currency ?? "USD",
            resetsAt: resetsAt,
            planTitle: response.subscriptionInfo?.subscriptionTitle,
            hasUnseparatedBonus: hasUnseparatedBonus,
            bonuses: bonuses)
    }

    private static func usableCredits(_ value: Double?, field: String) throws -> Double {
        guard let value, value.isFinite, value >= 0 else {
            throw KiroUsageLimitsError.parseError("no usable \(field)")
        }
        return value
    }

    private static func resetDate(_ value: Double?) -> Date? {
        guard let value, self.resetRange.contains(value) else { return nil }
        return Date(timeIntervalSince1970: value)
    }

    private static let isolatedTransport: any ProviderHTTPTransport = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        #if !os(Linux)
        configuration.waitsForConnectivity = false
        #endif
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return ProviderHTTPClient(session: ProviderHTTPClient.redirectGuardedSession(configuration: configuration))
    }()

    // MARK: - Response shape

    private struct UsageLimitsResponse: Decodable {
        let usageBreakdownList: [UsageEntry]
        let overageConfiguration: OverageConfiguration?
        let subscriptionInfo: SubscriptionInfo?
        let nextDateReset: Double?
    }

    /// Reads the amounts of the user's own credits only, so no other entry can fail the whole answer.
    private struct UsageEntry: Decodable {
        let ownCredits: UsageBreakdown?

        private enum CodingKeys: String, CodingKey {
            case resourceType
            case dimensionType
        }

        init(from decoder: any Decoder) throws {
            guard let container = try? decoder.container(keyedBy: CodingKeys.self),
                  (try? container.decode(String.self, forKey: .resourceType)) == KiroUsageLimitsAPI.creditResource,
                  try container.decodeIfPresent(String.self, forKey: .dimensionType) != KiroUsageLimitsAPI.poolDimension
            else {
                self.ownCredits = nil
                return
            }
            self.ownCredits = try UsageBreakdown(from: decoder)
        }
    }

    /// Credits sent as a number or as text. NaN keeps an unreadable value apart from a missing one.
    private struct Amount: Decodable {
        let value: Double

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            self.value = (try? container.decode(Double.self))
                ?? (try? container.decode(String.self)).flatMap(Double.init)
                ?? .nan
        }
    }

    private struct UsageBreakdown: Decodable {
        let dimensionType: String?
        let currentUsage: Amount?
        let currentUsageWithPrecision: Amount?
        let usageLimit: Amount?
        let usageLimitWithPrecision: Amount?
        let currentOveragesWithPrecision: Double?
        let overageCapWithPrecision: Double?
        let overageCharges: Double?
        let overageRate: Double?
        let currency: String?
        let nextDateReset: Double?
        let bonuses: [BonusEntry]?

        struct BonusEntry: Decodable {
            let displayName: String?
            let description: String?
            let bonusCode: String?
            let currentUsage: Double?
            let currentUsageWithPrecision: Double?
            let usageLimit: Double?
            let usageLimitWithPrecision: Double?
            let expiresAt: Double?
        }
    }

    private struct OverageConfiguration: Decodable {
        let overageStatus: String
    }

    private struct SubscriptionInfo: Decodable {
        let subscriptionTitle: String?

        private enum CodingKeys: String, CodingKey {
            case subscriptionTitle
        }

        /// The title is only a label, so an unreadable one must not discard the usage.
        init(from decoder: any Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            self.subscriptionTitle = try? container?.decodeIfPresent(String.self, forKey: .subscriptionTitle)
        }
    }

    // MARK: - CLI credentials

    private struct KiroCLIIdentity {
        let accessToken: String
        let profileARN: String?
    }

    /// Reads the CLI's credentials without disturbing them: the CLI owns the token and its refresh,
    /// so this connection is read-only.
    ///
    /// A test that reaches this without opting in would resolve the developer's real state database
    /// and call the live service with their token, so tests must name their own database instead.
    private static func readIdentity(databaseURL: URL) throws -> KiroCLIIdentity {
        #if canImport(SQLite3) || canImport(CSQLite3)
        if TestProcessSafety.isRunning, databaseURL == self.stateDatabaseURL() {
            throw KiroUsageLimitsError.credentialsUnavailable(
                "usage API needs an explicit state database under tests")
        }
        guard FileManager.default.isReadableFile(atPath: databaseURL.path) else {
            throw KiroUsageLimitsError.credentialsUnavailable("Kiro CLI state database not readable")
        }
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            throw KiroUsageLimitsError.credentialsUnavailable("open state database: \(message)")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 250)

        guard let tokenJSON = try self.queryOptionalValue(
            db: db,
            sql: "SELECT value FROM auth_kv WHERE key = 'kirocli:odic:token'",
            what: "token")
            ?? self.queryOptionalValue(
                db: db,
                sql: "SELECT value FROM auth_kv WHERE key = 'kirocli:social:token'",
                what: "token")
        else { throw KiroUsageLimitsError.credentialsUnavailable("token not found in Kiro CLI state") }
        guard let accessToken = self.jsonString(in: tokenJSON, key: "access_token") else {
            throw KiroUsageLimitsError.credentialsUnavailable("token has no access_token")
        }
        let profileJSON = try self.queryOptionalValue(
            db: db,
            sql: "SELECT value FROM state WHERE key = 'api.codewhisperer.profile'",
            what: "profile")
        let profileARN = try profileJSON.map { json in
            guard let arn = self.jsonString(in: json, key: "arn") else {
                throw KiroUsageLimitsError.credentialsUnavailable("profile has no arn")
            }
            return arn
        }
        return KiroCLIIdentity(accessToken: accessToken, profileARN: profileARN)
        #else
        throw KiroUsageLimitsError.credentialsUnavailable("SQLite unavailable on this platform")
        #endif
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private static func queryOptionalValue(db: OpaquePointer?, sql: String, what: String) throws -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            throw KiroUsageLimitsError.credentialsUnavailable("read \(what): \(message)")
        }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
            throw KiroUsageLimitsError.credentialsUnavailable("\(what) not found in Kiro CLI state")
        }
        return String(cString: text)
    }
    #endif

    private static func jsonString(in json: String, key: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let value = object[key] as? String,
              !value.isEmpty
        else { return nil }
        return value
    }
}
