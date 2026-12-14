import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Stable provider-detail row ids and section title for the Copilot AI credit lane, so a feature
/// can find a row again (tests, menu card rendering).
public enum CopilotCreditDetailRows {
    public static let sectionTitle = "Credits"
    public static let seatRowID = "copilot-seat-credits"
}

public struct CopilotUsageFetcher: Sendable {
    public enum Error: Swift.Error, LocalizedError, Sendable {
        case subscriptionEnded

        public var errorDescription: String? {
            UsageFormatter.localized("Copilot subscription ended")
        }
    }

    public struct GitHubUserIdentity: Decodable, Equatable, Sendable {
        public let id: Int64
        public let login: String

        public init(id: Int64, login: String) {
            self.id = id
            self.login = login
        }
    }

    private let token: String
    private let enterpriseHost: String?
    private let seatEntitlement: Double?
    private let transport: any ProviderHTTPTransport

    public init(
        token: String,
        enterpriseHost: String? = nil,
        seatEntitlement: Double? = nil,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared)
    {
        self.token = token
        self.enterpriseHost = enterpriseHost
        self.seatEntitlement = seatEntitlement
        self.transport = transport
    }

    public static func apiHost(enterpriseHost: String?) -> String {
        let host = CopilotDeviceFlow.normalizedHost(enterpriseHost)
        return host.hasPrefix("api.") ? host : "api.\(host)"
    }

    public static func usageURL(enterpriseHost: String?) -> URL? {
        CopilotDeviceFlow.makeRequestURL(
            host: self.apiHost(enterpriseHost: enterpriseHost),
            path: "/copilot_internal/user")
    }

    public func fetch() async throws -> UsageSnapshot {
        guard let url = Self.usageURL(enterpriseHost: self.enterpriseHost) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        // Use the GitHub OAuth token directly, not the Copilot token.
        request.setValue("token \(self.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("vscode/1.96.2", forHTTPHeaderField: "Editor-Version")
        request.setValue("copilot-chat/0.26.7", forHTTPHeaderField: "Editor-Plugin-Version")
        request.setValue("GitHubCopilotChat/0.26.7", forHTTPHeaderField: "User-Agent")
        request.setValue("2025-04-01", forHTTPHeaderField: "X-Github-Api-Version")
        let response = try await self.transport.response(for: request)
        try Self.requireSuccess(response)
        let usage = try JSONDecoder().decode(CopilotUsageResponse.self, from: response.data)
        return try self.snapshot(from: usage)
    }

    func snapshot(from usage: CopilotUsageResponse) throws -> UsageSnapshot {
        if usage.accessTypeSKU == "subscription_ended" {
            throw Error.subscriptionEnded
        }
        let resetsAt = Self.parseQuotaResetDate(usage.quotaResetDate)
        let premiumSnapshot = usage.quotaSnapshots.premiumInteractions
        let chatSnapshot = usage.quotaSnapshots.chat
        // Token billing can retain a full legacy quota and zero credits even after reporting overage.
        let premiumUsageUnavailable = usage.tokenBasedBilling && premiumSnapshot?.hasContradictoryZeroUsage == true
        let premium = premiumUsageUnavailable ? nil : Self.makeRateWindow(from: premiumSnapshot, resetsAt: resetsAt)
        let chat = Self.makeRateWindow(from: chatSnapshot, resetsAt: resetsAt)
        let hasUnlimitedQuota = premiumSnapshot?.unlimited == true || chatSnapshot?.unlimited == true
        let creditsUsed = premiumUsageUnavailable ? nil : (premiumSnapshot?.creditsUsed ?? chatSnapshot?.creditsUsed)
        let details: [ProviderDetailSection] = if premiumUsageUnavailable {
            [.makeSection(title: CopilotCreditDetailRows.sectionTitle, rows: [
                .makeRow(label: "Status", value: UsageFormatter.localized("Unavailable")),
            ])]
        } else {
            Self.makeCreditDetails(
                creditsUsed: creditsUsed,
                seatEntitlement: self.seatEntitlement,
                tokenBasedBilling: usage.tokenBasedBilling,
                hasUnlimitedQuota: hasUnlimitedQuota,
                resetsAt: resetsAt)
        }

        // Chat stays in the secondary slot even on chat-only plans.
        guard premium != nil || chat != nil || usage.tokenBasedBilling || hasUnlimitedQuota else {
            throw URLError(.cannotDecodeRawData)
        }

        let identity = ProviderIdentitySnapshot(
            providerID: .copilot,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: usage.copilotPlan.capitalized)
        return UsageSnapshot(
            primary: premium,
            secondary: chat,
            details: details,
            copilotMeteredZeroCredits: creditsUsed == 0 && !usage.tokenBasedBilling && !hasUnlimitedQuota,
            updatedAt: Date(),
            identity: identity)
    }

    public static func fetchGitHubUsername(token: String) async throws -> String {
        try await self.fetchGitHubIdentity(token: token).login
    }

    public static func fetchGitHubIdentity(
        token: String,
        enterpriseHost: String? = nil,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared)
        async throws -> GitHubUserIdentity
    {
        guard let url = CopilotDeviceFlow.makeRequestURL(
            host: self.apiHost(enterpriseHost: enterpriseHost), path: "/user")
        else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let response = try await transport.response(for: request)
        try Self.requireSuccess(response)
        return try JSONDecoder().decode(GitHubUserIdentity.self, from: response.data)
    }

    private static func requireSuccess(_ response: ProviderHTTPResponse) throws {
        switch response.statusCode {
        case 200: return
        case 401, 403: throw URLError(.userAuthenticationRequired)
        default: throw URLError(.badServerResponse)
        }
    }

    static func makeRateWindow(
        from snapshot: CopilotUsageResponse.QuotaSnapshot?,
        resetsAt: Date? = nil) -> RateWindow?
    {
        guard let snapshot, !snapshot.unlimited, !snapshot.isPlaceholder, snapshot.hasPercentRemaining else {
            return nil
        }
        let overQuotaDescription = snapshot.overQuotaUsedPercent.map { used in
            String(format: "%.0f%% used", used)
        }

        return RateWindow(
            usedPercent: snapshot.usedPercent,
            windowMinutes: nil,
            resetsAt: resetsAt,
            resetDescription: overQuotaDescription)
    }

    static func makeCreditDetails(
        creditsUsed: Double?,
        seatEntitlement: Double?,
        tokenBasedBilling: Bool,
        hasUnlimitedQuota: Bool,
        resetsAt: Date?) -> [ProviderDetailSection]
    {
        guard let creditsUsed else { return [] }
        // Metered seats also report zero credits. Only show that zero with a configured allowance.
        guard tokenBasedBilling || hasUnlimitedQuota || creditsUsed > 0 || seatEntitlement != nil else { return [] }
        let usedLabel = UsageFormatter.creditsNumberString(from: creditsUsed)
        let row = ProviderDetailSection.Row.makeRow(
            id: CopilotCreditDetailRows.seatRowID,
            label: "Credits used",
            value: seatEntitlement
                .map { "\(usedLabel) / \(UsageFormatter.creditsNumberString(from: $0))" } ?? usedLabel,
            secondaryValue: resetsAt.map { UsageFormatter.resetDescription(from: $0) },
            progress: seatEntitlement.map { .makeProgress(used: creditsUsed, total: $0) },
            usageValue: creditsUsed)
        return [.makeSection(title: CopilotCreditDetailRows.sectionTitle, rows: [row])]
    }

    static func parseQuotaResetDate(_ value: String?) -> Date? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        if let date = ISO8601DateParser.parse(raw) {
            return date
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.isLenient = false
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: raw)
    }
}
