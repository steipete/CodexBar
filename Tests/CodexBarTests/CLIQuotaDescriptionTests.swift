import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIQuotaDescriptionTests {
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test(arguments: [UsageProvider.sub2api, .zenmux, .museai], [false, true])
    func `quota details survive with and without dated resets in CLI text and cards`(
        provider: UsageProvider, dated: Bool)
    {
        let reset = dated ? Self.now.addingTimeInterval(7200) : nil
        func window(_ minutes: Int, _ detail: String) -> RateWindow {
            RateWindow(usedPercent: 20, windowMinutes: minutes, resetsAt: reset, resetDescription: detail)
        }
        let snapshot: UsageSnapshot
        let details: [String]
        switch provider {
        case .sub2api:
            details = ["$2 / $10", "$4 / $20", "$8 / $40", "$1 / $5"]
            snapshot = UsageSnapshot(
                primary: window(1440, details[0]),
                secondary: window(10080, details[1]),
                tertiary: window(43200, details[2]),
                extraRateWindows: [NamedRateWindow(id: "5h", title: "5 hour limit", window: window(300, details[3]))],
                updatedAt: Self.now)
        case .zenmux:
            details = ["10 / 50 flows", "40 / 200 flows"]
            snapshot = UsageSnapshot(
                primary: window(300, details[0]),
                secondary: window(10080, details[1]),
                updatedAt: Self.now)
        case .museai:
            details = ["2.8B tokens left"]
            snapshot = UsageSnapshot(primary: window(10080, details[0]), secondary: nil, updatedAt: Self.now)
        default:
            Issue.record("Unexpected provider")
            return
        }
        let metrics = CLIRenderer.collectCardMetrics(
            provider: provider,
            snapshot: snapshot,
            resetStyle: .countdown,
            now: Self.now)
        #expect(metrics.map(\.detailText) == details.map(Optional.some))
        #expect(metrics.allSatisfy { $0.resetAt == reset && $0.resetText == (dated ? "⏳ Resets in 2h" : nil) })
        let text = CLIRenderer.renderText(
            provider: provider,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "Fixture", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        for detail in details {
            #expect(text.contains(detail))
            #expect(!text.contains("Resets \(detail)"))
        }
        #expect(text.contains("Resets in 2h") == dated)
    }

    @Test
    func `undated reset descriptions still render as resets for ordinary windows`() throws {
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: nil, resetDescription: "Friday"),
            secondary: nil,
            updatedAt: Self.now)
        let metrics = CLIRenderer.collectCardMetrics(
            provider: .codex,
            snapshot: snapshot,
            resetStyle: .countdown,
            now: Self.now)
        let metric = try #require(metrics.first)
        #expect(metric.detailText == nil)
        #expect(metric.resetText == "⏳ Resets Friday")
    }
}
