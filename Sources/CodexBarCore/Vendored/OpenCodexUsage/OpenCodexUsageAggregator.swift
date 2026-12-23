import Foundation

enum OpenCodexUsageAggregator {
    private struct Totals {
        var mix = CostUsageTokenMix()
        var tokens = CostUsageDailyReport.OptionalCountAccumulator()
        var cost: Double?
        var incompleteRequestCount = 0

        mutating func add(_ usage: Totals) {
            self.mix.merge(usage.mix)
            self.tokens.merge(usage.tokens)
            if let cost = usage.cost {
                self.cost = (self.cost ?? 0) + cost
            }
            if usage.incompleteRequestCount > 0 {
                self.incompleteRequestCount = CostUsageIncompleteRequests.sum([self.incompleteRequestCount, 1])
            }
        }
    }

    private struct Bucket {
        var total = Totals()
        var models: [String: Totals] = [:]
        var lastActivity = Date.distantPast
        var requests = 0
        var unpriced = 0
        var unmetered = 0
        var estimated = 0

        mutating func add(_ entry: OpenCodexUsageEntry, usage: Totals) {
            self.total.add(usage)
            self.models[entry.model, default: Totals()].add(usage)
            self.lastActivity = entry.timestamp // Entries arrive in chronological order.
            self.requests += 1
            switch entry.usageStatus {
            case .reported where usage.cost != nil: break
            case .estimated where usage.cost != nil: self.estimated += 1
            case .unsupported: self.unmetered += 1
            default: self.unpriced += 1
            }
        }
    }

    /// Aggregates OpenCodex usage entries into a per-window token/cost snapshot.
    ///
    /// Pricing context is resolved once per call and shared by every entry: `modelsDevCatalog` is the models.dev
    /// catalog and `customPricingOverlay` the app-level custom-pricing overlay file. Callers that aggregate several
    /// providers (see `OpenCodexUsageFanOut`) resolve both once and pass them in; when either is nil it is resolved
    /// here once. Each windowed entry is priced exactly once and that price feeds the day, session, hour and model
    /// accumulators, so output is identical to pricing inside each merge — without a catalog/overlay lookup per call.
    static func snapshot(
        entries: [OpenCodexUsageEntry],
        now: Date,
        historyDays: Int,
        calendar: Calendar,
        customPricing: CostUsageCustomPricing = .empty,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        customPricingOverlay: CostUsageCustomPricing? = nil) -> CostUsageTokenSnapshot
    {
        let days = max(1, historyDays)
        let today = calendar.startOfDay(for: now)
        let windowStart = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
        let windowed = OpenCodexUsageEntry.dedupedAndSorted(entries, within: windowStart...now)

        // Resolve the pricing context once for the whole snapshot. A missing models.dev catalog becomes an EMPTY
        // catalog on purpose: `codexCostUSD` treats a nil catalog as "resolve it yourself" and would fall back to
        // `ModelsDevCache.load` (a stat per pricing target) for every entry, whereas an empty catalog yields the same
        // nil lookups without any file access. Nothing is resolved when the window is empty.
        let catalog: ModelsDevCatalog
        let overlay: CostUsageCustomPricing
        if windowed.isEmpty {
            catalog = ModelsDevCatalog(providers: [:])
            overlay = .empty
        } else {
            catalog = modelsDevCatalog
                ?? CostUsagePricing.modelsDevCatalog()
                ?? ModelsDevCatalog(providers: [:])
            overlay = customPricingOverlay ?? CostUsagePricing.customPricingOverlay()
        }

        var daysByKey: [String: Bucket] = [:]
        var sessions: [String: Bucket] = [:]
        var hoursByStart: [Date: CostUsageTemporalTotals] = [:]
        // `windowed` is sorted by timestamp, so the day/hour memos hit on almost every entry; a miss only costs one
        // Calendar interval lookup. Price once per entry and reuse it for the day, session and hour merges.
        var windowTokens = CostUsageDailyReport.OptionalCountAccumulator()
        var dayMemo = CostUsageLocalDayKeyMemo()
        var hourMemo = CostUsageHourStartMemo()
        for entry in windowed {
            let count = entry.resolvedTotalCount
            windowTokens.merge(count)
            let cost = Self.listPriceUSD(
                entry: entry,
                customPricing: customPricing,
                modelsDevCatalog: catalog,
                customPricingOverlay: overlay)
            let mix = entry.usage?.tokenMix ?? .init()
            // A total overflow with token evidence must stay invalid, not become an exclusion.
            let usage = Totals(
                mix: mix,
                tokens: count,
                cost: cost,
                incompleteRequestCount: count.value == nil && !mix.hasAnyClass ? 1 : 0)
            let day = dayMemo.key(for: entry.timestamp, calendar: calendar)
            daysByKey[day, default: Bucket()].add(entry, usage: usage)
            sessions[entry.conversationID ?? entry.requestID, default: Bucket()].add(entry, usage: usage)
            let hour = hourMemo.start(for: entry.timestamp, calendar: calendar)
            hoursByStart[hour, default: CostUsageTemporalTotals()].add(totalTokens: count.value, costUSD: cost)
        }

        let daily = daysByKey.sorted { $0.key < $1.key }.map { Self.entry(dayKey: $0.key, day: $0.value) }
        let sessionRows = sessions.sorted {
            if $0.value.lastActivity != $1.value.lastActivity {
                return $0.value.lastActivity > $1.value.lastActivity
            }
            return $0.key < $1.key
        }.prefix(64).map { key, session in
            CostUsageSessionBreakdown(
                sessionID: key,
                lastActivity: session.lastActivity,
                inputTokens: session.total.mix.inputTokens,
                cachedInputTokens: session.total.mix.cacheReadTokens,
                outputTokens: session.total.mix.outputTokens,
                reasoningTokens: session.total.mix.reasoningTokens,
                totalTokens: session.total.tokens.value,
                requestCount: session.requests,
                costUSD: session.total.cost,
                modelBreakdowns: Self.modelBreakdowns(session.models))
        }
        let hourly = hoursByStart.sorted { $0.key < $1.key }.map { $0.value.hourlyEntry(hour: $0.key) }

        let todayEntry = CostUsageTokenSnapshot.entry(
            in: daily,
            forLocalDayContaining: now,
            calendar: calendar)
        let windowSummary = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: days,
            daily: daily,
            sessions: sessionRows,
            updatedAt: now)
            .summary(forLastDays: days, calendar: calendar)

        return CostUsageTokenSnapshot(
            sessionTokens: todayEntry == nil && !daily.isEmpty ? 0 : todayEntry?.totalTokens,
            sessionCostUSD: todayEntry == nil && !daily.isEmpty ? 0 : todayEntry?.costUSD,
            sessionRequests: todayEntry?.requestCount ?? (daily.isEmpty ? nil : 0),
            last30DaysTokens: windowTokens.value,
            last30DaysCostUSD: windowSummary.totalCostUSD,
            last30DaysRequests: windowSummary.totalRequests,
            historyDays: days,
            historyLabel: "OpenCodex usage.jsonl",
            costProvenance: .listPriceEstimate,
            daily: daily,
            sessions: sessionRows,
            hourly: hourly,
            updatedAt: now)
    }

    private static func entry(dayKey: String, day: Bucket) -> CostUsageDailyReport.Entry {
        CostUsageDailyReport.Entry(
            date: dayKey,
            inputTokens: day.total.mix.inputTokens,
            outputTokens: day.total.mix.outputTokens,
            cacheReadTokens: day.total.mix.cacheReadTokens,
            cacheCreationTokens: day.total.mix.cacheCreationTokens,
            reasoningTokens: day.total.mix.reasoningTokens,
            totalTokens: day.total.tokens.value,
            requestCount: day.requests,
            costUSD: day.total.cost,
            modelsUsed: day.models.keys.sorted(),
            modelBreakdowns: self.modelBreakdowns(day.models),
            unpricedRequestCount: day.unpriced,
            unmeteredRequestCount: day.unmetered,
            estimatedRequestCount: day.estimated)
    }

    private static func modelBreakdowns(_ models: [String: Totals]) -> [CostUsageDailyReport.ModelBreakdown] {
        models.sorted { $0.key < $1.key }.map { name, model in
            CostUsageDailyReport.ModelBreakdown(
                modelName: name,
                costUSD: model.cost,
                totalTokens: model.tokens.value,
                inputTokens: model.mix.inputTokens,
                outputTokens: model.mix.outputTokens,
                cacheReadTokens: model.mix.cacheReadTokens,
                cacheCreationTokens: model.mix.cacheCreationTokens,
                reasoningTokens: model.mix.reasoningTokens,
                incompleteRequestCount: model.incompleteRequestCount > 0 ? model.incompleteRequestCount : nil)
        }
    }

    /// List-price estimate for one entry. Precedence is unchanged from the per-merge pricing it replaces:
    /// 1. `customPricing` — the snapshot's own overlay (provider-scoped rates passed by the caller);
    /// 2. App-level exact overrides, then the observed provider's models.dev rates. Only the OpenAI route
    ///    uses OpenAI bundled/historical tables. Catalog and overlay are resolved once per snapshot.
    private static func listPriceUSD(
        entry: OpenCodexUsageEntry,
        customPricing: CostUsageCustomPricing,
        modelsDevCatalog: ModelsDevCatalog,
        customPricingOverlay: CostUsageCustomPricing) -> Double?
    {
        guard entry.usageStatus == .reported || entry.usageStatus == .estimated else { return nil }
        let usage = entry.usage
        guard let input = usage?.inputTokens, let output = usage?.outputTokens else { return nil }
        let cacheRead = usage?.cacheReadTokens ?? 0
        let cacheWrite = usage?.cacheCreationInputTokens ?? 0
        if customPricing.rates(providerID: entry.provider, model: entry.model) != nil {
            return customPricing.costUSD(
                providerID: entry.provider,
                model: entry.model,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite)
        }
        let pricingProvider = OpenCodexUsagePricing.providerID(for: entry)
        // Legacy OpenAI transport rows can carry a billing route in the model name. Preserve
        // application overrides keyed by the recorded identity before resolving that route.
        if let recordedRates = customPricingOverlay.rates(providerID: entry.provider, model: entry.model) {
            return CostUsageCustomPricing.costUSD(
                rates: recordedRates,
                inputTokens: max(0, max(0, input - cacheRead) - cacheWrite),
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite)
        }
        return CostUsagePricing.providerCostUSD(
            providerID: pricingProvider,
            model: entry.model,
            inputTokens: input,
            cachedInputTokens: cacheRead,
            cacheWriteInputTokens: cacheWrite,
            outputTokens: output,
            pricingDate: entry.timestamp,
            catalog: modelsDevCatalog,
            customPricing: customPricingOverlay)
    }
}
