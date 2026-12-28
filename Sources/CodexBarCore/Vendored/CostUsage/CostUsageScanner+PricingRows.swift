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

    struct RetainedBuckets {
        let timestamps: Set<Int64>
        let hourTokens: [Int64: Int]?
        var needsHourlyPrefix = false
    }

    /// Keep the original requests separate from later rows already committed to the same day.
    /// A request at a saved timestamp belongs to that entire group and cannot be peeled off it.
    struct CodexRetainedCharges {
        let saved: Set<Int64>
        let pricing: CodexReportPricing
        var hourly = false
        var cutoffs: [Int64: Int64]?
        private(set) var hasAppend = false
        private(set) var total = CodexRowCostBreakdown.CostSum()
        private(set) var requests = 0
        private(set) var unpriced = 0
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
        var unmetered: Int? = 0
        private(set) var hasUnpricedAppend = false
        private(set) var sums = CodexReportSums()

        private struct SessionModel: Hashable {
            let source: Int
            let model: String
        }

        // A session contributes its own settled and estimated subtotals. Combining
        // individual requests across files would change where rounding happens.
        private var lastOriginalHour: [SessionModel: Int64] = [:]
        private var originalHours: [SessionModel: CodexReportGroup] = [:]
        private var allHours: [SessionModel: CodexReportGroup] = [:]
        private var hourInterval: DateInterval?

        func timeline(original: Bool) -> [Int64: CostUsageTemporalTotals] {
            guard self.hourly else { return self.byTimestamp }
            var totals: [Date: CostUsageTemporalTotals] = [:]
            for group in (original ? self.originalHours : self.allHours).values {
                group.addHours(ownerIsClear: true, includesPlan: true, to: &totals)
            }
            var result: [Int64: CostUsageTemporalTotals] = [:]
            for (date, amounts) in totals {
                result[Int64((date.timeIntervalSince1970 * 1000).rounded())] = amounts
            }
            return result
        }

        private mutating func recordTime(
            _ row: CodexUsageRow, stamp: Int64, cost: Double?, source: Int, original: Bool)
        {
            let key = SessionModel(source: source, model: row.model)
            if original {
                // For an hour only the per-session subtotals can reorder. Each run
                // contributes at most two terms, regardless of its request count.
                if !self.hourly || self.lastOriginalHour.updateValue(stamp, forKey: key) != stamp {
                    self.originalGroups[stamp, default: .init(source: source, model: row.model)]
                        .record(source: source, model: row.model)
                }
            }
            guard self.hourly else {
                self.byTimestamp[stamp, default: .init()].addTokens(row.input)
                self.byTimestamp[stamp, default: .init()].addTokens(row.output)
                self.byTimestamp[stamp, default: .init()].addCost(cost)
                return
            }
            let hour = Date(timeIntervalSince1970: Double(stamp) / 1000)
            let request = CodexReportRequest(
                timestampUnixMs: row.timestampUnixMs,
                input: row.input,
                output: row.output,
                cost: cost,
                basis: row.isIncludedInPlan == true ? .included : (row.knownCostNanos == nil ? .estimated : .settled),
                isComplete: cost != nil)
            if original { self.originalHours[key, default: .init()].add(request, hour: hour) }
            self.allHours[key, default: .init()].add(request, hour: hour)
        }

        init(saved: Set<Int64>, pricing: CodexReportPricing, hourly: Bool = false) {
            self.saved = saved
            self.pricing = pricing
            self.hourly = hourly
        }

        mutating func add(
            _ row: CodexUsageRow, source: Int, calendar: Calendar = .current, hasCreatorAccount: Bool? = nil) -> Bool
        {
            guard row.eventIndex != nil, let timestamp = row.timestampUnixMs, (row.unpricedTokens ?? 0) >= 0,
                  row.input >= 0, row.output >= 0, row.cached >= 0, row.cached <= row.input,
                  row.input > 0 || row.output > 0 else { return false }
            var row = row
            let eligible = self.pricing.includesAutoReview(row)
            if hasCreatorAccount == true, eligible { row.isIncludedInPlan = true }
            let rates = CostUsageScanner.codexRowRates(
                for: row,
                priorityTurns: self.pricing.priorityTurns,
                modelsDevCatalog: self.pricing.modelsDevCatalog,
                modelsDevCacheRoot: nil,
                customPricing: .empty,
                pricingResolver: self.pricing.pricingResolver)
            let mix = CodexReportGroup.TokenSums(input: row.input, cached: row.cached, output: row.output)
            guard let sum = (self.models[row.model] ?? .init()).adding(mix) else { return false }
            let stamp: Int64
            let originalGroup: Bool
            if self.hourly {
                let date = Date(timeIntervalSince1970: Double(timestamp) / 1000)
                if self.hourInterval.map({ date < $0.start || date >= $0.end }) ?? true {
                    self.hourInterval = calendar.dateInterval(of: .hour, for: date)
                }
                guard let hour = self.hourInterval?.start else { return false }
                stamp = Int64((hour.timeIntervalSince1970 * 1000).rounded())
                if let cutoffs = self.cutoffs {
                    originalGroup = cutoffs[stamp].map { timestamp <= $0 } ?? false
                } else {
                    originalGroup = self.saved.contains(stamp)
                }
            } else {
                stamp = timestamp
                originalGroup = self.saved.contains(stamp)
            }
            if !originalGroup { self.hasAppend = true }
            let needsAccount = !originalGroup && hasCreatorAccount == nil && eligible
            let cost = needsAccount || (row.unpricedTokens ?? 0) > 0
                ? nil : CostUsageScanner.codexResolvedCostUSD(for: row, rates: rates)
            if let cost, !cost.isFinite || cost < 0 { return false }
            if originalGroup {
                guard let original = self.tokens.adding(mix),
                      let model = (self.originalModels[row.model] ?? .init()).adding(mix) else { return false }
                self.originalModelCounts[row.model, default: 0] += 1
                self.originalModels[row.model] = model
                self.requests += 1
                self.tokens = original
                if let cost {
                    self.originalCosts[row.model, default: .init()].add(cost)
                    self.total.add(cost)
                } else {
                    guard row.knownCostNanos == nil else { return false }
                    self.unpriced += 1
                }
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
            let key = CodexDayModelKey(day: row.day, model: row.model)
            self.recordTime(row, stamp: stamp, cost: cost, source: source, original: originalGroup)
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
