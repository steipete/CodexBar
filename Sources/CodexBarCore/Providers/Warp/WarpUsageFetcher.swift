import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WarpUsageSnapshot: Sendable {
    public let requestLimit: Int
    public let requestsUsed: Int
    public let nextRefreshTime: Date?
    public let isUnlimited: Bool
    public let updatedAt: Date
    // Combined bonus credits (user-level + workspace-level)
    public let bonusCreditsRemaining: Int
    public let bonusCreditsTotal: Int
    // Earliest expiring bonus batch with remaining credits
    public let bonusNextExpiration: Date?
    public let bonusNextExpirationRemaining: Int

    public init(
        requestLimit: Int,
        requestsUsed: Int,
        nextRefreshTime: Date?,
        isUnlimited: Bool,
        updatedAt: Date,
        bonusCreditsRemaining: Int = 0,
        bonusCreditsTotal: Int = 0,
        bonusNextExpiration: Date? = nil,
        bonusNextExpirationRemaining: Int = 0)
    {
        self.requestLimit = requestLimit
        self.requestsUsed = requestsUsed
        self.nextRefreshTime = nextRefreshTime
        self.isUnlimited = isUnlimited
        self.updatedAt = updatedAt
        self.bonusCreditsRemaining = bonusCreditsRemaining
        self.bonusCreditsTotal = bonusCreditsTotal
        self.bonusNextExpiration = bonusNextExpiration
        self.bonusNextExpirationRemaining = bonusNextExpirationRemaining
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        let primary = RateWindow(
            usedPercent: self.isUnlimited ? 0 : Self.usedPercent(self.requestsUsed, limit: self.requestLimit),
            windowMinutes: nil,
            resetsAt: self.isUnlimited ? nil : self.nextRefreshTime,
            resetDescription: self.isUnlimited ? "Unlimited" : "\(self.requestsUsed)/\(self.requestLimit) credits")
        return UsageSnapshot(
            primary: primary,
            secondary: self.bonusWindow,
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .warp, accountEmail: nil, accountOrganization: nil, loginMethod: nil))
    }

    private static func usedPercent(_ used: Int, limit: Int) -> Double {
        guard limit > 0 else { return 0 }
        return min(100, max(0, Double(used) / Double(limit) * 100))
    }

    private var bonusWindow: RateWindow? {
        guard self.bonusCreditsTotal > 0 || self.bonusCreditsRemaining > 0 else { return nil }
        var detail: String?
        if self.bonusCreditsRemaining > 0, let expiry = self.bonusNextExpiration,
           self.bonusNextExpirationRemaining > 0
        {
            let dateText = expiry.formatted(date: .abbreviated, time: .shortened)
            detail = "\(self.bonusNextExpirationRemaining) credits expires on \(dateText)"
        }
        let used = self.bonusCreditsTotal > 0 ? self.bonusCreditsTotal - self.bonusCreditsRemaining : 0
        return RateWindow(
            usedPercent: Self.usedPercent(used, limit: self.bonusCreditsTotal),
            windowMinutes: nil,
            resetsAt: nil,
            resetDescription: detail)
    }
}

public enum WarpUsageError: LocalizedError, Sendable {
    case missingCredentials
    case networkError(String)
    case apiError(Int, String)
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Missing Warp API key."
        case let .networkError(message):
            "Warp network error: \(message)"
        case let .apiError(code, message):
            "Warp API error (\(code)): \(message)"
        case let .parseFailed(message):
            "Failed to parse Warp response: \(message)"
        }
    }
}

public struct WarpUsageFetcher: Sendable {
    private static let log = CodexBarLog.logger(LogCategories.provider(.warp, scope: "usage"))
    private static let apiURL = URL(string: "https://app.warp.dev/graphql/v2?op=GetRequestLimitInfo")!
    private static let clientID = "warp-app"
    /// Warp's GraphQL endpoint is fronted by an edge limiter that returns HTTP 429 ("Rate exceeded.")
    /// unless the User-Agent matches the official client pattern (e.g. "Warp/1.0").
    private static let userAgent = "Warp/1.0"

    private static let graphQLQuery = """
    query GetRequestLimitInfo($requestContext: RequestContext!) {
      user(requestContext: $requestContext) {
        __typename
        ... on UserOutput {
          user {
            requestLimitInfo {
              isUnlimited
              nextRefreshTime
              requestLimit
              requestsUsedSinceLastRefresh
            }
            bonusGrants {
              requestCreditsGranted
              requestCreditsRemaining
              expiration
            }
            workspaces {
              bonusGrantsInfo {
                grants {
                  requestCreditsGranted
                  requestCreditsRemaining
                  expiration
                }
              }
            }
          }
        }
      }
    }
    """

    public static func fetchUsage(apiKey: String) async throws -> WarpUsageSnapshot {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WarpUsageError.missingCredentials
        }

        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let osVersionString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"

        var request = URLRequest(url: self.apiURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(self.clientID, forHTTPHeaderField: "x-warp-client-id")
        request.setValue("macOS", forHTTPHeaderField: "x-warp-os-category")
        request.setValue("macOS", forHTTPHeaderField: "x-warp-os-name")
        request.setValue(osVersionString, forHTTPHeaderField: "x-warp-os-version")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(self.userAgent, forHTTPHeaderField: "User-Agent")

        let variables: [String: Any] = [
            "requestContext": [
                "clientContext": [:] as [String: Any],
                "osContext": [
                    "category": "macOS",
                    "name": "macOS",
                    "version": osVersionString,
                ] as [String: Any],
            ] as [String: Any],
        ]

        let body: [String: Any] = [
            "query": self.graphQLQuery,
            "variables": variables,
            "operationName": "GetRequestLimitInfo",
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let response = try await ProviderHTTPClient.shared.response(for: request)
        let data = response.data
        guard response.statusCode == 200 else {
            let summary = Self.apiErrorSummary(statusCode: response.statusCode, data: data)
            Self.log.error("Warp API returned \(response.statusCode): \(summary)")
            throw WarpUsageError.apiError(response.statusCode, summary)
        }

        do {
            let snapshot = try Self.parseResponse(data: data)
            Self.log.debug(
                "Warp usage parsed requestLimit=\(snapshot.requestLimit) requestsUsed=\(snapshot.requestsUsed) "
                    + "bonusRemaining=\(snapshot.bonusCreditsRemaining) bonusTotal=\(snapshot.bonusCreditsTotal) "
                    + "isUnlimited=\(snapshot.isUnlimited)")
            return snapshot
        } catch {
            Self.log.error("Warp response parse failed bytes=\(data.count) error=\(error.localizedDescription)")
            throw error
        }
    }

    static func parseResponse(data: Data) throws -> WarpUsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let json = root as? [String: Any]
        else {
            throw WarpUsageError.parseFailed("Root JSON is not an object.")
        }

        if let rawErrors = json["errors"] as? [Any], !rawErrors.isEmpty {
            let summary = self.graphQLErrorSummary(rawErrors) ?? "GraphQL request failed."
            throw WarpUsageError.apiError(200, summary)
        }

        guard let dataObj = json["data"] as? [String: Any],
              let userObj = dataObj["user"] as? [String: Any]
        else {
            throw WarpUsageError.parseFailed("Missing data.user in response.")
        }

        let typeName = (userObj["__typename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let innerUserObj = userObj["user"] as? [String: Any],
              let limitInfo = innerUserObj["requestLimitInfo"] as? [String: Any]
        else {
            if let typeName, !typeName.isEmpty, typeName != "UserOutput" {
                throw WarpUsageError.parseFailed("Unexpected user type '\(typeName)'.")
            }
            throw WarpUsageError.parseFailed("Unable to extract requestLimitInfo from response.")
        }

        let bonus = Self.parseBonusCredits(from: innerUserObj)
        return WarpUsageSnapshot(
            requestLimit: self.intValue(limitInfo["requestLimit"]),
            requestsUsed: self.intValue(limitInfo["requestsUsedSinceLastRefresh"]),
            nextRefreshTime: ISO8601DateParser.parse(limitInfo["nextRefreshTime"] as? String),
            isUnlimited: Self.boolValue(limitInfo["isUnlimited"]),
            updatedAt: Date(),
            bonusCreditsRemaining: bonus.remaining,
            bonusCreditsTotal: bonus.total,
            bonusNextExpiration: bonus.nextExpiration,
            bonusNextExpirationRemaining: bonus.nextExpirationRemaining)
    }

    private struct BonusSummary {
        var remaining = 0
        var total = 0
        var nextExpiration: Date?
        var nextExpirationRemaining = 0
    }

    private static func parseBonusCredits(from userObj: [String: Any]) -> BonusSummary {
        let userGrants = userObj["bonusGrants"] as? [[String: Any]] ?? []
        let workspaceGrants = (userObj["workspaces"] as? [[String: Any]] ?? []).flatMap { workspace in
            let info = workspace["bonusGrantsInfo"] as? [String: Any]
            return info?["grants"] as? [[String: Any]] ?? []
        }
        var bonus = BonusSummary()
        var expiring: [(date: Date, remaining: Int)] = []
        for grant in userGrants + workspaceGrants {
            let remaining = self.intValue(grant["requestCreditsRemaining"])
            bonus.remaining += remaining
            bonus.total += self.intValue(grant["requestCreditsGranted"])
            if remaining > 0, let date = ISO8601DateParser.parse(grant["expiration"] as? String) {
                expiring.append((date, remaining))
            }
        }

        guard let earliest = expiring.min(by: { $0.date < $1.date }) else { return bonus }
        // Warp groups grants expiring in the same second, but displays the exact earliest time.
        bonus.nextExpiration = earliest.date
        let second = Int(earliest.date.timeIntervalSince1970)
        for item in expiring where Int(item.date.timeIntervalSince1970) == second {
            bonus.nextExpirationRemaining += item.remaining
        }
        return bonus
    }

    private static func intValue(_ value: Any?) -> Int {
        if let int = value as? Int { return int }
        if let num = value as? NSNumber { return num.intValue }
        if let text = value as? String, let int = Int(text) { return int }
        return 0
    }

    private static func boolValue(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        guard let text = value as? String else { return false }
        return ["true", "1", "yes"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func message(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    private static func graphQLErrorSummary(_ errors: [Any]) -> String? {
        let messages = errors.lazy.compactMap { error in
            self.message((error as? [String: Any])?["message"] ?? error)
        }.prefix(3).joined(separator: " | ")
        return messages.isEmpty ? nil : messages
    }

    static func apiErrorSummary(statusCode: Int, data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let json = root as? [String: Any]
        else {
            guard let text = self.message(String(data: data, encoding: .utf8)) else {
                return "Unexpected response body (\(data.count) bytes)."
            }
            return self.compactSummaryText(text)
        }
        if let summary = (json["errors"] as? [Any]).flatMap(self.graphQLErrorSummary)
            ?? self.message(json["error"]) ?? self.message(json["message"])
        {
            return self.compactSummaryText(summary)
        }
        return "HTTP \(statusCode) (\(data.count) bytes)."
    }

    private static func compactSummaryText(_ text: String) -> String {
        let maxLength = 200
        let collapsed = text
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.count <= maxLength ? collapsed : String(collapsed.prefix(maxLength)) + "..."
    }
}
