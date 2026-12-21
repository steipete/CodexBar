import Foundation

/// Parsed view of a Freebuff session response.
public struct FreebuffUsageSnapshot: Sendable {
    public let dailyLimit: Double?
    public let dailySpent: Double?
    public let dailyRemaining: Double?
    public let dailyResetAt: Date?
    public let dailyResetTimeZone: String?
    public let walletBalance: Double?
    public let accessTier: String?
    public let sessionStatus: String?
    public let sessionExpiresAt: Date?
    public let updatedAt: Date

    public init(
        dailyLimit: Double? = nil,
        dailySpent: Double? = nil,
        dailyRemaining: Double? = nil,
        dailyResetAt: Date? = nil,
        dailyResetTimeZone: String? = nil,
        walletBalance: Double? = nil,
        accessTier: String? = nil,
        sessionStatus: String? = nil,
        sessionExpiresAt: Date? = nil,
        updatedAt: Date = Date())
    {
        self.dailyLimit = dailyLimit
        self.dailySpent = dailySpent
        self.dailyRemaining = dailyRemaining
        self.dailyResetAt = dailyResetAt
        self.dailyResetTimeZone = dailyResetTimeZone
        self.walletBalance = walletBalance
        self.accessTier = accessTier
        self.sessionStatus = sessionStatus
        self.sessionExpiresAt = sessionExpiresAt
        self.updatedAt = updatedAt
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            primary: self.makeDailyWindow(),
            secondary: nil,
            details: self.makeDetailSections(),
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .freebuff,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: self.makeLoginMethod()))
    }

    private func makeDailyWindow() -> RateWindow? {
        let credits = CreditUsage(used: self.dailySpent, total: self.dailyLimit, remaining: self.dailyRemaining)
        let percent: Double
        if let total = credits.total, total > 0 {
            percent = UsagePercent(used: credits.used, limit: total).displayClamped
        } else {
            guard self.dailyRemaining != nil || self.dailySpent != nil else { return nil }
            // Without a usable limit, avoid showing a misleading healthy bar.
            percent = 100
        }
        // The daily reset is an absolute time (midnight Pacific from the server).
        // Do not put extra text in `resetDescription`: the UI prepends "Resets".
        return RateWindow(
            usedPercent: percent,
            windowMinutes: nil,
            resetsAt: self.dailyResetAt,
            resetDescription: nil)
    }

    /// The session API reports the balance in Freebucks. Freebuff now shows those values in
    /// hours, where 5 Freebucks equal 1 hour.
    static let freebucksPerHour: Double = 5

    static func hours(fromFreebucks value: Double) -> Double {
        value / Self.freebucksPerHour
    }

    /// Publishes the daily counters in hours next to the percentage bar.
    private func makeDetailSections() -> [ProviderDetailSection] {
        var rows: [ProviderDetailSection.Row] = []
        switch (self.dailySpent, self.dailyLimit) {
        case let (spent?, limit?):
            rows.append(.makeRow(
                label: "Daily hours",
                value: "\(Self.compactNumber(Self.hours(fromFreebucks: spent))) / " +
                    "\(Self.compactNumber(Self.hours(fromFreebucks: limit))) hrs used"))
        case let (spent?, nil):
            rows.append(.makeRow(
                label: "Daily hours",
                value: "\(Self.compactNumber(Self.hours(fromFreebucks: spent))) hrs used"))
        case let (nil, limit?):
            rows.append(.makeRow(
                label: "Daily hours",
                value: "\(Self.compactNumber(Self.hours(fromFreebucks: limit))) hrs limit"))
        case (nil, nil):
            break
        }
        if let remaining = self.dailyRemaining {
            rows.append(.makeRow(
                label: "Daily hours remaining",
                value: "\(Self.compactNumber(Self.hours(fromFreebucks: remaining))) hrs"))
        }
        return rows.isEmpty ? [] : [.makeSection(title: "Hours", rows: rows)]
    }

    private func makeLoginMethod() -> String? {
        var parts: [String] = []
        if let tier = self.accessTier?.trimmingCharacters(in: .whitespacesAndNewlines), !tier.isEmpty {
            parts.append(tier.capitalized)
        }
        if let wallet = self.walletBalance {
            parts.append("\(Self.compactNumber(Self.hours(fromFreebucks: wallet))) hrs in wallet")
        }
        if self.isSessionActive, let expiresAt = self.sessionExpiresAt {
            parts.append("session until \(Self.timeString(expiresAt))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var isSessionActive: Bool {
        self.sessionStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "active"
    }

    static func compactNumber(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.maximumFractionDigits = value >= 1000 ? 0 : 1
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }

    static func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.locale = .current
        return formatter.string(from: date)
    }
}
