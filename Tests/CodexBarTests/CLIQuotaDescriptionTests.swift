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

    @Test
    func `provider quota labels, details, and fallback resets strip terminal control sequences`() throws {
        let reset = Self.now.addingTimeInterval(7200)
        let sub2api = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "5h",
                    title: "5h\u{1B}[31m\r\nSPOOF\u{1B}[0m",
                    window: RateWindow(
                        usedPercent: 20,
                        windowMinutes: 300,
                        resetsAt: reset,
                        resetDescription: "$1 / $5\u{1B}]8;;https://evil.example\u{07}\u{08}ok")),
            ],
            updatedAt: Self.now)
        let muse = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 20,
                windowMinutes: 10080,
                resetsAt: reset,
                resetDescription: "2.8B\u{1B}[2J tokens\r\nleft"),
            secondary: nil,
            updatedAt: Self.now)
        let ordinary = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 20,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: "Friday\u{1B}[33m\u{07}"),
            secondary: nil,
            updatedAt: Self.now)

        let sub2apiMetric = try #require(CLIRenderer.collectCardMetrics(
            provider: .sub2api, snapshot: sub2api, resetStyle: .countdown, now: Self.now).first)
        #expect(sub2apiMetric.label == "5h  SPOOF")
        #expect(sub2apiMetric.detailText == "$1 / $5ok")
        #expect(!sub2apiMetric.label.contains("\u{1B}"))
        #expect(!(sub2apiMetric.detailText ?? "").contains("\u{1B}"))

        let sub2apiText = CLIRenderer.renderText(
            provider: .sub2api,
            snapshot: sub2api,
            credits: nil,
            context: RenderContext(header: "Fixture", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        #expect(sub2apiText.contains("5h  SPOOF:"))
        #expect(sub2apiText.contains("$1 / $5ok"))
        #expect(!sub2apiText.contains("\u{1B}"))
        #expect(!sub2apiText.contains("\u{07}"))
        #expect(!sub2apiText.contains("\u{08}"))

        let museMetric = try #require(CLIRenderer.collectCardMetrics(
            provider: .museai, snapshot: muse, resetStyle: .countdown, now: Self.now).first)
        #expect(museMetric.detailText == "2.8B tokens  left")

        let museText = CLIRenderer.renderText(
            provider: .museai,
            snapshot: muse,
            credits: nil,
            context: RenderContext(header: "Fixture", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        #expect(museText.contains("2.8B tokens  left"))
        #expect(!museText.contains("\u{1B}"))

        let ordinaryMetric = try #require(CLIRenderer.collectCardMetrics(
            provider: .codex, snapshot: ordinary, resetStyle: .countdown, now: Self.now).first)
        #expect(ordinaryMetric.resetText == "⏳ Resets Friday")
    }

    @Test
    func `sanitizing preserves flags, covers antigravity lanes, handles C1 ST, and falls back when empty`() throws {
        let reset = Self.now.addingTimeInterval(7200)
        let unknownExtra = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "5h",
                    title: "5h\u{1B}[31m",
                    window: RateWindow(
                        usedPercent: 20,
                        windowMinutes: 300,
                        resetsAt: reset,
                        resetDescription: "$1 / $5"),
                    usageKnown: false,
                    isBlockedByWeeklyLimit: true),
            ],
            updatedAt: Self.now)
        let unknownMetric = try #require(CLIRenderer.collectCardMetrics(
            provider: .sub2api, snapshot: unknownExtra, resetStyle: .countdown, now: Self.now).first)
        #expect(unknownMetric.remainingPercent == nil)
        #expect(unknownMetric.label == "5h")
        let unknownText = CLIRenderer.renderText(
            provider: .sub2api,
            snapshot: unknownExtra,
            credits: nil,
            context: RenderContext(header: "Fixture", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        #expect(unknownText.contains("5h: Unavailable"))
        #expect(!unknownText.contains("80% left"))

        let emptyTitle = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "blank",
                    title: "\u{1B}[31m\u{07}",
                    window: RateWindow(
                        usedPercent: 20,
                        windowMinutes: 300,
                        resetsAt: reset,
                        resetDescription: "$1 / $5")),
            ],
            updatedAt: Self.now)
        let emptyMetric = try #require(CLIRenderer.collectCardMetrics(
            provider: .sub2api, snapshot: emptyTitle, resetStyle: .countdown, now: Self.now).first)
        #expect(emptyMetric.label == "Usage")

        let c1Osc = CLIClaudeSwapText.sanitizeLabel("5h\u{1B}]0;EVIL\u{9C}ok")
        #expect(c1Osc == "5hok")

        let antigravity = UsageSnapshot(
            primary: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: reset, resetDescription: nil),
            secondary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-group-1",
                    title: "Lab\u{1B}[2J\u{1B}]0;PWN\u{07}\rX",
                    window: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: reset, resetDescription: nil)),
            ],
            updatedAt: Self.now)
        let agMetrics = CLIRenderer.collectCardMetrics(
            provider: .antigravity, snapshot: antigravity, resetStyle: .countdown, now: Self.now)
        #expect(agMetrics.contains { $0.label == "Lab X" })
        #expect(agMetrics
            .allSatisfy { !$0.label.contains("\u{1B}") && !$0.label.contains("\u{07}") && !$0.label.contains("\r") })
        let agText = CLIRenderer.renderText(
            provider: .antigravity,
            snapshot: antigravity,
            credits: nil,
            context: RenderContext(header: "Fixture", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        #expect(agText.contains("Lab X"))
        #expect(!agText.contains("\u{1B}"))
        #expect(!agText.contains("\u{07}"))
        #expect(!agText.contains("\r"))
    }
}
