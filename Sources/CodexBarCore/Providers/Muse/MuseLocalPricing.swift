import Foundation

enum MuseLocalPricing {
    /// Values are USD per million tokens. Muse API input already includes cache reads.
    static func estimate(
        _ event: MuseLocalUsageCache.Event,
        customPricing: CostUsageCustomPricing) -> Double?
    {
        let model = CostUsageCustomPricing.normalizeKey(event.model)
        guard let rates = customPricing.rates(providerID: "muse", model: model)
            ?? self.publishedRates(model: model, inputTokens: event.inputTokens)
        else { return nil }

        // Standard rates include writes in input; an explicit override may price them separately.
        let writes = rates.cacheWrite == nil ? 0 : event.cacheWriteTokens
        guard event.cacheReadTokens <= event.inputTokens - writes else { return nil }
        return CostUsageCustomPricing.costUSD(
            rates: rates,
            inputTokens: event.inputTokens - event.cacheReadTokens - writes,
            outputTokens: event.outputTokens,
            cacheReadTokens: event.cacheReadTokens,
            cacheWriteTokens: writes).flatMap { $0.isFinite ? $0 : nil }
    }

    /// Standard list prices from https://dev.meta.ai/docs/pricing-rate-limits, excluding temporary promotions.
    /// Models without a published rate require a user-supplied override.
    private static func publishedRates(model: String, inputTokens: Int) -> CostUsageCustomPricing.Rates? {
        switch model {
        case "muse-wonder-1.0":
            .init(input: 4, output: 20, cacheRead: 0.20)
        case "muse-spark-1.1", "muse-spark-1.2", "muse-spark-1.3":
            .init(input: 1.25, output: 4.25, cacheRead: 0.15)
        case "muse-spark-1.2-contributor", "muse-spark-1.3-contributor":
            .init(input: 0.10, output: 0.20, cacheRead: 0.002)
        case "muse-ember-1.1":
            .init(input: 0.07, output: 0.35, cacheRead: 0.002)
        case "muse-ember-1.0" where inputTokens > 200_000:
            .init(input: 0.30, output: 1.50, cacheRead: 0.012)
        case "muse-ember-1.0":
            .init(input: 0.10, output: 0.50, cacheRead: 0.004)
        default:
            nil
        }
    }
}
