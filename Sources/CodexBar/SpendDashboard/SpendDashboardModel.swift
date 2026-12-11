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
        let sourceKind: SourceKind

        let incompleteRequestCount: Int
        /// The spend shown is a floor: some requests could not be priced, or the scan that produced
        /// the rows stopped short. Surfaces must mark it rather than render it as an exact total.
        let costIsLowerBound: Bool
        /// The token total is a floor for the same reason.
        let tokensAreLowerBound: Bool

        init(
            id: String,
            rank: Int,
            provider: ProviderInstanceID,
            displayName: String,
            totalTokens: Int?,
            totalCost: Double?,
            coveredDayCount: Int,
            sourceKind: SourceKind = .native,
            incompleteRequestCount: Int = 0,
            costIsLowerBound: Bool = false,
            tokensAreLowerBound: Bool = false)
        {
            self.incompleteRequestCount = incompleteRequestCount
            self.costIsLowerBound = costIsLowerBound
            self.tokensAreLowerBound = tokensAreLowerBound
            self.id = id
            self.rank = rank
            self.provider = provider
            self.displayName = displayName
            self.totalTokens = totalTokens
            self.totalCost = totalCost
            self.coveredDayCount = coveredDayCount
            self.sourceKind = sourceKind
        }
    }

    struct ModelRow: Identifiable, Equatable, Sendable {
        let rank: Int
        let provider: ProviderInstanceID
        let providerName: String
        let modelName: String
        let totalTokens: Int?
        let totalCost: Double?
        let tokenMix: CostUsageTokenMix

        var id: String {
            "\(self.provider.rawValue):\(self.modelName)"
        }

        let incompleteRequestCount: Int

        init(
            rank: Int,
            provider: ProviderInstanceID,
            providerName: String,
            modelName: String,
            totalTokens: Int?,
            totalCost: Double?,
            tokenMix: CostUsageTokenMix = CostUsageTokenMix(),
            incompleteRequestCount: Int = 0)
        {
            self.incompleteRequestCount = incompleteRequestCount
            self.rank = rank
            self.provider = provider
            self.providerName = providerName
            self.modelName = modelName
            self.totalTokens = totalTokens
            self.totalCost = totalCost
            self.tokenMix = tokenMix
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
            let values = self.providers.map(\.totalCost)
            return values.contains { $0 != nil } && values.contains { $0 == nil }
        }

        var hasPartialCounts: Bool {
            self.incompleteRequestCount > 0 || self.providers.contains(where: \.countsAreLowerBound)
        }

        /// True when some sources reported a request count and at least one could not.
        /// Missing request counts stay on this flag so token totals are not marked as floors.
        var requestsAreLowerBound: Bool {
            let counts = self.providers.map(\.requestCount)
            return counts.contains { $0 != nil } && counts.contains { $0 == nil }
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
        let isScanned: Bool

        init(day: Date, totalTokens: Int?, isScanned: Bool = true) {
            self.day = day
            self.totalTokens = totalTokens
            self.isScanned = isScanned
        }

        var id: Date {
            self.day
        }
    }

    struct CurrencyGroup: Identifiable, Equatable, Sendable {
        let currencyCode: String
        let providers: [ProviderRow]
        let models: [ModelRow]
        let dailyPoints: [DailyPoint]
        let dailySummaries: [DailySummary]
        let totalTokens: Int?
        let totalCost: Double?
        let coveredDayCount: Int
        let chartDomain: ClosedRange<Date>
        let modelHistoryCompleteness: ModelHistoryCompleteness
        let modelTokenAttributionCompleteness: ModelHistoryCompleteness
        let incompleteModelProviders: Set<ProviderInstanceID>
        var cacheSavings: CostUsageCacheSavings?
        let tokenMix: CostUsageTokenMix
        let coverageAccumulator: CostUsageCoverageAccumulator
        var coverage: CostUsageCoverageCounts {
            self.coverageAccumulator.counts
        }

        let provenance: CostProvenance
        let meteredCost: Double?
        let sessions: [SessionRow]
        let projects: [ProjectRow]
        var retainedDetailUpdatedAt: Date?
        var detailsExcludedFromTotals = false
        let selectedDay: Date?
        let hourlyPoints: [HourlyPoint]
        private let hourlyDaysMemo = SpendHourlyDaysMemo()
        let timeZone: TimeZone

        var hourlyDays: [Date] {
            self.hourlyDaysMemo.value {
                let calendar = self.calendar
                return Set(self.hourlyPoints.filter {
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

        init(
            currencyCode: String,
            providers: [ProviderRow],
            models: [ModelRow],
            projects: [ProjectRow] = [],
            dailyPoints: [DailyPoint],
            dailySummaries: [DailySummary] = [],
            totalTokens: Int?,
            totalCost: Double?,
            coveredDayCount: Int,
            chartDomain: ClosedRange<Date>,
            modelHistoryCompleteness: ModelHistoryCompleteness,
            modelTokenAttributionCompleteness: ModelHistoryCompleteness = .incomplete,
            incompleteModelProviders: Set<ProviderInstanceID> = [],
            tokenMix: CostUsageTokenMix = CostUsageTokenMix(),
            coverageAccumulator: CostUsageCoverageAccumulator = CostUsageCoverageAccumulator(),
            provenance: CostProvenance = .unknown,
            meteredCost: Double? = nil,
            sessions: [SessionRow] = [],
            selectedDay: Date? = nil,
            hourlyPoints: [HourlyPoint] = [],
            timeZone: TimeZone = .current)
        {
            self.currencyCode = currencyCode
            self.providers = providers
            self.models = models
            self.dailyPoints = dailyPoints
            self.dailySummaries = dailySummaries
            self.totalTokens = totalTokens
            self.totalCost = totalCost
            self.coveredDayCount = coveredDayCount
            self.chartDomain = chartDomain
            self.modelHistoryCompleteness = modelHistoryCompleteness
            self.modelTokenAttributionCompleteness = modelTokenAttributionCompleteness
            self.incompleteModelProviders = incompleteModelProviders
            self.tokenMix = tokenMix
            self.coverageAccumulator = coverageAccumulator
            self.provenance = provenance
            self.meteredCost = meteredCost
            self.sessions = sessions
            self.projects = projects
            self.selectedDay = selectedDay
            self.hourlyPoints = hourlyPoints
            self.timeZone = timeZone
        }
    }

    struct SessionRow: Identifiable, Equatable, Sendable {
        let id: String
        var rank: Int
        let sessionID: String
        let sourceID: String
        let provider: ProviderInstanceID
        let title: String?
        let projectName: String?
        let projectPath: String?
        let lastActivity: Date
        let totalTokens: Int?
        let totalCost: Double?
        let modelName: String?
        var turnPerformance: CostUsageTurnPerformanceSummary?
        var toolActivitySource: SessionToolActivitySource?
        var usage: CostUsageSessionBreakdown?
        var sourceName: String?
        var costMultiplier: Double = 1
        var reportingRange: Range<Date>?
        var reportingPeriod: CostReportingPeriod?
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
    let availableSources: [SourceFilterItem]
    let tokenActivity: [TokenActivityPoint]
    let selectedDay: Date?

    static let tokenActivityDayCount = 365

    init(
        requestedDays: Int,
        groups: [CurrencyGroup],
        availableSources: [SourceFilterItem] = [],
        tokenActivity: [TokenActivityPoint] = [],
        selectedDay: Date? = nil)
    {
        self.requestedDays = requestedDays
        self.groups = groups
        self.availableSources = availableSources
        self.tokenActivity = tokenActivity
        self.selectedDay = selectedDay
    }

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
        let aggregateInputs = Self.visibleInputs(
            inputs,
            hiddenSourceIDs: hiddenSourceIDs,
            hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
        let detailInputs = inputs.filter { !hiddenSourceIDs.contains($0.id) }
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
                let value = CurrencyExchange.shared.convert(
                    amount: 1,
                    from: sourceCurrencyCode,
                    to: targetCurrencyCode)
                conversionCache[cacheKey] = value
                conversion = value
            }
            return ClassifiedInput(
                currencyCode: conversion == nil ? sourceCurrencyCode : targetCurrencyCode,
                input: input,
                costMultiplier: conversion ?? 1)
        }
        let period = reportingPeriod
            ?? (requestedDays >= SpendDashboardSource.scanDays ? .allTime : .rolling(days: max(1, requestedDays)))
        let earliest = aggregateInputs.flatMap { input in
            input.snapshot.daily.compactMap {
                Self.day($0.date, provider: input.provider, displayCalendar: calculationCalendar)
            }
        }.min() ?? now
        let detailEarliest = detailInputs.flatMap { input in
            (input.retainedDetailSnapshot ?? input.snapshot).daily.compactMap {
                Self.day($0.date, provider: input.provider, displayCalendar: calculationCalendar)
            }
        }.min() ?? now
        let detailBounds = period.bounds(now: now, calendar: calculationCalendar, earliest: detailEarliest)
        let bounds = period.bounds(now: now, calendar: calculationCalendar, earliest: earliest)
        let days = period.days(now: now, calendar: calculationCalendar, earliest: earliest)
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
                    selectedDay: selectedDay.map { calculationCalendar.startOfDay(for: $0) })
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
            selectedDay: selectedDay.map { calculationCalendar.startOfDay(for: $0) })
    }

    static func visibleInputs(
        _ inputs: [ProviderInput],
        hiddenSourceIDs: Set<String>,
        hideNativeCodexWhenOpenCodexPresent: Bool) -> [ProviderInput]
    {
        var filtered = inputs.filter { !hiddenSourceIDs.contains($0.id) }
        // Provider-specific by design: only a canonical OpenCodex Codex row may replace native Codex rows.
        let hasOpenCodex = filtered.contains {
            $0.id == Self.openCodexSourceID &&
                $0.provider == .codex &&
                $0.sourceKind == .openCodex
        }
        if hideNativeCodexWhenOpenCodexPresent, hasOpenCodex {
            filtered.removeAll { $0.sourceKind == .native && $0.provider == .codex }
        }
        return filtered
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

        let input: ProviderInput
        let costMultiplier: Double
        let entries: [WindowEntry]
        let totalTokens: Int?
        let totalCost: Double?
        let coveredInterval: ClosedRange<Date>?
        let coveredDayCount: Int
        let hasCompleteTokenHistory: Bool
        let hasCompleteRequestHistory: Bool
        let hasInvalidCostHistory: Bool
    }

    struct WindowEntry {
        let day: Date
        let entry: CostUsageDailyReport.Entry
    }

    private struct DailyKey: Hashable {
        let day: Date
        let sourceID: String
    }

    private struct DailyAccumulator {
        let provider: ProviderInstanceID
        let providerName: String
        var cost: Double?
        var invalid = false
        var overflowed = false
    }

    private struct TokenActivityInputSummary {
        let coveredInterval: ClosedRange<Date>?
        let totalsByDay: [Date: Int]
        let invalidDays: Set<Date>
        let hasCompleteHistory: Bool
        let isGloballyInvalid: Bool

        /// Whether the scan window reached this day at all. A day outside the window is unknown
        /// because nobody looked; a day inside it is unknown because the data itself is missing.
        func scanned(_ day: Date) -> Bool {
            self.coveredInterval?.contains(day) == true
        }

        func tokens(on day: Date) -> Int? {
            guard self.scanned(day),
                  !self.isGloballyInvalid,
                  !self.invalidDays.contains(day)
            else { return nil }
            if let tokens = self.totalsByDay[day] {
                return tokens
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
        let providers = Self.providerRows(summaries)
        let scopedSummaries = Self.summaries(summaries, matching: selectedDay)
        var modelSummaries: [InputSummary] = []
        var incompleteModelProviders = Set<ProviderInstanceID>()
        for summary in scopedSummaries {
            let summaryModelHistory = Self.modelSummary(summaries: [summary])
            let retainsModelHistory = if summary.totalCost != nil {
                summaryModelHistory.completeness == .complete || summary.incompleteRequestCount > 0 ||
                    Self.canRetainPartialCodexModelHistory(summary) ||
                    Self.canRetainPartialEstimatedModelHistory(summary)
            } else {
                Self.canRetainUnpricedModelHistory(summary) ||
                    (summary.incompleteRequestCount > 0 && summary.entries
                        .allSatisfy(\.entry.hasOnlyIncompleteRequests))
            }
            if retainsModelHistory {
                modelSummaries.append(summary)
            }
            if summaryModelHistory.completeness == .incomplete || !retainsModelHistory || summary
                .incompleteRequestCount > 0 || summary.historyScanIsPartial
            {
                incompleteModelProviders.insert(summary.input.provider)
            }
        }
        // Aggregate retained named models; source completeness still controls the warnings.
        let modelSummary = Self.modelSummary(summaries: modelSummaries)
        let modelHistoryIsPartial = scopedSummaries.contains { $0.hasUnpricedRequests || $0.historyScanIsPartial }
        let modelHistoryCompleteness: ModelHistoryCompleteness = !modelHistoryIsPartial &&
            modelSummaries.count == scopedSummaries.count && modelSummary.completeness == .complete
            ? .complete : .incomplete
        let tokenCompleteness = modelSummary.tokenCompleteness(retained: modelSummaries.count, scoped: scopedSummaries)
        let dailyPoints = Self.dailyPoints(summaries: summaries)
        var cacheSavings = CostUsageCacheSavings()
        var sawCacheSavings = false
        var tokenMix = CostUsageTokenMix()
        var coverage = CostUsageCoverageAccumulator()
        var metered: Double?
        var hasMeteredCostAmount = false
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
                hasMeteredCostAmount = true
                metered = (metered ?? 0) + meteredCost * summary.costMultiplier
            }
            if summary.totalCost != nil {
                switch summary.input.snapshot.costProvenance {
                case .vendorMetered:
                    sawVendorMeteredProvenance = true
                case .listPriceEstimate:
                    sawEstimate = true
                case .mixed:
                    sawVendorMeteredProvenance = true
                    sawEstimate = true
                case .unknown:
                    // Preserve the existing conservative display for legacy snapshots that
                    // predate explicit provenance.
                    sawEstimate = true
                }
            }
        }
        let provenance: CostProvenance = switch (sawVendorMeteredProvenance, sawEstimate) {
        case (true, true): .mixed
        case (true, false): .vendorMetered
        case (false, true): .listPriceEstimate
        case (false, false): .unknown
        }
        let hourlyPoints = Self.hourlyPoints(
            summaries: summaries,
            selectedDay: selectedDay,
            bounds: bounds,
            calendar: calendar)
        let detailSummaries = inputs.map { classified in
            var input = classified.input
            input.snapshot = input.retainedDetailSnapshot ?? input.snapshot
            return Self.inputSummary(
                input: input,
                costMultiplier: classified.costMultiplier,
                bounds: detailBounds,
                calendar: calendar)
        }
        var group = CurrencyGroup(
            currencyCode: currencyCode,
            providers: providers,
            models: modelSummary.rows,
            projects: Self.projectRows(
                summaries: detailSummaries,
                bounds: selectedDay.map { $0...$0 } ?? detailBounds,
                calendar: calendar),
            dailyPoints: dailyPoints,
            dailySummaries: Self.dailySummaries(summaries: summaries, calendar: calendar),
            totalTokens: Self.knownIntSum(providers.map(\.totalTokens)),
            totalCost: Self.knownCostSum(providers.map(\.totalCost)),
            coveredDayCount: Self.dayCount(in: Self.commonCoverageInterval(summaries: summaries), calendar: calendar),
            chartDomain: Self.chartDomain(bounds: bounds, calendar: calendar),
            modelHistoryCompleteness: modelHistoryCompleteness,
            modelTokenAttributionCompleteness: tokenCompleteness,
            incompleteModelProviders: incompleteModelProviders,
            tokenMix: tokenMix,
            coverageAccumulator: coverage,
            provenance: provenance,
            meteredCost: hasMeteredCostAmount ? metered : nil,
            sessions: Self.sessionRows(
                summaries: detailSummaries,
                bounds: detailBounds,
                calendar: calendar,
                selectedDay: selectedDay),
            selectedDay: selectedDay,
            hourlyPoints: hourlyPoints,
            timeZone: calendar.timeZone)
        cacheSavings.isPartial = cacheSavings.isPartial || scopedSummaries.contains {
            $0.historyScanIsPartial || !$0.input.snapshot.historyCoverageIsEstablished
        }
        group.cacheSavings = sawCacheSavings ? cacheSavings : nil
        group.retainedDetailUpdatedAt = inputs.compactMap { $0.input.retainedDetailSnapshot?.updatedAt }.min()
        group.detailsExcludedFromTotals = inputs.contains { !aggregateIDs.contains($0.input.id) }
        return group
    }

    private static func summaries(_ summaries: [InputSummary], matching selectedDay: Date?) -> [InputSummary] {
        guard let selectedDay else { return summaries }
        return summaries.map { summary in
            InputSummary(
                input: summary.input,
                costMultiplier: summary.costMultiplier,
                entries: summary.entries.filter { $0.day == selectedDay },
                totalTokens: summary.totalTokens,
                totalCost: summary.totalCost,
                coveredInterval: summary.coveredInterval,
                coveredDayCount: summary.coveredDayCount,
                hasCompleteTokenHistory: summary.hasCompleteTokenHistory,
                hasCompleteRequestHistory: summary.hasCompleteRequestHistory,
                hasInvalidCostHistory: summary.hasInvalidCostHistory)
        }
    }

    private static func inputSummary(
        input: ProviderInput,
        costMultiplier: Double,
        bounds: ClosedRange<Date>,
        calendar: Calendar) -> InputSummary
    {
        let coveredInterval = Self.coverageInterval(
            input: input,
            bounds: bounds,
            displayCalendar: calendar)
        var entries: [WindowEntry] = []
        var hasInvalidCostHistory = false
        var hasInvalidTokenHistory = false
        for entry in input.snapshot.daily {
            guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: calendar) else {
                hasInvalidCostHistory = hasInvalidCostHistory || !Self.hasProvenZeroCost(entry)
                hasInvalidTokenHistory = hasInvalidTokenHistory || !Self.hasProvenZeroTokens(entry)
                continue
            }
            guard bounds.contains(day) else { continue }
            guard coveredInterval?.contains(day) == true else {
                hasInvalidCostHistory = hasInvalidCostHistory || !Self.hasProvenZeroCost(entry)
                hasInvalidTokenHistory = hasInvalidTokenHistory || !Self.hasProvenZeroTokens(entry)
                continue
            }
            entries.append(WindowEntry(day: day, entry: entry))
        }
        let coveredDayCount = Self.dayCount(in: coveredInterval, calendar: calendar)
        let hasCompleteTokenHistory = Self.hasCompleteTokenHistory(input, displayCalendar: calendar)
        let tokenAggregateIsConsistent = input.snapshot.last30DaysTokens == nil || hasCompleteTokenHistory
        let totalTokens = hasInvalidTokenHistory || !tokenAggregateIsConsistent
            ? nil
            : entries.isEmpty
            ? (coveredDayCount > 0 && hasCompleteTokenHistory ? 0 : nil)
            : Self.completeIntSum(entries.filter {
                !$0.entry.hasOnlyIncompleteRequests && !Self.isUnmeteredCodexForkDay($0.entry, input: input)
            }.map {
                Self.nonnegative($0.entry.totalTokens)
            })
        let hasConsistentCostHistory = Self.hasConsistentCostHistory(input, displayCalendar: calendar)
        let costAggregateIsConsistent = input.snapshot.last30DaysCostUSD == nil || hasConsistentCostHistory
        let invalidCostHistory = hasInvalidCostHistory || !costAggregateIsConsistent
        let totalCost = invalidCostHistory
            ? nil
            : entries.isEmpty
            ? (coveredDayCount > 0 && hasConsistentCostHistory ? 0 : nil)
            : hasConsistentCostHistory
            ? Self.safeCostSum(entries.compactMap {
                Self.validCost($0.entry.costUSD).map { $0 * costMultiplier }
            })
            : Self.completeCostSum(entries.map {
                Self.validCost($0.entry.costUSD).map { $0 * costMultiplier }
            })
        return InputSummary(
            input: input,
            costMultiplier: costMultiplier,
            entries: entries,
            totalTokens: totalTokens,
            totalCost: totalCost,
            coveredInterval: coveredInterval,
            coveredDayCount: coveredDayCount,
            hasCompleteTokenHistory: hasCompleteTokenHistory,
            hasCompleteRequestHistory: Self.hasCompleteRequestHistory(input, displayCalendar: calendar),
            hasInvalidCostHistory: invalidCostHistory)
    }

    private static func providerRows(_ summaries: [InputSummary]) -> [ProviderRow] {
        summaries.enumerated()
            .sorted { lhs, rhs in
                switch (lhs.element.totalCost, rhs.element.totalCost) {
                case let (left?, right?) where left != right: left > right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .enumerated()
            .map { rank, entry in
                ProviderRow(
                    id: entry.element.input.id,
                    rank: rank + 1,
                    provider: entry.element.input.provider,
                    displayName: entry.element.input.displayName,
                    totalTokens: entry.element.totalTokens,
                    totalCost: entry.element.totalCost,
                    coveredDayCount: entry.element.coveredDayCount,
                    sourceKind: entry.element.input.sourceKind,
                    incompleteRequestCount: entry.element.incompleteRequestCount,
                    costIsLowerBound: entry.element.hasUnpricedRequests || entry.element.historyScanIsPartial,
                    tokensAreLowerBound: entry.element.historyScanIsPartial)
            }
    }

    /// Rolls per-project daily entries up to window-scoped rows, mirroring the proven-zero
    /// discipline of provider totals: only days inside the window and the source's established
    /// coverage interval count, and one unknown day makes that project's aggregate unknown.
    /// Projects with no attributable day in the window are dropped rather than shown as zero.
    private static func projectRows(
        summaries: [InputSummary],
        bounds: ClosedRange<Date>,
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
            var tokens: Int?
            var cost: Double?
            var sawTokens = false
            var sawCost = false
            var invalidTokens = false
            var invalidCost = false
            var overflowedTokens = false
            var overflowedCost = false
        }

        var aggregates: [Key: Accumulator] = [:]
        for summary in summaries {
            let input = summary.input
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
                    tokens: 0,
                    cost: 0)
                // An identical ledger path is an independent chat only when every record agrees.
                if aggregate.isProjectless, !project.isProjectless {
                    aggregate.name = name
                }
                aggregate.isProjectless = aggregate.isProjectless && project.isProjectless
                for entry in project.daily {
                    guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: calendar),
                          bounds.contains(day),
                          summary.coveredInterval?.contains(day) == true
                    else { continue }
                    if let tokens = Self.nonnegative(entry.totalTokens) {
                        aggregate.sawTokens = true
                        aggregate.tokens = Self.add(
                            tokens,
                            to: aggregate.tokens,
                            overflowed: &aggregate.overflowedTokens)
                    } else if !Self.hasProvenZeroTokens(entry) {
                        aggregate.invalidTokens = true
                    }
                    if let cost = Self.validCost(entry.costUSD).map({ $0 * summary.costMultiplier }) {
                        aggregate.sawCost = true
                        aggregate.cost = Self.add(
                            cost,
                            to: aggregate.cost,
                            overflowed: &aggregate.overflowedCost)
                    } else if !Self.hasProvenZeroCost(entry) {
                        aggregate.invalidCost = true
                    }
                }
                aggregates[key] = aggregate
            }
        }

        return aggregates
            .map { key, value in
                ProjectRow(
                    rank: 0,
                    provider: value.provider,
                    providerName: value.providerName,
                    sourceID: key.sourceID,
                    projectName: value.name,
                    path: value.path,
                    totalTokens: value.sawTokens && !value.invalidTokens && !value.overflowedTokens
                        ? value.tokens
                        : nil,
                    totalCost: value.sawCost && !value.invalidCost && !value.overflowedCost
                        ? value.cost
                        : nil,
                    isProjectless: value.isProjectless)
            }
            .filter { row in
                // A project the window never touched has no attributable spend; the scanner only
                // emits projects with recorded usage, so dropping keeps zeros from being fabricated.
                row.totalTokens != nil || row.totalCost != nil
            }
            .sorted { lhs, rhs in
                switch (lhs.totalCost, rhs.totalCost) {
                case let (left?, right?) where left != right: return left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    if lhs.providerName != rhs.providerName {
                        return lhs.providerName < rhs.providerName
                    }
                    if lhs.projectName != rhs.projectName {
                        return lhs.projectName < rhs.projectName
                    }
                    return lhs.id < rhs.id
                }
            }
            .enumerated()
            .map { rank, row in
                ProjectRow(
                    rank: rank + 1,
                    provider: row.provider,
                    providerName: row.providerName,
                    sourceID: row.sourceID,
                    projectName: row.projectName,
                    path: row.path,
                    totalTokens: row.totalTokens,
                    totalCost: row.totalCost,
                    isProjectless: row.isProjectless)
            }
    }

    static func hasProvenZeroCost(_ entry: CostUsageDailyReport.Entry) -> Bool {
        entry.incompleteRequestCount == 0 && self.validCost(entry.costUSD) == 0
            && (entry.modelBreakdowns?.allSatisfy(self.hasProvenZeroCost) ?? true)
    }

    static func hasProvenZeroCost(_ breakdown: CostUsageDailyReport.ModelBreakdown) -> Bool {
        let optionalCosts = [breakdown.standardCostUSD, breakdown.priorityCostUSD]
        return (breakdown.incompleteRequestCount ?? 0) == 0 && Self.validCost(breakdown.costUSD) == 0
            && optionalCosts.allSatisfy { value in
                value == nil || Self.validCost(value) == 0
            }
    }

    static func hasProvenZeroTokens(_ entry: CostUsageDailyReport.Entry) -> Bool {
        let optionalTokens = [
            entry.inputTokens,
            entry.cacheReadTokens,
            entry.cacheCreationTokens,
            entry.outputTokens,
        ]
        return entry.incompleteRequestCount == 0 && Self.nonnegative(entry.totalTokens) == 0
            && optionalTokens.allSatisfy { $0 == nil || Self.nonnegative($0) == 0 }
            && (entry.modelBreakdowns?.allSatisfy(Self.hasProvenZeroTokens) ?? true)
    }

    static func hasProvenZeroTokens(_ breakdown: CostUsageDailyReport.ModelBreakdown) -> Bool {
        let optionalTokens = [breakdown.standardTokens, breakdown.priorityTokens]
        return (breakdown.incompleteRequestCount ?? 0) == 0 && Self.nonnegative(breakdown.totalTokens) == 0
            && optionalTokens.allSatisfy { $0 == nil || Self.nonnegative($0) == 0 }
    }

    static func costsMatch(_ lhs: Double, _ rhs: Double) -> Bool {
        let scaledTolerance = max(abs(lhs), abs(rhs)) * 1e-12
        let tolerance = min(1e-6, max(1e-9, scaledTolerance))
        return abs(lhs - rhs) <= tolerance
    }

    /// A completed Codex scan can carry an authoritative priced subtotal while exact request-tier
    /// evidence leaves some model/day rows unpriceable. Those explicit gaps do not contradict the subtotal.
    private static func hasConsistentCostHistory(
        _ input: ProviderInput,
        displayCalendar: Calendar) -> Bool
    {
        guard let aggregate = validCost(input.snapshot.last30DaysCostUSD) else { return false }
        let coverage = Self.sourceCoverageInterval(input: input, displayCalendar: displayCalendar)
        var dailyTotal = 0.0
        for entry in input.snapshot.daily {
            guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: displayCalendar) else {
                guard Self.hasProvenZeroCost(entry) else { return false }
                continue
            }
            guard coverage.contains(day) else { continue }
            guard let cost = validCost(entry.costUSD) else {
                // Provider-specific by design: Codex and Cursor can omit prices on some model/day rows.
                let isKnownUnpriced = entry.hasOnlyIncompleteRequests ||
                    Self.isUnmeteredCodexForkDay(entry, input: input) ||
                    Self.hasExplicitlyUnpriceableLedgerCost(input.provider, entry) ||
                    (input.snapshot.costProvenance == .listPriceEstimate
                        && (entry.unpricedRequestCount ?? 0) > 0)
                guard isKnownUnpriced,
                      input.snapshot.historyCoverageIsEstablished || input.snapshot.historyScanIsPartial
                else { return false }
                continue
            }
            dailyTotal += cost
            guard dailyTotal.isFinite else { return false }
        }
        return self.costsMatch(aggregate, dailyTotal)
    }

    private static func hasCompleteTokenHistory(
        _ input: ProviderInput,
        displayCalendar: Calendar) -> Bool
    {
        guard let aggregate = nonnegative(input.snapshot.last30DaysTokens) else { return false }
        let coverage = Self.sourceCoverageInterval(input: input, displayCalendar: displayCalendar)
        var dailyTotal = 0
        for entry in input.snapshot.daily {
            guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: displayCalendar) else {
                guard Self.hasProvenZeroTokens(entry) else { return false }
                continue
            }
            guard coverage.contains(day) else { continue }
            guard let tokens = nonnegative(entry.totalTokens) else {
                if entry.hasOnlyIncompleteRequests || Self.isUnmeteredCodexForkDay(entry, input: input) { continue }
                return false
            }
            let addition = dailyTotal.addingReportingOverflow(tokens)
            guard !addition.overflow else { return false }
            dailyTotal = addition.partialValue
        }
        return aggregate == dailyTotal
    }

    private static func hasCompleteRequestHistory(
        _ input: ProviderInput,
        displayCalendar: Calendar) -> Bool
    {
        guard input.snapshot.historyCoverageIsEstablished else { return false }
        let coverage = Self.sourceCoverageInterval(input: input, displayCalendar: displayCalendar)
        var dailyTotal = 0
        for entry in input.snapshot.daily {
            guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: displayCalendar) else {
                guard Self.nonnegative(entry.requestCount) == 0 else { return false }
                continue
            }
            guard coverage.contains(day) else { continue }
            guard let requests = Self.nonnegative(entry.requestCount) else { return false }
            let addition = dailyTotal.addingReportingOverflow(requests)
            guard !addition.overflow else { return false }
            dailyTotal = addition.partialValue
        }
        guard let aggregate = input.snapshot.last30DaysRequests else { return true }
        return Self.nonnegative(aggregate) == dailyTotal
    }

    private static func dailySummaries(
        summaries: [InputSummary],
        calendar: Calendar) -> [DailySummary]
    {
        guard summaries.contains(where: { $0.totalCost != nil || !$0.entries.isEmpty }),
              let coverage = commonCoverageInterval(summaries: summaries)
        else { return [] }

        let indexed = summaries.map { (summary: $0, entries: Dictionary(grouping: $0.entries, by: \.day)) }
        var result: [DailySummary] = []
        var day = coverage.lowerBound
        while day <= coverage.upperBound {
            let providerRows = indexed.map {
                Self.dailyProviderRow(summary: $0.summary, entries: $0.entries[day] ?? [])
            }
            let totalCost = Self.knownCostSum(providerRows.map(\.totalCost))

            let sortedRows = providerRows.enumerated().sorted { lhs, rhs in
                switch (lhs.element.totalCost, rhs.element.totalCost) {
                case let (left?, right?) where left != right: return left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
            // Request totals keep every known count. A source that cannot count requests marks the
            // day as a lower bound instead of erasing the counts from the other sources.
            result.append(DailySummary(
                day: day,
                providers: sortedRows,
                totalTokens: Self.completeIntSum(providerRows.map(\.totalTokens)),
                requestCount: Self.knownIntSum(providerRows.map(\.requestCount)),
                totalCost: totalCost))
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
            day = calendar.startOfDay(for: nextDay)
        }
        return result
    }

    private static func dailyProviderRow(summary: InputSummary, entries: [WindowEntry]) -> DailyProviderRow {
        let costs = entries.map {
            Self.validCost($0.entry.costUSD).map { $0 * summary.costMultiplier }
        }
        // A day with no row is a proven zero only when the scan covered it; a truncated scan
        // leaves it unknown.
        let emptyCost: Double? = summary.historyScanIsPartial
            || (summary.entries.isEmpty && summary.totalCost == nil && summary.totalTokens != 0) ? nil : 0
        let totalCost = summary.hasInvalidCostHistory ? nil : entries.isEmpty ? emptyCost : Self.completeCostSum(costs)

        return DailyProviderRow(
            incompleteRequestCount: CostUsageIncompleteRequests.sum(entries.map(\.entry.incompleteRequestCount)),
            costIsLowerBound: entries.contains { ($0.entry.unpricedRequestCount ?? 0) > 0 }
                || summary.historyScanIsPartial,
            countsAreLowerBound: summary.historyScanIsPartial,
            sourceID: summary.input.id,
            provider: summary.input.provider,
            displayName: summary.input.displayName,
            totalTokens: Self.dailyIntegerTotal(
                entries: entries,
                isComplete: summary.hasCompleteTokenHistory,
                scanIsPartial: summary.historyScanIsPartial,
                value: \.totalTokens),
            requestCount: Self.dailyIntegerTotal(
                entries: entries,
                isComplete: summary.hasCompleteRequestHistory,
                scanIsPartial: summary.historyScanIsPartial,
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

    private static func dailyPoints(summaries: [InputSummary]) -> [DailyPoint] {
        var aggregates: [DailyKey: DailyAccumulator] = [:]
        for summary in summaries where !summary.hasInvalidCostHistory {
            let input = summary.input
            for windowEntry in summary.entries {
                let day = windowEntry.day
                let entry = windowEntry.entry
                let key = DailyKey(day: day, sourceID: input.id)
                var aggregate = aggregates[key] ?? DailyAccumulator(
                    provider: input.provider,
                    providerName: input.displayName,
                    cost: 0)
                if let cost = Self.validCost(entry.costUSD).map({ $0 * summary.costMultiplier }) {
                    aggregate.cost = Self.add(cost, to: aggregate.cost, overflowed: &aggregate.overflowed)
                } else {
                    aggregate.invalid = true
                }
                aggregates[key] = aggregate
            }
        }

        let byDay = Dictionary(grouping: aggregates, by: { $0.key.day })
        return byDay.keys.sorted().flatMap { day -> [DailyPoint] in
            let rows = (byDay[day] ?? [])
                .filter { !$0.value.invalid && !$0.value.overflowed && $0.value.cost != nil }
                .sorted { $0.key.sourceID < $1.key.sourceID }
            guard let total = Self.completeCostSum(rows.map(\.value.cost)), total.isFinite else { return [] }
            var cursor = 0.0
            var points: [DailyPoint] = []
            for (key, value) in rows {
                guard let cost = value.cost else { return [] }
                let start = cursor
                cursor += cost
                points.append(DailyPoint(
                    sourceID: key.sourceID,
                    provider: value.provider,
                    providerName: value.providerName,
                    day: day,
                    cost: cost,
                    stackStart: start,
                    stackEnd: cursor))
            }
            return points
        }
    }

    private static func tokenActivity(
        inputs: [ProviderInput],
        now: Date,
        calendar: Calendar) -> [TokenActivityPoint]
    {
        guard !inputs.isEmpty else { return [] }
        let bounds = Self.bounds(days: Self.tokenActivityDayCount, now: now, calendar: calendar)
        let summaries = inputs.map {
            Self.tokenActivityInputSummary(input: $0, bounds: bounds, calendar: calendar)
        }
        return (0..<Self.tokenActivityDayCount).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: bounds.lowerBound) else {
                return nil
            }
            let day = calendar.startOfDay(for: date)
            var total = 0
            var scannedContributors = 0
            var hasUnresolvedScannedProvider = false
            for summary in summaries {
                guard summary.scanned(day) else { continue }
                scannedContributors += 1
                guard let tokens = summary.tokens(on: day) else {
                    hasUnresolvedScannedProvider = true
                    continue
                }
                let addition = total.addingReportingOverflow(tokens)
                total = addition.overflow ? Int.max : addition.partialValue
            }
            guard scannedContributors > 0 else {
                return TokenActivityPoint(day: day, totalTokens: nil, isScanned: false)
            }
            if hasUnresolvedScannedProvider {
                return TokenActivityPoint(day: day, totalTokens: nil, isScanned: true)
            }
            return TokenActivityPoint(day: day, totalTokens: total, isScanned: true)
        }
    }

    private static func tokenActivityInputSummary(
        input: ProviderInput,
        bounds: ClosedRange<Date>,
        calendar: Calendar) -> TokenActivityInputSummary
    {
        let coveredInterval = Self.tokenActivityCoverageInterval(
            input: input,
            bounds: bounds,
            displayCalendar: calendar)
        var totalsByDay: [Date: Int] = [:]
        var invalidDays: Set<Date> = []
        var hasUnplacedTokens = false
        for entry in input.tokenActivityCache?.daily ?? input.snapshot.daily {
            guard let day = Self.day(entry.date, provider: input.provider, displayCalendar: calendar) else {
                hasUnplacedTokens = hasUnplacedTokens || !Self.hasProvenZeroTokens(entry)
                continue
            }
            guard coveredInterval?.contains(day) == true else { continue }
            // Heatmap coverage requires complete days; detailed daily/model rows retain known subtotals.
            guard entry.incompleteRequestCount == 0, let tokens = Self.nonnegative(entry.totalTokens) else {
                invalidDays.insert(day)
                continue
            }
            guard !invalidDays.contains(day) else { continue }
            let addition = (totalsByDay[day] ?? 0).addingReportingOverflow(tokens)
            if addition.overflow {
                totalsByDay.removeValue(forKey: day)
                invalidDays.insert(day)
            } else {
                totalsByDay[day] = addition.partialValue
            }
        }

        let hasCompleteHistory = input.tokenActivityCache != nil
            || Self.hasCompleteTokenHistory(input, displayCalendar: calendar)
        let aggregateIsInconsistent = input.tokenActivityCache == nil
            && input.snapshot.last30DaysTokens != nil
            && !hasCompleteHistory
        return TokenActivityInputSummary(
            coveredInterval: coveredInterval,
            totalsByDay: totalsByDay,
            invalidDays: invalidDays,
            hasCompleteHistory: hasCompleteHistory,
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
                displayCalendar: displayCalendar)
        else { return nil }
        let overlapStart = max(bounds.lowerBound, start)
        let overlapEnd = min(bounds.upperBound, end)
        return overlapStart <= overlapEnd ? overlapStart...overlapEnd : nil
    }

    private static func bounds(days: Int, now: Date, calendar: Calendar) -> ClosedRange<Date> {
        CostReportingPeriod.rolling(days: days).bounds(now: now, calendar: calendar)
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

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
        let overlapStart = max(bounds.lowerBound, sourceCoverage.lowerBound)
        let overlapEnd = min(bounds.upperBound, sourceCoverage.upperBound)
        guard overlapStart <= overlapEnd else { return nil }
        return overlapStart...overlapEnd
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
        guard let first = summaries.first?.coveredInterval else { return nil }
        var intersection = first
        for summary in summaries.dropFirst() {
            guard let interval = summary.coveredInterval else { return nil }
            let start = max(intersection.lowerBound, interval.lowerBound)
            let end = min(intersection.upperBound, interval.upperBound)
            guard start <= end else { return nil }
            intersection = start...end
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
        guard parts.count == 3,
              let year = Int(parts[0]),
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

    private static func knownCostSum(_ values: [Double?]) -> Double? {
        self.safeCostSum(values.compactMap(\.self))
    }

    private static func safeIntSum(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        return CheckedSum.integers(values)
    }

    private static func completeIntSum(_ values: [Int?]) -> Int? {
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        return self.safeIntSum(values.compactMap(\.self))
    }

    private static func knownIntSum(_ values: [Int?]) -> Int? {
        self.safeIntSum(values.compactMap(\.self))
    }

    static func add(_ value: Int, to current: Int?, overflowed: inout Bool) -> Int? {
        guard !overflowed, let current else { return nil }
        let addition = current.addingReportingOverflow(value)
        if addition.overflow {
            overflowed = true
            return nil
        }
        return addition.partialValue
    }

    static func add(_ value: Double, to current: Double?, overflowed: inout Bool) -> Double? {
        guard !overflowed, let current else { return nil }
        let result = current + value
        guard result.isFinite else {
            overflowed = true
            return nil
        }
        return result
    }

    static func sessionRows(
        summaries: [InputSummary],
        bounds: ClosedRange<Date>,
        calendar: Calendar,
        selectedDay: Date? = nil) -> [SessionRow]
    {
        let rows = summaries.flatMap { summary -> [SessionRow] in
            let reportingRange = SessionUsagePresentation.toolActivityRange(
                snapshot: summary.input.snapshot, calendar: calendar)
            return summary.input.snapshot.sessions.compactMap { session -> SessionRow? in
                let day = calendar.startOfDay(for: session.lastActivity)
                // Provider-specific by design: only the native Codex ledger has validated turn timing.
                let nativeSamples = summary.input.provider == .codex && summary.input.sourceKind == .native
                    ? session.turnPerformanceSamples : []
                let performanceSamples = nativeSamples.filter {
                    let completionDay = calendar.startOfDay(for: $0.completedAt)
                    return bounds.contains(completionDay) &&
                        (selectedDay == nil || completionDay == selectedDay)
                }
                guard bounds.contains(day) || !performanceSamples.isEmpty else { return nil }
                let modelName = session.modelBreakdowns.max {
                    ($0.totalTokens ?? 0) < ($1.totalTokens ?? 0)
                }?.modelName
                return SessionRow(
                    id: "\(summary.input.id):\(session.sessionID)",
                    rank: 0,
                    sessionID: session.sessionID,
                    sourceID: summary.input.id,
                    provider: summary.input.provider,
                    title: session.title,
                    projectName: session.projectName,
                    projectPath: session.projectPath,
                    lastActivity: session.lastActivity,
                    totalTokens: session.totalTokens,
                    totalCost: session.costUSD.map { $0 * summary.costMultiplier },
                    modelName: modelName,
                    turnPerformance: CostUsageTurnPerformanceSummary(samples: performanceSamples),
                    // Provider-specific by design: Only native Codex logs supply owned item_completed tool records.
                    toolActivitySource: summary.input.provider == .codex && summary.input.sourceKind == .native
                        ? session.toolActivitySource : nil,
                    usage: session.withInspectionMetadata(
                        toolActivitySource: summary.input.provider == .codex && summary.input.sourceKind == .native
                            ? session.toolActivitySource : nil,
                        turnPerformanceSamples: nativeSamples),
                    sourceName: summary.input.displayName,
                    costMultiplier: summary.costMultiplier,
                    reportingRange: reportingRange,
                    reportingPeriod: summary.input.snapshot.reportingPeriod)
            }
        }
        .sorted(by: Self.sessionOrder)
        return rows.enumerated().map { rank, row in
            var ranked = row
            ranked.rank = rank + 1
            return ranked
        }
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

    private static func hourlyPoints(
        summaries: [InputSummary],
        selectedDay: Date?,
        bounds: ClosedRange<Date>,
        calendar: Calendar) -> [HourlyPoint]
    {
        var aggregates: [DailyKey: DailyAccumulator] = [:]
        for summary in summaries where !summary.hasInvalidCostHistory {
            let input = summary.input
            for entry in input.snapshot.hourly {
                let hourDay = calendar.startOfDay(for: entry.hour)
                guard bounds.contains(hourDay) else { continue }
                if let selectedDay, !calendar.isDate(entry.hour, inSameDayAs: selectedDay) {
                    continue
                }
                let key = DailyKey(day: entry.hour, sourceID: input.id)
                var aggregate = aggregates[key] ?? DailyAccumulator(
                    provider: input.provider,
                    providerName: input.displayName,
                    cost: 0)
                if let cost = Self.validCost(entry.costUSD).map({ $0 * summary.costMultiplier }) {
                    aggregate.cost = Self.add(cost, to: aggregate.cost, overflowed: &aggregate.overflowed)
                } else {
                    aggregate.invalid = true
                }
                aggregates[key] = aggregate
            }
        }

        let byHour = Dictionary(grouping: aggregates, by: { $0.key.day })
        return byHour.keys.sorted().flatMap { hour -> [HourlyPoint] in
            let rows = (byHour[hour] ?? [])
                .filter { !$0.value.invalid && !$0.value.overflowed && $0.value.cost != nil }
                .sorted { $0.key.sourceID < $1.key.sourceID }
            guard let total = Self.completeCostSum(rows.map(\.value.cost)), total.isFinite else { return [] }
            var cursor = 0.0
            var points: [HourlyPoint] = []
            for (key, value) in rows {
                guard let cost = value.cost else { return [] }
                let start = cursor
                cursor += cost
                points.append(HourlyPoint(
                    sourceID: key.sourceID,
                    provider: value.provider,
                    providerName: value.providerName,
                    hour: hour,
                    cost: cost,
                    stackStart: start,
                    stackEnd: cursor))
            }
            return points
        }
    }
}

extension SpendDashboardModel.CurrencyGroup {
    var incompleteRequestCount: Int {
        CostUsageIncompleteRequests.sum(self.providers.map(\.incompleteRequestCount))
    }

    var pricedProviderCount: Int {
        self.providers.count { $0.totalCost != nil }
    }

    var hasPartialCost: Bool {
        if self.incompleteRequestCount > 0 { return true }
        if self.providers.contains(where: \.costIsLowerBound) { return true }
        let values = self.providers.map(\.totalCost)
        return values.contains { $0 != nil } && values.contains { $0 == nil }
    }

    var hasPartialTokens: Bool {
        if self.incompleteRequestCount > 0 { return true }
        if self.providers.contains(where: \.tokensAreLowerBound) { return true }
        let values = self.providers.map(\.totalTokens)
        return values.contains { $0 != nil } && values.contains { $0 == nil }
    }

    /// Distinguishes "one subscription of several has no price" from "this subscription's own spend
    /// is a floor", so the caption never reports `1 of 1 subscriptions have spend`.
    var hasUnpricedProviders: Bool {
        self.pricedProviderCount < self.providers.count
    }
}
