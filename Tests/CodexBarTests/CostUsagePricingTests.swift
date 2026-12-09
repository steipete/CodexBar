import Foundation
import Testing
@testable import CodexBarCore

struct CostUsagePricingTests {
    struct PricingCase: Sendable {
        let name: String
        let model: String
        var tokens: (input: Int, cached: Int, written: Int, output: Int) = (100, 10, 0, 5)
        var written1h = 0
        var provider: UsageProvider = .codex
        var priority = false
        var directCatalog = false
        var expectAvailable = false
        var expected: Double?
        var tolerance: Double?
        var catalogPrices: String?
    }

    @Test(arguments: [
        PricingCase(
            name: "codex cost supports gpt51 codex max / cost",
            model: "gpt-5.1-codex-max",
            directCatalog: true,
            expectAvailable: true),
        PricingCase(
            name: "codex cost supports gpt53 codex / cost",
            model: "gpt-5.3-codex",
            directCatalog: true,
            expectAvailable: true),
        PricingCase(
            name: "codex cost supports gpt54 mini and nano / mini",
            model: "gpt-5.4-mini-2026-03-17",
            directCatalog: true,
            expectAvailable: true),
        PricingCase(
            name: "codex cost supports gpt54 mini and nano / nano",
            model: "gpt-5.4-nano",
            directCatalog: true,
            expectAvailable: true),
        PricingCase(
            name: "codex cost supports gpt55 bundled fallback / cost",
            model: "openai/gpt-5.5-2026-04-23",
            expected: (90.0 * 5e-6) + (10.0 * 5e-7) + (5.0 * 3e-5)),
        PricingCase(
            name: "codex cost supports gpt56 sol terra luna bundled fallback / sol",
            model: "openai/gpt-5.6-sol",
            expected: (90.0 * 4e-6) + (10.0 * 4e-7) + (5.0 * 2e-5)),
        PricingCase(
            name: "codex cost supports gpt56 sol terra luna bundled fallback / terra",
            model: "gpt-5.6-terra",
            expected: (90.0 * 2e-6) + (10.0 * 2e-7) + (5.0 * 1.2e-5)),
        PricingCase(
            name: "codex cost supports gpt56 sol terra luna bundled fallback / luna",
            model: "gpt-5.6-luna",
            expected: (90.0 * 2e-7) + (10.0 * 2e-8) + (5.0 * 1.2e-6)),
        PricingCase(
            name: "codex cost supports gpt56 sol terra luna bundled fallback / reserve",
            model: "gpt-reserve",
            expected: (90.0 * 2e-7) + (10.0 * 2e-8) + (5.0 * 1.2e-6)),
        PricingCase(
            name: "codex cost supports gpt56 sol terra luna bundled fallback / alias",
            model: "gpt-5.6",
            expected: (90.0 * 4e-6) + (10.0 * 4e-7) + (5.0 * 2e-5)),
        PricingCase(
            name: "codex cost applies gpt56 long context rates / sol",
            model: "gpt-5.6-sol",
            tokens: (272_001, 10, 20, 10),
            expected: (271_971.0 * 8e-6) + (10.0 * 8e-7) + (20.0 * 1e-5) + (10.0 * 3e-5)),
        PricingCase(
            name: "codex cost applies gpt56 long context rates / terra",
            model: "gpt-5.6-terra",
            tokens: (272_001, 10, 20, 10),
            expected: (271_971.0 * 4e-6) + (10.0 * 4e-7) + (20.0 * 5e-6) + (10.0 * 1.8e-5)),
        PricingCase(
            name: "codex cost applies gpt56 long context rates / luna",
            model: "gpt-5.6-luna",
            tokens: (272_001, 10, 20, 10),
            expected: (271_971.0 * 4e-7) + (10.0 * 4e-8) + (20.0 * 5e-7) + (10.0 * 1.8e-6)),
        PricingCase(
            name: "codex cost bills gpt56 cache writes at one point two five x input / sol",
            model: "gpt-5.6-sol",
            tokens: (100, 10, 20, 5),
            expected: (70.0 * 4e-6) + (10.0 * 4e-7) + (20.0 * 5e-6) + (5.0 * 2e-5)),
        PricingCase(
            name: "codex API fast cost matches brief gpt56 scenarios / sol",
            model: "gpt-5.6-sol",
            tokens: (100_000, 20000, 0, 20000),
            priority: true,
            expected: 1.456,
            tolerance: 1e-12),
        PricingCase(
            name: "codex API fast cost matches brief gpt56 scenarios / terra",
            model: "gpt-5.6-terra",
            tokens: (100_000, 20000, 0, 20000),
            priority: true,
            expected: 0.808,
            tolerance: 1e-12),
        PricingCase(
            name: "codex API fast cost matches brief gpt56 scenarios / luna",
            model: "gpt-5.6-luna",
            tokens: (100_000, 20000, 0, 20000),
            priority: true,
            expected: 0.0808,
            tolerance: 1e-12),
        PricingCase(
            name: "codex priority cost multiplies standard cache write rates / sol",
            model: "gpt-5.6-sol",
            tokens: (100, 10, 20, 5),
            priority: true,
            expected: ((70.0 * 4e-6) + (10.0 * 4e-7) + (20.0 * 5e-6) + (5.0 * 2e-5)) * 2,
            tolerance: 1e-12),
        PricingCase(
            name: "codex priority cost multiplies standard cache write rates / terra",
            model: "gpt-5.6-terra",
            tokens: (100, 10, 20, 5),
            priority: true,
            expected: ((70.0 * 2e-6) + (10.0 * 2e-7) + (20.0 * 2.5e-6) + (5.0 * 1.2e-5)) * 2,
            tolerance: 1e-12),
        PricingCase(
            name: "codex priority cost multiplies standard cache write rates / luna",
            model: "gpt-5.6-luna",
            tokens: (100, 10, 20, 5),
            priority: true,
            expected: ((70.0 * 2e-7) + (10.0 * 2e-8) + (20.0 * 2.5e-7) + (5.0 * 1.2e-6)) * 2,
            tolerance: 1e-12),
        PricingCase(
            name: "codex priority cost multiplies standard cache write rates / modelWithoutCacheWriteSupport",
            model: "gpt-5.5",
            tokens: (100, 10, 20, 5),
            priority: true,
            expected: (90.0 * 1.25e-5) + (10.0 * 1.25e-6) + (5.0 * 7.5e-5),
            tolerance: 1e-12),
        PricingCase(
            name: "codex cost applies gpt54 and gpt55 long context rates to full session / gpt54",
            model: "gpt-5.4",
            tokens: (272_001, 0, 0, 10),
            expected: (272_001.0 * 5e-6) + (10.0 * 2.25e-5)),
        PricingCase(
            name: "codex cost applies gpt54 and gpt55 long context rates to full session / gpt55",
            model: "gpt-5.5",
            tokens: (272_001, 0, 0, 10),
            expected: (272_001.0 * 1e-5) + (10.0 * 4.5e-5)),
        PricingCase(
            name: "codex cost keeps normal rates at long context input boundary / gpt55",
            model: "gpt-5.5",
            tokens: (272_000, 0, 0, 128_000),
            expected: (272_000.0 * 5e-6) + (128_000.0 * 3e-5)),
        PricingCase(
            name: "codex cost applies long context rates to all cached and non cached input / gpt55",
            model: "gpt-5.5",
            tokens: (300_000, 200_000, 0, 10),
            expected: (200_000.0 * 1e-6) + (100_000.0 * 1e-5) + (10.0 * 4.5e-5)),
        PricingCase(
            name: "codex cost clamps cache reads to input tokens / gpt55",
            model: "gpt-5.5",
            tokens: (20, 500, 0, 5),
            expected: (20.0 * 5e-7) + (5.0 * 3e-5)),
        PricingCase(
            name: "codex cost does not double bill cached input tokens / cost",
            model: "gpt-5-codex",
            tokens: (1000, 900, 0, 10),
            expected: (100.0 * 1.25e-6) + (900.0 * 1.25e-7) + (10.0 * 1e-5)),
        PricingCase(
            name: "codex priority cost applies model specific fast rates / gpt54",
            model: "gpt-5.4",
            tokens: (100, 20, 0, 10),
            priority: true,
            expected: (80.0 * 5e-6) + (20.0 * 5e-7) + (10.0 * 3e-5)),
        PricingCase(
            name: "codex priority cost applies model specific fast rates / gpt55",
            model: "gpt-5.5",
            tokens: (100, 20, 0, 10),
            priority: true,
            expected: (80.0 * 1.25e-5) + (20.0 * 1.25e-6) + (10.0 * 7.5e-5)),
        PricingCase(
            name: "codex priority cost applies model specific fast rates / gpt54Mini",
            model: "gpt-5.4-mini",
            tokens: (100, 20, 0, 10),
            priority: true,
            expected: (80.0 * 1.5e-6) + (20.0 * 1.5e-7) + (10.0 * 9e-6)),
        PricingCase(
            name: "codex priority cost is unavailable for long context requests / gpt55",
            model: "gpt-5.5",
            tokens: (272_001, 0, 0, 10),
            priority: true,
            expected: nil),
        PricingCase(
            name: "codex priority cost is unavailable for long context requests / gpt56Sol",
            model: "gpt-5.6-sol",
            tokens: (272_001, 0, 0, 10),
            priority: true,
            expected: nil),
        PricingCase(
            name: "codex priority cost is unavailable for long context requests / gpt56Terra",
            model: "gpt-5.6-terra",
            tokens: (272_001, 0, 0, 10),
            priority: true,
            expected: nil),
        PricingCase(
            name: "codex priority cost is unavailable for long context requests / gpt56Luna",
            model: "gpt-5.6-luna",
            tokens: (272_001, 0, 0, 10),
            priority: true,
            expected: nil),
        PricingCase(
            name: "codex priority cost is unavailable for long context requests / gpt54Mini",
            model: "gpt-5.4-mini",
            tokens: (272_001, 0, 0, 10),
            priority: true,
            expected: nil),
        PricingCase(
            name: "codex priority cost counts only input tokens toward the limit / eligible",
            model: "gpt-5.5",
            tokens: (200_000, 100_000, 0, 10),
            priority: true,
            expected: (100_000.0 * 1.25e-5) + (100_000.0 * 1.25e-6) + (10.0 * 7.5e-5)),
        PricingCase(
            name: "codex priority cost counts only input tokens toward the limit / boundary",
            model: "gpt-5.5",
            tokens: (272_000, 0, 0, 10),
            priority: true,
            expectAvailable: true),
        PricingCase(
            name: "codex priority cost counts only input tokens toward the limit / overLimit",
            model: "gpt-5.5",
            tokens: (272_001, 0, 0, 10),
            priority: true,
            expected: nil),
        PricingCase(
            name: "codex priority cost remains available at priority input boundary / gpt55",
            model: "gpt-5.5",
            tokens: (272_000, 0, 0, 10),
            priority: true,
            expected: (272_000.0 * 1.25e-5) + (10.0 * 7.5e-5)),
        PricingCase(
            name: "codex cost supports gpt55 pro bundled fallback / cost",
            model: "openai/gpt-5.5-pro-2026-04-23",
            expected: (100.0 * 3e-5) + (5.0 * 1.8e-4)),
        PricingCase(
            name: "claude cost supports opus41 dated variant / cost",
            model: "claude-opus-4-1-20250805",
            tokens: (10, 0, 0, 5),
            provider: .claude,
            directCatalog: true,
            expectAvailable: true),
        PricingCase(
            name: "claude cost supports opus46 dated variant / cost",
            model: "claude-opus-4-6-20260205",
            tokens: (10, 0, 0, 5),
            provider: .claude,
            directCatalog: true,
            expectAvailable: true),
        PricingCase(
            name: "claude cost supports opus47 / cost",
            model: "claude-opus-4-7",
            tokens: (10, 0, 0, 5),
            provider: .claude,
            directCatalog: true,
            expected: (10.0 * 5e-6) + (5.0 * 2.5e-5)),
        PricingCase(
            name: "claude cost supports opus48 / cost",
            model: "claude-opus-4-8",
            tokens: (10, 0, 0, 5),
            provider: .claude,
            expected: (10.0 * 5e-6) + (5.0 * 2.5e-5)),
        PricingCase(
            name: "claude cost supports fable5 bundled fallback / cost",
            model: "claude-fable-5",
            tokens: (100, 20, 10, 5),
            provider: .claude,
            expected: (100.0 * 1e-5) + (20.0 * 1e-6) + (10.0 * 1.25e-5) + (5.0 * 5e-5)),
        PricingCase(
            name: "claude cost prices one hour cache writes separately / cost",
            model: "claude-fable-5",
            tokens: (100, 20, 30, 5),
            written1h: 20,
            provider: .claude,
            expected: (100.0 * 1e-5) + (20.0 * 1e-6) + (10.0 * 1.25e-5) + (20.0 * 2e-5) + (5.0 * 5e-5)),
        PricingCase(
            name: "claude sonnet46 uses standard pricing across full context / cost",
            model: "claude-sonnet-4-6",
            tokens: (0, 0, 240_000, 0),
            provider: .claude,
            expected: 240_000.0 * 3.75e-6),
        PricingCase(
            name: "claude cost returns nil for unknown models / cost",
            model: "glm-4.6",
            tokens: (100, 500, 0, 40),
            provider: .claude,
            directCatalog: true,
            expected: nil),
        PricingCase(
            name: "unattributed codex usage stays unpriced despite a catalog collision",
            model: CostUsagePricing.codexUnattributedModel,
            expected: nil,
            catalogPrices: #"{"openai":{"unknown":{"input":99,"output":199}}}"#),
        PricingCase(
            name: "codex cost does not cross charge an unknown provider prefix",
            model: "unlisted-route/deepseek-v4-flash",
            tokens: (100, 0, 0, 5),
            expected: nil,
            catalogPrices: #"""
            {
            "openai":{"deepseek-v4-flash":{"input":99,"output":199}},
            "unlisted-route":{"deepseek-v4-flash":{"input":1,"output":1}}
            }
            """#),
        PricingCase(
            name: "codex priority cost multiplies models dev standard pricing",
            model: "gpt-5.6-sol",
            tokens: (100_000, 20000, 0, 20000),
            priority: true,
            expected: 2.02,
            tolerance: 1e-12,
            catalogPrices: #"{"openai":{"gpt-5.6-sol":{"input":5,"output":30,"cache_read":0.5,"cache_write":6.25}}}"#),
        PricingCase(
            name: "codex models dev cached fallback uses long context input rate when cache read is absent",
            model: "gpt-5.5",
            tokens: (300_000, 200_000, 0, 10),
            expected: (100_000.0 * 10e-6) + (200_000.0 * 10e-6) + (10.0 * 45e-6),
            catalogPrices: #"""
            {
            "openai":{"gpt-5.5":{"input":5,"output":30,"context_over_200k":{"input":10,"output":45}}}
            }
            """#),
        PricingCase(
            name: "codex models dev falls back bundled long context rates when catalog omits them",
            model: "gpt-5.6-sol",
            tokens: (272_001, 0, 0, 10),
            expected: (272_001.0 * 8e-6) + (10.0 * 3e-5),
            catalogPrices: #"{"openai":{"gpt-5.6-sol":{"input":4,"output":20,"cache_read":0.4}}}"#),
        PricingCase(
            name: "codex models dev overrides every gpt56 long context token bucket",
            model: "gpt-5.6-sol",
            tokens: (272_001, 100_000, 50000, 10),
            expected: (122_001.0 * 11e-6) + (100_000.0 * 1.1e-6) + (50000.0 * 13.75e-6) + (10.0 * 22e-6),
            catalogPrices: #"""
            {
              "openai": {
                "gpt-5.6-sol": {
                  "input": 1,
                  "output": 2,
                  "cache_read": 0.1,
                  "cache_write": 1.25,
                  "context_over_200k": {
                    "input": 11,
                    "output": 22,
                    "cache_read": 1.1,
                    "cache_write": 13.75
                  }
                }
              }
            }
            """#),
        PricingCase(
            name: "codex cost prefers models dev cache over bundled fallback",
            model: "openai/gpt-5.5",
            expected: (90.0 * 10e-6) + (10.0 * 1e-6) + (5.0 * 20e-6),
            catalogPrices: #"{"openai":{"gpt-5.5":{"input":10,"output":20,"cache_read":1}}}"#),
        PricingCase(
            name: "codex cost falls back to bundled pricing when models dev misses provider model",
            model: "openai/gpt-5.5",
            expected: (90.0 * 5e-6) + (10.0 * 5e-7) + (5.0 * 3e-5),
            catalogPrices: #"{"anthropic":{"gpt-5.5":{"input":10,"output":20,"cache_read":1}}}"#),
        PricingCase(
            name: "claude cost applies long context rates across cache write durations",
            model: "claude-threshold-model",
            tokens: (0, 0, 240_000, 0),
            written1h: 120_000,
            provider: .claude,
            expected: (120_000.0 * 12e-6) + (120_000.0 * 7.5e-6),
            catalogPrices: #"""
            {
              "anthropic": {
                "claude-threshold-model": {
                  "input": 3,
                  "output": 15,
                  "cache_read": 0.3,
                  "cache_write": 3.75,
                  "context_over_200k": {
                    "input": 6,
                    "output": 22.5,
                    "cache_read": 0.6,
                    "cache_write": 7.5
                  }
                }
              }
            }
            """#),
        PricingCase(
            name: "claude cost prefers models dev cache with threshold pricing",
            model: "claude-sonnet-4-6",
            tokens: (200_010, 5, 5, 5),
            provider: .claude,
            expected: (200_010.0 * 6e-6) + (5.0 * 0.6e-6) + (5.0 * 7.5e-6) + (5.0 * 22.5e-6),
            catalogPrices: #"""
            {
              "anthropic": {
                "claude-sonnet-4-6": {
                  "input": 3,
                  "output": 15,
                  "cache_read": 0.3,
                  "cache_write": 3.75,
                  "context_over_200k": {
                    "input": 6,
                    "output": 22.5,
                    "cache_read": 0.6,
                    "cache_write": 7.5
                  }
                }
              }
            }
            """#),
        PricingCase(
            name: "claude cost rejects an ambiguous bare model catalog collision",
            model: "shared-model",
            tokens: (100, 0, 0, 5),
            provider: .claude,
            expected: nil,
            catalogPrices: #"""
            {
            "openai":{"shared-model":{"input":1,"output":2}},
            "google":{"shared-model":{"input":3,"output":4}}
            }
            """#),
    ])
    func `pricing preserves model rates catalog overrides and token boundaries`(testCase: PricingCase) throws {
        let root: URL
        if let prices = testCase.catalogPrices {
            let object = try JSONSerialization.jsonObject(with: Data(prices.utf8))
            let pricesByProvider = try #require(object as? [String: [String: [String: Any]]])
            root = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON(pricesByProvider))
        } else {
            root = try Self.cacheRoot()
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = testCase.directCatalog ? ModelsDevCatalog(providers: [:]) : nil
        let cost: Double? = if testCase.provider == .claude {
            CostUsagePricing.claudeCostUSD(
                model: testCase.model,
                inputTokens: testCase.tokens.input,
                cacheReadInputTokens: testCase.tokens.cached,
                cacheCreationInputTokens: testCase.tokens.written,
                cacheCreationInputTokens1h: testCase.written1h,
                outputTokens: testCase.tokens.output,
                modelsDevCatalog: catalog,
                modelsDevCacheRoot: root)
        } else if testCase.priority {
            CostUsagePricing.codexPriorityCostUSD(
                model: testCase.model,
                inputTokens: testCase.tokens.input,
                cachedInputTokens: testCase.tokens.cached,
                cacheWriteInputTokens: testCase.tokens.written,
                outputTokens: testCase.tokens.output,
                modelsDevCatalog: catalog,
                modelsDevCacheRoot: root)
        } else {
            CostUsagePricing.codexCostUSD(
                model: testCase.model,
                inputTokens: testCase.tokens.input,
                cachedInputTokens: testCase.tokens.cached,
                outputTokens: testCase.tokens.output,
                cacheWriteInputTokens: testCase.tokens.written,
                modelsDevCatalog: catalog,
                modelsDevCacheRoot: root)
        }
        if testCase.expectAvailable {
            #expect(cost != nil, "\(testCase.name)")
        } else if let tolerance = testCase.tolerance {
            #expect(try abs(#require(cost) - (try #require(testCase.expected))) < tolerance, "\(testCase.name)")
        } else {
            #expect(cost == testCase.expected, "\(testCase.name)")
        }
    }

    @Test
    func `normalizes codex model variants exactly`() {
        #expect(CostUsagePricing.normalizeCodexModel("openai/gpt-5-codex") == "gpt-5-codex")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.2-codex") == "gpt-5.2-codex")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.1-codex-max") == "gpt-5.1-codex-max")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.4-pro-2026-03-05") == "gpt-5.4-pro")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.4-mini-2026-03-17") == "gpt-5.4-mini")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.4-nano-2026-03-17") == "gpt-5.4-nano")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.5-2026-04-23") == "gpt-5.5")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.5-pro-2026-04-23") == "gpt-5.5-pro")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.3-codex-2026-03-05") == "gpt-5.3-codex")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.3-codex-spark") == "gpt-5.3-codex-spark")
        #expect(CostUsagePricing.normalizeCodexModel("openai/gpt-5.6-sol") == "gpt-5.6-sol")
        #expect(CostUsagePricing.normalizeCodexModel("openai/gpt-5.6-terra") == "gpt-5.6-terra")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.6-luna") == "gpt-5.6-luna")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.6") == "gpt-5.6-sol")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-reserve") == "gpt-5.6-luna")
        #expect(CostUsagePricing.normalizeCodexModel("openai/gpt-reserve") == "gpt-5.6-luna")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-daybreak-blue-latest") == "gpt-5.6-sol")
        #expect(CostUsagePricing.normalizeCodexModel("openai/gpt-daybreak-blue-latest") == "gpt-5.6-sol")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-daybreak-red-latest") == "gpt-5.6-cyber")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.6-cyber") == "gpt-5.6-cyber")
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.5-cyber") == "gpt-5.5-cyber")
        // Fictitious dated suffixes only exercise normalize stripping (not released snapshot IDs).
        #expect(CostUsagePricing.normalizeCodexModel("gpt-5.6-sol-2099-01-01") == "gpt-5.6-sol")
        #expect(CostUsagePricing.normalizeCodexModel("openai/gpt-5.6-terra-2099-01-01") == "gpt-5.6-terra")
    }

    @Test(arguments: [
        ("opencode-go/deepseek-v4-flash", (100.0 * 0.07e-6) + (5.0 * 0.14e-6)),
        ("opencode-free/deepseek-v4-flash-free", 0.0),
        ("kimi-coding/k3", 0.0),
        ("deepseek/deepseek-v4-flash", (100.0 * 0.14e-6) + (5.0 * 0.28e-6)),
    ] as [(String, Double)])
    func `codex cost resolves OpenCodex provider qualified models`(model: String, expected: Double) throws {
        let root = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "deepseek": [
                "deepseek-v4-flash": ["input": 0.14, "output": 0.28],
            ],
            "kimi-for-coding": [
                "k3": ["input": 0, "output": 0],
            ],
            "opencode": [
                "deepseek-v4-flash-free": ["input": 0, "output": 0],
            ],
            "opencode-go": [
                "deepseek-v4-flash": ["input": 0.07, "output": 0.14],
            ],
        ]))

        let cost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 5,
            modelsDevCacheRoot: root)
        #expect(cost == expected)
    }

    @Test
    func `codex models dev falls back from gpt56 alias to canonical sol pricing`() throws {
        let canonicalOnlyRoot = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.6-sol": ["input": 7, "output": 31],
            ],
        ]))
        let aliasAndCanonicalRoot = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.6": ["input": 3, "output": 13],
                "gpt-5.6-sol": ["input": 7, "output": 31],
            ],
        ]))

        let canonicalFallback = CostUsagePricing.codexCostUSD(
            model: "gpt-5.6",
            inputTokens: 100,
            cachedInputTokens: 0,
            outputTokens: 0,
            modelsDevCacheRoot: canonicalOnlyRoot)
        let exactAlias = CostUsagePricing.codexCostUSD(
            model: "gpt-5.6",
            inputTokens: 100,
            cachedInputTokens: 0,
            outputTokens: 0,
            modelsDevCacheRoot: aliasAndCanonicalRoot)

        #expect(canonicalFallback == 100.0 * 7e-6)
        #expect(exactAlias == 100.0 * 3e-6)
    }

    @Test
    func `codex pricing key distinguishes an empty long context block from no block`() throws {
        let withoutLongContext = try Self.modelsDevArtifact(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.6-sol": ["input": 5, "output": 30],
            ],
        ]))
        let withEmptyLongContext = try Self.modelsDevArtifact(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.6-sol": [
                    "input": 5,
                    "output": 30,
                    "context_over_200k": [:],
                ],
            ],
        ]))

        let withoutKey = CostUsagePricingKey.codex(
            modelsDevArtifact: withoutLongContext,
            formulaVersion: 1)
        let withEmptyKey = CostUsagePricingKey.codex(
            modelsDevArtifact: withEmptyLongContext,
            formulaVersion: 1)

        #expect(withoutKey != withEmptyKey)
    }

    @Test
    func `codex pricing fingerprint records API fast USD definition`() {
        let fingerprint = CostUsagePricing.codexBuiltInPricingFingerprint()

        #expect(fingerprint.contains("fastPricingDefinition=api-fast-usd-v1"))
    }

    @Test
    func `codex models dev pricing uses codex long context threshold`() throws {
        let root = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.5": [
                    "input": 5,
                    "output": 30,
                    "cache_read": 0.5,
                    "context_over_200k": ["input": 10, "output": 45, "cache_read": 1],
                ],
            ],
        ]))

        let atBoundary = CostUsagePricing.codexCostUSD(
            model: "gpt-5.5",
            inputTokens: 272_000,
            cachedInputTokens: 0,
            outputTokens: 10,
            modelsDevCacheRoot: root)
        let aboveBoundary = CostUsagePricing.codexCostUSD(
            model: "gpt-5.5",
            inputTokens: 272_001,
            cachedInputTokens: 0,
            outputTokens: 10,
            modelsDevCacheRoot: root)

        #expect(atBoundary == (272_000.0 * 5e-6) + (10.0 * 3e-5))
        #expect(aboveBoundary == (272_001.0 * 1e-5) + (10.0 * 4.5e-5))
    }

    @Test
    func `codex aggregate pricing uses safe base rates and rejects aggregates above thresholds`() throws {
        let emptyRoot = try Self.cacheRoot()
        let bundledBelowThreshold = CostUsagePricing.codexCostUSD(
            aggregate: true,
            model: "gpt-5.6-sol",
            inputTokens: 200_000,
            cachedInputTokens: 0,
            outputTokens: 100,
            modelsDevCacheRoot: emptyRoot)
        let bundledAtThreshold = CostUsagePricing.codexCostUSD(
            aggregate: true,
            model: "gpt-5.6-sol",
            inputTokens: 272_000,
            cachedInputTokens: 0,
            outputTokens: 100,
            modelsDevCacheRoot: emptyRoot)
        let bundledAboveThreshold = CostUsagePricing.codexCostUSD(
            aggregate: true,
            model: "gpt-5.6-sol",
            inputTokens: 400_000,
            cachedInputTokens: 0,
            outputTokens: 100,
            modelsDevCacheRoot: emptyRoot)
        let linear = CostUsagePricing.codexCostUSD(
            aggregate: true,
            model: "gpt-5.4-mini",
            inputTokens: 400_000,
            cachedInputTokens: 100_000,
            outputTokens: 100,
            modelsDevCacheRoot: emptyRoot)
        let catalogThresholdRoot = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "aggregate-threshold-model": [
                    "input": 5,
                    "output": 30,
                    "context_over_200k": ["input": 10, "output": 45],
                ],
            ],
        ]))
        let catalogAtThreshold = CostUsagePricing.codexCostUSD(
            aggregate: true,
            model: "aggregate-threshold-model",
            inputTokens: 200_000,
            cachedInputTokens: 0,
            outputTokens: 100,
            modelsDevCacheRoot: catalogThresholdRoot)
        let catalogAboveThreshold = CostUsagePricing.codexCostUSD(
            aggregate: true,
            model: "aggregate-threshold-model",
            inputTokens: 200_001,
            cachedInputTokens: 0,
            outputTokens: 100,
            modelsDevCacheRoot: catalogThresholdRoot)

        #expect(bundledBelowThreshold == (200_000.0 * 4e-6) + (100.0 * 20e-6))
        #expect(bundledAtThreshold == (272_000.0 * 4e-6) + (100.0 * 20e-6))
        #expect(bundledAboveThreshold == nil)
        #expect(linear == (300_000.0 * 7.5e-7) + (100_000.0 * 7.5e-8) + (100.0 * 4.5e-6))
        #expect(catalogAtThreshold == (200_000.0 * 5e-6) + (100.0 * 30e-6))
        #expect(catalogAboveThreshold == nil)
    }
}

extension CostUsagePricingTests {
    @Test
    func `codex models dev uses bundled short cache rates only when catalog omits them`() throws {
        let missingRoot = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.6-sol": ["input": 4, "output": 20],
            ],
        ]))
        let explicitZeroRoot = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.6-sol": ["input": 4, "output": 20, "cache_read": 0, "cache_write": 0],
            ],
        ]))

        let missing = CostUsagePricing.codexCostUSD(
            model: "gpt-5.6-sol",
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 0,
            cacheWriteInputTokens: 20,
            modelsDevCacheRoot: missingRoot)
        let explicitZero = CostUsagePricing.codexCostUSD(
            model: "gpt-5.6-sol",
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 0,
            cacheWriteInputTokens: 20,
            modelsDevCacheRoot: explicitZeroRoot)

        #expect(missing == (70.0 * 4e-6) + (10.0 * 4e-7) + (20.0 * 5e-6))
        #expect(explicitZero == 70.0 * 4e-6)
    }

    @Test
    func `codex cost returns zero for research preview fallback model`() throws {
        let root = try Self.cacheRoot()
        let cost = CostUsagePricing.codexCostUSD(
            model: "gpt-5.3-codex-spark",
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 5,
            modelsDevCacheRoot: root)
        #expect(cost == 0)
        #expect(CostUsagePricing.codexDisplayLabel(model: "gpt-5.3-codex-spark") == "Research Preview")
        #expect(CostUsagePricing.codexDisplayLabel(model: "gpt-5.2-codex") == nil)
    }

    @Test
    func `codex cost lets models dev override research preview fallback`() throws {
        let root = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-5.3-codex-spark": ["input": 2, "output": 8, "cache_read": 0.2],
            ],
        ]))

        let cost = CostUsagePricing.codexCostUSD(
            model: "gpt-5.3-codex-spark",
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 5,
            modelsDevCacheRoot: root)

        let expected = (90.0 * 2e-6) + (10.0 * 0.2e-6) + (5.0 * 8e-6)
        #expect(cost == expected)
        #expect(CostUsagePricing.codexDisplayLabel(model: "gpt-5.3-codex-spark") == "Research Preview")
    }

    @Test
    func `normalizes claude opus41 dated variants`() {
        #expect(CostUsagePricing.normalizeClaudeModel("claude-opus-4-1-20250805") == "claude-opus-4-1")
    }

    @Test
    func `claude cost preserves historical sonnet46 long context pricing`() throws {
        let emptyCacheRoot = try Self.cacheRoot()
        let historical = CostUsagePricing.claudeCostUSD(
            model: "claude-sonnet-4-6",
            inputTokens: 240_000,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 0,
            pricingDate: Date(timeIntervalSince1970: 1_773_359_999),
            modelsDevCacheRoot: emptyCacheRoot)
        let current = CostUsagePricing.claudeCostUSD(
            model: "claude-sonnet-4-6",
            inputTokens: 240_000,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 0,
            pricingDate: Date(timeIntervalSince1970: 1_773_360_000),
            modelsDevCacheRoot: emptyCacheRoot)

        #expect(historical == 1.44)
        #expect(current == 0.72)
    }

    @Test
    func `claude cost ignores stale sonnet46 threshold catalog after cutover`() throws {
        let cacheRoot = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "anthropic": [
                "claude-sonnet-4-6": [
                    "input": 3,
                    "output": 15,
                    "cache_read": 0.3,
                    "cache_write": 3.75,
                    "context_over_200k": ["input": 6, "output": 22.5, "cache_read": 0.6, "cache_write": 7.5],
                ],
            ],
        ]))
        let cost = CostUsagePricing.claudeCostUSD(
            model: "claude-sonnet-4-6",
            inputTokens: 240_000,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 0,
            pricingDate: Date(timeIntervalSince1970: 1_773_360_000),
            modelsDevCacheRoot: cacheRoot)

        #expect(cost == 0.72)
    }

    @Test(arguments: [
        ("deepseek-v4-flash", 100, (100.0 * 0.14e-6) + (5.0 * 0.28e-6)),
        ("opencode-go/deepseek-v4-flash", 100, (100.0 * 0.07e-6) + (5.0 * 0.14e-6)),
        ("claude-sonnet-4-6", 10, (10.0 * 3e-6) + (5.0 * 15e-6)),
    ] as [(String, Int, Double)])
    func `claude cost prices bare first-party model IDs from vendor catalogs`(
        model: String, input: Int, expected: Double) throws
    {
        let root = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "anthropic": [
                "claude-sonnet-4-6": ["input": 3, "output": 15],
                "deepseek-v4-flash": ["input": 99, "output": 199],
            ],
            "openai": [
                "claude-sonnet-4-6": ["input": 1, "output": 2],
            ],
            "deepseek": [
                "deepseek-v4-flash": ["input": 0.14, "output": 0.28],
            ],
            "opencode-go": [
                "deepseek-v4-flash": ["input": 0.07, "output": 0.14],
            ],
        ]))

        let cost = CostUsagePricing.claudeCostUSD(
            model: model,
            inputTokens: input,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 5,
            modelsDevCacheRoot: root)
        #expect(cost == expected)
        #expect(CostUsagePricing.claudeModelsDevPricingTargets(for: "deepseek-v4-flash").first?.providerID
            == "deepseek")
        #expect(CostUsagePricing.claudeModelsDevPricingTargets(for: "claude-sonnet-4-6").first?.providerID
            == "anthropic")
        #expect(Set(CostUsagePricing.claudeFirstPartyModelsDevProviderIDs).isSuperset(of: [
            "anthropic",
            "openai",
            "google",
            "moonshot",
            "kimi-for-coding",
            "minimax",
            "deepseek",
        ]))
    }

    @Test
    func `claude cost does not cross charge a prefixed route onto first-party rates`() throws {
        let root = try Self.seedModelsDevCache(CostUsagePricingFixtures.catalogJSON([
            "deepseek": [
                "deepseek-v4-flash": ["input": 0.14, "output": 0.28],
            ],
        ]))

        let cost = CostUsagePricing.claudeCostUSD(
            model: "opencode-go/deepseek-v4-flash",
            inputTokens: 100,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 5,
            modelsDevCacheRoot: root)
        let unknownRoute = CostUsagePricing.claudeCostUSD(
            model: "unknown-route/deepseek-v4-flash",
            inputTokens: 100,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 5,
            modelsDevCacheRoot: root)

        #expect(cost == nil)
        #expect(unknownRoute == nil)
    }

    private static func seedModelsDevCache(_ json: String) throws -> URL {
        let root = try Self.cacheRoot()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(json.utf8))
        ModelsDevCache.save(catalog: catalog, fetchedAt: Date(), cacheRoot: root)
        return root
    }

    private static func modelsDevArtifact(_ json: String) throws -> ModelsDevCacheArtifact {
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(json.utf8))
        return ModelsDevCacheArtifact(
            version: ModelsDevCache.artifactVersion,
            fetchedAt: Date(timeIntervalSince1970: 0),
            catalog: catalog)
    }

    private static func cacheRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-pricing-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test(arguments: ["terra", "luna", "sol", "undated-terra"])
    func `historical pricing respects explicit July boundaries and missing dates`(scenario: String) throws {
        let root = try Self.cacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = scenario == "undated-terra" ? "gpt-5.6-terra" : "gpt-5.6-" + scenario
        func cost(at date: Date?) -> Double? {
            CostUsagePricing.codexCostUSD(
                model: model,
                inputTokens: 100,
                cachedInputTokens: 10,
                outputTokens: 5,
                pricingDate: date,
                modelsDevCacheRoot: root)
        }
        // Absolute dates pin the published boundary independently of the implementation's cutoff.
        let before = cost(at: scenario == "undated-terra" ? nil : Date(timeIntervalSince1970: 1_785_369_599))
        let after = cost(at: Date(timeIntervalSince1970: 1_785_369_601))
        switch scenario {
        case "terra":
            #expect(before == (90.0 * 2.5e-6) + (10.0 * 2.5e-7) + (5.0 * 1.5e-5))
            #expect(after == (90.0 * 2e-6) + (10.0 * 2e-7) + (5.0 * 1.2e-5))
            #expect((before ?? 0) > (after ?? 0))
        case "luna":
            #expect(before == (90.0 * 1e-6) + (10.0 * 1e-7) + (5.0 * 6e-6))
            #expect(after == (90.0 * 2e-7) + (10.0 * 2e-8) + (5.0 * 1.2e-6))
            #expect((before ?? 0) > (after ?? 0))
        default:
            #expect(before == after)
        }
    }
}
