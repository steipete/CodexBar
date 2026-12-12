import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityTemporalBucketsTests {
    private typealias Fixture = AntigravityLocalFixture

    @Test
    func `copied session rows deduplicate without dropping legitimate ID-less rows or cross-session IDs`() throws {
        let fixture = try Fixture()
        let blobs = [Fixture.blob(), Fixture.blob(), Fixture.blob(response: "same"), Fixture.blob(response: "same")]
        let original = try fixture.database(blobs: blobs)
        let root = fixture.context.databaseRoots[1]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: original, to: root.appendingPathComponent(original.lastPathComponent))
        try fixture.database("session-b", rootIndex: 2, blobs: [Fixture.blob(response: "same")])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 748)
        #expect(report.report.data.first?.requestCount == 4)
        #expect(report.report.hourly.count == 1)
        #expect(report.report.hourly.first?.totalTokens == 748)
        #expect(report.report.quotaSlices.count == 1)
        #expect(report.report.quotaSlices.first?.totalTokens == 748)
    }

    @Test
    func `local report populates hourly buckets quota slices modelsUsed and summary totals`() throws {
        let fixture = try Fixture()
        let calendar = Fixture.calendar

        // Two events in the same hour (10:15 and 10:45 UTC) and one in a later hour (13:20 UTC).
        let s1: UInt64 = 1_787_825_700 // 2026-08-27T10:15:00Z
        let s2: UInt64 = 1_787_827_500 // 2026-08-27T10:45:00Z
        let s3: UInt64 = 1_787_836_800 // 2026-08-27T13:20:00Z

        try fixture.database("session-temporal", blobs: [
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 100,
                output: 20,
                cacheRead: 10,
                reasoning: 5,
                seconds: s1),
            Fixture.blob(
                model: "claude-sonnet-4-5",
                input: 200,
                output: 40,
                cacheRead: 20,
                reasoning: 10,
                seconds: s2),
            Fixture.blob(
                model: "unpriced-fictional-model",
                input: 50,
                output: 10,
                cacheRead: 5,
                reasoning: 0,
                seconds: s3),
        ])

        let result = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: fixture.context,
            calendar: calendar,
            estimateCost: true)
        #expect(result.coverage == .complete)
        #expect(result.report.data.count == 1)

        let entry = try #require(result.report.data.first)
        #expect(entry.modelsUsed?.count == 3)
        #expect(Set(entry.modelsUsed ?? []) == Set([
            "gemini-2.5-flash",
            "claude-sonnet-4-5",
            "unpriced-fictional-model",
        ]))
        #expect(entry.modelBreakdowns?.map(\.modelName) == entry.modelsUsed)

        let summary = try #require(result.report.summary)
        #expect(summary.totalInputTokens == 350)
        #expect(summary.totalOutputTokens == 70)
        #expect(summary.cacheReadTokens == 35)
        #expect(summary.cacheCreationTokens == 0)
        #expect(summary.reasoningTokens == 15)
        #expect(summary.totalTokens == 470)

        // Two distinct hours: 10:00Z (135 + 270 = 405 tokens) and 13:00Z (65 tokens, unpriced).
        try #require(result.report.hourly.count == 2)
        #expect(result.report.hourly[0].totalTokens == 405)
        #expect(result.report.hourly[0].tokensAreComplete == true)
        #expect(result.report.hourly[1].totalTokens == 65)
        #expect(result.report.hourly[1].costIsComplete == false)

        // Three exact-timestamp quota slices (Fixture.blob encodes +250ms nanos).
        #expect(result.report.quotaSlices.count == 3)
        #expect(result.report.quotaSlices.map { Int64($0.timestamp.timeIntervalSince1970 * 1000) } == [
            Int64(s1) * 1000 + 250,
            Int64(s2) * 1000 + 250,
            Int64(s3) * 1000 + 250,
        ])
        #expect(result.report.quotaSlices.compactMap(\.totalTokens) == [135, 270, 65])
    }

    @Test
    func `windowed snapshot preserves hourly buckets and quota slices within historyDays`() async throws {
        let fixture = try Fixture()
        // Fixture.now is 2026-08-27 12:00 UTC (1_787_832_000).
        let recentSeconds: UInt64 = 1_787_828_400 // 2026-08-27 11:00 UTC (same day)
        let oldSeconds: UInt64 = 1_770_000_000 // > 200 days earlier

        try fixture.database("session-window", blobs: [
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 100,
                output: 25,
                cacheRead: 0,
                reasoning: 0,
                seconds: recentSeconds),
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 500,
                output: 100,
                cacheRead: 0,
                reasoning: 0,
                seconds: oldSeconds),
        ])

        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.daily.count == 1)
        #expect(snapshot.hourly.count == 1)
        #expect(snapshot.hourly.first?.totalTokens == 125)
        #expect(snapshot.quotaSlices.count == 1)
        #expect(snapshot.quotaSlices.first?.totalTokens == 125)
        #expect(snapshot.quotaSlices.first?.timestamp == Date(timeIntervalSince1970: Double(recentSeconds) + 0.25))
    }

    @Test
    func `quota week summaries split a mid day reset across adjacent windows`() async throws {
        let fixture = try Fixture()
        let calendar = Fixture.calendar

        // Mid-day reset boundary at 2026-08-27T12:00:00Z via resetAt = 2026-09-03T12:00:00Z.
        let beforeResetSeconds: UInt64 = 1_787_823_000 // 2026-08-27T09:30:00Z
        let afterResetSeconds: UInt64 = 1_787_841_000 // 2026-08-27T14:30:00Z
        let now = Date(timeIntervalSince1970: 1_787_853_600) // 2026-08-27T18:00:00Z
        let resetAt = Date(timeIntervalSince1970: 1_788_436_800) // 2026-09-03T12:00:00Z

        try fixture.database("session-reset-split", blobs: [
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 100,
                output: 20,
                cacheRead: 10,
                reasoning: 5,
                seconds: beforeResetSeconds),
            Fixture.blob(
                model: "claude-sonnet-4-5",
                input: 200,
                output: 40,
                cacheRead: 20,
                reasoning: 10,
                seconds: afterResetSeconds),
        ])

        let snapshot = try await fixture.snapshot()
        let weeks = snapshot.quotaWeekSummaries(
            resetAt: resetAt,
            weekCount: 2,
            now: now,
            calendar: calendar)
        try #require(weeks.count == 2)
        #expect(weeks[0].offset == 0)
        #expect(weeks[0].totalTokens == 270)
        #expect(weeks[0].tokensAreComplete == true)
        #expect(weeks[1].offset == 1)
        #expect(weeks[1].totalTokens == 135)
        #expect(weeks[1].tokensAreComplete == true)

        // Simulate a legacy coarse snapshot without hourly or exact slices: the cut reset day is omitted.
        let legacySnapshot = CostUsageTokenSnapshot(
            sessionTokens: snapshot.sessionTokens,
            sessionCostUSD: snapshot.sessionCostUSD,
            sessionRequests: snapshot.sessionRequests,
            last30DaysTokens: snapshot.last30DaysTokens,
            last30DaysCostUSD: snapshot.last30DaysCostUSD,
            last30DaysRequests: snapshot.last30DaysRequests,
            currencyCode: snapshot.currencyCode,
            historyDays: snapshot.historyDays,
            historyCoverageIsEstablished: snapshot.historyCoverageIsEstablished,
            historyScanIsPartial: snapshot.historyScanIsPartial,
            historyLabel: snapshot.historyLabel,
            meteredCostUSD: snapshot.meteredCostUSD,
            costProvenance: snapshot.costProvenance,
            credentialScopeFingerprint: snapshot.credentialScopeFingerprint,
            daily: snapshot.daily,
            projects: snapshot.projects,
            sessions: snapshot.sessions,
            detailsAreComplete: snapshot.detailsAreComplete,
            hourly: [],
            quotaSlices: [],
            updatedAt: snapshot.updatedAt)
        let legacyWeeks = legacySnapshot.quotaWeekSummaries(
            resetAt: resetAt,
            weekCount: 2,
            now: now,
            calendar: calendar)
        try #require(legacyWeeks.count == 2)
        #expect(legacyWeeks[0].totalTokens == nil)
        #expect(legacyWeeks[0].tokensAreComplete == false)
        #expect(legacyWeeks[1].totalTokens == nil)
        #expect(legacyWeeks[1].tokensAreComplete == false)
    }

    @Test
    func `mixed priced and unpriced events retain subtotals and flag partial completeness`() async throws {
        let fixture = try Fixture()
        let calendar = Fixture.calendar
        // Day 1 (2026-08-26): unpriced only.
        let day1S: UInt64 = 1_787_734_800 // 2026-08-26T09:00:00Z
        // Day 2 (2026-08-27): same hour has priced + unpriced events, plus unattributed zero.
        let day2PricedS: UInt64 = 1_787_825_700 // 2026-08-27T10:15:00Z
        let day2UnpricedS: UInt64 = 1_787_826_300 // 2026-08-27T10:25:00Z
        let day2ZeroS: UInt64 = 1_787_835_600 // 2026-08-27T13:00:00Z

        try fixture.database("session-mixed-pricing", blobs: [
            Fixture.blob(
                model: "unpriced-fictional-model",
                input: 40,
                output: 10,
                cacheRead: 0,
                reasoning: 0,
                seconds: day1S),
            Fixture.blob(
                model: "claude-sonnet-4-5",
                input: 100,
                output: 20,
                cacheRead: 10,
                reasoning: 5,
                seconds: day2PricedS),
            Fixture.blob(
                model: "unpriced-fictional-model",
                input: 60,
                output: 15,
                cacheRead: 0,
                reasoning: 0,
                seconds: day2UnpricedS),
            Fixture.blob(
                model: nil,
                label: nil,
                input: 0,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: day2ZeroS),
        ])

        let pricingRoot = fixture.root.appendingPathComponent("scanner-cache")
        let result = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: fixture.context,
            calendar: calendar,
            estimateCost: true,
            pricingCacheRoot: pricingRoot)
        #expect(result.coverage == .complete)
        try #require(result.report.data.count == 2)

        let day1 = result.report.data[0]
        #expect(day1.costUSD == nil)
        #expect(day1.unpricedRequestCount == 1)
        #expect(day1.estimatedRequestCount == 0)

        let day2 = result.report.data[1]
        let expectedDay2Cost = try #require(day2.costUSD)
        #expect(expectedDay2Cost > 0)
        #expect(day2.unpricedRequestCount == 1)
        #expect(day2.estimatedRequestCount == 2)
        #expect(day2.modelsUsed == ["claude-sonnet-4-5", "unpriced-fictional-model"])
        #expect(try abs(#require(result.report.summary?.totalCostUSD) - expectedDay2Cost) < 1e-12)

        // Day 1 hour (09:00Z): unpriced only -> costUSD == nil, costIsComplete == false.
        // Day 2 hour (10:00Z): priced + unpriced -> retains priced subtotal, costIsComplete == false.
        // Day 2 hour (13:00Z): unattributed zero -> costUSD == 0, costIsComplete == true.
        try #require(result.report.hourly.count == 3)
        #expect(result.report.hourly[0].costUSD == nil)
        #expect(result.report.hourly[0].costIsComplete == false)
        #expect(try abs(#require(result.report.hourly[1].costUSD) - expectedDay2Cost) < 1e-12)
        #expect(result.report.hourly[1].costIsComplete == false)
        #expect(result.report.hourly[1].totalTokens == 210)
        #expect(result.report.hourly[1].tokensAreComplete == true)
        #expect(result.report.hourly[2].costUSD == 0)
        #expect(result.report.hourly[2].costIsComplete == true)
        #expect(result.report.hourly[2].totalTokens == 0)

        let snapshot = try await fixture.snapshot()
        #expect(try abs(#require(snapshot.last30DaysCostUSD) - expectedDay2Cost) < 1e-12)
        let resetAt = Date(timeIntervalSince1970: 1_787_875_200) // 2026-08-28T00:00:00Z
        let weeks = snapshot.quotaWeekSummaries(
            resetAt: resetAt,
            weekCount: 1,
            now: Fixture.now,
            calendar: calendar)
        try #require(weeks.count == 1)
        #expect(try abs(#require(weeks[0].totalCostUSD) - expectedDay2Cost) < 1e-12)
        #expect(weeks[0].costIsComplete == false)
        #expect(weeks[0].tokensAreComplete == true)
        #expect(weeks[0].totalTokens == 260)
    }

    @Test
    func `empty database and zero token events produce consistent temporal and summary state`() async throws {
        let emptyFixture = try Fixture()
        try emptyFixture.database("session-empty", blobs: [])
        let emptyReport = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: emptyFixture.context,
            calendar: Fixture.calendar,
            estimateCost: true)
        #expect(emptyReport.coverage == .complete)
        #expect(emptyReport.report.data.isEmpty)
        #expect(emptyReport.report.summary == nil)
        #expect(emptyReport.report.hourly.isEmpty)
        #expect(emptyReport.report.quotaSlices.isEmpty)
        let emptySnapshot = try await emptyFixture.snapshot()
        #expect(emptySnapshot.last30DaysTokens == 0)
        #expect(emptySnapshot.last30DaysCostUSD == 0)

        let zeroFixture = try Fixture()
        try zeroFixture.database("session-zero", blobs: [
            Fixture.blob(
                model: nil,
                label: nil,
                input: 0,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: 1_787_832_000),
        ])
        let zeroReport = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: zeroFixture.context,
            calendar: Fixture.calendar,
            estimateCost: true)
        #expect(zeroReport.coverage == .complete)
        #expect(zeroReport.report.data.count == 1)
        let zeroEntry = try #require(zeroReport.report.data.first)
        #expect(zeroEntry.totalTokens == 0)
        #expect(zeroEntry.costUSD == 0)
        #expect(zeroEntry.modelsUsed == nil)
        #expect(zeroReport.report.summary?.totalTokens == 0)
        #expect(zeroReport.report.summary?.totalCostUSD == 0)
        try #require(zeroReport.report.hourly.count == 1)
        #expect(zeroReport.report.hourly[0].totalTokens == 0)
        #expect(zeroReport.report.hourly[0].costUSD == 0)
        #expect(zeroReport.report.hourly[0].tokensAreComplete == true)
        #expect(zeroReport.report.hourly[0].costIsComplete == true)
    }

    @Test
    func `dst fall back and half hour timezones keep distinct hourly buckets and local days`() throws {
        // America/New_York falls back on 2026-11-01 at 06:00 UTC (02:00 EDT -> 01:00 EST).
        let nyCalendar = CostUsageBucketTimeZone.calendar(identifier: "America/New_York")
        let nyFixture = try Fixture()
        let oct31NightNY: UInt64 = 1_793_503_800 // 2026-11-01T03:30:00Z = 2026-10-31 23:30 EDT
        let nov1First1AM: UInt64 = 1_793_510_100 // 2026-11-01T05:15:00Z = 2026-11-01 01:15 EDT
        let nov1Second1AM: UInt64 = 1_793_513_700 // 2026-11-01T06:15:00Z = 2026-11-01 01:15 EST

        try nyFixture.database("session-dst", blobs: [
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 10,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: oct31NightNY),
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 20,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: nov1First1AM),
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 30,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: nov1Second1AM),
        ])

        let nyResult = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: nyFixture.context,
            calendar: nyCalendar,
            estimateCost: true)
        #expect(nyResult.report.data.map(\.date) == ["2026-10-31", "2026-11-01"])
        #expect(nyResult.report.data.map(\.totalTokens) == [10, 50])
        #expect(nyResult.report.hourly.count == 3)
        #expect(nyResult.report.hourly.map(\.hour) == [
            Date(timeIntervalSince1970: 1_793_502_000), // 2026-11-01T03:00:00Z
            Date(timeIntervalSince1970: 1_793_509_200), // 2026-11-01T05:00:00Z (EDT 1 AM)
            Date(timeIntervalSince1970: 1_793_512_800), // 2026-11-01T06:00:00Z (EST 1 AM)
        ])
        #expect(nyResult.report.hourly.map(\.totalTokens) == [10, 20, 30])

        // Asia/Kolkata (UTC+05:30) aligns hourly buckets on :30 UTC boundaries.
        let istCalendar = CostUsageBucketTimeZone.calendar(identifier: "Asia/Kolkata")
        let istFixture = try Fixture()
        let istDay1Late: UInt64 = 1_787_854_500 // 2026-08-27T18:15:00Z = 2026-08-27 23:45 IST
        let istDay2Early: UInt64 = 1_787_856_300 // 2026-08-27T18:45:00Z = 2026-08-28 00:15 IST
        try istFixture.database("session-ist", blobs: [
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 40,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: istDay1Late),
            Fixture.blob(
                model: "gemini-2.5-flash",
                input: 50,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: istDay2Early),
        ])
        let istResult = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: istFixture.context,
            calendar: istCalendar,
            estimateCost: true)
        #expect(istResult.report.data.map(\.date) == ["2026-08-27", "2026-08-28"])
        #expect(istResult.report.hourly.map(\.hour) == [
            Date(timeIntervalSince1970: 1_787_851_800), // 2026-08-27T17:30:00Z (23:00 IST)
            Date(timeIntervalSince1970: 1_787_855_400), // 2026-08-27T18:30:00Z (00:00 IST)
        ])
    }

    @Test
    func `quota week summaries treat resetAt boundary as half open start inclusive and end exclusive`() async throws {
        let fixture = try Fixture()
        let calendar = Fixture.calendar

        // Boundary instant at 2026-08-27T12:00:00.000Z.
        let boundarySeconds: UInt64 = 1_787_832_000
        let beforeSeconds: UInt64 = boundarySeconds - 1 // 11:59:59.000Z (< boundary)
        let boundaryDate = Date(timeIntervalSince1970: TimeInterval(boundarySeconds))
        let futureResetAt = boundaryDate.addingTimeInterval(7 * 24 * 60 * 60)

        try fixture.database("session-reset-exact", blobs: [
            Self.exactSecondBlob(model: "gemini-2.5-flash", input: 100, seconds: beforeSeconds),
            Self.exactSecondBlob(model: "gemini-2.5-flash", input: 250, seconds: boundarySeconds),
        ])

        let snapshot = try await fixture.snapshot()

        // When resetAt == futureResetAt (> now), window 0 is [boundaryDate, futureResetAt)
        // and window 1 is [boundaryDate - 7d, boundaryDate).
        let futureWeeks = snapshot.quotaWeekSummaries(
            resetAt: futureResetAt,
            weekCount: 2,
            now: boundaryDate.addingTimeInterval(60),
            calendar: calendar)
        try #require(futureWeeks.count == 2)
        #expect(futureWeeks[0].totalTokens == 250)
        #expect(futureWeeks[1].totalTokens == 100)

        // When resetAt == boundaryDate and now == boundaryDate (elapsed reset rolls forward),
        // window 0 becomes [boundaryDate, boundaryDate + 7d) and window 1 is [boundaryDate - 7d, boundaryDate).
        let elapsedWeeks = snapshot.quotaWeekSummaries(
            resetAt: boundaryDate,
            weekCount: 2,
            now: boundaryDate,
            calendar: calendar)
        try #require(elapsedWeeks.count == 2)
        #expect(elapsedWeeks[0].totalTokens == 250)
        #expect(elapsedWeeks[1].totalTokens == 100)

        // When now < boundaryDate == resetAt, window 0 is [boundaryDate - 7d, boundaryDate),
        // so timestamp == resetAt is excluded from window 0 and only timestamp < resetAt counts.
        let preResetWeeks = snapshot.quotaWeekSummaries(
            resetAt: boundaryDate,
            weekCount: 1,
            now: boundaryDate.addingTimeInterval(-60),
            calendar: calendar)
        try #require(preResetWeeks.count == 1)
        #expect(preResetWeeks[0].totalTokens == 100)
    }

    private static func exactSecondBlob(model: String, input: UInt64, seconds: UInt64) -> [UInt8] {
        let usage = Fixture.varint(1, 1298) + Fixture.varint(2, input)
        let chat = Fixture.message(4, usage)
            + Fixture.message(9, Fixture.message(4, Fixture.varint(1, seconds) + Fixture.varint(2, 0)))
            + Fixture.message(19, Array(model.utf8))
        return Fixture.message(1, chat)
    }
}
