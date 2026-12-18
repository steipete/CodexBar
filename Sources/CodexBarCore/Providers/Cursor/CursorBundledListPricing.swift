import Foundation

/// Bundled public list prices for Cursor models that neither the Codex nor the Claude resolver prices.
/// Used only for Cursor usage events whose vendor omitted `totalCents`; exact model IDs only, no aliases.
enum CursorBundledListPricing {
    private static let perMillion = 1e-6

    /// Cursor's published Composer list prices (USD per 1M tokens). Cursor publishes no cache-write rate.
    private static let composer: [String: CostUsagePricing.CodexPricing] = [
        "composer-2.5": Self.rates(input: 0.5, cacheRead: 0.2, output: 2.5),
        "composer-2.5-fast": Self.rates(input: 3, cacheRead: 0.5, output: 15),
    ]

    /// Estimates USD for disjoint Cursor counters. Returns nil for unknown models and for events that
    /// consumed cache-write tokens, because none of these bundled rows publishes a cache-write rate.
    static func costUSD(
        model: String,
        inputTokens: Int,
        cacheReadTokens: Int,
        cacheWriteTokens: Int,
        outputTokens: Int) -> Double?
    {
        guard cacheWriteTokens <= 0,
              let pricing = GrokListPricing.rates(model: model, applyContextTier: true) ?? composer[model]
        else { return nil }
        let (inclusiveInput, overflow) = max(0, inputTokens).addingReportingOverflow(max(0, cacheReadTokens))
        guard !overflow else { return nil }
        return CostUsagePricing.codexCostUSD(
            pricing: pricing,
            inputTokens: inclusiveInput,
            cachedInputTokens: max(0, cacheReadTokens),
            outputTokens: outputTokens)
    }

    private static func rates(
        input: Double,
        cacheRead: Double,
        output: Double) -> CostUsagePricing.CodexPricing
    {
        CostUsagePricing.CodexPricing(
            inputCostPerToken: input * self.perMillion,
            outputCostPerToken: output * self.perMillion,
            cacheReadInputCostPerToken: cacheRead * self.perMillion)
    }
}
