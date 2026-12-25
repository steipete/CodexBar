import CodexBarCore
import Foundation

struct OverviewTokenTrend: Equatable, Sendable {
    enum Period: CaseIterable {
        case hours, week, month
    }

    struct Count: Equatable, Sendable {
        let value: Int?
        // A partial scan lowers confidence in every subtotal, but cannot locate a gap in time.
        var archiveIncomplete = false
        var hasGap = false

        var partial: Bool {
            self.archiveIncomplete || self.hasGap
        }

        static let missing = Self(value: nil, hasGap: true)

        static func sum(_ counts: [Self]) -> Self {
            let values = counts.compactMap(\.value)
            let total = SpendDashboardModel.safeIntSum(values)
            if total == nil, !values.isEmpty { return .missing }
            let hasGap = counts.contains(where: \.hasGap)
            // A known idle account cannot prove a zero for an unobserved one.
            let unknownZero = total == 0 && (hasGap || values.count < counts.count)
            return Self(
                value: unknownZero ? nil : total,
                archiveIncomplete: counts.contains(where: \.archiveIncomplete),
                hasGap: hasGap)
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
            self.total = Count.sum(self.totals)
        }
    }

    let calendar: Calendar
    let providers: [ProviderInstanceID]
    let hours: Series
    let week: Series
    let month: Series

    func series(_ period: Period) -> Series {
        switch period {
        case .hours: self.hours
        case .week: self.week
        case .month: self.month
        }
    }

    init?(
        inputs: [SpendDashboardModel.ProviderInput],
        missingProviders: Set<ProviderInstanceID> = [],
        now: Date,
        calendar: Calendar)
    {
        guard let hour = calendar.dateInterval(of: .hour, for: now)?.start else { return nil }
        let bounds = CostReportingPeriod.rolling(days: 30).bounds(now: now, calendar: calendar)
        let missingProviders = missingProviders.filter(Self.supportsTokenHistory)
        let sources = inputs.filter { Self.supportsTokenHistory($0.provider) }.map { input in
            Source(summary: SpendDashboardModel.inputSummary(
                input: input, costMultiplier: 1, bounds: bounds, calendar: calendar), calendar: calendar)
        }
        guard sources.contains(where: { $0.days.values.contains { $0.value != nil } }) else { return nil }
        let grouped = Dictionary(grouping: sources, by: \.provider)
        let providers = Set(grouped.keys).union(missingProviders).sorted { $0.rawValue < $1.rawValue }
        func buckets(_ dates: [Date], using history: KeyPath<Source, [Date: Count]>) -> [Bucket] {
            dates.map { date in
                let counts = providers.map { provider in
                    var values = (grouped[provider] ?? []).map { $0[keyPath: history][date] ?? .missing }
                    if missingProviders.contains(provider) { values.append(.missing) }
                    return Count.sum(values)
                }
                return Bucket(date: date, counts: counts, total: Count.sum(counts))
            }
        }
        let days = buckets((0..<30).compactMap {
            calendar.date(byAdding: .day, value: $0 - 29, to: bounds.upperBound).map(calendar.startOfDay(for:))
        }, using: \.days)
        let hours = buckets((0..<24).map { hour.addingTimeInterval(Double($0 - 23) * 3600) }, using: \.hours)
        self.calendar = calendar
        self.providers = providers
        self.month = Series(days)
        self.week = Series(Array(days.suffix(7)))
        self.hours = Series(hours)
    }

    private static func supportsTokenHistory(_ id: ProviderInstanceID) -> Bool {
        guard let provider = id.firstPartyProvider else { return true }
        // Provider-specific by design: these billing feeds only publish daily spend.
        guard provider != .xai, provider != .bedrock else { return false }
        return ProviderDescriptorRegistry.descriptor(for: provider).tokenCost.supportsTokenCost
    }

    private struct Source {
        let provider: ProviderInstanceID
        var days: [Date: Count] = [:]
        var hours: [Date: Count] = [:]

        init(summary: SpendDashboardModel.InputSummary, calendar: Calendar) {
            let input = summary.input
            self.provider = input.provider
            // A partial scan cannot distinguish an idle day from one it has not read yet.
            let interval = summary.historyScanIsPartial ? summary.scanInterval : summary.coveredInterval
            guard let coverage = interval,
                  summary.totalTokens != nil || (summary.historyScanIsPartial && summary.entries.isEmpty)
            else { return }
            let entries = Dictionary(grouping: summary.entries, by: \.day)
            let knownEmpty = input.snapshot.historyIsFullyScanned && summary.hasCompleteTokenHistory
            var day = coverage.lowerBound
            while day <= coverage.upperBound {
                let rows = entries[day] ?? []
                let metered = rows.filter {
                    !$0.entry.hasOnlyIncompleteRequests &&
                        !SpendDashboardModel.isUnmeteredCodexForkDay($0.entry, input: input)
                }
                let tokens = rows.isEmpty && knownEmpty ? 0 :
                    SpendDashboardModel.safeIntSum(metered.compactMap(\.entry.totalTokens))
                let hasGap = metered.count != rows.count || metered.contains { $0.entry.incompleteRequestCount > 0 }
                self.days[day] = Count(
                    value: tokens,
                    archiveIncomplete: summary.historyScanIsPartial,
                    hasGap: hasGap || (tokens == nil && !summary.historyScanIsPartial))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = calendar.startOfDay(for: next)
            }
            self.addHours(input, calendar: calendar, end: coverage.upperBound)
        }

        /// A missing hour is idle only if the hourly feed reconciles to the source's day.
        private mutating func addHours(_ input: SpendDashboardModel.ProviderInput, calendar: Calendar, end: Date) {
            let sourceCalendar = SpendDashboardModel.bucketCalendar(for: input.provider, displayCalendar: calendar)
            let recent = input.snapshot.hourly.filter { $0.hour >= end.addingTimeInterval(-3 * 86400) }
            // Idle days have no hourly rows. A reconciled daily zero proves each hour was idle.
            if sourceCalendar.timeZone == calendar.timeZone {
                for (day, count) in self.days where !count.hasGap && (count.value == 0 || count.value == nil) &&
                    day >= end.addingTimeInterval(-2 * 86400)
                {
                    if let interval = calendar.dateInterval(of: .day, for: day) {
                        self.fillUnreportedHours(in: interval, archiveIncomplete: count.archiveIncomplete)
                    }
                }
            }
            let byDay = Dictionary(grouping: recent) { sourceCalendar.startOfDay(for: $0.hour) }
            for (start, rows) in byDay {
                guard let daily = days[calendar.startOfDay(for: start)], let total = daily.value,
                      let interval = sourceCalendar.dateInterval(of: .day, for: start) else { continue }
                let values = rows.compactMap(\.totalTokens)
                guard values.allSatisfy({ $0 >= 0 }), let sum = SpendDashboardModel.safeIntSum(values),
                      sum <= total else { continue }
                let reconciled = sum == total && !daily.hasGap
                if reconciled {
                    self.fillUnreportedHours(in: interval, archiveIncomplete: daily.archiveIncomplete)
                }
                for (hour, entries) in Dictionary(grouping: rows, by: \.hour) {
                    self.hours[hour] = Count(
                        value: SpendDashboardModel.safeIntSum(entries.compactMap(\.totalTokens)),
                        archiveIncomplete: daily.archiveIncomplete,
                        hasGap: !reconciled || !entries.allSatisfy(\.tokensAreComplete))
                }
            }
        }

        private mutating func fillUnreportedHours(in day: DateInterval, archiveIncomplete: Bool) {
            for hour in stride(from: day.start, to: day.end, by: 3600) {
                self.hours[hour] = Count(value: archiveIncomplete ? nil : 0, archiveIncomplete: archiveIncomplete)
            }
        }
    }
}
