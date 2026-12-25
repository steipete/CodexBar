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
        var hasMissingGap = false
        var hasDailyOnlyGap = false
        var hasWindowLimitGap = false

        var hasGap: Bool {
            self.hasMissingGap || self.hasDailyOnlyGap || self.hasWindowLimitGap
        }

        var partial: Bool {
            self.archiveIncomplete || self.hasGap
        }

        static let missing = Self(value: nil, hasMissingGap: true)

        static func sum(_ counts: [Self]) -> Self {
            let values = counts.compactMap(\.value)
            let total = SpendDashboardModel.safeIntSum(values)
            if total == nil, !values.isEmpty { return .missing }
            let hasMissingGap = counts.contains(where: \.hasMissingGap)
            let hasDailyOnlyGap = counts.contains(where: \.hasDailyOnlyGap)
            let hasWindowLimitGap = counts.contains(where: \.hasWindowLimitGap)
            let hasGap = hasMissingGap || hasDailyOnlyGap || hasWindowLimitGap
            // A known idle account cannot prove a zero for an unobserved one.
            let unknownZero = total == 0 && (hasGap || values.count < counts.count)
            return Self(
                value: unknownZero ? nil : total,
                archiveIncomplete: counts.contains(where: \.archiveIncomplete),
                hasMissingGap: hasMissingGap,
                hasDailyOnlyGap: hasDailyOnlyGap,
                hasWindowLimitGap: hasWindowLimitGap)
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

    struct ValidityWindow: Equatable, Sendable {
        let start: Date
        let end: Date

        func contains(_ date: Date) -> Bool {
            date >= self.start && date < self.end
        }
    }

    struct WindowLimit: Equatable, Sendable {
        let days: Int
        let label: String?
    }

    let calendar: Calendar
    let providers: [ProviderInstanceID]
    let providerWindowLimits: [WindowLimit?]
    let hours: Series
    let week: Series
    let month: Series
    let validity: ValidityWindow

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
        let sources = inputs.filter(Self.admitsInput).flatMap { input -> [Source] in
            let observedOverride = sourceObservationDates[input.id]
            if let snapshots = input.overviewSourceSnapshots {
                return snapshots.enumerated().map { index, snapshot in
                    var component = input
                    component.snapshot = snapshot
                    component.overviewSourceSnapshots = nil
                    return Source(
                        input: component,
                        context: context,
                        observedOverride: index == 0 ? observedOverride : nil)
                }
            }
            return [Source(
                input: input,
                context: context,
                observedOverride: observedOverride)]
        }
        guard sources.contains(where: {
            $0.days.values.contains { $0.value != nil } || $0.hours.values.contains { $0.value != nil }
        }) else { return nil }
        let grouped = Dictionary(grouping: sources, by: \.provider)
        let providers = Set(grouped.keys).union(missingProviders).sorted { $0.rawValue < $1.rawValue }
        let providerWindowLimits = providers.map { provider in
            (grouped[provider] ?? []).compactMap(\.windowLimit).min { lhs, rhs in
                lhs.days != rhs.days ? lhs.days < rhs.days : (lhs.label != nil && rhs.label == nil)
            }
        }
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
        self.providerWindowLimits = providerWindowLimits
        self.month = Series(days)
        self.week = Series(Array(days.suffix(7)))
        self.hours = Series(hours)
        let displayHour = calendar.dateInterval(of: .hour, for: now)
        let validStart = displayHour?.start ?? now
        let validEnd = sources.compactMap(\.nextExpiry).reduce(
            displayHour?.end ?? now.addingTimeInterval(3600),
            min)
        self.validity = ValidityWindow(start: validStart, end: validEnd)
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

    private static func admitsInput(_ input: SpendDashboardModel.ProviderInput) -> Bool {
        if self.supportsTokenHistory(input.provider) { return true }
        guard input.sourceKind == .openCodex else { return false }
        let snapshots = input.overviewSourceSnapshots ?? [input.snapshot]
        return snapshots.contains { snapshot in
            snapshot.last30DaysTokens != nil ||
                snapshot.daily.contains { $0.totalTokens != nil } ||
                snapshot.hourly.contains { $0.totalTokens != nil }
        }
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
        private static let utcCalendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")

        let provider: ProviderInstanceID
        let nextExpiry: Date?
        let windowLimit: WindowLimit?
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
            let observedAt = Self.observedAt(
                input: input,
                sourceCalendar: sourceCalendar,
                observedOverride: observedOverride)
            let sourceDays = Self.sourceDayCounts(
                input: input,
                sourceCalendar: sourceCalendar,
                context: context)
            self.windowLimit = sourceDays.values.contains(where: \.hasWindowLimitGap)
                ? WindowLimit(days: max(1, input.snapshot.historyDays), label: input.snapshot.historyLabel)
                : nil
            self.nextExpiry = Self.nextExpiry(
                sourceDays: sourceDays,
                sourceCalendar: sourceCalendar,
                observedAt: observedAt,
                now: context.now)
            let dailySourceDays = Self.qualifyElapsedDays(
                sourceDays,
                sourceCalendar: sourceCalendar,
                observedAt: observedAt,
                now: context.now)
            if sourceCalendar.timeZone == context.calendar.timeZone {
                for (day, count) in dailySourceDays where context.bounds.contains(day) {
                    self.days[day] = count
                }
            } else {
                let groupedByDisplayDay = Dictionary(grouping: dailySourceDays) {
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
                observedAt: observedAt,
                context: context)
        }

        private static func coverageAnchor(
            input: SpendDashboardModel.ProviderInput,
            sourceCalendar: Calendar) -> Date
        {
            if input.provider.firstPartyProvider == nil {
                return sourceCalendar.date(from: self.utcCalendar.dateComponents(
                    [.year, .month, .day], from: input.snapshot.updatedAt)) ?? input.snapshot.updatedAt
            }
            return input.snapshot.updatedAt
        }

        private static func observedAt(
            input: SpendDashboardModel.ProviderInput,
            sourceCalendar: Calendar,
            observedOverride: Date?) -> Date
        {
            let sourceEnd = sourceCalendar.startOfDay(for: Self.coverageAnchor(
                input: input,
                sourceCalendar: sourceCalendar))
            let sourceDayEnd = sourceCalendar.dateInterval(of: .day, for: sourceEnd)?.end
            let clamp: (Date) -> Date = { date in
                sourceDayEnd.map { min(date, $0) } ?? date
            }
            let baseObserved = clamp(input.snapshot.observedAt ?? input.snapshot.updatedAt)
            return max(baseObserved, observedOverride.map(clamp) ?? .distantPast)
        }

        private static func nextExpiry(
            sourceDays: [Date: Count],
            sourceCalendar: Calendar,
            observedAt: Date,
            now: Date) -> Date?
        {
            var earliest: Date?
            for day in sourceDays.keys {
                guard let dayEnd = sourceCalendar.dateInterval(of: .day, for: day)?.end,
                      dayEnd > now,
                      observedAt < dayEnd
                else { continue }
                earliest = earliest.map { min($0, dayEnd) } ?? dayEnd
            }
            return earliest
        }

        /// Elapsed days whose source observation cutoff fell before day end cannot prove exact
        /// totals: zero subtotals become unknown dashes, while positive subtotals stay partial.
        private static func qualifyElapsedDays(
            _ sourceDays: [Date: Count],
            sourceCalendar: Calendar,
            observedAt: Date,
            now: Date) -> [Date: Count]
        {
            var qualified: [Date: Count] = [:]
            qualified.reserveCapacity(sourceDays.count)
            for (day, count) in sourceDays {
                if let dayEnd = sourceCalendar.dateInterval(of: .day, for: day)?.end,
                   dayEnd <= now,
                   observedAt < dayEnd
                {
                    qualified[day] = Count(
                        value: count.value == 0 ? nil : count.value,
                        archiveIncomplete: count.archiveIncomplete,
                        hasMissingGap: true,
                        hasDailyOnlyGap: count.hasDailyOnlyGap)
                } else {
                    qualified[day] = count
                }
            }
            return qualified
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
            let tokens: Int? = if rows.isEmpty {
                knownEmpty ? 0 : nil
            } else if metered.isEmpty {
                nil
            } else {
                SpendDashboardModel.completeIntSum(metered.map { SpendDashboardModel.nonnegative($0.totalTokens) })
            }
            let hasGap = metered.count != rows.count || metered.contains { $0.incompleteRequestCount > 0 }
            return Count(
                value: tokens,
                archiveIncomplete: archiveIncomplete,
                hasMissingGap: hasGap || (tokens == nil && !archiveIncomplete))
        }

        /// A missing hour is idle only if the hourly feed reconciles to the source's day.
        private mutating func addHours(
            input: SpendDashboardModel.ProviderInput,
            sourceCalendar: Calendar,
            sourceDays: [Date: Count],
            observedAt: Date,
            context: Context)
        {
            guard !sourceDays.isEmpty else { return }
            let now = context.now
            let hourIntervals = context.hourIntervals
            let hourByStart = Dictionary(uniqueKeysWithValues: hourIntervals.map { ($0.start, $0) })
            let earliest = hourIntervals.first?.start.addingTimeInterval(-86400) ?? .distantFuture
            let recent = input.snapshot.hourly.filter { $0.hour >= earliest }
            let byDay = Dictionary(grouping: recent) { sourceCalendar.startOfDay(for: $0.hour) }
            let hourlyDays = Set(byDay.keys)
            // Idle days have no hourly rows. A covered zero-token source day proves every
            // observed displayed hour wholly inside covered idle source days was idle,
            // while a covered active day with no hourly rows marks a daily-only gap.
            for displayed in hourIntervals where Self.hourIsObserved(displayed, observedAt: observedAt, now: now) {
                guard let count = self.hourCountFromDaily(
                    for: displayed,
                    sourceCalendar: sourceCalendar,
                    sourceDays: sourceDays,
                    hourlyDays: hourlyDays)
                else { continue }
                self.hours[displayed.start] = count
            }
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
                        hasMissingGap: !reconciled || !observed || !entries.allSatisfy(\.tokensAreComplete))
                }
            }
        }

        /// Reconciles source aggregates and builds per-source-day counts in the feed's native
        /// billing calendar before projecting onto display-calendar chart buckets, keeping
        /// unknown days isolated so an older gap in 30D cannot erase valid counts in 7D.
        private static func sourceDayCounts(
            input: SpendDashboardModel.ProviderInput,
            sourceCalendar: Calendar,
            context: Context) -> [Date: Count]
        {
            let snapshot = input.snapshot
            let settledForkGap = SpendDashboardModel.hasSettledCodexForkGap(input)
            guard snapshot.historyCoverageIsEstablished || snapshot.historyScanIsPartial || settledForkGap else {
                return [:]
            }
            let coverageAnchor = Self.coverageAnchor(input: input, sourceCalendar: sourceCalendar)
            let sourceEnd = sourceCalendar.startOfDay(for: coverageAnchor)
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
            guard !hasInvalidTokenHistory, tokenAggregateIsConsistent else { return [:] }
            if entriesByDay.isEmpty,
               !hasCompleteTokenHistory,
               !settledForkGap,
               !snapshot.historyScanIsPartial
            {
                return [:]
            }
            let knownEmpty = snapshot.historyIsFullyScanned && hasCompleteTokenHistory
            let windowLower = min(
                context.bounds.lowerBound,
                context.hourIntervals.first?.start ?? context.bounds.lowerBound).addingTimeInterval(-86400)
            let windowUpper = max(
                context.bounds.upperBound,
                context.hourIntervals.last?.end ?? context.bounds.upperBound).addingTimeInterval(86400)
            let windowStart = sourceCalendar.startOfDay(for: windowLower)
            let windowEnd = sourceCalendar.startOfDay(for: windowUpper)
            let start = max(sourceRange.lowerBound, windowStart)
            let end = min(sourceRange.upperBound, windowEnd)
            var counts: [Date: Count] = [:]
            if knownEmpty, windowStart < start {
                var limitedDay = windowStart
                while limitedDay < start, limitedDay <= windowEnd {
                    if inChartWindow(limitedDay) {
                        counts[limitedDay] = Count(value: nil, hasWindowLimitGap: true)
                    }
                    guard let next = sourceCalendar.date(byAdding: .day, value: 1, to: limitedDay) else { break }
                    limitedDay = sourceCalendar.startOfDay(for: next)
                }
            }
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

        private func hourCountFromDaily(
            for hour: DateInterval,
            sourceCalendar: Calendar,
            sourceDays: [Date: Count],
            hourlyDays: Set<Date>) -> Count?
        {
            guard hour.duration > 0 else { return nil }
            let firstDay = sourceCalendar.startOfDay(for: hour.start)
            let lastDay = sourceCalendar.startOfDay(for: hour.end.addingTimeInterval(-1))
            let sourceDaysInHour = firstDay == lastDay ? [firstDay] : [firstDay, lastDay]
            var archiveIncomplete = false
            var hasDailyOnlyActivity = false
            var hasWindowLimit = false
            for sourceDay in sourceDaysInHour {
                guard let daily = sourceDays[sourceDay], !daily.hasMissingGap else { return nil }
                archiveIncomplete = archiveIncomplete || daily.archiveIncomplete
                if daily.hasWindowLimitGap {
                    hasWindowLimit = true
                    continue
                }
                if daily.hasDailyOnlyGap {
                    hasDailyOnlyActivity = true
                    continue
                }
                if let value = daily.value, value > 0 {
                    guard !hourlyDays.contains(sourceDay) else { return nil }
                    hasDailyOnlyActivity = true
                }
            }
            if hasWindowLimit {
                return Count(
                    value: nil,
                    archiveIncomplete: archiveIncomplete,
                    hasDailyOnlyGap: hasDailyOnlyActivity,
                    hasWindowLimitGap: true)
            }
            if hasDailyOnlyActivity {
                return Count(value: nil, archiveIncomplete: archiveIncomplete, hasDailyOnlyGap: true)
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
