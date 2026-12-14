import Foundation

/// Parsed view of a Codebuff usage + subscription response pair.
public struct CodebuffUsageSnapshot: Sendable {
    public let creditsUsed: Double?
    public let creditsTotal: Double?
    public let creditsRemaining: Double?
    public let weeklyUsed: Double?
    public let weeklyLimit: Double?
    public let weeklyResetsAt: Date?
    public let billingPeriodEnd: Date?
    public let nextQuotaReset: Date?
    public let tier: String?
    public let subscriptionStatus: String?
    public let autoTopUpEnabled: Bool?
    public let accountEmail: String?
    public let updatedAt: Date

    public init(
        creditsUsed: Double? = nil,
        creditsTotal: Double? = nil,
        creditsRemaining: Double? = nil,
        weeklyUsed: Double? = nil,
        weeklyLimit: Double? = nil,
        weeklyResetsAt: Date? = nil,
        billingPeriodEnd: Date? = nil,
        nextQuotaReset: Date? = nil,
        tier: String? = nil,
        subscriptionStatus: String? = nil,
        autoTopUpEnabled: Bool? = nil,
        accountEmail: String? = nil,
        updatedAt: Date = Date())
    {
        self.creditsUsed = creditsUsed
        self.creditsTotal = creditsTotal
        self.creditsRemaining = creditsRemaining
        self.weeklyUsed = weeklyUsed
        self.weeklyLimit = weeklyLimit
        self.weeklyResetsAt = weeklyResetsAt
        self.billingPeriodEnd = billingPeriodEnd
        self.nextQuotaReset = nextQuotaReset
        self.tier = tier
        self.subscriptionStatus = subscriptionStatus
        self.autoTopUpEnabled = autoTopUpEnabled
        self.accountEmail = accountEmail
        self.updatedAt = updatedAt
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            primary: self.makeCreditsWindow(),
            secondary: self.makeWeeklyWindow(),
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .codebuff,
                accountEmail: self.accountEmail,
                accountOrganization: nil,
                loginMethod: self.makeLoginMethod()))
    }

    private func makeCreditsWindow() -> RateWindow? {
        let credits = CreditUsage(used: self.creditsUsed, total: self.creditsTotal, remaining: self.creditsRemaining)
        let percent: Double
        if let total = credits.total, total > 0 {
            percent = UsagePercent(used: credits.used, limit: total).displayClamped
        } else {
            guard self.creditsRemaining != nil || self.creditsUsed != nil else { return nil }
            // Without a usable quota, avoid showing a misleading healthy bar.
            percent = 100
        }
        // Balance belongs in the account panel. Generic reset lines would prepend "Resets".
        return RateWindow(
            usedPercent: percent,
            windowMinutes: nil,
            resetsAt: self.nextQuotaReset,
            resetDescription: nil)
    }

    private func makeWeeklyWindow() -> RateWindow? {
        guard let limit = self.weeklyLimit, limit > 0 else { return nil }
        let used = max(0, self.weeklyUsed ?? 0)
        let percent = UsagePercent(used: used, limit: limit).displayClamped
        // Same reasoning as above: avoid encoding non-reset detail in `resetDescription`.
        return RateWindow(
            usedPercent: percent,
            windowMinutes: 7 * 24 * 60,
            resetsAt: self.weeklyResetsAt,
            resetDescription: nil)
    }

    private func makeLoginMethod() -> String? {
        var parts: [String] = []
        if let tier = self.tier?.trimmingCharacters(in: .whitespacesAndNewlines), !tier.isEmpty {
            parts.append(tier.capitalized)
        }
        if let remaining = self.creditsRemaining {
            parts.append("\(Self.compactNumber(remaining)) remaining")
        }
        if self.autoTopUpEnabled == true {
            parts.append("auto top-up")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func compactNumber(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.maximumFractionDigits = value >= 1000 ? 0 : 1
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }
}
