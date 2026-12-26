import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct HetznerScreenshotRenderTests {
    @Test
    func `Hetzner card shows next invoice spend and combined key caps`() throws {
        let now = Date(timeIntervalSince1970: 1_798_085_000)
        let snapshot = try Self.liveShapedSnapshot(now: now)
        let model = ProviderMenuCardTestFixture.make(
            provider: .hetzner,
            metadata: HetznerProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            hidePersonalInfo: true,
            now: now)

        #expect(model.planText == "Est. invoice: €0.38")
        #expect(model.metrics.map(\.title) == ["API key limit"])
        #expect(model.providerCost?.spendLine == "Est. project invoice (excl. VAT): €0.38")
        #expect(model.providerDetails.map(\.title) == ["Spend", "Inference tokens"])
        #expect(model.providerDetails[1].rows.map(\.label) == ["token-1", "token-2"])

        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_HETZNER_SCREENSHOT_DIR"] else { return }
        let view = UsageMenuCardView(model: model, width: 320)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .dark)
            .environment(\.displayScale, 2)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("hetzner-menu-card.png"))
    }

    private static func liveShapedSnapshot(now: Date) throws -> UsageSnapshot {
        try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 1.7685,
                windowMinutes: nil,
                resetsAt: Date(timeIntervalSince1970: 1_798_243_200),
                resetDescription: "€0.35 / €20.00",
                quotaLimit: 20,
                quotaUnit: "EUR"),
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 0.38, limit: 0, currencyCode: "EUR", period: "Est. project invoice (excl. VAT)", updatedAt: now),
            details: [
                ProviderDetailSection(title: "Spend", rows: [
                    .init(label: "Est. project invoice (excl. VAT)", value: "€0.38"),
                    .init(label: "Consumed this month", value: "€0.35", secondaryValue: "€0.38"),
                    .init(
                        label: "Estimate timing",
                        value: "Deferred under €10",
                        progress: .init(used: 0.038, total: 1)),
                ]),
                ProviderDetailSection(title: "Inference tokens", rows: [
                    .init(label: "token-1", value: "€0.35 / €10.00", progress: .init(used: 0.03537, total: 1)),
                    .init(label: "token-2", value: "€0.00 / €10.00", progress: .init(used: 0, total: 1)),
                ]),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .hetzner,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Est. invoice: €0.38"),
            dataConfidence: .exact)
    }
}
