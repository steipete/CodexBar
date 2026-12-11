import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageJsonlShapeBenchmarkTests {
    @Test
    func `synthetic codex rows preserve model attribution`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let model = "openai/gpt-5.5"
        let turnContext: [String: Any] = [
            "type": "turn_context",
            "timestamp": iso0,
            "payload": [
                "model": model,
                "instructions": "synthetic",
            ],
        ]
        let firstTokenCount = self.tokenCountWithoutModel(
            timestamp: iso1,
            input: 100,
            cached: 40,
            output: 10)
        let secondTokenCount = self.tokenCountWithoutModel(
            timestamp: iso2,
            input: 50,
            cached: 20,
            output: 5)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "synthetic-attribution.jsonl",
            contents: env.jsonl([turnContext, firstTokenCount, secondTokenCount]))

        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day))
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)

        #expect(parsed.days[dayKey]?["gpt-5.5"] == [150, 60, 15])
        #expect(parsed.days[dayKey]?["gpt-5"] == nil)
    }

    private func tokenCountWithoutModel(timestamp: String, input: Int, cached: Int, output: Int) -> [String: Any] {
        [
            "type": "event_msg",
            "timestamp": timestamp,
            "payload": [
                "type": "token_count",
                "info": [
                    "last_token_usage": [
                        "input_tokens": input,
                        "cached_input_tokens": cached,
                        "output_tokens": output,
                    ],
                ],
            ],
        ]
    }
}
