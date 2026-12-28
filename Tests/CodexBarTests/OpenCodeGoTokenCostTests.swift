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
    func `one-day local scan preserves scanned span across overlays and token projections`() throws {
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
        #expect(scanned.localDailyScan?.historyDays == 1)
        #expect(scanned.localDailyScan?.scanEnd == now)

        // Overlay paths preserve the local reader's scanned span.
        let webOverlay = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 20,
            monthlyUsagePercent: 30,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            updatedAt: now.addingTimeInterval(600))
        let merged = scanned.applyingWebUsage(webOverlay)
        #expect(merged.localDailyScan == scanned.localDailyScan)

        let cliMerged = webOverlay.applyingLocalDailyHistory(from: scanned)
        #expect(cliMerged.localDailyScan == scanned.localDailyScan)

        // SpendDashboardSource requests the full scan window (365d), but coverage stays capped at 1 day.
        let projected = merged.toCostUsageTokenSnapshot(historyDays: SpendDashboardSource.scanDays, calendar: calendar)
        #expect(projected.historyDays == 1)
        #expect(projected.last30DaysTokens == 900)
        #expect(projected.updatedAt == now)

        let model = SpendDashboardModel.build(
            inputs: [.init(provider: .opencodego, displayName: "OpenCode Go", snapshot: projected)],
            requestedDays: 7,
            now: now,
            calendar: calendar)
        let group = try #require(model.groups.first)
        #expect(group.coveredDayCount == 1)
        #expect(group.totalTokens == 900)
    }

    @Test
    func `one-day local scan buckets in configured UTC calendar for Today and Spend Dashboard`() throws {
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
        #expect(scanned.localDailyScan?.historyDays == 1)
        #expect(scanned.localDailyScan?.bucketCalendar.timeZone.secondsFromGMT() == 0)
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
        #expect(group.coveredDayCount == 1)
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
        #expect(todayGroup.coveredDayCount == 1)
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
        #expect(scanned.localDailyScan?.historyDays == 1)

        // Provider card projection stays nil so no empty Cost submenu is surfaced.
        #expect(store.tokenSnapshot(
            fromProviderSnapshot: scanned.toUsageSnapshot(),
            provider: .opencodego) == nil)
        // Passing historyDays alone does not retain empty scans unless explicitly requested.
        #expect(store.tokenSnapshot(
            fromProviderSnapshot: scanned.toUsageSnapshot(),
            provider: .opencodego,
            historyDays: SpendDashboardSource.scanDays) == nil)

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
            historyDays: SpendDashboardSource.scanDays,
            includeEmptyCompletedScan: true) == nil)

        // Shared dashboard publication preserves the 1-day empty scan so earlier days remain unknown,
        // while both live menu cards and Settings provider cards suppress empty local cost history.
        let usageSnapshot = scanned.toUsageSnapshot()
        store._setSnapshotForTesting(usageSnapshot, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: usageSnapshot, for: .opencodego)
        #expect(store.menuCardInput(for: .opencodego, context: .settings, now: now).tokenSnapshot == nil)
        #expect(UsageMenuCardView.Model.make(
            store.menuCardInput(for: .opencodego, context: .settings, now: now)).providerCost == nil)
        #expect(store.menuCardInput(for: .opencodego, context: .menu, now: now).tokenSnapshot == nil)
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
        #expect(projected.historyCoverageIsEstablished)

        let model = SpendDashboardModel.build(
            inputs: [openCodeGoInput],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let group = try #require(model.groups.first)
        #expect(group.coveredDayCount == 1)
        #expect(group.totalTokens == 0)

        // When a subsequent Auto refresh returns quota while SQLite is still pending,
        // the prior completed empty scan stays retained for Spend Dashboard while provider cards stay empty.
        var pendingAuto = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 15,
            weeklyUsagePercent: 25,
            monthlyUsagePercent: 35,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            updatedAt: now.addingTimeInterval(60))
        pendingAuto.localHistoryPending = true
        let pendingUsage = pendingAuto.toUsageSnapshot()
        store._setSnapshotForTesting(pendingUsage, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: pendingUsage, for: .opencodego)

        #expect(store.tokenSnapshot(fromProviderSnapshot: pendingUsage, provider: .opencodego) == nil)
        #expect(store.menuCardInput(for: .opencodego, context: .settings, now: now.addingTimeInterval(60))
            .tokenSnapshot == nil)
        #expect(UsageMenuCardView.Model.make(
            store.menuCardInput(for: .opencodego, context: .settings, now: now.addingTimeInterval(60)))
            .providerCost == nil)
        let pendingRequest = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now.addingTimeInterval(60))
        #expect(!pendingRequest.confirmedEmptySourceIDs.contains(UsageProvider.opencodego.rawValue))
        let retainedInput = try #require(pendingRequest.capturedInputs.first { $0.provider == .opencodego })
        #expect(retainedInput.snapshot.historyDays == 1)
        #expect(retainedInput.snapshot.last30DaysTokens == 0)
        #expect(retainedInput.snapshot.historyCoverageIsEstablished)
    }

    @Test
    func `withDaily clears local scan metadata while internal overlays preserve it`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-07T12:00:00Z"))
        let yesterdayRequest = try #require(iso.date(from: "2025-01-06T12:00:00Z"))

        try OpenCodeGoLocalUsageReaderTests.writeAuth(to: env.authURL)
        try OpenCodeGoLocalUsageReaderTests.createDatabase(at: env.databaseURL)
        _ = try OpenCodeGoLocalUsageReaderTests.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: OpenCodeGoLocalUsageReaderTests.ms(yesterdayRequest),
            cost: 1.0,
            tokens: ["total": 500, "input": 400, "output": 100])
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scanned = try reader.fetch(now: now, historyDays: 1, calendar: utc)
        #expect(scanned.localDailyScan?.historyDays == 1)

        // Replacing daily rows via public `withDaily` discards the old 1-day scan metadata.
        let replacementRows = [
            CostUsageDailyReport.Entry(
                date: "2025-01-02",
                inputTokens: 100,
                outputTokens: 50,
                totalTokens: 150,
                requestCount: 1,
                costUSD: 0.5,
                modelsUsed: nil,
                modelBreakdowns: nil),
            CostUsageDailyReport.Entry(
                date: "2025-01-07",
                inputTokens: 200,
                outputTokens: 100,
                totalTokens: 300,
                requestCount: 2,
                costUSD: 1.0,
                modelsUsed: nil,
                modelBreakdowns: nil),
        ]
        let replaced = scanned.withDaily(replacementRows)
        #expect(replaced.localDailyScan == nil)
        let projected = replaced.toCostUsageTokenSnapshot(historyDays: 7, calendar: utc)
        #expect(projected.historyDays == 7)
        #expect(projected.last30DaysTokens == 450)
        #expect(projected.daily.count == 2)
    }

    @Test
    func `OpenCodex enrichment does not widen a one-day OpenCode Go scan into full multi-day coverage`()
        async throws
    {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-07T12:00:00Z"))
        let yesterdayRequest = try #require(iso.date(from: "2025-01-06T12:00:00Z"))
        let fiveDaysAgo = try #require(iso.date(from: "2025-01-02T10:00:00Z"))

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

        // Same-day OpenCodex entry keeps 1-day native coverage instead of claiming 7/7 days covered.
        let todayEntry = OpenCodexUsageEntry(
            requestID: "oc-today",
            timestamp: now.addingTimeInterval(-3600),
            provider: "opencode-go",
            model: "glm-4.5",
            usageStatus: .reported,
            conversationID: "oc-conv-1",
            usage: OpenCodexTokenUsage(inputTokens: 150, outputTokens: 50, totalTokens: 200),
            totalTokens: 200)
        let sameDayMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            request.capturedInputs,
            request: request,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [todayEntry] })
        let sameDayModel = SpendDashboardModel.build(
            inputs: sameDayMerged.inputs,
            requestedDays: 7,
            now: now,
            calendar: utc)
        let sameDayGroup = try #require(sameDayModel.groups.first)
        #expect(sameDayGroup.totalTokens == 200)
        #expect(sameDayGroup.coveredDayCount == 1)

        // When OpenCodex has older rows alongside today, keep the single combined `opencodego`
        // source with 1-day native scan coverage so older supplemental totals survive without
        // inflating coveredDayCount to 7 or marking unscanned days idle in the heatmap.
        let olderEntry = OpenCodexUsageEntry(
            requestID: "oc-older",
            timestamp: fiveDaysAgo,
            provider: "opencode-go",
            model: "glm-4.5",
            usageStatus: .reported,
            conversationID: "oc-conv-2",
            usage: OpenCodexTokenUsage(inputTokens: 200, outputTokens: 100, totalTokens: 300),
            totalTokens: 300)
        let olderAndTodayMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            request.capturedInputs,
            request: request,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [olderEntry, todayEntry] })
        #expect(olderAndTodayMerged.inputs.count == 1)
        #expect(olderAndTodayMerged.inputs.first?.id == UsageProvider.opencodego.rawValue)
        let olderAndTodayModel = SpendDashboardModel.build(
            inputs: olderAndTodayMerged.inputs,
            requestedDays: 7,
            now: now,
            calendar: utc)
        let olderAndTodayGroup = try #require(olderAndTodayModel.groups.first)
        #expect(olderAndTodayGroup.totalTokens == 500)
        #expect(olderAndTodayGroup.coveredDayCount == 1)
        #expect(olderAndTodayGroup.providers.first?.tokensAreLowerBound == true)
        #expect(olderAndTodayGroup.dailySummaries.count == 2)
        #expect(olderAndTodayGroup.dailySummaries.first?.totalTokens == 300)
        #expect(olderAndTodayGroup.dailySummaries.last?.totalTokens == 200)

        // When OpenCodex has only an older row and no activity today, Today keeps its known zero
        // from the 1-day SQLite scan, older supplemental tokens remain in the total and daily ledger,
        // and intervening unscanned days (Jan 3-6) stay unknown in the heatmap and absent from the ledger.
        let olderOnlyMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            request.capturedInputs,
            request: request,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [olderEntry] })
        #expect(olderOnlyMerged.inputs.count == 1)
        #expect(olderOnlyMerged.inputs.first?.id == UsageProvider.opencodego.rawValue)
        let olderOnlyModel = SpendDashboardModel.build(
            inputs: olderOnlyMerged.inputs,
            requestedDays: 7,
            now: now,
            calendar: utc)
        let olderOnlyGroup = try #require(olderOnlyModel.groups.first)
        #expect(olderOnlyGroup.totalTokens == 300)
        #expect(olderOnlyGroup.coveredDayCount == 1)
        #expect(olderOnlyGroup.modelHistoryCompleteness == .incomplete)
        #expect(olderOnlyGroup.incompleteModelProviders.contains(.opencodego))
        #expect(olderOnlyGroup.dailySummaries.count == 2)
        let jan02Summary = try #require(olderOnlyGroup.dailySummaries.first)
        let todaySummary = try #require(olderOnlyGroup.dailySummaries.last)
        #expect(utc.isDate(jan02Summary.day, inSameDayAs: fiveDaysAgo))
        #expect(jan02Summary.totalTokens == 300)
        #expect(jan02Summary.providers.first?.countsAreLowerBound == true)
        #expect(utc.isDate(todaySummary.day, inSameDayAs: now))
        #expect(todaySummary.totalTokens == 0)
        #expect(todaySummary.providers.first?.countsAreLowerBound == false)

        let jan02Day = utc.startOfDay(for: fiveDaysAgo)
        let jan07Day = utc.startOfDay(for: now)
        let activityByDay = Dictionary(uniqueKeysWithValues: olderOnlyModel.tokenActivity.map { ($0.day, $0) })
        #expect(activityByDay[jan02Day]?.totalTokens == 300)
        #expect(activityByDay[jan02Day]?.isScanned == false)
        #expect(activityByDay[jan02Day]?.isLowerBound == true)
        #expect(activityByDay[jan07Day]?.totalTokens == 0)
        #expect(activityByDay[jan07Day]?.isScanned == true)
        #expect(activityByDay[jan07Day]?.isLowerBound == false)
        let activitySeries = SpendActivitySeries.make(from: olderOnlyModel.tokenActivity, now: now, calendar: utc)
        #expect(activitySeries.coveredDayCount == 1)
        for dayOffset in 3...6 {
            let unscannedDate = try #require(iso.date(from: "2025-01-0\(dayOffset)T00:00:00Z"))
            #expect(activityByDay[unscannedDate]?.totalTokens == nil)
            #expect(activityByDay[unscannedDate]?.isScanned == false)
        }

        // Saved `spendDashboardHiddenSourceIDs` excluding `opencodego` continues hiding the entire
        // combined OpenCode Go + OpenCodex source without supplemental rows leaking back in.
        let hiddenModel = SpendDashboardModel.build(
            inputs: olderOnlyMerged.inputs,
            requestedDays: 7,
            now: now,
            calendar: utc,
            hiddenSourceIDs: [UsageProvider.opencodego.rawValue])
        #expect(hiddenModel.groups.isEmpty)
        #expect(hiddenModel.tokenActivity.isEmpty)
    }
}

extension OpenCodeGoTokenCostTests {
    @Test
    func `supplemental OpenCodex row in current week keeps heatmap week uncovered`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-07T12:00:00Z"))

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
        let emptyNative = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: now)
        let request = SpendDashboardLoadRequest(
            configuration: SpendDashboardSource.configuration(settings: settings, store: store),
            capturedInputs: [
                SpendDashboardModel.ProviderInput(
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    snapshot: emptyNative),
            ],
            unavailableSourceIDs: [],
            confirmedEmptySourceIDs: [],
            codexRequests: [],
            now: now,
            force: false)
        let jan06Entry = OpenCodexUsageEntry(
            requestID: "oc-jan06",
            timestamp: now.addingTimeInterval(-86400),
            provider: "opencode-go",
            model: "glm-4.5",
            usageStatus: .reported,
            conversationID: "oc-conv-jan06",
            usage: OpenCodexTokenUsage(inputTokens: 100, outputTokens: 50, totalTokens: 150),
            totalTokens: 150)
        let sameWeekMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            request.capturedInputs,
            request: request,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [jan06Entry] })
        let sameWeekModel = SpendDashboardModel.build(
            inputs: sameWeekMerged.inputs,
            requestedDays: 7,
            now: now,
            calendar: utc)
        let sameWeekSeries = SpendActivitySeries.make(from: sameWeekModel.tokenActivity, now: now, calendar: utc)
        #expect(sameWeekSeries.coveredDayCount == 1)
        #expect(sameWeekSeries.weeklyActivity().isCovered.last == false)
    }

    @Test
    func `incomplete supplemental day keeps combined heatmap day unknown while preserving covered zero`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-07T12:00:00Z"))
        let fiveDaysAgo = try #require(iso.date(from: "2025-01-02T10:00:00Z"))
        let jan02Day = utc.startOfDay(for: fiveDaysAgo)
        let jan07Day = utc.startOfDay(for: now)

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
        let emptyNative = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: now)
        let baseRequest = SpendDashboardLoadRequest(
            configuration: SpendDashboardSource.configuration(settings: settings, store: store),
            capturedInputs: [
                SpendDashboardModel.ProviderInput(
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    snapshot: emptyNative),
            ],
            unavailableSourceIDs: [],
            confirmedEmptySourceIDs: [],
            codexRequests: [],
            now: now,
            force: false)

        // Incomplete supplemental day (Jan 2 missing token counts) must keep the combined heatmap day
        // unknown while preserving the covered Jan 7 zero in both the daily ledger and heatmap.
        let incompleteOlderEntry = OpenCodexUsageEntry(
            requestID: "oc-incomplete",
            timestamp: fiveDaysAgo,
            provider: "opencode-go",
            model: "glm-4.5",
            usageStatus: .unreported,
            conversationID: "oc-conv-3",
            usage: nil,
            totalTokens: nil)
        let incompleteMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            baseRequest.capturedInputs,
            request: baseRequest,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [incompleteOlderEntry] })
        let claudeInput = SpendDashboardModel.ProviderInput(
            provider: .claude,
            displayName: "Claude",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 0,
                sessionCostUSD: 0,
                last30DaysTokens: 500,
                last30DaysCostUSD: 1.0,
                historyDays: 7,
                historyCoverageIsEstablished: true,
                daily: [
                    .init(
                        date: "2025-01-02",
                        inputTokens: 400,
                        outputTokens: 100,
                        totalTokens: 500,
                        costUSD: 1.0,
                        modelsUsed: nil,
                        modelBreakdowns: nil),
                ],
                updatedAt: now))
        let incompleteModel = SpendDashboardModel.build(
            inputs: incompleteMerged.inputs + [claudeInput],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let incompleteActivity = Dictionary(uniqueKeysWithValues: incompleteModel.tokenActivity.map { ($0.day, $0) })
        #expect(incompleteActivity[jan02Day]?.totalTokens == nil)
        #expect(incompleteActivity[jan07Day]?.totalTokens == 0)

        let incompleteAloneModel = SpendDashboardModel.build(
            inputs: incompleteMerged.inputs,
            requestedDays: 7,
            now: now,
            calendar: utc)
        let incompleteAloneGroup = try #require(incompleteAloneModel.groups.first)
        #expect(incompleteAloneGroup.dailySummaries.last?.totalTokens == 0)
        let incompleteAloneActivity = Dictionary(
            uniqueKeysWithValues: incompleteAloneModel.tokenActivity.map { ($0.day, $0) })
        #expect(incompleteAloneActivity[jan02Day]?.totalTokens == nil)
        #expect(incompleteAloneActivity[jan07Day]?.totalTokens == 0)
        #expect(incompleteAloneActivity[jan07Day]?.isScanned == true)
    }

    @Test
    func `reporting-day rollover preserves common OpenCode Go scan coverage in heatmap`() throws {
        let env = try OpenCodeGoLocalUsageReaderTests.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2025-01-07T12:00:00Z"))
        let nextDayNow = try #require(iso.date(from: "2025-01-08T08:00:00Z"))
        let fiveDaysAgo = try #require(iso.date(from: "2025-01-02T10:00:00Z"))
        let jan02Day = utc.startOfDay(for: fiveDaysAgo)
        let jan07Day = utc.startOfDay(for: now)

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
        let olderEntry = OpenCodexUsageEntry(
            requestID: "oc-older",
            timestamp: fiveDaysAgo,
            provider: "opencode-go",
            model: "glm-4.5",
            usageStatus: .reported,
            conversationID: "oc-conv-2",
            usage: OpenCodexTokenUsage(inputTokens: 200, outputTokens: 100, totalTokens: 300),
            totalTokens: 300)
        let nativeJan07 = CostUsageTokenSnapshot(
            sessionTokens: 900,
            sessionCostUSD: 2.0,
            last30DaysTokens: 900,
            last30DaysCostUSD: 2.0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2025-01-07",
                    inputTokens: 700,
                    outputTokens: 200,
                    totalTokens: 900,
                    costUSD: 2.0,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let nextDayRequest = SpendDashboardLoadRequest(
            configuration: SpendDashboardSource.configuration(settings: settings, store: store),
            capturedInputs: [
                SpendDashboardModel.ProviderInput(
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    snapshot: nativeJan07),
            ],
            unavailableSourceIDs: [],
            confirmedEmptySourceIDs: [],
            codexRequests: [],
            now: nextDayNow,
            force: false)
        let rolloverMerged = SpendDashboardSource.mergingOpenCodexInputsWithObservation(
            nextDayRequest.capturedInputs,
            request: nextDayRequest,
            environment: ["OPENCODEX_HOME": env.root.path],
            entryLoader: { _ in [olderEntry] })
        let rolloverSnapshot = try #require(rolloverMerged.inputs.first?.snapshot)
        #expect(rolloverSnapshot.historyCoverageIsEstablished)
        #expect(!rolloverSnapshot.historyScanIsPartial)
        let rolloverModel = SpendDashboardModel.build(
            inputs: rolloverMerged.inputs,
            requestedDays: 7,
            now: nextDayNow,
            calendar: utc)
        let rolloverActivity = Dictionary(uniqueKeysWithValues: rolloverModel.tokenActivity.map { ($0.day, $0) })
        #expect(rolloverActivity[jan07Day]?.totalTokens == 900)
        #expect(rolloverActivity[jan02Day]?.totalTokens == 300)
    }

    @Test
    func `OpenCodex merge counts civil overlap days across America/Santiago midnight spring-forward`() throws {
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let sept07 = try #require(santiago.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 12)))
        let santiagoBase = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 2,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: sept07)
        let santiagoSupplement = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 30,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: sept07)
        let santiagoMerged = OpenCodexUsageFanOut.mergeSnapshots(
            santiagoBase,
            santiagoSupplement,
            now: sept07,
            historyDays: 30,
            calendar: santiago)
        #expect(santiagoMerged.historyDays == 2)
    }

    @Test
    func `cross-week supplemental lower bound qualifies cumulative coverage and withholds token model shares`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan02Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 2)))
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))

        let nativeIdle = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: now)
        let unpricedSupplemental = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 300,
            last30DaysCostUSD: nil,
            historyDays: 30,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: 300,
                    costUSD: nil,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: nil, totalTokens: 300)]),
            ],
            updatedAt: now)
        let merged = OpenCodexUsageFanOut.mergeSnapshots(
            nativeIdle,
            unpricedSupplemental,
            now: now,
            historyDays: 30,
            calendar: utc)
        let input = SpendDashboardModel.ProviderInput(
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: merged)

        let model = SpendDashboardModel.build(inputs: [input], requestedDays: 7, now: now, calendar: utc)
        let group = try #require(model.groups.first)
        #expect(group.modelHistoryCompleteness == .incomplete)
        #expect(group.modelTokenAttributionCompleteness == .incomplete)
        let ranking = try #require(SpendModelRanking.make(group))
        #expect(ranking.basis == .tokens)
        #expect(ranking.isPartial)
        #expect(ranking.rows.first?.model.modelName == "glm-5")
        #expect(ranking.rows.first?.share == nil)

        // Cross-week cumulative series keeps Jan 7's running 300-token total qualified (not exact).
        let activityByDay = Dictionary(uniqueKeysWithValues: model.tokenActivity.map { ($0.day, $0) })
        #expect(activityByDay[jan02Day]?.totalTokens == 300)
        #expect(activityByDay[jan02Day]?.isScanned == false)
        #expect(activityByDay[jan02Day]?.isLowerBound == true)
        #expect(activityByDay[jan07Day]?.totalTokens == 0)
        #expect(activityByDay[jan07Day]?.isScanned == true)
        let series = SpendActivitySeries.make(from: model.tokenActivity, now: now, calendar: utc)
        let weekly = series.weeklyActivity()
        let cumulative = weekly.cumulative()
        let jan02Index = try #require(series.visibleIndices.first { series.date(at: $0) == jan02Day })
        let jan02Week = jan02Index / SpendActivitySeries.dayCount
        let jan07Week = weekly.values.count - 1
        #expect(weekly.isScanned.last == true)
        #expect(weekly.hasLowerBound[jan02Week] == true)
        #expect(weekly.displayTokenValue(at: jan02Week) == "~300")
        #expect(weekly.displayTokenValue(at: jan07Week) == "0")
        #expect(cumulative.values.last == 300)
        #expect(cumulative.isCovered.last == false)
        #expect(cumulative.hasLowerBound.last == true)
        #expect(cumulative.displayTokenValue(at: jan07Week) == "~300")
    }

    @Test
    func `unknown heatmap day keeps scan participation independent of provider input order`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan02Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 2)))

        let nativeIdle = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: now)
        let incompleteSupplement = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyDays: 30,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        let mergedGo = OpenCodexUsageFanOut.mergeSnapshots(
            nativeIdle,
            incompleteSupplement,
            now: now,
            historyDays: 30,
            calendar: utc)
        let goInput = SpendDashboardModel.ProviderInput(
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: mergedGo)
        let claudeInput = SpendDashboardModel.ProviderInput(
            provider: .claude,
            displayName: "Claude",
            snapshot: CostUsageTokenSnapshot(
                sessionTokens: 0,
                sessionCostUSD: 0,
                last30DaysTokens: 500,
                last30DaysCostUSD: 0.5,
                historyDays: 30,
                historyCoverageIsEstablished: true,
                daily: [
                    .init(
                        date: "2026-01-02",
                        inputTokens: 400,
                        outputTokens: 100,
                        totalTokens: 500,
                        costUSD: 0.5,
                        modelsUsed: nil,
                        modelBreakdowns: nil),
                ],
                updatedAt: now))

        let goFirst = SpendDashboardModel.build(
            inputs: [goInput, claudeInput],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let claudeFirst = SpendDashboardModel.build(
            inputs: [claudeInput, goInput],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let goFirstJan02 = try #require(goFirst.tokenActivity.first { $0.day == jan02Day })
        let claudeFirstJan02 = try #require(claudeFirst.tokenActivity.first { $0.day == jan02Day })
        #expect(goFirstJan02.totalTokens == nil)
        #expect(goFirstJan02.isScanned == true)
        #expect(claudeFirstJan02 == goFirstJan02)

        // With only OpenCode Go visible, an unreported supplemental Jan 2 request still qualifies
        // Jan 7's cumulative total (unavailable, not exact 0) while leaving Jan 7's daily zero exact.
        let goOnly = SpendDashboardModel.build(inputs: [goInput], requestedDays: 7, now: now, calendar: utc)
        let goOnlySeries = SpendActivitySeries.make(from: goOnly.tokenActivity, now: now, calendar: utc)
        let jan02Index = try #require(goOnlySeries.visibleIndices.first { goOnlySeries.date(at: $0) == jan02Day })
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))
        let jan07Index = try #require(goOnlySeries.visibleIndices.first { goOnlySeries.date(at: $0) == jan07Day })
        #expect(goOnlySeries.isCovered[jan02Index] == false)
        #expect(goOnlySeries.isLowerBoundDay(jan02Index) == false)
        #expect(goOnlySeries.isCovered[jan07Index] == true)
        #expect(goOnlySeries.daily[jan07Index] == 0)
        let goOnlyWeekly = goOnlySeries.weeklyActivity()
        let goOnlyCumulative = goOnlyWeekly.cumulative()
        let goOnlyJan02Week = jan02Index / SpendActivitySeries.dayCount
        let goOnlyJan07Week = goOnlyWeekly.values.count - 1
        #expect(goOnlyWeekly.isScanned.last == true)
        #expect(goOnlyWeekly.hasLowerBound[goOnlyJan02Week] == false)
        #expect(goOnlyWeekly.displayTokenValue(at: goOnlyJan02Week) == L("Unavailable"))
        #expect(goOnlyCumulative.values.last == 0)
        #expect(goOnlyCumulative.isCovered.last == false)
        #expect(goOnlyCumulative.hasLowerBound.last == false)
        #expect(goOnlyCumulative.displayTokenValue(at: goOnlyJan07Week) == L("Unavailable"))
    }

    @Test
    @MainActor
    func `one-day idle scan qualifies wider seven-day totals and Overview while keeping Today ledger exact`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan07Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7)))

        let idleToday = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [],
            updatedAt: now)
        let input = SpendDashboardModel.ProviderInput(
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: idleToday)

        let sevenDayModel = SpendDashboardModel.build(inputs: [input], requestedDays: 7, now: now, calendar: utc)
        let sevenDayGroup = try #require(sevenDayModel.groups.first)
        let sevenDayRow = try #require(sevenDayGroup.providers.first)
        #expect(sevenDayGroup.coveredDayCount == 1)
        #expect(sevenDayRow.totalCost == 0)
        #expect(sevenDayRow.totalTokens == 0)
        #expect(sevenDayRow.costIsLowerBound == true)
        #expect(sevenDayRow.tokensAreLowerBound == true)
        #expect(sevenDayGroup.hasPartialCost == true)
        #expect(sevenDayGroup.hasPartialTokens == true)

        let overview = CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            OverviewSpendSummary(model: sevenDayModel, providerCount: 1)
        }
        #expect(overview.primarySpendText.hasPrefix("~"))
        #expect(overview.tokenText == "~0 tokens")

        // Today's ledger row stays an exact zero (covered day), and a 1-day view stays exact.
        let todayLedger = try #require(sevenDayGroup.dailySummaries.first { $0.day == jan07Day })
        #expect(todayLedger.totalTokens == 0)
        #expect(todayLedger.totalCost == 0)
        #expect(!todayLedger.hasPartialCost)
        #expect(!todayLedger.hasPartialCounts)

        let oneDayModel = SpendDashboardModel.build(inputs: [input], requestedDays: 1, now: now, calendar: utc)
        let oneDayRow = try #require(oneDayModel.groups.first?.providers.first)
        #expect(oneDayRow.costIsLowerBound == false)
        #expect(oneDayRow.tokensAreLowerBound == false)

        // A measured one-day scan ($2.00, 900 tokens) with two fully attributed models qualifies
        // wider seven-day totals, Overview, and cost/token model shares while keeping Today exact.
        let measuredToday = CostUsageTokenSnapshot(
            sessionTokens: 900,
            sessionCostUSD: 2.0,
            last30DaysTokens: 900,
            last30DaysCostUSD: 2.0,
            historyDays: 1,
            historyCoverageIsEstablished: true,
            daily: [
                .init(
                    date: "2026-01-07",
                    inputTokens: 600,
                    outputTokens: 300,
                    totalTokens: 900,
                    costUSD: 2.0,
                    modelsUsed: ["glm-5", "kimi-k2"],
                    modelBreakdowns: [
                        .init(modelName: "glm-5", costUSD: 1.5, totalTokens: 675),
                        .init(modelName: "kimi-k2", costUSD: 0.5, totalTokens: 225),
                    ]),
            ],
            updatedAt: now)
        let measuredInput = SpendDashboardModel.ProviderInput(
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: measuredToday)
        let measuredSevenDay = SpendDashboardModel.build(
            inputs: [measuredInput],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let measuredGroup = try #require(measuredSevenDay.groups.first)
        let measuredRow = try #require(measuredGroup.providers.first)
        #expect(measuredGroup.coveredDayCount == 1)
        #expect(measuredRow.totalCost == 2.0)
        #expect(measuredRow.totalTokens == 900)
        #expect(measuredRow.costIsLowerBound == true)
        #expect(measuredRow.tokensAreLowerBound == true)
        #expect(measuredGroup.hasPartialCost == true)
        #expect(measuredGroup.hasPartialTokens == true)
        #expect(measuredGroup.modelHistoryCompleteness == .incomplete)
        #expect(measuredGroup.modelTokenAttributionCompleteness == .incomplete)
        let sevenDayRanking = try #require(SpendModelRanking.make(measuredGroup))
        #expect(sevenDayRanking.basis == .cost)
        #expect(sevenDayRanking.isPartial)
        #expect(sevenDayRanking.rows.allSatisfy { $0.share == nil })

        let measuredOverview = CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            OverviewSpendSummary(model: measuredSevenDay, providerCount: 1)
        }
        #expect(measuredOverview.primarySpendText.hasPrefix("~"))
        #expect(measuredOverview.tokenText == "~900 tokens")
        let measuredTodayLedger = try #require(measuredGroup.dailySummaries.first { $0.day == jan07Day })
        #expect(measuredTodayLedger.totalTokens == 900)
        #expect(measuredTodayLedger.totalCost == 2.0)
        #expect(!measuredTodayLedger.hasPartialCost)
        #expect(!measuredTodayLedger.hasPartialCounts)

        // Daily chart inspection/accessibility uses day-level coverage (exact $2.00 on covered Jan 7)
        // while keeping the period total qualified (≥ $2.00).
        let trendChart = SpendTrendChart(
            group: measuredGroup,
            section: .daily,
            day: nil,
            sourceID: nil)
        #expect(trendChart.costText(2.0).hasPrefix("≥"))
        #expect(!trendChart.costText(2.0, bucketDate: jan07Day).hasPrefix("≥"))
        #expect(!trendChart.costText(2.0, sourceID: "opencodego", bucketDate: jan07Day).hasPrefix("≥"))

        // Scoping the seven-day dashboard to the covered day retains exact 75% / 25% model shares.
        let selectedTodayModel = SpendDashboardModel.build(
            inputs: [measuredInput],
            requestedDays: 7,
            now: now,
            calendar: utc,
            selectedDay: jan07Day)
        let selectedTodayGroup = try #require(selectedTodayModel.groups.first)
        #expect(selectedTodayGroup.modelHistoryCompleteness == .complete)
        #expect(selectedTodayGroup.modelTokenAttributionCompleteness == .complete)
        let selectedTodayRanking = try #require(SpendModelRanking.make(selectedTodayGroup))
        #expect(!selectedTodayRanking.isPartial)
        #expect(selectedTodayRanking.rows.map(\.share) == [0.75, 0.25])
    }

    @Test
    func `idle one-day OpenCode Go scan preserves peer measured ledger days without fabricating OpenCode Go zeroes`()
        throws
    {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))
        let jan02Day = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 2)))

        let idleOpenCodeGo = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [],
            updatedAt: now)
        let openCodeGoInput = SpendDashboardModel.ProviderInput(
            id: "opencodego",
            provider: .opencodego,
            displayName: "OpenCode Go",
            snapshot: idleOpenCodeGo)
        let claudeWeek = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 300,
            last30DaysCostUSD: 3.0,
            historyDays: 7,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 1,
                    costUSD: 3.0,
                    modelsUsed: ["claude-sonnet-4"],
                    modelBreakdowns: [.init(modelName: "claude-sonnet-4", costUSD: 3.0, totalTokens: 300)]),
            ],
            updatedAt: now)
        let claudeInput = SpendDashboardModel.ProviderInput(
            id: "claude",
            provider: .claude,
            displayName: "Claude",
            snapshot: claudeWeek)
        let mixedSevenDay = SpendDashboardModel.build(
            inputs: [claudeInput, openCodeGoInput],
            requestedDays: 7,
            now: now,
            calendar: utc)
        let mixedGroup = try #require(mixedSevenDay.groups.first)
        let jan02Ledger = try #require(mixedGroup.dailySummaries.first { $0.day == jan02Day })
        #expect(jan02Ledger.totalCost == 3.0)
        #expect(jan02Ledger.providers.first { $0.provider == .claude }?.totalCost == 3.0)
        #expect(jan02Ledger.providers.first { $0.provider == .opencodego }?.totalCost == nil)
        #expect(jan02Ledger.providers.first { $0.provider == .opencodego }?.totalTokens == nil)
    }

    @Test
    func `forced Spend Dashboard refresh keeps completed idle coverage when Auto returns pending local history`()
        async throws
    {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 1, day: 7, hour: 12)))

        let settings = Self.makeSettings()
        settings.costUsageEnabled = true
        settings.costReportingPeriod = .rolling(days: 1)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        enableTestProviders([.opencodego], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)

        var idleUsage = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 15,
            monthlyUsagePercent: 20,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 86400 * 10,
            updatedAt: now)
        idleUsage.recordLocalDailyScan(historyDays: 1, calendar: utc, scanEnd: now)
        let initialSnapshot = idleUsage.toUsageSnapshot()
        store._setSnapshotForTesting(initialSnapshot, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: initialSnapshot, for: .opencodego)
        let initialRevision = store.tokenSnapshotPublicationRevision(for: .opencodego)

        // Quota-only Auto response while the local SQLite scan is still pending (no daily rows or scan metadata).
        var pendingUsage = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 12,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: 21,
            rollingResetInSec: 3500,
            weeklyResetInSec: 86300,
            monthlyResetInSec: 86400 * 10 - 100,
            updatedAt: now)
        pendingUsage.localHistoryPending = true
        #expect(pendingUsage.daily.isEmpty)
        #expect(pendingUsage.localDailyScan == nil)
        let pendingSnapshot = pendingUsage.toUsageSnapshot()
        store._test_providerRefreshOverride = { provider in
            guard provider == .opencodego else { return }
            store._setSnapshotForTesting(pendingSnapshot, provider: .opencodego)
            store.publishProviderDerivedTokenSnapshot(from: pendingSnapshot, for: .opencodego)
        }

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .forceRefresh,
            now: now)
        #expect(store.tokenSnapshotPublicationRevision(for: .opencodego) != initialRevision)
        #expect(!request.unavailableSourceIDs.contains(UsageProvider.opencodego.rawValue))
        let captured = try #require(request.capturedInputs.first { $0.provider == .opencodego })
        #expect(captured.snapshot.historyDays == 1)
        #expect(captured.snapshot.historyCoverageIsEstablished)
    }

    @Test
    func `time zone switch rejects in-flight UTC OpenCode Go scan instead of stamping it under Los Angeles`() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2026-01-02T04:00:00Z")) // Jan 1 20:00 PST

        let settings = Self.makeSettings()
        settings.costUsageEnabled = true
        settings.costReportingPeriod = .rolling(days: 1)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        enableTestProviders([.opencodego], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)

        // Scan ran in UTC while Jan 2 03:30 UTC belongs to Jan 1 in Los Angeles.
        var utcUsage = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 10,
            weeklyUsagePercent: 15,
            monthlyUsagePercent: 20,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 86400 * 10,
            daily: [
                .init(
                    date: "2026-01-02",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    costUSD: 0.5,
                    modelsUsed: ["glm-5"],
                    modelBreakdowns: [.init(modelName: "glm-5", costUSD: 0.5, totalTokens: 300)]),
            ],
            updatedAt: now)
        utcUsage.recordLocalDailyScan(historyDays: 1, calendar: utc, scanEnd: now)
        let utcSnapshot = utcUsage.toUsageSnapshot()

        // User switches reporting zone to Los Angeles before the UTC scan publishes.
        settings.costUsageBucketTimeZoneIdentifier = "America/Los_Angeles"
        store._setSnapshotForTesting(utcSnapshot, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: utcSnapshot, for: .opencodego)

        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .opencodego) == nil)
        #expect(store.tokenSnapshot(
            fromProviderSnapshot: utcSnapshot,
            provider: .opencodego,
            includeEmptyCompletedScan: true,
            now: now) == nil)
    }

    private static func makeSettings() -> SettingsStore {
        let settings = testSettingsStore(suiteName: "OpenCodeGoTokenCostTests")
        settings.providerDetectionCompleted = true
        return settings
    }
}
