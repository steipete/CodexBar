import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageCodexReportSumsTests {
    /// The menu shows hours from the sums and quota windows from the single requests. Both must tell the same.
    @Test(arguments: [true, false], [true, false])
    func `hours add up to the same totals as their requests`(ownerIsClear: Bool, includesPlan: Bool) throws {
        var random = SeededRandom(state: 42)
        for _ in 0..<300 {
            var combined = CostUsageScanner.CodexReportGroup()
            var expected: [Date: CostUsageTemporalTotals] = [:]
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                var session = CostUsageScanner.CodexReportGroup()
                var requests: [CostUsageScanner.CodexReportRequest] = []
                for _ in 0..<Int.random(in: 0...5, using: &random) {
                    let request = Self.request(using: &random)
                    let hour = Date(timeIntervalSince1970: Double(Int.random(in: 0...2, using: &random)) * 3600)
                    session.add(request, hour: hour)
                    requests.append(request)

                    let amount = request.amount(ownerIsClear: ownerIsClear, includesPlan: includesPlan)
                    var totals = expected[hour] ?? .init()
                    totals.addTokens(request.input)
                    totals.addTokens(request.output)
                    totals.addCost(amount.costUSD, isComplete: amount.isComplete)
                    expected[hour] = totals
                }
                session.keep(requests, rows: [])
                combined.merge(session)
            }
            var hours: [Date: CostUsageTemporalTotals] = [:]
            combined.addHours(ownerIsClear: ownerIsClear, includesPlan: includesPlan, to: &hours)
            #expect(hours.keys.sorted() == expected.keys.sorted())
            for (hour, totals) in expected {
                let actual = try #require(hours[hour])
                #expect(actual.hourlyEntry(hour: hour) == totals.hourlyEntry(hour: hour))
            }
        }
    }

    @Test
    func `a report without quota windows has the same totals and no single requests`() throws {
        let fixture = try ReadWorkFixture(fileCount: 3, rowsPerFile: 4)
        defer { fixture.remove() }
        var cache = fixture.canonical
        let start = Int64(fixture.now.timeIntervalSince1970 * 1000)
        for path in cache.files.keys {
            let rows = fixture.canonical.files[path]?.codexRows
            cache.files[path]?.codexRows = rows?.enumerated().map { index, row in
                CostUsageScanner.CodexUsageRow(
                    day: row.day,
                    model: row.model,
                    turnID: row.turnID,
                    eventIndex: row.eventIndex,
                    timestampUnixMs: start - Int64(index) * 1_200_000,
                    input: row.input,
                    cached: row.cached,
                    output: row.output,
                    responseID: row.responseID)
            }
        }
        #expect(!fixture.save(cache).catchUpRequired)
        func reports(quotaSlices: Bool) -> CostUsageDailyReport {
            fixture.store.syncLoadCodexReadView(
                calendar: fixture.calendar,
                purpose: .report,
                report: .init(
                    range: fixture.range,
                    cacheRoot: fixture.env.cacheRoot,
                    includesQuotaSlices: quotaSlices))
                .reports(
                    range: fixture.range,
                    cacheRoot: fixture.env.cacheRoot,
                    roots: [],
                    includeQuotaSlices: quotaSlices).daily
        }
        let full = reports(quotaSlices: true)
        let totals = reports(quotaSlices: false)
        // Requests of the same moment share an entry.
        #expect(full.quotaSlices.count == 4)
        #expect(totals.quotaSlices.isEmpty)
        #expect(totals.hourly.count > 1)
        #expect(totals.hourly == full.hourly)
        #expect(totals.hourly == fixture.fullReport(cache).hourly)
        #expect(totals.data == full.data)
        #expect(totals.data == fixture.fullReport(cache).data)
    }

    @Test
    func `requests before the quota weeks count but keep no exact time`() throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 1)
        defer { fixture.remove() }
        let calendar = fixture.calendar
        let reach = CostUsageTokenSnapshot.quotaWeekReachDays
        var cache = fixture.canonical
        cache.days = [:]
        for (path, age) in zip(cache.files.keys.sorted(), [reach, reach + 1]) {
            let date = try #require(calendar.date(byAdding: .day, value: -age, to: fixture.now))
            let day = CostUsageLocalDay.key(from: date, calendar: calendar)
            let row = try #require(cache.files[path]?.codexRows?.first)
            cache.files[path]?.codexRows = [CostUsageScanner.CodexUsageRow(
                day: day,
                model: row.model,
                turnID: row.turnID,
                eventIndex: row.eventIndex,
                timestampUnixMs: Int64(date.timeIntervalSince1970 * 1000),
                input: row.input,
                cached: row.cached,
                output: row.output)]
            cache.files[path]?.days = [day: [row.model: [row.input, row.cached, row.output]]]
            cache.days[day] = [row.model: [row.input, row.cached, row.output]]
        }
        let since = try #require(calendar.date(byAdding: .day, value: -364, to: fixture.now))
        let report = CostUsageScanner.buildCodexReportFromCache(
            cache: cache,
            range: .init(since: since, until: fixture.now, calendar: calendar),
            modelsDevCacheRoot: fixture.env.cacheRoot)
        #expect(report.data.count == 2)
        #expect(report.hourly.map(\.totalTokens) == [13, 13])
        #expect(report.quotaSlices.map(\.timestamp) == [calendar.date(byAdding: .day, value: -reach, to: fixture.now)])
    }

    private static func request(using random: inout SeededRandom) -> CostUsageScanner.CodexReportRequest {
        let basis = [CostUsageScanner.CodexRequestBasis.settled, .estimated, .included]
            .randomElement(using: &random) ?? .settled
        // Quarters add up exactly in any order.
        let cost = Double(Int.random(in: 0...40, using: &random)) / 4
        return .init(
            timestampUnixMs: nil,
            input: Int.random(in: 0...1000, using: &random),
            output: Int.random(in: 0...1000, using: &random),
            cost: basis == .included ? 0 : Int.random(in: 0...4, using: &random) == 0 ? nil : cost,
            basis: basis,
            isComplete: basis == .included || Int.random(in: 0...4, using: &random) != 0)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        self.state &+= 0x9E37_79B9_7F4A_7C15
        var value = self.state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
