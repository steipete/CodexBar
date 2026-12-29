import CodexBarCore
import Foundation

/// Presentation-only model for the merged Overview 7D / 30D stacked token chart.
/// Groups recorded daily token points produced by `SpendDashboardModel`; absent dates
/// stay empty rather than fabricating zeroes or certifying cross-provider completeness.
struct OverviewTokenTrend: Equatable, Sendable {
    enum Period: CaseIterable {
        case week
        case month
    }

    struct Count: Equatable, Sendable {
        let value: Int?
        var isLowerBound = false
        var hasOverflow = false

        static let empty = Self(value: nil)
        static let overflow = Self(value: nil, hasOverflow: true)

        static func sum(_ counts: [Self]) -> Self {
            if counts.contains(where: \.hasOverflow) { return .overflow }
            let hasGap = counts.contains(where: \.isLowerBound)
            let present = counts.filter { $0.value != nil }
            guard !present.isEmpty else {
                return hasGap ? Self(value: nil, isLowerBound: true) : .empty
            }
            guard let total = SpendDashboardModel.safeIntSum(present.compactMap(\.value)) else {
                return .overflow
            }
            return Self(value: total, isLowerBound: hasGap)
        }
    }

    struct Bucket: Equatable, Sendable {
        let date: Date
        let counts: [Count]
        let total: Count
    }

    struct Series: Equatable, Sendable {
        let buckets: [Bucket]
        let totals: [Count]
        let total: Count

        init(_ buckets: [Bucket]) {
            self.buckets = buckets
            self.totals = (buckets.first?.counts.indices ?? 0..<0).map { index in
                Count.sum(buckets.map { $0.counts[index] })
            }
            self.total = Count.sum(buckets.map(\.total))
        }
    }

    let calendar: Calendar
    let providers: [ProviderInstanceID]
    let week: Series
    let month: Series

    func series(_ period: Period) -> Series {
        switch period {
        case .week: self.week
        case .month: self.month
        }
    }

    init?(
        weekPoints: [SpendDashboardModel.RecordedTokenPoint],
        monthPoints: [SpendDashboardModel.RecordedTokenPoint],
        now: Date,
        calendar: Calendar)
    {
        let providers = Set(weekPoints.lazy.filter { $0.tokens != nil }.map(\.provider))
            .union(monthPoints.lazy.filter { $0.tokens != nil }.map(\.provider))
            .sorted { $0.rawValue < $1.rawValue }
        guard !providers.isEmpty else { return nil }
        var normalizedCalendar = Calendar(identifier: .gregorian)
        normalizedCalendar.timeZone = calendar.timeZone
        guard let week = Self.buildSeries(
            days: 7,
            points: weekPoints,
            providers: providers,
            now: now,
            calendar: normalizedCalendar),
            let month = Self.buildSeries(
                days: 30,
                points: monthPoints,
                providers: providers,
                now: now,
                calendar: normalizedCalendar)
        else { return nil }

        self.calendar = normalizedCalendar
        self.providers = providers
        self.week = week
        self.month = month
    }

    private static func buildSeries(
        days: Int,
        points: [SpendDashboardModel.RecordedTokenPoint],
        providers: [ProviderInstanceID],
        now: Date,
        calendar: Calendar) -> Series?
    {
        let bounds = CostReportingPeriod.rolling(days: days).bounds(now: now, calendar: calendar)
        let dates = (0..<days).compactMap {
            calendar.date(byAdding: .day, value: $0 - (days - 1), to: bounds.upperBound)
                .map(calendar.startOfDay(for:))
        }
        guard !dates.isEmpty else { return nil }
        let groupedByDay = Dictionary(grouping: points) { calendar.startOfDay(for: $0.day) }
        let displayedProviders = Set(providers)
        let buckets = dates.map { date in
            let dayAllPoints = groupedByDay[date] ?? []
            let dayPoints = Dictionary(grouping: dayAllPoints, by: \.provider)
            let counts = providers.map { provider in
                Count.sum((dayPoints[provider] ?? []).map {
                    Count(value: $0.tokens, isLowerBound: $0.isPartial)
                })
            }
            let hasOtherGap = dayAllPoints.contains { point in
                point.isPartial && !displayedProviders.contains(point.provider)
            }
            let total = Count.sum(counts + (hasOtherGap ? [Count(value: nil, isLowerBound: true)] : []))
            return Bucket(date: date, counts: counts, total: total)
        }
        return Series(buckets)
    }
}
