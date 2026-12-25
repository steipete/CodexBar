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
        sourceObservationDates: [String: Date] = [:],
        now: Date,
        calendar: Calendar)
    {
        let hourIntervals = Self.hourIntervals(now: now, calendar: calendar)
        guard !hourIntervals.isEmpty else { return nil }
        let bounds = CostReportingPeriod.rolling(days: 30).bounds(now: now, calendar: calendar)
        let context = Context(bounds: bounds, now: now, calendar: calendar, hourIntervals: hourIntervals)
        let missingProviders = missingProviders.filter(Self.supportsTokenHistory)
        let sources = inputs.filter { Self.supportsTokenHistory($0.provider) }.map { input in
            Source(
                input: input,
                context: context,
                observedOverride: sourceObservationDates[input.id])
        }
        guard sources.contains(where: {
            $0.days.values.contains { $0.value != nil } || $0.hours.values.contains { $0.value != nil }
        }) else { return nil }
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
        let hours = buckets(hourIntervals.map(\.start), using: \.hours)
        self.calendar = calendar
        self.providers = providers
        self.month = Series(days)
        self.week = Series(Array(days.suffix(7)))
        self.hours = Series(hours)
    }

    private static func hourIntervals(now: Date, calendar: Calendar) -> [DateInterval] {
        var intervals: [DateInterval] = []
        intervals.reserveCapacity(24)
        var cursor = now
        for _ in 0..<24 {
            guard let interval = calendar.dateInterval(of: .hour, for: cursor) else { break }
            intervals.append(interval)
            cursor = interval.start.addingTimeInterval(-1)
        }
        return intervals.reversed()
    }

    private static func supportsTokenHistory(_ id: ProviderInstanceID) -> Bool {
        guard let provider = id.firstPartyProvider else { return true }
        // Provider-specific by design: these billing feeds only publish daily spend.
        guard provider != .xai, provider != .bedrock else { return false }
        return ProviderDescriptorRegistry.descriptor(for: provider).tokenCost.supportsTokenCost
    }

    static func sourceCalendar(
        for provider: ProviderInstanceID,
        snapshot: CostUsageTokenSnapshot,
        displayCalendar: Calendar) -> Calendar
    {
        if let bucketCalendar = snapshot.bucketCalendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = bucketCalendar.timeZone
            return calendar
        }
        if let firstParty = provider.firstPartyProvider,
           let chartCalendar = ProviderDescriptorRegistry.descriptor(for: firstParty).tokenCost.chartCalendar
        {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = chartCalendar.timeZone
            return calendar
        }
        return displayCalendar
    }

    private struct Context {
        let bounds: ClosedRange<Date>
        let now: Date
        let calendar: Calendar
        let hourIntervals: [DateInterval]
    }

    private struct Source {
        let provider: ProviderInstanceID
        var days: [Date: Count] = [:]
        var hours: [Date: Count] = [:]

        init(
            input: SpendDashboardModel.ProviderInput,
            context: Context,
            observedOverride: Date? = nil)
        {
            self.provider = input.provider
            let sourceCalendar = OverviewTokenTrend.sourceCalendar(
                for: input.provider,
                snapshot: input.snapshot,
                displayCalendar: context.calendar)
            let sourceDays: [Date: Count]
            if sourceCalendar.timeZone == context.calendar.timeZone {
                let summary = SpendDashboardModel.inputSummary(
                    input: input,
                    costMultiplier: 1,
                    bounds: context.bounds,
                    calendar: context.calendar)
                // A partial scan cannot distinguish an idle day from one it has not read yet.
                let interval = summary.historyScanIsPartial ? summary.scanInterval : summary.coveredInterval
                if let coverage = interval,
                   summary.totalTokens != nil || (summary.historyScanIsPartial && summary.entries.isEmpty)
                {
                    let entries = Dictionary(grouping: summary.entries, by: \.day)
                    let knownEmpty = input.snapshot.historyIsFullyScanned && summary.hasCompleteTokenHistory
                    var day = coverage.lowerBound
                    while day <= coverage.upperBound {
                        let rows = (entries[day] ?? []).map(\.entry)
                        self.days[day] = Self.dayCount(
                            rows: rows,
                            input: input,
                            knownEmpty: knownEmpty,
                            archiveIncomplete: summary.historyScanIsPartial)
                        guard let next = context.calendar.date(byAdding: .day, value: 1, to: day) else { break }
                        day = context.calendar.startOfDay(for: next)
                    }
                }
                sourceDays = self.days
            } else {
                sourceDays = Self.nativeSourceDayCounts(
                    input: input,
                    sourceCalendar: sourceCalendar,
                    context: context)
                let groupedByDisplayDay = Dictionary(grouping: sourceDays) {
                    context.calendar.startOfDay(for: $0.key)
                }
                for (displayDay, entries) in groupedByDisplayDay where context.bounds.contains(displayDay) {
                    self.days[displayDay] = entries.count == 1
                        ? entries[0].value
                        : Count.sum(entries.map(\.value))
                }
            }
            self.addHours(
                input: input,
                sourceCalendar: sourceCalendar,
                sourceDays: sourceDays,
                context: context,
                observedOverride: observedOverride)
        }

        private static func dayCount(
            rows: [CostUsageDailyReport.Entry],
            input: SpendDashboardModel.ProviderInput,
            knownEmpty: Bool,
            archiveIncomplete: Bool) -> Count
        {
            let metered = rows.filter {
                !$0.hasOnlyIncompleteRequests &&
                    !SpendDashboardModel.isUnmeteredCodexForkDay($0, input: input)
            }
            let tokens = rows.isEmpty && knownEmpty ? 0 :
                SpendDashboardModel.safeIntSum(metered.compactMap(\.totalTokens))
            let hasGap = metered.count != rows.count || metered.contains { $0.incompleteRequestCount > 0 }
            return Count(
                value: tokens,
                archiveIncomplete: archiveIncomplete,
                hasGap: hasGap || (tokens == nil && !archiveIncomplete))
        }

        /// A missing hour is idle only if the hourly feed reconciles to the source's day.
        private mutating func addHours(
            input: SpendDashboardModel.ProviderInput,
            sourceCalendar: Calendar,
            sourceDays: [Date: Count],
            context: Context,
            observedOverride: Date?)
        {
            guard !sourceDays.isEmpty else { return }
            let now = context.now
            let hourIntervals = context.hourIntervals
            let sourceEnd = sourceCalendar.startOfDay(for: input.snapshot.updatedAt)
            let sourceDayEnd = sourceCalendar.dateInterval(of: .day, for: sourceEnd)?.end
            let clamp: (Date) -> Date = { date in
                sourceDayEnd.map { min(date, $0) } ?? date
            }
            let baseObserved = clamp(input.snapshot.observedAt ?? input.snapshot.updatedAt)
            let observedAt = max(baseObserved, observedOverride.map(clamp) ?? .distantPast)
            let hourByStart = Dictionary(uniqueKeysWithValues: hourIntervals.map { ($0.start, $0) })
            // Idle days have no hourly rows. A covered zero-token source day proves every
            // observed displayed hour wholly inside covered idle source days was idle.
            for displayed in hourIntervals where Self.hourIsObserved(displayed, observedAt: observedAt, now: now) {
                guard let count = self.idleHourCount(
                    for: displayed,
                    sourceCalendar: sourceCalendar,
                    sourceDays: sourceDays)
                else { continue }
                self.hours[displayed.start] = count
            }
            let earliest = hourIntervals.first?.start.addingTimeInterval(-86400) ?? .distantFuture
            let recent = input.snapshot.hourly.filter { $0.hour >= earliest }
            let byDay = Dictionary(grouping: recent) { sourceCalendar.startOfDay(for: $0.hour) }
            for (start, rows) in byDay {
                guard let daily = sourceDays[start], let total = daily.value,
                      let interval = sourceCalendar.dateInterval(of: .day, for: start) else { continue }
                let values = rows.compactMap(\.totalTokens)
                guard values.allSatisfy({ $0 >= 0 }), let sum = SpendDashboardModel.safeIntSum(values),
                      sum <= total else { continue }
                let reconciled = sum == total && !daily.hasGap
                if reconciled {
                    self.fillUnreportedHours(
                        in: interval,
                        hourIntervals: hourIntervals,
                        observedAt: observedAt,
                        now: now,
                        archiveIncomplete: daily.archiveIncomplete)
                }
                for (hour, entries) in Dictionary(grouping: rows, by: \.hour) {
                    let observed = hourByStart[hour].map {
                        Self.hourIsObserved($0, observedAt: observedAt, now: now)
                    } ?? true
                    self.hours[hour] = Count(
                        value: SpendDashboardModel.safeIntSum(entries.compactMap(\.totalTokens)),
                        archiveIncomplete: daily.archiveIncomplete,
                        hasGap: !reconciled || !observed || !entries.allSatisfy(\.tokensAreComplete))
                }
            }
        }

        /// Reconciles source totals and builds per-source-day counts in the feed's native billing
        /// calendar before projecting onto display-calendar chart buckets (preserving valid history
        /// when billing midnight precedes local midnight or two billing days collide across DST).
        private static func nativeSourceDayCounts(
            input: SpendDashboardModel.ProviderInput,
            sourceCalendar: Calendar,
            context: Context) -> [Date: Count]
        {
            let snapshot = input.snapshot
            let settledForkGap = SpendDashboardModel.hasSettledCodexForkGap(input)
            guard snapshot.historyCoverageIsEstablished || snapshot.historyScanIsPartial || settledForkGap else {
                return [:]
            }
            let sourceEnd = sourceCalendar.startOfDay(for: snapshot.updatedAt)
            let sourceStart = sourceCalendar.date(
                byAdding: .day,
                value: -(max(1, snapshot.historyDays) - 1),
                to: sourceEnd) ?? sourceEnd
            let sourceRange = sourceStart...sourceEnd
            var hourSourceDays: Set<Date> = []
            for interval in context.hourIntervals where interval.duration > 0 {
                hourSourceDays.insert(sourceCalendar.startOfDay(for: interval.start))
                hourSourceDays.insert(sourceCalendar.startOfDay(for: interval.end.addingTimeInterval(-1)))
            }
            func inChartWindow(_ day: Date) -> Bool {
                context.bounds.contains(context.calendar.startOfDay(for: day)) || hourSourceDays.contains(day)
            }
            var entriesByDay: [Date: [CostUsageDailyReport.Entry]] = [:]
            var tokens: Int? = snapshot.last30DaysTokens == nil ? nil : 0
            var hasInvalidTokenHistory = false
            for entry in snapshot.daily {
                guard let day = SpendDashboardModel.sourceDay(entry.date, calendar: sourceCalendar) else {
                    if !SpendDashboardModel.hasProvenZeroTokens(entry) {
                        hasInvalidTokenHistory = true
                        tokens = nil
                    }
                    continue
                }
                if sourceRange.contains(day) {
                    tokens = SpendDashboardModel.addHistoryTokens(entry, input: input, to: tokens)
                    if inChartWindow(day) {
                        entriesByDay[day, default: []].append(entry)
                    }
                } else if inChartWindow(day), !SpendDashboardModel.hasProvenZeroTokens(entry) {
                    hasInvalidTokenHistory = true
                }
            }
            let hasCompleteTokenHistory = tokens != nil && tokens == snapshot.last30DaysTokens
            let tokenAggregateIsConsistent = snapshot.last30DaysTokens == nil || hasCompleteTokenHistory
            let windowEntries = entriesByDay.values.flatMap(\.self)
            let windowTotalTokens: Int? = if hasInvalidTokenHistory || !tokenAggregateIsConsistent {
                nil
            } else if windowEntries.isEmpty {
                hasCompleteTokenHistory || settledForkGap ? 0 : nil
            } else {
                SpendDashboardModel.completeIntSum(windowEntries.filter {
                    !$0.hasOnlyIncompleteRequests && !SpendDashboardModel.isUnmeteredCodexForkDay($0, input: input)
                }.map {
                    SpendDashboardModel.nonnegative($0.totalTokens)
                })
            }
            guard windowTotalTokens != nil || (snapshot.historyScanIsPartial && windowEntries.isEmpty) else {
                return [:]
            }
            let knownEmpty = snapshot.historyIsFullyScanned && hasCompleteTokenHistory
            let windowLower = min(
                context.bounds.lowerBound,
                context.hourIntervals.first?.start ?? context.bounds.lowerBound).addingTimeInterval(-86400)
            let windowUpper = max(
                context.bounds.upperBound,
                context.hourIntervals.last?.end ?? context.bounds.upperBound).addingTimeInterval(86400)
            let start = max(sourceRange.lowerBound, sourceCalendar.startOfDay(for: windowLower))
            let end = min(sourceRange.upperBound, sourceCalendar.startOfDay(for: windowUpper))
            var counts: [Date: Count] = [:]
            var day = start
            while day <= end {
                if inChartWindow(day) {
                    counts[day] = Self.dayCount(
                        rows: entriesByDay[day] ?? [],
                        input: input,
                        knownEmpty: knownEmpty,
                        archiveIncomplete: snapshot.historyScanIsPartial)
                }
                guard let next = sourceCalendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = sourceCalendar.startOfDay(for: next)
            }
            return counts
        }

        private func idleHourCount(
            for hour: DateInterval,
            sourceCalendar: Calendar,
            sourceDays: [Date: Count]) -> Count?
        {
            guard hour.duration > 0 else { return nil }
            let firstDay = sourceCalendar.startOfDay(for: hour.start)
            let lastDay = sourceCalendar.startOfDay(for: hour.end.addingTimeInterval(-1))
            let sourceDaysInHour = firstDay == lastDay ? [firstDay] : [firstDay, lastDay]
            var archiveIncomplete = false
            for sourceDay in sourceDaysInHour {
                guard let daily = sourceDays[sourceDay],
                      !daily.hasGap,
                      daily.value == 0 || daily.value == nil
                else { return nil }
                archiveIncomplete = archiveIncomplete || daily.archiveIncomplete
            }
            return Count(value: archiveIncomplete ? nil : 0, archiveIncomplete: archiveIncomplete)
        }

        private mutating func fillUnreportedHours(
            in day: DateInterval,
            hourIntervals: [DateInterval],
            observedAt: Date,
            now: Date,
            archiveIncomplete: Bool)
        {
            for displayed in hourIntervals where displayed.start >= day.start && displayed.end <= day.end &&
                Self.hourIsObserved(displayed, observedAt: observedAt, now: now)
            {
                self.hours[displayed.start] = Count(
                    value: archiveIncomplete ? nil : 0,
                    archiveIncomplete: archiveIncomplete)
            }
        }

        /// Completed hours require the snapshot to reach the end of the hour; the current
        /// in-progress hour only requires the snapshot to have observed into it.
        private static func hourIsObserved(_ hour: DateInterval, observedAt: Date, now: Date) -> Bool {
            hour.end <= now ? hour.end <= observedAt : hour.start <= observedAt
        }
    }
}
