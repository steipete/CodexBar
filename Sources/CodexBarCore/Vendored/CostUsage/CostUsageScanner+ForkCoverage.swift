import Foundation

extension CostUsageScanner {
    static func canResumeCodexForkAccounting(
        _ cached: CostUsageFileUsage,
        context: CodexFileScanContext) throws -> Bool
    {
        guard let parentID = cached.forkedFromId,
              let saved = cached.codexForkAccountingState,
              !saved.metadata.isSubagentThread,
              saved.metadata.sessionId == cached.sessionId,
              saved.metadata.forkedFromId == parentID,
              let dependency = cached.forkBaselineDependencyKey
        else { return false }
        return try dependency == context.resources.inheritedResolver.currentDependencyKey(for: parentID)
    }

    /// Missing-parent forks stay out of priced totals. Count them as unmetered so Spend
    /// coverage can show the gap instead of silently dropping the session.
    static func unresolvedForkUnmeteredCounts(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        sessions: [String: CodexReportSums]? = nil) -> [String: Int]
    {
        var counts: [String: Int] = [:]
        for (path, usage) in cache.files {
            guard self.isUnresolvedMissingParentFork(usage),
                  !(sessions?[path]?.hasBilledTokens ?? self.codexFileHasBilledTokens(usage))
            else { continue }
            guard let dayKey = self.codexForkDay(
                session: usage.codexSession, mtimeUnixMs: usage.mtimeUnixMs, calendar: range.calendar),
                range.contains(dayKey)
            else { continue }
            counts[dayKey, default: 0] += 1
        }
        return counts
    }

    static func codexForkDay(
        session: CostUsageCodexSessionMetadata?, mtimeUnixMs: Int64, calendar: Calendar) -> String?
    {
        let unixMs = session?.startedAtUnixMs ?? session?.latestActivityUnixMs ?? mtimeUnixMs
        guard unixMs > 0 else { return nil }
        return CostUsageDayRange.dayKey(
            from: Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000), calendar: calendar)
    }

    static func isUnresolvedMissingParentFork(_ usage: CostUsageFileUsage) -> Bool {
        usage.forkedFromId != nil
            && (usage.forkBaselineDependencyKey.map(self.codexDependencyIsMissing) ?? true)
    }

    static func codexDependencyIsMissing(_ key: String) -> Bool {
        key.hasPrefix("missing|") || key.contains("|inherited|missing|")
    }

    static func codexFileHasBilledTokens(_ usage: CostUsageFileUsage) -> Bool {
        if (usage.codexRequests?.requiredRows ?? [])
            .contains(where: { $0.input > 0 || $0.cached > 0 || $0.output > 0 })
        {
            return true
        }
        return usage.days.values.contains { models in
            models.values.contains { packed in packed.contains { $0 > 0 } }
        }
    }

    /// What reports need from one session, or from all sessions they combine.
    struct CodexReportSums {
        var groups: [CodexDayModelKey: CodexReportGroup] = [:]
        var unresolvedRowGroups = Set<CodexDayModelKey>()
        var modeOwnershipMismatchGroups = Set<CodexDayModelKey>()
        var requestPricingEvidenceGroups = Set<CodexDayModelKey>()
        var incompletePricingEvidenceGroups = Set<CodexDayModelKey>()
        var authoritativeCostEvidenceGroups = Set<CodexDayModelKey>()
        var turnPerformance: [CostUsageTurnPerformanceSample] = []
        var hasBilledTokens = false
    }

    struct CodexReportPricing {
        let priorityTurns: [String: CodexPriorityTurnMetadata]
        let modelsDevCatalog: ModelsDevCatalog
        let modelsDevCacheRoot: URL?
        let customPricing: CostUsageCustomPricing
        let pricingResolver: CostUsagePricing.CodexResolver
    }

    static func unmeteredForkReportEntry(day: String, unmetered: Int) -> CostUsageDailyReport.Entry? {
        guard unmetered > 0 else { return nil }
        return CostUsageDailyReport.Entry(
            date: day,
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: nil,
            costUSD: nil,
            modelsUsed: nil,
            modelBreakdowns: nil,
            unmeteredRequestCount: unmetered)
    }

    static func makeCodexBilledDayEntry(
        day: String,
        models: [String: [Int]],
        unmetered: Int,
        sums: CodexReportSums,
        pricing: CodexReportPricing) -> CostUsageDailyReport.Entry?
    {
        let modelNames = models.keys
            .filter { OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: $0) }
            .sorted()
        if modelNames.isEmpty {
            return Self.unmeteredForkReportEntry(day: day, unmetered: unmetered)
        }
        var dayInput = CostUsageDailyReport.OptionalCountAccumulator(0)
        var dayCacheRead = CostUsageDailyReport.OptionalCountAccumulator(0)
        var dayOutput = CostUsageDailyReport.OptionalCountAccumulator(0)
        var dayReasoning = CostUsageDailyReport.OptionalCountAccumulator(0)
        var breakdown: [CostUsageDailyReport.ModelBreakdown] = []
        var dayCost: Double = 0
        var dayCostSeen = false
        var cacheSavings = CostUsageCacheSavings()
        var dayPricedRequests = 0
        var dayUnpricedRequests = 0

        for model in modelNames {
            guard OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: model) else { continue }
            let packed = models[model] ?? [0, 0, 0]
            let input = packed[safe: 0] ?? 0
            let cached = packed[safe: 1] ?? 0
            let output = packed[safe: 2] ?? 0
            let totalTokens = CheckedSum.integers([input, output])
            let group = CodexDayModelKey(day: day, model: model)
            let requests = sums.groups[group]
            let rowCost = requests?.costs

            dayInput.add(input)
            dayCacheRead.add(cached)
            dayOutput.add(output)
            if let requests { dayReasoning.merge(requests.reasoning) }

            // A combined token counter can overflow while each source class and its supplied
            // monetary amount remain valid. Never replace authoritative dollars with repricing.
            let authoritativeOverflowCost = totalTokens == nil
                && requests?.vendorPricedTokens == .init(input: input, cached: cached, output: output)
            let rowsCoverGroup = !sums.unresolvedRowGroups.contains(group)
                && !sums.modeOwnershipMismatchGroups.contains(group)
                && (authoritativeOverflowCost
                    || totalTokens.map { rowCost?.coversGroup(canonicalTotalTokens: $0) == true } == true)
            if rowsCoverGroup {
                cacheSavings.merge(requests?.savings ?? .init())
            } else {
                cacheSavings.isPartial = true
            }
            let rowCostIsTrusted = rowsCoverGroup && rowCost?.hasIncompletePricing != true
            // Rows that cover the group but include unknown requests report the subtotal of the priced ones.
            let partialRowCost = rowsCoverGroup && !rowCostIsTrusted ? rowCost : nil
            let aggregateCost = sums.requestPricingEvidenceGroups.contains(group)
                || sums.incompletePricingEvidenceGroups.contains(group)
                || (sums.unresolvedRowGroups.contains(group)
                    && sums.authoritativeCostEvidenceGroups.contains(group))
                || rowCost?.hasIncompletePricing == true
                ? nil
                : CostUsagePricing.codexCostUSD(
                    aggregate: true,
                    model: model,
                    inputTokens: input,
                    cachedInputTokens: cached,
                    outputTokens: output,
                    modelsDevCatalog: pricing.modelsDevCatalog,
                    modelsDevCacheRoot: pricing.modelsDevCacheRoot,
                    customPricing: pricing.customPricing,
                    pricingResolver: pricing.pricingResolver)
            let cost = if rowCostIsTrusted {
                rowCost?.totalCostUSD ?? aggregateCost
            } else if let partialRowCost {
                partialRowCost.totalCostUSD
            } else {
                aggregateCost
            }
            if let partialRowCost {
                dayPricedRequests += partialRowCost.pricedRequestCount
                dayUnpricedRequests += partialRowCost.unpricedRequestCount
            } else if cost == nil, (totalTokens ?? 1) > 0 {
                dayUnpricedRequests += 1
            } else if cost != nil {
                dayPricedRequests += rowCostIsTrusted ? max(1, rowCost?.pricedRequestCount ?? 0) : 1
            }
            let hasModeSplit = rowCostIsTrusted && rowCost?.hasModeSplit == true
            breakdown.append(
                CostUsageDailyReport.ModelBreakdown(
                    modelName: model,
                    costUSD: cost,
                    totalTokens: totalTokens,
                    inputTokens: input,
                    outputTokens: output,
                    cacheReadTokens: cached > 0 ? cached : nil,
                    reasoningTokens: requests?.reasoning.value.flatMap { $0 > 0 ? $0 : nil },
                    standardCostUSD: hasModeSplit ? rowCost?.optionalStandardCostUSD : nil,
                    priorityCostUSD: hasModeSplit ? rowCost?.optionalPriorityCostUSD : nil,
                    standardTokens: hasModeSplit ? rowCost?.optionalStandardTokens : nil,
                    priorityTokens: hasModeSplit ? rowCost?.optionalPriorityTokens : nil))
            if let cost {
                dayCost += cost
                dayCostSeen = true
            }
        }

        var dayTokens = dayInput
        dayTokens.merge(dayOutput)
        let dayTotal = dayTokens.value
        let entryCost = dayCostSeen && dayCost.isFinite ? dayCost : nil
        var entry = CostUsageDailyReport.Entry(
            date: day,
            inputTokens: dayInput.value,
            outputTokens: dayOutput.value,
            cacheReadTokens: dayCacheRead.value.flatMap { $0 > 0 ? $0 : nil },
            reasoningTokens: dayReasoning.value.flatMap { $0 > 0 ? $0 : nil },
            totalTokens: dayTotal,
            costUSD: entryCost,
            modelsUsed: modelNames,
            modelBreakdowns: Self.sortedModelBreakdowns(breakdown),
            unpricedRequestCount: dayUnpricedRequests > 0
                ? dayUnpricedRequests
                : entryCost == nil && (dayTotal ?? 1) > 0 ? 1 : nil,
            unmeteredRequestCount: unmetered > 0 ? unmetered : nil,
            pricedRequestCount: dayUnpricedRequests > 0 && entryCost != nil ? dayPricedRequests : nil)
        cacheSavings.isPartial = cacheSavings.isPartial || unmetered > 0
        entry.cacheSavings = cacheSavings
        return entry
    }
}

extension CostUsageFileUsage {
    func touchesCodexScanWindow(
        sinceKey: String,
        untilKey: String,
        calendar: Calendar = CostUsageScanner.CostUsageDayRange.localGregorianCalendar()) -> Bool
    {
        if self.days.keys.contains(where: {
            CostUsageScanner.CostUsageDayRange.isInRange(dayKey: $0, since: sinceKey, until: untilKey)
        }) {
            return true
        }

        // Billed days are empty for unresolved forks. Use the entire observed event span,
        // not just the start date: an old fork can contain current usage.
        let isIncompleteFork = self.hasBufferedCodexUnresolvedForkLines
            || CostUsageScanner.isUnresolvedMissingParentFork(self)
        guard isIncompleteFork else { return false }
        guard let first = self.codexSession?.startedAtUnixMs,
              let last = self.codexSession?.latestActivityUnixMs else { return true }
        let firstDay = CostUsageScanner.CostUsageDayRange.dayKey(
            from: Date(timeIntervalSince1970: TimeInterval(first) / 1000), calendar: calendar)
        let lastDay = CostUsageScanner.CostUsageDayRange.dayKey(
            from: Date(timeIntervalSince1970: TimeInterval(last) / 1000), calendar: calendar)
        return firstDay <= untilKey && lastDay >= sinceKey
    }
}
