import AppKit
import Foundation
import Testing
import XCTest
@testable import CodexBar
@testable import CodexBarCore

struct OpenRouterSharingTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `activity namespaces reach sharing only as public families with original provider totals`(
        engine: ProviderPluginEngineKind) async throws
    {
        let dashboard = try await OpenRouterSharingFixture.dashboard(engine: engine)
        let group = try #require(dashboard.groups.first)
        #expect(group.modelHistoryCompleteness == .complete)
        #expect(group.totalTokens == 900)
        #expect(group.tokenMix.reasoningTokens == 140)
        #expect(group.totalCost == 0.9375)
        #expect(group.providers.first?.tokensAreLowerBound == false)
        #expect(group.providers.first?.costIsLowerBound == false)
        #expect(Set(group.models.map(\.modelName)) == [
            "openai/gpt-4o", "acme-namespace/gpt-private-fixture",
            "anthropic/claude-sonnet-4", "private-vendor/unknown-fixture",
        ])

        let payload = try #require(ShareStatsBuilder.make(model: dashboard))
        #expect(payload.totalTokens == 900)
        #expect(!payload.hasPartialTokens)
        #expect(payload.providers.count == 1)
        #expect(payload.providers.first?.provider == .openrouter)
        #expect(payload.providers.first?.totalTokens == 900)
        #expect(payload.providers.first?.estimatedCost == 0.9375)
        #expect(payload.currencies.first?.currencyCode == "USD")
        #expect(payload.currencies.first?.estimatedCost == 0.9375)
        #expect(payload.currencies.first?.isPartial == false)
        #expect(payload.topModels == [
            ShareStatsModelPayload(
                provider: .openrouter,
                providerName: "OpenRouter",
                modelName: "GPT",
                currencyCode: "USD",
                totalTokens: 700,
                estimatedCost: 0.75),
            ShareStatsModelPayload(
                provider: .openrouter,
                providerName: "OpenRouter",
                modelName: "Claude",
                currencyCode: "USD",
                totalTokens: 150,
                estimatedCost: 0.125),
        ])
        let text = ShareStatsFormatting.text(payload)
        #expect(text.contains("GPT"))
        #expect(text.contains("Claude"))
        #expect(text.contains("OpenRouter"))
        for raw in group.models.map(\.modelName) + ["acme-namespace", "private-vendor", "endpoint-"] {
            #expect(!text.contains(raw))
        }
    }
}

private enum OpenRouterSharingFixture {
    static func dashboard(engine: ProviderPluginEngineKind) async throws -> SpendDashboardModel {
        let snapshot = try await OpenRouterReasoningTestSupport.snapshot(engine: engine, activityBody: #"""
        {"data":[
          {"date":"2026-08-17","model_permaslug":"openai/gpt-4o","endpoint_id":"endpoint-a",
           "prompt_tokens":400,"completion_tokens":100,"reasoning_tokens":120,"requests":1,"usage":0.5},
          {"date":"2026-08-17","model_permaslug":"acme-namespace/gpt-private-fixture","endpoint_id":"endpoint-b",
           "prompt_tokens":200,"completion_tokens":0,"reasoning_tokens":20,"requests":1,"usage":0.25},
          {"date":"2026-08-16","model_permaslug":"anthropic/claude-sonnet-4","endpoint_id":"endpoint-c",
           "prompt_tokens":100,"completion_tokens":50,"reasoning_tokens":0,"requests":1,"usage":0.125},
          {"date":"2026-08-16","model_permaslug":"private-vendor/unknown-fixture","endpoint_id":"endpoint-d",
           "prompt_tokens":30,"completion_tokens":20,"requests":1,"usage":0.0625}
        ]}
        """#)
        let cost = try #require(snapshot.costUsage)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return SpendDashboardModel.build(
            inputs: [.init(provider: .openrouter, displayName: "OpenRouter", snapshot: cost)],
            requestedDays: 30,
            now: OpenRouterReasoningTestSupport.now,
            calendar: calendar)
    }
}
