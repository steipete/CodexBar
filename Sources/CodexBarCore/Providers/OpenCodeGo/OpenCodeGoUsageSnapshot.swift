import Foundation

public struct OpenCodeGoUsageSnapshot: Sendable {
    /// A quota-only refresh whose local cost scan is still running.
    public internal(set) var localHistoryPending = false
    public let isBalanceOnly: Bool
    public let hasWeeklyUsage: Bool
    public let hasMonthlyUsage: Bool
    public let rollingUsagePercent: Double
    public let weeklyUsagePercent: Double
    public let monthlyUsagePercent: Double
    public private(set) var rollingResetInSec: Int?
    public private(set) var weeklyResetInSec: Int?
    public private(set) var monthlyResetInSec: Int?
    public private(set) var zenBalanceUSD: Double?
    public private(set) var renewsAt: Date?
    public private(set) var daily: [CostUsageDailyReport.Entry]
    public private(set) var updatedAt: Date

    public init(
        isBalanceOnly: Bool = false,
        hasWeeklyUsage: Bool = true,
        hasMonthlyUsage: Bool,
        rollingUsagePercent: Double,
        weeklyUsagePercent: Double,
        monthlyUsagePercent: Double,
        rollingResetInSec: Int?,
        weeklyResetInSec: Int?,
        monthlyResetInSec: Int?,
        zenBalanceUSD: Double? = nil,
        renewsAt: Date? = nil,
        daily: [CostUsageDailyReport.Entry] = [],
        updatedAt: Date)
    {
        self.isBalanceOnly = isBalanceOnly
        self.hasWeeklyUsage = hasWeeklyUsage
        self.hasMonthlyUsage = hasMonthlyUsage
        self.rollingUsagePercent = rollingUsagePercent
        self.weeklyUsagePercent = weeklyUsagePercent
        self.monthlyUsagePercent = monthlyUsagePercent
        self.rollingResetInSec = rollingResetInSec
        self.weeklyResetInSec = weeklyResetInSec
        self.monthlyResetInSec = monthlyResetInSec
        self.zenBalanceUSD = zenBalanceUSD
        self.renewsAt = renewsAt
        self.daily = daily
        self.updatedAt = updatedAt
    }

    public static func zenBalanceOnly(balanceUSD: Double, updatedAt: Date) -> OpenCodeGoUsageSnapshot {
        OpenCodeGoUsageSnapshot(
            isBalanceOnly: true,
            hasWeeklyUsage: false,
            hasMonthlyUsage: false,
            rollingUsagePercent: 0,
            weeklyUsagePercent: 0,
            monthlyUsagePercent: 0,
            rollingResetInSec: 0,
            weeklyResetInSec: 0,
            monthlyResetInSec: 0,
            zenBalanceUSD: balanceUSD,
            updatedAt: updatedAt)
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        if self.isBalanceOnly {
            return UsageSnapshot(
                primary: nil,
                secondary: nil,
                providerCost: self.providerCostSnapshot,
                opencodegoUsage: self,
                updatedAt: self.updatedAt,
                identity: nil)
        }

        let quota = OpenCodeUsageSnapshot(quota: self)
        return UsageSnapshot(
            primary: quota.rollingWindow,
            secondary: quota.weeklyWindow,
            tertiary: quota.monthlyWindow,
            extraRateWindows: quota.renewalWindows,
            providerCost: self.providerCostSnapshot,
            opencodegoUsage: self,
            updatedAt: self.updatedAt,
            identity: nil)
    }

    private var providerCostSnapshot: ProviderCostSnapshot? {
        self.zenBalanceUSD.map {
            ProviderCostSnapshot(
                used: $0,
                limit: 0,
                currencyCode: "USD",
                period: "Zen balance",
                updatedAt: self.updatedAt)
        }
    }

    public func withZenBalanceUSD(_ balance: Double?) -> OpenCodeGoUsageSnapshot {
        var copy = self
        copy.zenBalanceUSD = balance
        return copy
    }

    /// Replaces the locally estimated usage windows with the server-reported (authoritative)
    /// ones while keeping local-only data such as the daily cost history. The local monthly
    /// window is anchored at the earliest local row, which can drift far from the real billing
    /// cycle (wrong percentage and reset countdown), so whenever web usage is available its
    /// percentages and reset countdowns win. A balance-only web response carries no windows
    /// and must not clobber the local estimate.
    public func applyingWebUsage(_ web: OpenCodeGoUsageSnapshot) -> OpenCodeGoUsageSnapshot {
        guard !web.isBalanceOnly else {
            return self.withZenBalanceUSD(web.zenBalanceUSD ?? self.zenBalanceUSD)
        }
        var copy = web.withDaily(self.daily)
        copy.rollingResetInSec = Self.rebasedResetInterval(
            web.rollingResetInSec,
            from: web.updatedAt,
            to: self.updatedAt)
        copy.weeklyResetInSec = Self.rebasedResetInterval(
            web.weeklyResetInSec,
            from: web.updatedAt,
            to: self.updatedAt)
        copy.monthlyResetInSec = Self.rebasedResetInterval(
            web.monthlyResetInSec,
            from: web.updatedAt,
            to: self.updatedAt)
        copy.zenBalanceUSD = web.zenBalanceUSD ?? self.zenBalanceUSD
        copy.renewsAt = web.renewsAt ?? self.renewsAt
        copy.updatedAt = self.updatedAt
        return copy
    }

    /// Reset intervals are relative to the observation time. Preserve the server's absolute
    /// reset instants when an overlay replaces the web fetch time with the earlier local scan.
    private static func rebasedResetInterval(_ resetInSec: Int?, from source: Date, to destination: Date) -> Int? {
        guard let resetInSec else { return nil }
        let resetAt = source.addingTimeInterval(TimeInterval(resetInSec))
        return OpenCodeWebParsing.resetInterval(from: resetAt, now: destination)
    }

    public func withDaily(_ daily: [CostUsageDailyReport.Entry]) -> OpenCodeGoUsageSnapshot {
        var copy = self
        copy.daily = daily
        return copy
    }

    /// Projects the local per-day cost buckets into the shared cost-history model so OpenCode Go
    /// can reuse the same daily usage chart as Codex/Claude instead of a bespoke view.
    public func toCostUsageTokenSnapshot(
        historyDays: Int = 30,
        calendar: Calendar = .current) -> CostUsageTokenSnapshot
    {
        CostUsageFetcher.tokenSnapshot(
            from: CostUsageDailyReport(data: self.daily, summary: nil),
            now: self.updatedAt,
            historyDays: historyDays,
            calendar: calendar,
            costProvenance: .listPriceEstimate)
    }
}
