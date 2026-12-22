import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct OllamaCLIActivityTests {
    @Test
    func `text and full cards preserve both model periods and daily chart context`() throws {
        let sections = try [
            ProviderDetailSection(
                title: "Models (last 24 hours)",
                rows: [.init(
                    label: "fixture-model",
                    value: "2 requests · $0.13",
                    secondaryValue: "55.1M in · 52.1M cached · 397.5K out")]),
            ProviderDetailSection(
                title: "Models (last 30 days)",
                rows: [.init(label: "fixture-model", value: "8 requests")]),
            ProviderDetailSection(
                title: "Daily requests (UTC)",
                chart: .init(kind: .bars, unit: "requests", points: [
                    .init(label: "2026-12-20", value: 3),
                    .init(label: "2026-12-21", value: 5),
                ])),
        ]
        let snapshot = UsageSnapshot(primary: nil, secondary: nil, details: sections, updatedAt: Date())
        let context = RenderContext(header: "Ollama (fixture)", status: nil, useColor: false, resetStyle: .countdown)
        let text = CLIRenderer.renderText(provider: .ollama, snapshot: snapshot, credits: nil, context: context)
        let card = CLICardsRenderer.makeCard(.init(
            provider: .ollama,
            snapshot: snapshot,
            credits: nil,
            source: "api",
            status: nil,
            notes: [],
            useColor: false,
            resetStyle: .countdown,
            weeklyWorkDays: nil,
            now: snapshot.updatedAt))
        let output = CLICardsRenderer.render(cards: [card], failures: [], terminalWidth: 80, useColor: false)
        #expect(text.contains("Models (last 24 hours)\nfixture-model: 2 requests · $0.13"))
        #expect(text.contains("Models (last 30 days)\nfixture-model: 8 requests"))
        #expect(text.contains("Daily requests (UTC)\n2026-12-20: 3 requests"))
        for title in sections.compactMap(\.title) {
            #expect(output.contains(title))
        }
        #expect(output.contains("fixture-model"))
        #expect(output.contains("2026-12-21"))
    }
}
