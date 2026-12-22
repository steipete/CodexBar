import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarWidget

@MainActor
struct KiroDailyCreditsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func date(_ text: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: text))
    }

    private static func points(
        _ samples: [(String, Double, String)],
        total: Double? = 10000,
        now: String,
        calendar: Calendar = Self.calendar) throws -> [WidgetSnapshot.DailyUsagePoint]
    {
        let entries = try samples.map {
            try planEntry(at: self.date($0.0), usedPercent: $0.1, resetsAt: self.date($0.2))
        }
        return try KiroDailyCredits.points(
            histories: [planSeries(name: .monthly, windowMinutes: 43200, entries: entries)],
            creditsTotal: total,
            now: self.date(now),
            calendar: calendar)
    }

    @Test
    func `daily credits are the rise in the monthly total with quiet days at zero`() throws {
        let reset = "2026-11-01T00:00:00Z"
        let points = try Self.points(
            [
                ("2026-10-02T08:00:00Z", 5, reset),
                ("2026-10-02T12:00:00Z", 8, reset),
                ("2026-10-03T09:00:00Z", 10, reset),
                ("2026-10-05T09:00:00Z", 25, reset),
            ],
            now: "2026-10-06T10:00:00Z")
        #expect(points.map(\.dayKey) == ["2026-10-02", "2026-10-03", "2026-10-04", "2026-10-05", "2026-10-06"])
        #expect(points.map { ($0.credits ?? -1).rounded() } == [300, 200, 0, 1500, 0])
        #expect(points.allSatisfy { $0.totalTokens == nil && $0.costUSD == nil })
    }

    @Test
    func `a monthly reset starts counting from zero`() throws {
        let points = try Self.points(
            [
                ("2026-10-31T08:00:00Z", 90, "2026-11-01T00:00:00Z"),
                ("2026-10-31T20:00:00Z", 100, "2026-11-01T00:00:00Z"),
                ("2026-11-01T09:00:00Z", 4, "2026-12-01T00:00:00Z"),
                ("2026-11-02T09:00:00Z", 6, "2026-12-01T00:00:00Z"),
            ],
            now: "2026-11-02T12:00:00Z")
        #expect(points.map { ($0.credits ?? -1).rounded() } == [1000, 400, 200])
    }

    @Test
    func `a lowered total is not negative spend and is not counted twice`() throws {
        let reset = "2026-11-01T00:00:00Z"
        let points = try Self.points(
            [
                ("2026-10-02T08:00:00Z", 10, reset),
                ("2026-10-03T08:00:00Z", 20, reset),
                ("2026-10-04T08:00:00Z", 19, reset),
                ("2026-10-05T08:00:00Z", 22, reset),
            ],
            now: "2026-10-05T12:00:00Z")
        #expect(points.map { ($0.credits ?? -1).rounded() } == [1000, 0, 200])
    }

    @Test
    func `one sample or an unknown total draws no chart`() throws {
        let reset = "2026-11-01T00:00:00Z"
        #expect(try Self.points([("2026-10-02T08:00:00Z", 10, reset)], now: "2026-10-02T12:00:00Z").isEmpty)
        #expect(try Self.points(
            [
                ("2026-10-02T08:00:00Z", 10, reset),
                ("2026-10-03T08:00:00Z", 20, reset),
            ],
            total: nil,
            now: "2026-10-03T12:00:00Z").isEmpty)
    }

    @Test
    func `a plan change drops the days measured against the old plan`() throws {
        let reset = "2026-11-01T00:00:00Z"
        let points = try Self.points(
            [
                ("2026-10-02T08:00:00Z", 10, reset),
                ("2026-10-03T08:00:00Z", 80, reset),
                ("2026-10-04T08:00:00Z", 8, reset),
                ("2026-10-05T08:00:00Z", 12, reset),
            ],
            now: "2026-10-05T12:00:00Z")
        #expect(points.map(\.dayKey) == ["2026-10-05"])
        #expect(points.map { ($0.credits ?? -1).rounded() } == [400])
    }

    @Test
    func `a reset date that moves mid cycle is not a new month`() throws {
        let points = try Self.points(
            [
                ("2026-10-02T08:00:00Z", 60, "2026-11-01T00:00:00Z"),
                ("2026-10-03T08:00:00Z", 61, "2026-11-15T00:00:00Z"),
            ],
            now: "2026-10-03T12:00:00Z")
        #expect(points.map { ($0.credits ?? -1).rounded() } == [100])
    }

    @Test
    func `an upgrade that moves the billing date is not a new month`() throws {
        let points = try Self.points(
            [
                ("2026-10-02T08:00:00Z", 10, "2026-11-01T00:00:00Z"),
                ("2026-10-03T08:00:00Z", 80, "2026-11-01T00:00:00Z"),
                ("2026-10-04T08:00:00Z", 8, "2026-11-04T00:00:00Z"),
                ("2026-10-05T08:00:00Z", 12, "2026-11-04T00:00:00Z"),
            ],
            now: "2026-10-05T12:00:00Z")
        #expect(points.map(\.dayKey) == ["2026-10-05"])
        #expect(points.map { ($0.credits ?? -1).rounded() } == [400])
    }

    @Test
    func `usage that clears before the reset date updates is counted once`() throws {
        let points = try Self.points(
            [
                ("2026-10-30T08:00:00Z", 50, "2026-11-01T00:00:00Z"),
                ("2026-10-31T08:00:00Z", 60, "2026-11-01T00:00:00Z"),
                ("2026-11-01T01:00:00Z", 1, "2026-11-01T00:00:00Z"),
                ("2026-11-01T02:00:00Z", 2, "2026-11-01T00:00:00Z"),
                ("2026-11-01T03:00:00Z", 3, "2026-12-01T00:00:00Z"),
            ],
            now: "2026-11-01T12:00:00Z")
        #expect(points.map { ($0.credits ?? -1).rounded() } == [1000, 300])
    }

    @Test
    func `a rollover seen hours before the reset date is a new month`() throws {
        let points = try Self.points(
            [
                ("2026-10-30T08:00:00Z", 50, "2026-11-01T00:00:00Z"),
                ("2026-10-31T18:00:00Z", 4, "2026-12-01T00:00:00Z"),
            ],
            now: "2026-10-31T20:00:00Z")
        #expect(points.map { ($0.credits ?? -1).rounded() } == [400])
    }

    @Test
    func `only a drop over two points restarts the chart`() throws {
        let reset = "2026-11-01T00:00:00Z"
        for (used, days) in [(18.0, ["2026-10-03", "2026-10-04"]), (17.9, [])] {
            let points = try Self.points(
                [
                    ("2026-10-02T08:00:00Z", 10, reset),
                    ("2026-10-03T08:00:00Z", 20, reset),
                    ("2026-10-04T08:00:00Z", used, reset),
                ],
                now: "2026-10-04T12:00:00Z")
            #expect(points.map(\.dayKey) == days)
        }
    }

    @Test
    func `a new month counts from zero even when it starts above last month`() throws {
        let points = try Self.points(
            [
                ("2026-10-30T08:00:00Z", 2, "2026-11-01T00:00:00Z"),
                ("2026-11-03T08:00:00Z", 5, "2026-12-01T00:00:00Z"),
            ],
            now: "2026-11-03T12:00:00Z")
        #expect(points.map { ($0.credits ?? -1).rounded() } == [500])
    }

    @Test
    func `days line up in time zones that skip midnight`() throws {
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let reset = "2026-10-01T00:00:00Z"
        let points = try Self.points(
            [
                ("2026-09-05T15:00:00Z", 1, reset),
                ("2026-09-06T15:00:00Z", 2, reset),
                ("2026-09-07T15:00:00Z", 4, reset),
                ("2026-09-08T15:00:00Z", 7, reset),
            ],
            now: "2026-09-08T16:00:00Z",
            calendar: santiago)
        #expect(points.map(\.dayKey) == ["2026-09-06", "2026-09-07", "2026-09-08"])
        #expect(points.map { ($0.credits ?? -1).rounded() } == [100, 200, 300])
    }

    @Test
    func `the plan size must agree with the reported percentage`() {
        func total(used: Double, total: Double, percent: Double) -> Double? {
            KiroDailyCredits.creditsTotal(in: KiroUsageSnapshot(
                planName: "KIRO POWER",
                creditsUsed: used,
                creditsTotal: total,
                creditsPercent: percent,
                bonusCreditsUsed: nil,
                bonusCreditsTotal: nil,
                bonusExpiryDays: nil,
                resetsAt: nil,
                updatedAt: Date()).toUsageSnapshot())
        }
        #expect(total(used: 2500, total: 10000, percent: 25) == 10000)
        #expect(total(used: 0, total: 10000, percent: 0) == 10000)
        #expect(total(used: 100, total: 10000, percent: 25) == nil)
        #expect(total(used: 0, total: 50, percent: 25) == nil)
        #expect(total(used: 0, total: 50, percent: 0) == nil)
    }

    @Test
    func `the chart keeps the last thirty days`() throws {
        let points = try Self.points(
            [
                ("2026-10-01T08:00:00Z", 0, "2026-11-01T00:00:00Z"),
                ("2026-10-02T08:00:00Z", 10, "2026-11-01T00:00:00Z"),
            ],
            now: "2026-12-20T12:00:00Z")
        #expect(points.count == KiroDailyCredits.maximumDays)
        #expect(points.last?.dayKey == "2026-12-20")
        #expect(points.allSatisfy { $0.credits == 0 })
    }

    @Test
    func `credit days label their peak without a currency`() {
        let points = [WidgetSnapshot.DailyUsagePoint(
            dayKey: "2026-10-02",
            totalTokens: nil,
            costUSD: nil,
            credits: 2143)]
        #expect(UsageHistoryChartMode.isCreditsMode(points))
        #expect(!UsageHistoryChartMode.isCostMode(points))
        let peak = UsageHistoryChartCopy.peak(
            maximum: 2142.6, isCostMode: false, isCreditsMode: true, currencyCode: nil)
        #expect(peak?.filter(\.isNumber) == "2143")
    }

    @Test
    func `saved days without credits still decode`() throws {
        let data = Data(#"{"dayKey":"2026-10-02","totalTokens":5,"costUSD":1.5}"#.utf8)
        let point = try JSONDecoder().decode(WidgetSnapshot.DailyUsagePoint.self, from: data)
        #expect(point.credits == nil)
        #expect(!UsageHistoryChartMode.isCreditsMode([point]))
    }

    @Test
    func `kiro widget entry carries daily credits from the saved history`() async throws {
        let store = KiroPlanUtilizationHistoryTests.makeStore()
        store.settings.historicalTrackingEnabled = true
        let now = Date()
        let reset = now.addingTimeInterval(10 * 24 * 3600)
        for (offset, used) in [(-7200.0, 10.0), (0, 14)] {
            await store.recordPlanUtilizationHistorySample(
                provider: .kiro,
                snapshot: KiroPlanUtilizationHistoryTests.snapshot(used: used, reset: reset),
                now: now.addingTimeInterval(offset))
        }
        store._setSnapshotForTesting(
            KiroPlanUtilizationHistoryTests.snapshot(used: 14, reset: reset), provider: .kiro)
        var saved: WidgetSnapshot?
        store._test_widgetSnapshotSaveOverride = { saved = $0 }
        defer { store._test_widgetSnapshotSaveOverride = nil }
        store.persistWidgetSnapshot(reason: "kiro-daily-test")
        await store.widgetSnapshotPersistTask?.value
        let entry = try #require(saved?.entries.first { $0.provider == .kiro })
        #expect(entry.dailyUsage.compactMap(\.credits).reduce(0, +).rounded() == 400)

        store.settings.historicalTrackingEnabled = false
        #expect(store.kiroWidgetDailyUsage(for: .kiro, snapshot: store.snapshots[.kiro], now: now)?.isEmpty == true)
        #expect(store.kiroWidgetDailyUsage(for: .codex, snapshot: nil, now: now) == nil)
    }
}
