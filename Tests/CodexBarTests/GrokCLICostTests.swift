import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct GrokCLICostTests {
    @Test
    func `grok cost reads local turns in the reporting time zone without a login`() async throws {
        #expect(CodexBarCLI.costProviders(from: .single(.grok)) == [.grok])
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-cli-cost-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let usage = """
        {"turns":[
          {"endedAt":"2026-08-16T14:59:00Z","totalTokens":700,"costUsdTicks":10000000000},
          {"endedAt":"2026-08-16T15:01:00Z","totalTokens":125000,"costUsdTicks":850000000,
           "primaryModelId":"grok-4.7-build","inputTokens":125000,"cachedReadTokens":0,"outputTokens":0},
          {"endedAt":"2026-08-16T15:02:00Z","totalTokens":100}
        ]}
        """
        try Data(usage.utf8).write(to: session.appendingPathComponent("usage.json"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-16T16:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 9 * 3600))
        let snapshot = try await CostUsageFetcher(calendar: calendar).loadTokenSnapshot(
            provider: .grok, environment: ["GROK_HOME": home.path], now: now, historyDays: 1)
        let payload = CodexBarCLI.makeCostPayload(provider: .grok, snapshot: snapshot, error: nil)
        #expect(payload.source == "local")
        #expect(payload.provenance == "listPriceEstimate")
        #expect(payload.totals?.totalCostUSD == 0.25)
        #expect(payload.totals?.totalTokens == 125_100)
        #expect(payload.meteredCostUSD == nil)
        let json = try #require(String(data: JSONEncoder().encode(payload), encoding: .utf8))
        #expect(!json.contains("\"pricedTokens\""))
        #expect(snapshot.daily.map(\.date) == ["2026-08-17"])
        let text = CodexBarCLI.renderCostText(provider: .grok, snapshot: snapshot, useColor: false)
        #expect(text.contains("Today: $0.25 ·"))
        #expect(text.contains("API-equivalent estimate"))
        #expect(text.contains("Partial estimate: 1 recorded request had no price."))
        #expect(text.contains("The estimate covers 125,000 of 125,100 tokens."))

        let bothDays = try await CostUsageFetcher(calendar: calendar).loadTokenSnapshot(
            provider: .grok, environment: ["GROK_HOME": home.path], now: now, historyDays: 2)
        let window = CodexBarCLI.renderCostText(provider: .grok, snapshot: bothDays, useColor: false)
        #expect(window.contains("The estimate covers 125,000 of 125,800 tokens."))
    }

    @Test
    func `absent grok logs leave costs unavailable`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-empty-\(UUID())")
        let snapshot = try await CostUsageFetcher().loadTokenSnapshot(
            provider: .grok, environment: ["GROK_HOME": home.path])
        #expect(!snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysCostUSD == nil)
        #expect(snapshot.last30DaysTokens == nil)
        let text = CodexBarCLI.renderCostText(provider: .grok, snapshot: snapshot, useColor: false)
        #expect(!text.contains("$0.00"))
    }
}
