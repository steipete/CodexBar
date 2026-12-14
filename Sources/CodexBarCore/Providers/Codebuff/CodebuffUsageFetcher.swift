import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches live credit balance and subscription details from the Codebuff API.
/// Uses Bearer token auth against the public www.codebuff.com endpoints used by
/// the dashboard + the `codebuff` CLI.
public enum CodebuffUsageFetcher {
    private static let requestTimeoutSeconds: TimeInterval = 15
    /// Extra grace period to wait for the optional subscription endpoint after the
    /// primary usage call returns. Keeps the menu responsive when `/api/user/subscription`
    /// is slow or hangs while `/api/v1/usage` succeeds quickly.
    private static let subscriptionGraceSeconds: TimeInterval = 2

    public static func fetchUsage(
        apiKey: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        includeSubscription: Bool = true,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> CodebuffUsageSnapshot
    {
        try await self.fetchUsage(
            apiKey: apiKey,
            environment: environment,
            includeSubscription: includeSubscription,
            transport: transport,
            subscriptionGrace: .seconds(self.subscriptionGraceSeconds))
    }

    static func fetchUsage(
        apiKey: String,
        environment: [String: String],
        includeSubscription: Bool,
        transport: any ProviderHTTPTransport,
        subscriptionGrace: Duration) async throws -> CodebuffUsageSnapshot
    {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CodebuffUsageError.missingCredentials
        }
        try CodebuffSettingsReader.validateEndpointOverrides(environment: environment)

        let baseURL = CodebuffSettingsReader.apiURL(environment: environment)

        let (usageValues, subscriptionValues) = try await self.fetchPayloads(
            apiKey: trimmed,
            baseURL: baseURL,
            includeSubscription: includeSubscription,
            transport: transport,
            subscriptionGrace: subscriptionGrace)

        return CodebuffUsageSnapshot(
            creditsUsed: usageValues.used,
            creditsTotal: usageValues.total,
            creditsRemaining: usageValues.remaining,
            weeklyUsed: subscriptionValues?.weeklyUsed,
            weeklyLimit: subscriptionValues?.weeklyLimit,
            weeklyResetsAt: subscriptionValues?.weeklyResetsAt,
            billingPeriodEnd: subscriptionValues?.billingPeriodEnd,
            nextQuotaReset: usageValues.nextQuotaReset,
            tier: subscriptionValues?.tier,
            subscriptionStatus: subscriptionValues?.status,
            autoTopUpEnabled: usageValues.autoTopupEnabled,
            accountEmail: subscriptionValues?.email,
            updatedAt: Date())
    }

    private static func fetchPayloads(
        apiKey: String,
        baseURL: URL,
        includeSubscription: Bool,
        transport: any ProviderHTTPTransport,
        subscriptionGrace: Duration) async throws -> (UsagePayload, SubscriptionPayload?)
    {
        guard includeSubscription else {
            return try await (
                self.fetchUsagePayload(apiKey: apiKey, baseURL: baseURL, transport: transport),
                nil)
        }

        let subscriptionTask = Task {
            try await self.fetchSubscriptionPayload(
                apiKey: apiKey,
                baseURL: baseURL,
                transport: transport)
        }
        let usageValues: UsagePayload
        do {
            usageValues = try await withTaskCancellationHandler {
                try await self.fetchUsagePayload(
                    apiKey: apiKey,
                    baseURL: baseURL,
                    transport: transport)
            } onCancel: {
                subscriptionTask.cancel()
            }
            try Task.checkCancellation()
        } catch {
            subscriptionTask.cancel()
            throw error
        }
        let result = await BoundedTaskJoin(sourceTask: subscriptionTask).value(joinGrace: subscriptionGrace)
        if case .failure = result { subscriptionTask.cancel() }
        try Task.checkCancellation()
        if case let .value(subscription) = result { return (usageValues, subscription) }
        return (usageValues, nil)
    }

    // MARK: - Endpoint helpers

    struct UsagePayload {
        let used: Double?
        let total: Double?
        let remaining: Double?
        let nextQuotaReset: Date?
        let autoTopupEnabled: Bool?
    }

    struct SubscriptionPayload {
        let status: String?
        let tier: String?
        let billingPeriodEnd: Date?
        let weeklyUsed: Double?
        let weeklyLimit: Double?
        let weeklyResetsAt: Date?
        let email: String?
    }

    static func usageURL(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("/api/v1/usage")
    }

    static func subscriptionURL(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("/api/user/subscription")
    }

    static func statusError(for statusCode: Int) -> CodebuffUsageError? {
        switch statusCode {
        case 401, 403: .unauthorized
        case 404: .endpointNotFound
        case 500...599: .serviceUnavailable(statusCode)
        default: nil
        }
    }

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodebuffUsageError.parseFailed("Invalid JSON")
        }
        return root
    }

    static func parseUsagePayload(_ data: Data) throws -> UsagePayload {
        let root = try self.jsonObject(data)
        return UsagePayload(
            used: self.double(from: root["usage"]) ?? self.double(from: root["used"]),
            total: self.double(from: root["quota"]) ?? self.double(from: root["limit"]),
            remaining: self.double(from: root["remainingBalance"]) ?? self.double(from: root["remaining"]),
            nextQuotaReset: self.date(from: root["next_quota_reset"]),
            autoTopupEnabled: root["autoTopupEnabled"] as? Bool ?? root["auto_topup_enabled"] as? Bool)
    }

    static func parseSubscriptionPayload(_ data: Data) throws -> SubscriptionPayload {
        let root = try self.jsonObject(data)
        let subscription = root["subscription"] as? [String: Any]
        let rateLimit = root["rateLimit"] as? [String: Any]

        let tier = self.string(from: subscription?["displayName"])
            ?? self.string(from: root["displayName"])
            ?? self.string(from: subscription?["tier"])
            ?? self.string(from: root["tier"])
            ?? self.string(from: subscription?["scheduledTier"])
        return SubscriptionPayload(
            status: subscription?["status"] as? String,
            tier: tier,
            billingPeriodEnd: self.date(from: subscription?["billingPeriodEnd"])
                ?? self.date(from: subscription?["currentPeriodEnd"]),
            weeklyUsed: self.double(from: rateLimit?["weeklyUsed"]) ?? self.double(from: rateLimit?["used"]),
            weeklyLimit: self.double(from: rateLimit?["weeklyLimit"]) ?? self.double(from: rateLimit?["limit"]),
            weeklyResetsAt: self.date(from: rateLimit?["weeklyResetsAt"]),
            email: root["email"] as? String ?? (root["user"] as? [String: Any])?["email"] as? String)
    }

    // MARK: - Networking

    private static func fetchUsagePayload(
        apiKey: String,
        baseURL: URL,
        transport: any ProviderHTTPTransport) async throws -> UsagePayload
    {
        var request = URLRequest(url: self.usageURL(baseURL: baseURL))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["fingerprintId": "codexbar-usage"])

        let data = try await self.send(request, apiKey: apiKey, transport: transport)
        return try self.parseUsagePayload(data)
    }

    private static func fetchSubscriptionPayload(
        apiKey: String,
        baseURL: URL,
        transport: any ProviderHTTPTransport) async throws -> SubscriptionPayload
    {
        var request = URLRequest(url: self.subscriptionURL(baseURL: baseURL))
        request.httpMethod = "GET"
        let data = try await self.send(request, apiKey: apiKey, transport: transport)
        return try self.parseSubscriptionPayload(data)
    }

    private static func send(
        _ request: URLRequest,
        apiKey: String,
        transport: any ProviderHTTPTransport) async throws -> Data
    {
        var request = request
        request.timeoutInterval = self.requestTimeoutSeconds
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let response = try await transport.response(for: request)
            guard response.statusCode == 200 else {
                throw self.statusError(for: response.statusCode) ?? CodebuffUsageError.apiError(response.statusCode)
            }
            return response.data
        } catch let error as CodebuffUsageError {
            throw error
        } catch let error as URLError where error.code == .badServerResponse {
            throw CodebuffUsageError.networkError("Invalid response")
        } catch {
            throw CodebuffUsageError.networkError(error.localizedDescription)
        }
    }

    // MARK: - Value parsing

    private static func double(from value: Any?) -> Double? {
        let number = (value as? NSNumber)?.doubleValue
            ?? (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let number, number.isFinite else { return nil }
        return number
    }

    private static func string(from value: Any?) -> String? {
        switch value {
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber:
            let raw = number.doubleValue
            guard raw.isFinite else { return nil }
            return number.stringValue
        default:
            return nil
        }
    }

    private static func date(from value: Any?) -> Date? {
        if let text = value as? String,
           let date = ISO8601DateParser.parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            return date
        }
        guard let interval = self.double(from: value) else { return nil }
        return Date(timeIntervalSince1970: interval > 10_000_000_000 ? interval / 1000 : interval)
    }
}
