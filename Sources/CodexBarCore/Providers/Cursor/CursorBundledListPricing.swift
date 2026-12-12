import Foundation

/// Bundled public list prices for Cursor models that neither the Codex nor the Claude resolver prices.
/// Used only for Cursor usage events whose vendor omitted `totalCents`; exact model IDs only, no aliases.
enum CursorBundledListPricing {
    private static let perMillion = 1e-6

    /// xAI API list prices (USD per 1M tokens). Applied only after a models.dev `xai` catalog miss.
    /// Prompts from 200k tokens use the long-context rates.
    private static let grok: [String: CostUsagePricing.CodexPricing] = [
        "grok-4.5": Self.rates(input: 2, cacheRead: 0.3, output: 6, from200K: (4, 0.6, 12)),
        "grok-4.6": Self.rates(input: 2, cacheRead: 0.5, output: 6, from200K: (4, 1, 12)),
        "grok-4.7": Self.rates(input: 2, cacheRead: 0.5, output: 6, from200K: (4, 1, 12)),
    ]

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
        guard let pricing = grok[model] ?? composer[model], cacheWriteTokens <= 0 else { return nil }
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
        output: Double,
        from200K: (input: Double, cacheRead: Double, output: Double)? = nil) -> CostUsagePricing.CodexPricing
    {
        CostUsagePricing.CodexPricing(
            inputCostPerToken: input * self.perMillion,
            outputCostPerToken: output * self.perMillion,
            cacheReadInputCostPerToken: cacheRead * self.perMillion,
            // The shared calculator uses an exclusive threshold; xAI's 200K tier is inclusive.
            thresholdTokens: from200K == nil ? nil : 199_999,
            inputCostPerTokenAboveThreshold: from200K.map { $0.input * Self.perMillion },
            outputCostPerTokenAboveThreshold: from200K.map { $0.output * Self.perMillion },
            cacheReadInputCostPerTokenAboveThreshold: from200K.map { $0.cacheRead * Self.perMillion })
    }
}
