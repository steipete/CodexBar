import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite(.serialized)
struct FireworksUsageFetcherTests {
    @Test
    func `refreshes reuse the strategy but resolve the current key and account`() async throws {
        let pipeline = FireworksProviderDescriptor.descriptor.fetchPlan.pipeline
        let configured = ProviderCutoverTestSupport.context(environment: [
            "CODEXBAR_FIREWORKS_API_KEY": "first", "CODEXBAR_FIREWORKS_ACCOUNT_SLUG": "team",
        ])
        let legacy = ProviderCutoverTestSupport.context(environment: ["FIREWORKS_KEY": "second"])
        let first = try #require(await pipeline.resolveStrategies(configured).first as? ScriptFetchStrategy)
        let next = try #require(await pipeline.resolveStrategies(legacy).first as? ScriptFetchStrategy)
        #expect(first === next)
        #expect(first.resolveValues(configured)?.secrets == ["FIREWORKS_API_KEY": "first"])
        #expect(first.resolveValues(configured)?.settings == ["ACCOUNT_SLUG": "team"])
        #expect(next.resolveValues(legacy)?.secrets == ["FIREWORKS_API_KEY": "second"])
        #expect(next.resolveValues(legacy)?.settings.isEmpty == true)
    }

    @Test
    func `presents an unbounded billing summary as API spend`() {
        let snapshot = Self.snapshot(limit: 0)

        let presentation = FireworksProviderDescriptor.descriptor.presentation.cost(snapshot: snapshot)

        #expect(presentation.menuCardStyle == .apiSpend)
        #expect(FireworksProviderDescriptor.descriptor.presentation.menuCard.providerCostIsRequiredUsage)
        #expect(!OpenAIAPIProviderDescriptor.descriptor.presentation.menuCard.providerCostIsRequiredUsage)
    }

    @Test
    func `presents a configured spend limit as a generic budget`() {
        let snapshot = Self.snapshot(limit: 100)

        let presentation = FireworksProviderDescriptor.descriptor.presentation.cost(snapshot: snapshot)

        #expect(presentation.menuCardStyle == .generic)
    }

    @Test @MainActor
    func `shows billing spend when cost summary is disabled`() {
        let snapshot = Self.snapshot(limit: 0)

        let model = ProviderMenuCardTestFixture.make(
            provider: .fireworks,
            metadata: FireworksProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            costSummaryInlineEnabled: false,
            hidePersonalInfo: false,
            now: snapshot.updatedAt)

        #expect(model.providerCost?.title == "API spend")
        #expect(model.providerCost?.spendLine == "Last 30 days: $62.99")
    }

    @Test @MainActor
    func `keeps billing spend visible when the provider changes its period label`() {
        let snapshot = Self.snapshot(limit: 0, period: "Trailing month")

        let model = ProviderMenuCardTestFixture.make(
            provider: .fireworks,
            metadata: FireworksProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            costSummaryInlineEnabled: false,
            hidePersonalInfo: false,
            now: snapshot.updatedAt)

        #expect(model.providerCost?.title == "API spend")
        #expect(model.providerCost?.spendLine == "Trailing month: $62.99")
    }

    private static func snapshot(limit: Double, period: String = "Last 30 days") -> UsageSnapshot {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 62.99, limit: limit, currencyCode: "USD", period: period, updatedAt: now),
            updatedAt: now)
    }
}
