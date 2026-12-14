import Foundation

public enum XAICostUsageMapping {
    public static let historyDays = 30
    static let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
    private static let dayPattern = #"^\d{4}-\d{2}-\d{2}$"#

    /// True when prepaid balance arrived but `/usage` history did not.
    public static func isAnalyticsUnavailable(_ snapshot: UsageSnapshot) -> Bool {
        !snapshot.details.contains { $0.chart != nil }
    }

    /// Maps the Management API daily-spend chart onto the shared spend catalog.
    /// Prepaid ledger balance is remaining credit, not spend, so it is never used here.
    public static func tokenSnapshot(from snapshot: UsageSnapshot, historyDays _: Int) -> CostUsageTokenSnapshot? {
        guard let chart = snapshot.details.lazy.compactMap(\.chart).first else { return nil }
        let entries = chart.points
            .compactMap { point -> CostUsageDailyReport.Entry? in
                guard point.label.range(of: self.dayPattern, options: .regularExpression) != nil,
                      point.value >= 0
                else { return nil }
                return CostUsageDailyReport.Entry(
                    date: point.label,
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: point.value,
                    modelsUsed: nil,
                    modelBreakdowns: nil)
            }
            .sorted { $0.date < $1.date }
        let total = entries.lazy.compactMap(\.costUSD).reduce(0, +)
        guard total.isFinite else { return nil }
        let today = CostUsageLocalDay.key(from: snapshot.updatedAt, calendar: self.calendar)
        return CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: entries.first { $0.date == today }?.costUSD,
            last30DaysTokens: nil,
            last30DaysCostUSD: total,
            historyDays: Self.historyDays,
            historyCoverageIsEstablished: snapshot.dataConfidence != .estimated,
            historyLabel: snapshot.dataConfidence == .estimated ? "Last 30 days (partial)" : nil,
            meteredCostUSD: total,
            costProvenance: .vendorMetered,
            daily: entries,
            updatedAt: snapshot.updatedAt)
    }
}
