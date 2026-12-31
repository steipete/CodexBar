import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - API response types

/// A flexible number type that can decode from both JSON integers and floats.
/// The StepFun API returns `five_hour_usage_left_rate: 1` (int) or `0.99781543` (float).
public struct StepFunFlexibleNumber: Decodable, Sendable {
    public let value: Double

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.value = (try? container.decode(Int.self)).map(Double.init)
            ?? (try? container.decode(Double.self))
            ?? (try? container.decode(String.self)).flatMap(Double.init)
            ?? 0
    }

    public init(_ value: Double) {
        self.value = value
    }
}

/// A flexible timestamp type that can decode from both JSON strings and integers.
/// The StepFun API returns timestamps as strings like `"1777528800"`.
public struct StepFunFlexibleTimestamp: Decodable, Sendable {
    public let value: Int64

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.value = (try? container.decode(String.self)).flatMap { Int64($0) }
            ?? (try? container.decode(Int64.self))
            ?? 0
    }

    public init(_ value: Int64) {
        self.value = value
    }
}

public struct StepFunRateLimitResponse: Decodable, Sendable {
    public let status: Int?
    public let code: Int?
    public let message: String?
    public let desc: String?
    public let fiveHourUsageLeftRate: StepFunFlexibleNumber?
    public let weeklyUsageLeftRate: StepFunFlexibleNumber?
    public let fiveHourUsageResetTime: StepFunFlexibleTimestamp?
    public let weeklyUsageResetTime: StepFunFlexibleTimestamp?
    public let planFamily: StepFunFlexibleNumber?
    public let planCreditRateLimit: StepFunPlanCreditRateLimit?
    // International credit plans can report the subscription balance directly.
    let subscriptionCreditLeftRate: StepFunFlexibleNumber?
    let subscriptionCreditResetTime: StepFunFlexibleTimestamp?

    enum CodingKeys: String, CodingKey {
        case status
        case code
        case message
        case desc
        case fiveHourUsageLeftRate = "five_hour_usage_left_rate"
        case weeklyUsageLeftRate = "weekly_usage_left_rate"
        case fiveHourUsageResetTime = "five_hour_usage_reset_time"
        case weeklyUsageResetTime = "weekly_usage_reset_time"
        case planFamily = "plan_family"
        case planCreditRateLimit = "plan_credit_rate_limit"
        case subscriptionCreditLeftRate = "subscription_credit_left_rate"
        case subscriptionCreditResetTime = "subscription_credit_reset_time"
    }

    public var isSuccess: Bool {
        self.status == 1
    }

    /// A live rolling window wins over credit metadata. Only ambiguous plans need the family ID.
    var isCreditPlan: Bool {
        if (self.fiveHourUsageResetTime?.value ?? 0) > 0 || (self.weeklyUsageResetTime?.value ?? 0) > 0 {
            return false
        }
        return self.subscriptionCreditLeftRate != nil
            || self.planCreditRateLimit?.subscriptionCreditLeftRate != nil
            || self.planCreditRateLimit?.topupCreditLeftRate != nil
            || self.planCreditRateLimit?.creditBuckets?.isEmpty == false
            || self.planFamily?.value == 2
    }
}

/// The `plan_credit_rate_limit` object returned for credit-based plans.
public struct StepFunPlanCreditRateLimit: Decodable, Sendable {
    public let subscriptionCreditLeftRate: StepFunFlexibleNumber?
    public let subscriptionCreditResetTime: StepFunFlexibleTimestamp?
    public let topupCreditLeftRate: StepFunFlexibleNumber?
    public let creditBuckets: [StepFunPlanCreditBucket]?

    enum CodingKeys: String, CodingKey {
        case subscriptionCreditLeftRate = "subscription_credit_left_rate"
        case subscriptionCreditResetTime = "subscription_credit_reset_time"
        case topupCreditLeftRate = "topup_credit_left_rate"
        case creditBuckets = "credit_buckets"
    }

    /// Combined remaining fraction across subscription + top-up credits.
    var totalCreditLeftRate: Double? {
        // Independent rates cannot be added. Weight only when every bucket has a usable balance.
        let fallback = self.subscriptionCreditLeftRate?.value ?? self.topupCreditLeftRate?.value
        guard let buckets = self.creditBuckets, !buckets.isEmpty else { return fallback }
        var total = 0.0
        var residual = 0.0
        for bucket in buckets {
            guard let size = bucket.creditTotal?.value, size.isFinite, size > 0,
                  let left = bucket.creditResidual?.value, left.isFinite, left >= 0, left <= size
            else { return fallback }
            total += size
            residual += left
        }
        return residual / total
    }
}

public struct StepFunPlanCreditBucket: Decodable, Sendable {
    public let creditTotal: StepFunFlexibleNumber?
    public let creditResidual: StepFunFlexibleNumber?
    public let expireAt: StepFunFlexibleTimestamp?
    public let nextResetAt: StepFunFlexibleTimestamp?

    enum CodingKeys: String, CodingKey {
        case creditTotal = "credit_total"
        case creditResidual = "credit_residual"
        case expireAt = "expire_at"
        case nextResetAt = "next_reset_at"
    }
}

// MARK: - Plan status response types

struct StepFunPlanStatusResponse: Decodable {
    let status: Int?
    let subscription: StepFunSubscription?

    var planName: String? {
        self.subscription?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct StepFunSubscription: Decodable {
    let name: String?
    let planType: Int?
    let planStatus: Int?

    enum CodingKeys: String, CodingKey {
        case name
        case planType = "plan_type"
        case planStatus = "status"
    }
}

// MARK: - Auth response types

private struct StepFunTokenResponse: Decodable {
    let accessToken: StepFunTokenPair?
    let refreshToken: StepFunTokenPair?
}

private struct StepFunTokenPair: Decodable {
    let raw: String
}

// MARK: - Domain snapshot

public struct StepFunUsageSnapshot: Sendable {
    public let fiveHourUsageLeftRate: Double
    public let weeklyUsageLeftRate: Double
    public let fiveHourUsageResetTime: Date
    public let weeklyUsageResetTime: Date
    public fileprivate(set) var planName: String?
    public let updatedAt: Date
    public let creditLeftRate: Double?
    public let creditResetTime: Date?
    public let isCreditPlan: Bool

    public init(
        fiveHourUsageLeftRate: Double,
        weeklyUsageLeftRate: Double,
        fiveHourUsageResetTime: Date,
        weeklyUsageResetTime: Date,
        planName: String? = nil,
        updatedAt: Date,
        creditLeftRate: Double? = nil,
        creditResetTime: Date? = nil,
        isCreditPlan: Bool = false)
    {
        self.fiveHourUsageLeftRate = fiveHourUsageLeftRate
        self.weeklyUsageLeftRate = weeklyUsageLeftRate
        self.fiveHourUsageResetTime = fiveHourUsageResetTime
        self.weeklyUsageResetTime = weeklyUsageResetTime
        self.planName = planName
        self.updatedAt = updatedAt
        self.creditLeftRate = creditLeftRate
        self.creditResetTime = creditResetTime
        self.isCreditPlan = isCreditPlan
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        let trimmedPlan = self.planName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let loginMethod = (trimmedPlan?.isEmpty ?? true) ? "password" : trimmedPlan

        let identity = ProviderIdentitySnapshot(
            providerID: .stepfun,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: loginMethod)

        func window(left: Double, minutes: Int?, reset: Date?) -> RateWindow {
            RateWindow(
                usedPercent: max(0, min(100, (1 - left) * 100)),
                windowMinutes: minutes,
                resetsAt: reset,
                resetDescription: reset.map { UsageFormatter.resetDescription(from: $0) })
        }

        let primary: RateWindow?
        let secondary: RateWindow?
        if self.isCreditPlan {
            // No rolling windows, and only a real reset can feed monthly pace.
            let minutes = self.creditResetTime.map { _ in ProviderPaceCapability.monthlyWindowSentinelMinutes }
            primary = self.creditLeftRate.map { window(left: $0, minutes: minutes, reset: self.creditResetTime) }
            secondary = nil
        } else {
            primary = window(left: self.fiveHourUsageLeftRate, minutes: 300, reset: self.fiveHourUsageResetTime)
            secondary = window(left: self.weeklyUsageLeftRate, minutes: 10080, reset: self.weeklyUsageResetTime)
        }
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            updatedAt: self.updatedAt,
            identity: identity)
    }
}

// MARK: - Errors

public enum StepFunUsageError: LocalizedError, Sendable {
    case missingCredentials
    case missingToken
    case networkError(String)
    case apiError(String)
    case parseFailed(String)
    case loginFailed(String)
    case tokenRefreshFailed(String)
    case deviceRegistrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Missing StepFun username or password. Set STEPFUN_USERNAME and STEPFUN_PASSWORD environment variables."
        case .missingToken:
            "Missing StepFun authentication token."
        case let .networkError(message):
            "StepFun network error: \(message)"
        case let .apiError(message):
            "StepFun API error: \(message)"
        case let .parseFailed(message):
            "Failed to parse StepFun response: \(message)"
        case let .loginFailed(message):
            "StepFun login failed: \(message)"
        case let .tokenRefreshFailed(message):
            "StepFun token refresh failed: \(message)"
        case let .deviceRegistrationFailed(message):
            "StepFun device registration failed: \(message)"
        }
    }
}

package struct StepFunStructuredUsageError: Error, Sendable {
    package let underlying: StepFunUsageError
    package let httpStatusCode: Int?
    package let providerCode: Int?

    package var detailMessage: String {
        switch self.underlying {
        case let .apiError(message), let .loginFailed(message), let .tokenRefreshFailed(message),
             let .deviceRegistrationFailed(message), let .networkError(message), let .parseFailed(message):
            message
        case .missingCredentials, .missingToken:
            self.underlying.localizedDescription
        }
    }
}

private struct StepFunErrorCodeEnvelope: Decodable {
    let code: Int?
}

// MARK: - Fetcher

public struct StepFunUsageFetcher: Sendable {
    private static let log = CodexBarLog.logger(LogCategories.provider(.stepfun, scope: "usage"))
    private static let dashboard = "api/step.openapi.devcenter.Dashboard"
    private static let passport = "passport/proto.api.passport.v1.PassportService"
    private static let timeoutSeconds: TimeInterval = 15

    /// Used before registration and when neither token carries a device ID.
    private static let defaultWebID = "c8a1002d2c457e758785a9979832217c7c0b884c"

    private static let baseHeaders: [String: String] = [
        "content-type": "application/json",
        "oasis-platform": "web",
        "oasis-webid": defaultWebID,
        "user-agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
            "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/147.0.0.0 Safari/537.36",
    ]

    /// Use the refresh half's device ID first. Claims can reject a mismatched token but never select a host.
    private static func webID(forToken token: String, region: StepFunRegion) throws -> String {
        var deviceID: String?
        for half in token.components(separatedBy: "...").reversed() {
            guard let claims = self.claims(from: half) else { continue }
            if let appID = claims["app_id"], region.appID != "\(appID)" {
                throw StepFunUsageError.apiError("The Oasis-Token does not match the selected StepFun region.")
            }
            if deviceID == nil {
                deviceID = SettingsValue.cleaned(claims["device_id"] as? String)
            }
        }
        return deviceID ?? self.defaultWebID
    }

    private static func claims(from jwt: String) -> [String: Any]? {
        let parts = jwt.components(separatedBy: ".")
        guard parts.count >= 2 else { return nil }
        var payload = parts[1]
        // base64url padding
        while payload.count % 4 != 0 {
            payload.append("=")
        }
        guard let data = Data(base64Encoded: payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
            of: "_",
            with: "/")),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json
    }

    // MARK: - Public API

    public static func login(
        username: String,
        password: String,
        region: StepFunRegion = .chinaMainland) async throws -> String
    {
        do {
            return try await self.loginStructured(username: username, password: password, region: region)
        } catch let structured as StepFunStructuredUsageError {
            throw structured.underlying
        }
    }

    package static func loginStructured(
        username: String,
        password: String,
        region: StepFunRegion = .chinaMainland) async throws -> String
    {
        let ingress = try await self.getIngressCookie(region: region)
        let registration = try self.request(region, path: "\(self.passport)/RegisterDevice", ingress: ingress)
        let anonymous = try await self.token(
            for: registration,
            region: region,
            responseName: "RegisterDevice",
            failure: StepFunUsageError.deviceRegistrationFailed)

        var login = try self.request(
            region, path: "\(self.passport)/SignInByPassword", token: anonymous, ingress: ingress)
        login.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        return try await self.tokenStructured(
            for: login,
            region: region,
            responseName: "login",
            failure: StepFunUsageError.loginFailed)
    }

    public static func refreshToken(token: String, region: StepFunRegion = .chinaMainland) async throws -> String {
        do {
            return try await self.refreshTokenStructured(token: token, region: region)
        } catch let structured as StepFunStructuredUsageError {
            throw structured.underlying
        }
    }

    package static func refreshTokenStructured(
        token: String,
        region: StepFunRegion = .chinaMainland) async throws -> String
    {
        let normalized = StepFunTokenNormalizer.normalize(token)
        guard !normalized.isEmpty else { throw StepFunUsageError.missingToken }
        var request = try self.request(region, path: "\(self.passport)/RefreshToken", token: normalized)
        request.setValue(normalized, forHTTPHeaderField: "Oasis-Token")
        return try await self.tokenStructured(
            for: request,
            region: region,
            responseName: "refresh",
            failure: StepFunUsageError.tokenRefreshFailed)
    }

    public static func fetchUsage(
        token: String,
        region: StepFunRegion = .chinaMainland) async throws -> StepFunUsageSnapshot
    {
        do {
            return try await self.fetchUsageStructured(token: token, region: region)
        } catch let structured as StepFunStructuredUsageError {
            throw structured.underlying
        }
    }

    package static func fetchUsageStructured(
        token: String,
        region: StepFunRegion = .chinaMainland) async throws -> StepFunUsageSnapshot
    {
        let normalized = StepFunTokenNormalizer.normalize(token)
        guard !normalized.isEmpty else { throw StepFunUsageError.missingToken }
        return try await self.queryUsageStructured(token: normalized, region: region)
    }

    public static func fetchUsage(
        username: String,
        password: String,
        region: StepFunRegion = .chinaMainland) async throws -> StepFunUsageSnapshot
    {
        let token = try await self.login(username: username, password: password, region: region)
        return try await self.queryUsage(token: token, region: region)
    }

    private static func request(
        _ region: StepFunRegion,
        path: String = "",
        token: String? = nil,
        ingress: String? = nil) throws -> URLRequest
    {
        let url = region.platformURL.appendingPathComponent(path)
        var request = URLRequest(url: url, timeoutInterval: self.timeoutSeconds)
        request.httpShouldHandleCookies = false
        request.allHTTPHeaderFields = self.baseHeaders
        request.setValue(region.appID, forHTTPHeaderField: "oasis-appid")
        guard !path.isEmpty else { return request }
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        var cookies: [String] = []
        if let token {
            let webID = try self.webID(forToken: token, region: region)
            request.setValue(webID, forHTTPHeaderField: "oasis-webid")
            cookies.append("Oasis-Token=\(token); Oasis-Webid=\(webID)")
        }
        if let ingress { cookies.append("INGRESSCOOKIE=\(ingress)") }
        request.setValue(cookies.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        return request
    }

    private static func getIngressCookie(region: StepFunRegion) async throws -> String {
        let response = try await ProviderHTTPClient.shared.response(for: self.request(region))
        let cookies = HTTPCookie.cookies(
            withResponseHeaderFields: ["Set-Cookie": response.response.value(forHTTPHeaderField: "Set-Cookie") ?? ""],
            for: region.platformURL)
        guard let ingressCookie = cookies.first(where: { $0.name == "INGRESSCOOKIE" })?.value,
              !ingressCookie.isEmpty
        else {
            throw StepFunUsageError.loginFailed("Could not obtain INGRESSCOOKIE")
        }
        return ingressCookie
    }

    private static func token(
        for request: URLRequest,
        region: StepFunRegion,
        responseName: String,
        failure: (String) -> StepFunUsageError) async throws -> String
    {
        do {
            return try await self.tokenStructured(
                for: request,
                region: region,
                responseName: responseName,
                failure: failure)
        } catch let structured as StepFunStructuredUsageError {
            throw structured.underlying
        }
    }

    private static func tokenStructured(
        for request: URLRequest,
        region: StepFunRegion,
        responseName: String,
        failure: (String) -> StepFunUsageError) async throws -> String
    {
        let operation = request.url?.lastPathComponent ?? responseName
        let response = try await ProviderHTTPClient.shared.response(for: request)
        guard response.statusCode == 200 else {
            let code = (try? JSONDecoder().decode(StepFunErrorCodeEnvelope.self, from: response.data))?.code
            throw StepFunStructuredUsageError(
                underlying: failure("HTTP \(response.statusCode)"),
                httpStatusCode: response.statusCode,
                providerCode: code)
        }

        let decoded: StepFunTokenResponse
        do {
            decoded = try JSONDecoder().decode(StepFunTokenResponse.self, from: response.data)
        } catch {
            throw StepFunUsageError.parseFailed("\(operation) response: \(error.localizedDescription)")
        }
        guard let access = decoded.accessToken?.raw, !access.isEmpty else {
            let code = (try? JSONDecoder().decode(StepFunErrorCodeEnvelope.self, from: response.data))?.code
            throw StepFunStructuredUsageError(
                underlying: failure("No access token in \(responseName) response"),
                httpStatusCode: response.statusCode,
                providerCode: code)
        }
        let refresh = decoded.refreshToken?.raw ?? ""
        let token = refresh.isEmpty ? access : "\(access)...\(refresh)"
        _ = try self.webID(forToken: token, region: region)
        return token
    }

    // MARK: - Query usage

    private static func queryUsage(token: String, region: StepFunRegion) async throws -> StepFunUsageSnapshot {
        do {
            return try await self.queryUsageStructured(token: token, region: region)
        } catch let structured as StepFunStructuredUsageError {
            throw structured.underlying
        }
    }

    private static func queryUsageStructured(
        token: String,
        region: StepFunRegion) async throws -> StepFunUsageSnapshot
    {
        let request = try self.request(region, path: "\(self.dashboard)/QueryStepPlanRateLimit", token: token)
        let response = try await ProviderHTTPClient.shared.response(for: request)
        let data = response.data
        guard response.statusCode == 200 else {
            let code = (try? JSONDecoder().decode(StepFunErrorCodeEnvelope.self, from: data))?.code
            throw StepFunStructuredUsageError(
                underlying: .apiError("HTTP \(response.statusCode)"),
                httpStatusCode: response.statusCode,
                providerCode: code)
        }

        var snapshot = try self.parseSnapshotStructured(data)
        snapshot.planName = try? await self.queryPlanStatus(token: token, region: region)
        return snapshot
    }

    private static func queryPlanStatus(token: String, region: StepFunRegion) async throws -> String? {
        let request = try self.request(region, path: "\(self.dashboard)/GetStepPlanStatus", token: token)
        let response = try await ProviderHTTPClient.shared.response(for: request)
        guard response.statusCode == 200 else {
            Self.log.debug("StepFun plan status request failed, skipping plan name")
            return nil
        }

        let decoded: StepFunPlanStatusResponse
        do {
            decoded = try JSONDecoder().decode(StepFunPlanStatusResponse.self, from: response.data)
        } catch {
            Self.log.debug("StepFun plan status parse failed: \(error.localizedDescription)")
            return nil
        }

        return decoded.planName
    }

    static func parseSnapshot(_ data: Data) throws -> StepFunUsageSnapshot {
        do {
            return try self.parseSnapshotStructured(data)
        } catch let structured as StepFunStructuredUsageError {
            throw structured.underlying
        }
    }

    private static func parseSnapshotStructured(_ data: Data) throws -> StepFunUsageSnapshot {
        let decoded: StepFunRateLimitResponse
        do {
            decoded = try JSONDecoder().decode(StepFunRateLimitResponse.self, from: data)
        } catch {
            throw StepFunUsageError.parseFailed(error.localizedDescription)
        }

        guard decoded.isSuccess else {
            let msg = [decoded.message, decoded.desc]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? decoded.code.map(String.init) ?? "unknown"
            throw StepFunStructuredUsageError(
                underlying: .apiError(msg),
                httpStatusCode: 200,
                providerCode: decoded.code)
        }

        let isCreditPlan = decoded.isCreditPlan
        guard isCreditPlan || (decoded.fiveHourUsageLeftRate != nil && decoded.weeklyUsageLeftRate != nil
            && decoded.fiveHourUsageResetTime != nil && decoded.weeklyUsageResetTime != nil)
        else { throw StepFunUsageError.parseFailed("Missing usage rate or reset time fields") }

        let creditLeftRate = decoded.planCreditRateLimit?.totalCreditLeftRate
            ?? decoded.subscriptionCreditLeftRate?.value
        let creditResetTime = (decoded.planCreditRateLimit?.subscriptionCreditResetTime
            ?? decoded.subscriptionCreditResetTime)
            .flatMap { $0.value > 0 ? Date(timeIntervalSince1970: TimeInterval($0.value)) : nil }

        let fiveHourReset = decoded.fiveHourUsageResetTime?.value ?? 0
        let weeklyReset = decoded.weeklyUsageResetTime?.value ?? 0
        return StepFunUsageSnapshot(
            fiveHourUsageLeftRate: decoded.fiveHourUsageLeftRate?.value ?? 0,
            weeklyUsageLeftRate: decoded.weeklyUsageLeftRate?.value ?? 0,
            fiveHourUsageResetTime: Date(timeIntervalSince1970: TimeInterval(fiveHourReset)),
            weeklyUsageResetTime: Date(timeIntervalSince1970: TimeInterval(weeklyReset)),
            updatedAt: Date(),
            creditLeftRate: creditLeftRate,
            creditResetTime: creditResetTime,
            isCreditPlan: isCreditPlan)
    }
}
