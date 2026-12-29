import Foundation

public struct OpenCodeUsageSnapshot: Sendable {
    /// Console reset countdowns truncate to whole seconds; treat that rounding as the same instant.
    private static let renewalCoverageTolerance: TimeInterval = 1

    /// Spend of a pay-as-you-go Zen workspace, which bills per request instead of
    /// exposing the rolling/weekly quota windows subscription workspaces report.
    public struct PayAsYouGoUsage: Equatable, Sendable {
        public enum Period: Equatable, Sendable {
            case monthly
            case last30Days
        }

        public let monthlyUsageUSD: Double
        public let monthlyLimitUSD: Double?
        public let balanceUSD: Double?
        public let period: Period

        public init(monthlyUsageUSD: Double, monthlyLimitUSD: Double?, balanceUSD: Double?) {
            self.init(
                monthlyUsageUSD: monthlyUsageUSD,
                monthlyLimitUSD: monthlyLimitUSD,
                balanceUSD: balanceUSD,
                period: .monthly)
        }

        public init(monthlyUsageUSD: Double, monthlyLimitUSD: Double?, balanceUSD: Double?, period: Period) {
            self.monthlyUsageUSD = monthlyUsageUSD
            self.monthlyLimitUSD = monthlyLimitUSD
            self.balanceUSD = balanceUSD
            self.period = period
        }

        /// Percent of the configured monthly limit consumed. Rolling spend cannot be compared
        /// with a calendar-month limit, so it has no percentage even if a limit is supplied.
        public var usedPercent: Double? {
            guard self.period == .monthly, let limit = self.monthlyLimitUSD, limit > 0 else { return nil }
            return min(100, max(0, (self.monthlyUsageUSD / limit) * 100))
        }
    }

    public let hasWeeklyUsage: Bool
    public let hasMonthlyUsage: Bool
    public let rollingUsagePercent: Double
    public let weeklyUsagePercent: Double
    public let monthlyUsagePercent: Double
    /// Keep the existing integer API while preserving unknown Console resets when rendering windows.
    public var rollingResetInSec: Int {
        self.rollingReset ?? 0
    }

    public var weeklyResetInSec: Int {
        self.weeklyReset ?? 0
    }

    private let rollingReset: Int?
    private let weeklyReset: Int?
    private let monthlyReset: Int?
    public let renewsAt: Date?
    public let payAsYouGo: PayAsYouGoUsage?
    public let updatedAt: Date

    public init(
        rollingUsagePercent: Double,
        weeklyUsagePercent: Double,
        rollingResetInSec: Int,
        weeklyResetInSec: Int,
        renewsAt: Date? = nil,
        payAsYouGo: PayAsYouGoUsage? = nil,
        updatedAt: Date)
    {
        self.hasWeeklyUsage = true
        self.hasMonthlyUsage = false
        self.rollingUsagePercent = rollingUsagePercent
        self.weeklyUsagePercent = weeklyUsagePercent
        self.monthlyUsagePercent = 0
        self.rollingReset = rollingResetInSec
        self.weeklyReset = weeklyResetInSec
        self.monthlyReset = nil
        self.renewsAt = renewsAt
        self.payAsYouGo = payAsYouGo
        self.updatedAt = updatedAt
    }

    init(quota: OpenCodeGoUsageSnapshot) {
        self.hasWeeklyUsage = quota.hasWeeklyUsage
        self.hasMonthlyUsage = quota.hasMonthlyUsage
        self.rollingUsagePercent = quota.rollingUsagePercent
        self.weeklyUsagePercent = quota.weeklyUsagePercent
        self.monthlyUsagePercent = quota.monthlyUsagePercent
        self.rollingReset = quota.rollingResetInSec
        self.weeklyReset = quota.weeklyResetInSec
        self.monthlyReset = quota.monthlyResetInSec
        self.renewsAt = quota.renewsAt
        self.payAsYouGo = nil
        self.updatedAt = quota.updatedAt
    }

    public static func payAsYouGo(
        _ usage: PayAsYouGoUsage,
        updatedAt: Date) -> OpenCodeUsageSnapshot
    {
        OpenCodeUsageSnapshot(
            rollingUsagePercent: 0,
            weeklyUsagePercent: 0,
            rollingResetInSec: 0,
            weeklyResetInSec: 0,
            payAsYouGo: usage,
            updatedAt: updatedAt)
    }

    var rollingWindow: RateWindow {
        self.window(used: self.rollingUsagePercent, minutes: 5 * 60, reset: self.rollingReset)
    }

    var weeklyWindow: RateWindow? {
        guard self.hasWeeklyUsage else { return nil }
        return self.window(used: self.weeklyUsagePercent, minutes: 7 * 24 * 60, reset: self.weeklyReset)
    }

    var monthlyWindow: RateWindow? {
        guard self.hasMonthlyUsage else { return nil }
        return self.window(
            used: self.monthlyUsagePercent,
            minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes,
            reset: self.monthlyReset)
    }

    func window(used: Double, minutes: Int, reset: Int?) -> RateWindow {
        RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: reset.map { self.updatedAt.addingTimeInterval(TimeInterval($0)) },
            resetDescription: nil)
    }

    var renewalWindows: [NamedRateWindow]? {
        guard let renewsAt = self.renewsAt else { return nil }
        if let monthlyReset = self.monthlyWindow?.resetsAt,
           abs(monthlyReset.timeIntervalSince(renewsAt)) < Self.renewalCoverageTolerance
        {
            return nil
        }
        let window = RateWindow(usedPercent: 0, windowMinutes: nil, resetsAt: renewsAt, resetDescription: nil)
        return [NamedRateWindow(id: "renewal", title: "Renews", window: window)]
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        if let payAsYouGo = self.payAsYouGo {
            return self.payAsYouGoUsageSnapshot(payAsYouGo)
        }

        return UsageSnapshot(
            primary: self.rollingWindow,
            secondary: self.weeklyWindow,
            tertiary: self.monthlyWindow,
            extraRateWindows: self.renewalWindows,
            updatedAt: self.updatedAt,
            identity: nil)
    }

    /// Renders monthly spend as the primary window when a spend limit exists, and always surfaces
    /// spend plus remaining prepaid balance as cost. The billing payload carries no cycle boundary,
    /// so `resetsAt` stays `nil` rather than guessing one.
    ///
    /// A workspace with no configured limit reports `limit: 0`, the same convention the OpenAI and
    /// ClawRouter providers use for limitless spend; the menu card renders that case as a plain
    /// spend line instead of a percentage.
    private func payAsYouGoUsageSnapshot(_ usage: PayAsYouGoUsage) -> UsageSnapshot {
        let primary = usage.usedPercent.map { percent in
            RateWindow(
                usedPercent: percent,
                windowMinutes: 30 * 24 * 60,
                resetsAt: nil,
                resetDescription: nil)
        }
        let cost = ProviderCostSnapshot(
            used: usage.monthlyUsageUSD,
            limit: usage.period == .monthly ? usage.monthlyLimitUSD ?? 0 : 0,
            currencyCode: "USD",
            period: usage.period == .monthly ? "Monthly" : "Last 30 days",
            balance: usage.balanceUSD,
            updatedAt: self.updatedAt)

        return UsageSnapshot(
            primary: primary,
            secondary: nil,
            providerCost: cost,
            updatedAt: self.updatedAt,
            identity: nil)
    }
}
