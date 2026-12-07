import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct CostReportingPeriodRollingSliceTests {
    /// UTC-12, UTC, UTC+5:45, UTC+13, and UTC+14 cover every day-boundary shift a bucket zone can cause.
    private static let offsets = [-43200, 0, 20700, 46800, 50400]
    private static let now = Date(timeIntervalSince1970: 1_796_637_600) // 2026-12-07T10:00:00Z

    // MARK: Generic contract

    @Test(arguments: Self.offsets, [7, 30])
    func `a wide local snapshot narrows totals daily rows label and metered spend together`(
        offset: Int,
        days: Int)
    {
        let calendar = Self.calendar(offset)
        let source = Self.snapshot(days: 90, historyDays: 365, now: Self.now, calendar: calendar, metered: 99)
        let selected = source.selecting(.rolling(days: days), now: Self.now, calendar: calendar)

        #expect(selected.daily.count == days)
        #expect(selected.daily.map(\.date) == Array(source.daily.suffix(days)).map(\.date))
        #expect(selected.last30DaysTokens == days * 10)
        #expect(selected.last30DaysCostUSD == Double(days))
        #expect(selected.last30DaysRequests == days)
        #expect(selected.historyDays == days)
        #expect(selected.historyLabel == nil)
        #expect(selected.periodLabel == "Last \(days) days")
        #expect(selected.historyCoverageIsEstablished)
        #expect(selected.meteredCostUSD == nil)
        #expect(selected.currencyCode == "EUR")
        #expect(selected.costProvenance == .vendorMetered)
        #expect(selected.sessionTokens == 10)
        #expect(selected.updatedAt == source.updatedAt)
    }

    @Test
    func `the selected window equal to the snapshot window is the identical snapshot`() {
        let calendar = Self.calendar(0)
        let source = Self.snapshot(days: 30, historyDays: 30, now: Self.now, calendar: calendar, metered: 5)
        #expect(source.selecting(.rolling(days: 30), now: Self.now, calendar: calendar) == source)
    }

    @Test(arguments: Self.offsets)
    func `a wider selection keeps the snapshot at its honest coverage without widening historyDays`(offset: Int) {
        let calendar = Self.calendar(offset)
        let source = Self.snapshot(days: 30, historyDays: 30, now: Self.now, calendar: calendar, metered: 30)
        let selected = source.selecting(.rolling(days: 90), now: Self.now, calendar: calendar)
        #expect(selected == source)
        #expect(selected.historyDays == 30)
        #expect(selected.historyLabel == "Last 30 days")
        #expect(selected.historyCoverageIsEstablished)
        #expect(selected.last30DaysCostUSD == 30)
        #expect(selected.meteredCostUSD == 30)
    }

    @Test
    func `an idle narrower window is zero only for the metrics the source tracks and only when fully scanned`() {
        let calendar = Self.calendar(0)
        let old = Self.key(Self.now.addingTimeInterval(-20 * 86400), calendar)
        for partial in [false, true] {
            let source = CostUsageFetcher.tokenSnapshot(
                from: .init(data: [Self.entry(old, tokens: nil, cost: 4, requests: nil)], summary: nil),
                now: Self.now,
                historyDays: 30,
                calendar: calendar,
                historyScanIsPartial: partial)
            let selected = source.selecting(.rolling(days: 7), now: Self.now, calendar: calendar)
            #expect(selected.daily.isEmpty)
            #expect(selected.last30DaysCostUSD == (partial ? nil : 0))
            #expect(selected.last30DaysTokens == nil)
            #expect(selected.last30DaysRequests == nil)
        }
    }

    // MARK: Provider shapes

    @Test(arguments: Self.offsets, [7, 30])
    func `OpenAI keeps vendor metered model rows and its own session when sliced`(offset: Int, days: Int) {
        let calendar = Self.calendar(offset)
        let modelRows = [CostUsageDailyReport.ModelBreakdown(
            modelName: "example-model",
            costUSD: 1,
            totalTokens: 10,
            requestCount: 1)]
        let daily = Self.dayKeys(endingAt: Self.now, count: 40, calendar: Self.calendar(0)).map {
            CostUsageDailyReport.Entry(
                date: $0,
                inputTokens: 6,
                outputTokens: 4,
                totalTokens: 10,
                requestCount: 1,
                costUSD: 1,
                modelsUsed: ["example-model"],
                modelBreakdowns: modelRows)
        }
        let source = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 1,
            sessionRequests: 1,
            last30DaysTokens: 400,
            last30DaysCostUSD: 40,
            last30DaysRequests: 40,
            historyDays: 40,
            costProvenance: .vendorMetered,
            daily: daily,
            updatedAt: Self.now)
        let selected = source.selecting(.rolling(days: days), now: Self.now, calendar: calendar)
        // UTC-keyed rows viewed from a zone ahead of UTC leave the viewer's newest local day without a row.
        #expect((days - 1)...days ~= selected.daily.count)
        #expect(selected.daily.allSatisfy { $0.modelBreakdowns == modelRows })
        #expect(selected.last30DaysCostUSD == Double(selected.daily.count))
        #expect(selected.sessionCostUSD == 1)
        #expect(selected.costProvenance == .vendorMetered)
    }

    @Test(arguments: Self.offsets)
    func `Mistral keeps its currency and latest billing day session when sliced`(offset: Int) {
        let calendar = Self.calendar(offset)
        let source = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 2.5,
            last30DaysTokens: 140,
            last30DaysCostUSD: 14,
            currencyCode: "EUR",
            historyDays: 14,
            costProvenance: .vendorMetered,
            daily: Self.dayKeys(endingAt: Self.now, count: 14, calendar: Self.calendar(0))
                .map { Self.entry($0, requests: nil) },
            updatedAt: Self.now)
        let selected = source.selecting(.rolling(days: 7), now: Self.now, calendar: calendar)
        #expect(selected.currencyCode == "EUR")
        #expect(selected.sessionTokens == 10)
        #expect(selected.sessionCostUSD == 2.5)
        #expect(selected.last30DaysRequests == nil)
        #expect(selected.last30DaysCostUSD == Double(selected.daily.count))
        #expect(selected.daily.count <= 7)
    }

    /// A fresh month-to-date billing snapshot has fewer days than the default 30-day rolling setting, so narrowing-only
    /// slicing leaves its honest coverage and "This month" label intact instead of marking it unestablished.
    @Test
    func `a fresh Mistral month to date snapshot under the default 30 day selection stays intact`() {
        let utc = Self.calendar(0)
        let usage = MistralUsageSnapshot(
            totalCost: 7,
            currency: "eur",
            currencySymbol: "€",
            totalInputTokens: 70,
            totalOutputTokens: 0,
            totalCachedTokens: 0,
            modelCount: 1,
            daily: Self.dayKeys(endingAt: Self.now, count: 7, calendar: utc).map {
                MistralDailyUsageBucket(day: $0, cost: 1, inputTokens: 10, cachedTokens: 0, outputTokens: 0, models: [])
            },
            startDate: Date(timeIntervalSince1970: 1_796_083_200), // 2026-12-01T00:00:00Z
            endDate: Date(timeIntervalSince1970: 1_798_675_199), // 2026-12-30T23:59:59Z
            updatedAt: Self.now)
        let source = usage.toCostUsageTokenSnapshot(historyDays: 30)
        #expect(source.historyDays == 7)
        #expect(source.historyLabel == "This month")
        #expect(source.historyCoverageIsEstablished)

        let selected = source.selecting(.rolling(days: 30), now: Self.now, calendar: utc)
        #expect(selected == source)
        #expect(selected.historyDays == 7)
        #expect(selected.historyLabel == "This month")
        #expect(selected.historyCoverageIsEstablished)
        #expect(selected.last30DaysCostUSD == 7)
        #expect(selected.currencyCode == "EUR")
    }

    @Test(arguments: [7, 1])
    func `OpenAI keeps its UTC days when a UTC-12 viewer slices a rolling window`(days: Int) {
        let updatedAt = Date(timeIntervalSince1970: 1_784_181_600) // 2026-07-16T06:00:00Z
        let buckets = (0..<7).map { offset -> OpenAIAPIUsageSnapshot.DailyBucket in
            let start = Date(timeIntervalSince1970: 1_784_160_000 - Double(6 - offset) * 86400) // 2026-07-16T00:00Z
            let day = CostUsageLocalDay.key(from: start, calendar: Self.calendar(0))
            return .init(
                day: day,
                startTime: start,
                endTime: start.addingTimeInterval(86400),
                costUSD: offset == 6 ? 9 : 1,
                requests: 1,
                inputTokens: 6,
                cachedInputTokens: 0,
                outputTokens: 4,
                totalTokens: 10,
                lineItems: [],
                models: [])
        }
        let source = OpenAIAPIUsageSnapshot(daily: buckets, updatedAt: updatedAt, historyDays: 30)
            .toCostUsageTokenSnapshot()
        #expect(source.bucketTimeZone == TimeZone(secondsFromGMT: 0))

        let selected = source.selecting(.rolling(days: days), now: updatedAt, calendar: Self.calendar(-43200))
        #expect(selected.daily.last?.date == "2026-07-16")
        #expect(selected.daily.count == days)
        #expect(selected.sessionCostUSD == 9)
        #expect(selected.last30DaysCostUSD == (days == 1 ? 9 : 15))
    }

    @Test(arguments: [7, 1])
    func `DeepSeek month to date keeps its UTC days when a UTC-12 viewer slices a rolling window`(days: Int) {
        let updatedAt = Date(timeIntervalSince1970: 1_784_181_600) // 2026-07-16T06:00:00Z
        let daily = (1...16).map {
            DeepSeekDailyUsage(
                date: String(format: "2026-07-%02d", $0),
                totalTokens: 10,
                cost: $0 == 16 ? 9 : 1,
                requestCount: 1)
        }
        let source = DeepSeekUsageSummary(
            todayTokens: 10,
            currentMonthTokens: 160,
            todayCost: 9,
            currentMonthCost: 24,
            requestCount: 1,
            currentMonthRequestCount: 16,
            topModel: nil,
            categoryBreakdown: [],
            daily: daily,
            currency: "USD",
            period: .currentMonth,
            updatedAt: updatedAt).toCostUsageTokenSnapshot(calendar: Self.calendar(-43200))
        #expect(source.bucketTimeZone == TimeZone(secondsFromGMT: 0))
        #expect(source.historyDays == 16)

        let selected = source.selecting(.rolling(days: days), now: updatedAt, calendar: Self.calendar(-43200))
        #expect(selected.daily.last?.date == "2026-07-16")
        #expect(selected.daily.count == days)
        #expect(selected.sessionCostUSD == 9)
        #expect((selected.last30DaysCostUSD ?? 0) >= 9)
        #expect(selected.last30DaysCostUSD == (days == 1 ? 9 : 15))
    }

    @Test(arguments: [1, 7])
    func `DeepSeek rolling feed keeps the zone it was fetched in when a UTC-12 viewer slices it`(days: Int) throws {
        let now = Date(timeIntervalSince1970: 1_784_181_600) // 2026-07-16T06:00:00Z
        let amount = Data(#"{"code":0,"data":{"biz_data":{"series":[]}}}"#.utf8)
        let cost = Data("""
        {"code":0,"data":{"biz_data":{"data":[{"currency":"USD","series":[{"model":"example-model","buckets":[
          {"time":1784116800,"cost":"1"},
          {"time":1784170800,"cost":"9"}]}]}]}}}
        """.utf8)
        let summary = try DeepSeekUsageCostParser.parseByAPIKey(
            amountData: amount,
            costData: cost,
            now: now,
            calendar: Self.calendar(0))
        let source = summary.toCostUsageTokenSnapshot()
        #expect(source.bucketTimeZone == TimeZone(secondsFromGMT: 0))
        #expect(source.historyDays == 30)
        #expect(source.sessionCostUSD == 9)

        let selected = source.selecting(.rolling(days: days), now: now, calendar: Self.calendar(-43200))
        #expect(selected.daily.map(\.date) == (days == 1 ? ["2026-07-16"] : ["2026-07-15", "2026-07-16"]))
        #expect(selected.last30DaysCostUSD == (days == 1 ? 9 : 10))
        #expect(selected.sessionCostUSD == 9)
    }

    @Test(arguments: Self.offsets, [7, 30])
    func `OpenCode Go list price rows narrow with the selected window`(offset: Int, days: Int) {
        let calendar = Self.calendar(offset)
        let daily = Self.dayKeys(endingAt: Self.now, count: 60, calendar: calendar).map { Self.entry($0) }
        let source = CostUsageFetcher.tokenSnapshot(
            from: .init(data: daily, summary: nil),
            now: Self.now,
            historyDays: 60,
            calendar: calendar,
            costProvenance: .listPriceEstimate)
        let selected = source.selecting(.rolling(days: days), now: Self.now, calendar: calendar)
        #expect(selected.daily.count == days)
        #expect(selected.last30DaysCostUSD == Double(days))
        #expect(selected.costProvenance == .listPriceEstimate)
        #expect(selected.sessionCostUSD == 1)
    }

    @Test(arguments: Self.offsets, [0, 1, 2, 3])
    func `OpenRouter completed UTC days never gain a zero today when sliced`(offset: Int, hour: Int) {
        let calendar = Self.calendar(offset)
        let now = Date(timeIntervalSince1970: 1_796_601_600 + Double([-1800, 1800, 28800, 84600][hour])) // 12-07 UTC
        let utc = Self.calendar(0)
        let completed = Self.dayKeys(
            endingAt: Self.now.addingTimeInterval(-86400),
            count: 30,
            calendar: utc)
        let source = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            sessionRequests: nil,
            last30DaysTokens: 300,
            last30DaysCostUSD: 30,
            last30DaysRequests: 30,
            historyDays: 30,
            historyLabel: "Last 30 days (UTC)",
            meteredCostUSD: 20,
            costProvenance: .mixed,
            daily: completed.map { Self.entry($0) },
            updatedAt: Self.now.addingTimeInterval(-86400 + 7200))
        for days in [7, 30, 90] {
            let selected = source.selecting(.rolling(days: days), now: now, calendar: calendar)
            #expect(selected.sessionTokens == nil)
            #expect(selected.sessionCostUSD == nil)
            #expect(selected.sessionRequests == nil)
            #expect(selected.costProvenance == .mixed)
            #expect(selected.last30DaysCostUSD == Double(selected.daily.count))
            #expect(selected.meteredCostUSD == (days >= 30 ? 20 : nil))
            #expect(selected.historyLabel == (days >= 30 ? "Last 30 days (UTC)" : nil))
        }
    }

    @Test(arguments: Self.offsets)
    func `DeepSeek shaped nullable cost days keep priced rows but make the window spend unknown`(offset: Int) {
        let calendar = Self.calendar(offset)
        let keys = Self.dayKeys(endingAt: Self.now, count: 30, calendar: calendar)
        let daily = keys.enumerated().map { index, key in
            Self.entry(key, cost: index == 25 ? nil : 1)
        }
        let source = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 1,
            sessionRequests: 1,
            last30DaysTokens: 300,
            last30DaysCostUSD: nil,
            last30DaysRequests: 30,
            historyDays: 30,
            costProvenance: .vendorMetered,
            daily: daily,
            updatedAt: Self.now)
        let selected = source.selecting(.rolling(days: 7), now: Self.now, calendar: calendar)
        #expect(selected.daily.count == 7)
        #expect(selected.last30DaysCostUSD == nil)
        #expect(selected.daily.compactMap(\.costUSD).count == 6)
        #expect(selected.last30DaysTokens == 70)
        #expect(selected.last30DaysRequests == 7)
        let priced = source.selecting(.rolling(days: 3), now: Self.now, calendar: calendar)
        #expect(priced.last30DaysCostUSD == 3)
    }

    @Test(arguments: [7, 30])
    func `xAI keeps unknown tokens requests and session tokens nil and drops wider metered spend`(days: Int) {
        let utc = Self.calendar(0)
        let daily = Self.dayKeys(endingAt: Self.now, count: 30, calendar: utc).map {
            Self.entry($0, tokens: nil, cost: 2, requests: nil)
        }
        let source = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 2,
            last30DaysTokens: nil,
            last30DaysCostUSD: 60,
            historyDays: 30,
            meteredCostUSD: 60,
            costProvenance: .vendorMetered,
            daily: daily,
            updatedAt: Self.now)
        let selected = source.selecting(.rolling(days: days), now: Self.now, calendar: utc)
        #expect(selected.last30DaysCostUSD == (days == 7 ? 14 : 60))
        #expect(selected.meteredCostUSD == (days == 7 ? nil : 60))
        #expect(selected.last30DaysTokens == nil)
        #expect(selected.last30DaysRequests == nil)
        #expect(selected.sessionTokens == nil)
        #expect(selected.sessionRequests == nil)

        let idle = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: 0,
            historyDays: 30,
            costProvenance: .vendorMetered,
            daily: [],
            updatedAt: Self.now).selecting(.rolling(days: 7), now: Self.now, calendar: utc)
        #expect(idle.last30DaysCostUSD == 0)
        #expect(idle.last30DaysTokens == nil)
        #expect(idle.last30DaysRequests == nil)
    }

    @Test(arguments: Self.offsets)
    func `Grok keeps unknown spend nil while local tokens narrow`(offset: Int) throws {
        let calendar = Self.calendar(offset)
        let buckets = Self.dayKeys(endingAt: Self.now, count: 30, calendar: calendar).map {
            GrokLocalDailyBucket(date: $0, totalTokens: 10, sessionCount: 1, models: ["example-model"])
        }
        let summary = GrokLocalSessionSummary(
            sessionCount: 30,
            totalTokens: 300,
            lastSessionAt: Self.now,
            primaryModel: "example-model",
            models: ["example-model"],
            daily: buckets,
            scannedAt: Self.now)
        let source = try #require(summary.toCostUsageTokenSnapshot(historyDays: 30))
        let selected = source.selecting(.rolling(days: 7), now: Self.now, calendar: calendar)
        #expect(selected.daily.count == 7)
        #expect(selected.last30DaysTokens == 70)
        #expect(selected.last30DaysRequests == 7)
        #expect(selected.last30DaysCostUSD == nil)
        #expect(selected.sessionCostUSD == nil)
        #expect(selected.meteredCostUSD == nil)
    }

    // MARK: Store wiring

    @Test @MainActor
    func `the store slices to the selected period but leaves an explicit window untouched`() {
        let settings = testSettingsStore(suiteName: "CostReportingPeriodRollingSliceTests")
        settings.costReportingPeriod = .rolling(days: 7)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let now = Date()
        let source = Self.snapshot(
            days: 30,
            historyDays: 30,
            now: now,
            calendar: settings.costUsageBucketCalendar,
            metered: 30)
        let usage = UsageSnapshot(primary: nil, secondary: nil, costUsage: source, updatedAt: now)

        #expect(store.tokenSnapshot(fromProviderSnapshot: usage, provider: .deepseek, historyDays: 30) == source)
        let sliced = store.tokenSnapshot(fromProviderSnapshot: usage, provider: .deepseek)
        #expect(sliced?.historyDays == 7)
        #expect(sliced?.daily.count == 7)
        #expect(sliced?.periodLabel == "Last 7 days")
    }

    // MARK: Fixtures

    private static func calendar(_ offset: Int) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset)!
        return calendar
    }

    private static func key(_ date: Date, _ calendar: Calendar) -> String {
        CostUsageLocalDay.key(from: date, calendar: calendar)
    }

    @Test
    func `a UTC bucketed snapshot sliced at UTC-12 picks the UTC today row matching its session cost`() {
        let minus12 = Self.calendar(-43200)
        // 2026-07-16T06:00:00Z is 2026-07-15T18:00:00-12:00 (UTC is July 16 while local is July 15).
        let now = Date(timeIntervalSince1970: 1_784_181_600)
        let source = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 9,
            last30DaysTokens: nil,
            last30DaysCostUSD: 11,
            historyDays: 30,
            costProvenance: .vendorMetered,
            daily: [
                Self.entry("2026-07-15", tokens: nil, cost: 2, requests: nil),
                Self.entry("2026-07-16", tokens: nil, cost: 9, requests: nil),
            ],
            bucketTimeZone: TimeZone(secondsFromGMT: 0),
            updatedAt: now)

        let selected = source.selecting(.rolling(days: 1), now: now, calendar: minus12)
        #expect(selected.daily.map(\.date) == ["2026-07-16"])
        #expect(selected.last30DaysCostUSD == 9)
        #expect(selected.sessionCostUSD == 9)
        #expect(selected.bucketTimeZone == TimeZone(secondsFromGMT: 0))

        // First-party UTC providers without bucketTimeZone also resolve UTC via SpendDashboardModel.bucketCalendar.
        let xaiCalendar = SpendDashboardModel.bucketCalendar(for: .xai, displayCalendar: minus12)
        let legacyXAI = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: 9,
            last30DaysTokens: nil,
            last30DaysCostUSD: 11,
            historyDays: 30,
            costProvenance: .vendorMetered,
            daily: source.daily,
            updatedAt: now)
        let slicedXAI = legacyXAI.selecting(.rolling(days: 1), now: now, calendar: xaiCalendar)
        #expect(slicedXAI.daily.map(\.date) == ["2026-07-16"])
        #expect(slicedXAI.last30DaysCostUSD == 9)
    }

    /// Oldest first, ending with the day containing `date` in `calendar`.
    private static func dayKeys(endingAt date: Date, count: Int, calendar: Calendar) -> [String] {
        (0..<count).reversed().map { self.key(calendar.date(byAdding: .day, value: -$0, to: date)!, calendar) }
    }

    private static func entry(
        _ date: String,
        tokens: Int? = 10,
        cost: Double? = 1,
        requests: Int? = 1) -> CostUsageDailyReport.Entry
    {
        CostUsageDailyReport.Entry(
            date: date,
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: tokens,
            requestCount: requests,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil)
    }

    private static func snapshot(
        days: Int,
        historyDays: Int,
        now: Date,
        calendar: Calendar,
        metered: Double) -> CostUsageTokenSnapshot
    {
        CostUsageFetcher.tokenSnapshot(
            from: .init(
                data: self.dayKeys(endingAt: now, count: days, calendar: calendar).map { self.entry($0) },
                summary: nil),
            now: now,
            historyDays: historyDays,
            currencyCode: "EUR",
            calendar: calendar,
            meteredCostUSD: metered,
            costProvenance: .vendorMetered,
            historyLabel: "Last \(historyDays) days")
    }
}
