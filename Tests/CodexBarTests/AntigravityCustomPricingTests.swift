import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityCustomPricingTests {
    private typealias Fixture = AntigravityLocalFixture

    @Test
    func `exact Antigravity overlay prices independent token classes and reloads changed rates`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(model: "claude-sonnet-4-6")])
        let file = fixture.root.appendingPathComponent("custom-pricing.json")
        try Data(#"{"antigravity/claude-sonnet-4-6":{"input":2,"output":3,"cacheRead":5}}"#.utf8)
            .write(to: file)
        let priced = try Self.report(fixture, overlay: .load(fileURL: file))
        #expect(abs((priced.report.summary?.totalCostUSD ?? .nan) - 0.000561) < 1e-9)
        #expect(priced.report.data.first?.modelBreakdowns?.first?.modelName == "claude-sonnet-4-6")
        try Data(#"{"antigravity/claude-sonnet-4-6":{"input":0,"output":0,"cacheRead":0}}"#.utf8)
            .write(to: file)
        #expect(try Self.report(fixture, overlay: .load(fileURL: file)).report.summary?.totalCostUSD == 0)
    }

    @Test
    func `matching incomplete overlay cannot fall through to exact or routed catalog prices`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(model: "claude-sonnet-4-6-thinking")])
        let overlay = CostUsageCustomPricing.parse(Data(
            #"{"antigravity/claude-sonnet-4-6-thinking":{"input":2}}"#.utf8))
        let result = try Self.report(fixture, overlay: overlay)
        #expect(result.report.summary?.totalCostUSD == nil)
        #expect(result.report.data.first?.unpricedRequestCount == 1)
        #expect(try Self.report(fixture, overlay: .empty).report.summary?.totalCostUSD != nil)
    }

    @Test
    func `bare override wins while other provider and base overrides do not match`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(model: "fixture-custom")])
        let overlay = CostUsageCustomPricing.parse(Data(#"""
        {"fixture-custom":{"input":0,"output":0,"cacheRead":0},
         "antigravity/fixture-custom":{"input":9,"output":9,"cacheRead":9}}
        """#.utf8))
        #expect(try Self.report(fixture, overlay: overlay).report.summary?.totalCostUSD == 0)
        let unmatched = CostUsageCustomPricing.parse(Data(#"""
        {"google/fixture-custom":{"input":0,"output":0,"cacheRead":0}}
        """#.utf8))
        #expect(try Self.report(fixture, overlay: unmatched).report.summary?.totalCostUSD == nil)
        let variant = try Fixture()
        try variant.database(blobs: [Fixture.blob(model: "fixture-custom-low")])
        #expect(try Self.report(variant, overlay: overlay).report.summary?.totalCostUSD == nil)
    }

    @Test
    func `JSONL cache writes use their own overlay rate`() throws {
        let fixture = try Fixture()
        try fixture.jsonl([#"""
        {"type":"usage","sessionId":"fixture-session","modelId":"fixture-custom",
         "input":100,"output":30,"cacheRead":50,"cacheWrite":10,"reasoning":0,"timestamp":1787832000250}
        """#.replacingOccurrences(of: "\n", with: "")])
        let overlay = CostUsageCustomPricing.parse(Data(#"""
        {"antigravity/fixture-custom":{"input":2,"output":3,"cacheRead":5,"cacheWrite":7}}
        """#.utf8))
        let result = try Self.report(fixture, overlay: overlay)
        #expect(result.coverage == .complete)
        #expect(abs((result.report.summary?.totalCostUSD ?? .nan) - 0.00061) < 1e-9)
    }

    private static func report(_ fixture: Fixture, overlay: CostUsageCustomPricing) throws
        -> AntigravityLocalReader.DailyReportResult
    {
        try AntigravityLocalReader.makeDailyReportWithStatus(
            context: fixture.context,
            calendar: Fixture.calendar,
            estimateCost: true,
            pricingCacheRoot: fixture.root.appendingPathComponent("pricing"),
            customPricing: overlay)
    }
}
