import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageTokenSnapshotDaySelectionTests {
    @Test
    func `Codex publishes today's progress despite roundoff on an earlier day`() throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        func snapshot(_ yesterday: Double?, tokens: Int? = 100, today: Int = 20, partial: Bool = true)
            -> CostUsageTokenSnapshot
        {
            var entries: [CostUsageDailyReport.Entry] = []
            if let tokens {
                entries.append(Self.entry("2026-05-17", tokens: tokens, cost: yesterday))
            }
            entries.append(Self.entry("2026-05-18", tokens: today, cost: 0.15))
            return CostUsageFetcher.tokenSnapshot(
                from: CostUsageDailyReport(data: entries, summary: nil),
                now: now,
                historyCoverageIsEstablished: !partial,
                historyScanIsPartial: partial)
        }

        // The same sessions can be merged in a different order after a rescan.
        let sessions = Array(repeating: 0.05, count: 96)
        let cost = sessions.reduce(0, +) + 1000
        let recomputed = sessions.reduce(1000, +)
        #expect(recomputed < cost)
        let old = snapshot(cost, today: 10, partial: false)
        #expect(!old.retainsCodexHistory(over: snapshot(recomputed)))
        #expect(old.retainsCodexHistory(over: snapshot(recomputed, tokens: 99)))
        #expect(old.retainsCodexHistory(over: snapshot(recomputed, today: 10)))
        #expect(old.retainsCodexHistory(over: snapshot(cost - 1e-9)))
        #expect(old.retainsCodexHistory(over: snapshot(nil)))
        #expect(old.retainsCodexHistory(over: snapshot(nil, tokens: nil)))

        let large = snapshot(1_000_000, today: 10)
        #expect(large.retainsCodexHistory(over: snapshot(1_000_000 - 1e-9)))
        let small = snapshot(1e-6, today: 10)
        #expect(small.retainsCodexHistory(over: snapshot(1e-6 - 1e-10)))
    }

    @Test
    func `retained Codex days accept added tokens across cost roundoff but preserve real costs`() throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let range = CostUsageScanner.CostUsageDayRange(since: now, until: now)
        func report(_ tokens: Int, cost: Double?) -> CostUsageDailyReport {
            CostUsageDailyReport(data: [Self.entry(range.sinceKey, tokens: tokens, cost: cost)], summary: nil)
        }
        let prior = try #require(CostUsageCodexPreviousReport(
            report: report(100, cost: 0.1 + 0.2),
            cache: CostUsageCache(),
            reportSinceKey: range.sinceKey,
            reportUntilKey: range.untilKey))
        let advanced = prior.advancing(with: report(110, cost: 0.3), range: range, updatedAt: 42)
        #expect(advanced.data.first?.totalTokens == 110)
        #expect(advanced.data.first?.costUSD == 0.3)
        #expect(advanced.isPartial == true)
        #expect(prior.advancing(with: report(110, cost: 0.29), range: range, updatedAt: 42) == prior)
        #expect(prior.advancing(with: report(110, cost: nil), range: range, updatedAt: 42) == prior)
    }

    @Test(arguments: [Calendar.Identifier.buddhist, .japanese])
    func `local day keys stay Gregorian across reporting calendars`(_ identifier: Calendar.Identifier) throws {
        let date = try #require(CostUsageDateParser.parse("2026-05-18"))
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = .current
        let entry = Self.entry("2026-05-18", tokens: 1, cost: nil)
        #expect(CostUsageLocalDay.key(from: date, calendar: calendar) == entry.date)
        #expect(CostUsageTokenSnapshot.localDayKey(for: entry.date, calendar: calendar) == entry.date)
        #expect(CostUsageTokenSnapshot.entry(in: [entry], forLocalDayContaining: date, calendar: calendar) == entry)
        #expect(CostReportingPeriod.rolling(days: 1).entries([entry], now: date, calendar: calendar) == [entry])
    }

    @Test
    func `today lookup skips parsing local day keys and preserves the first mixed format match`() throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let entries = [
            Self.entry(" 2026-05-16 ", tokens: 1, cost: nil),
            Self.entry("2026-05-17", tokens: 2, cost: nil),
            Self.entry("May 18, 2026", tokens: 3, cost: nil),
            Self.entry("2026-05-18", tokens: 4, cost: nil),
        ]
        var parsed: [String] = []
        let match = CostUsageTokenSnapshot.entry(in: entries, forLocalDayContaining: now, calendar: .current) {
            parsed.append($0)
            return CostUsageDateParser.parse($0)
        }
        #expect(match?.totalTokens == 3)
        #expect(parsed == ["May 18, 2026"])
    }

    @Test
    func `today lookup still converts midnight when the reporting zone differs`() throws {
        let midnight = try #require(CostUsageDateParser.parse("2026-05-18"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -12 * 3600))
        let entry = Self.entry("2026-05-18", tokens: 1, cost: nil)
        #expect(CostUsageTokenSnapshot.entry(in: [entry], forLocalDayContaining: midnight, calendar: calendar) == entry)
    }

    @Test
    func `token snapshot reports zero today when latest history row is stale`() throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let report = CostUsageDailyReport(
            data: [
                Self.entry("2026-05-15", input: 200, output: 100, tokens: 300, cost: 1.5),
            ],
            summary: nil)

        let snapshot = CostUsageFetcher.tokenSnapshot(from: report, now: now)

        #expect(snapshot.sessionCostUSD == 0)
        #expect(snapshot.sessionTokens == 0)
        #expect(snapshot.last30DaysCostUSD == 1.5)
        #expect(snapshot.last30DaysTokens == 300)
        #expect(snapshot.currentDayEntry() == nil)
    }

    @Test
    func `token snapshot uses current local day instead of newest historical row`() throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let report = CostUsageDailyReport(
            data: [
                Self.entry("2026-05-17", input: 200, output: 100, tokens: 300, cost: 1.5),
                Self.entry("2026-05-18", input: 20, output: 10, tokens: 30, cost: 0.15),
            ],
            summary: nil)

        let snapshot = CostUsageFetcher.tokenSnapshot(from: report, now: now)

        #expect(snapshot.sessionCostUSD == 0.15)
        #expect(snapshot.sessionTokens == 30)
        #expect(snapshot.last30DaysCostUSD == 1.65)
        #expect(snapshot.last30DaysTokens == 330)
    }

    @Test
    func `token snapshot can preserve latest bucket semantics`() throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let report = CostUsageDailyReport(
            data: [
                Self.entry("2026-05-15", input: 200, output: 100, tokens: 300, cost: 1.5),
            ],
            summary: nil)

        let snapshot = CostUsageFetcher.tokenSnapshot(
            from: report,
            now: now,
            useCurrentLocalDayForSession: false)

        #expect(snapshot.sessionCostUSD == 1.5)
        #expect(snapshot.sessionTokens == 300)
    }

    @Test
    func `cost window start uses the local day boundary`() throws {
        let calendar = Calendar.current

        // historyDays > 1: a midday instant several days back snaps to that day's 00:00.
        let midday = try Self.localNoon(year: 2026, month: 5, day: 15)
        let snapped = CostReportingPeriod.rolling(days: 1).bounds(now: midday, calendar: calendar).lowerBound
        #expect(snapped == calendar.startOfDay(for: midday))
        #expect(snapped <= midday)

        // historyDays == 1: `since` is `now`, so the window must still cover all of today (00:00 today),
        // not collapse to the current instant.
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let today = CostReportingPeriod.rolling(days: 1).bounds(now: now, calendar: calendar).lowerBound
        #expect(today == calendar.startOfDay(for: now))
        #expect(calendar.isDate(today, inSameDayAs: now))
        #expect(today <= now)
    }

    @Test
    func `token snapshot distinguishes omitted and explicitly unknown currency`() {
        let omitted = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            daily: [],
            updatedAt: Date())
        let blank = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            currencyCode: "  ",
            daily: [],
            updatedAt: Date())
        let euro = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            currencyCode: " eur ",
            daily: [],
            updatedAt: Date())

        #expect(omitted.currencyCode == "USD")
        #expect(blank.currencyCode == "XXX")
        #expect(euro.currencyCode == "EUR")
    }

    @Test
    func `latest entry ignores invalid calendar dates`() {
        let latest = CostUsageTokenSnapshot.latestEntry(in: [
            Self.entry("2026-06-31", tokens: 999, cost: 9.99),
            Self.entry("2026-06-30", tokens: 100, cost: 1),
        ])

        #expect(latest?.date == "2026-06-30")
    }

    @Test(arguments: [true, false])
    func `empty history is zero only after coverage is established`(established: Bool) throws {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let snapshot = CostUsageFetcher.tokenSnapshot(
            from: CostUsageDailyReport(data: [], summary: nil),
            now: now,
            historyCoverageIsEstablished: established)

        #expect(snapshot.sessionCostUSD == (established ? 0 : nil))
        #expect(snapshot.sessionTokens == (established ? 0 : nil))
        #expect(snapshot.last30DaysCostUSD == (established ? 0 : nil))
        #expect(snapshot.last30DaysTokens == (established ? 0 : nil))
        #expect(snapshot.historyCoverageIsEstablished == established)
    }

    @Test(arguments: [
        ("explicit zeros", [
            Self.entry("2026-05-17", tokens: 0, cost: 0),
            Self.entry("2026-05-18", tokens: 0, cost: 0),
        ], 0.0, 0),
        ("missing cost", [
            Self.entry("2026-05-17", tokens: 10, cost: 1),
            Self.entry("2026-05-18", tokens: 20, cost: nil),
        ], nil, 30),
        ("missing tokens", [
            Self.entry("2026-05-17", tokens: 10, cost: 1),
            Self.entry("2026-05-18", tokens: nil, cost: 2),
        ], 3.0, nil),
        ("zero cost and unavailable tokens", [Self.entry("2026-05-18", tokens: nil, cost: 0)], 0.0, nil),
        ("unpriced entries", [
            Self.entry("2026-05-17", tokens: 10, cost: nil),
            Self.entry("2026-05-18", tokens: 0, cost: nil),
        ], nil, 10),
    ] as [(String, [CostUsageDailyReport.Entry], Double?, Int?)])
    func `totals preserve zero and unknown metrics`(
        scenario: String,
        entries: [CostUsageDailyReport.Entry],
        cost: Double?,
        tokens: Int?) throws
    {
        let now = try Self.localNoon(year: 2026, month: 5, day: 18)
        let report = CostUsageDailyReport(data: entries, summary: nil)
        let snapshot = CostUsageFetcher.tokenSnapshot(from: report, now: now)

        #expect(snapshot.last30DaysCostUSD == cost, "\(scenario)")
        #expect(snapshot.last30DaysTokens == tokens, "\(scenario)")
    }

    private static func entry(
        _ date: String,
        input: Int? = nil,
        output: Int? = nil,
        tokens: Int?,
        cost: Double?) -> CostUsageDailyReport.Entry
    {
        CostUsageDailyReport.Entry(
            date: date,
            inputTokens: input,
            outputTokens: output,
            totalTokens: tokens,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil)
    }

    private static func localNoon(year: Int, month: Int, day: Int) throws -> Date {
        var components = DateComponents()
        components.calendar = Calendar.current
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return try #require(components.date)
    }
}
