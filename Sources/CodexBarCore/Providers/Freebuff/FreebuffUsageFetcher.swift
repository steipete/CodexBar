import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches Freebuff daily Freebucks usage from `GET /api/v1/freebuff/session`.
///
/// This endpoint is unofficial and can change without notice. All field reads are
/// optional, so a changed response fails soft instead of crashing.
public enum FreebuffUsageFetcher {
    static let requestTimeoutSeconds: TimeInterval = 15

    public static func fetchUsage(
        apiKey: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> FreebuffUsageSnapshot
    {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FreebuffUsageError.missingCredentials
        }
        try FreebuffSettingsReader.validateEndpointOverrides(environment: environment)

        let baseURL = FreebuffSettingsReader.apiURL(environment: environment)
        let request = self.makeRequest(apiKey: trimmed, baseURL: baseURL)
        let data = try await self.send(request, transport: transport)
        return try self.parseSessionPayload(data)
    }

    // MARK: - Endpoint helpers

    static func sessionURL(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("/api/v1/freebuff/session")
    }

    static func statusError(for statusCode: Int) -> FreebuffUsageError? {
        switch statusCode {
        case 401: .unauthorized
        // A 403 is not a bad token by itself. Typed blocked bodies are decoded before this
        // mapping; any other 403 must not clear the cached credential.
        case 403: .apiError(403)
        case 404: .endpointNotFound
        case 429: .rateLimited
        case 500...599: .serviceUnavailable(statusCode)
        case 200: nil
        default: .apiError(statusCode)
        }
    }

    static func makeRequest(apiKey: String, baseURL: URL, appVersion: String? = nil) -> URLRequest {
        var request = URLRequest(url: self.sessionURL(baseURL: baseURL))
        // GET only. Never call POST or DELETE on this endpoint:
        // POST starts a Freebuff session and spends Freebucks. DELETE releases and refunds.
        request.httpMethod = "GET"
        request.timeoutInterval = self.requestTimeoutSeconds
        request.httpBody = nil
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "CodexBar/\(appVersion ?? self.appVersion) (Freebuff)",
            forHTTPHeaderField: "User-Agent")
        return request
    }

    private static var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "development" : trimmed
    }

    // MARK: - Parsing

    static func parseSessionPayload(_ data: Data) throws -> FreebuffUsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FreebuffUsageError.parseFailed("Invalid JSON")
        }
        if (root["banned"] as? Bool) == true || self.string(from: root["error"]) != nil {
            throw FreebuffUsageError.accountSuspended
        }
        switch self.string(from: root["status"])?.lowercased() {
        case "banned":
            throw FreebuffUsageError.accountSuspended
        case "country_blocked":
            throw FreebuffUsageError.countryBlocked(
                countryCode: self.string(from: root["countryCode"]),
                message: self.string(from: root["message"]))
        default:
            break
        }

        // The server sends `freebucks` only to accounts in the rollout audience.
        // A missing block means "no data", not an error.
        let freebucks = root["freebucks"] as? [String: Any]
        let daily = freebucks?["daily"] as? [String: Any]
        let wallet = freebucks?["wallet"] as? [String: Any]

        var limit = self.double(from: daily?["limit"])
        if let value = limit, !value.isFinite || value < 0 {
            limit = nil
        }
        let spent = self.double(from: daily?["spent"])
        let remaining = self.double(from: daily?["remaining"]).map { max(0, $0) }
        let walletBalance = self.double(from: wallet?["balance"]).map { max(0, $0) }

        return FreebuffUsageSnapshot(
            dailyLimit: limit,
            dailySpent: spent,
            dailyRemaining: remaining,
            dailyResetAt: self.date(from: daily?["resetAt"]),
            dailyResetTimeZone: self.string(from: daily?["resetTimeZone"]),
            walletBalance: walletBalance,
            accessTier: self.string(from: root["accessTier"]),
            sessionStatus: self.string(from: root["status"]),
            sessionExpiresAt: self.date(from: root["expiresAt"]),
            updatedAt: Date())
    }

    // MARK: - Networking

    /// HTTP 403 bodies with a typed status describe a blocked account, not a bad token.
    /// Keep the credentials in that case and return an actionable error.
    static func blockedAccountError(from data: Data) -> FreebuffUsageError? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = self.string(from: root["status"])?.lowercased()
        else { return nil }
        switch status {
        case "banned":
            return .accountSuspended
        case "country_blocked":
            return .countryBlocked(
                countryCode: self.string(from: root["countryCode"]),
                message: self.string(from: root["message"]))
        default:
            return nil
        }
    }

    private static func send(
        _ request: URLRequest,
        transport: any ProviderHTTPTransport) async throws -> Data
    {
        do {
            let response = try await transport.response(for: request)
            if response.statusCode == 403,
               let blocked = self.blockedAccountError(from: response.data)
            {
                throw blocked
            }
            guard response.statusCode == 200 else {
                throw self.statusError(for: response.statusCode)
                    ?? FreebuffUsageError.apiError(response.statusCode)
            }
            return response.data
        } catch let error as FreebuffUsageError {
            throw error
        } catch let error as URLError where error.code == .badServerResponse {
            throw FreebuffUsageError.networkError("Invalid response")
        } catch {
            throw FreebuffUsageError.networkError(error.localizedDescription)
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
