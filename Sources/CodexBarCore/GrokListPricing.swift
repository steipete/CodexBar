/// Public xAI token prices shared by Grok CLI and Cursor. See https://docs.grok.com/developers/pricing.
enum GrokListPricing {
    static func rates(model: String, applyContextTier: Bool) -> CostUsagePricing.CodexPricing? {
        let cached: Double
        switch model {
        case "grok-4.5": cached = 0.30
        case "grok-4.6", "grok-4.7": cached = 0.50
        default: return nil
        }
        // The calculator's threshold is exclusive. The API's 200k prompt tier is inclusive.
        return CostUsagePricing.CodexPricing(
            inputCostPerToken: 2e-6,
            outputCostPerToken: 6e-6,
            cacheReadInputCostPerToken: cached * 1e-6,
            thresholdTokens: applyContextTier ? 199_999 : nil,
            inputCostPerTokenAboveThreshold: 4e-6,
            outputCostPerTokenAboveThreshold: 12e-6,
            cacheReadInputCostPerTokenAboveThreshold: cached * 2e-6)
    }
}
