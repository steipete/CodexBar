import Foundation

/// API list-price counterfactual for exactly the requests with both prices available.
public struct CostUsageCacheSavings: Codable, Equatable, Sendable {
    public var savedUSD: Double = 0
    public var pricedCostUSD: Double = 0
    public var hasPricedCache = false
    public var isPartial = false
    public var hasUnknownWriteDuration = false
    private var overflowed = false

    public init() {}

    public mutating func merge(_ other: Self) {
        self.isPartial = self.isPartial || other.isPartial
        self.hasUnknownWriteDuration = self.hasUnknownWriteDuration || other.hasUnknownWriteDuration
        let saved = self.savedUSD + other.savedUSD
        let cost = self.pricedCostUSD + other.pricedCostUSD
        guard !self.overflowed, !other.overflowed, saved.isFinite, cost.isFinite else {
            self.overflowed = true
            self.hasPricedCache = false
            self.isPartial = true
            return
        }
        self.savedUSD = saved
        self.pricedCostUSD = cost
        self.hasPricedCache = self.hasPricedCache || other.hasPricedCache
    }

    mutating func add(actual: Double?, baseline: Double?, hasCache: Bool, unknownWrites: Bool = false) {
        guard let actual, let baseline, actual.isFinite, baseline.isFinite, actual >= 0, baseline >= 0 else {
            self.isPartial = true
            return
        }
        var request = Self()
        request.savedUSD = baseline - actual
        request.pricedCostUSD = actual
        request.hasPricedCache = hasCache
        request.hasUnknownWriteDuration = unknownWrites
        self.merge(request)
    }

    public var isDisplayable: Bool {
        !self.overflowed && self.hasPricedCache && self.savedUSD.isFinite && self.pricedCostUSD.isFinite
    }
}

extension CostUsageScanner {
    static func claudeCacheSavings(
        row: ClaudeUsageRow,
        pricedCost: Double? = nil,
        pricingResolver: CostUsagePricing.ClaudeResolver) -> CostUsageCacheSavings
    {
        var savings = CostUsageCacheSavings()
        let unknown = row.cacheCreateUnknown ?? (row.cacheCreate1h == nil ? row.cacheCreate : 0)
        guard row.isIncomplete != true,
              [row.input, row.cacheRead, row.cacheCreate, row.output, row.cacheCreate1h ?? 0, unknown]
                  .allSatisfy({ $0 >= 0 }),
                  let oneHour = CheckedSum.integers([row.cacheCreate1h ?? 0, unknown]), oneHour <= row.cacheCreate,
                  let prompt = CheckedSum.integers([row.input, row.cacheRead, row.cacheCreate])
        else {
            savings.isPartial = true
            return savings
        }
        let date = row.timestampUnixMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        guard (row.cacheRead == 0 && row.cacheCreate == 0) || pricingResolver.hasCacheTariffs(
            model: row.model,
            read: row.cacheRead,
            fiveMinute: row.cacheCreate - oneHour,
            oneHour: oneHour,
            pricingDate: date)
        else {
            savings.isPartial = true
            return savings
        }
        let actual = (unknown == 0 ? pricedCost : nil) ?? pricingResolver.costUSD(
            model: row.model,
            inputTokens: row.input,
            cacheReadInputTokens: row.cacheRead,
            cacheCreationInputTokens: row.cacheCreate,
            cacheCreationInputTokens1h: oneHour,
            outputTokens: row.output,
            pricingDate: date)
        let baseline = row.cacheRead == 0 && row.cacheCreate == 0 ? actual : pricingResolver.costUSD(
            model: row.model,
            inputTokens: prompt,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: row.output,
            pricingDate: date)
        savings.add(
            actual: actual,
            baseline: baseline,
            hasCache: row.cacheRead > 0 || row.cacheCreate > 0,
            unknownWrites: unknown > 0)
        return savings
    }

    static func codexCacheSavings(
        rows: [CodexUsageRow],
        pricing: CodexReportDayPricingContext) -> CostUsageCacheSavings
    {
        var savings = CostUsageCacheSavings()
        for row in rows {
            // Vendor amounts and subscription-included requests do not establish API prices.
            guard row.eventIndex.map({ $0 >= 0 }) == true,
                  row.input >= 0, row.cached >= 0, row.cached <= row.input, row.output >= 0,
                  row.knownCostNanos == nil, row.isIncludedInPlan != true,
                  (row.unpricedTokens ?? 0) == 0,
                  pricing.customPricing.rates(
                      providerID: CostUsagePricing.codexModelsDevProviderID,
                      model: Self.codexPricedModel(for: row, priorityTurns: pricing.priorityTurns)) == nil
            else {
                savings.isPartial = true
                continue
            }
            let tariff = CostUsagePricing.resolvedCodexPricing(
                model: Self.codexPricedModel(for: row, priorityTurns: pricing.priorityTurns),
                pricingDate: row.timestampUnixMs.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                modelsDevCatalog: pricing.modelsDevCatalog,
                modelsDevCacheRoot: pricing.modelsDevCacheRoot,
                pricingResolver: pricing.pricingResolver)
            guard row.cached == 0 || tariff?.cacheReadInputCostPerToken != nil else {
                savings.isPartial = true
                continue
            }
            func cost(cached: Int) -> Double? {
                Self.codexResolvedCostUSD(
                    for: row,
                    cachedInputOverride: cached,
                    requirePublishedTier: true,
                    priorityTurns: pricing.priorityTurns,
                    modelsDevCatalog: pricing.modelsDevCatalog,
                    modelsDevCacheRoot: pricing.modelsDevCacheRoot,
                    customPricing: .empty,
                    pricingResolver: pricing.pricingResolver)
            }
            savings.add(actual: cost(cached: row.cached), baseline: cost(cached: 0), hasCache: row.cached > 0)
        }
        return savings
    }
}
