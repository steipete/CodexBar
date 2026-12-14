import Foundation

public struct AlibabaCodingPlanUsageSnapshot: Sendable {
    public let planName: String?
    public let fiveHourUsedQuota: Int?
    public let fiveHourTotalQuota: Int?
    public let fiveHourNextRefreshTime: Date?
    public let weeklyUsedQuota: Int?
    public let weeklyTotalQuota: Int?
    public let weeklyNextRefreshTime: Date?
    public let monthlyUsedQuota: Int?
    public let monthlyTotalQuota: Int?
    public let monthlyNextRefreshTime: Date?
    public let updatedAt: Date

    public init(
        planName: String?,
        fiveHourUsedQuota: Int?,
        fiveHourTotalQuota: Int?,
        fiveHourNextRefreshTime: Date?,
        weeklyUsedQuota: Int?,
        weeklyTotalQuota: Int?,
        weeklyNextRefreshTime: Date?,
        monthlyUsedQuota: Int?,
        monthlyTotalQuota: Int?,
        monthlyNextRefreshTime: Date?,
        updatedAt: Date)
    {
        self.planName = planName
        self.fiveHourUsedQuota = fiveHourUsedQuota
        self.fiveHourTotalQuota = fiveHourTotalQuota
        self.fiveHourNextRefreshTime = fiveHourNextRefreshTime
        self.weeklyUsedQuota = weeklyUsedQuota
        self.weeklyTotalQuota = weeklyTotalQuota
        self.weeklyNextRefreshTime = weeklyNextRefreshTime
        self.monthlyUsedQuota = monthlyUsedQuota
        self.monthlyTotalQuota = monthlyTotalQuota
        self.monthlyNextRefreshTime = monthlyNextRefreshTime
        self.updatedAt = updatedAt
    }
}

extension AlibabaCodingPlanUsageSnapshot {
    public func toUsageSnapshot() -> UsageSnapshot {
        let primary = Self.window(
            used: self.fiveHourUsedQuota,
            total: self.fiveHourTotalQuota,
            minutes: 5 * 60,
            reset: Self.normalizedFiveHourReset(self.fiveHourNextRefreshTime, updatedAt: self.updatedAt))
        let secondary = Self.window(
            used: self.weeklyUsedQuota,
            total: self.weeklyTotalQuota,
            minutes: 7 * 24 * 60,
            reset: self.weeklyNextRefreshTime)
        let tertiary = Self.window(
            used: self.monthlyUsedQuota,
            total: self.monthlyTotalQuota,
            minutes: 30 * 24 * 60,
            reset: self.monthlyNextRefreshTime)
        let loginMethod = self.planName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = ProviderIdentitySnapshot(
            providerID: .alibaba,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: loginMethod)

        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: tertiary,
            providerCost: nil,
            updatedAt: self.updatedAt,
            identity: identity)
    }

    private static func window(used: Int?, total: Int?, minutes: Int, reset: Date?) -> RateWindow? {
        guard let used, let total, total > 0 else { return nil }
        let normalizedUsed = max(0, min(used, total))
        return RateWindow(
            usedPercent: Double(normalizedUsed) / Double(total) * 100,
            windowMinutes: minutes,
            resetsAt: reset,
            resetDescription: "\(used) / \(total) used")
    }

    private static func normalizedFiveHourReset(_ raw: Date?, updatedAt: Date) -> Date? {
        guard let raw else { return nil }
        if raw.timeIntervalSince(updatedAt) >= 60 {
            return raw
        }

        let shifted = raw.addingTimeInterval(TimeInterval(5 * 60 * 60))
        if shifted.timeIntervalSince(updatedAt) >= 60 {
            return shifted
        }

        return updatedAt.addingTimeInterval(TimeInterval(5 * 60 * 60))
    }
}
