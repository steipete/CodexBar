import CodexBarCore
import Foundation
import SwiftUI
import Testing
@testable import CodexBar

struct OverviewTokenTrendTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private var now: Date {
        Date(timeIntervalSince1970: 1_735_734_600) // 2025-01-01 12:30 UTC
    }

    private func input(
        _ provider: UsageProvider,
        id: String? = nil,
        today: Int,
        older: Int = 0,
        hourly: [CostUsageHourlyEntry] = [],
        archiveIncomplete: Bool = false,
        olderGap: Bool = false,
        historyDays: Int = 30,
        date: String = "2025-01-01",
        updatedAt: Date? = nil,
        established: Bool = true) -> SpendDashboardModel.ProviderInput
    {
        func entry(_ date: String, _ count: Int) -> CostUsageDailyReport.Entry {
            .init(
                date: date,
                inputTokens: count,
                outputTokens: 0,
                totalTokens: count,
                costUSD: nil,
                modelsUsed: nil,
                modelBreakdowns: olderGap && date == "2024-12-25" ? [
                    .init(modelName: "fictional", costUSD: nil, totalTokens: count, incompleteRequestCount: 1),
                ] : nil)
        }
        var daily = [entry(date, today)]
        if older > 0 { daily.append(entry("2024-12-25", older)) }
        return .init(
            id: id,
            provider: provider,
            displayName: "Private account",
            snapshot: .init(
                sessionTokens: nil,
                sessionCostUSD: nil,
                last30DaysTokens: today + older,
                last30DaysCostUSD: nil,
                currencyCode: provider == .claude ? "EUR" : "USD",
                historyDays: historyDays,
                historyCoverageIsEstablished: established,
                historyScanIsPartial: archiveIncomplete,
                daily: daily,
                hourly: hourly,
                updatedAt: updatedAt ?? self.now))
    }

    @Test
    func `unsupported and billing-only providers do not reduce token coverage`() throws {
        let active = self.input(.codex, today: 35)
        let unsupported: Set<ProviderInstanceID> = [.gemini, .copilot, .xai, .bedrock]
        let fallback = SpendDashboardModel.build(
            inputs: [active],
            requestedDays: 7,
            now: self.now,
            calendar: self.calendar,
            overviewMissingProviders: unsupported)
        let publication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: nil,
            loadedAt: self.now,
            isRefreshing: false,
            inputs: [active, self.input(.xai, today: 0), self.input(.bedrock, today: 0)],
            sources: [.init(id: active.id, provider: .codex, displayName: "A", role: .subscription, state: .available)])
        let published = publication.model(
            requestedDays: 7,
            now: self.now,
            calendar: self.calendar,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.codex, .gemini, .copilot, .xai, .bedrock])
        #expect(published.availableSources.count == 3)
        for model in [fallback, published] {
            let trend = try #require(model.overviewTrend)
            #expect(trend.providers == [.codex])
            #expect(trend.week.total.value == 35)
            #expect(!trend.week.total.partial)
        }
    }

    @Test
    func `a partial scan ending yesterday leaves today unknown without inventing a gap`() throws {
        let hour = try #require(self.calendar.dateInterval(of: .hour, for: self.now)?.start)
        let input = self.input(
            .codex,
            today: 12,
            hourly: [.init(hour: hour.addingTimeInterval(-15 * 3600), totalTokens: 12, costUSD: nil)],
            archiveIncomplete: true,
            historyDays: 7,
            date: "2024-12-31",
            established: false)
        let trend = try #require(OverviewTokenTrend(inputs: [input], now: self.now, calendar: self.calendar))
        for series in [trend.hours, trend.week] {
            #expect(series.total.value == 12)
            #expect(series.total.archiveIncomplete)
            #expect(!series.total.hasGap)
            #expect(series.buckets.last?.total.value == nil)
        }
        #expect(trend.month.total.hasGap)
        let withIdle = try #require(OverviewTokenTrend(
            inputs: [input, self.input(.claude, today: 0)], now: self.now, calendar: self.calendar))
        #expect(withIdle.week.buckets.last?.total.value == nil)
        #expect(!withIdle.week.total.hasGap)
    }

    @Test
    func `idle plus missing is unknown for both buckets and totals`() throws {
        let trend = try #require(OverviewTokenTrend(
            inputs: [self.input(.codex, today: 0)],
            missingProviders: [.claude],
            now: self.now,
            calendar: self.calendar))
        #expect(trend.hours.buckets.last?.total.value == nil)
        #expect(trend.week.buckets.last?.total.value == nil)
        #expect(trend.week.total.value == nil)
        #expect(trend.week.total.hasGap)
    }

    @Test
    func `a refresh drops expired pins and preserves dates still in the window`() throws {
        let input = self.input(.codex, today: 12)
        let trend = try #require(OverviewTokenTrend(inputs: [input], now: self.now, calendar: self.calendar))
        let first = try #require(trend.hours.buckets.first?.date)
        let next = first.addingTimeInterval(3600)
        var selection = OverviewTrendSelection(period: .hours, hovered: next, pinned: first)
        let refreshed = try #require(OverviewTokenTrend(
            inputs: [input], now: self.now.addingTimeInterval(3600), calendar: self.calendar))
        selection.reconcile(with: refreshed.hours)
        #expect(selection.pinned == nil)
        #expect(selection.selectedDate == next)
        selection.hovered = first
        selection.toggle(next)
        selection.reconcile(with: refreshed.hours)
        #expect(selection.hovered == nil)
        #expect(selection.selectedDate == next)
    }

    @Test
    func `UTC billing days map to the local day containing their start`() throws {
        var calendar = self.calendar
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let trend = try #require(OverviewTokenTrend(
            inputs: [self.input(.mistral, today: 42)], now: self.now, calendar: calendar))
        #expect(trend.week.buckets[5].total.value == 42)
        #expect(trend.week.buckets[6].total.value == nil)
        #expect(trend.week.total.hasGap)
    }

    @Test(arguments: ["America/New_York", "Asia/Kolkata"])
    func `hourly buckets retain elapsed hours through fall back and half hour offsets`(_ zone: String) throws {
        var calendar = self.calendar
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let now = Date(timeIntervalSince1970: 1_762_070_400) // 2025-11-02 08:00 UTC
        let hour = try #require(calendar.dateInterval(of: .hour, for: now)?.start)
        let input = self.input(
            .codex,
            today: 30,
            hourly: [
                .init(hour: hour.addingTimeInterval(-7200), totalTokens: 10, costUSD: nil),
                .init(hour: hour.addingTimeInterval(-10800), totalTokens: 20, costUSD: nil),
            ],
            date: "2025-11-02",
            updatedAt: now)
        let trend = try #require(OverviewTokenTrend(inputs: [input], now: now, calendar: calendar))
        #expect(Set(trend.hours.buckets.map(\.date)).count == 24)
        #expect(trend.hours.total.value == 30)
        #expect(trend.hours.buckets[20].total.value == 20)
        #expect(trend.hours.buckets[21].total.value == 10)
    }

    @Test(arguments: [
        ("2025-04-05T18:15:00Z", "2025-04-06", "2025-04-05T14:10:00Z", "2025-04-05T15:05:00Z", "2025-04-05T16:40:00Z"),
        ("2025-10-04T18:15:00Z", "2025-10-05", "2025-10-04T14:40:00Z", "2025-10-04T15:35:00Z", "2025-10-04T17:10:00Z"),
    ])
    func `hourly buckets retain recorded usage across 30 minute clock changes`(
        nowISO: String,
        dayKey: String,
        beforeISO: String,
        transitionISO: String,
        afterISO: String) throws
    {
        var calendar = self.calendar
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Lord_Howe"))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: nowISO))
        func hourStart(_ raw: String) throws -> Date {
            let timestamp = try #require(iso.date(from: raw))
            return try #require(calendar.dateInterval(of: .hour, for: timestamp)?.start)
        }
        let before = try hourStart(beforeISO)
        let during = try hourStart(transitionISO)
        let after = try hourStart(afterISO)
        let input = self.input(
            .codex,
            today: 45,
            hourly: [
                .init(hour: before, totalTokens: 20, costUSD: nil),
                .init(hour: during, totalTokens: 15, costUSD: nil),
                .init(hour: after, totalTokens: 10, costUSD: nil),
            ],
            date: dayKey,
            updatedAt: now)
        let trend = try #require(OverviewTokenTrend(inputs: [input], now: now, calendar: calendar))
        #expect(Set(trend.hours.buckets.map(\.date)).count == 24)
        #expect(trend.hours.total.value == 45)
        #expect(!trend.hours.total.hasGap)
        #expect(trend.hours.buckets.first { $0.date == before }?.total.value == 20)
        #expect(trend.hours.buckets.first { $0.date == during }?.total.value == 15)
        #expect(trend.hours.buckets.first { $0.date == after }?.total.value == 10)
    }

    @Test
    func `zero token UTC billing days prove idle hours when fully covered and leave uncovered hours unknown`() throws {
        var la = self.calendar
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let hour = try #require(la.dateInterval(of: .hour, for: self.now)?.start)
        let codex = self.input(
            .codex,
            today: 30,
            hourly: [.init(hour: hour, totalTokens: 30, costUSD: nil)],
            date: "2025-01-01",
            updatedAt: self.now)
        let idleMistral = self.input(.mistral, today: 0, date: "2025-01-01", updatedAt: self.now)
        let covered = try #require(OverviewTokenTrend(inputs: [codex, idleMistral], now: self.now, calendar: la))
        #expect(covered.hours.total.value == 30)
        #expect(!covered.hours.total.hasGap)
        #expect(covered.hours.buckets.last?.counts.map(\.value) == [30, 0])

        let staleMistral = self.input(
            .mistral,
            today: 0,
            date: "2024-12-31",
            updatedAt: self.now.addingTimeInterval(-12 * 3600 - 40 * 60)) // 2024-12-31 23:50 UTC
        let partial = try #require(OverviewTokenTrend(inputs: [codex, staleMistral], now: self.now, calendar: la))
        #expect(partial.hours.total.value == 30)
        #expect(partial.hours.total.hasGap)
        #expect(partial.hours.buckets.last?.counts.map(\.value) == [30, nil])
        #expect(partial.hours.buckets.first?.counts.map(\.value) == [0, 0])

        var kolkata = self.calendar
        kolkata.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let straddleNow = Date(timeIntervalSince1970: 1_735_691_400) // 2025-01-01 00:30 UTC (06:00 IST)
        let kolkataTrend = try #require(OverviewTokenTrend(
            inputs: [staleMistral],
            now: straddleNow,
            calendar: kolkata))
        // 04:00-05:00 IST (22:30-23:30 UTC) is wholly inside covered 2024-12-31 UTC;
        // 05:00-06:00 IST (23:30-00:30 UTC) straddles into uncovered 2025-01-01 UTC.
        #expect(kolkataTrend.hours.buckets[21].total.value == 0)
        #expect(kolkataTrend.hours.buckets[22].total.value == nil)
        #expect(kolkataTrend.hours.total.hasGap)
    }

    @Test
    func `settled Mistral billing days prove idle hours while cached mid-day snapshots stay bounded`() throws {
        let iso = ISO8601DateFormatter()
        let startDate = try #require(iso.date(from: "2024-12-20T00:00:00Z"))
        let jan02 = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        let settledNow = try #require(iso.date(from: "2025-01-03T02:05:00Z"))
        let settledMistral = MistralUsageSnapshot(
            totalCost: 0,
            currency: "USD",
            currencySymbol: "$",
            totalInputTokens: 0,
            totalOutputTokens: 0,
            totalCachedTokens: 0,
            modelCount: 0,
            daily: [],
            startDate: startDate,
            endDate: jan02,
            updatedAt: settledNow).toCostUsageTokenSnapshot()
        #expect(settledMistral.updatedAt == jan02)
        #expect(settledMistral.observedAt == settledNow)

        let settledTrend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .mistral, displayName: "Mistral", snapshot: settledMistral)],
            now: settledNow,
            calendar: self.calendar))
        let jan01 = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02Hour11 = try #require(iso.date(from: "2025-01-02T11:00:00Z"))
        let jan02Noon = try #require(iso.date(from: "2025-01-02T12:00:00Z"))
        let jan02Hour22 = try #require(iso.date(from: "2025-01-02T22:00:00Z"))
        let jan02Last = try #require(iso.date(from: "2025-01-02T23:00:00Z"))
        let jan03First = try #require(iso.date(from: "2025-01-03T00:00:00Z"))
        let jan03Now = try #require(iso.date(from: "2025-01-03T02:00:00Z"))
        #expect(settledTrend.hours.buckets.first { $0.date == jan02Noon }?.total.value == 0)
        #expect(settledTrend.hours.buckets.first { $0.date == jan02Last }?.total.value == 0)
        #expect(settledTrend.hours.buckets.first { $0.date == jan03First }?.total.value == nil)
        #expect(settledTrend.hours.buckets.first { $0.date == jan03Now }?.total.value == nil)
        #expect(settledTrend.hours.total.hasGap)
        #expect(settledTrend.week.buckets.first { $0.date == jan02 }?.total.value == 0)
        #expect(settledTrend.week.buckets.first { $0.date == jan02 }?.total.hasGap == false)
        #expect(settledTrend.month.buckets.first { $0.date == jan02 }?.total.value == 0)
        #expect(settledTrend.month.buckets.first { $0.date == jan02 }?.total.hasGap == false)

        let midDayFetch = try #require(iso.date(from: "2025-01-02T12:05:00Z"))
        let afterMidnightNow = try #require(iso.date(from: "2025-01-03T00:05:00Z"))
        let cachedMidDayMistral = MistralUsageSnapshot(
            totalCost: 0,
            currency: "USD",
            currencySymbol: "$",
            totalInputTokens: 0,
            totalOutputTokens: 0,
            totalCachedTokens: 0,
            modelCount: 0,
            daily: [],
            startDate: startDate,
            endDate: jan02,
            updatedAt: midDayFetch).toCostUsageTokenSnapshot()
        #expect(cachedMidDayMistral.updatedAt == jan02)
        #expect(cachedMidDayMistral.observedAt == midDayFetch)

        let cachedTrend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .mistral, displayName: "Mistral", snapshot: cachedMidDayMistral)],
            now: afterMidnightNow,
            calendar: self.calendar))
        #expect(cachedTrend.hours.buckets.first { $0.date == jan02Hour11 }?.total.value == 0)
        #expect(cachedTrend.hours.buckets.first { $0.date == jan02Noon }?.total.value == nil)
        #expect(cachedTrend.hours.buckets.first { $0.date == jan02Hour22 }?.total.value == nil)
        #expect(cachedTrend.hours.buckets.first { $0.date == jan03First }?.total.value == nil)
        #expect(cachedTrend.hours.total.hasGap)
        for series in [cachedTrend.week, cachedTrend.month] {
            let jan01Bucket = try #require(series.buckets.first { $0.date == jan01 })
            let jan02Bucket = try #require(series.buckets.first { $0.date == jan02 })
            #expect(jan01Bucket.total.value == 0)
            #expect(!jan01Bucket.total.hasGap)
            #expect(jan02Bucket.total.value == nil)
            #expect(jan02Bucket.total.hasGap)
            #expect(series.total.value == nil)
            #expect(series.total.hasGap)
        }

        // A positive subtotal on an elapsed day with unobserved hours stays visible as a partial bound.
        let cachedPositiveMistral = MistralUsageSnapshot(
            totalCost: 0.42,
            currency: "USD",
            currencySymbol: "$",
            totalInputTokens: 300,
            totalOutputTokens: 120,
            totalCachedTokens: 0,
            modelCount: 1,
            daily: [
                .init(day: "2025-01-02", cost: 0.42, inputTokens: 300, cachedTokens: 0, outputTokens: 120, models: []),
            ],
            startDate: startDate,
            endDate: jan02,
            updatedAt: midDayFetch).toCostUsageTokenSnapshot()
        let positiveTrend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .mistral, displayName: "Mistral", snapshot: cachedPositiveMistral)],
            now: afterMidnightNow,
            calendar: self.calendar))
        for series in [positiveTrend.week, positiveTrend.month] {
            let jan02Bucket = try #require(series.buckets.first { $0.date == jan02 })
            #expect(jan02Bucket.total.value == 420)
            #expect(jan02Bucket.total.hasMissingGap)
            #expect(jan02Bucket.total.partial)
            #expect(series.total.value == 420)
            #expect(series.total.hasGap)
        }
    }

    @Test
    func `DeepSeek monthly fallback uses its UTC bucket calendar for 24H idle hours`() throws {
        var la = self.calendar
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-02T09:05:00Z")) // 2025-01-02 01:05 PST
        let summary = DeepSeekUsageSummary(
            todayTokens: 10000,
            currentMonthTokens: 10000,
            todayCost: 1.0,
            currentMonthCost: 1.0,
            requestCount: 5,
            currentMonthRequestCount: 5,
            topModel: nil,
            categoryBreakdown: [],
            daily: [
                .init(date: "2025-01-01", totalTokens: 0, cost: 0, requestCount: 0),
                .init(date: "2025-01-02", totalTokens: 10000, cost: 1.0, requestCount: 5),
            ],
            currency: "USD",
            period: .currentMonth,
            updatedAt: now)
        let snapshot = summary.toCostUsageTokenSnapshot(calendar: la)
        #expect(snapshot.bucketCalendar?.timeZone.secondsFromGMT() == 0)

        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .deepseek, displayName: "DeepSeek", snapshot: snapshot)],
            now: now,
            calendar: la))
        let jan01Hour15PST = try #require(iso.date(from: "2025-01-01T23:00:00Z")) // 2025-01-01 15:00 PST (Jan 1 UTC)
        let jan01Hour16PST = try #require(iso.date(from: "2025-01-02T00:00:00Z")) // 2025-01-01 16:00 PST (Jan 2 UTC)
        let jan01Hour22PST = try #require(iso.date(from: "2025-01-02T06:00:00Z")) // 2025-01-01 22:00 PST (Jan 2 UTC)
        let jan02Hour01PST = try #require(iso.date(from: "2025-01-02T09:00:00Z")) // 2025-01-02 01:00 PST (Jan 2 UTC)
        #expect(trend.hours.buckets.first { $0.date == jan01Hour15PST }?.total.value == 0)
        #expect(trend.hours.buckets.first { $0.date == jan01Hour16PST }?.total.value == nil)
        #expect(trend.hours.buckets.first { $0.date == jan01Hour22PST }?.total.value == nil)
        #expect(trend.hours.buckets.first { $0.date == jan02Hour01PST }?.total.value == nil)
        #expect(trend.hours.total.hasGap)
        #expect(trend.week.total.value == 10000)
    }

    @Test
    func `OpenAI Admin snapshot uses its UTC billing calendar for 24H idle hours`() throws {
        var la = self.calendar
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let iso = ISO8601DateFormatter()
        let jan01Start = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02Start = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        let jan03Start = try #require(iso.date(from: "2025-01-03T00:00:00Z"))
        let now = try #require(iso.date(from: "2025-01-02T09:05:00Z")) // 2025-01-02 01:05 PST
        let apiUsage = OpenAIAPIUsageSnapshot(
            daily: [
                .init(
                    day: "2025-01-01",
                    startTime: jan01Start,
                    endTime: jan02Start,
                    costUSD: 0,
                    requests: 0,
                    inputTokens: 0,
                    cachedInputTokens: 0,
                    outputTokens: 0,
                    totalTokens: 0,
                    lineItems: [],
                    models: []),
                .init(
                    day: "2025-01-02",
                    startTime: jan02Start,
                    endTime: jan03Start,
                    costUSD: 1.5,
                    requests: 5,
                    inputTokens: 7000,
                    cachedInputTokens: 0,
                    outputTokens: 3000,
                    totalTokens: 10000,
                    lineItems: [],
                    models: []),
            ],
            updatedAt: now,
            historyDays: 30)
        let snapshot = apiUsage.toCostUsageTokenSnapshot()
        let input = SpendDashboardModel.ProviderInput(provider: .openai, displayName: "OpenAI", snapshot: snapshot)

        // Existing Today reporting in SpendDashboardModel stays aligned with the configured display calendar.
        let todayModel = SpendDashboardModel.build(
            inputs: [input],
            requestedDays: 1,
            reportingPeriod: .rolling(days: 1),
            now: now,
            calendar: la)
        let todayGroup = try #require(todayModel.groups.first)
        #expect(todayGroup.totalTokens == 10000)
        #expect(todayGroup.totalCost == 1.5)

        let trend = try #require(OverviewTokenTrend(
            inputs: [input],
            now: now,
            calendar: la))
        let jan01Hour15PST = try #require(iso.date(from: "2025-01-01T23:00:00Z")) // 2025-01-01 15:00 PST (Jan 1 UTC)
        let jan01Hour16PST = try #require(iso.date(from: "2025-01-02T00:00:00Z")) // 2025-01-01 16:00 PST (Jan 2 UTC)
        let jan01Hour22PST = try #require(iso.date(from: "2025-01-02T06:00:00Z")) // 2025-01-01 22:00 PST (Jan 2 UTC)
        let jan02Hour01PST = try #require(iso.date(from: "2025-01-02T09:00:00Z")) // 2025-01-02 01:00 PST (Jan 2 UTC)
        #expect(trend.hours.buckets.first { $0.date == jan01Hour15PST }?.total.value == 0)
        #expect(trend.hours.buckets.first { $0.date == jan01Hour16PST }?.total.value == nil)
        #expect(trend.hours.buckets.first { $0.date == jan01Hour22PST }?.total.value == nil)
        #expect(trend.hours.buckets.first { $0.date == jan02Hour01PST }?.total.value == nil)
        #expect(trend.hours.total.hasGap)
        #expect(trend.week.total.value == 10000)

        // When UTC midnight precedes local midnight (01:05 UTC Jan 2 = 17:05 PST Jan 1),
        // the 24H chart still validates UTC source coverage and preserves idle Jan 1 UTC hours.
        let beforeLocalMidnight = try #require(iso.date(from: "2025-01-02T01:05:00Z")) // 2025-01-01 17:05 PST
        let earlyUsage = OpenAIAPIUsageSnapshot(
            daily: apiUsage.daily,
            updatedAt: beforeLocalMidnight,
            historyDays: 30)
        let earlyTrend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .openai, displayName: "OpenAI", snapshot: earlyUsage.toCostUsageTokenSnapshot())],
            now: beforeLocalMidnight,
            calendar: la))
        let jan01Hour17PST = try #require(iso.date(from: "2025-01-02T01:00:00Z")) // 2025-01-01 17:00 PST (Jan 2 UTC)
        #expect(earlyTrend.hours.buckets.first { $0.date == jan01Hour15PST }?.total.value == 0)
        #expect(earlyTrend.hours.buckets.first { $0.date == jan01Hour16PST }?.total.value == nil)
        #expect(earlyTrend.hours.buckets.first { $0.date == jan01Hour17PST }?.total.value == nil)
        #expect(earlyTrend.hours.total.hasGap)
        #expect(earlyTrend.week.total.value == 10000)
        #expect(!earlyTrend.week.total.hasGap)
        #expect(earlyTrend.month.total.value == 10000)
        #expect(!earlyTrend.month.total.hasGap)
    }

    @Test
    func `colliding UTC billing days across Azores DST fall-back preserve idle source-day hours`() throws {
        var azores = self.calendar
        azores.timeZone = try #require(TimeZone(identifier: "Atlantic/Azores"))
        let iso = ISO8601DateFormatter()
        let startDate = try #require(iso.date(from: "2025-10-01T00:00:00Z"))
        let oct27 = try #require(iso.date(from: "2025-10-27T00:00:00Z"))
        let now = try #require(iso.date(from: "2025-10-27T02:10:00Z")) // 2025-10-27 01:10 AZOT
        let mistral = MistralUsageSnapshot(
            totalCost: 1.0,
            currency: "USD",
            currencySymbol: "$",
            totalInputTokens: 7000,
            totalOutputTokens: 3000,
            totalCachedTokens: 0,
            modelCount: 1,
            daily: [
                .init(day: "2025-10-26", cost: 0, inputTokens: 0, cachedTokens: 0, outputTokens: 0, models: []),
                .init(
                    day: "2025-10-27",
                    cost: 1.0,
                    inputTokens: 7000,
                    cachedTokens: 0,
                    outputTokens: 3000,
                    models: []),
            ],
            startDate: startDate,
            endDate: oct27,
            updatedAt: now).toCostUsageTokenSnapshot()

        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .mistral, displayName: "Mistral", snapshot: mistral)],
            now: now,
            calendar: azores))
        let oct26NoonLocal = try #require(iso.date(from: "2025-10-26T13:00:00Z")) // 12:00 AZOT (Oct 26 UTC)
        let oct26Hour22Local = try #require(iso.date(from: "2025-10-26T23:00:00Z")) // 22:00 AZOT (Oct 26 UTC)
        let oct26Hour23Local = try #require(iso.date(from: "2025-10-27T00:00:00Z")) // 23:00 AZOT (Oct 27 UTC)
        let oct27Hour01Local = try #require(iso.date(from: "2025-10-27T02:00:00Z")) // 01:00 AZOT (Oct 27 UTC)
        #expect(trend.hours.buckets.first { $0.date == oct26NoonLocal }?.total.value == 0)
        #expect(trend.hours.buckets.first { $0.date == oct26Hour22Local }?.total.value == 0)
        #expect(trend.hours.buckets.first { $0.date == oct26Hour23Local }?.total.value == nil)
        #expect(trend.hours.buckets.first { $0.date == oct27Hour01Local }?.total.value == nil)
        #expect(trend.hours.total.hasGap)
        #expect(trend.week.total.value == 10000)
    }

    @Test
    func `unobserved hours after a snapshot remain unknown instead of idle`() throws {
        let iso = ISO8601DateFormatter()
        let observedAt = try #require(iso.date(from: "2025-01-01T09:05:00Z"))
        let now = try #require(iso.date(from: "2025-01-01T12:05:00Z"))
        let hour08 = try #require(iso.date(from: "2025-01-01T08:00:00Z"))
        let hour09 = try #require(iso.date(from: "2025-01-01T09:00:00Z"))
        let hour10 = try #require(iso.date(from: "2025-01-01T10:00:00Z"))
        let hour11 = try #require(iso.date(from: "2025-01-01T11:00:00Z"))
        let hour12 = try #require(iso.date(from: "2025-01-01T12:00:00Z"))

        let idleInput = self.input(.codex, today: 0, date: "2025-01-01", updatedAt: observedAt)
        let idleTrend = try #require(OverviewTokenTrend(inputs: [idleInput], now: now, calendar: self.calendar))
        #expect(idleTrend.hours.buckets.first { $0.date == hour08 }?.total.value == 0)
        #expect(idleTrend.hours.buckets.first { $0.date == hour09 }?.total.value == nil)
        #expect(idleTrend.hours.buckets.first { $0.date == hour10 }?.total.value == nil)
        #expect(idleTrend.hours.buckets.first { $0.date == hour11 }?.total.value == nil)
        #expect(idleTrend.hours.buckets.first { $0.date == hour12 }?.total.value == nil)
        #expect(idleTrend.hours.total.value == nil)
        #expect(idleTrend.hours.total.hasGap)

        let activeInput = self.input(
            .codex,
            today: 30,
            hourly: [
                .init(hour: hour08, totalTokens: 18, costUSD: nil),
                .init(hour: hour09, totalTokens: 12, costUSD: nil),
            ],
            date: "2025-01-01",
            updatedAt: observedAt)
        let activeTrend = try #require(OverviewTokenTrend(inputs: [activeInput], now: now, calendar: self.calendar))
        let bucket08 = try #require(activeTrend.hours.buckets.first { $0.date == hour08 })
        let bucket09 = try #require(activeTrend.hours.buckets.first { $0.date == hour09 })
        #expect(bucket08.total.value == 18)
        #expect(!bucket08.total.hasGap)
        #expect(bucket09.total.value == 12)
        #expect(bucket09.total.hasGap)
        #expect(activeTrend.hours.buckets.first { $0.date == hour10 }?.total.value == nil)
        #expect(activeTrend.hours.buckets.first { $0.date == hour11 }?.total.value == nil)
        #expect(activeTrend.hours.buckets.first { $0.date == hour12 }?.total.value == nil)
        #expect(activeTrend.hours.total.value == 30)
        #expect(activeTrend.hours.total.hasGap)

        let sameHourObserved = try #require(iso.date(from: "2025-01-01T12:02:00Z"))
        let freshInput = self.input(.codex, today: 0, date: "2025-01-01", updatedAt: sameHourObserved)
        let freshTrend = try #require(OverviewTokenTrend(inputs: [freshInput], now: now, calendar: self.calendar))
        #expect(freshTrend.hours.buckets.last?.total.value == 0)
        #expect(!freshTrend.hours.total.hasGap)
    }

    @Test
    func `an archive backlog preserves uncertainty but only a gap inside the range warns`() throws {
        let evalNow = self.now.addingTimeInterval(11 * 3600)
        let hour = try #require(self.calendar.dateInterval(of: .hour, for: self.now)?.start)
        let input = self.input(
            .codex,
            today: 30,
            older: 20,
            hourly: [.init(hour: hour, totalTokens: 30, costUSD: nil)],
            archiveIncomplete: true,
            olderGap: true,
            updatedAt: evalNow)
        let trend = try #require(OverviewTokenTrend(
            inputs: [input], now: evalNow, calendar: self.calendar))
        #expect(trend.month.total.hasGap)
        #expect(trend.month.total.value == 50)
        for series in [trend.week, trend.hours] {
            #expect(series.total.value == 30)
            #expect(series.total.partial)
            #expect(!series.total.hasGap)
            #expect(series.buckets.first?.total.value == nil)
        }
    }

    @Test
    func `a missing account marks only its provider and preserves recorded totals`() throws {
        let trend = try #require(OverviewTokenTrend(
            inputs: [self.input(.codex, today: 35), self.input(.claude, today: 10)],
            missingProviders: [.claude],
            now: self.now,
            calendar: self.calendar))
        #expect(trend.week.total.value == 45)
        #expect(trend.week.total.hasGap)
        #expect(trend.week.totals.map(\.hasGap) == [true, false])
    }

    @Test
    func `only visible unavailable subscriptions create gaps`() throws {
        func trend(_ state: SpendSourcePublication.State, hidden: Set<String> = []) throws -> OverviewTokenTrend {
            let publication = SpendDashboardPublication(
                revision: 1,
                generation: 1,
                configuration: nil,
                loadedAt: self.now,
                isRefreshing: false,
                inputs: [self.input(.codex, id: "a", today: 35)],
                sources: [
                    .init(id: "a", provider: .codex, displayName: "A", role: .subscription, state: .available),
                    .init(id: "b", provider: .claude, displayName: "B", role: .subscription, state: state),
                ])
            let model = publication.model(
                requestedDays: 7,
                now: self.now,
                calendar: self.calendar,
                preferredCurrencyCode: "USD",
                hiddenSourceIDs: hidden,
                includeOverviewTrend: true,
                providerScope: [.codex, .claude])
            return try #require(model.overviewTrend)
        }
        #expect(try trend(.unavailable).week.total.hasGap)
        #expect(try !trend(.confirmedEmpty).week.total.hasGap)
        #expect(try !trend(.unavailable, hidden: ["b"]).week.total.hasGap)
    }

    @Test
    func `trend combines accounts across currencies after source filtering and clips rolling ranges`() throws {
        let model = SpendDashboardModel.build(
            inputs: [
                self.input(.codex, id: "a", today: 10, older: 50),
                self.input(.codex, id: "b", today: 20),
                self.input(.codex, id: "hidden", today: 999),
                self.input(.claude, today: 40),
            ],
            requestedDays: 1,
            now: self.now,
            calendar: self.calendar,
            hiddenSourceIDs: ["hidden"],
            overviewMissingProviders: [])
        let trend = try #require(model.overviewTrend)
        #expect(model.requestedDays == 1)
        #expect(trend.providers == [.claude, .codex])
        #expect(trend.week.buckets.count == 7)
        #expect(trend.month.buckets.count == 30)
        #expect(trend.week.total.value == 70)
        #expect(!trend.week.total.partial)
        #expect(trend.week.totals.map(\.value) == [40, 30])
        #expect(trend.month.total.value == 120)
        #expect(trend.week.buckets.first?.total.value == 0)
        #expect(trend.hours.total.value == nil)
    }

    @Test
    func `hourly stacks use actual hours and keep missing providers separate from idle hours`() throws {
        let hour = try #require(self.calendar.dateInterval(of: .hour, for: self.now)?.start)
        let input = self.input(.codex, today: 30, hourly: [
            .init(hour: hour, totalTokens: 12, costUSD: nil),
            .init(hour: hour.addingTimeInterval(-3600), totalTokens: 18, costUSD: nil),
        ])
        let trend = try #require(OverviewTokenTrend(
            inputs: [input, self.input(.claude, today: 40)],
            now: self.now,
            calendar: self.calendar))
        #expect(trend.hours.buckets.count == 24)
        #expect(trend.hours.buckets.first?.date == hour.addingTimeInterval(-23 * 3600))
        #expect(trend.hours.buckets.last?.counts.map(\.value) == [nil, 12])
        #expect(trend.hours.buckets[21].counts.map(\.value) == [nil, 0])
        #expect(trend.hours.buckets.first?.counts.map(\.value) == [0, 0])
        #expect(trend.hours.totals.map(\.value) == [nil, 30])
        #expect(trend.hours.total.value == 30)
        #expect(trend.hours.total.partial)
        #expect(trend.week.total.value == 70)
    }

    @Test
    func `a second account with confirmed idle days needs no hourly feed`() throws {
        let hour = try #require(self.calendar.dateInterval(of: .hour, for: self.now)?.start)
        let active = self.input(
            .codex,
            id: "active",
            today: 12,
            hourly: [.init(hour: hour, totalTokens: 12, costUSD: nil)])
        let idle = self.input(.codex, id: "idle", today: 0, older: 50)
        let trend = try #require(OverviewTokenTrend(inputs: [active, idle], now: self.now, calendar: self.calendar))
        #expect(trend.hours.total.value == 12)
        #expect(!trend.hours.total.partial)
        #expect(trend.hours.buckets.first?.total.value == 0)
        #expect(trend.month.total.value == 62)
    }

    @Test
    func `short history leaves gaps and incomplete hourly totals remain lower bounds`() throws {
        let hour = try #require(self.calendar.dateInterval(of: .hour, for: self.now)?.start)
        let trend = try #require(OverviewTokenTrend(
            inputs: [self.input(
                .codex,
                today: 30,
                hourly: [
                    .init(hour: hour, totalTokens: 12, costUSD: nil, tokensAreComplete: false),
                ],
                historyDays: 1)],
            now: self.now,
            calendar: self.calendar))
        #expect(trend.hours.total.value == 12)
        #expect(trend.hours.total.partial)
        #expect(trend.hours.buckets[22].total.value == nil)
        #expect(trend.week.buckets.first?.total.value == nil)
        #expect(trend.week.total.partial)
        #expect(trend.week.total.value == 30)
    }

    @Test
    func `selection pins a bucket until toggled or the range changes`() {
        var selection = OverviewTrendSelection()
        #expect(selection.period == .week)
        selection.toggle(self.now)
        #expect(selection.pinned == self.now)
        selection.toggle(self.now)
        #expect(selection.pinned == nil)
        selection.toggle(self.now)
        let other = self.now.addingTimeInterval(-3600)
        selection.hovered = other
        #expect(selection.selectedDate == other)
        selection.hovered = nil
        #expect(selection.selectedDate == self.now)
        selection.hovered = other
        selection.select(.hours)
        #expect(selection.pinned == nil)
        #expect(selection.hovered == nil)
    }

    @MainActor
    @Test
    func `overview chart fits a narrow menu with sample data`() throws {
        let trend = try #require(OverviewTokenTrend(
            inputs: [self.input(.codex, today: 1_200_000), self.input(.claude, today: 800_000)],
            now: self.now,
            calendar: self.calendar))
        let view = OverviewTokenTrendView(trend: trend).frame(width: 300).padding().background(Color.white)
        let renderer = ImageRenderer(content: view)
        let image = try #require(renderer.nsImage)
        #expect(image.size.width <= 340)
        #expect(image.size.height > 150)
    }
}

extension OverviewTokenTrendTests {
    @Test
    func `older unknown billing rows outside the chart window do not blank recent counts`() throws {
        var la = self.calendar
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-02T09:05:00Z")) // 2025-01-02 01:05 PST
        let withoutAggregate = CostUsageTokenSnapshot(
            sessionTokens: 20,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 45,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2024-11-28",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
                .init(
                    date: "2025-01-02",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: 20,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .openai, displayName: "OpenAI", snapshot: withoutAggregate)],
            now: now,
            calendar: la))
        #expect(trend.week.total.value == 20)
        #expect(trend.month.total.value == 20)

        // An unknown bucket eight days ago stays unknown in 30D without erasing the recent 7D total.
        let unknownInside30D = CostUsageTokenSnapshot(
            sessionTokens: 20,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 45,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2024-12-25",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
                .init(
                    date: "2025-01-02",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: 20,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let eightDaysAgoTrend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .openai, displayName: "OpenAI", snapshot: unknownInside30D)],
            now: now,
            calendar: la))
        let dec24PST = try #require(la.date(from: DateComponents(year: 2024, month: 12, day: 24)))
        #expect(eightDaysAgoTrend.week.total.value == 20)
        #expect(eightDaysAgoTrend.month.total.value == 20)
        #expect(eightDaysAgoTrend.month.total.hasGap)
        #expect(eightDaysAgoTrend.month.buckets.first { $0.date == dec24PST }?.total.value == nil)

        let withMismatchedAggregate = CostUsageTokenSnapshot(
            sessionTokens: 20,
            sessionCostUSD: nil,
            last30DaysTokens: 100,
            last30DaysCostUSD: nil,
            historyDays: 45,
            historyCoverageIsEstablished: true,
            daily: withoutAggregate.daily,
            updatedAt: now)
        #expect(OverviewTokenTrend(
            inputs: [.init(provider: .openai, displayName: "OpenAI", snapshot: withMismatchedAggregate)],
            now: now,
            calendar: la) == nil)
    }

    @Test
    @MainActor
    func `idle provider plus missing provider keeps dash total and surfaces gap warning`() throws {
        let trend = try #require(OverviewTokenTrend(
            inputs: [self.input(.codex, today: 0)],
            missingProviders: [.claude],
            now: self.now,
            calendar: self.calendar))
        #expect(trend.week.total.value == nil)
        #expect(trend.week.total.hasGap)

        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let view = OverviewTokenTrendView(trend: trend)
            let subtitle = view.subtitle(for: .init(period: .week))
            let help = view.coverageHelp(for: .init(period: .week))
            #expect(subtitle == "Last 7 days · Partial data")
            #expect(help.contains("Claude · Unavailable"))
            #expect(!help.contains("Codex"))
            #expect(help.contains("Turn on cost tracking or refresh after using a supported provider."))
        }
    }

    @Test
    @MainActor
    func `daily-only provider 24H tooltip points to 7D and 30D instead of refresh`() throws {
        var la = self.calendar
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let iso = ISO8601DateFormatter()
        let jan01Start = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02Start = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        let jan03Start = try #require(iso.date(from: "2025-01-03T00:00:00Z"))
        let now = try #require(iso.date(from: "2025-01-02T09:05:00Z"))
        let jan01Hour22PST = try #require(iso.date(from: "2025-01-02T06:00:00Z"))
        let apiUsage = OpenAIAPIUsageSnapshot(
            daily: [
                .init(
                    day: "2025-01-01",
                    startTime: jan01Start,
                    endTime: jan02Start,
                    costUSD: 0,
                    requests: 0,
                    inputTokens: 0,
                    cachedInputTokens: 0,
                    outputTokens: 0,
                    totalTokens: 0,
                    lineItems: [],
                    models: []),
                .init(
                    day: "2025-01-02",
                    startTime: jan02Start,
                    endTime: jan03Start,
                    costUSD: 1.5,
                    requests: 5,
                    inputTokens: 7000,
                    cachedInputTokens: 0,
                    outputTokens: 3000,
                    totalTokens: 10000,
                    lineItems: [],
                    models: []),
            ],
            updatedAt: now,
            historyDays: 30)
        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .openai, displayName: "OpenAI", snapshot: apiUsage.toCostUsageTokenSnapshot())],
            now: now,
            calendar: la))
        let hoveredBucket = try #require(trend.hours.buckets.first { $0.date == jan01Hour22PST })
        #expect(hoveredBucket.total.value == nil)
        #expect(hoveredBucket.total.hasDailyOnlyGap)
        #expect(!hoveredBucket.total.hasMissingGap)

        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let view = OverviewTokenTrendView(trend: trend)
            let hoveredSelection = OverviewTrendSelection(period: .hours, hovered: jan01Hour22PST)
            let help = view.coverageHelp(for: hoveredSelection)
            let subtitle = view.subtitle(for: hoveredSelection)
            #expect(help.contains("OpenAI · Daily tokens (7D / 30D)"))
            #expect(!help.contains("Turn on cost tracking or refresh"))
            #expect(subtitle.contains("Daily tokens (7D / 30D)"))
        }
    }

    @Test
    func `OpenCodex enrichment includes recorded tokens for providers without a native scanner`() throws {
        let nativeCodex = self.input(.codex, id: "codex:first", today: 100)
        let kimiSnapshot = self.input(.kimi, id: "kimi", today: 200).snapshot
        let openCodexKimi = SpendDashboardModel.ProviderInput(
            id: "kimi",
            provider: .kimi,
            displayName: "Kimi",
            snapshot: kimiSnapshot,
            sourceKind: .openCodex)
        let publication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: nil,
            loadedAt: self.now,
            isRefreshing: false,
            inputs: [nativeCodex, openCodexKimi],
            sources: [
                SpendSourcePublication(
                    id: nativeCodex.id,
                    provider: .codex,
                    displayName: nativeCodex.displayName,
                    role: .subscription,
                    state: .available),
                SpendSourcePublication(
                    id: openCodexKimi.id,
                    provider: .kimi,
                    displayName: openCodexKimi.displayName,
                    role: .enrichment,
                    state: .available),
            ])
        let model = publication.model(
            requestedDays: 7,
            now: self.now,
            calendar: self.calendar,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.codex, .kimi])
        let trend = try #require(model.overviewTrend)
        #expect(trend.providers == [.codex, .kimi])
        #expect(trend.week.total.value == 300)
        #expect(trend.week.totals.map(\.value) == [100, 200])
        #expect(!trend.week.total.hasGap)

        // When Kimi has no published OpenCodex feed, its absence does not trigger a missing-native warning.
        let codexOnlyTrend = try #require(OverviewTokenTrend(
            inputs: [nativeCodex],
            missingProviders: [.kimi],
            now: self.now,
            calendar: self.calendar))
        #expect(codexOnlyTrend.providers == [.codex])
        #expect(codexOnlyTrend.week.total.value == 100)
        #expect(!codexOnlyTrend.week.total.hasGap)
    }

    @Test
    @MainActor
    func `one-day month-to-date feed uses its own window label instead of naming the Today setting`() throws {
        let iso = ISO8601DateFormatter()
        let jan01Now = try #require(iso.date(from: "2025-01-01T12:00:00Z"))
        let summary = DeepSeekUsageSummary(
            todayTokens: 500,
            currentMonthTokens: 500,
            todayCost: 0.5,
            currentMonthCost: 0.5,
            requestCount: 2,
            currentMonthRequestCount: 2,
            topModel: nil,
            categoryBreakdown: [],
            daily: [.init(date: "2025-01-01", totalTokens: 500, cost: 0.5, requestCount: 2)],
            currency: "USD",
            period: .currentMonth,
            updatedAt: jan01Now)
        let snapshot = summary.toCostUsageTokenSnapshot(calendar: self.calendar)
        #expect(snapshot.historyDays == 1)
        #expect(snapshot.historyLabel == "This month")

        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .deepseek, displayName: "DeepSeek", snapshot: snapshot)],
            now: jan01Now,
            calendar: self.calendar))
        #expect(trend.week.total.value == 500)
        #expect(trend.week.total.hasWindowLimitGap)
        #expect(!trend.week.total.hasMissingGap)

        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let view = OverviewTokenTrendView(trend: trend)
            let help = view.coverageHelp(for: .init(period: .week))
            #expect(help.contains("DeepSeek · This month"))
            #expect(!help.contains("History window: Today"))
            #expect(!help.contains("Unavailable"))
            #expect(!help.contains("Turn on cost tracking or refresh"))
        }
    }

    @Test
    @MainActor
    func `retained Codex history preserves OpenCodex overview component snapshots`() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-02T12:00:00Z"))

        let config = SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: ["codex"],
            codexAccountIdentities: ["codex:first"],
            sourceOwnershipFingerprints: ["codex:first:scope"],
            sourceRevisions: ["codex:rev1"],
            bucketTimeZoneIdentifier: "UTC",
            openCodexUsageLogsEnabled: true)
        var secondConfig = config
        secondConfig.sourceRevisions = ["codex:rev2"]

        let completeNative = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1.0,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1.0,
            currencyCode: "USD",
            historyDays: 30,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2025-01-02",
                    inputTokens: 80,
                    outputTokens: 20,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1.0,
                    modelsUsed: ["gpt-5"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let incompleteNative = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            currencyCode: "USD",
            historyDays: 30,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: [],
            updatedAt: now.addingTimeInterval(60))
        let openCodexEntry = OpenCodexUsageEntry(
            requestID: "oc-codex-1",
            timestamp: now.addingTimeInterval(-3600),
            provider: "openai",
            model: "openai/gpt-5",
            usageStatus: .reported,
            conversationID: "oc-conv-1",
            usage: OpenCodexTokenUsage(inputTokens: 15, outputTokens: 5, totalTokens: 20),
            totalTokens: 20)

        let firstRequest = SpendDashboardLoadRequest(
            configuration: config,
            capturedInputs: [],
            unavailableSourceIDs: [],
            codexRequests: [],
            now: now,
            force: false)
        let secondRequest = SpendDashboardLoadRequest(
            configuration: secondConfig,
            capturedInputs: [],
            unavailableSourceIDs: [],
            codexRequests: [],
            now: now.addingTimeInterval(60),
            force: false)

        let firstMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            [SpendDashboardModel.ProviderInput(
                id: "codex:first",
                provider: .codex,
                displayName: "Codex",
                snapshot: completeNative)],
            request: firstRequest,
            environment: ["OPENCODEX_HOME": "/tmp/codexbar-test-opencodex"],
            entryLoader: { _ in [openCodexEntry] })
        let secondMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            [SpendDashboardModel.ProviderInput(
                id: "codex:first",
                provider: .codex,
                displayName: "Codex",
                snapshot: incompleteNative)],
            request: secondRequest,
            environment: ["OPENCODEX_HOME": "/tmp/codexbar-test-opencodex"],
            entryLoader: { _ in [openCodexEntry] })

        #expect(firstMerged.inputs.first?.overviewSourceSnapshots?.count == 2)
        #expect(secondMerged.inputs.first?.overviewSourceSnapshots?.count == 2)

        var activeRequest = firstRequest
        var latestPublication = SpendDashboardPublication.empty
        let gate = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { _ in activeRequest },
            loader: { request in await gate.load(request) },
            publicationHandler: { publication in latestPublication = publication })

        controller.update(configuration: config)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: firstMerged.inputs, failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        activeRequest = secondRequest
        controller.update(configuration: secondConfig)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: secondMerged.inputs, failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        let model = latestPublication.model(
            requestedDays: 7,
            now: now.addingTimeInterval(60),
            calendar: utc,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.codex])
        #expect(model.groups.first?.totalTokens == 120)
        let trend = try #require(model.overviewTrend)
        #expect(trend.week.total.value == 120)
        #expect(!trend.week.total.hasGap)
    }
}
