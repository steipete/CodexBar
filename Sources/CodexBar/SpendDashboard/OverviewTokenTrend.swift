import CodexBarCore
import Foundation

/// Presentation projection for the Overview 7D / 30D stacked token chart, reusing
/// `SpendDashboardModel.inputSummary` so Overview and Usage & Spend share one accounting path.
struct OverviewTokenTrend: Equatable, Sendable {
    enum Period: CaseIterable {
        case week, month
    }

    struct Count: Equatable, Sendable {
        let value: Int?
        var isPartial = false
        var isCompletedUTCDayOnly = false

        static let missing = Self(value: nil, isPartial: true)
        static let completedUTCDayPending = Self(value: nil, isPartial: true, isCompletedUTCDayOnly: true)

        static func sum(_ counts: [Self]) -> Self {
            let values = counts.compactMap(\.value)
            let total = SpendDashboardModel.safeIntSum(values)
            if total == nil, !values.isEmpty { return .missing }
            let hasMissing = values.count < counts.count
            let isPartial = counts.contains(where: \.isPartial) || hasMissing
            let partialCounts = counts.filter { $0.isPartial || $0.value == nil }
            let isCompletedUTCDayOnly = isPartial && !partialCounts.isEmpty
                && partialCounts.allSatisfy(\.isCompletedUTCDayOnly)
            // A known idle account cannot prove a zero for an unobserved one,
            // while a measured zero lower bound (e.g. settled Codex fork) stays ~0.
            let unknownZero = total == 0 && hasMissing
            return Self(
                value: unknownZero ? nil : total,
                isPartial: isPartial,
                isCompletedUTCDayOnly: isCompletedUTCDayOnly)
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
    let week: Series
    let month: Series
    let setupReasons: [ProviderInstanceID: String]

    func series(_ period: Period) -> Series {
        switch period {
        case .week: self.week
        case .month: self.month
        }
    }

    init?(
        inputs: [SpendDashboardModel.ProviderInput],
        missingProviders: Set<ProviderInstanceID> = [],
        setupReasons: [ProviderInstanceID: String] = [:],
        verifiedScanWindows: [ProviderInstanceID: OpenCodeGoUsageSnapshot.LocalDailyScan] = [:],
        now: Date,
        calendar: Calendar,
        deviceCalendar: Calendar = .current)
    {
        let calendar = SpendDashboardModel.gregorianCalendar(timeZone: calendar.timeZone)
        let admittedInputs = inputs.filter(Self.admitsInput)
        let admittedProviders = Set(admittedInputs.map(\.provider))
        let missingProviders = missingProviders.filter(Self.supportsTokenHistory)
        let monthBounds = CostReportingPeriod.rolling(days: 30).bounds(now: now, calendar: calendar)
        let monthDates = (0..<30).compactMap {
            calendar.date(byAdding: .day, value: $0 - 29, to: monthBounds.upperBound)
                .map(calendar.startOfDay(for:))
        }
        var partialEmptyScanCoveredDays: [ProviderInstanceID: Set<Date>] = [:]
        for (provider, scan) in verifiedScanWindows
            where Self.supportsTokenHistory(provider)
            && !admittedProviders.contains(provider)
            && !missingProviders.contains(provider)
        {
            let coveredDays = Self.coveredDisplayDays(
                for: scan,
                dates: monthDates,
                now: now,
                displayCalendar: calendar)
            if !monthDates.allSatisfy(coveredDays.contains) {
                partialEmptyScanCoveredDays[provider] = coveredDays
            }
        }
        let providers = admittedProviders
            .union(missingProviders)
            .union(partialEmptyScanCoveredDays.keys)
            .sorted { $0.rawValue < $1.rawValue }
        guard !providers.isEmpty else { return nil }

        let context = SeriesContext(
            inputs: admittedInputs,
            providers: providers,
            missingProviders: missingProviders,
            verifiedScanWindows: verifiedScanWindows,
            emptyScanCoveredDays: partialEmptyScanCoveredDays,
            now: now,
            calendar: calendar,
            deviceCalendar: deviceCalendar)
        guard let week = Self.buildSeries(days: 7, context: context),
              let month = Self.buildSeries(days: 30, context: context)
        else { return nil }
        guard week.hasInputValue || month.hasInputValue else { return nil }

        self.calendar = calendar
        self.providers = providers
        self.week = week.series
        self.month = month.series
        self.setupReasons = setupReasons.filter { missingProviders.contains($0.key) }
    }

    private struct SeriesContext {
        let inputs: [SpendDashboardModel.ProviderInput]
        let providers: [ProviderInstanceID]
        let missingProviders: Set<ProviderInstanceID>
        let verifiedScanWindows: [ProviderInstanceID: OpenCodeGoUsageSnapshot.LocalDailyScan]
        let emptyScanCoveredDays: [ProviderInstanceID: Set<Date>]
        let now: Date
        let calendar: Calendar
        let deviceCalendar: Calendar
    }

    private static func buildSeries(
        days: Int,
        context: SeriesContext) -> (series: Series, hasInputValue: Bool)?
    {
        let bounds = CostReportingPeriod.rolling(days: days).bounds(now: context.now, calendar: context.calendar)
        let dates = (0..<days).compactMap {
            context.calendar.date(byAdding: .day, value: $0 - (days - 1), to: bounds.upperBound)
                .map(context.calendar.startOfDay(for:))
        }
        guard !dates.isEmpty else { return nil }
        let sources = context.inputs.map { input in
            Source(
                input: input,
                bounds: bounds,
                dates: dates,
                verifiedScanWindow: input.sourceKind == .native ? context.verifiedScanWindows[input.provider] : nil,
                now: context.now,
                displayCalendar: context.calendar,
                deviceCalendar: context.deviceCalendar)
        }
        let grouped = Dictionary(grouping: sources, by: \.provider)
        var hasInputValue = false
        let buckets = dates.map { date in
            let counts = context.providers.map { provider in
                let sourceValues = (grouped[provider] ?? []).map { $0.count(on: date) }
                if sourceValues.contains(where: { $0.value != nil }) {
                    hasInputValue = true
                }
                var values = sourceValues
                if context.missingProviders.contains(provider) { values.append(.missing) }
                if let coveredDays = context.emptyScanCoveredDays[provider] {
                    values.append(coveredDays.contains(date) ? Count(value: 0) : .missing)
                }
                return Count.sum(values)
            }
            return Bucket(date: date, counts: counts, total: Count.sum(counts))
        }
        return (Series(buckets), hasInputValue)
    }

    private static func coveredDisplayDays(
        for scan: OpenCodeGoUsageSnapshot.LocalDailyScan,
        dates: [Date],
        now: Date,
        displayCalendar: Calendar) -> Set<Date>
    {
        guard let scanTimeZone = TimeZone(identifier: scan.timeZoneIdentifier) else { return [] }
        let scanCalendar = SpendDashboardModel.gregorianCalendar(timeZone: scanTimeZone)
        guard let start = Self.parseDay(scan.startDay, calendar: scanCalendar),
              let end = Self.parseDay(scan.endDay, calendar: scanCalendar),
              start <= end,
              let scanStart = scanCalendar.dateInterval(of: .day, for: start)?.start,
              let endInterval = scanCalendar.dateInterval(of: .day, for: end)
        else { return [] }
        let scanEnd = min(scan.scannedAt, endInterval.end)
        guard scanStart <= scanEnd else { return [] }
        var covered = Set<Date>()
        for day in dates {
            guard let interval = displayCalendar.dateInterval(of: .day, for: day) else { continue }
            let requiredEnd = interval.end <= now ? interval.end : interval.start
            if scanStart <= interval.start, scanEnd >= requiredEnd {
                covered.insert(interval.start)
            }
        }
        return covered
    }

    private static func parseDay(_ rawValue: String, calendar: Calendar) -> Date? {
        let bytes = Array(rawValue.utf8)
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        guard bytes.count == 10,
              bytes[4] == 45,
              bytes[7] == 45,
              digitIndices.allSatisfy({ (48...57).contains(bytes[$0]) })
        else { return nil }
        let parts = rawValue.split(separator: "-")
        guard let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(
                  year: year,
                  month: month,
                  day: day)
        else { return nil }
        return calendar.startOfDay(for: date)
    }

    private struct Source {
        let provider: ProviderInstanceID
        let summary: SpendDashboardModel.InputSummary
        let entriesByDay: [Date: [SpendDashboardModel.WindowEntry]]
        let coveredDays: Set<Date>?
        let verifiedScanCoveredDays: Set<Date>?
        let hasVerifiedEmptyDayCoverage: Bool
        let completedUTCDayCutoff: Date?
        let pendingUTCDay: Date?

        init(
            input: SpendDashboardModel.ProviderInput,
            bounds: ClosedRange<Date>,
            dates: [Date],
            verifiedScanWindow: OpenCodeGoUsageSnapshot.LocalDailyScan?,
            now: Date,
            displayCalendar: Calendar,
            deviceCalendar: Calendar)
        {
            self.provider = input.provider
            self.verifiedScanCoveredDays = verifiedScanWindow.map {
                OverviewTokenTrend.coveredDisplayDays(
                    for: $0,
                    dates: dates,
                    now: now,
                    displayCalendar: displayCalendar)
            }
            // Provider-specific by design: OpenCode Go's native SQLite scan can cover fewer days
            // than the snapshot's requested historyDays unless a verified scan window proves coverage.
            self.hasVerifiedEmptyDayCoverage = verifiedScanWindow != nil
                || !(input.provider == .opencodego && input.sourceKind == .native)

            let primaryCalendar = verifiedScanWindow
                .flatMap { TimeZone(identifier: $0.timeZoneIdentifier) }
                .map { SpendDashboardModel.gregorianCalendar(timeZone: $0) }
                ?? Self.sourceCalendar(for: input, displayCalendar: displayCalendar)
            var resolved = Self.buildProjection(
                input: input,
                bounds: bounds,
                sourceCalendar: primaryCalendar,
                displayCalendar: displayCalendar)
            // Provider-specific by design: on main, native-only OpenCode Go snapshots without a
            // verified scan window use the device calendar without stamping bucketCalendar; fall
            // back only if reporting-calendar reconciliation rejected the snapshot.
            if !resolved.summary.hasValidTokenHistory,
               verifiedScanWindow == nil,
               input.provider == .opencodego,
               input.sourceKind == .native,
               input.snapshot.bucketCalendar == nil,
               deviceCalendar.timeZone != primaryCalendar.timeZone
            {
                let deviceNormalized = SpendDashboardModel.gregorianCalendar(timeZone: deviceCalendar.timeZone)
                let fallback = Self.buildProjection(
                    input: input,
                    bounds: bounds,
                    sourceCalendar: deviceNormalized,
                    displayCalendar: displayCalendar)
                if fallback.summary.hasValidTokenHistory {
                    resolved = fallback
                }
            }
            self.summary = resolved.summary
            self.entriesByDay = resolved.entriesByDay
            self.coveredDays = resolved.coveredDays
            let completedUTC = Self.completedUTCDayInfo(
                summary: resolved.summary,
                coveredDays: resolved.coveredDays,
                now: now,
                sourceCalendar: resolved.sourceCalendar,
                displayCalendar: displayCalendar)
            self.completedUTCDayCutoff = completedUTC?.cutoff
            self.pendingUTCDay = completedUTC?.pendingDay
        }

        private struct Projection {
            let sourceCalendar: Calendar
            let summary: SpendDashboardModel.InputSummary
            let entriesByDay: [Date: [SpendDashboardModel.WindowEntry]]
            let coveredDays: Set<Date>?
        }

        private static func buildProjection(
            input: SpendDashboardModel.ProviderInput,
            bounds: ClosedRange<Date>,
            sourceCalendar: Calendar,
            displayCalendar: Calendar) -> Projection
        {
            if sourceCalendar.timeZone == displayCalendar.timeZone {
                let summary = SpendDashboardModel.inputSummary(
                    input: input,
                    costMultiplier: 1,
                    bounds: bounds,
                    calendar: displayCalendar)
                return Projection(
                    sourceCalendar: sourceCalendar,
                    summary: summary,
                    entriesByDay: Dictionary(grouping: summary.entries, by: \.day),
                    coveredDays: nil)
            }

            // Reconcile against the producer's calendar and scan span first, scoping window-local
            // validation to source days that map into the visible display bounds while preserving
            // full-source aggregate reconciliation.
            let lowerAnchor = sourceCalendar.startOfDay(for: bounds.lowerBound)
            let upperAnchor = sourceCalendar.startOfDay(for: bounds.upperBound)
            let lower = sourceCalendar.date(byAdding: .day, value: -2, to: lowerAnchor) ?? lowerAnchor
            let upper = sourceCalendar.date(byAdding: .day, value: 2, to: upperAnchor) ?? upperAnchor
            var mappedStart: Date?
            var mappedEnd: Date?
            var candidate = lower
            while candidate <= upper {
                let key = Self.dayKey(candidate, calendar: sourceCalendar)
                if let displayDay = SpendDashboardModel.day(
                    key,
                    provider: input.provider,
                    displayCalendar: displayCalendar),
                    bounds.contains(displayDay)
                {
                    if mappedStart == nil { mappedStart = candidate }
                    mappedEnd = candidate
                }
                guard let next = sourceCalendar.date(byAdding: .day, value: 1, to: candidate) else { break }
                candidate = sourceCalendar.startOfDay(for: next)
            }
            let sourceBounds = if let mappedStart, let mappedEnd {
                mappedStart...mappedEnd
            } else {
                lowerAnchor...max(lowerAnchor, upperAnchor)
            }
            let summary = SpendDashboardModel.inputSummary(
                input: input,
                costMultiplier: 1,
                bounds: sourceBounds,
                calendar: sourceCalendar)

            var grouped: [Date: [SpendDashboardModel.WindowEntry]] = [:]
            for windowEntry in summary.entries {
                guard let displayDay = SpendDashboardModel.day(
                    windowEntry.entry.date,
                    provider: input.provider,
                    displayCalendar: displayCalendar),
                    bounds.contains(displayDay)
                else { continue }
                grouped[displayDay, default: []].append(
                    SpendDashboardModel.WindowEntry(day: displayDay, entry: windowEntry.entry))
            }

            var mappedCoverage = Set<Date>()
            if let covered = summary.coveredInterval {
                var day = covered.lowerBound
                while day <= covered.upperBound {
                    let key = Self.dayKey(day, calendar: sourceCalendar)
                    if let displayDay = SpendDashboardModel.day(
                        key,
                        provider: input.provider,
                        displayCalendar: displayCalendar),
                        bounds.contains(displayDay)
                    {
                        mappedCoverage.insert(displayDay)
                    }
                    guard let next = sourceCalendar.date(byAdding: .day, value: 1, to: day) else { break }
                    day = sourceCalendar.startOfDay(for: next)
                }
            }
            return Projection(
                sourceCalendar: sourceCalendar,
                summary: summary,
                entriesByDay: grouped,
                coveredDays: mappedCoverage)
        }

        private func isCovered(_ day: Date) -> Bool {
            if let coveredDays = self.coveredDays {
                return coveredDays.contains(day)
            }
            return self.summary.coveredInterval?.contains(day) == true
        }

        func count(on day: Date) -> Count {
            guard self.summary.hasValidTokenHistory else { return .missing }
            let hasPendingUTCDay = self.pendingUTCDay == day
            let isVerifiedDay = self.verifiedScanCoveredDays.map { $0.contains(day) } ?? true
            guard self.isCovered(day) else {
                if hasPendingUTCDay || (self.completedUTCDayCutoff.map { day > $0 } ?? false) {
                    return .completedUTCDayPending
                }
                return .missing
            }
            let dayEntries = self.entriesByDay[day] ?? []
            if dayEntries.isEmpty {
                guard self.hasVerifiedEmptyDayCoverage, isVerifiedDay else { return .missing }
                if SpendDashboardModel.hasSettledCodexForkGap(self.summary.input) {
                    return Count(value: 0, isPartial: true)
                }
                let knownZero = !self.summary.historyScanIsPartial && self.summary.hasCompleteTokenHistory
                if hasPendingUTCDay {
                    return knownZero
                        ? Count(value: 0, isPartial: true, isCompletedUTCDayOnly: true)
                        : .completedUTCDayPending
                }
                return knownZero ? Count(value: 0) : .missing
            }
            let metered = dayEntries.filter {
                !$0.entry.hasOnlyIncompleteRequests
                    && !SpendDashboardModel.isUnmeteredCodexForkDay($0.entry, input: self.summary.input)
            }
            let tokens: Int? = metered.isEmpty
                ? nil
                : SpendDashboardModel.completeIntSum(
                    metered.map { SpendDashboardModel.nonnegative($0.entry.totalTokens) })
            let hasIncomplete = metered.count != dayEntries.count
                || metered.contains { $0.entry.incompleteRequestCount > 0 }
            let isPartial = self.summary.historyScanIsPartial
                || hasIncomplete
                || tokens == nil
                || hasPendingUTCDay
                || !isVerifiedDay
            let isCompletedUTCDayOnly = hasPendingUTCDay
                && !self.summary.historyScanIsPartial
                && !hasIncomplete
                && tokens != nil
                && isVerifiedDay
            return Count(value: tokens, isPartial: isPartial, isCompletedUTCDayOnly: isCompletedUTCDayOnly)
        }

        private static func completedUTCDayInfo(
            summary: SpendDashboardModel.InputSummary,
            coveredDays: Set<Date>?,
            now: Date,
            sourceCalendar: Calendar,
            displayCalendar: Calendar) -> (cutoff: Date, pendingDay: Date?)?
        {
            // Provider-specific by design: OpenRouter Activity reports completed UTC days only,
            // so any displayed bucket touching the pending UTC day cannot be filled by a refresh.
            guard summary.input.provider == .openrouter,
                  summary.hasValidTokenHistory,
                  let coveredUpper = summary.coveredInterval?.upperBound
            else { return nil }
            let todayUTC = sourceCalendar.startOfDay(for: now)
            guard let yesterdayUTC = sourceCalendar.date(byAdding: .day, value: -1, to: todayUTC),
                  sourceCalendar.isDate(coveredUpper, inSameDayAs: yesterdayUTC)
            else { return nil }
            let cutoff = coveredDays?.max() ?? coveredUpper
            let pendingDay = SpendDashboardModel.day(
                Self.dayKey(todayUTC, calendar: sourceCalendar),
                provider: .openrouter,
                displayCalendar: displayCalendar)
            return (cutoff: cutoff, pendingDay: pendingDay)
        }

        private static func sourceCalendar(
            for input: SpendDashboardModel.ProviderInput,
            displayCalendar: Calendar) -> Calendar
        {
            let calendar = input.snapshot.bucketCalendar
                ?? input.provider.firstPartyProvider.flatMap {
                    ProviderDescriptorRegistry.descriptor(for: $0).tokenCost.chartCalendar
                }
                ?? displayCalendar
            return SpendDashboardModel.gregorianCalendar(timeZone: calendar.timeZone)
        }

        private static func dayKey(_ date: Date, calendar: Calendar) -> String {
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            return String(
                format: "%04d-%02d-%02d",
                components.year ?? 0,
                components.month ?? 0,
                components.day ?? 0)
        }
    }

    private static func admitsInput(_ input: SpendDashboardModel.ProviderInput) -> Bool {
        if self.supportsTokenHistory(input.provider) { return true }
        guard input.sourceKind == .openCodex else { return false }
        return input.snapshot.last30DaysTokens != nil ||
            input.snapshot.daily.contains { $0.totalTokens != nil }
    }

    private static func supportsTokenHistory(_ id: ProviderInstanceID) -> Bool {
        guard let provider = id.firstPartyProvider else { return true }
        // Provider-specific by design: these billing feeds only publish daily spend.
        guard provider != .xai, provider != .bedrock else { return false }
        return ProviderDescriptorRegistry.descriptor(for: provider).tokenCost.supportsTokenCost
    }
}
