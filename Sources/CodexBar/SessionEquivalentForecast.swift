import CodexBarCore
import Foundation

struct SessionEquivalentBurnEstimate: Equatable, Sendable {
    let medianWeeklyPercentPerWindow: Double
    let sampleCount: Int
}

struct SessionEquivalentForecast: Equatable, Sendable {
    static let sessionWindowMinutes = 300
    static let weeklyWindowMinutes = 10080
    static let resetTolerance: TimeInterval = 2 * 60

    let estimatedWindowsToExhaustWeekly: Double
    let windowsUntilReset: Int
    let sampleCount: Int
    let weeklyResetsAt: Date
    let weeklyUsedPercent: Double
    private(set) var weeklyWindowID: String?

    fileprivate static let sessionSeconds = TimeInterval(sessionWindowMinutes * 60)
    fileprivate static let weeklySeconds = TimeInterval(weeklyWindowMinutes * 60)

    fileprivate static func validReset(_ reset: Date, now: Date, duration: TimeInterval) -> Bool {
        let remaining = reset.timeIntervalSince(now)
        return remaining > 0 && remaining <= duration + self.resetTolerance
    }

    static func make(
        sessionWindow: RateWindow,
        weeklyWindow: RateWindow,
        burnEstimate: SessionEquivalentBurnEstimate,
        weeklyWindowID: String? = nil,
        now: Date,
        workDays: Int?,
        calendar: Calendar = .current) -> Self?
    {
        guard !sessionWindow.isSyntheticPlaceholder,
              sessionWindow.windowMinutes.map({ PlanUtilizationSeriesName.session.canonicalWindowMinutes($0) })
              == self.sessionWindowMinutes,
              weeklyWindow.windowMinutes.map({ PlanUtilizationSeriesName.weekly.canonicalWindowMinutes($0) })
              == self.weeklyWindowMinutes,
              let weeklyResetsAt = weeklyWindow.resetsAt,
              (0..<100).contains(weeklyWindow.usedPercent),
              burnEstimate.medianWeeklyPercentPerWindow.isFinite,
              burnEstimate.medianWeeklyPercentPerWindow > 0,
              burnEstimate.sampleCount >= SessionEquivalentBurnEstimator.minimumSampleCount,
              sessionWindow.resetsAt.map({ self.validReset($0, now: now, duration: self.sessionSeconds) }) ?? true,
              self.validReset(weeklyResetsAt, now: now, duration: self.weeklySeconds)
        else { return nil }

        let estimatedWindows = (100 - weeklyWindow.usedPercent) / burnEstimate.medianWeeklyPercentPerWindow
        guard estimatedWindows.isFinite else { return nil }

        let remainingSeconds = Self.effectiveRemainingSeconds(
            from: now,
            to: weeklyResetsAt,
            workDays: workDays,
            calendar: calendar)
        return Self(
            estimatedWindowsToExhaustWeekly: estimatedWindows,
            windowsUntilReset: Int(floor(remainingSeconds / self.sessionSeconds)),
            sampleCount: burnEstimate.sampleCount,
            weeklyResetsAt: weeklyResetsAt,
            weeklyUsedPercent: weeklyWindow.usedPercent,
            weeklyWindowID: weeklyWindowID)
    }

    func applies(to weeklyWindow: RateWindow, windowID: String?) -> Bool {
        guard weeklyWindow.windowMinutes.map({ PlanUtilizationSeriesName.weekly.canonicalWindowMinutes($0) })
            == Self.weeklyWindowMinutes,
            let resetsAt = weeklyWindow.resetsAt
        else {
            return false
        }
        return self.weeklyWindowID == windowID
            && abs(resetsAt.timeIntervalSince(self.weeklyResetsAt)) < Self.resetTolerance
            && abs(weeklyWindow.usedPercent - self.weeklyUsedPercent) < 0.001
    }

    private static func effectiveRemainingSeconds(
        from now: Date,
        to resetsAt: Date,
        workDays: Int?,
        calendar: Calendar) -> TimeInterval
    {
        let wallClockSeconds = resetsAt.timeIntervalSince(now)
        guard let workDays, workDays >= 2, workDays < 7 else { return wallClockSeconds }

        var workSeconds: TimeInterval = 0
        var cursor = now
        while cursor < resetsAt {
            guard let nextDay = calendar.date(
                byAdding: .day,
                value: 1,
                to: calendar.startOfDay(for: cursor)),
                nextDay > cursor
            else {
                return wallClockSeconds
            }
            let sliceEnd = min(nextDay, resetsAt)
            if Self.isWorkday(cursor, workDays: workDays, calendar: calendar) {
                workSeconds += sliceEnd.timeIntervalSince(cursor)
            }
            cursor = sliceEnd
        }
        return workSeconds
    }

    private static func isWorkday(_ date: Date, workDays: Int, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: date)
        let isoWeekday = weekday == 1 ? 7 : weekday - 1
        return isoWeekday <= workDays
    }
}

enum SessionEquivalentBurnEstimator {
    private static let sampleLimit = 7
    static let minimumSampleCount = 3
    private static let resetEquivalenceTolerance = SessionEquivalentForecast.resetTolerance

    private struct SessionGroup {
        let resetsAt: Date
        var entries: [PlanUtilizationHistoryEntry]
        var maximumUsedPercent: Double
    }

    private struct BurnObservation {
        let sessionUsedPercent: Double
        let weeklyEntry: PlanUtilizationHistoryEntry

        func precedes(_ other: Self) -> Bool {
            (self.weeklyEntry.capturedAt, self.sessionUsedPercent) < (
                other.weeklyEntry.capturedAt,
                other.sessionUsedPercent)
        }
    }

    static func estimate(
        histories: [PlanUtilizationSeriesHistory],
        currentSessionResetsAt: Date?,
        now: Date) -> SessionEquivalentBurnEstimate?
    {
        func entries(for name: PlanUtilizationSeriesName, minutes: Int) -> [PlanUtilizationHistoryEntry]? {
            guard let series = histories.first(where: {
                $0.name == name && name.canonicalWindowMinutes($0.windowMinutes) == minutes
            }), series.entries.allSatisfy(\.capturedAt.timeIntervalSinceReferenceDate.isFinite) else { return nil }
            return series.entries
        }

        guard let session = entries(for: .session, minutes: SessionEquivalentForecast.sessionWindowMinutes),
              let weekly = entries(for: .weekly, minutes: SessionEquivalentForecast.weeklyWindowMinutes)
        else { return nil }
        let sessionDuration = SessionEquivalentForecast.sessionSeconds
        if let currentSessionResetsAt,
           !SessionEquivalentForecast.validReset(currentSessionResetsAt, now: now, duration: sessionDuration)
        {
            return nil
        }

        let weeklyEntries = weekly
            .filter { self.validReset(for: $0, duration: SessionEquivalentForecast.weeklySeconds) != nil }
        guard !weeklyEntries.isEmpty else { return nil }

        var groups: [SessionGroup] = []
        for entry in session {
            guard let resetsAt = self.validReset(for: entry, duration: sessionDuration) else { continue }
            if let lastIndex = groups.indices.last,
               abs(groups[lastIndex].resetsAt.timeIntervalSince(resetsAt)) <= Self.resetEquivalenceTolerance
            {
                groups[lastIndex].entries.append(entry)
                groups[lastIndex].maximumUsedPercent = max(groups[lastIndex].maximumUsedPercent, entry.usedPercent)
            } else {
                if let previous = groups.last, previous.resetsAt > resetsAt {
                    // A reset correction starts a new history segment; never combine samples across it.
                    groups.removeAll(keepingCapacity: true)
                }
                groups.append(SessionGroup(
                    resetsAt: resetsAt,
                    entries: [entry],
                    maximumUsedPercent: entry.usedPercent))
            }
        }

        let cutoff = currentSessionResetsAt?.addingTimeInterval(-Self.resetEquivalenceTolerance)
        let candidates = groups.reversed().lazy.filter { group in
            group.maximumUsedPercent > 0 && group.resetsAt <= now && (cutoff.map { group.resetsAt < $0 } ?? true)
        }
        // An unmeasurable recent session still counts toward the sample limit.
        var burns: [Double] = candidates.prefix(self.sampleLimit).compactMap {
            self.normalizedBurn(for: $0, weeklyEntries: weeklyEntries)
        }

        guard burns.count >= Self.minimumSampleCount else { return nil }
        burns.sort()
        let middle = burns.count / 2
        let median = burns.count.isMultiple(of: 2)
            ? (burns[middle - 1] + burns[middle]) / 2
            : burns[middle]
        guard median.isFinite, median > 0 else { return nil }
        return SessionEquivalentBurnEstimate(
            medianWeeklyPercentPerWindow: median,
            sampleCount: burns.count)
    }

    private static func normalizedBurn(
        for group: SessionGroup,
        weeklyEntries: [PlanUtilizationHistoryEntry]) -> Double?
    {
        guard let first = group.entries.first, let last = group.entries.last else { return nil }

        // Tied captures need explicit usage ordering even when invalid samples were filtered out.
        var start: BurnObservation?
        var end: BurnObservation?
        for entry in group.entries {
            guard let weekly = self.weeklyEntry(at: entry.capturedAt, in: weeklyEntries) else { continue }
            let observation = BurnObservation(sessionUsedPercent: entry.usedPercent, weeklyEntry: weekly)
            if start.map({ observation.precedes($0) }) ?? true { start = observation }
            if end.map({ $0.precedes(observation) }) ?? true { end = observation }
        }

        let windowStart = group.resetsAt.addingTimeInterval(-SessionEquivalentForecast.sessionSeconds)
        if let weekly = self.weeklyEntry(at: windowStart, in: weeklyEntries, tolerance: self.resetEquivalenceTolerance),
           weekly.capturedAt < first.capturedAt
        {
            start = BurnObservation(sessionUsedPercent: 0, weeklyEntry: weekly)
        }
        if group.maximumUsedPercent >= 100,
           let weekly = self.weeklyEntry(
               at: group.resetsAt,
               in: weeklyEntries,
               tolerance: self.resetEquivalenceTolerance),
           last.capturedAt < weekly.capturedAt
        {
            end = BurnObservation(sessionUsedPercent: 100, weeklyEntry: weekly)
        }

        guard let start, let end,
              start.weeklyEntry.capturedAt < end.weeklyEntry.capturedAt,
              let startReset = start.weeklyEntry.resetsAt,
              let endReset = end.weeklyEntry.resetsAt,
              abs(startReset.timeIntervalSince(endReset)) <= Self.resetEquivalenceTolerance
        else {
            return nil
        }

        let sessionConsumption = end.sessionUsedPercent - start.sessionUsedPercent
        let weeklyBurn = end.weeklyEntry.usedPercent - start.weeklyEntry.usedPercent
        guard sessionConsumption > 0, weeklyBurn > 0 else { return nil }
        let fullAllowanceBurn = 100 * weeklyBurn / sessionConsumption
        guard fullAllowanceBurn.isFinite, fullAllowanceBurn > 0 else { return nil }
        return fullAllowanceBurn
    }

    private static func weeklyEntry(
        at target: Date,
        in entries: [PlanUtilizationHistoryEntry],
        tolerance: TimeInterval = 0) -> PlanUtilizationHistoryEntry?
    {
        var lower = 0
        var upper = entries.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if entries[middle].capturedAt < target {
                lower = middle + 1
            } else {
                upper = middle
            }
        }

        // Prefer the first exact match. Only boundaries allow an earlier sample, never a later one.
        if lower < entries.count, entries[lower].capturedAt == target { return entries[lower] }
        guard lower > 0, target.timeIntervalSince(entries[lower - 1].capturedAt) <= tolerance else { return nil }
        return entries[lower - 1]
    }

    private static func validReset(for entry: PlanUtilizationHistoryEntry, duration: TimeInterval) -> Date? {
        guard entry.usedPercent.isFinite, (0...100).contains(entry.usedPercent),
              let reset = entry.resetsAt else { return nil }
        let remaining = reset.timeIntervalSince(entry.capturedAt)
        guard remaining >= -self.resetEquivalenceTolerance, remaining <= duration + self.resetEquivalenceTolerance
        else { return nil }
        return reset
    }
}

private struct SessionEquivalentBurnCacheKey: Equatable {
    static let idleTimeBucketSeconds: TimeInterval = 60

    let historyRevision: Int
    let historySelectionIdentity: String
    let currentSessionResetsAt: Date?
    let weeklyWindowID: String?
    let idleTimeBucket: Int64?
}

struct SessionEquivalentBurnCacheEntry {
    fileprivate let key: SessionEquivalentBurnCacheKey
    fileprivate let estimate: SessionEquivalentBurnEstimate?
}

@MainActor
extension UsageStore {
    func sessionEquivalentForecast(
        provider: UsageProvider,
        sessionWindow: RateWindow,
        weeklyWindow: RateWindow,
        weeklyWindowID: String? = nil,
        historyIdentity: String? = nil,
        historySelection: PlanUtilizationHistorySelection? = nil,
        now: Date = .init()) -> SessionEquivalentForecast?
    {
        guard sessionWindow.windowMinutes.map({ PlanUtilizationSeriesName.session.canonicalWindowMinutes($0) })
            == SessionEquivalentForecast.sessionWindowMinutes
        else {
            return nil
        }
        let currentSessionResetsAt = sessionWindow.resetsAt
        guard currentSessionResetsAt?.timeIntervalSinceReferenceDate.isFinite ?? true else {
            return nil
        }

        let selection = historySelection ?? self.planUtilizationHistorySelection(for: provider)
        guard self.sessionEquivalentHistoryIdentityMatches(
            provider: provider,
            accountKey: selection.accountKey,
            historyIdentity: historyIdentity)
        else {
            return nil
        }
        let cacheKey = SessionEquivalentBurnCacheKey(
            historyRevision: self.planUtilizationHistoryRevision,
            historySelectionIdentity: selection.cacheIdentity,
            currentSessionResetsAt: currentSessionResetsAt,
            weeklyWindowID: weeklyWindowID,
            idleTimeBucket: currentSessionResetsAt == nil
                ? Int64(floor(now.timeIntervalSinceReferenceDate /
                        SessionEquivalentBurnCacheKey.idleTimeBucketSeconds))
                : nil)
        let burnEstimate: SessionEquivalentBurnEstimate?
        if let cached = self.sessionEquivalentBurnCache[provider.instanceID], cached.key == cacheKey {
            burnEstimate = cached.estimate
        } else {
            burnEstimate = SessionEquivalentBurnEstimator.estimate(
                histories: selection.histories,
                currentSessionResetsAt: currentSessionResetsAt,
                now: now)
            self.sessionEquivalentHistoryScanCount &+= 1
            self.sessionEquivalentBurnCache[provider.instanceID] = SessionEquivalentBurnCacheEntry(
                key: cacheKey,
                estimate: burnEstimate)
        }

        guard let burnEstimate else { return nil }
        return SessionEquivalentForecast.make(
            sessionWindow: sessionWindow,
            weeklyWindow: weeklyWindow,
            burnEstimate: burnEstimate,
            weeklyWindowID: weeklyWindowID,
            now: now,
            workDays: self.settings.weeklyProgressWorkDays)
    }
}
