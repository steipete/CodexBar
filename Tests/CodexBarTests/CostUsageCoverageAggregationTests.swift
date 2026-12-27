import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct CostUsageCoverageAggregationTests {
    private func entry(
        _ priced: Int?,
        of total: Int,
        cost: Double? = 0.25,
        date: String = "2026-08-30") -> CostUsageDailyReport.Entry
    {
        var row = CostUsageDailyReport.Entry(
            date: date,
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: total,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil,
            unpricedRequestCount: cost != nil && priced == total ? 0 : 1)
        row.pricedTokens = priced
        return row
    }

    @Test(arguments: [CostReportingPeriod.monthToDate, .rolling(days: 7)], [0, 300_000])
    func `a selected period keeps its priced subtotal beside an unpriced day`(
        _ period: CostReportingPeriod,
        unpriced: Int) throws
    {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-31T12:00:00Z"))
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let rows = [
            self.entry(10, of: 10, cost: 5, date: "2026-07-31"),
            self.entry(25000, of: 25000, cost: 0.05, date: "2026-08-05"),
            self.entry(125_000, of: 125_000),
            self.entry(0, of: unpriced, cost: nil, date: "2026-08-31"),
        ]
        let source = CostUsageFetcher.tokenSnapshot(
            from: .init(data: rows, summary: CostUsageDailyReport.summary(for: rows)),
            now: now,
            historyDays: 60,
            calendar: calendar,
            costProvenance: .listPriceEstimate)
        let selected = source.selecting(period, now: now, calendar: calendar)
        let monthly = period == .monthToDate
        #expect(selected.last30DaysCostUSD == (monthly ? 0.30 : 0.25))
        #expect(selected.last30DaysTokens == (monthly ? 150_000 : 125_000) + unpriced)
        #expect(selected.sessionCostUSD == nil)
        let coverage = monthly ? "Estimate covers 150K of 450K tokens" : "Estimate covers 125K of 425K tokens"
        let note = unpriced == 0 ? "Partial estimate · Unpriced 1" : coverage
        #expect(UsageFormatter.unpricedUsageNote(selected.daily) == note)
        #expect(source.selecting(.rolling(days: 1), now: now, calendar: calendar).last30DaysCostUSD == nil)
    }

    @Test
    func `a date with no amount cannot establish an estimate without pricing evidence`() {
        let priced = self.entry(100, of: 100)
        let unpriced = self.entry(0, of: 50, cost: nil, date: "2026-08-31")
        let report = CostUsageDailyReport(data: [priced, unpriced], summary: nil)
        let now = Date(timeIntervalSince1970: 1_788_177_600)
        #expect(CostUsageFetcher.tokenSnapshot(from: report, now: now).last30DaysCostUSD == nil)
        let legacy = self.entry(nil, of: 50, cost: nil, date: "2026-08-31")
        let snapshot = CostUsageFetcher.tokenSnapshot(
            from: .init(data: [priced, legacy], summary: nil),
            now: now,
            costProvenance: .listPriceEstimate)
        #expect(snapshot.last30DaysCostUSD == nil)
    }

    @MainActor
    @Test
    func `another priced turn updates the coverage while the menu stays open`() throws {
        let now = Date(timeIntervalSince1970: 1_788_177_600)
        let metadata = try #require(ProviderDefaults.metadata[.grok])
        func card(_ priced: Int, cost: Double) -> UsageMenuCardView.Model {
            let row = self.entry(priced, of: priced + 4_875_000, cost: cost, date: "2026-08-31")
            return ProviderMenuCardTestFixture.make(
                provider: .grok,
                metadata: metadata,
                snapshot: UsageSnapshot(primary: nil, secondary: nil, updatedAt: now),
                tokenSnapshot: CostUsageFetcher.tokenSnapshot(
                    from: .init(data: [row], summary: nil), now: now, costProvenance: .listPriceEstimate),
                tokenCostUsageEnabled: true,
                costSummaryInlineEnabled: true,
                tokenCostMenuSectionEnabled: true,
                now: now)
        }
        let initial = card(125_000, cost: 0.25)
        let updated = card(250_000, cost: 0.50)
        let monitor = MenuCardRefreshMonitor(resolveModel: { _ in updated }, isProviderRefreshActive: { _ in false })
        let displayed = monitor.model(for: .grok, fallback: initial)
        #expect(initial.inlineUsageDashboard?.detailLines.first == "Estimate covers 125K of 5M tokens")
        #expect(displayed.inlineUsageDashboard?.detailLines.first == "Estimate covers 250K of 5.1M tokens")
    }

    @MainActor
    @Test
    func `the chart refreshes when only the displayed pricing coverage changes`() {
        func fingerprint(_ priced: Int) -> CostHistoryChartMenuView.RenderFingerprint {
            let row = self.entry(priced, of: 5_000_000)
            let snapshot = CostUsageFetcher.tokenSnapshot(
                from: .init(data: [row], summary: nil),
                now: Date(timeIntervalSince1970: 1_788_177_600),
                costProvenance: .listPriceEstimate)
            return CostHistoryChartMenuView.renderFingerprint(from: snapshot, provider: .grok)
        }
        let original = fingerprint(125_000)
        #expect(original == fingerprint(125_001))
        #expect(original != fingerprint(250_000))
    }

    @Test
    func `legacy rows keep their wire shape and cannot supply a token split`() throws {
        let data = Data(#"{"date":"2026-08-30","totalTokens":100,"costUSD":0.25,"unpricedRequestCount":1}"#.utf8)
        let row = try JSONDecoder().decode(CostUsageDailyReport.Entry.self, from: data)
        #expect(row == self.entry(nil, of: 100))
        #expect(row == self.entry(50, of: 100))
        #expect(row != self.entry(50, of: 100, cost: 0.50))
        let encoded = try JSONEncoder().encode(row)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(object.keys) == ["date", "totalTokens", "costUSD", "unpricedRequestCount"])
        #expect(CostUsageDailyReport.partialTokenCoverage(for: [row]) == nil)
        object["pricedTokens"] = "?"
        let invalid = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(CostUsageDailyReport.Entry.self, from: invalid)
        #expect(decoded == row)
        #expect(decoded.pricedTokens == nil)
    }

    @Test
    func `token pricing coverage survives merging and coding`() throws {
        let rows = [self.entry(125_000, of: 125_000), self.entry(0, of: 300_000, cost: nil)]
        let merged = CostUsageDailyReport.merged([.init(data: rows, summary: nil)])
        let decoded = try JSONDecoder().decode(
            [CostUsageDailyReport.Entry].self, from: JSONEncoder().encode(merged.data))
        #expect(decoded == merged.data)
        for entries in [rows, decoded] {
            let coverage = try #require(CostUsageDailyReport.partialTokenCoverage(for: entries))
            #expect(coverage.priced == 125_000)
            #expect(coverage.total == 425_000)
        }
    }

    @Test
    func `missing or invalid pricing evidence cannot borrow tokens or cost from other rows`() {
        let rows = [self.entry(50, of: 100)]
        for invalid in [
            self.entry(nil, of: 100), self.entry(101, of: 100),
            self.entry(0, of: 100), self.entry(50, of: 100, cost: nil),
        ] {
            let mixed = rows + [invalid]
            #expect(CostUsageDailyReport.partialTokenCoverage(for: mixed) == nil)
            let merged = CostUsageDailyReport.merged([.init(data: mixed, summary: nil)])
            #expect(CostUsageDailyReport.partialTokenCoverage(for: merged.data) == nil)
        }
        let overflowing = rows + [self.entry(0, of: Int.max, cost: nil)]
        #expect(CostUsageDailyReport.partialTokenCoverage(for: overflowing) == nil)
    }

    @Test
    func `a zero dollar estimate is distinct from missing cost data`() {
        let unpriced = self.entry(0, of: 50000, cost: nil)
        let emptyTurn = self.entry(0, of: 0, cost: 0)
        let freeTurn = self.entry(100, of: 100, cost: 0)
        #expect(CostUsageDailyReport.partialTokenCoverage(for: [unpriced]) == nil)
        #expect(CostUsageDailyReport.partialTokenCoverage(for: [unpriced, emptyTurn])?.priced == 0)
        #expect(CostUsageDailyReport.partialTokenCoverage(for: [unpriced, freeTurn])?.priced == 100)
    }

    @Test
    func `partial estimates show small exclusions even across a rounding boundary`() {
        #expect(UsageFormatter.unpricedUsageNote([self.entry(nil, of: 100)]) == "Partial estimate · Unpriced 1")
        #expect(UsageFormatter.unpricedUsageNote([self.entry(100, of: 100)]) == nil)
        #expect(UsageFormatter.unpricedUsageNote([self.entry(125_000, of: 125_100)])
            == "Tokens excluded from estimate · 100")
        #expect(UsageFormatter.unpricedUsageNote([self.entry(10_499_999, of: 10_500_001)])
            == "Tokens excluded from estimate · 2")
    }

    enum OverflowKind: CaseIterable {
        case sameCategory
        case combinedCategories
        case inferredRequests
    }

    @Test(arguments: [false, true], OverflowKind.allCases)
    func `separate day coverage overflow keeps snapshot and dashboard usable`(
        dashboard: Bool,
        kind: OverflowKind) throws
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-30T12:00:00Z"))
        let entries = [Int.max, 1, 1].enumerated().map { index, count in
            CostUsageDailyReport.Entry(
                date: "2026-08-\(28 + index)",
                inputTokens: 8,
                outputTokens: 2,
                totalTokens: 10,
                requestCount: kind == .inferredRequests ? count : nil,
                costUSD: 1,
                modelsUsed: nil,
                modelBreakdowns: nil,
                unmeteredRequestCount: kind == .combinedCategories && index == 1 ? 1 : nil,
                pricedRequestCount: kind == .inferredRequests ? nil :
                    (kind == .combinedCategories && index == 1 ? 0 : count))
        }
        let merged = CostUsageDailyReport.merged([.init(data: entries, summary: nil)])
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 1,
            last30DaysTokens: 30,
            last30DaysCostUSD: 3,
            daily: merged.data,
            updatedAt: now)
        let coverage: CostUsageCoverageCounts
        if dashboard {
            let model = SpendDashboardModel.build(
                inputs: [.init(provider: .codex, displayName: "Codex", snapshot: snapshot)],
                requestedDays: 30,
                now: now,
                calendar: calendar)
            let group = try #require(model.groups.first)
            #expect(group.totalCost == 3)
            #expect(group.totalTokens == 30)
            coverage = group.coverage
        } else {
            let summary = snapshot.summary(forLastDays: 30, calendar: calendar)
            #expect(summary.totalCostUSD == 3)
            #expect(summary.totalTokens == 30)
            #expect(summary.totalRequests == nil)
            coverage = summary.coverage
        }
        #expect(coverage == CostUsageCoverageCounts(priced: 3))
        #expect(coverage.total == 3)
    }

    @Test(arguments: [false, true])
    func `account and currency grouping retain coverage fallbacks for overview`(_ separateCurrencies: Bool) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-30T12:00:00Z"))
        let inputs = [Int.max, 1, 1].enumerated().map { index, count in
            SpendDashboardModel.ProviderInput(
                id: "synthetic-source-\(index)",
                provider: .codex,
                displayName: "Synthetic source \(index)",
                snapshot: CostUsageTokenSnapshot(
                    sessionTokens: 10,
                    sessionCostUSD: 1,
                    last30DaysTokens: 10,
                    last30DaysCostUSD: 1,
                    currencyCode: separateCurrencies && index > 0 ? "EUR" : "USD",
                    daily: [.init(
                        date: "2026-08-30",
                        inputTokens: 8,
                        outputTokens: 2,
                        totalTokens: 10,
                        requestCount: count,
                        costUSD: 1,
                        modelsUsed: nil,
                        modelBreakdowns: nil,
                        pricedRequestCount: count)],
                    updatedAt: now))
        }
        let model = SpendDashboardModel.build(inputs: inputs, requestedDays: 30, now: now, calendar: calendar)
        #expect(model.groups.count == (separateCurrencies ? 2 : 1))
        #expect(model.groups.flatMap(\.providers).count == 3)
        #expect(model.groups.compactMap(\.totalTokens).reduce(0, +) == 30)
        if separateCurrencies {
            #expect(model.groups.first { $0.currencyCode == "USD" }?.totalCost == 1)
            #expect(model.groups.first { $0.currencyCode == "EUR" }?.totalCost == 2)
        } else {
            #expect(model.groups.first?.totalCost == 3)
        }
        let overview = OverviewSpendSummary(model: model, providerCount: 3)
        #expect(overview.pricingCoverageText == spendDashboardCoverageChipText(.init(priced: 3)))
    }

    @Test
    func `invalid categories retain valid request inference in direct window consumers`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-08-30T12:00:00Z"))
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 1,
            last30DaysTokens: 10,
            last30DaysCostUSD: 1,
            daily: [.init(
                date: "2026-08-30",
                inputTokens: 8,
                outputTokens: 2,
                totalTokens: 10,
                requestCount: 7,
                costUSD: 1,
                modelsUsed: nil,
                modelBreakdowns: nil,
                unpricedRequestCount: Int.max,
                unmeteredRequestCount: 1)],
            updatedAt: now)
        let summary = snapshot.summary(forLastDays: 30, calendar: calendar)
        #expect(summary.coverage == CostUsageCoverageCounts(priced: 7))
        #expect(CostUsageDailyReport.unpricedRequestCount(in: snapshot.daily + snapshot.daily) == Int.max)
        #expect(summary.totalRequests == 7)
        #expect(summary.totalCostUSD == 1)
        let model = SpendDashboardModel.build(
            inputs: [.init(provider: .codex, displayName: "Codex", snapshot: snapshot)],
            requestedDays: 30,
            now: now,
            calendar: calendar)
        let group = try #require(model.groups.first)
        #expect(group.coverage == summary.coverage)
        #expect(group.totalCost == 1)
    }

    @Test
    func `representable boundary retains original coverage classifications`() {
        var accumulator = CostUsageCoverageAccumulator()
        for counts in [
            CostUsageCoverageCounts(priced: Int.max - 3),
            CostUsageCoverageCounts(unpriced: 1, unmetered: 1, estimated: 1),
        ] {
            accumulator.add(.init(
                date: "2026-08-30",
                inputTokens: nil,
                outputTokens: nil,
                totalTokens: nil,
                costUSD: 1,
                modelsUsed: nil,
                modelBreakdowns: nil,
                unpricedRequestCount: counts.unpriced,
                unmeteredRequestCount: counts.unmetered,
                estimatedRequestCount: counts.estimated,
                pricedRequestCount: counts.priced))
        }
        #expect(accumulator.counts == CostUsageCoverageCounts(
            priced: Int.max - 3, unpriced: 1, unmetered: 1, estimated: 1))
        #expect(accumulator.counts.total == Int.max)
    }
}
