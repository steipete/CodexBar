import CodexBarCore
import Foundation

/// Group copies share a memo; its inputs are immutable and cache state does not affect equality.
private final class SpendHourlyDaysMemo: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var cached: [Date]?

    static func == (_: SpendHourlyDaysMemo, _: SpendHourlyDaysMemo) -> Bool { true }

    func value(build: () -> [Date]) -> [Date] {
        self.lock.withLock {
            if let cached = self.cached { return cached }
            let dates = build()
            self.cached = dates
            return dates
        }
    }
}

// swiftlint:disable:next type_body_length
struct SpendDashboardModel: Equatable, Sendable {
    enum SourceKind: String, Sendable, Equatable {
        case native
        case openCodex
        case localHistory
    }

    static let openCodexSourceID = "opencodex"
    struct SourceFilterItem: Identifiable, Equatable, Sendable {
        let id: String
        let displayName: String
    }

    struct ProviderRow: Identifiable, Equatable, Sendable {
        let id: String
        let rank: Int
        let provider: ProviderInstanceID
        let displayName: String
        let totalTokens: Int?
        let totalCost: Double?
        let coveredDayCount: Int
        private(set) var sourceKind: SourceKind = .native
        private(set) var incompleteRequestCount = 0
        /// The spend shown is a floor: some requests could not be priced, or the scan that produced
        /// the rows stopped short. Surfaces must mark it rather than render it as an exact total.
        private(set) var costIsLowerBound = false
        /// The token total is a floor for the same reason.
        private(set) var tokensAreLowerBound = false
    }

    struct ModelRow: Identifiable, Equatable, Sendable {
        var rank: Int
        let provider: ProviderInstanceID
        let providerName: String
        let modelName: String
        let totalTokens: Int?
        let totalCost: Double?
        private(set) var tokenMix = CostUsageTokenMix()
        private(set) var incompleteRequestCount = 0

        var id: String {
            "\(self.provider.rawValue):\(self.modelName)"
        }
    }

    /// A project roll-up scoped to the requested window. Projects are keyed per source so
    /// the same repository used under two Codex accounts stays attributed to each subscription.
    struct ProjectRow: Identifiable, Equatable, Sendable {
        var rank: Int
        let provider: ProviderInstanceID
        let providerName: String
        let sourceID: String
        let projectName: String
        let path: String?
        let totalTokens: Int?
        let totalCost: Double?
        var isProjectless: Bool = false
        var isLowerBound: Bool = false

        var id: String {
            "\(self.sourceID):\(self.path.map { "path:\($0)" } ?? "name:\(self.projectName)")"
        }
    }

    struct DailyPoint: Identifiable, Equatable, Sendable {
        let sourceID: String
        let provider: ProviderInstanceID
        let providerName: String
        let day: Date
        let cost: Double
        let stackStart: Double
        let stackEnd: Double

        var id: String {
            "\(self.sourceID):\(Int(self.day.timeIntervalSince1970))"
        }
    }

    struct DailyProviderRow: Identifiable, Equatable, Sendable {
        var incompleteRequestCount: Int = 0
        var costIsLowerBound = false
        var countsAreLowerBound = false
        let sourceID: String
        let provider: ProviderInstanceID
        let displayName: String
        let totalTokens: Int?
        let requestCount: Int?
        let totalCost: Double?

        var id: String {
            self.sourceID
        }

        var isKnownIdle: Bool {
            !self.countsAreLowerBound && self.incompleteRequestCount == 0
                && self.totalCost == 0 && self.totalTokens == 0 && self.requestCount == 0
        }
    }

    struct DailySummary: Identifiable, Equatable, Sendable {
        let day: Date
        let providers: [DailyProviderRow]
        let totalTokens: Int?
        let requestCount: Int?
        let totalCost: Double?

        var incompleteRequestCount: Int {
            CostUsageIncompleteRequests.sum(self.providers.map(\.incompleteRequestCount))
        }

        var hasPartialCost: Bool {
            if self.incompleteRequestCount > 0 { return true }
            if self.providers.contains(where: \.costIsLowerBound) { return true }
            return self.providers.contains { $0.totalCost != nil } && self.providers.contains { $0.totalCost == nil }
        }

        var hasPartialCounts: Bool {
            self.incompleteRequestCount > 0 || self.providers.contains(where: \.countsAreLowerBound)
        }

        /// True when some sources reported a request count and at least one could not.
        /// Missing request counts stay on this flag so token totals are not marked as floors.
        var requestsAreLowerBound: Bool {
            self.providers.contains { $0.requestCount != nil } && self.providers.contains { $0.requestCount == nil }
        }

        var id: Date {
            self.day
        }
    }

    struct TokenActivityPoint: Identifiable, Equatable, Sendable {
        let day: Date
        /// `nil` means at least one included source cannot establish coverage for this day.
        /// This must stay distinct from a proven zero so the heatmap does not fabricate inactivity.
        let totalTokens: Int?
        /// `false` means at least one source never scanned this day, so the gap is a window edge
        /// rather than missing data. A `nil` total with `true` means every source scanned the day
        /// and still cannot report it, which is a real gap the heatmap must keep visible.
        private(set) var isScanned = true
        /// `true` when measured supplemental activity fell outside a source's scanned coverage
        /// window, so the day shows a measured lower bound without counting as fully covered.
        private(set) var isLowerBound = false

        var id: Date {
            self.day
        }
    }

    struct CurrencyGroup: Identifiable, Equatable, Sendable {
        let currencyCode: String
        let providers: [ProviderRow]
        let models: [ModelRow]
        private(set) var projects: [ProjectRow] = []
        let dailyPoints: [DailyPoint]
        private(set) var dailySummaries: [DailySummary] = []
        let totalTokens: Int?
        let totalCost: Double?
        let coveredDayCount: Int
        let chartDomain: ClosedRange<Date>
        let modelHistoryCompleteness: ModelHistoryCompleteness
        private(set) var modelTokenAttributionCompleteness: ModelHistoryCompleteness = .incomplete
        private(set) var incompleteModelProviders: Set<ProviderInstanceID> = []
        private(set) var tokenMix = CostUsageTokenMix()
        private(set) var coverageAccumulator = CostUsageCoverageAccumulator()
        private(set) var provenance: CostProvenance = .unknown
        private(set) var meteredCost: Double?
        private(set) var sessions: [SessionRow] = []
        private(set) var selectedDay: Date?
        private(set) var hourlyPoints: [HourlyPoint] = []
        private(set) var timeZone: TimeZone = .current
        private let hourlyDaysMemo = SpendHourlyDaysMemo()
        var cacheSavings: CostUsageCacheSavings?
        var retainedDetailUpdatedAt: Date?
        var detailsExcludedFromTotals = false

        var coverage: CostUsageCoverageCounts {
            self.coverageAccumulator.counts
        }

        var hourlyDays: [Date] {
            self.hourlyDaysMemo.value {
                let calendar = self.calendar
                return Set(self.hourlyPoints.lazy.filter {
                    $0.hour >= self.chartDomain.lowerBound && $0.hour < self.chartDomain.upperBound
                }.map { calendar.startOfDay(for: $0.hour) }).sorted()
            }
        }

        var calendar: Calendar {
            SpendDashboardModel.gregorianCalendar(timeZone: self.timeZone)
        }

        var id: String {
            self.currencyCode
        }
    }

    struct SessionRow: Identifiable, Equatable, Sendable {
        let id: String
        var rank: Int
        let sourceID: String
        let provider: ProviderInstanceID
        let turnPerformance: CostUsageTurnPerformanceSummary?
        let usage: CostUsageSessionBreakdown
        let sourceName: String
        let costMultiplier: Double
        let reportingRange: Range<Date>
        let reportingPeriod: CostReportingPeriod?

        var modelName: String? {
            self.usage.modelBreakdowns.max { ($0.totalTokens ?? 0) < ($1.totalTokens ?? 0) }?.modelName
        }

        var sessionID: String {
            self.usage.sessionID
        }

        var title: String? {
            self.usage.title
        }

        var projectName: String? {
            self.usage.projectName
        }

        var projectPath: String? {
            self.usage.projectPath
        }

        var lastActivity: Date {
            self.usage.lastActivity
        }

        var totalTokens: Int? {
            self.usage.totalTokens
        }

        var totalCost: Double? {
            self.usage.costUSD.map { $0 * self.costMultiplier }
        }
    }

    struct HourlyPoint: Identifiable, Equatable, Sendable {
        let sourceID: String
        let provider: ProviderInstanceID
        let providerName: String
        let hour: Date
        let cost: Double
        let stackStart: Double
        let stackEnd: Double

        var id: String {
            "\(self.sourceID):\(Int(self.hour.timeIntervalSince1970))"
        }
    }

    let requestedDays: Int
    let groups: [CurrencyGroup]
    private(set) var availableSources: [SourceFilterItem] = []
    private(set) var tokenActivity: [TokenActivityPoint] = []
    private(set) var selectedDay: Date?

    static let tokenActivityDayCount = 365

    static func build(
        inputs: [ProviderInput],
        requestedDays: Int = 30,
        reportingPeriod: CostReportingPeriod? = nil,
        now: Date,
        calendar: Calendar = .current,
        preferredCurrencyCode: String = "auto",
        hiddenSourceIDs: Set<String> = [],
        hideNativeCodexWhenOpenCodexPresent: Bool = false,
        selectedDay: Date? = nil) -> Self
    {
        var seenPlugins: Set<ProviderInstanceID> = []
        let inputs = inputs.filter { $0.provider.firstPartyProvider != nil || seenPlugins.insert($0.provider).inserted }
        let calculationCalendar = Self.gregorianCalendar(timeZone: calendar.timeZone)
        let availableSources = inputs
            .map { SourceFilterItem(id: $0.id, displayName: $0.displayName) }
            .sorted { $0.id < $1.id }
        let detailInputs = inputs.filter { !hiddenSourceIDs.contains($0.id) }
        var aggregateInputs = detailInputs
        // Provider-specific by design: only a canonical OpenCodex row may replace native Codex in totals.
        if hideNativeCodexWhenOpenCodexPresent, detailInputs.contains(where: {
            $0.id == Self.openCodexSourceID && $0.provider == .codex && $0.sourceKind == .openCodex
        }) {
            aggregateInputs.removeAll { $0.sourceKind == .native && $0.provider == .codex }
        }
        let aggregateIDs = Set(aggregateInputs.map(\.id))
        var conversionCache: [String: Double?] = [:]
        let classifiedInputs = detailInputs.compactMap { input -> ClassifiedInput? in
            guard let sourceCurrencyCode = Self.currencyCode(input.snapshot.currencyCode) else { return nil }
            let targetCurrencyCode = UsageFormatter.effectiveCurrencyCode(
                preferred: preferredCurrencyCode,
                providerCurrency: sourceCurrencyCode)
            let cacheKey = "\(sourceCurrencyCode)->\(targetCurrencyCode)"
            let conversion: Double?
            if let cached = conversionCache[cacheKey] {
                conversion = cached
            } else {
                conversion = CurrencyExchange.shared.convert(
                    amount: 1,
                    from: sourceCurrencyCode,
                    to: targetCurrencyCode)
                conversionCache[cacheKey] = conversion
            }
            return ClassifiedInput(
                currencyCode: conversion == nil ? sourceCurrencyCode : targetCurrencyCode,
                input: input,
                costMultiplier: conversion ?? 1)
        }
        let period = reportingPeriod
            ?? (requestedDays >= SpendDashboardSource.scanDays ? .allTime : .rolling(days: max(1, requestedDays)))
        func earliestDay(_ sources: [ProviderInput], details: Bool) -> Date {
            guard period == .allTime else { return now }
            return sources.compactMap { input in
                let snapshot = details ? input.retainedDetailSnapshot ?? input.snapshot : input.snapshot
                return snapshot.daily.lazy.compactMap {
                    Self.day($0.date, provider: input.provider, displayCalendar: calculationCalendar)
                }.min()
            }.min() ?? now
        }
        let earliest = earliestDay(aggregateInputs, details: false)
        let bounds = period.bounds(now: now, calendar: calculationCalendar, earliest: earliest)
        let detailBounds = period.bounds(
            now: now, calendar: calculationCalendar, earliest: earliestDay(detailInputs, details: true))
        let days = period.days(now: now, calendar: calculationCalendar, earliest: earliest)
        let selectedDay = selectedDay.map { calculationCalendar.startOfDay(for: $0) }
        let groups = Dictionary(grouping: classifiedInputs, by: { $0.currencyCode })
            .map { currencyCode, inputs in
                Self.buildCurrencyGroup(
                    currencyCode: currencyCode,
                    inputs: inputs,
                    aggregateIDs: aggregateIDs,
                    detailBounds: detailBounds,
                    days: days,
                    calendar: calculationCalendar,
                    bounds: bounds,
                    selectedDay: selectedDay)
            }
            .sorted { $0.currencyCode < $1.currencyCode }
        return Self(
            requestedDays: days,
            groups: groups,
            availableSources: availableSources,
            tokenActivity: Self.tokenActivity(
                inputs: aggregateInputs,
                now: now,
                calendar: calculationCalendar),
            selectedDay: selectedDay)
    }

    private struct ClassifiedInput {
        let currencyCode: String
        let input: ProviderInput
        let costMultiplier: Double
    }

    struct InputSummary {
        var incompleteRequestCount: Int {
            CostUsageIncompleteRequests.sum(self.entries.map(\.entry.incompleteRequestCount))
        }

        /// Requests whose model is absent from the pricing catalog. Their tokens are counted while
        /// their spend is not, so any total over these entries understates the real estimate.
        var hasUnpricedRequests: Bool {
            self.entries.contains { ($0.entry.unpricedRequestCount ?? 0) > 0 }
        }

        var historyScanIsPartial: Bool {
            self.input.snapshot.historyScanIsPartial
        }

        var hasScopedSupplementalEntriesOutsideCoverage: Bool {
            guard self.input.snapshot.hasSupplementalActivityOutsideCoverage else { return false }
            return self.entries.contains { self.coveredInterval?.contains($0.day) != true }
        }

        let input: ProviderInput
        let costMultiplier: Double
        var entries: [WindowEntry]
        let totalTokens: Int?
        let totalCost: Double?
        let coveredInterval: ClosedRange<Date>?
        let coveredDayCount: Int
        let hasSupplementalEntriesOutsideCoverage: Bool
        let hasCompleteTokenHistory: Bool
        let hasCompleteCoveredTokenHistory: Bool
        let hasConsistentMeasuredTokens: Bool
        let hasCompleteRequestHistory: Bool
        let hasInvalidCostHistory: Bool
    }

    struct WindowEntry {
        let day: Date
        let entry: CostUsageDailyReport.Entry
    }

    /// Missing values and overflow invalidate only their own metric, even if later rows are priced.
    struct BreakdownTotals {
        private(set) var tokens: Int?
        private(set) var cost: Double?
        private var hasUsage = false

        mutating func add(tokens: Int?, cost: Double?, multiplier: Double) {
            if !self.hasUsage {
                self.tokens = 0
                self.cost = 0
                self.hasUsage = true
            }
            self.tokens = SpendDashboardModel.addCount(tokens, to: self.tokens)
            self.cost = SpendDashboardModel.addCost(cost, multiplier: multiplier, to: self.cost)
        }
    }

    private static func addCount(_ value: Int?, to current: Int?) -> Int? {
        guard let current, let value = nonnegative(value) else { return nil }
        let sum = current.addingReportingOverflow(value)
        return sum.overflow ? nil : sum.partialValue
    }

    private static func addCost(_ cost: Double?, multiplier: Double, to current: Double?) -> Double? {
        guard let current, let cost = validCost(cost) else { return nil }
        let sum = current + cost * multiplier
        return sum.isFinite ? sum : nil
    }

    private struct TokenActivityInputSummary {
        let coveredInterval: ClosedRange<Date>
        let supplementalDays: Set<Date>
        let totalsByDay: [Date: Int]
        let invalidDays: Set<Date>
        let hasCompleteHistory: Bool
        let hasCompleteCoveredHistory: Bool
        let isGloballyInvalid: Bool

        func tokens(on day: Date) -> Int? {
            guard !self.isGloballyInvalid,
                  !self.invalidDays.contains(day)
            else { return nil }
            if let tokens = self.totalsByDay[day] {
                return tokens
            }
            if self.coveredInterval.contains(day) {
                return self.hasCompleteCoveredHistory ? 0 : nil
            }
            return self.hasCompleteHistory ? 0 : nil
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func buildCurrencyGroup(
        currencyCode: String,
        inputs: [ClassifiedInput],
        aggregateIDs: Set<String>,
        detailBounds: ClosedRange<Date>,
        days: Int,
        calendar: Calendar,
        bounds: ClosedRange<Date>,
        selectedDay: Date?) -> CurrencyGroup
    {
        let summaries = inputs.filter { aggregateIDs.contains($0.input.id) }.map { classified in
            Self.inputSummary(
                input: classified.input,
                costMultiplier: classified.costMultiplier,
                bounds: bounds,
                calendar: calendar)
        }
        let requestedDayCount = Self.dayCount(in: bounds, calendar: calendar)
        let providers = Self.providerRows(summaries, requestedDayCount: requestedDayCount)
        let coverageInterval = Self.commonCoverageInterval(summaries: summaries)
        let scopedSummaries = Self.summaries(summaries, matching: selectedDay)
        var modelSummaries: [InputSummary] = []
        var incompleteModelProviders = Set<ProviderInstanceID>()
        for summary in scopedSummaries {
            let summaryModelHistory = Self.modelSummary(summaries: [summary])
            let hasIncompleteRequests = summary.incompleteRequestCount > 0
            let retainsModelHistory = if summary.totalCost != nil {
                summaryModelHistory.completeness == .complete || hasIncompleteRequests ||
                    Self.canRetainPartialCodexModelHistory(summary) ||
                    Self.canRetainPartialEstimatedModelHistory(summary)
            } else {
                Self.canRetainUnpricedModelHistory(summary) ||
                    (hasIncompleteRequests && summary.entries.allSatisfy(\.entry.hasOnlyIncompleteRequests))
            }
            if retainsModelHistory {
                modelSummaries.append(summary)
            }
            if summaryModelHistory.completeness == .incomplete || !retainsModelHistory ||
                hasIncompleteRequests || summary.historyScanIsPartial ||
                summary.hasScopedSupplementalEntriesOutsideCoverage ||
                Self.hasUncoveredNarrowScan(summary, requestedDayCount: requestedDayCount, selectedDay: selectedDay)
            {
                incompleteModelProviders.insert(summary.input.provider)
            }
        }
        // Aggregate retained named models; source completeness still controls the warnings.
        let modelSummary = Self.modelSummary(summaries: modelSummaries)
        let hasUncoveredNarrowScan = scopedSummaries.contains {
            Self.hasUncoveredNarrowScan($0, requestedDayCount: requestedDayCount, selectedDay: selectedDay)
        }
        let modelHistoryIsPartial = hasUncoveredNarrowScan || scopedSummaries.contains {
            $0.hasUnpricedRequests || $0.historyScanIsPartial || $0.hasScopedSupplementalEntriesOutsideCoverage
        }
        let modelHistoryCompleteness: ModelHistoryCompleteness = !modelHistoryIsPartial &&
            modelSummaries.count == scopedSummaries.count && modelSummary.completeness == .complete
            ? .complete : .incomplete
        let tokenCompleteness: ModelHistoryCompleteness = hasUncoveredNarrowScan
            ? .incomplete
            : modelSummary.tokenCompleteness(retained: modelSummaries.count, scoped: scopedSummaries)
        let points = Self.chartPoints(summaries, bounds: bounds, selectedDay: selectedDay, calendar: calendar)
        var cacheSavings = CostUsageCacheSavings()
        var sawCacheSavings = false
        var tokenMix = CostUsageTokenMix()
        var coverage = CostUsageCoverageAccumulator()
        var metered: Double?
        var sawVendorMeteredProvenance = false
        var sawEstimate = false
        for summary in scopedSummaries {
            for windowEntry in summary.entries {
                if var savings = windowEntry.entry.cacheSavings {
                    savings.savedUSD *= summary.costMultiplier
                    savings.pricedCostUSD *= summary.costMultiplier
                    cacheSavings.merge(savings)
                    sawCacheSavings = true
                } else if windowEntry.entry.coverageCounts != CostUsageCoverageCounts()
                    || windowEntry.entry.incompleteRequestCount > 0
                {
                    cacheSavings.isPartial = true
                }
                tokenMix.merge(.from(entry: windowEntry.entry))
                coverage.add(windowEntry.entry)
            }
            if selectedDay == nil,
               let meteredCost = summary.input.snapshot.meteredCostUSD,
               days >= summary.input.snapshot.historyDays
            {
                metered = (metered ?? 0) + meteredCost * summary.costMultiplier
            }
            if summary.totalCost != nil {
                let provenance = summary.input.snapshot.costProvenance
                if provenance == .vendorMetered || provenance == .mixed { sawVendorMeteredProvenance = true }
                // Legacy snapshots without explicit provenance count as estimates.
                if provenance != .vendorMetered { sawEstimate = true }
            }
        }
        let provenance: CostProvenance = switch (sawVendorMeteredProvenance, sawEstimate) {
        case (true, true): .mixed
        case (true, false): .vendorMetered
        case (false, true): .listPriceEstimate
        case (false, false): .unknown
        }
        let details = inputs.map { classified in
            var input = classified.input
            input.snapshot = input.retainedDetailSnapshot ?? input.snapshot
            return (input: input, costMultiplier: classified.costMultiplier)
        }
        cacheSavings.isPartial = cacheSavings.isPartial || scopedSummaries.contains {
            $0.historyScanIsPartial
                || !$0.input.snapshot.historyCoverageIsEstablished
                || $0.hasSupplementalEntriesOutsideCoverage
        }
        return CurrencyGroup(
            currencyCode: currencyCode,
            providers: providers,
            models: modelSummary.rows,
            projects: Self.projectRows(
                details: details,
                bounds: detailBounds,
                selectedDay: selectedDay,
                calendar: calendar),
            dailyPoints: points.daily,
            dailySummaries: Self.dailySummaries(summaries: summaries, coverage: coverageInterval, calendar: calendar),
            totalTokens: Self.safeIntSum(providers.compactMap(\.totalTokens)),
            totalCost: Self.safeCostSum(providers.compactMap(\.totalCost)),
            coveredDayCount: Self.dayCount(in: coverageInterval, calendar: calendar),
            chartDomain: Self.chartDomain(bounds: bounds, calendar: calendar),
            modelHistoryCompleteness: modelHistoryCompleteness,
            modelTokenAttributionCompleteness: tokenCompleteness,
            incompleteModelProviders: incompleteModelProviders,
            tokenMix: tokenMix,
            coverageAccumulator: coverage,
            provenance: provenance,
            meteredCost: metered,
            sessions: Self.sessionRows(
                details: details,
                bounds: detailBounds,
                calendar: calendar,
                selectedDay: selectedDay),
            selectedDay: selectedDay,
            hourlyPoints: points.hourly,
            timeZone: calendar.timeZone,
            cacheSavings: sawCacheSavings ? cacheSavings : nil,
            retainedDetailUpdatedAt: inputs.compactMap { $0.input.retainedDetailSnapshot?.updatedAt }.min(),
            detailsExcludedFromTotals: inputs.contains { !aggregateIDs.contains($0.input.id) })
    }

    private static func summaries(_ summaries: [InputSummary], matching selectedDay: Date?) -> [InputSummary] {
        guard let selectedDay else { return summaries }
        return summaries.map { summary in
            var scoped = summary
            scoped.entries = summary.entries.filter { $0.day == selectedDay }
            return scoped
        }
    }

    private static func inputSummary(
        input: ProviderInput,
        costMultiplier: Double,
        bounds: ClosedRange<Date>,
        calendar: Calendar) -> InputSummary
    {
        let snapshot = input.snapshot
        let source = Self.sourceCoverageInterval(input: input, displayCalendar: calendar)
        let coveredInterval = Self.coverageInterval(input: input, bounds: bounds, displayCalendar: calendar)
        let allowsSupplementalOutsideCoverage = snapshot.hasSupplementalActivityOutsideCoverage
        var entries: [WindowEntry] = []
        var hasSupplementalEntriesOutsideCoverage = false
        var hasInvalidCostHistory = false
        var hasInvalidTokenHistory = false
        // Reconcile all three source totals while parsing each day for the selected window.
        // Missing values and overflow invalidate only the affected metric.
        var tokens: Int? = snapshot.last30DaysTokens == nil ? nil : 0
        var knownTokens: Int? = 0
        var requests: Int? = snapshot.historyCoverageIsEstablished ? 0 : nil
        var cost: Double? = snapshot.last30DaysCostUSD == nil ? nil : 0
        for entry in snapshot.daily {
            let parsedDay = Self.day(entry.date, provider: input.provider, displayCalendar: calendar)
            if let day = parsedDay, source.contains(day) || allowsSupplementalOutsideCoverage {
                tokens = Self.addHistoryTokens(entry, input: input, to: tokens)
                if entry.totalTokens != nil {
                    knownTokens = Self.addCount(entry.totalTokens, to: knownTokens)
                }
                requests = Self.addCount(entry.requestCount, to: requests)
                if cost != nil, Self.validCost(entry.costUSD) != nil || !Self.isKnownUnpriced(entry, input: input) {
                    cost = Self.addCost(entry.costUSD, multiplier: 1, to: cost)
                }
            }
            if let day = parsedDay, !bounds.contains(day) { continue }
            let inCovered = parsedDay.map { coveredInterval?.contains($0) == true } ?? false
            let inSupplemental = parsedDay != nil && allowsSupplementalOutsideCoverage && !inCovered
            guard let day = parsedDay, inCovered || inSupplemental else {
                let invalidCost = !Self.hasProvenZeroCost(entry)
                let invalidTokens = !Self.hasProvenZeroTokens(entry)
                hasInvalidCostHistory = hasInvalidCostHistory || invalidCost
                hasInvalidTokenHistory = hasInvalidTokenHistory || invalidTokens
                if parsedDay == nil {
                    if invalidTokens {
                        tokens = nil
                        knownTokens = nil
                    }
                    if entry.requestCount != 0 { requests = nil }
                    if invalidCost { cost = nil }
                }
                continue
            }
            if inSupplemental {
                hasSupplementalEntriesOutsideCoverage = true
            }
            entries.append(WindowEntry(day: day, entry: entry))
        }
        let coveredDayCount = Self.dayCount(in: coveredInterval, calendar: calendar)
        let settledForkGap = Self.hasSettledCodexForkGap(input)
        let hasCompleteTokenHistory = tokens != nil && tokens == snapshot.last30DaysTokens
        let coveredEntriesAreTokenComplete = entries.allSatisfy { windowEntry in
            guard coveredInterval?.contains(windowEntry.day) == true else { return true }
            return windowEntry.entry.incompleteRequestCount == 0 &&
                Self.nonnegative(windowEntry.entry.totalTokens) != nil
        }
        let hasCompleteCoveredTokenHistory = hasCompleteTokenHistory || (
            allowsSupplementalOutsideCoverage
                && snapshot.historyCoverageIsEstablished
                && !snapshot.historyScanIsPartial
                && !hasInvalidTokenHistory
                && coveredEntriesAreTokenComplete)
        let hasConsistentMeasuredTokens = !hasInvalidTokenHistory
            && tokens == nil
            && knownTokens != nil
            && (snapshot.last30DaysTokens == nil
                || (allowsSupplementalOutsideCoverage && knownTokens == snapshot.last30DaysTokens))
        let tokenAggregateIsConsistent = snapshot.last30DaysTokens == nil || hasCompleteTokenHistory
        let totalTokens = hasInvalidTokenHistory || !tokenAggregateIsConsistent
            ? nil
            : entries.isEmpty
            ? (coveredDayCount > 0 && (hasCompleteCoveredTokenHistory || settledForkGap) ? 0 : nil)
            : Self.completeIntSum(entries.filter {
                !$0.entry.hasOnlyIncompleteRequests && !Self.isUnmeteredCodexForkDay($0.entry, input: input)
            }.map {
                Self.nonnegative($0.entry.totalTokens)
            })
        let hasConsistentCostHistory = if let cost, let aggregate = Self.validCost(snapshot.last30DaysCostUSD) {
            Self.costsMatch(aggregate, cost)
        } else {
            false
        }
        let invalidCostHistory = hasInvalidCostHistory ||
            (snapshot.last30DaysCostUSD != nil && !hasConsistentCostHistory)
        let totalCost: Double?
        if invalidCostHistory {
            totalCost = nil
        } else if entries.isEmpty {
            totalCost = coveredDayCount > 0 && (hasConsistentCostHistory || settledForkGap) ? 0 : nil
        } else {
            let costs = entries.map { Self.validCost($0.entry.costUSD).map { $0 * costMultiplier } }
            totalCost = hasConsistentCostHistory
                ? Self.safeCostSum(costs.compactMap(\.self))
                : Self.completeCostSum(costs)
        }
        return InputSummary(
            input: input,
            costMultiplier: costMultiplier,
            entries: entries,
            totalTokens: totalTokens,
            totalCost: totalCost,
            coveredInterval: coveredInterval,
            coveredDayCount: coveredDayCount,
            hasSupplementalEntriesOutsideCoverage: hasSupplementalEntriesOutsideCoverage,
            hasCompleteTokenHistory: hasCompleteTokenHistory,
            hasCompleteCoveredTokenHistory: hasCompleteCoveredTokenHistory,
            hasConsistentMeasuredTokens: hasConsistentMeasuredTokens,
            hasCompleteRequestHistory: requests != nil &&
                (snapshot.last30DaysRequests == nil || snapshot.last30DaysRequests == requests),
            hasInvalidCostHistory: invalidCostHistory)
    }

    /// Provider-specific by design: OpenCode Go quota refreshes can scan a shorter window of the
    /// local SQLite database than the dashboard's requested span, so wider period totals and model
    /// shares stay qualified while covered single-day views remain exact.
    private static func hasUncoveredNarrowScan(
        _ summary: InputSummary,
        requestedDayCount: Int,
        selectedDay: Date? = nil) -> Bool
    {
        guard summary.input.provider == .opencodego else { return false }
        if let selectedDay {
            return summary.coveredInterval?.contains(selectedDay) != true
        }
        return summary.coveredDayCount > 0 && summary.coveredDayCount < requestedDayCount
    }

    private static func providerRows(
        _ summaries: [InputSummary],
        requestedDayCount: Int) -> [ProviderRow]
    {
        summaries.sorted { ($0.totalCost ?? -.infinity) > ($1.totalCost ?? -.infinity) }
            .enumerated()
            .map { rank, summary in
                let hasUncoveredDays = Self.hasUncoveredNarrowScan(
                    summary,
                    requestedDayCount: requestedDayCount)
                return ProviderRow(
                    id: summary.input.id,
                    rank: rank + 1,
                    provider: summary.input.provider,
                    displayName: summary.input.displayName,
                    totalTokens: summary.totalTokens,
                    totalCost: summary.totalCost,
                    coveredDayCount: summary.coveredDayCount,
                    sourceKind: summary.input.sourceKind,
                    incompleteRequestCount: summary.incompleteRequestCount,
                    costIsLowerBound: summary.hasUnpricedRequests
                        || summary.historyScanIsPartial
                        || summary.hasSupplementalEntriesOutsideCoverage
                        || (hasUncoveredDays && summary.totalCost != nil),
                    tokensAreLowerBound: summary.historyScanIsPartial
                        || summary.hasSupplementalEntriesOutsideCoverage
                        || (hasUncoveredDays && summary.totalTokens != nil))
            }
    }

    /// Rolls per-project daily entries up to window-scoped rows, mirroring the proven-zero
    /// discipline of provider totals: only days inside the window and the source's established
    /// coverage interval count, and one unknown day makes that project's aggregate unknown.
    /// Projects with no attributable day in the window are dropped rather than shown as zero.
    private static func projectRows(
        details: [(input: ProviderInput, costMultiplier: Double)],
        bounds: ClosedRange<Date>,
        selectedDay: Date?,
        calendar: Calendar) -> [ProjectRow]
    {
        struct Key: Hashable {
            let sourceID: String
            let identity: String
        }

        struct Accumulator {
            var name: String
            let provider: ProviderInstanceID
            let providerName: String
            let path: String?
            var isProjectless: Bool
            var totals = BreakdownTotals()
            var isLowerBound: Bool
        }

        var aggregates: [Key: Accumulator] = [:]
        for (input, multiplier) in details where !input.snapshot.projects.isEmpty {
            let coverage = Self.coverageInterval(input: input, bounds: bounds, displayCalendar: calendar)
            for project in input.snapshot.projects {
                let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let key = Key(sourceID: input.id, identity: project.path.map { "path:\($0)" } ?? "name:\(name)")
                var aggregate = aggregates[key] ?? Accumulator(
                    name: name,
                    provider: input.provider,
                    providerName: input.modelProviderName,
                    path: project.path,
                    isProjectless: project.isProjectless,
                    isLowerBound: input.snapshot.historyScanIsPartial)
                // An identical ledger path is an independent chat only when every record agrees.
                if aggregate.isProjectless, !project.isProjectless {
                    aggregate.name = name
                }
                aggregate.isProjectless = aggregate.isProjectless && project.isProjectless
                for entry in project.daily where !Self.isUnmeteredCodexForkDay(entry, input: input) {
                    guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: calendar),
                          selectedDay == nil || selectedDay == day
                    else { continue }
                    let inCovered = coverage?.contains(day) == true
                    let inSupplemental = !inCovered
                        && input.snapshot.hasSupplementalActivityOutsideCoverage
                        && bounds.contains(day)
                    guard inCovered || inSupplemental else { continue }
                    if inSupplemental { aggregate.isLowerBound = true }
                    aggregate.totals.add(tokens: entry.totalTokens, cost: entry.costUSD, multiplier: multiplier)
                }
                aggregates[key] = aggregate
            }
        }

        var rows = aggregates.compactMap { key, value -> ProjectRow? in
            guard value.totals.tokens != nil || value.totals.cost != nil else { return nil }
            return ProjectRow(
                rank: 0,
                provider: value.provider,
                providerName: value.providerName,
                sourceID: key.sourceID,
                projectName: value.name,
                path: value.path,
                totalTokens: value.totals.tokens,
                totalCost: value.totals.cost,
                isProjectless: value.isProjectless,
                isLowerBound: value.isLowerBound)
        }
        rows.sort { lhs, rhs in
            if lhs.totalCost != rhs.totalCost {
                return (lhs.totalCost ?? -.infinity) > (rhs.totalCost ?? -.infinity)
            }
            if lhs.providerName != rhs.providerName { return lhs.providerName < rhs.providerName }
            if lhs.projectName != rhs.projectName { return lhs.projectName < rhs.projectName }
            return lhs.id < rhs.id
        }
        for index in rows.indices {
            rows[index].rank = index + 1
        }
        return rows
    }

    static func hasProvenZeroCost(_ entry: CostUsageDailyReport.Entry) -> Bool {
        entry.incompleteRequestCount == 0 && entry.costUSD == 0
            && (entry.modelBreakdowns?.allSatisfy(self.hasProvenZeroCost) ?? true)
    }

    static func hasProvenZeroCost(_ breakdown: CostUsageDailyReport.ModelBreakdown) -> Bool {
        (breakdown.incompleteRequestCount ?? 0) == 0 && breakdown.costUSD == 0 &&
            (breakdown.standardCostUSD ?? 0) == 0 && (breakdown.priorityCostUSD ?? 0) == 0
    }

    static func hasProvenZeroTokens(_ entry: CostUsageDailyReport.Entry) -> Bool {
        entry.incompleteRequestCount == 0 && entry.totalTokens == 0 &&
            (entry.inputTokens ?? 0) == 0 && (entry.cacheReadTokens ?? 0) == 0 &&
            (entry.cacheCreationTokens ?? 0) == 0 && (entry.outputTokens ?? 0) == 0 &&
            (entry.modelBreakdowns?.allSatisfy(self.hasProvenZeroTokens) ?? true)
    }

    static func hasProvenZeroTokens(_ breakdown: CostUsageDailyReport.ModelBreakdown) -> Bool {
        (breakdown.incompleteRequestCount ?? 0) == 0 && breakdown.totalTokens == 0 &&
            (breakdown.standardTokens ?? 0) == 0 && (breakdown.priorityTokens ?? 0) == 0
    }

    static func costsMatch(_ lhs: Double, _ rhs: Double) -> Bool {
        let scaledTolerance = max(abs(lhs), abs(rhs)) * 1e-12
        let tolerance = min(1e-6, max(1e-9, scaledTolerance))
        return abs(lhs - rhs) <= tolerance
    }

    private static func addHistoryTokens(
        _ entry: CostUsageDailyReport.Entry, input: ProviderInput, to total: Int?) -> Int?
    {
        guard total != nil else { return nil }
        if self.nonnegative(entry.totalTokens) == nil,
           entry.hasOnlyIncompleteRequests || isUnmeteredCodexForkDay(entry, input: input) { return total }
        return self.addCount(entry.totalTokens, to: total)
    }

    /// Explicit pricing gaps can coexist with an authoritative subtotal.
    private static func isKnownUnpriced(_ entry: CostUsageDailyReport.Entry, input: ProviderInput) -> Bool {
        guard input.snapshot.historyCoverageIsEstablished || input.snapshot.historyScanIsPartial else { return false }
        return entry.hasOnlyIncompleteRequests || isUnmeteredCodexForkDay(entry, input: input) ||
            hasExplicitlyUnpriceableLedgerCost(input.provider, entry) ||
            (input.snapshot.costProvenance == .listPriceEstimate && (entry.unpricedRequestCount ?? 0) > 0)
    }

    private static func dailySummaries(
        summaries: [InputSummary],
        coverage: ClosedRange<Date>?,
        calendar: Calendar) -> [DailySummary]
    {
        guard summaries.contains(where: { $0.totalCost != nil || !$0.entries.isEmpty }) else { return [] }
        var days = Set<Date>()
        if let coverage {
            var day = coverage.lowerBound
            while day <= coverage.upperBound {
                days.insert(day)
                guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
                day = calendar.startOfDay(for: nextDay)
            }
        }
        // Provider-specific by design: an OpenCode Go narrow scan can shrink or eliminate
        // commonCoverageInterval while OpenCode Go and peers still have covered or measured days.
        let includeAllMeasuredDays = summaries.contains { $0.input.provider == .opencodego }
        if includeAllMeasuredDays {
            for summary in summaries where summary.input.provider == .opencodego {
                if let interval = summary.coveredInterval {
                    var day = interval.lowerBound
                    while day <= interval.upperBound {
                        days.insert(day)
                        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                        day = calendar.startOfDay(for: nextDay)
                    }
                }
            }
        }
        for summary in summaries where includeAllMeasuredDays || summary.hasSupplementalEntriesOutsideCoverage {
            for entry in summary.entries {
                days.insert(entry.day)
            }
        }
        guard !days.isEmpty else { return [] }

        let indexed = summaries.map { (summary: $0, entries: Dictionary(grouping: $0.entries, by: \.day)) }
        return days.sorted().map { day in
            let providerRows = indexed.map {
                Self.dailyProviderRow(summary: $0.summary, day: day, entries: $0.entries[day] ?? [])
            }
            let totalCost = Self.safeCostSum(providerRows.compactMap(\.totalCost))
            let totalTokens = providerRows.contains(where: \.countsAreLowerBound)
                ? Self.safeIntSum(providerRows.compactMap(\.totalTokens))
                : Self.completeIntSum(providerRows.map(\.totalTokens))

            let sortedRows = providerRows.sorted { ($0.totalCost ?? -.infinity) > ($1.totalCost ?? -.infinity) }
            // Request totals keep every known count. A source that cannot count requests marks the
            // day as a lower bound instead of erasing the counts from the other sources.
            return DailySummary(
                day: day,
                providers: sortedRows,
                totalTokens: totalTokens,
                requestCount: Self.safeIntSum(providerRows.compactMap(\.requestCount)),
                totalCost: totalCost)
        }
    }

    private static func dailyProviderRow(
        summary: InputSummary,
        day: Date,
        entries: [WindowEntry]) -> DailyProviderRow
    {
        let dayOutsideCoverage = summary.coveredInterval?.contains(day) != true
        let effectivePartial = summary.historyScanIsPartial || dayOutsideCoverage
        let settledEmptyDay = !dayOutsideCoverage && entries.isEmpty && Self.hasSettledCodexForkGap(summary.input)
        let costs = entries.map {
            Self.validCost($0.entry.costUSD).map { $0 * summary.costMultiplier }
        }
        // A day with no row is a proven zero only when the scan covered it; a truncated scan
        // or a day outside this source's covered span leaves it unknown.
        let emptyCost: Double? = settledEmptyDay ? 0 : effectivePartial
            || (summary.entries.isEmpty && summary.totalCost == nil && summary.totalTokens != 0) ? nil : 0
        let totalCost = summary.hasInvalidCostHistory ? nil : entries.isEmpty ? emptyCost : Self.completeCostSum(costs)

        return DailyProviderRow(
            incompleteRequestCount: CostUsageIncompleteRequests.sum(entries.map(\.entry.incompleteRequestCount)),
            costIsLowerBound: entries.contains { ($0.entry.unpricedRequestCount ?? 0) > 0 }
                || effectivePartial,
            countsAreLowerBound: effectivePartial,
            sourceID: summary.input.id,
            provider: summary.input.provider,
            displayName: summary.input.displayName,
            totalTokens: settledEmptyDay ? 0 : Self.dailyIntegerTotal(
                entries: entries,
                isComplete: summary.hasCompleteTokenHistory
                    || (!dayOutsideCoverage && summary.hasCompleteCoveredTokenHistory)
                    || (!entries.isEmpty && summary.hasConsistentMeasuredTokens),
                scanIsPartial: effectivePartial,
                value: \.totalTokens),
            requestCount: Self.dailyIntegerTotal(
                entries: entries,
                isComplete: summary.hasCompleteRequestHistory || Self.hasSettledCodexForkGap(summary.input),
                scanIsPartial: effectivePartial,
                value: \.requestCount),
            totalCost: totalCost)
    }

    private static func dailyIntegerTotal(
        entries: [WindowEntry],
        isComplete: Bool,
        scanIsPartial: Bool,
        value: KeyPath<CostUsageDailyReport.Entry, Int?>) -> Int?
    {
        guard isComplete else { return nil }
        guard !entries.isEmpty else { return scanIsPartial ? nil : 0 }
        return self.completeIntSum(entries.map { Self.nonnegative($0.entry[keyPath: value]) })
    }

    private static func chartPoints(
        _ summaries: [InputSummary],
        bounds: ClosedRange<Date>,
        selectedDay: Date?,
        calendar: Calendar) -> (daily: [DailyPoint], hourly: [HourlyPoint])
    {
        var daily = SpendStack()
        var hourly = SpendStack()
        for summary in summaries where !summary.hasInvalidCostHistory {
            for entry in summary.entries {
                daily.add(entry.entry.costUSD, at: entry.day, from: summary)
            }
            for entry in summary.input.snapshot.hourly {
                guard bounds.contains(calendar.startOfDay(for: entry.hour)) else { continue }
                if let selectedDay, !calendar.isDate(entry.hour, inSameDayAs: selectedDay) { continue }
                hourly.add(entry.costUSD, at: entry.hour, from: summary)
            }
        }
        return (daily.points(DailyPoint.init), hourly.points(HourlyPoint.init))
    }

    private struct SpendStack {
        struct Amount {
            let provider: ProviderInstanceID
            let name: String
            var cost: Double? = 0
        }

        var buckets: [Date: [String: Amount]] = [:]

        mutating func add(_ cost: Double?, at date: Date, from summary: InputSummary) {
            let input = summary.input
            var amount = self.buckets[date]?[input.id] ?? Amount(provider: input.provider, name: input.displayName)
            amount.cost = SpendDashboardModel.addCost(cost, multiplier: summary.costMultiplier, to: amount.cost)
            self.buckets[date, default: [:]][input.id] = amount
        }

        func points<Point>(
            _ make: (String, ProviderInstanceID, String, Date, Double, Double, Double) -> Point) -> [Point]
        {
            self.buckets.sorted { $0.key < $1.key }.flatMap { date, bucket -> [Point] in
                var cursor = 0.0
                var points: [Point] = []
                for (id, amount) in bucket.sorted(by: { $0.key < $1.key }) {
                    guard let cost = amount.cost else { continue }
                    let start = cursor
                    cursor += cost
                    guard cursor.isFinite else { return [] }
                    points.append(make(id, amount.provider, amount.name, date, cost, start, cursor))
                }
                return points
            }
        }
    }

    private static func tokenActivity(
        inputs: [ProviderInput],
        now: Date,
        calendar: Calendar) -> [TokenActivityPoint]
    {
        guard !inputs.isEmpty else { return [] }
        let bounds = CostReportingPeriod.rolling(days: Self.tokenActivityDayCount).bounds(now: now, calendar: calendar)
        let summaries = inputs.compactMap {
            Self.tokenActivityInputSummary(input: $0, bounds: bounds, calendar: calendar)
        }
        return (0..<Self.tokenActivityDayCount).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: bounds.lowerBound) else {
                return nil
            }
            let day = calendar.startOfDay(for: date)
            var total = 0
            var scanned = false
            var hasMeasuredSupplemental = false
            var hasUnknown = false
            for summary in summaries
                where summary.coveredInterval.contains(day) || summary.supplementalDays.contains(day)
            {
                let inCovered = summary.coveredInterval.contains(day)
                if inCovered {
                    scanned = true
                } else {
                    hasMeasuredSupplemental = true
                }
                guard !hasUnknown, let tokens = summary.tokens(on: day) else {
                    hasUnknown = true
                    continue
                }
                let sum = total.addingReportingOverflow(tokens)
                total = sum.overflow ? Int.max : sum.partialValue
            }
            if hasUnknown {
                return TokenActivityPoint(
                    day: day,
                    totalTokens: nil,
                    isScanned: scanned,
                    isLowerBound: hasMeasuredSupplemental)
            }
            let hasValue = scanned || hasMeasuredSupplemental
            return TokenActivityPoint(
                day: day,
                totalTokens: hasValue ? total : nil,
                isScanned: scanned,
                isLowerBound: hasMeasuredSupplemental)
        }
    }

    private static func tokenActivityInputSummary(
        input: ProviderInput,
        bounds: ClosedRange<Date>,
        calendar: Calendar) -> TokenActivityInputSummary?
    {
        guard let coveredInterval = tokenActivityCoverageInterval(
            input: input, bounds: bounds, displayCalendar: calendar) else { return nil }
        var totalsByDay: [Date: Int] = [:]
        var invalidDays: Set<Date> = []
        let source = Self.sourceCoverageInterval(input: input, displayCalendar: calendar)
        var historyTokens: Int? = input.snapshot.last30DaysTokens == nil ? nil : 0
        var knownHistoryTokens: Int? = input.snapshot.last30DaysTokens == nil ? nil : 0
        var hasUnplacedTokens = false
        let allowsSupplemental = input.tokenActivityCache == nil && input.snapshot
            .hasSupplementalActivityOutsideCoverage
        var supplementalDays: Set<Date> = []
        for entry in input.tokenActivityCache?.daily ?? input.snapshot.daily {
            guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: calendar) else {
                hasUnplacedTokens = hasUnplacedTokens || !Self.hasProvenZeroTokens(entry)
                continue
            }
            if input.tokenActivityCache == nil, source.contains(day) || allowsSupplemental {
                historyTokens = Self.addHistoryTokens(entry, input: input, to: historyTokens)
                if entry.totalTokens != nil {
                    knownHistoryTokens = Self.addCount(entry.totalTokens, to: knownHistoryTokens)
                }
            }
            let inCovered = coveredInterval.contains(day)
            let inSupplemental = allowsSupplemental && bounds.contains(day) && !inCovered
            guard inCovered || inSupplemental, !invalidDays.contains(day) else { continue }
            if inSupplemental {
                supplementalDays.insert(day)
            }
            // A heatmap day must be complete even when the ledger can retain known subtotals.
            guard entry.incompleteRequestCount == 0,
                  let total = Self.addCount(entry.totalTokens, to: totalsByDay[day] ?? 0)
            else {
                invalidDays.insert(day)
                continue
            }
            totalsByDay[day] = total
        }
        let hasCompleteHistory = input.tokenActivityCache != nil ||
            (historyTokens != nil && historyTokens == input.snapshot.last30DaysTokens)
        let hasCompleteCoveredHistory = hasCompleteHistory || (
            allowsSupplemental
                && input.snapshot.historyCoverageIsEstablished
                && !input.snapshot.historyScanIsPartial
                && !hasUnplacedTokens
                && !invalidDays.contains { coveredInterval.contains($0) })
        let hasConsistentSupplementalTokens = allowsSupplemental
            && !hasUnplacedTokens
            && historyTokens == nil
            && knownHistoryTokens != nil
            && knownHistoryTokens == input.snapshot.last30DaysTokens
        let aggregateIsInconsistent = input.snapshot.last30DaysTokens != nil
            && !hasCompleteHistory
            && !hasConsistentSupplementalTokens
        return TokenActivityInputSummary(
            coveredInterval: coveredInterval,
            supplementalDays: supplementalDays,
            totalsByDay: totalsByDay,
            invalidDays: invalidDays,
            hasCompleteHistory: hasCompleteHistory,
            hasCompleteCoveredHistory: hasCompleteCoveredHistory,
            isGloballyInvalid: hasUnplacedTokens || aggregateIsInconsistent)
    }

    private static func tokenActivityCoverageInterval(
        input: ProviderInput,
        bounds: ClosedRange<Date>,
        displayCalendar: Calendar) -> ClosedRange<Date>?
    {
        guard let cache = input.tokenActivityCache else {
            // The heatmap renders absence as inactivity, so unlike the spend totals it cannot fall
            // back to the span a truncated scan happened to read.
            guard input.snapshot.historyCoverageIsEstablished else { return nil }
            return self.coverageInterval(input: input, bounds: bounds, displayCalendar: displayCalendar)
        }
        guard let start = Self.day(
            cache.coverageSinceKey,
            provider: input.provider,
            displayCalendar: displayCalendar),
            let end = Self.day(
                cache.coverageUntilKey,
                provider: input.provider,
                displayCalendar: displayCalendar),
            start <= end else { return nil }
        return Self.overlap(bounds, start...end)
    }

    private static let utcCalendar = Self.gregorianCalendar(timeZone: .gmt)

    private static func gregorianCalendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func chartDomain(bounds: ClosedRange<Date>, calendar: Calendar) -> ClosedRange<Date> {
        let end = calendar.dateInterval(of: .day, for: bounds.upperBound)?.end ?? bounds.upperBound
        return bounds.lowerBound...end
    }

    private static func coverageInterval(
        input: ProviderInput,
        bounds: ClosedRange<Date>,
        displayCalendar: Calendar) -> ClosedRange<Date>?
    {
        let sourceCoverage: ClosedRange<Date>
        // A settled Codex fork gap finished reading the whole window; only the fork itself is unmetered.
        if input.snapshot.historyCoverageIsEstablished || Self.hasSettledCodexForkGap(input) {
            sourceCoverage = Self.sourceCoverageInterval(input: input, displayCalendar: displayCalendar)
        } else {
            // A truncated scan proves nothing about days it never reached, so it covers only the
            // span it actually read. Every total over that span is marked as a lower bound.
            guard input.snapshot.historyScanIsPartial,
                  let observed = Self.observedCoverageInterval(input: input, displayCalendar: displayCalendar)
            else { return nil }
            sourceCoverage = observed
        }
        return Self.overlap(bounds, sourceCoverage)
    }

    private static func overlap(_ lhs: ClosedRange<Date>, _ rhs: ClosedRange<Date>) -> ClosedRange<Date>? {
        lhs.overlaps(rhs) ? lhs.clamped(to: rhs) : nil
    }

    /// The span of days a partial scan actually produced rows for, clamped to the scan window.
    private static func observedCoverageInterval(
        input: ProviderInput,
        displayCalendar: Calendar) -> ClosedRange<Date>?
    {
        let scanned = Self.sourceCoverageInterval(input: input, displayCalendar: displayCalendar)
        let days = input.snapshot.daily
            .compactMap { Self.day($0.date, provider: input.provider, displayCalendar: displayCalendar) }
            .filter { scanned.contains($0) }
        guard let first = days.min(), let last = days.max() else { return nil }
        return first...last
    }

    private static func sourceCoverageInterval(
        input: ProviderInput,
        displayCalendar: Calendar) -> ClosedRange<Date>
    {
        let bucketCalendar = Self.bucketCalendar(for: input.provider, displayCalendar: displayCalendar)
        // Legacy plugins encode their civil windowEnd at noon UTC, independently of the viewer's zone.
        let windowEnd = input.provider.firstPartyProvider == nil
            ? bucketCalendar.date(from: Self.utcCalendar.dateComponents(
                [.year, .month, .day], from: input.snapshot.updatedAt)) ?? input.snapshot.updatedAt
            : input.snapshot.updatedAt
        let bucketEnd = bucketCalendar.startOfDay(for: windowEnd)
        let scanEnd = displayCalendar.startOfDay(for: bucketEnd)
        let scanDays = max(1, input.snapshot.historyDays)
        let bucketStart = bucketCalendar.date(byAdding: .day, value: -(scanDays - 1), to: bucketEnd) ?? bucketEnd
        let scanStart = displayCalendar.startOfDay(for: bucketStart)
        return scanStart...scanEnd
    }

    private static func commonCoverageInterval(summaries: [InputSummary]) -> ClosedRange<Date>? {
        guard var intersection = summaries.first?.coveredInterval else { return nil }
        for summary in summaries.dropFirst() {
            guard let interval = summary.coveredInterval,
                  let common = Self.overlap(intersection, interval) else { return nil }
            intersection = common
        }
        return intersection
    }

    static func dayCount(in interval: ClosedRange<Date>?, calendar: Calendar) -> Int {
        guard let interval,
              let first = calendar.ordinality(of: .day, in: .era, for: interval.lowerBound),
              let last = calendar.ordinality(of: .day, in: .era, for: interval.upperBound)
        else { return 0 }
        return last - first + 1
    }

    private static func day(
        _ rawValue: String,
        provider: ProviderInstanceID,
        displayCalendar: Calendar) -> Date?
    {
        let bytes = Array(rawValue.utf8)
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        guard bytes.count == 10,
              bytes[4] == 45,
              bytes[7] == 45,
              digitIndices.allSatisfy({ (48...57).contains(bytes[$0]) })
        else { return nil }
        let parts = rawValue.split(separator: "-")
        let bucketCalendar = Self.bucketCalendar(for: provider, displayCalendar: displayCalendar)
        guard let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let date = bucketCalendar.date(from: DateComponents(year: year, month: month, day: day)),
              bucketCalendar.dateComponents([.year, .month, .day], from: date) == DateComponents(
                  year: year,
                  month: month,
                  day: day)
        else { return nil }
        return displayCalendar.startOfDay(for: date)
    }

    static func bucketCalendar(for provider: ProviderInstanceID, displayCalendar: Calendar) -> Calendar {
        // Provider-specific by design: mistral openrouter xai display calendar
        guard provider == .mistral || provider == .openrouter || provider == .xai else { return displayCalendar }
        // Mistral, OpenRouter, and xAI label daily buckets and snapshot coverage by UTC day. Map each UTC boundary into
        // the containing local dashboard day instead of reinterpreting the label as a local date.
        return self.utcCalendar
    }

    private static func currencyCode(_ rawValue: String) -> String? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return value.isEmpty || value == "XXX" ? nil : value
    }

    static func validCost(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func nonnegative(_ value: Int?) -> Int? {
        guard let value, value >= 0 else { return nil }
        return value
    }

    static func safeCostSum(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        var result = 0.0
        for value in values {
            result += value
            guard result.isFinite else { return nil }
        }
        return result
    }

    private static func completeCostSum(_ values: [Double?]) -> Double? {
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        return self.safeCostSum(values.compactMap(\.self))
    }

    static func safeIntSum(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        return CheckedSum.integers(values)
    }

    private static func completeIntSum(_ values: [Int?]) -> Int? {
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        return self.safeIntSum(values.compactMap(\.self))
    }

    private static func sessionRows(
        details: [(input: ProviderInput, costMultiplier: Double)],
        bounds: ClosedRange<Date>,
        calendar: Calendar,
        selectedDay: Date?) -> [SessionRow]
    {
        var rows = details.flatMap { input, multiplier -> [SessionRow] in
            // Provider-specific by design: only native Codex logs have owned timing and tool records.
            let isNativeCodex = input.provider == .codex && input.sourceKind == .native
            let reportingRange = SessionUsagePresentation.toolActivityRange(
                snapshot: input.snapshot, calendar: calendar)
            return input.snapshot.sessions.compactMap { session -> SessionRow? in
                let day = calendar.startOfDay(for: session.lastActivity)
                let nativeSamples = isNativeCodex ? session.turnPerformanceSamples : []
                let toolSource = isNativeCodex ? session.toolActivitySource : nil
                let performanceSamples = nativeSamples.filter {
                    let completionDay = calendar.startOfDay(for: $0.completedAt)
                    return bounds.contains(completionDay) &&
                        (selectedDay == nil || completionDay == selectedDay)
                }
                guard bounds.contains(day) || !performanceSamples.isEmpty else { return nil }
                return SessionRow(
                    id: "\(input.id):\(session.sessionID)",
                    rank: 0,
                    sourceID: input.id,
                    provider: input.provider,
                    turnPerformance: CostUsageTurnPerformanceSummary(samples: performanceSamples),
                    usage: session.withInspectionMetadata(
                        toolActivitySource: toolSource,
                        turnPerformanceSamples: nativeSamples),
                    sourceName: input.displayName,
                    costMultiplier: multiplier,
                    reportingRange: reportingRange,
                    reportingPeriod: input.snapshot.reportingPeriod)
            }
        }
        rows.sort(by: Self.sessionOrder)
        for index in rows.indices {
            rows[index].rank = index + 1
        }
        return rows
    }

    /// Most expensive first, like Projects. Unpriced sessions follow priced ones.
    private static func sessionOrder(_ lhs: SessionRow, _ rhs: SessionRow) -> Bool {
        switch (lhs.totalCost, rhs.totalCost) {
        case let (left?, right?) where left != right: return left > right
        case (_?, nil): return true
        case (nil, _?): return false
        default: break
        }
        switch (lhs.totalTokens, rhs.totalTokens) {
        case let (left?, right?) where left != right: return left > right
        case (_?, nil): return true
        case (nil, _?): return false
        default: break
        }
        if lhs.lastActivity != rhs.lastActivity { return lhs.lastActivity > rhs.lastActivity }
        return lhs.id < rhs.id
    }
}
