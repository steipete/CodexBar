import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum IBMBobUsageError: LocalizedError, Sendable, Equatable {
    case missingCredentials
    case invalidCredentials
    case noSubscription
    case apiError(Int)
    case untrustedRegion(String)
    case parseFailed(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Missing IBM Bob API key. Add one in Settings or set BOBSHELL_API_KEY."
        case .invalidCredentials:
            "IBM Bob rejected the API key. Check that it is active and can read subscription usage."
        case .noSubscription:
            "IBM Bob returned no subscription instances or teams for this API key."
        case let .apiError(statusCode):
            "IBM Bob API returned HTTP \(statusCode)."
        case let .untrustedRegion(host):
            "IBM Bob returned an untrusted regional API host: \(host)."
        case let .parseFailed(message):
            "Could not parse IBM Bob usage: \(message)"
        case let .networkError(message):
            "IBM Bob network error: \(message)"
        }
    }
}

public struct IBMBobUsageSnapshot: Sendable, Equatable {
    public struct TeamUsage: Sendable, Equatable {
        public let instanceName: String
        public let teamName: String
        public let planName: String?
        public let usedBobcoins: Double
        public let limitBobcoins: Double?
        public let resetsAt: Date?
    }

    public let teams: [TeamUsage]
    public let updatedAt: Date

    public var usedBobcoins: Double {
        self.teams.reduce(0) { $0 + $1.usedBobcoins }
    }

    public var limitBobcoins: Double? {
        let limits = self.teams.compactMap(\.limitBobcoins)
        guard limits.count == self.teams.count, !limits.isEmpty else { return nil }
        return limits.reduce(0, +)
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        let used = self.usedBobcoins
        let limit = self.limitBobcoins
        let reset = self.teams.lazy.compactMap(\.resetsAt).min()
        let usedPercent = limit.flatMap { $0 > 0 ? min(100, max(0, used / $0 * 100)) : nil }
        let planNames = Set(self.teams.compactMap(\.planName)).sorted()

        let rows = self.teams.map { team in
            let label = team.teamName == team.instanceName
                ? team.teamName
                : "\(team.instanceName) · \(team.teamName)"
            return ProviderDetailSection.Row.makeRow(
                label: label,
                value: Self.summary(used: team.usedBobcoins, limit: team.limitBobcoins),
                secondaryValue: team.planName)
        }

        return UsageSnapshot(
            primary: RateWindow(
                usedPercent: usedPercent ?? 0,
                windowMinutes: ProviderPaceCapability.monthlyWindowSentinelMinutes,
                resetsAt: reset,
                resetDescription: Self.summary(used: used, limit: limit)),
            secondary: nil,
            details: [.makeSection(title: "Bobcoin usage", rows: rows)],
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .ibmbob,
                accountEmail: nil,
                accountOrganization: planNames.isEmpty ? nil : planNames.joined(separator: ", "),
                loginMethod: "API key"),
            dataConfidence: .exact)
    }

    private static func summary(used: Double, limit: Double?) -> String {
        limit.map { "\(self.bobcoins(used)) / \(self.bobcoins($0)) Bobcoins" } ?? "\(self.bobcoins(used)) Bobcoins used"
    }

    private static func bobcoins(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.2f", value)
    }
}

private struct IBMBobProfileResponse: Decodable {
    struct Instance: Decodable {
        struct Team: Decodable {
            let id: String
            let name: String?
            let budgetLimit: Double?
            let usage: Double?

            enum CodingKeys: String, CodingKey {
                case id
                case name
                case budgetLimit = "budget_limit"
                case usage
            }
        }

        let instanceID: String
        let instanceName: String?
        let legacyName: String?
        let userID: String?
        let planName: String?
        let refreshAt: IBMBobRefreshAt?
        let regionDomain: String?
        let teams: [Team]

        enum CodingKeys: String, CodingKey {
            case instanceID = "instance_id"
            case instanceName = "instance_name"
            case legacyName = "name"
            case userID = "user_id"
            case planName = "plan_name"
            case refreshAt = "refresh_at"
            case regionDomain = "region_domain"
            case teams
        }
    }

    let instances: [Instance]
}

private struct IBMBobRefreshAt: Decodable {
    let date: Date?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let seconds = try? container.decode(Double.self) {
            self.date = seconds.isFinite && seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        } else if let text = try? container.decode(String.self) {
            self.date = ISO8601DateParser.parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected IBM Bob refresh_at to be Unix seconds or an ISO-8601 string.")
        }
    }
}

private struct IBMBobTeamBudgetResponse: Decodable {
    let usage: Double
    let budgetLimit: Double?

    enum CodingKeys: String, CodingKey {
        case usage
        case budgetLimit = "budget_limit"
    }
}

public enum IBMBobUsageFetcher {
    private static let baseURL = URL(string: "https://api.us-east.bob.ibm.com")!
    private static let timeoutSeconds: TimeInterval = 20

    public static func fetchUsage(apiKey: String) async throws -> IBMBobUsageSnapshot {
        try await self.fetchUsage(apiKey: apiKey, transport: ProviderHTTPClient.shared)
    }

    static func fetchUsage(
        apiKey: String,
        transport: any ProviderHTTPTransport,
        now: Date = Date()) async throws -> IBMBobUsageSnapshot
    {
        let token = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw IBMBobUsageError.missingCredentials }

        let authorization = self.isJWT(token) ? "Bearer \(token)" : "Apikey \(token)"
        do {
            let profileResponse = try await transport.response(
                for: self.request(
                    url: self.baseURL.appending(path: "admin/v1/profile"),
                    authorization: authorization),
                retryPolicy: .transientIdempotent)
            try self.validate(profileResponse)
            let profile = try JSONDecoder().decode(IBMBobProfileResponse.self, from: profileResponse.data)

            var teamUsage: [IBMBobUsageSnapshot.TeamUsage] = []
            for instance in profile.instances {
                guard let userID = instance.userID, !userID.isEmpty else { continue }
                let regionalBaseURL = try self.regionalBaseURL(instance.regionDomain)
                let instanceName = Self.nonEmpty(instance.instanceName ?? instance.legacyName) ?? instance.instanceID
                let planName = Self.nonEmpty(instance.planName)
                for team in instance.teams where !team.id.isEmpty {
                    let url = regionalBaseURL
                        .appending(path: "admin/v1/teams")
                        .appending(path: team.id)
                        .appending(path: "users")
                        .appending(path: userID)
                    let response = try await transport.response(
                        for: self.request(
                            url: url,
                            authorization: authorization,
                            instanceID: instance.instanceID,
                            teamID: team.id),
                        retryPolicy: .transientIdempotent)
                    try self.validate(response)
                    let budget = try JSONDecoder().decode(IBMBobTeamBudgetResponse.self, from: response.data)
                    let limit = (budget.budgetLimit ?? team.budgetLimit).flatMap { $0 >= 0 ? $0 : nil }
                    teamUsage.append(IBMBobUsageSnapshot.TeamUsage(
                        instanceName: instanceName,
                        teamName: Self.nonEmpty(team.name) ?? team.id,
                        planName: planName,
                        usedBobcoins: max(0, budget.usage),
                        limitBobcoins: limit,
                        resetsAt: instance.refreshAt?.date))
                }
            }
            guard !teamUsage.isEmpty else { throw IBMBobUsageError.noSubscription }
            return IBMBobUsageSnapshot(teams: teamUsage, updatedAt: now)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as IBMBobUsageError {
            throw error
        } catch let error as DecodingError {
            throw IBMBobUsageError.parseFailed(error.localizedDescription)
        } catch {
            throw IBMBobUsageError.networkError(error.localizedDescription)
        }
    }

    private static func request(
        url: URL,
        authorization: String,
        instanceID: String? = nil,
        teamID: String? = nil) -> URLRequest
    {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = self.timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("CodexBar", forHTTPHeaderField: "User-Agent")
        if let instanceID {
            request.setValue(instanceID, forHTTPHeaderField: "x-instance-id")
        }
        if let teamID {
            request.setValue(teamID, forHTTPHeaderField: "x-team-id")
        }
        return request
    }

    private static func isJWT(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any]
        else {
            return false
        }
        return true
    }

    private static func regionalBaseURL(_ regionDomain: String?) throws -> URL {
        guard let domain = self.nonEmpty(regionDomain) else { return self.baseURL }
        let host = domain.lowercased().hasPrefix("api.") ? domain : "api.\(domain)"
        guard let url = URL(string: "https://\(host)"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.path.isEmpty,
              components.query == nil,
              components.fragment == nil,
              let parsedHost = url.host?.lowercased(),
              parsedHost == "bob.ibm.com" || parsedHost.hasSuffix(".bob.ibm.com")
        else {
            throw IBMBobUsageError.untrustedRegion(host)
        }
        return url
    }

    private static func validate(_ response: ProviderHTTPResponse) throws {
        switch response.statusCode {
        case 200..<300:
            return
        case 401, 403:
            throw IBMBobUsageError.invalidCredentials
        default:
            throw IBMBobUsageError.apiError(response.statusCode)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
