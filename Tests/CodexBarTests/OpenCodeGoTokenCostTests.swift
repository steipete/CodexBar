import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct OpenCodeGoTokenCostTests {
    @Test(arguments: [nil, 1.23, 0] as [Double?])
    func `local daily history distinguishes empty measured and zero cost`(cost: Double?) {
        let settings = Self.makeSettings()
        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)

        let populatedSnapshot = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 12,
            weeklyUsagePercent: 57,
            monthlyUsagePercent: 34,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            daily: cost.map { value in [
                CostUsageDailyReport.Entry(
                    date: "2025-12-23",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    requestCount: 5,
                    costUSD: value,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ] } ?? [],
            updatedAt: Date())

        let tokenSnapshot = store.tokenSnapshot(
            fromProviderSnapshot: populatedSnapshot.toUsageSnapshot(),
            provider: .opencodego)
        if let cost {
            #expect(tokenSnapshot?.daily.isEmpty == false)
            #expect(tokenSnapshot?.last30DaysCostUSD == cost)
            #expect(tokenSnapshot?.last30DaysTokens == nil)
        } else {
            #expect(tokenSnapshot == nil)
        }
    }

    @Test
    func `one-day local scan preserves scanned span so Overview keeps unscanned days unknown`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let reference = Date(timeIntervalSince1970: 1_772_798_400)
        let today = calendar.startOfDay(for: reference)
        let now = today.addingTimeInterval(12 * 3600 + 300)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(yesterday.addingTimeInterval(10 * 3600)),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(today.addingTimeInterval(9 * 3600)),
            cost: 2.0,
            tokens: ["total": 900, "input": 700, "output": 200])

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try reader.fetch(now: now, historyDays: 1, calendar: calendar)
        #expect(scanned.dailyHistoryDays == 1)

        // Overlay paths preserve the local reader's scanned span.
        let webOverlay = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 20,
            monthlyUsagePercent: 30,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            updatedAt: now)
        let merged = scanned.applyingWebUsage(webOverlay)
        #expect(merged.dailyHistoryDays == 1)

        // SpendDashboardSource requests the full scan window (365d), but coverage stays capped at 1 day.
        let projected = merged.toCostUsageTokenSnapshot(historyDays: SpendDashboardSource.scanDays, calendar: calendar)
        #expect(projected.historyDays == 1)
        #expect(projected.last30DaysTokens == 900)

        let trend = try #require(OverviewTokenTrend(
            inputs: [.init(provider: .opencodego, displayName: "OpenCode Go", snapshot: projected)],
            now: now,
            calendar: calendar))
        #expect(trend.week.buckets.first { $0.date == today }?.total.value == 900)
        #expect(trend.week.buckets.first { $0.date == yesterday }?.total.value == nil)
        #expect(trend.week.total.hasGap)
        #expect(trend.month.buckets.first { $0.date == yesterday }?.total.value == nil)
        #expect(trend.month.total.hasGap)
        #expect(trend.hours.buckets.first?.total.value == nil)
        #expect(trend.hours.total.hasGap)
    }

    @Test
    func `one-day local scan buckets in configured UTC calendar for Today, Spend Dashboard, and Overview`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        // Request at 03:00 UTC (12:00 JST / 19:00 PST prior local day), viewed at 06:00 UTC with UTC reporting.
        let now = try #require(iso.date(from: "2025-01-02T06:00:00Z"))
        let priorUTCDayRequest = try #require(iso.date(from: "2025-01-01T10:00:00Z"))
        let todayUTCRequest = try #require(iso.date(from: "2025-01-02T03:00:00Z"))

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(priorUTCDayRequest),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(todayUTCRequest),
            cost: 2.0,
            tokens: ["total": 900, "input": 700, "output": 200])

        let settings = Self.makeSettings()
        settings.costReportingPeriod = .rolling(days: 1)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        let fetcher = UsageFetcher()
        let browserDetection = BrowserDetection(cacheTTL: 0)
        let store = UsageStore(fetcher: fetcher, browserDetection: browserDetection, settings: settings)

        let storeContext = store.makeFetchContext(provider: .opencodego, override: nil)
        #expect(storeContext.costUsageHistoryDays == 1)
        #expect(storeContext.costUsageBucketCalendar.timeZone.secondsFromGMT() == 0)

        let registrySpecs = ProviderRegistry.shared.specs(
            settings: settings,
            metadata: ProviderDescriptorRegistry.metadata,
            codexFetcher: fetcher,
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
        let registryContext = try #require(registrySpecs[.opencodego]?.makeFetchContext())
        #expect(registryContext.costUsageHistoryDays == 1)
        #expect(registryContext.costUsageBucketCalendar.timeZone.secondsFromGMT() == 0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try OpenCodeGoLocalUsageFetchStrategy.loadLocalSnapshot(
            context: storeContext,
            reader: reader,
            now: now)
        #expect(scanned.dailyHistoryDays == 1)
        #expect(scanned.dailyBucketCalendar?.timeZone.secondsFromGMT() == 0)
        #expect(scanned.daily.map(\.date) == ["2025-01-02"])

        let webOverlay = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 20,
            monthlyUsagePercent: 30,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            updatedAt: now)
        let merged = scanned.applyingWebUsage(webOverlay)
        let projected = try #require(store.tokenSnapshot(
            fromProviderSnapshot: merged.toUsageSnapshot(),
            provider: .opencodego,
            historyDays: SpendDashboardSource.scanDays))
        #expect(projected.historyDays == 1)
        #expect(projected.bucketCalendar?.timeZone.secondsFromGMT() == 0)

        let input = SpendDashboardModel.ProviderInput(
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: projected)

        // Shared Today summary pinned to UTC retains both cost and tokens.
        let todayModel = SpendDashboardModel.build(
            inputs: [input],
            requestedDays: 1,
            reportingPeriod: .rolling(days: 1),
            now: now,
            calendar: utc)
        let todayGroup = try #require(todayModel.groups.first)
        #expect(todayGroup.totalTokens == 900)
        #expect(todayGroup.totalCost == 2.0)

        // Settings 7D view pinned to UTC retains the recorded cost and tokens.
        let dashboardModel = SpendDashboardModel.build(
            inputs: [input],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let group = try #require(dashboardModel.groups.first)
        #expect(group.totalTokens == 900)
        #expect(group.totalCost == 2.0)

        // Overview chart pinned to UTC keeps 2025-01-02 while leaving unscanned prior days unknown.
        let trend = try #require(OverviewTokenTrend(inputs: [input], now: now, calendar: utc))
        let jan01UTC = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02UTC = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        #expect(trend.week.total.value == 900)
        #expect(trend.week.total.hasGap)
        #expect(trend.week.buckets.first { $0.date == jan02UTC }?.total.value == 900)
        #expect(trend.week.buckets.first { $0.date == jan01UTC }?.total.value == nil)
        #expect(trend.month.total.value == 900)
        #expect(trend.month.total.hasGap)
        #expect(trend.hours.buckets.first?.total.value == nil)
        #expect(trend.hours.total.hasGap)
    }

    @Test
    func `boundary-day local scan buckets evening request in configured UTC calendar`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        // 2025-01-01 20:00 PST == 2025-01-02 04:00 UTC.
        let now = try #require(iso.date(from: "2025-01-02T04:00:00Z"))
        let priorDayRequest = try #require(iso.date(from: "2024-12-31T18:00:00Z")) // Dec 31 10:00 PST
        let eveningRequest = try #require(iso.date(from: "2025-01-02T03:30:00Z")) // Jan 1 19:30 PST

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(priorDayRequest),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(eveningRequest),
            cost: 2.0,
            tokens: ["total": 900, "input": 700, "output": 200])

        let settings = Self.makeSettings()
        settings.costUsageEnabled = true
        settings.costReportingPeriod = .rolling(days: 1)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        enableTestProviders([.opencodego], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let context = store.makeFetchContext(provider: .opencodego, override: nil)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try OpenCodeGoLocalUsageFetchStrategy.loadLocalSnapshot(
            context: context,
            reader: reader,
            now: now)
        let projected = try #require(store.tokenSnapshot(
            fromProviderSnapshot: scanned.toUsageSnapshot(),
            provider: .opencodego,
            historyDays: SpendDashboardSource.scanDays))
        let input = SpendDashboardModel.ProviderInput(
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: projected)

        let todayModel = SpendDashboardModel.build(
            inputs: [input],
            requestedDays: 1,
            reportingPeriod: .rolling(days: 1),
            now: now,
            calendar: utc)
        let todayGroup = try #require(todayModel.groups.first)
        #expect(todayGroup.totalTokens == 900)
        #expect(todayGroup.totalCost == 2.0)

        let trend = try #require(OverviewTokenTrend(inputs: [input], now: now, calendar: utc))
        let dec31UTC = try #require(iso.date(from: "2024-12-31T00:00:00Z"))
        let jan01UTC = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02UTC = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        #expect(trend.week.total.value == 900)
        #expect(trend.week.total.hasGap)
        #expect(trend.week.buckets.first { $0.date == jan02UTC }?.total.value == 900)
        #expect(trend.week.buckets.first { $0.date == jan01UTC }?.total.value == nil)
        #expect(trend.week.buckets.first { $0.date == dec31UTC }?.total.value == nil)
    }

    @Test
    func `empty Today local scan keeps one-day coverage in shared spend publication without menu cost row`()
        async throws
    {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-02T12:00:00Z"))
        let yesterdayRequest = try #require(iso.date(from: "2025-01-01T10:00:00Z"))
        let jan01UTC = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02UTC = try #require(iso.date(from: "2025-01-02T00:00:00Z"))

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(yesterdayRequest),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])

        let settings = Self.makeSettings()
        settings.costUsageEnabled = true
        settings.costReportingPeriod = .rolling(days: 1)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        enableTestProviders([.opencodego], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let context = store.makeFetchContext(provider: .opencodego, override: nil)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try OpenCodeGoLocalUsageFetchStrategy.loadLocalSnapshot(
            context: context,
            reader: reader,
            now: now)
        #expect(scanned.daily.isEmpty)
        #expect(scanned.dailyHistoryDays == 1)

        // Provider card projection stays nil so no empty Cost submenu is surfaced.
        #expect(store.tokenSnapshot(
            fromProviderSnapshot: scanned.toUsageSnapshot(),
            provider: .opencodego) == nil)

        // Web-only snapshots without a local scan span still project nil for the shared publication.
        let webOnly = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 20,
            monthlyUsagePercent: 30,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            updatedAt: now)
        #expect(store.tokenSnapshot(
            fromProviderSnapshot: webOnly.toUsageSnapshot(),
            provider: .opencodego,
            historyDays: SpendDashboardSource.scanDays) == nil)

        // Shared dashboard publication preserves the 1-day empty scan so earlier days remain unknown.
        let usageSnapshot = scanned.toUsageSnapshot()
        store._setSnapshotForTesting(usageSnapshot, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: usageSnapshot, for: .opencodego)
        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        #expect(!request.confirmedEmptySourceIDs.contains(UsageProvider.opencodego.rawValue))
        let openCodeGoInput = try #require(request.capturedInputs.first { $0.provider == .opencodego })
        let projected = openCodeGoInput.snapshot
        #expect(projected.historyDays == 1)
        #expect(projected.last30DaysTokens == 0)

        let codexSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 900,
            sessionCostUSD: 1.5,
            last30DaysTokens: 900,
            last30DaysCostUSD: 1.5,
            currencyCode: "USD",
            historyDays: 30,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2025-01-02",
                    inputTokens: 700,
                    outputTokens: 200,
                    totalTokens: 900,
                    requestCount: 3,
                    costUSD: 1.5,
                    modelsUsed: ["gpt-5"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)

        let codexInput = SpendDashboardModel.ProviderInput(
            provider: .codex,
            displayName: "Codex",
            snapshot: codexSnapshot)

        let trend = try #require(OverviewTokenTrend(
            inputs: [codexInput, openCodeGoInput],
            now: now,
            calendar: utc))
        #expect(trend.providers == [.codex, .opencodego])
        for series in [trend.week, trend.month] {
            let todayBucket = try #require(series.buckets.first { $0.date == jan02UTC })
            let yesterdayBucket = try #require(series.buckets.first { $0.date == jan01UTC })
            #expect(todayBucket.total.value == 900)
            #expect(!todayBucket.total.hasGap)
            #expect(yesterdayBucket.total.value == nil)
            #expect(yesterdayBucket.total.hasGap)
            #expect(yesterdayBucket.total.hasWindowLimitGap)
            #expect(!yesterdayBucket.total.hasMissingGap)
            #expect(series.total.value == 900)
            #expect(series.total.hasGap)
        }

        // The 7D tooltip reports the available span instead of marking it unavailable or suggesting refresh.
        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let view = OverviewTokenTrendView(trend: trend)
            let help = view.coverageHelp(for: .init(period: .week))
            #expect(help.contains("OpenCode Go · Usage history (today)"))
            #expect(!help.contains("Unavailable"))
            #expect(!help.contains("Turn on cost tracking or refresh"))
        }
    }

    @Test
    func `OpenCodex enrichment preserves unscanned OpenCode Go days as unknown`() async throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-02T12:00:00Z"))
        let yesterdayRequest = try #require(iso.date(from: "2025-01-01T10:00:00Z"))
        let jan01UTC = try #require(iso.date(from: "2025-01-01T00:00:00Z"))
        let jan02UTC = try #require(iso.date(from: "2025-01-02T00:00:00Z"))

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(yesterdayRequest),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])

        let settings = Self.makeSettings()
        settings.costUsageEnabled = true
        settings.openCodexUsageLogsEnabled = true
        settings.costReportingPeriod = .rolling(days: 1)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        enableTestProviders([.opencodego], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let context = store.makeFetchContext(provider: .opencodego, override: nil)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try OpenCodeGoLocalUsageFetchStrategy.loadLocalSnapshot(
            context: context,
            reader: reader,
            now: now)
        let usageSnapshot = scanned.toUsageSnapshot()
        store._setSnapshotForTesting(usageSnapshot, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: usageSnapshot, for: .opencodego)

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        let openCodexEntry = OpenCodexUsageEntry(
            requestID: "oc-1",
            timestamp: now.addingTimeInterval(-3600),
            provider: "opencode-go",
            model: "glm-4.5",
            usageStatus: .reported,
            conversationID: "oc-conv-1",
            usage: OpenCodexTokenUsage(inputTokens: 150, outputTokens: 50, totalTokens: 200),
            totalTokens: 200)
        let merged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            request.capturedInputs,
            request: request,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [openCodexEntry] })
        let trend = try #require(OverviewTokenTrend(
            inputs: merged.inputs,
            now: now,
            calendar: utc))
        for series in [trend.week, trend.month] {
            let todayBucket = try #require(series.buckets.first { $0.date == jan02UTC })
            let yesterdayBucket = try #require(series.buckets.first { $0.date == jan01UTC })
            #expect(todayBucket.total.value == 200)
            #expect(!todayBucket.total.hasGap)
            #expect(yesterdayBucket.total.value == nil)
            #expect(yesterdayBucket.total.hasGap)
            #expect(yesterdayBucket.total.hasWindowLimitGap)
            #expect(series.total.value == 200)
            #expect(series.total.hasGap)
        }
    }

    private static func makeSettings() -> SettingsStore {
        let settings = testSettingsStore(suiteName: "OpenCodeGoTokenCostTests")
        settings.providerDetectionCompleted = true
        return settings
    }
}
