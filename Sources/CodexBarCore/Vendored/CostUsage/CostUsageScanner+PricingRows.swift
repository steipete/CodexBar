import Foundation

extension CostUsageScanner {
    /// The rates that price one request. A report needs several amounts from them, but only one lookup.
    struct CodexRowRates {
        enum Prices {
            case custom(CostUsageCustomPricing, model: String)
            case list(CostUsagePricing.CodexPricing)
            case unknown
        }

        /// A tier without a factor has no published rate for this request.
        enum Tier {
            case standard
            case priority(Double?)
            case ultrafast(Double?)
        }

        let prices: Prices
        let tier: Tier

        func costUSD(for row: CodexUsageRow, cachedInput: Int, requirePublishedTier: Bool = false) -> Double? {
            let base: Double? = switch self.prices {
            case let .custom(overlay, model):
                overlay.estimatedCodexCostUSD(
                    model: model,
                    inputTokens: row.input,
                    cachedInputTokens: cachedInput,
                    outputTokens: row.output,
                    cacheWriteInputTokens: 0)
            case let .list(pricing):
                CostUsagePricing.codexCostUSD(
                    pricing: pricing,
                    inputTokens: row.input,
                    cachedInputTokens: cachedInput,
                    outputTokens: row.output)
            case .unknown: nil
            }
            guard let base else { return nil }
            return switch self.tier {
            case .standard: base
            case let .ultrafast(factor): factor.map { base * $0 }
            case let .priority(factor): factor.map { max(base * $0, base) } ?? (requirePublishedTier ? nil : base)
            }
        }
    }

    /// Nil when the row brings its own cost or the plan already covers it.
    static func codexRowRates(
        for row: CodexUsageRow,
        priorityTurns: [String: CodexPriorityTurnMetadata] = [:],
        modelsDevCatalog: ModelsDevCatalog?,
        modelsDevCacheRoot: URL?,
        customPricing: CostUsageCustomPricing,
        pricingResolver: CostUsagePricing.CodexResolver? = nil) -> CodexRowRates?
    {
        guard row.knownCostNanos == nil, row.isIncludedInPlan != true else { return nil }
        let model = self.codexPricedModel(for: row, priorityTurns: priorityTurns)
        let date = row.timestampUnixMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        let prices: CodexRowRates.Prices = if customPricing.rates(
            providerID: CostUsagePricing.codexModelsDevProviderID, model: model) != nil
        {
            .custom(customPricing, model: model)
        } else {
            CostUsagePricing.resolvedCodexPricing(
                model: model,
                pricingDate: date,
                modelsDevCatalog: modelsDevCatalog,
                modelsDevCacheRoot: modelsDevCacheRoot,
                pricingResolver: pricingResolver).map { .list($0) } ?? .unknown
        }
        let tier: CodexRowRates.Tier = if row.pricingMode == "ultrafast" {
            .ultrafast(CostUsagePricing.codexAPIUltrafastMultiplier(
                model: model, date: date, pricingResolver: pricingResolver))
        } else if row.pricingMode == "priority" || row.turnID.flatMap({ priorityTurns[$0] }) != nil {
            .priority(CostUsagePricing.codexPriorityMultiplier(
                model: model, inputTokens: row.input, pricingResolver: pricingResolver))
        } else {
            .standard
        }
        return CodexRowRates(prices: prices, tier: tier)
    }

    static func codexResolvedCostUSD(for row: CodexUsageRow, rates: CodexRowRates?) -> Double? {
        if let known = row.knownCostNanos { return Double(known) / self.costScale }
        return row.isIncludedInPlan == true ? 0 : rates?.costUSD(for: row, cachedInput: row.cached)
    }

    static func codexResolvedCostUSD(
        for row: CodexUsageRow,
        priorityTurns: [String: CodexPriorityTurnMetadata] = [:],
        modelsDevCatalog: ModelsDevCatalog?,
        modelsDevCacheRoot: URL?,
        customPricing: CostUsageCustomPricing? = nil) -> Double?
    {
        self.codexResolvedCostUSD(for: row, rates: self.codexRowRates(
            for: row,
            priorityTurns: priorityTurns,
            modelsDevCatalog: modelsDevCatalog,
            modelsDevCacheRoot: modelsDevCacheRoot,
            customPricing: customPricing ?? .empty))
    }

    /// Keep the original requests separate from later rows already committed to the same day.
    /// A request at a saved timestamp belongs to that entire group and cannot be peeled off it.
    struct CodexRetainedCharges {
        let saved: Set<Int64>
        let pricing: CodexReportPricing
        private(set) var total = CodexRowCostBreakdown.CostSum()
        private(set) var requests = 0
        private(set) var tokens = CodexReportGroup.TokenSums()
        private(set) var byTimestamp: [Int64: CostUsageTemporalTotals] = [:]
        private(set) var models: [String: CodexReportGroup.TokenSums] = [:]
        struct OriginalGroup {
            let source: Int
            let model: String
            var count = 0
            var mayReorder = false

            mutating func record(source: Int, model: String) {
                self.count += 1
                if self.source != source || self.model != model { self.mayReorder = true }
            }
        }

        private(set) var originalGroups: [Int64: OriginalGroup] = [:]
        private(set) var originalModelCounts: [String: Int] = [:]
        private(set) var originalCosts: [String: CodexRowCostBreakdown.CostSum] = [:]
        private(set) var originalModels: [String: CodexReportGroup.TokenSums] = [:]
        private(set) var counts: [String: Int] = [:]
        private(set) var vendorNanos: [String: Int64] = [:]
        private(set) var hasNewEstimate = false
        private(set) var hasUnpricedAppend = false
        private(set) var sums = CodexReportSums()

        mutating func add(_ row: CodexUsageRow, source: Int) -> Bool {
            guard row.eventIndex != nil, let timestamp = row.timestampUnixMs, (row.unpricedTokens ?? 0) >= 0,
                  row.input >= 0, row.output >= 0, row.cached >= 0, row.cached <= row.input,
                  row.input > 0 || row.output > 0 else { return false }
            let rates = CostUsageScanner.codexRowRates(
                for: row,
                priorityTurns: self.pricing.priorityTurns,
                modelsDevCatalog: self.pricing.modelsDevCatalog,
                modelsDevCacheRoot: nil,
                customPricing: .empty,
                pricingResolver: self.pricing.pricingResolver)
            let mix = CodexReportGroup.TokenSums(input: row.input, cached: row.cached, output: row.output)
            guard let sum = (self.models[row.model] ?? .init()).adding(mix) else { return false }
            let originalGroup = self.saved.contains(timestamp)
            // Only the original groups need complete prices to verify a saved subtotal. A later
            // estimate may also depend on a creator account that the request row does not carry.
            let needsAccount = !originalGroup && row.knownCostNanos == nil &&
                CostUsageScanner.codexAutoReviewIsIncludedInPlan(
                    model: row.model, timestampUnixMs: timestamp, hasCreatorAccount: true)
            let cost = needsAccount || (row.unpricedTokens ?? 0) > 0
                ? nil : CostUsageScanner.codexResolvedCostUSD(for: row, rates: rates)
            if let cost, !cost.isFinite || cost < 0 { return false }
            if originalGroup {
                guard let cost, let original = self.tokens.adding(mix),
                      let model = (self.originalModels[row.model] ?? .init()).adding(mix) else { return false }
                self.originalGroups[timestamp, default: .init(source: source, model: row.model)]
                    .record(source: source, model: row.model)
                self.originalModelCounts[row.model, default: 0] += 1
                self.originalModels[row.model] = model
                self.originalCosts[row.model, default: .init()].add(cost)
                self.requests += 1
                self.tokens = original
                self.total.add(cost)
            } else if cost == nil {
                self.hasUnpricedAppend = true
            } else if row.knownCostNanos == nil {
                self.hasNewEstimate = true
            }
            let (nanos, overflow) = self.vendorNanos[row.model, default: 0]
                .addingReportingOverflow(row.knownCostNanos ?? 0)
            guard !overflow else { return false }
            self.vendorNanos[row.model] = nanos
            self.models[row.model] = sum
            self.counts[row.model, default: 0] += 1
            self.byTimestamp[timestamp, default: .init()].addTokens(row.input)
            self.byTimestamp[timestamp, default: .init()].addTokens(row.output)
            self.byTimestamp[timestamp, default: .init()].addCost(cost)
            let key = CodexDayModelKey(day: row.day, model: row.model)
            self.sums.groups[key, default: .init()].add(
                row,
                cost: cost,
                savings: CostUsageScanner.codexCacheSavings(row: row, rates: rates),
                isPriority: row.pricingMode == "priority" || row.turnID
                    .flatMap { self.pricing.priorityTurns[$0] } != nil)
            return true
        }
    }

    static func codexResolvedCostNanos(
        for row: CodexUsageRow,
        priorityTurns: [String: CodexPriorityTurnMetadata] = [:],
        modelsDevCatalog: ModelsDevCatalog?,
        modelsDevCacheRoot: URL?,
        customPricing: CostUsageCustomPricing? = nil) -> Int64?
    {
        guard let cost = self.codexResolvedCostUSD(
            for: row,
            priorityTurns: priorityTurns,
            modelsDevCatalog: modelsDevCatalog,
            modelsDevCacheRoot: modelsDevCacheRoot,
            customPricing: customPricing)
        else { return nil }
        let nanos = cost * self.costScale
        guard nanos.isFinite, nanos >= Double(Int64.min), nanos <= Double(Int64.max) else { return nil }
        return Int64(nanos.rounded())
    }

    static func codexRowsForReadTimePricing(_ usage: CostUsageFileUsage) -> [CodexUsageRow] {
        if let rows = usage.codexRequests?.requiredRows, !rows.isEmpty {
            return rows
        }
        return usage.days.flatMap { day, models in
            models.map { model, packed in
                CodexUsageRow(
                    day: day,
                    model: model,
                    turnID: nil,
                    eventIndex: nil,
                    input: packed[safe: 0] ?? 0,
                    cached: packed[safe: 1] ?? 0,
                    output: packed[safe: 2] ?? 0,
                    knownCostNanos: usage.codexCostNanos?[day]?[model],
                    pricingModel: model,
                    pricingMode: usage.codexPriorityTokens?[day]?[model] == nil ? "standard" : "priority")
            }
        }
    }

    /// The model whose rates price `row`, as the custom overlay and catalogs look it up.
    static func codexPricedModel(for row: CodexUsageRow, priorityTurns: [String: CodexPriorityTurnMetadata]) -> String {
        guard row.pricingMode != "ultrafast" else { return row.pricingModel ?? row.model }
        return row.turnID.flatMap { priorityTurns[$0] }
            .map { self.codexPriorityPricingModel(for: row, priorityMetadata: $0) } ?? row.pricingModel ?? row.model
    }

    static func codexPriorityPricingModel(
        for row: CodexUsageRow,
        priorityMetadata: CodexPriorityTurnMetadata) -> String
    {
        guard let model = priorityMetadata.model,
              CostUsagePricing.codexAPIFastMultiplier(model: model) != nil
        else { return row.model }
        return model
    }
}
