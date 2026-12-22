import CodexBarCore
import Foundation

/// Turns the saved monthly samples into plan credits spent per calendar day for the widget chart.
/// Overage and bonus credits are not in the monthly series, so they are not charted.
enum KiroDailyCredits {
    static let maximumDays = 30
    /// Smaller drops are corrections; a larger one without saved plan sizes means the plan changed.
    private static let correctionTolerancePercent = 2.0

    /// The CLI fallback reports "0 of 50" when it can read only a percentage, so a total counts as known
    /// only when it agrees with the reported percentage.
    static func creditsTotal(in snapshot: UsageSnapshot?) -> Double? {
        guard let snapshot, let usedPercent = snapshot.primary?.usedPercent,
              let used = snapshot.detailRow(label: "Credits used").flatMap({ Double($0.value) }),
              let total = snapshot.detailRow(label: "Credits total").flatMap({ Double($0.value) }),
              total > 0, used > 0 || total != 50,
              abs(used / total * 100 - usedPercent) <= 1
        else { return nil }
        return total
    }

    /// Kiro reports a running total for the month, so a day's spend is the rise since the previous sample.
    /// The first sample ever is only a baseline: spend before it has no known day.
    /// Each sample is converted with its own plan size. Older samples saved without one use the first known size,
    /// or `creditsTotal`, the size reported now.
    static func points(
        histories: [PlanUtilizationSeriesHistory],
        creditsTotal: Double?,
        now: Date,
        timeZone: TimeZone = .current) -> [WidgetSnapshot.DailyUsagePoint]
    {
        guard let creditsTotal,
              let entries = histories.first(where: { $0.name == .monthly })?.entries.filter({ $0.capturedAt <= now }),
              let baseline = entries.first
        else { return [] }

        // Day keys are Gregorian whatever calendar the Mac displays.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var spent: [Date: Double] = [:]
        var firstDay: Date?
        var planTotal = entries.lazy.compactMap(\.planTotal).first ?? creditsTotal
        var hasKnownTotal = baseline.planTotal != nil
        var peak = baseline.usedPercent
        var reset = self.upcomingReset(baseline)
        for entry in entries.dropFirst() {
            // Once sizes are saved, a reading without one is ambiguous; the next complete one covers its spend.
            if hasKnownTotal, entry.planTotal == nil { continue }
            let isKnownPlan = hasKnownTotal
            let previousTotal = planTotal
            planTotal = entry.planTotal ?? planTotal
            hasKnownTotal = entry.planTotal != nil

            if self.startsNewCycle(entry, after: reset, peak: peak) {
                peak = 0
                reset = nil
            } else if planTotal != previousTotal {
                // The same credits are a different share of the new plan.
                peak = min(peak * previousTotal / planTotal, entry.usedPercent)
            } else if !isKnownPlan, peak - entry.usedPercent > self.correctionTolerancePercent {
                // Without saved plan sizes, a large drop means the older percentages cannot be converted.
                spent = [:]
                firstDay = nil
                peak = entry.usedPercent
                reset = self.upcomingReset(entry) ?? reset
                continue
            }
            let day = calendar.startOfDay(for: entry.capturedAt)
            firstDay = firstDay ?? day
            // Corrections can lower the reported total; they are not negative spend.
            spent[day, default: 0] += max(0, entry.usedPercent - peak) / 100 * planTotal
            peak = max(peak, entry.usedPercent)
            reset = self.upcomingReset(entry) ?? reset
        }

        let today = calendar.startOfDay(for: now)
        guard let firstDay,
              let cutoff = calendar.date(byAdding: .day, value: 1 - self.maximumDays, to: today)
        else { return [] }
        var points: [WidgetSnapshot.DailyUsagePoint] = []
        // Some time zones skip midnight when clocks change, so anchor every day to its real start.
        var day = max(firstDay, calendar.startOfDay(for: cutoff))
        while day <= today {
            points.append(WidgetSnapshot.DailyUsagePoint(
                dayKey: self.dayKey(day, calendar: calendar),
                totalTokens: nil,
                costUSD: nil,
                credits: spent[day] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return points
    }

    /// A date that has already passed is left over from the previous month.
    private static func upcomingReset(_ entry: PlanUtilizationHistoryEntry) -> Date? {
        entry.resetsAt.flatMap { $0 > entry.capturedAt ? $0 : nil }
    }

    /// A new month needs the known reset to have come due; a date that moves earlier than that is a plan change.
    private static func startsNewCycle(
        _ entry: PlanUtilizationHistoryEntry,
        after previous: Date?,
        peak: Double) -> Bool
    {
        guard let previous else { return false }
        let day: TimeInterval = 24 * 60 * 60
        if let reset = entry.resetsAt, reset.timeIntervalSince(previous) > day {
            // The CLI reports a date without a time, so its rollover can show up to a day early.
            return entry.capturedAt >= previous.addingTimeInterval(-day)
        }
        // Usage can clear before the reported date catches up.
        return entry.capturedAt >= previous && peak - entry.usedPercent > self.correctionTolerancePercent
    }

    private static func dayKey(_ day: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

extension UsageStore {
    /// Kiro meters plan credits, so its days come from the saved monthly totals. Nil for every other provider.
    func kiroWidgetDailyUsage(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        now: Date) -> [WidgetSnapshot.DailyUsagePoint]?
    {
        // Provider-specific by design: only Kiro meters plan credits without a daily breakdown of its own.
        guard provider == .kiro else { return nil }
        // Without tracking, unmeasured days would read as days without usage.
        guard self.shouldRecordPlanUtilizationHistory(for: provider) else { return [] }
        return KiroDailyCredits.points(
            histories: self.planUtilizationHistorySelection(for: provider, readOnly: true).histories,
            creditsTotal: KiroDailyCredits.creditsTotal(in: snapshot),
            now: now)
    }
}
