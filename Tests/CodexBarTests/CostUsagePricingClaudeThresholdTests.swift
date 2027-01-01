import Foundation
import Testing
@testable import CodexBarCore

struct CostUsagePricingClaudeThresholdTests {
    @Test(arguments: [0, 1])
    func `overflowing prompt totals select long context rates`(cacheWrite: Int) throws {
        let input = Int.max - cacheWrite
        let catalog = try Self.catalog(provider: "anthropic", model: "threshold-fixture")
        let cost = try #require(CostUsagePricing.claudeCostUSD(
            model: "anthropic/threshold-fixture",
            inputTokens: input,
            cacheReadInputTokens: 1,
            cacheCreationInputTokens: cacheWrite,
            outputTokens: 13,
            modelsDevCatalog: catalog))
        let expected = Double(input) * 7e-6 + 0.5e-6 + Double(cacheWrite) * 9e-6 + 13 * 11e-6
        #expect(cost.isFinite)
        #expect(abs(cost - expected) <= expected * 1e-12)
    }

    @Test(arguments: [200_001, 271_999, 272_000, 272_001], [0, 100_000])
    func `Claude uses the OpenAI prompt boundary while retaining catalog rates`(
        totalInput: Int,
        cacheRead: Int) throws
    {
        let catalog = try Self.catalog()
        let cacheWrite = 10000
        let input = totalInput - cacheRead - cacheWrite
        let claude = try #require(CostUsagePricing.claudeCostUSD(
            model: "gpt-5.6-sol",
            inputTokens: input,
            cacheReadInputTokens: cacheRead,
            cacheCreationInputTokens: cacheWrite,
            outputTokens: 13,
            modelsDevCatalog: catalog))
        let codex = try #require(CostUsagePricing.codexCostUSD(
            model: "gpt-5.6-sol",
            inputTokens: totalInput,
            cachedInputTokens: cacheRead,
            outputTokens: 13,
            cacheWriteInputTokens: cacheWrite,
            modelsDevCatalog: catalog))
        let expected = totalInput > 272_000
            ? Double(input) * 7e-6 + Double(cacheRead) * 0.5e-6 + Double(cacheWrite) * 9e-6 + 13 * 11e-6
            : Double(input) * 2e-6 + Double(cacheRead) * 0.25e-6 + Double(cacheWrite) * 3e-6 + 13 * 4e-6
        #expect(abs(claude - expected) < 1e-10)
        #expect(abs(claude - codex) < 1e-10)
    }

    @Test(arguments: ["anthropic", "openai"])
    func `models without a bundled OpenAI threshold retain the catalog boundary`(provider: String) throws {
        let catalog = try Self.catalog(provider: provider, model: "threshold-fixture")
        let cost = try #require(CostUsagePricing.claudeCostUSD(
            model: "\(provider)/threshold-fixture",
            inputTokens: 100_001,
            cacheReadInputTokens: 90000,
            cacheCreationInputTokens: 10000,
            outputTokens: 13,
            modelsDevCatalog: catalog))
        #expect(abs(cost - (100_001 * 7e-6 + 90000 * 0.5e-6 + 10000 * 9e-6 + 13 * 11e-6)) < 1e-10)
    }

    @Test(arguments: [(99999, 0), (100_000, 0), (100_001, 0), (2000, 98000), (2000, 98001)])
    func `a single context tier applies without the legacy 200K lane`(input: Int, cacheRead: Int) throws {
        let catalog = try Self.tieredCatalog(tiers: [Self.haikuTier])
        let pricing = try #require(catalog.pricing(providerID: "anthropic", modelID: "claude-haiku-5-5")?.pricing)
        #expect(pricing.thresholdTokens == 100_000)
        let cost = try #require(CostUsagePricing.claudeCostUSD(
            model: "claude-haiku-5-5",
            inputTokens: input,
            cacheReadInputTokens: cacheRead,
            cacheCreationInputTokens: 0,
            outputTokens: 1000,
            modelsDevCatalog: catalog))
        let base = Double(input) * 0.1e-6 + Double(cacheRead) * 0.01e-6 + 1000 * 0.5e-6
        #expect(abs(cost - (input + cacheRead > 100_000 ? base * 5 : base)) < 1e-12)
    }

    @Test
    func `cache writes of both durations use the single context tier`() throws {
        let cost = try #require(CostUsagePricing.claudeCostUSD(
            model: "claude-haiku-5-5",
            inputTokens: 2000,
            cacheReadInputTokens: 90000,
            cacheCreationInputTokens: 10000,
            cacheCreationInputTokens1h: 4000,
            outputTokens: 1000,
            modelsDevCatalog: Self.tieredCatalog(tiers: [Self.haikuTier])))
        let expected = 2000 * 0.5e-6 + 90000 * 0.05e-6 + 6000 * 0.625e-6 + 4000 * 1e-6 + 1000 * 2.5e-6
        #expect(abs(cost - expected) < 1e-12)
    }

    @Test(arguments: [
        [],
        [Self.haikuTier, Self.haikuTier.replacingOccurrences(of: "100000", with: "256000")],
        [Self.haikuTier.replacingOccurrences(of: "context", with: "fixture")],
        [Self.haikuTier.replacingOccurrences(of: "100000", with: "0")],
    ])
    func `other tier lists keep the base rates`(tiers: [String]) throws {
        let catalog = try Self.tieredCatalog(tiers: tiers)
        let pricing = try #require(catalog.pricing(providerID: "anthropic", modelID: "claude-haiku-5-5")?.pricing)
        #expect(pricing.thresholdTokens == nil)
        #expect(pricing.inputCostPerTokenAboveThreshold == nil)
    }

    @Test
    func `new rates in a single context tier invalidate cached pricing`() throws {
        let keys = try [Self.haikuTier, Self.haikuTier.replacingOccurrences(of: "2.5", with: "3")].map { tier in
            try CostUsagePricingKey.codex(
                modelsDevArtifact: .init(
                    version: ModelsDevCache.artifactVersion,
                    fetchedAt: Date(timeIntervalSince1970: 0),
                    catalog: Self.tieredCatalog(tiers: [tier])),
                formulaVersion: 1,
                modelsDevProviderIDs: ["anthropic"],
                customPricingFingerprint: "fixture")
        }
        #expect(keys[0] != keys[1])
    }

    private static let haikuTier = #"{"input":0.5,"output":2.5,"cache_read":0.05,"cache_write":0.625,"#
        + #""tier":{"type":"context","size":100000}}"#

    /// The models.dev entry of Claude Haiku 5.5, which has no `context_over_200k`.
    private static func tieredCatalog(tiers: [String]) throws -> ModelsDevCatalog {
        try JSONDecoder().decode(ModelsDevCatalog.self, from: Data("""
        {"anthropic":{"id":"anthropic","models":{"claude-haiku-5-5":{"id":"claude-haiku-5-5","cost":{
          "input":0.1,"output":0.5,"cache_read":0.01,"cache_write":0.125,"tiers":[\(tiers.joined(separator: ","))]
        }}}}}
        """.utf8))
    }

    /// Deliberately distinct from bundled rates: only the boundary may come from the bundled table.
    static func catalog(provider: String = "openai", model: String = "gpt-5.6-sol") throws -> ModelsDevCatalog {
        try JSONDecoder().decode(ModelsDevCatalog.self, from: Data("""
        {"\(provider)":{"id":"\(provider)","models":{"\(model)":{"id":"\(model)","cost":{
          "input":2,"output":4,"cache_read":0.25,"cache_write":3,
          "context_over_200k":{"input":7,"output":11,"cache_read":0.5,"cache_write":9}
        }}}}}
        """.utf8))
    }
}
