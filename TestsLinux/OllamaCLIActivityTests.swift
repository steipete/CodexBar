import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct OllamaCLIActivityTests {
    @Test
    func `synthetic activity proof renders period labels and daily chart`() throws {
        let sections = try [
            ProviderDetailSection(
                title: "Models (last 24 hours)",
                rows: [.init(
                    label: "fixture-model",
                    value: "2 requests · $0.13",
                    secondaryValue: "55.1M input · 52.1M cached · 397.5K output tokens")]),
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
        let card = CLIRenderer.collectCardExtraLines(provider: .ollama, snapshot: snapshot, context: context)
            .joined(separator: "\n")
        for output in [text, card] {
            #expect(output.contains("Models (last 24 hours)\nfixture-model: 2 requests · $0.13"))
            #expect(output.contains("Models (last 30 days)\nfixture-model: 8 requests"))
            #expect(output.contains("Daily requests (UTC)\n2026-12-20: 3 requests"))
        }
        print("BEGIN SYNTHETIC TEXT\n\(text)\nEND SYNTHETIC TEXT")
        print("BEGIN SYNTHETIC CARD EXTRA\n\(card)\nEND SYNTHETIC CARD EXTRA")
    }

    @Test(arguments: [[24, 30], [24], [30]])
    func `text and card activity retain each reporting period`(periods: [Int]) throws {
        let sections = try periods.map { period in
            try ProviderDetailSection(
                title: "Models (last \(period) \(period == 24 ? "hours" : "days"))",
                rows: [ProviderDetailSection.Row(label: "model-a", value: "\(period) requests")])
        }
        let snapshot = UsageSnapshot(primary: nil, secondary: nil, details: sections, updatedAt: Date())
        let context = RenderContext(header: "Ollama", status: nil, useColor: false, resetStyle: .countdown)
        let text = CLIRenderer.renderText(provider: .ollama, snapshot: snapshot, credits: nil, context: context)
        let card = CLIRenderer.collectCardExtraLines(provider: .ollama, snapshot: snapshot, context: context)
            .joined(separator: "\n")
        for period in periods {
            let heading = "Models (last \(period) \(period == 24 ? "hours" : "days"))"
            for output in [text, card] {
                #expect(output.contains("\(heading)\nmodel-a: \(period) requests"))
            }
        }
    }
}
