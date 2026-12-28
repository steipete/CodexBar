import Foundation

extension CostUsageScanner {
    struct CodexDayModelKey: Hashable {
        let day: String
        let model: String
    }

    struct CodexCanonicalPricingRows {
        let rows: [CodexUsageRow]
        let unresolvedGroups: Set<CodexDayModelKey>
        let acceptedGroups: Set<CodexDayModelKey>
    }

    struct CodexPricingModeEvidence {
        let mismatchGroups: Set<CodexDayModelKey>
        let priorityGroups: Set<CodexDayModelKey>
    }

    static func codexExcessPricingRowGroups(_ usage: CostUsageFileUsage) -> Set<CodexDayModelKey> {
        Set(self.codexRowGroups(usage).compactMap { key, group in
            group.tokens.map { !$0.exceeds(.init(packed: usage.days[key.day]?[key.model])) } == true ? nil : key
        })
    }

    static func codexCanonicalPricingRows(_ usage: CostUsageFileUsage) -> CodexCanonicalPricingRows {
        let groups = self.codexRowGroups(usage)
        var unresolvedGroups = Set<CodexDayModelKey>()
        var acceptedGroups = Set<CodexDayModelKey>()
        for (day, models) in usage.days {
            for (model, packed) in models {
                let key = CodexDayModelKey(day: day, model: model)
                let target = CodexRowTokenTotals(packed: packed)
                let group = groups[key] ?? CodexRowGroup()
                // Matching a suffix to aggregate tokens cannot establish the original request boundaries.
                if group.tokens == nil || (target != .init() && (group.tokens != target || group.startsWithCost)) {
                    unresolvedGroups.insert(key)
                } else if target != .init() {
                    acceptedGroups.insert(key)
                }
            }
        }
        let rows = usage.codexRequests?.requiredRows ?? []
        return CodexCanonicalPricingRows(
            rows: groups.keys.allSatisfy(acceptedGroups.contains) ? rows : rows.filter {
                acceptedGroups.contains(CodexDayModelKey(day: $0.day, model: $0.model))
            },
            unresolvedGroups: unresolvedGroups,
            acceptedGroups: acceptedGroups)
    }

    /// Adds up a session's rows without copying them into groups. Consecutive rows nearly always share theirs.
    private static func codexRowGroups(_ usage: CostUsageFileUsage) -> [CodexDayModelKey: CodexRowGroup] {
        var groups: [CodexDayModelKey: CodexRowGroup] = [:]
        var current: CodexDayModelKey?
        var group = CodexRowGroup()
        for row in usage.codexRequests?.requiredRows ?? [] {
            if row.day != current?.day || row.model != current?.model {
                if let current { groups[current] = group }
                let key = CodexDayModelKey(day: row.day, model: row.model)
                group = groups[key] ?? CodexRowGroup()
                current = key
            }
            group.add(row)
        }
        if let current { groups[current] = group }
        return groups
    }

    static func codexPricingModeEvidence(
        usage: CostUsageFileUsage,
        reconciledRows: [CodexUsageRow],
        range: CostUsageDayRange,
        priorityTurns: [String: CodexPriorityTurnMetadata]) -> CodexPricingModeEvidence
    {
        let reconciledModeTokens = self.codexModeTokenMaps(
            rows: reconciledRows,
            range: range,
            priorityTurns: priorityTurns)
        // The persisted maps are derived from the rows' own `pricingMode`, while the report also
        // consults the trace database. A turn the trace reports as priority after its rows were
        // persisted as standard is a tier-classification difference, not a row-ownership problem,
        // so retention is judged against both splits and only a group that matches neither counts
        // as mismatched. A wrongly retained row set still fails both, because the persisted totals
        // are canonical for the file and neither classification changes how many tokens the rows carry.
        let retainedModeTokens = priorityTurns.isEmpty ? reconciledModeTokens : self.codexModeTokenMaps(
            rows: reconciledRows,
            range: range,
            priorityTurns: [:])
        var mismatchGroups = Set<CodexDayModelKey>()
        var priorityGroups = Set<CodexDayModelKey>()
        for (day, models) in usage.days {
            for (model, packed) in models {
                let persistedStandard = usage.codexStandardTokens?[day]?[model]
                let persistedPriority = usage.codexPriorityTokens?[day]?[model]
                guard persistedStandard != nil || persistedPriority != nil else { continue }
                let (persistedModeTotal, modeOverflow) = max(0, persistedStandard ?? 0)
                    .addingReportingOverflow(max(0, persistedPriority ?? 0))
                let (canonicalTotal, canonicalOverflow) = max(0, packed[safe: 0] ?? 0)
                    .addingReportingOverflow(max(0, packed[safe: 2] ?? 0))
                let key = CodexDayModelKey(day: day, model: model)
                guard !modeOverflow, !canonicalOverflow else {
                    mismatchGroups.insert(key)
                    continue
                }
                // Copied fork prefixes can stale these legacy maps too. Only a map that is
                // independently canonical for its file may constrain retained row ownership.
                guard persistedModeTotal == canonicalTotal else { continue }
                let expectedStandard = max(0, persistedStandard ?? 0)
                let expectedPriority = max(0, persistedPriority ?? 0)
                let matchesReconciled = (reconciledModeTokens.standard?[day]?[model] ?? 0) == expectedStandard
                    && (reconciledModeTokens.priority?[day]?[model] ?? 0) == expectedPriority
                let matchesRetained = (retainedModeTokens.standard?[day]?[model] ?? 0) == expectedStandard
                    && (retainedModeTokens.priority?[day]?[model] ?? 0) == expectedPriority
                if !matchesReconciled, !matchesRetained {
                    mismatchGroups.insert(key)
                }
            }
        }
        for (day, models) in usage.codexPriorityTokens ?? [:] {
            for (model, tokens) in models where tokens > 0 {
                priorityGroups.insert(CodexDayModelKey(day: day, model: model))
            }
        }
        for row in usage.codexRequests?.requiredRows ?? []
            where row.pricingMode == "priority" || row.pricingMode == "ultrafast"
            || row.turnID.flatMap({ priorityTurns[$0] }) != nil
        {
            priorityGroups.insert(CodexDayModelKey(day: row.day, model: row.model))
        }
        return CodexPricingModeEvidence(mismatchGroups: mismatchGroups, priorityGroups: priorityGroups)
    }

    private struct CodexRowTokenTotals: Equatable {
        var input = 0
        var cached = 0
        var output = 0

        init() {}

        init(packed: [Int]?) {
            self.input = max(0, packed?[safe: 0] ?? 0)
            self.cached = max(0, packed?[safe: 1] ?? 0)
            self.output = max(0, packed?[safe: 2] ?? 0)
        }

        /// Nil on overflow.
        func adding(_ row: CodexUsageRow) -> Self? {
            let input = self.input.addingReportingOverflow(max(0, row.input))
            let cached = self.cached.addingReportingOverflow(max(0, row.cached))
            let output = self.output.addingReportingOverflow(max(0, row.output))
            guard !input.overflow, !cached.overflow, !output.overflow else { return nil }
            var sum = Self()
            sum.input = input.partialValue
            sum.cached = cached.partialValue
            sum.output = output.partialValue
            return sum
        }

        func exceeds(_ other: Self) -> Bool {
            self.input > other.input || self.cached > other.cached || self.output > other.output
        }
    }

    /// The rows of one session with the same day and model.
    private struct CodexRowGroup {
        /// Nil once the sum overflowed.
        private(set) var tokens: CodexRowTokenTotals? = CodexRowTokenTotals()
        /// A cost ahead of the first tokens belongs to a request that is missing here.
        private(set) var startsWithCost = false
        private var hasTokens = false

        mutating func add(_ row: CodexUsageRow) {
            if row.input > 0 || row.cached > 0 || row.output > 0 {
                self.hasTokens = true
            } else if !self.hasTokens, (row.knownCostNanos ?? 0) != 0 {
                self.startsWithCost = true
            }
            self.tokens = self.tokens?.adding(row)
        }
    }
}

extension CostUsageScanner.CodexReportSums {
    /// Keep file evidence separate. One ambiguous group can affect a project's cost without changing
    /// the price shown for an independently owned session.
    mutating func include(_ file: Self) {
        self.unresolvedRowGroups.formUnion(file.unresolvedRowGroups)
        self.modeOwnershipMismatchGroups.formUnion(file.modeOwnershipMismatchGroups)
        self.requestPricingEvidenceGroups.formUnion(file.requestPricingEvidenceGroups)
        self.incompletePricingEvidenceGroups.formUnion(file.incompletePricingEvidenceGroups)
        self.authoritativeCostEvidenceGroups.formUnion(file.authoritativeCostEvidenceGroups)
        for (key, added) in file.groups {
            if let known = self.groups.index(forKey: key) {
                self.groups.values[known].merge(added)
            } else {
                self.groups[key] = added
            }
        }
    }
}

extension CostUsageScanner.CodexReportPricing {
    /// Adds up one session. The sums, not its rows, go into the reports.
    func sums(
        _ usage: CostUsageFileUsage,
        range: CostUsageScanner.CostUsageDayRange,
        keeping detail: CostUsageScanner.CodexReportDetail) -> CostUsageScanner.CodexReportSums
    {
        #if DEBUG
        CostUsageStoreTestHooks.current.readWorkRecorder?.recordReportFile()
        #endif
        var result = CostUsageScanner.CodexReportSums()
        result.hasBilledTokens = CostUsageScanner.codexFileHasBilledTokens(usage)
        var usage = usage
        if CostUsageScanner.needsCodexPricingMetadata(usage, range: range) {
            usage = CostUsageScanner.codexFileUsageWithPricingMetadata(
                usage, range: range, priorityTurns: self.priorityTurns)
        }
        let reconciled = CostUsageScanner.codexCanonicalPricingRows(usage)
        result.unresolvedRowGroups = reconciled.unresolvedGroups
        let mode = CostUsageScanner.codexPricingModeEvidence(
            usage: usage, reconciledRows: reconciled.rows, range: range, priorityTurns: self.priorityTurns)
        result.modeOwnershipMismatchGroups = mode.mismatchGroups
        result.requestPricingEvidenceGroups = mode.priorityGroups

        var groups: [CodexReportGroupBuilder] = []
        var indexes: [CostUsageScanner.CodexDayModelKey: Int] = [:]
        var current: Int?
        var hour: DateInterval?
        for row in usage.codexRequests?.requiredRows ?? [] {
            // Consecutive requests nearly always share their day and model.
            if current.map({ groups[$0].key.day != row.day || groups[$0].key.model != row.model }) ?? true {
                let key = CostUsageScanner.CodexDayModelKey(day: row.day, model: row.model)
                current = indexes[key]
                if current == nil {
                    let needsTimeline = detail != .timeline || row.day >= range.quotaSlicesSinceKey
                    current = groups.count
                    indexes[key] = groups.count
                    groups.append(CodexReportGroupBuilder(
                        key: key,
                        isReported: range.contains(row.day)
                            && OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: row.model),
                        // Rejected rows still supply the evidence below.
                        isAccepted: reconciled.acceptedGroups.contains(key),
                        detail: needsTimeline ? detail : .sums,
                        hasCreatorAccount: usage.codexSession?.hasCreatorAccount == true))
                }
            }
            guard let current, groups[current].isReported else { continue }
            var start: Date?
            if let timestamp = CostUsageScanner.date(fromUnixMs: row.timestampUnixMs) {
                if hour.map({ timestamp < $0.start || timestamp >= $0.end }) ?? true {
                    hour = range.calendar.dateInterval(of: .hour, for: timestamp)
                }
                start = hour?.start ?? timestamp
            }
            groups[current].add(row, hour: start, pricing: self)
        }
        for builder in groups where builder.isReported {
            if builder.hasVendorCost { result.authoritativeCostEvidenceGroups.insert(builder.key) }
            if builder.hasRequestPricing { result.requestPricingEvidenceGroups.insert(builder.key) }
            if builder.hasIncompletePricing { result.incompletePricingEvidenceGroups.insert(builder.key) }
            if builder.isAccepted { result.groups[builder.key] = builder.finished() }
        }
        return result
    }
}

extension CostUsageScanner.CodexReportPricing {
    /// Only report copies can be free. A saved vendor price or an explicit gap takes precedence.
    func includesAutoReview(_ row: CostUsageScanner.CodexUsageRow) -> Bool {
        row.knownCostNanos == nil && row.eventIndex != nil && (row.unpricedTokens ?? 0) <= 0
            && CostUsageScanner.codexAutoReviewIsIncludedInPlan(
                model: row.model, timestampUnixMs: row.timestampUnixMs, hasCreatorAccount: true)
            && self.customPricing.rates(
                providerID: CostUsagePricing.codexModelsDevProviderID,
                model: CostUsageScanner.codexPricedModel(for: row, priorityTurns: self.priorityTurns)) == nil
    }
}

/// The requests of one session to one model on one day while they are read.
private struct CodexReportGroupBuilder {
    let key: CostUsageScanner.CodexDayModelKey
    let isReported: Bool
    let isAccepted: Bool
    let detail: CostUsageScanner.CodexReportDetail
    let hasCreatorAccount: Bool
    private(set) var hasVendorCost = false
    private(set) var hasRequestPricing = false
    private(set) var hasIncompletePricing = false
    private var group = CostUsageScanner.CodexReportGroup()
    private var requests: [CostUsageScanner.CodexReportRequest] = []
    private var rows: [CostUsageScanner.CodexUsageRow] = []

    init(
        key: CostUsageScanner.CodexDayModelKey,
        isReported: Bool,
        isAccepted: Bool,
        detail: CostUsageScanner.CodexReportDetail,
        hasCreatorAccount: Bool)
    {
        self.key = key
        self.isReported = isReported
        self.isAccepted = isAccepted
        self.detail = detail
        // Only one model is ever free, so other sessions need no look at each request.
        self.hasCreatorAccount = hasCreatorAccount && CostUsageScanner.codexAutoReviewIsIncludedInPlan(
            model: key.model, timestampUnixMs: .max, hasCreatorAccount: true)
    }

    mutating func add(
        _ row: CostUsageScanner.CodexUsageRow,
        hour: Date?,
        pricing: CostUsageScanner.CodexReportPricing)
    {
        var row = row
        let isMarkedUnpriced = (row.unpricedTokens ?? 0) > 0
        if self.hasCreatorAccount, pricing.includesAutoReview(row) {
            row.isIncludedInPlan = true
        }
        let isIncluded = row.isIncludedInPlan == true
        self.hasVendorCost = self.hasVendorCost || row.knownCostNanos != nil
        self.hasRequestPricing = self.hasRequestPricing || isIncluded
            || (row.pricingModel != nil && row.pricingModel != row.model)
        let rates = CostUsageScanner.codexRowRates(
            for: row,
            priorityTurns: pricing.priorityTurns,
            modelsDevCatalog: pricing.modelsDevCatalog,
            modelsDevCacheRoot: pricing.modelsDevCacheRoot,
            customPricing: pricing.customPricing,
            pricingResolver: pricing.pricingResolver)
        let cost = CostUsageScanner.codexResolvedCostUSD(for: row, rates: rates)
        self.hasIncompletePricing = self.hasIncompletePricing || isMarkedUnpriced
            || (cost == nil && (row.input > 0 || row.cached > 0 || row.output > 0))
        // Reconciliation accepts whole groups only.
        guard self.isAccepted else { return }
        self.group.add(
            row,
            cost: cost,
            savings: CostUsageScanner.codexCacheSavings(row: row, rates: rates),
            isPriority: row.pricingMode == "priority" || row.turnID.flatMap { pricing.priorityTurns[$0] } != nil)

        // Estimated prices require a stable request boundary. A vendor amount (including zero) does not.
        let hasStableBoundary = hour != nil && (row.eventIndex != nil || (row.input == 0 && row.output == 0))
        let basis: CostUsageScanner.CodexRequestBasis = if row.knownCostNanos != nil || isMarkedUnpriced {
            .settled
        } else if isIncluded {
            .included
        } else {
            hasStableBoundary ? .estimated : .settled
        }
        let request = CostUsageScanner.CodexReportRequest(
            timestampUnixMs: row.timestampUnixMs,
            input: row.input,
            output: row.output,
            cost: row.knownCostNanos != nil || basis != .settled ? cost : nil,
            basis: basis,
            isComplete: !isMarkedUnpriced)
        if let hour { self.group.add(request, hour: hour) }
        if self.detail != .sums { self.requests.append(request) }
        if self.detail == .rows { self.rows.append(row) }
    }

    func finished() -> CostUsageScanner.CodexReportGroup {
        var group = self.group
        group.keep(self.requests, rows: self.rows)
        return group
    }
}
