import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct HetznerProviderTests {
    @Test @MainActor
    func `menu card and CLI each show one monthly total`() throws {
        let metadata = HetznerProviderDescriptor.descriptor.metadata
        #expect(metadata.displayName == "Hetzner")
        let period = "This month (UTC, excl. VAT)"
        let now = Date(timeIntervalSince1970: 1_798_085_000)
        let snapshot = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 2.50, limit: 0, currencyCode: "EUR", period: period, updatedAt: now),
            details: [ProviderDetailSection(title: "Spend", rows: [.init(label: period, value: "€2.50")])],
            updatedAt: now)
        let model = ProviderMenuCardTestFixture.make(
            provider: .hetzner,
            metadata: metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            costSummaryInlineEnabled: false,
            hidePersonalInfo: false,
            now: now)

        #expect(model.providerCost?.spendLine == "\(period): €2.50")
        #expect(model.providerCost?.percentUsed == nil)
        #expect(model.metrics.isEmpty)
        #expect(model.providerDetails.isEmpty)

        let text = CLIRenderer.renderText(
            provider: .hetzner,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: metadata.displayName, status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.components(separatedBy: "\n").filter { $0.contains("€") } == ["\(period): €2.50"])
    }
}
