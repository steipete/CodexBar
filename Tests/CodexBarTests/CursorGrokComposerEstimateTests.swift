import Foundation
import Testing
@testable import CodexBarCore

#if os(macOS)
@Suite(.serialized)
struct CursorGrokComposerEstimateTests {
    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private static func approxEqual(_ actual: Double?, _ expected: Double, tolerance: Double = 1e-9) -> Bool {
        guard let actual else { return false }
        return abs(actual - expected) < tolerance
    }

    private static func event(
        timestampMS: Int64,
        model: String,
        input: Int = 0,
        output: Int = 0,
        cacheWrite: Int = 0,
        cacheRead: Int = 0,
        totalCents: Double?,
        isChargeable: Bool? = nil,
        chargedCents: Double? = nil) -> CursorUsageEvent
    {
        CursorUsageEvent(
            timestampMS: timestampMS,
            model: model,
            tokenUsage: CursorEventTokenUsage(
                inputTokens: input,
                outputTokens: output,
                cacheWriteTokens: cacheWrite,
                cacheReadTokens: cacheRead,
                totalCents: totalCents),
            isChargeable: isChargeable,
            chargedCents: chargedCents)
    }

    private static func makeDailyReport(
        from events: [CursorUsageEvent],
        calendar: Calendar) -> CostUsageDailyReport
    {
        CursorUsageEventsFetcher.makeDailyReport(
            from: events, calendar: calendar, modelsDevCatalog: ModelsDevCatalog(providers: [:]))
    }

    @Test(arguments: [false, true])
    func `grok long context pricing starts at 200000 prompt tokens`(catalogAvailable: Bool) {
        let longRates = ModelsDevContextOver200KCost(input: 4, output: 12, cacheRead: 1)
        var explicitTier = longRates
        explicitTier.tier = .init(type: "context", size: 200_000)
        let catalog = ModelsDevCatalog(providers: catalogAvailable ? [
            "xai": ModelsDevProvider(id: "xai", name: "xAI", models: [
                "grok-4.6": ModelsDevModel(
                    id: "grok-4.6",
                    cost: ModelsDevCost(
                        input: 2,
                        output: 6,
                        cacheRead: 0.5,
                        contextOver200K: longRates,
                        tiers: [explicitTier])),
            ]),
        ] : [:])
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: "grok-4.6",
            input: 150_000,
            output: 1000,
            cacheRead: 50000,
            totalCents: nil)
        let report = CursorUsageEventsFetcher.makeDailyReport(
            from: [event], calendar: Self.utcCalendar, modelsDevCatalog: catalog)
        // xAI's inclusive 200K prompt tier counts cached reads but excludes output.
        #expect(Self.approxEqual(report.data.first?.costUSD, 0.662))
    }

    @Test
    func `estimates price grok from the xai catalog when total cents are omitted`() {
        let catalog = ModelsDevCatalog(providers: [
            "xai": ModelsDevProvider(id: "xai", name: "xAI", models: [
                "grok-4.6": ModelsDevModel(
                    id: "grok-4.6",
                    cost: ModelsDevCost(input: 2, output: 6, cacheRead: 0.5)),
            ]),
        ])
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: "grok-4.6",
            input: 100,
            output: 50,
            cacheRead: 200,
            totalCents: nil)

        let report = CursorUsageEventsFetcher.makeDailyReport(
            from: [event], calendar: Self.utcCalendar, modelsDevCatalog: catalog)
        let day = report.data.first
        let model = day?.modelBreakdowns?.first

        // Disjoint counters: 100 * $2/M + 200 * $0.5/M + 50 * $6/M = $0.0006.
        #expect(day?.costUSD != nil)
        #expect(Self.approxEqual(day?.costUSD, 0.0006))
        #expect(model?.modelName == "grok-4.6")
        #expect(model?.costUSD != nil)
        #expect(Self.approxEqual(model?.costUSD, 0.0006))
        #expect(day?.estimatedRequestCount == 1)
        #expect(day?.unpricedRequestCount == nil)
        #expect(Self.approxEqual(report.summary?.totalCostUSD, 0.0006))
    }

    @Test
    func `estimates price composer from cursor list prices when total cents are omitted`() {
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: "composer-2.5",
            input: 100,
            output: 50,
            cacheRead: 200,
            totalCents: nil)

        let report = Self.makeDailyReport(from: [event], calendar: Self.utcCalendar)
        let day = report.data.first
        let model = day?.modelBreakdowns?.first

        // Cursor list price: 100 * $0.5/M + 200 * $0.2/M + 50 * $2.5/M = $0.000215.
        #expect(day?.costUSD != nil)
        #expect(Self.approxEqual(day?.costUSD, 0.000215))
        #expect(model?.modelName == "composer-2.5")
        #expect(model?.costUSD != nil)
        #expect(Self.approxEqual(model?.costUSD, 0.000215))
        #expect(day?.estimatedRequestCount == 1)
        #expect(day?.unpricedRequestCount == nil)
        #expect(Self.approxEqual(report.summary?.totalCostUSD, 0.000215))
    }

    @Test
    func `estimates price composer fast from cursor list prices when total cents are omitted`() {
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: "composer-2.5-fast",
            input: 100,
            output: 50,
            cacheRead: 200,
            totalCents: nil)

        let report = Self.makeDailyReport(from: [event], calendar: Self.utcCalendar)

        // Cursor list price: 100 * $3/M + 200 * $0.5/M + 50 * $15/M = $0.00115.
        #expect(Self.approxEqual(report.data.first?.costUSD, 0.00115))
        #expect(report.data.first?.estimatedRequestCount == 1)
    }

    @Test
    func `estimates price grok from bundled xai list prices when the catalog is empty`() {
        let events = [
            Self.event(
                timestampMS: 1_700_000_000_000,
                model: "grok-4.7",
                input: 100,
                output: 50,
                cacheRead: 200,
                totalCents: nil),
            // Above 200k prompt tokens: 150k * $4/M + 100k * $1/M + 1k * $12/M = $0.712.
            Self.event(
                timestampMS: 1_700_000_000_001,
                model: "grok-4.6",
                input: 150_000,
                output: 1000,
                cacheRead: 100_000,
                totalCents: nil),
            // grok-4.5 cache read is $0.3/M: 100 * $2/M + 200 * $0.3/M + 50 * $6/M = $0.00056.
            Self.event(
                timestampMS: 1_700_000_000_002,
                model: "grok-4.5",
                input: 100,
                output: 50,
                cacheRead: 200,
                totalCents: nil),
        ]

        let report = Self.makeDailyReport(from: events, calendar: Self.utcCalendar)
        let breakdowns = report.data.first?.modelBreakdowns ?? []
        let grok47 = breakdowns.first { $0.modelName == "grok-4.7" }?.costUSD
        let grok46 = breakdowns.first { $0.modelName == "grok-4.6" }?.costUSD
        let grok45 = breakdowns.first { $0.modelName == "grok-4.5" }?.costUSD

        #expect(Self.approxEqual(grok47, 0.0006))
        #expect(Self.approxEqual(grok46, 0.712))
        #expect(Self.approxEqual(grok45, 0.00056))
        #expect(report.data.first?.estimatedRequestCount == 3)
        #expect(report.data.first?.unpricedRequestCount == nil)
    }

    @Test
    func `xai catalog rows take precedence over bundled grok list prices`() {
        let catalog = ModelsDevCatalog(providers: [
            "xai": ModelsDevProvider(id: "xai", name: "xAI", models: [
                "grok-4.6": ModelsDevModel(
                    id: "grok-4.6",
                    cost: ModelsDevCost(input: 10, output: 20, cacheRead: 1)),
            ]),
        ])
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: "grok-4.6",
            input: 100,
            output: 50,
            cacheRead: 200,
            totalCents: nil)

        let report = CursorUsageEventsFetcher.makeDailyReport(
            from: [event], calendar: Self.utcCalendar, modelsDevCatalog: catalog)

        // 100 * $10/M + 200 * $1/M + 50 * $20/M = $0.0022, not the bundled $0.0006.
        #expect(Self.approxEqual(report.data.first?.costUSD, 0.0022))
    }

    @Test(arguments: ["grok-4.6", "composer-2.5", "grok-4.6-unlisted", "composer-2"])
    func `grok and composer without a published rate stay unpriced`(model: String) {
        // Known models consumed cache-write tokens, which have no published rate; unknown IDs are not aliased.
        let cacheWrite = model.hasSuffix(".5") || model.hasSuffix(".6") ? 10 : 0
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: model,
            input: 100,
            output: 50,
            cacheWrite: cacheWrite,
            cacheRead: 200,
            totalCents: nil)

        let report = Self.makeDailyReport(from: [event], calendar: Self.utcCalendar)

        #expect(report.data.first?.costUSD == nil)
        #expect(report.data.first?.estimatedRequestCount == nil)
        #expect(report.data.first?.unpricedRequestCount == 1)
    }

    @Test(arguments: ["grok-4.6", "composer-2.5"], [0.0, 125.0])
    func `grok and composer preserve vendor cents including zero`(model: String, cents: Double) {
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: model,
            input: 100,
            output: 50,
            cacheRead: 200,
            totalCents: cents,
            chargedCents: 7)
        let report = Self.makeDailyReport(from: [event], calendar: Self.utcCalendar)
        let day = report.data.first

        #expect(Self.approxEqual(day?.costUSD, cents / 100))
        #expect(Self.approxEqual(day?.modelBreakdowns?.first?.costUSD, cents / 100))
        #expect(day?.estimatedRequestCount == nil)
        #expect(day?.unpricedRequestCount == nil)
        #expect(CursorUsageEventsFetcher.meteredCostUSD(from: [event]) == 0.07)
    }

    @Test(arguments: ["grok-4.6", "composer-2.5"])
    func `grok and composer preserve invalid vendor cents as unpriced`(model: String) {
        let event = Self.event(
            timestampMS: 1_700_000_000_000,
            model: model,
            input: 100,
            output: 50,
            cacheRead: 200,
            totalCents: -1)
        let report = Self.makeDailyReport(from: [event], calendar: Self.utcCalendar)
        let day = report.data.first

        #expect(day?.costUSD == nil)
        #expect(day?.modelBreakdowns?.first?.costUSD == nil)
        #expect(day?.estimatedRequestCount == nil)
        #expect(day?.unpricedRequestCount == 1)
    }
}
#endif
