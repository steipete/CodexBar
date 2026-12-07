import Foundation
import Testing
@testable import CodexBarCore

struct ProviderPluginCostUsageCalendarTests {
    /// UTC-12, UTC-10, UTC, UTC+5:45, UTC+13, and UTC+14 cover every day-boundary shift a bucket zone can cause.
    private static let offsets = [-43200, -36000, 0, 20700, 46800, 50400]
    private static let now = Date(timeIntervalSince1970: 1_796_637_600) // 2026-12-07T10:00:00Z

    @Test(arguments: ProviderPluginTransportTests.engines, Self.offsets)
    func `completed UTC days never report today in any zone`(
        engine: ProviderPluginEngineKind,
        offset: Int) async throws
    {
        for hour in [0, 8, 23] {
            let now = Self.now.addingTimeInterval(TimeInterval((hour - 10) * 3600 + 30))
            let usage = try await Self.fetch(
                engine,
                windowEnd: "2026-12-06",
                historyDays: 2,
                entries: [Self.entry("2026-12-05"), Self.entry("2026-12-06")],
                now: now,
                timeZone: Self.zone(offset))
            let cost = try #require(usage.costUsage)
            #expect(cost.sessionTokens == nil)
            #expect(cost.sessionCostUSD == nil)
            #expect(cost.sessionRequests == nil)
            #expect(cost.updatedAt == Date(timeIntervalSince1970: 1_796_558_400)) // 2026-12-06T12:00:00Z
            #expect(cost.last30DaysCostUSD == 2)
            #expect(cost.last30DaysTokens == 240)
            #expect(cost.last30DaysRequests == 4)
            #expect(cost.costProvenance == .vendorMetered)
        }
    }

    @Test(arguments: ProviderPluginTransportTests.engines, Self.offsets)
    func `a UTC window containing today derives the session in UTC whatever the zone`(
        engine: ProviderPluginEngineKind,
        offset: Int) async throws
    {
        let usage = try await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 2,
            entries: [Self.entry("2026-12-06", cost: "5"), Self.entry("2026-12-07", cost: "1.5")],
            now: Self.now,
            timeZone: Self.zone(offset))
        let cost = try #require(usage.costUsage)
        #expect(cost.sessionTokens == 120)
        #expect(cost.sessionCostUSD == 1.5)
        #expect(cost.sessionRequests == 2)
        #expect(cost.updatedAt == Self.now)
    }

    @Test(arguments: ProviderPluginTransportTests.engines, Self.offsets)
    func `a local window ending today anchors the session and updatedAt in the reporting zone`(
        engine: ProviderPluginEngineKind,
        offset: Int) async throws
    {
        let today = Self.key(Self.now, offset: offset)
        let yesterday = Self.key(Self.now.addingTimeInterval(-86400), offset: offset)
        let usage = try await Self.fetch(
            engine,
            calendar: "local",
            windowEnd: today,
            historyDays: 2,
            entries: [Self.entry(yesterday, cost: "5"), Self.entry(today, cost: "1.5")],
            now: Self.now,
            timeZone: Self.zone(offset))
        let cost = try #require(usage.costUsage)
        #expect(cost.sessionTokens == 120)
        #expect(cost.sessionCostUSD == 1.5)
        #expect(cost.sessionRequests == 2)
        #expect(cost.last30DaysCostUSD == 6.5)
        #expect(cost.updatedAt == Self.now)
        #expect(Self.key(cost.updatedAt, offset: offset) == today)
    }

    @Test(arguments: ProviderPluginTransportTests.engines, Self.offsets)
    func `a local window ending yesterday stays on that day and leaves today unknown`(
        engine: ProviderPluginEngineKind,
        offset: Int) async throws
    {
        let yesterday = Self.key(Self.now.addingTimeInterval(-86400), offset: offset)
        let usage = try await Self.fetch(
            engine,
            calendar: "local",
            windowEnd: yesterday,
            historyDays: 1,
            entries: [Self.entry(yesterday)],
            now: Self.now,
            timeZone: Self.zone(offset))
        let cost = try #require(usage.costUsage)
        #expect(cost.sessionTokens == nil)
        #expect(cost.sessionCostUSD == nil)
        #expect(cost.sessionRequests == nil)
        #expect(Self.key(cost.updatedAt, offset: offset) == yesterday)
        #expect(Self.calendar(offset).component(.hour, from: cost.updatedAt) == 12)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `a null cost keeps that day model and window total unknown while priced days survive`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 3,
            entries: [
                Self.entry("2026-12-05", cost: "2"),
                Self.entry("2026-12-06", cost: "null"),
                Self.entry("2026-12-07", cost: "4"),
            ],
            now: Self.now)
        let cost = try #require(usage.costUsage)
        #expect(cost.daily.map(\.costUSD) == [2, nil, 4])
        #expect(cost.daily[1].modelBreakdowns?.first?.costUSD == nil)
        #expect(cost.daily[0].modelBreakdowns?.first?.costUSD == 2)
        #expect(cost.last30DaysCostUSD == nil)
        #expect(cost.meteredCostUSD == nil)
        #expect(cost.last30DaysTokens == 360)
        #expect(cost.last30DaysRequests == 6)
        #expect(cost.daily[1].totalTokens == 120)
        #expect(cost.sessionCostUSD == 4)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `a null cost today keeps session tokens and requests but not spend`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 1,
            entries: [Self.entry("2026-12-07", cost: "null")],
            now: Self.now)
        let cost = try #require(usage.costUsage)
        #expect(cost.sessionTokens == 120)
        #expect(cost.sessionRequests == 2)
        #expect(cost.sessionCostUSD == nil)
        #expect(cost.costProvenance == .unknown)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `one unpriced row makes its whole day and model unknown without touching sibling models`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 1,
            entries: [
                Self.entry("2026-12-07", cost: "3", model: "example-model"),
                Self.entry("2026-12-07", cost: "null", model: "other-model"),
                Self.entry("2026-12-07", cost: "1", estimated: "1", model: "other-model"),
            ],
            now: Self.now)
        let day = try #require(usage.costUsage?.daily.first)
        #expect(day.costUSD == nil)
        let models = try #require(day.modelBreakdowns)
        #expect(models.first { $0.modelName == "example-model" }?.costUSD == 3)
        #expect(models.first { $0.modelName == "other-model" }?.costUSD == nil)
        #expect(usage.costUsage?.last30DaysCostUSD == nil)
        #expect(usage.costUsage?.meteredCostUSD == nil)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `an estimate or a missing cost rejects the result`(engine: ProviderPluginEngineKind) async throws {
        let rejected = [
            Self.entry("2026-12-07", cost: "null", estimated: "0.5"),
            Self.entry("2026-12-07", cost: "-1"),
            "{date: '2026-12-07', inputTokens: 100, outputTokens: 20, requests: 2}",
            "{date: '2026-12-07', inputTokens: 100, outputTokens: 20, requests: 2, cost: undefined}",
            Self.entry("2026-12-08"),
            Self.entry("2026-02-30"),
        ]
        for entry in rejected {
            await #expect(throws: ProviderPluginError.self) {
                try await Self.fetch(engine, windowEnd: "2026-12-07", historyDays: 1, entries: [entry], now: Self.now)
            }
        }
        await #expect(throws: ProviderPluginError.self) {
            try await Self.fetch(
                engine,
                calendar: "weekly",
                windowEnd: "2026-12-07",
                historyDays: 1,
                entries: [],
                now: Self.now)
        }
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `local entries outside the window in the reporting zone are rejected`(
        engine: ProviderPluginEngineKind) async throws
    {
        // At UTC+14 it is already 2026-12-08, so a UTC-looking 2026-12-07 row is before a one-day local window.
        await #expect(throws: ProviderPluginError.self) {
            try await Self.fetch(
                engine,
                calendar: "local",
                windowEnd: "2026-12-08",
                historyDays: 1,
                entries: [Self.entry("2026-12-07")],
                now: Self.now,
                timeZone: Self.zone(50400))
        }
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `an empty window keeps zero activity and requests only for a covered today`(
        engine: ProviderPluginEngineKind) async throws
    {
        let covered = try #require(await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 2,
            entries: [],
            now: Self.now).costUsage)
        #expect(covered.last30DaysRequests == 0)
        #expect(covered.last30DaysTokens == 0)
        #expect(covered.last30DaysCostUSD == 0)
        #expect(covered.sessionRequests == 0)
        #expect(covered.sessionTokens == 0)
        #expect(covered.sessionCostUSD == 0)

        let completed = try #require(await Self.fetch(
            engine,
            windowEnd: "2026-12-06",
            historyDays: 2,
            entries: [],
            now: Self.now).costUsage)
        #expect(completed.last30DaysRequests == 0)
        #expect(completed.last30DaysTokens == 0)
        #expect(completed.last30DaysCostUSD == 0)
        #expect(completed.sessionRequests == nil)
        #expect(completed.sessionTokens == nil)
        #expect(completed.sessionCostUSD == nil)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `estimates keep the mixed and list price provenance`(engine: ProviderPluginEngineKind) async throws {
        let mixed = try #require(await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 1,
            entries: [
                Self.entry("2026-12-07", cost: "3", estimated: "1", model: "example-model"),
                Self.entry("2026-12-07", cost: "2", model: "other-model"),
            ],
            now: Self.now).costUsage)
        #expect(mixed.costProvenance == .mixed)
        #expect(mixed.meteredCostUSD == 4)
        #expect(mixed.last30DaysCostUSD == 5)

        let estimated = try #require(await Self.fetch(
            engine,
            windowEnd: "2026-12-07",
            historyDays: 1,
            entries: [Self.entry("2026-12-07", cost: "3", estimated: "3")],
            now: Self.now).costUsage)
        #expect(estimated.costProvenance == .listPriceEstimate)
        #expect(estimated.meteredCostUSD == nil)
    }

    @Test(arguments: ProviderPluginTransportTests.engines, [
        ("excludesCurrentDay: true,", true),
        ("excludesCurrentDay: false,", false),
        ("excludesCurrentDay: null,", false),
        ("", false),
    ])
    func `a completed days window reports only an explicitly declared excludesCurrentDay`(
        engine: ProviderPluginEngineKind,
        field: (String, Bool)) async throws
    {
        let usage = try await Self.fetch(
            engine,
            windowEnd: "2026-12-06",
            historyDays: 1,
            entries: [Self.entry("2026-12-06")],
            now: Self.now,
            extraFields: field.0)
        #expect(usage.costUsage?.excludesCurrentDay == field.1)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `excludesCurrentDay is rejected when the window includes today or is not a boolean`(
        engine: ProviderPluginEngineKind) async throws
    {
        await #expect(throws: ProviderPluginError.self) {
            try await Self.fetch(
                engine,
                windowEnd: "2026-12-07",
                historyDays: 1,
                entries: [Self.entry("2026-12-07")],
                now: Self.now,
                extraFields: "excludesCurrentDay: true,")
        }
        for value in ["'yes'", "1", "0", "[]"] {
            await #expect(throws: ProviderPluginError.self) {
                try await Self.fetch(
                    engine,
                    windowEnd: "2026-12-06",
                    historyDays: 1,
                    entries: [Self.entry("2026-12-06")],
                    now: Self.now,
                    extraFields: "excludesCurrentDay: \(value),")
            }
        }
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `a window reaching before the first supported day is rejected instead of trapping`(
        engine: ProviderPluginEngineKind) async throws
    {
        await #expect(throws: ProviderPluginError.self) {
            try await Self.fetch(engine, windowEnd: "0001-01-01", historyDays: 30, entries: [], now: Self.now)
        }
        let single = try await Self.fetch(
            engine,
            windowEnd: "0001-01-01",
            historyDays: 1,
            entries: [],
            now: Self.now)
        #expect(single.costUsage?.daily.isEmpty == true)
        #expect(single.costUsage?.sessionTokens == nil)
    }

    @Test(arguments: ProviderPluginTransportTests.engines, [-43200, -36000, 0, 46800, 50400])
    func `a two day local window reports today rather than the neighbouring civil day`(
        engine: ProviderPluginEngineKind,
        offset: Int) async throws
    {
        let today = Self.key(Self.now, offset: offset)
        let yesterday = Self.key(Self.now.addingTimeInterval(-86400), offset: offset)
        let usage = try await Self.fetch(
            engine,
            calendar: "local",
            windowEnd: today,
            historyDays: 2,
            entries: [Self.entry(yesterday, cost: "2"), Self.entry(today, cost: "9")],
            now: Self.now,
            timeZone: Self.zone(offset))
        #expect(usage.costUsage?.sessionCostUSD == 9)
    }

    @Test
    func `civil day rows match by their own key in any zone while timestamps match by the calendar`() {
        let now = Self.now // 2026-07-16 equivalent instant; keys below are derived per calendar
        for offset in [-43200, 50400] {
            let calendar = Self.calendar(offset)
            let today = Self.key(now, offset: offset)
            let yesterday = Self.key(now.addingTimeInterval(-86400), offset: offset)
            let tomorrow = Self.key(now.addingTimeInterval(86400), offset: offset)
            func row(_ date: String, cost: Double) -> CostUsageDailyReport.Entry {
                CostUsageDailyReport.Entry(
                    date: date,
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: cost,
                    modelsUsed: nil,
                    modelBreakdowns: nil)
            }
            let rows = [row(yesterday, cost: 2), row(tomorrow, cost: 3), row(today, cost: 9)]
            #expect(CostUsageTokenSnapshot.entry(in: rows, forLocalDayContaining: now, calendar: calendar)?
                .costUSD == 9)
            let missing = [row(yesterday, cost: 2), row(tomorrow, cost: 3)]
            #expect(CostUsageTokenSnapshot.entry(in: missing, forLocalDayContaining: now, calendar: calendar) == nil)
            let stamped = [row(ISO8601DateFormatter().string(from: now), cost: 7)]
            #expect(CostUsageTokenSnapshot.entry(in: stamped, forLocalDayContaining: now, calendar: calendar)?
                .costUSD == 7)
        }
    }

    private static func zone(_ offset: Int) -> TimeZone {
        TimeZone(secondsFromGMT: offset)!
    }

    private static func calendar(_ offset: Int) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = self.zone(offset)
        return calendar
    }

    private static func key(_ date: Date, offset: Int) -> String {
        let parts = self.calendar(offset).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private static func entry(
        _ date: String,
        cost: String = "1",
        estimated: String? = nil,
        model: String = "example-model") -> String
    {
        let estimate = estimated.map { ", estimatedCost: \($0)" } ?? ""
        return "{date: '\(date)', inputTokens: 100, outputTokens: 20, requests: 2, cost: \(cost)\(estimate),"
            + " model: '\(model)'}"
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        calendar: String? = nil,
        windowEnd: String,
        historyDays: Int,
        entries: [String],
        now: Date,
        timeZone: TimeZone = .gmt,
        extraFields: String = "") async throws -> UsageSnapshot
    {
        let calendarField = calendar.map { "calendar: '\($0)'," } ?? ""
        let runtime = try ProviderPluginTransportTests.runtime(engine, body: """
        return {costUsage: {currency: 'USD', historyDays: \(historyDays), \(calendarField) \(extraFields)
          windowEnd: '\(windowEnd)', entries: [\(entries.joined(separator: ","))]}};
        """)
        return try await runtime.fetchUsage(now: now, timeZone: timeZone)
    }
}
