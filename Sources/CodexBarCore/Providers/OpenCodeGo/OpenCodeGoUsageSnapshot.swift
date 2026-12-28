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
    public let rollingResetInSec: Int?
    public let weeklyResetInSec: Int?
    public let monthlyResetInSec: Int?
    public private(set) var zenBalanceUSD: Double?
    public private(set) var renewsAt: Date?
    public struct LocalDailyScan: Equatable, Sendable {
        public let historyDays: Int
        public let bucketCalendar: Calendar
        public let scanEnd: Date
    }

    public private(set) var daily: [CostUsageDailyReport.Entry]
    /// Metadata recorded when `daily` was produced by `OpenCodeGoLocalUsageReader`.
    public internal(set) var localDailyScan: LocalDailyScan?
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
        let monthly = self.hasMonthlyUsage ? quota.window(
            used: self.monthlyUsagePercent,
            minutes: 30 * 24 * 60,
            reset: self.monthlyResetInSec) : nil
        return UsageSnapshot(
            primary: quota.rollingWindow,
            secondary: quota.weeklyWindow,
            tertiary: monthly,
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
        var copy = web.applyingLocalDailyHistory(from: self)
        copy.zenBalanceUSD = web.zenBalanceUSD ?? self.zenBalanceUSD
        copy.renewsAt = web.renewsAt ?? self.renewsAt
        copy.updatedAt = self.updatedAt
        return copy
    }

    public func withDaily(_ daily: [CostUsageDailyReport.Entry]) -> OpenCodeGoUsageSnapshot {
        var copy = self
        copy.daily = daily
        copy.localDailyScan = nil
        return copy
    }

    mutating func recordLocalDailyScan(historyDays: Int, calendar: Calendar, scanEnd: Date) {
        self.localDailyScan = LocalDailyScan(
            historyDays: max(1, historyDays),
            bucketCalendar: CostUsageLocalDay.gregorianCalendar(matching: calendar),
            scanEnd: scanEnd)
    }

    func applyingLocalDailyHistory(from source: Self) -> Self {
        var copy = self.withDaily(source.daily)
        copy.localDailyScan = source.localDailyScan
        return copy
    }

    /// Projects the local per-day cost buckets into the shared cost-history model so OpenCode Go
    /// can reuse the same daily usage chart as Codex/Claude instead of a bespoke view.
    public func toCostUsageTokenSnapshot(
        historyDays: Int = 30,
        calendar: Calendar = .current) -> CostUsageTokenSnapshot
    {
        let requestedDays = max(1, historyDays)
        let coveredDays = self.localDailyScan.map { min(requestedDays, max(1, $0.historyDays)) } ?? requestedDays
        let readerCalendar = self.localDailyScan?.bucketCalendar
            ?? CostUsageLocalDay.gregorianCalendar(matching: calendar)
        let scanEnd = self.localDailyScan?.scanEnd ?? self.updatedAt
        var snapshot = CostUsageFetcher.tokenSnapshot(
            from: CostUsageDailyReport(data: self.daily, summary: nil),
            now: scanEnd,
            historyDays: coveredDays,
            calendar: readerCalendar,
            costProvenance: .listPriceEstimate)
        if self.localDailyScan != nil {
            snapshot.bucketCalendar = readerCalendar
        }
        return snapshot
    }
}
