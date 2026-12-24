import Foundation

extension CostUsageTokenSnapshot {
    public static let quotaWeekMinutes = 7 * 24 * 60

    /// Buckets local cost into consecutive quota windows.
    ///
    /// Pass the live Weekly `resetsAt` / `windowMinutes` to match the quota bar. When reset
    /// metadata is missing, no quota summaries are returned; calendar reports remain available.
    /// Exact slices use half-open `[start, end)` membership so an event is never counted in two
    /// windows. Legacy hour buckets and daily residuals are treated as intervals; if a reset cuts
    /// such a coarse interval, that interval is omitted instead of guessing its side. Other days
    /// and fully contained buckets in the same window still count.
    ///
    /// `observedNextResets` are previously published Weekly `resetsAt` values (for example from
    /// legacy callers). Pass `resetObservations` to retain forecast chronology. Cancelled forecasts
    /// are excluded from elapsed reset candidates. Unconfirmed boundaries remain estimated,
    /// so an official rollover and a later banked reset on the same day become two windows instead
    /// of one 7-day block. Gaps larger than one quota week between those observed resets are filled
    /// with nominal weekly boundaries. `observedResetInstants` are known start times such as a
    /// redeemed reset-credit `redeemedAt`.
    public func quotaWeekSummaries(
        resetAt: Date?,
        windowMinutes: Int? = nil,
        observedNextResets: [Date] = [],
        observedResetInstants: [Date] = [],
        resetObservations: [CostUsageQuotaResetObservation] = [],
        weekCount: Int = 4,
        now: Date? = nil,
        calendar: Calendar = .current) -> [CostUsageQuotaWeek]
    {
        guard let resetAt, resetAt.timeIntervalSince1970.isFinite else { return [] }
        let calendar = CostUsageLocalDay.gregorianCalendar(matching: calendar)
        let now = now ?? self.updatedAt
        let duration = TimeInterval(Self.normalizedQuotaWeekMinutes(windowMinutes) * 60)
        let evidence = QuotaResetEvidence(
            observations: resetObservations,
            resetInstants: observedResetInstants,
            duration: duration,
            now: now)
        guard !evidence.isCancelled(resetAt) else { return [] }
        let historyStart = calendar.date(
            byAdding: .day,
            value: -(max(1, self.historyDays) - 1),
            to: calendar.startOfDay(for: self.updatedAt)) ?? self.updatedAt
        let projectionDays = self.memoizedQuotaProjectionDays(calendar: calendar)

        let count = max(1, min(weekCount, Self.maxQuotaWeeks))
        let boundaries = Self.quotaWeekBoundaries(
            resetAt: resetAt,
            observedNextResets: observedNextResets,
            evidence: evidence,
            weekCount: count,
            calendar: calendar)
        var weeks: [CostUsageQuotaWeek] = []
        weeks.reserveCapacity(count)
        for endIndex in boundaries.indices.dropFirst().reversed().prefix(count) {
            let offset = weeks.count
            let end = boundaries[endIndex]
            let start = boundaries[endIndex - 1]
            // A window that starts before scanned history would report a truncated slice as a
            // complete older week. Keep the current window (it is the live quota) and drop the rest.
            if offset > 0, start < historyStart {
                break
            }
            let projection = Self.projectQuotaWindow(start: start, end: end, days: projectionDays)
            let covered = self.historyIsFullyScanned && start >= historyStart
            weeks.append(CostUsageQuotaWeek(
                offset: offset,
                start: start,
                end: end,
                totalTokens: projection.totalTokens,
                totalCostUSD: projection.totalCostUSD,
                entryCount: projection.entryCount,
                tokensAreComplete: projection.tokensAreComplete && covered,
                costIsComplete: projection.costIsComplete && covered,
                boundariesAreEstimated: !evidence.confirms(start)
                    || (offset > 0 && !evidence.confirms(end)) || resetAt <= now))
        }
        return weeks
    }

    /// Builds the per-day projection off the caller's critical path. The projection walks every
    /// exact slice, so callers that publish a snapshot to UI should warm it from a background task;
    /// `quotaWeekSummaries` then reuses it instead of rebuilding it on each menu card build.
    public func warmQuotaProjection(calendar: Calendar = .current) {
        _ = self.memoizedQuotaProjectionDays(calendar: CostUsageLocalDay.gregorianCalendar(matching: calendar))
    }

    private func memoizedQuotaProjectionDays(calendar: Calendar) -> [QuotaProjectionDay] {
        self.quotaProjectionMemo.days(timeZone: calendar.timeZone) {
            Self.quotaProjectionDays(
                daily: self.daily,
                quotaSlices: self.quotaSlices,
                hourly: self.hourly,
                calendar: calendar)
        }
    }

    public static let quotaWeekBoundaryTolerance: TimeInterval = 2 * 60
    private static let maxQuotaWeeks = 8
    /// Weeks last up to eight days. The extra one covers snapshots that are a few days old.
    static let quotaWeekReachDays = (maxQuotaWeeks + 1) * 8

    /// Reconstructs quota-window edges from the live next reset plus any previously observed
    /// Weekly `resetsAt` values or known reset instants. Future observed next-reset values
    /// contribute their nominal window start, but are not treated as reset instants until elapsed.
    public static func quotaWeekBoundaries(
        liveNextReset: Date?,
        observedNextResets: [Date],
        observedResetInstants: [Date] = [],
        resetObservations: [CostUsageQuotaResetObservation] = [],
        windowMinutes: Int? = nil,
        weekCount: Int = 4,
        now: Date,
        calendar: Calendar = .current) -> [Date]
    {
        let calendar = CostUsageLocalDay.gregorianCalendar(matching: calendar)
        let duration = TimeInterval(self.normalizedQuotaWeekMinutes(windowMinutes) * 60)
        let evidence = QuotaResetEvidence(
            observations: resetObservations,
            resetInstants: observedResetInstants,
            duration: duration,
            now: now)
        return self.quotaWeekBoundaries(
            resetAt: liveNextReset,
            observedNextResets: observedNextResets,
            evidence: evidence,
            weekCount: max(1, min(weekCount, self.maxQuotaWeeks)),
            calendar: calendar)
    }

    private struct QuotaWeekStride {
        let duration: TimeInterval
        let calendar: Calendar
        let usesCalendarFallback: Bool

        func step(from date: Date, weeks: Int) -> Date {
            if self.usesCalendarFallback {
                return self.calendar.date(byAdding: .day, value: 7 * weeks, to: date)
                    ?? date.addingTimeInterval(self.duration * TimeInterval(weeks))
            }
            return date.addingTimeInterval(self.duration * TimeInterval(weeks))
        }
    }

    private static func quotaWeekBoundaries(
        resetAt: Date?,
        observedNextResets: [Date],
        evidence: QuotaResetEvidence,
        weekCount: Int,
        calendar: Calendar) -> [Date]
    {
        let nextResets = observedNextResets + evidence.observations.map(\.resetsAt)
        let now = evidence.now
        let duration = evidence.duration
        let currentEnd = self.currentQuotaWeekEnd(
            resetAt: resetAt, duration: duration, now: now, calendar: calendar)
        let stride = QuotaWeekStride(duration: duration, calendar: calendar, usesCalendarFallback: resetAt == nil)
        var dates: [Date] = [
            currentEnd,
            stride.step(from: currentEnd, weeks: -1),
        ]
        dates.reserveCapacity(weekCount + 1 + nextResets.count * 2 + evidence.resetInstants.count)
        for next in nextResets where next.timeIntervalSince1970.isFinite {
            // Retain the prior period's nominal start, but never revive a cancelled forecast.
            dates.append(stride.step(from: next, weeks: -1))
            if next <= now, !evidence.isCancelled(next) {
                dates.append(next)
            }
        }
        let latestAllowed = currentEnd.addingTimeInterval(self.quotaWeekBoundaryTolerance)
        // Only the requested recent windows can be displayed. Bound gap filling even for
        // very old, but finite, persisted dates.
        let earliestNeeded = stride.step(from: currentEnd, weeks: -(weekCount + 2))
        var unique = self.uniqueSortedDates(dates)
            .filter { $0 >= earliestNeeded && $0 <= latestAllowed }
        // The live reset is authoritative. Ascending tolerance de-duplication otherwise keeps an
        // older observed reset and can make the current window end just before `now`.
        unique.removeAll { abs($0.timeIntervalSince(currentEnd)) < self.quotaWeekBoundaryTolerance }
        unique.append(currentEnd)
        unique.sort()
        unique = self.fillQuotaWeekBoundaryGaps(unique, stride: stride)
        let needed = weekCount + 1
        var previousCount = -1
        while unique.count < needed, unique.count != previousCount, let oldest = unique.first {
            previousCount = unique.count
            unique.insert(stride.step(from: oldest, weeks: -1), at: 0)
            unique = self.uniqueSortedDates(unique)
        }
        let elapsedForecasts = Set(nextResets.filter { $0 <= now && !evidence.isCancelled($0) })
        unique.removeAll { date in
            date != currentEnd && !elapsedForecasts.contains(date)
                && evidence.resetInstants.contains {
                    abs($0.timeIntervalSince(date)) < self.quotaWeekBoundaryTolerance
                }
        }
        // Exact redeemed instants must survive forecast jitter de-duplication, including
        // multiple real resets less than two minutes apart.
        unique.append(contentsOf: evidence.resetInstants.filter { $0 >= earliestNeeded && $0 < currentEnd })
        return Array(Set(unique)).sorted()
    }

    /// Insert nominal weekly ticks inside gaps larger than one quota week, so a 30-day hole
    /// between observed resets does not collapse into a single "previous window". Gaps shorter
    /// than `duration` (official plus banked reset on the same day) stay intact.
    private static func fillQuotaWeekBoundaryGaps(_ dates: [Date], stride: QuotaWeekStride) -> [Date] {
        guard dates.count >= 2 else { return dates }
        var filled: [Date] = []
        filled.reserveCapacity(dates.count)
        filled.append(dates[0])
        for later in dates.dropFirst() {
            var cursor = filled[filled.count - 1]
            while true {
                let next = stride.step(from: cursor, weeks: 1)
                if next <= cursor { break }
                if later.timeIntervalSince(next) <= self.quotaWeekBoundaryTolerance { break }
                filled.append(next)
                cursor = next
            }
            filled.append(later)
        }
        return self.uniqueSortedDates(filled)
    }

    private static func uniqueSortedDates(_ dates: [Date]) -> [Date] {
        let sorted = dates.sorted()
        var unique: [Date] = []
        unique.reserveCapacity(sorted.count)
        for date in sorted {
            if let last = unique.last, abs(date.timeIntervalSince(last)) < self.quotaWeekBoundaryTolerance {
                continue
            }
            unique.append(date)
        }
        return unique
    }

    public static func normalizedQuotaWeekMinutes(_ windowMinutes: Int?) -> Int {
        let week = self.quotaWeekMinutes
        guard let windowMinutes, (week - 24 * 60)...(week + 24 * 60) ~= windowMinutes else {
            return week
        }
        return windowMinutes
    }

    public static func quotaWeekReset(from window: RateWindow?) -> Date? {
        guard let window else { return nil }
        if let minutes = window.windowMinutes, minutes != self.normalizedQuotaWeekMinutes(minutes) { return nil }
        return window.resetsAt
    }

    private static func currentQuotaWeekEnd(
        resetAt: Date?,
        duration: TimeInterval,
        now: Date,
        calendar: Calendar) -> Date
    {
        if let resetAt {
            if resetAt > now {
                return resetAt
            }
            let elapsed = now.timeIntervalSince(resetAt)
            let periods = floor(elapsed / duration) + 1
            return resetAt.addingTimeInterval(periods * duration)
        }
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
    }

    fileprivate struct QuotaProjectionSlice {
        let start: Date
        /// Nil denotes an exact event. Non-nil denotes a coarse `[start, end)` interval.
        let end: Date?
        let totalTokens: Int?
        let costUSD: Double?
        let tokensAreComplete: Bool
        let costIsComplete: Bool

        func overlaps(start windowStart: Date, end windowEnd: Date) -> Bool {
            if let end {
                return self.start < windowEnd && end > windowStart
            }
            return self.start >= windowStart && self.start < windowEnd
        }

        func isContained(start windowStart: Date, end windowEnd: Date) -> Bool {
            if let end {
                return self.start >= windowStart && end <= windowEnd
            }
            return self.start >= windowStart && self.start < windowEnd
        }
    }

    fileprivate enum QuotaProjectionSlices: RandomAccessCollection {
        case exact(ArraySlice<CostUsageTimedEntry>)
        case materialized([QuotaProjectionSlice])

        var startIndex: Int {
            0
        }

        var endIndex: Int {
            switch self {
            case let .exact(entries): entries.count
            case let .materialized(slices): slices.count
            }
        }

        subscript(index: Int) -> QuotaProjectionSlice {
            switch self {
            case let .exact(entries): Self.slice(entries[entries.startIndex + index])
            case let .materialized(slices): slices[index]
            }
        }

        static func slice(_ entry: CostUsageTimedEntry) -> QuotaProjectionSlice {
            QuotaProjectionSlice(
                start: entry.timestamp,
                end: nil,
                totalTokens: entry.totalTokens,
                costUSD: entry.costUSD,
                tokensAreComplete: entry.tokensAreComplete,
                costIsComplete: entry.costIsComplete)
        }
    }

    fileprivate struct QuotaProjectionDay {
        let start: Date
        let end: Date
        let daily: CostUsageDailyReport.Entry?
        let slices: QuotaProjectionSlices

        func overlaps(start windowStart: Date, end windowEnd: Date) -> Bool {
            self.start < windowEnd && self.end > windowStart
        }

        func isContained(start windowStart: Date, end windowEnd: Date) -> Bool {
            self.start >= windowStart && self.end <= windowEnd
        }
    }

    private struct QuotaWindowProjection {
        let totalTokens: Int?
        let totalCostUSD: Double?
        let entryCount: Int
        let tokensAreComplete: Bool
        let costIsComplete: Bool
    }

    private static func quotaProjectionDays(
        daily: [CostUsageDailyReport.Entry],
        quotaSlices: [CostUsageTimedEntry],
        hourly: [CostUsageHourlyEntry],
        calendar: Calendar) -> [QuotaProjectionDay]
    {
        var exactByDay: [String: ArraySlice<CostUsageTimedEntry>] = [:]
        var slicesByDay: [String: [QuotaProjectionSlice]] = [:]
        var dayMemo = CostUsageLocalDayKeyMemo()
        if !quotaSlices.isEmpty {
            // Native reports are chronological. Keep each day's run in the snapshot's own storage.
            var start = 0
            while start < quotaSlices.count {
                let dayKey = dayMemo.key(for: quotaSlices[start].timestamp, calendar: calendar)
                var end = start + 1
                while end < quotaSlices.count, quotaSlices[end].timestamp < dayMemo.end,
                      quotaSlices[end].timestamp >= quotaSlices[end - 1].timestamp
                {
                    end += 1
                }
                let run = quotaSlices[start..<end]
                if exactByDay[dayKey] == nil {
                    exactByDay[dayKey] = run
                } else {
                    slicesByDay[dayKey, default: []].append(contentsOf: run.lazy.map(QuotaProjectionSlices.slice))
                }
                start = end
            }
            for slice in self.quotaHourlyResidualSlices(
                exact: quotaSlices,
                hourly: hourly,
                calendar: calendar)
            {
                let dayKey = dayMemo.key(for: slice.start, calendar: calendar)
                slicesByDay[dayKey, default: []].append(slice)
            }
        } else {
            for entry in hourly {
                let dayKey = dayMemo.key(for: entry.hour, calendar: calendar)
                let hourEnd = calendar.date(byAdding: .hour, value: 1, to: entry.hour)
                    ?? entry.hour.addingTimeInterval(60 * 60)
                slicesByDay[dayKey, default: []].append(QuotaProjectionSlice(
                    start: entry.hour,
                    end: hourEnd,
                    totalTokens: entry.totalTokens,
                    costUSD: entry.costUSD,
                    tokensAreComplete: entry.tokensAreComplete,
                    costIsComplete: entry.costIsComplete))
            }
        }

        var dailyByDay: [String: CostUsageDailyReport.Entry] = [:]
        for entry in daily {
            guard let dayKey = self.localDayKey(for: entry.date, calendar: calendar) else { continue }
            dailyByDay[dayKey] = entry
        }

        return Set(dailyByDay.keys).union(exactByDay.keys).union(slicesByDay.keys)
            .compactMap { dayKey -> QuotaProjectionDay? in
                guard let dayStart = CostUsageLocalDay.date(fromKey: dayKey, calendar: calendar),
                      let dayEnd = calendar.dateInterval(of: .day, for: dayStart)?.end
                else { return nil }
                let exact = exactByDay[dayKey] ?? []
                let slices: QuotaProjectionSlices
                if let additional = slicesByDay[dayKey] {
                    // Preserve stable ordering of equal timestamps, with exact events before residuals.
                    let combined = exact.map(QuotaProjectionSlices.slice) + additional
                    slices = .materialized(combined.sorted { $0.start < $1.start })
                } else {
                    slices = .exact(exact)
                }
                return QuotaProjectionDay(
                    start: dayStart,
                    end: dayEnd,
                    daily: dailyByDay[dayKey],
                    slices: slices)
            }
            .sorted { $0.start < $1.start }
    }

    /// Preserve legacy/coarse providers when their hourly data is merged with a newer exact
    /// source. Native scanners publish both views, so only the provable hourly-minus-exact
    /// remainder is retained and no exact usage is counted twice.
    private static func quotaHourlyResidualSlices(
        exact: [CostUsageTimedEntry],
        hourly: [CostUsageHourlyEntry],
        calendar: Calendar) -> [QuotaProjectionSlice]
    {
        guard !hourly.isEmpty else { return [] }
        var exactByHour: [Date: CostUsageTemporalTotals] = [:]
        var hourMemo = CostUsageHourStartMemo()
        for entry in exact {
            let hourStart = hourMemo.start(for: entry.timestamp, calendar: calendar)
            exactByHour[hourStart, default: CostUsageTemporalTotals()].add(entry)
        }

        return hourly.compactMap { entry -> QuotaProjectionSlice? in
            let interval = calendar.dateInterval(of: .hour, for: entry.hour)
            let hourStart = interval?.start ?? entry.hour
            let hourEnd = interval?.end
                ?? calendar.date(byAdding: .hour, value: 1, to: hourStart)
                ?? hourStart.addingTimeInterval(60 * 60)
            let exactHour = exactByHour[hourStart]

            let residualTokens: Int? = {
                guard let hourlyTokens = entry.totalTokens, hourlyTokens >= 0 else { return nil }
                guard let exactHour else { return hourlyTokens }
                guard let exactTokens = exactHour.knownTokenSubtotal, exactTokens <= hourlyTokens else { return nil }
                return hourlyTokens - exactTokens
            }()
            let residualCost: Double? = {
                guard let hourlyCost = entry.costUSD, hourlyCost.isFinite, hourlyCost >= 0 else { return nil }
                guard let exactHour else { return hourlyCost }
                guard let exactCost = exactHour.knownCostSubtotal else { return nil }
                let residual = hourlyCost - exactCost
                let tolerance = max(1e-9, abs(hourlyCost) * 1e-9)
                guard residual >= -tolerance else { return nil }
                return abs(residual) <= tolerance ? 0 : residual
            }()

            let tokensAreComplete = residualTokens != nil && entry.tokensAreComplete
                && (exactHour?.tokensAreComplete ?? true)
            let costIsComplete = residualCost != nil && entry.costIsComplete && (exactHour?.costIsComplete ?? true)
            if residualTokens == 0, residualCost == 0, tokensAreComplete, costIsComplete {
                return nil
            }
            return QuotaProjectionSlice(
                start: hourStart,
                end: hourEnd,
                totalTokens: residualTokens,
                costUSD: residualCost,
                tokensAreComplete: tokensAreComplete,
                costIsComplete: costIsComplete)
        }
    }

    private static func projectQuotaWindow(
        start: Date,
        end: Date,
        days: [QuotaProjectionDay]) -> QuotaWindowProjection
    {
        var totals = CostUsageTemporalTotals()
        var entryCount = 0
        var tokensAreComplete = true
        var costIsComplete = true

        for day in days where day.overlaps(start: start, end: end) {
            let projection = QuotaDayProjection(day: day, start: start, end: end)
            totals.add(totalTokens: projection.tokens, costUSD: projection.cost)
            tokensAreComplete = tokensAreComplete && projection.tokensAreComplete
            costIsComplete = costIsComplete && projection.costIsComplete
            entryCount += projection.entryCount
        }

        return QuotaWindowProjection(
            totalTokens: totals.totalTokens,
            totalCostUSD: totals.costUSD,
            entryCount: entryCount,
            tokensAreComplete: tokensAreComplete && totals.totalTokens != nil,
            costIsComplete: costIsComplete && totals.costUSD != nil)
    }

    /// Reconcile against the whole day, but charge only contained slices. A cut coarse interval
    /// affects completeness even when its value cannot be assigned to either side of a reset.
    private struct QuotaDayProjection {
        var tokens: Int?
        var cost: Double?
        var tokensAreComplete = true
        var costIsComplete = true
        var entryCount = 0

        init(day: QuotaProjectionDay, start: Date, end: Date) {
            var whole = CostUsageTemporalTotals()
            var window = CostUsageTemporalTotals()
            for slice in day.slices {
                // Invalid evidence is missing for reconciliation, but invalidates a contained subtotal.
                whole.addTokens(slice.totalTokens.flatMap { $0 >= 0 ? $0 : nil })
                whole.addCost(slice.costUSD.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
                let contained = slice.isContained(start: start, end: end)
                if contained {
                    window.add(totalTokens: slice.totalTokens, costUSD: slice.costUSD)
                }
                if slice.overlaps(start: start, end: end) {
                    self.entryCount += 1
                    if !slice.tokensAreComplete || (!contained && slice.totalTokens != 0) {
                        self.tokensAreComplete = false
                    }
                    if !slice.costIsComplete || (!contained && slice.costUSD != 0) {
                        self.costIsComplete = false
                    }
                }
            }

            // Preserve invalid arithmetic separately from a missing value when adding this day.
            self.tokens = window.knownTokenSubtotal == nil ? -1 : window.totalTokens
            self.cost = window.knownCostSubtotal == nil ? -1 : window.costUSD
            let empty = day.slices.isEmpty
            if empty { self.entryCount += 1 }
            guard let daily = day.daily else { return }
            let incomplete = daily.incompleteRequestCount
            let metered = (daily.unmeteredRequestCount ?? 0) <= 0 && incomplete == 0
            let priced = metered && (daily.unpricedRequestCount ?? 0) <= 0
                && !(daily.modelBreakdowns ?? []).contains { $0.costUSD == nil }
            let contained = day.isContained(start: start, end: end)
            let usedTokens = self.reconcileTokens(daily.totalTokens, whole: whole, empty: empty, contained: contained)
            let usedCost = self.reconcileCost(
                daily.costUSD, whole: whole, empty: empty, contained: contained, priced: priced)
            if !empty, usedTokens || usedCost { self.entryCount += 1 }
            self.tokensAreComplete = self.tokensAreComplete && metered
            self.costIsComplete = self.costIsComplete && priced
            if incomplete > 0, daily.totalTokens == nil, daily.costUSD == nil {
                self.tokens = nil
                self.cost = nil
            }
        }

        /// Return whether a daily remainder contributed an extra entry.
        private mutating func reconcileTokens(
            _ daily: Int?, whole: CostUsageTemporalTotals, empty: Bool, contained: Bool) -> Bool
        {
            guard let daily else {
                self.tokensAreComplete = false
                return false
            }
            guard let subtotal = whole.knownTokenSubtotal, subtotal <= daily else {
                self.tokens = -1
                self.tokensAreComplete = false
                return false
            }
            if empty || whole.tokensAreComplete, subtotal == daily {
                if empty { self.tokens = 0 }
                return false
            }
            guard contained else {
                self.tokensAreComplete = false
                return false
            }
            self.tokens = daily
            return true
        }

        private mutating func reconcileCost(
            _ daily: Double?, whole: CostUsageTemporalTotals, empty: Bool, contained: Bool, priced: Bool) -> Bool
        {
            guard let daily else {
                self.costIsComplete = false
                return false
            }
            guard daily.isFinite, daily >= 0 else {
                self.cost = -1
                self.costIsComplete = false
                return false
            }
            if !priced {
                // Partial daily and timed evidence can overlap. Keep the larger proven subtotal.
                guard contained, self.cost != -1 else { return false }
                self.cost = max(daily, self.cost ?? 0)
                return true
            }
            let tolerance = max(1e-9, abs(daily) * 1e-9)
            guard let subtotal = whole.knownCostSubtotal, subtotal <= daily + tolerance else {
                self.cost = -1
                self.costIsComplete = false
                return false
            }
            let exact = empty ? daily == 0 : whole.costIsComplete && abs(subtotal - daily) <= tolerance
            if exact {
                if empty { self.cost = 0 }
                return false
            }
            guard contained else {
                self.costIsComplete = false
                return false
            }
            self.cost = daily
            return true
        }
    }
}

/// Snapshots built from the same immutable report share a projection for one bucket time zone.
/// Reset boundaries and publication timestamps are applied separately on every read.
/// The memo never participates in equality.
final class CostUsageQuotaProjectionMemo: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var cached: (timeZone: TimeZone, days: [CostUsageTokenSnapshot.QuotaProjectionDay])?

    var materializedSliceCount: Int? {
        self.lock.withLock {
            self.cached?.days.reduce(0) { count, day in
                guard case let .materialized(slices) = day.slices else { return count }
                return count + slices.count
            }
        }
    }

    static func == (_: CostUsageQuotaProjectionMemo, _: CostUsageQuotaProjectionMemo) -> Bool {
        true
    }

    fileprivate func days(
        timeZone: TimeZone,
        build: () -> [CostUsageTokenSnapshot.QuotaProjectionDay]) -> [CostUsageTokenSnapshot.QuotaProjectionDay]
    {
        self.lock.withLock {
            if let cached = self.cached, cached.timeZone == timeZone { return cached.days }
            let days = build()
            self.cached = (timeZone, days)
            return days
        }
    }
}
