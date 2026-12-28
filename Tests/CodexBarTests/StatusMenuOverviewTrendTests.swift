import AppKit
import Foundation
import SQLite3
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension StatusMenuTests {
    @Test
    func `overview trend directs OpenRouter regular-key users to Management API key guidance`() async throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        enableTestProviders([.codex, .openrouter], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let day = try String(
            format: "%04d-%02d-%02d",
            #require(components.year),
            #require(components.month),
            #require(components.day))
        let codexSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: day,
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        store._setTokenSnapshotForTesting(codexSnapshot, provider: .codex)
        func publishOpenRouterDiagnostic(_ secondaryValue: String) throws {
            let usage = try UsageSnapshot(
                primary: RateWindow(usedPercent: 10, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                details: [
                    ProviderDetailSection(
                        title: "Spend history",
                        rows: [
                            ProviderDetailSection.Row(
                                label: "Last 30 days",
                                value: "Unavailable right now",
                                secondaryValue: secondaryValue),
                        ]),
                ],
                updatedAt: now)
            store._setSnapshotForTesting(usage, provider: .openrouter)
            store.publishProviderDerivedTokenSnapshot(from: usage, for: .openrouter)
        }

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let state = OverviewTrendSelectionState()
        func assertSettledOutcome(
            diagnostic: String,
            expectedSubstring: String,
            expectsRefreshGuidance: Bool) async throws
        {
            try publishOpenRouterDiagnostic(diagnostic)
            let request = await SpendDashboardSource.makeRequest(
                settings: settings,
                store: store,
                mode: .captureOnly,
                now: now)
            #expect(request.unavailableSourceIDs.contains("openrouter"))
            #expect(!request.confirmedEmptySourceIDs.contains("openrouter"))

            let codexInput = SpendDashboardModel.ProviderInput(
                id: "codex",
                provider: .codex,
                displayName: "Codex",
                snapshot: codexSnapshot)
            store.spendDashboardPublication = SpendDashboardPublication(
                revision: 1,
                generation: 1,
                configuration: request.configuration,
                loadedAt: now,
                isRefreshing: false,
                inputs: [codexInput],
                sources: [
                    SpendSourcePublication(
                        id: "codex",
                        provider: .codex,
                        displayName: "Codex",
                        role: .subscription,
                        state: .available),
                    SpendSourcePublication(
                        id: "openrouter",
                        provider: .openrouter,
                        displayName: "OpenRouter",
                        role: .subscription,
                        state: request.unavailableSourceIDs.contains("openrouter") ? .unavailable : .confirmedEmpty),
                ])
            let model = controller.overviewSpendDashboardModel(
                providers: [.codex, .openrouter],
                includeOverviewTrend: true,
                now: now)
            let trend = try #require(model.overviewTrend)
            #expect(trend.providers == [.codex, .openrouter])
            #expect(trend.week.total == .init(value: 100, isPartial: true))
            let help = OverviewTokenTrendView(trend: trend, selectionState: state).coverageHelp(for: state.selection)
            #expect(help.contains("OpenRouter"))
            #expect(help.contains(expectedSubstring))
            #expect(
                help.contains(L("Turn on cost tracking or refresh after using a supported provider."))
                    == expectsRefreshGuidance)
        }

        try await assertSettledOutcome(
            diagnostic: "Management API key not configured",
            expectedSubstring: L("overview_trend_openrouter_management_key"),
            expectsRefreshGuidance: false)
        try await assertSettledOutcome(
            diagnostic: "Management API key required",
            expectedSubstring: L("overview_trend_openrouter_management_key_rejected"),
            expectsRefreshGuidance: false)
        try await assertSettledOutcome(
            diagnostic: "Request returned HTTP 401",
            expectedSubstring: L("overview_trend_openrouter_management_key_rejected"),
            expectsRefreshGuidance: false)
        try await assertSettledOutcome(
            diagnostic: "Request returned HTTP 500",
            expectedSubstring: L("overview_trend_openrouter_activity_unavailable"),
            expectsRefreshGuidance: false)

        // Hiding OpenRouter in Usage & Spend still excludes it even when Activity is unavailable.
        settings.spendDashboardHiddenSourceIDs = ["openrouter"]
        let hiddenModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .openrouter],
            includeOverviewTrend: true,
            now: now)
        let hiddenTrend = try #require(hiddenModel.overviewTrend)
        #expect(hiddenTrend.providers == [.codex])
        #expect(hiddenTrend.week.total == .init(value: 100, isPartial: false))
    }

    @Test
    func `overview spend summary surfaces OpenRouter key guidance when no token bars exist`() throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        enableTestProviders([.openrouter, .cursor], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        for (diagnostic, key) in [
            ("Management API key not configured", "overview_trend_openrouter_management_key"),
            ("Management API key required", "overview_trend_openrouter_management_key_rejected"),
        ] {
            let usage = try UsageSnapshot(
                primary: RateWindow(usedPercent: 10, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                details: [
                    ProviderDetailSection(
                        title: "Spend history",
                        rows: [
                            ProviderDetailSection.Row(
                                label: "Last 30 days",
                                value: "Unavailable right now",
                                secondaryValue: diagnostic),
                        ]),
                ],
                updatedAt: now)
            store._setSnapshotForTesting(usage, provider: .openrouter)
            store.publishProviderDerivedTokenSnapshot(from: usage, for: .openrouter)

            let model = controller.overviewSpendDashboardModel(
                providers: [.openrouter],
                includeOverviewTrend: true,
                now: now)
            #expect(model.overviewTrend == nil)
            let notes = controller.overviewSpendSetupNotes(for: [.openrouter], model: model)
            #expect(notes.count == 1)
            #expect(notes[0].contains("OpenRouter"))
            #expect(notes[0].contains(L(key)))
        }

        settings.spendDashboardHiddenSourceIDs = ["openrouter"]
        let hiddenModel = controller.overviewSpendDashboardModel(
            providers: [.openrouter],
            includeOverviewTrend: true,
            now: now)
        #expect(controller.overviewSpendSetupNotes(for: [.openrouter], model: hiddenModel).isEmpty)

        // Even when only Cursor is selected for Overview quota rows and Cursor has an error-only
        // state (`rows.isEmpty`), Overview still renders the spend summary with OpenRouter guidance
        // instead of falling back to the generic empty state.
        settings.spendDashboardHiddenSourceIDs = []
        settings.mergedOverviewSelectedProviders = [.cursor]
        settings.selectedMenuProvider = .cursor
        settings.mergedMenuLastSelectedWasOverview = true
        store._setErrorForTesting("Cursor quota unavailable", provider: .cursor)
        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        #expect(menu.items.contains { ($0.representedObject as? String) == "overviewSpendSummary" })
        #expect(!menu.items.contains { ($0.representedObject as? String) == "overviewEmptyState" })
        #expect(!menu.items.contains { ($0.representedObject as? String) == "overviewTokenTrend" })
    }

    @Test
    func `overview trend keeps unscanned OpenCode Go quota distinct from an empty local scan`() async throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        enableTestProviders([.codex, .opencodego], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let components = settings.costUsageBucketCalendar.dateComponents([.year, .month, .day], from: now)
        let day = try String(
            format: "%04d-%02d-%02d",
            #require(components.year),
            #require(components.month),
            #require(components.day))
        let codexSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: day,
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        store._setTokenSnapshotForTesting(codexSnapshot, provider: .codex)

        // Web-only OpenCode Go quota has no local SQLite scan (`hasLocalHistoryScan == false`), so it
        // publishes as unavailable rather than confirmedEmpty and keeps the Overview chart partial.
        let webOnly = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 20,
            weeklyUsagePercent: 10,
            monthlyUsagePercent: 5,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            daily: [],
            updatedAt: now)
        let webUsage = webOnly.toUsageSnapshot()
        store._setSnapshotForTesting(webUsage, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: webUsage, for: .opencodego)

        let webRequest = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        #expect(webRequest.unavailableSourceIDs.contains("opencodego"))
        #expect(!webRequest.confirmedEmptySourceIDs.contains("opencodego"))

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        let codexInput = SpendDashboardModel.ProviderInput(
            id: "codex",
            provider: .codex,
            displayName: "Codex",
            snapshot: codexSnapshot)
        store.spendDashboardPublication = SpendDashboardPublication(
            revision: 1,
            generation: 1,
            configuration: webRequest.configuration,
            loadedAt: now,
            isRefreshing: false,
            inputs: [codexInput],
            sources: [
                SpendSourcePublication(
                    id: "codex",
                    provider: .codex,
                    displayName: "Codex",
                    role: .subscription,
                    state: .available),
                SpendSourcePublication(
                    id: "opencodego",
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    role: .subscription,
                    state: .unavailable),
            ])
        let webModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .opencodego],
            includeOverviewTrend: true,
            now: now)
        let webTrend = try #require(webModel.overviewTrend)
        #expect(webTrend.providers == [.codex, .opencodego])
        #expect(webTrend.week.total == .init(value: 100, isPartial: true))
    }

    private func fetchOpenCodeGoTodayEmptyScanFromSQLite(
        now: Date,
        calendar: Calendar) throws -> OpenCodeGoUsageSnapshot
    {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("opencodego-overview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let dbURL = tempRoot.appendingPathComponent("opencode.db")
        let authURL = tempRoot.appendingPathComponent("auth.json")
        try #"{"opencode-go":{"key":"test"}}"#.write(to: authURL, atomically: true, encoding: .utf8)
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let createSQL = """
        CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, data TEXT, time_created INTEGER);
        CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, data TEXT, time_created INTEGER);
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)
        let yesterdayMs = Int64(now.addingTimeInterval(-86400).timeIntervalSince1970 * 1000)
        let insertSQL = """
        INSERT INTO message (id, session_id, data, time_created)
        VALUES ('m1', 's1', '{"role":"assistant","providerID":"opencode-go","cost":1.25}', \(yesterdayMs));
        """
        #expect(sqlite3_exec(db, insertSQL, nil, nil, nil) == SQLITE_OK)
        return try OpenCodeGoLocalUsageReader(authURL: authURL, databaseURL: dbURL)
            .fetch(now: now, historyDays: 1, calendar: calendar)
    }

    private func makeOpenCodeGoPublication(
        revision: UInt64,
        request: SpendDashboardLoadRequest,
        codexSnapshot: CostUsageTokenSnapshot,
        now: Date) -> SpendDashboardPublication
    {
        SpendDashboardPublication(
            revision: revision,
            generation: revision,
            configuration: request.configuration,
            loadedAt: now,
            isRefreshing: false,
            inputs: [
                SpendDashboardModel.ProviderInput(
                    id: "codex",
                    provider: .codex,
                    displayName: "Codex",
                    snapshot: codexSnapshot),
            ],
            sources: [
                SpendSourcePublication(
                    id: "codex",
                    provider: .codex,
                    displayName: "Codex",
                    role: .subscription,
                    state: .available),
                SpendSourcePublication(
                    id: "opencodego",
                    provider: .opencodego,
                    displayName: "OpenCode Go",
                    role: .subscription,
                    state: .confirmedEmpty,
                    verifiedScanWindow: request.verifiedScanWindows["opencodego"]),
            ])
    }

    private func makeSingleDayCodexSnapshot(day: String, now: Date) -> CostUsageTokenSnapshot {
        CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 1,
            last30DaysTokens: 100,
            last30DaysCostUSD: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                .init(
                    date: day,
                    inputTokens: 60,
                    outputTokens: 40,
                    totalTokens: 100,
                    requestCount: 1,
                    costUSD: 1,
                    modelsUsed: ["test-model"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
    }

    private func makePendingOpenCodeGoOutcome(now: Date) -> ProviderFetchOutcome {
        var pendingRemote = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 25,
            weeklyUsagePercent: 12,
            monthlyUsagePercent: 6,
            rollingResetInSec: 3600,
            weeklyResetInSec: 86400,
            monthlyResetInSec: 864_000,
            daily: [],
            updatedAt: now)
        pendingRemote.localHistoryPending = true
        return ProviderFetchOutcome(
            result: .success(ProviderFetchResult(
                usage: pendingRemote.toUsageSnapshot(),
                credits: nil,
                dashboard: nil,
                sourceLabel: "fixture",
                strategyID: "fixture",
                strategyKind: .apiToken)),
            attempts: [])
    }

    @Test
    func `OpenCode Go Today empty scan preserves No usage yet while qualifying wider chart windows`() async throws {
        self.disableMenuCardsForTesting()
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.costUsageEnabled = true
        settings.costReportingPeriod = .rolling(days: 1)
        enableTestProviders([.codex, .opencodego], settings: settings)

        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: false)
        let now = Date()
        let displayCalendar = settings.costUsageBucketCalendar
        let codexSnapshot = self.makeSingleDayCodexSnapshot(
            day: CostUsageLocalDay.key(from: now, calendar: displayCalendar),
            now: now)
        store._setTokenSnapshotForTesting(codexSnapshot, provider: .codex)

        let todayScan = try self.fetchOpenCodeGoTodayEmptyScanFromSQLite(now: now, calendar: displayCalendar)
        #expect(todayScan.daily.isEmpty)
        #expect(todayScan.localDailyScan != nil)
        let todayUsage = todayScan.toUsageSnapshot()
        store._setSnapshotForTesting(todayUsage, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: todayUsage, for: .opencodego)

        let todayRequest = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        #expect(!todayRequest.unavailableSourceIDs.contains("opencodego"))
        #expect(todayRequest.confirmedEmptySourceIDs.contains("opencodego"))
        #expect(todayRequest.verifiedScanWindows["opencodego"] == todayScan.localDailyScan)

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: UsageFetcher().loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        defer { controller.releaseStatusItemsForTesting() }

        store.spendDashboardPublication = self.makeOpenCodeGoPublication(
            revision: 2,
            request: todayRequest,
            codexSnapshot: codexSnapshot,
            now: now)
        // OpenCode Go-only Overview for Today preserves "No usage yet" (#3067).
        let goOnlyModel = controller.overviewSpendDashboardModel(
            providers: [.opencodego],
            includeOverviewTrend: true,
            now: now)
        let goOnlyKnown = controller.overviewSpendKnownSubscriptionCounts(
            providers: [.opencodego],
            model: goOnlyModel)
        let goOnlySummary = OverviewSpendSummary(
            model: goOnlyModel,
            providerCount: controller.overviewSpendSubscriptionCount(providers: [.opencodego]),
            knownCostProviderCount: goOnlyKnown.cost,
            knownTokenProviderCount: goOnlyKnown.tokens)
        #expect(goOnlyModel.overviewTrend == nil)
        #expect(goOnlySummary.primarySpendText == L("No usage yet"))

        // Codex (100 today) + OpenCode Go (1-day empty scan today): Today's bar is exact 100, while
        // yesterday and 7D/30D totals remain partial (~100).
        let mixedTodayModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .opencodego],
            includeOverviewTrend: true,
            now: now)
        let mixedTodayTrend = try #require(mixedTodayModel.overviewTrend)
        #expect(mixedTodayTrend.providers == [.codex, .opencodego])
        #expect(mixedTodayTrend.week.buckets.last?.total == .init(value: 100, isPartial: false))
        #expect(mixedTodayTrend.week.total == .init(value: 100, isPartial: true))
        #expect(mixedTodayTrend.month.total == .init(value: 100, isPartial: true))

        // A later Auto refresh returning authoritative quota while SQLite is still pending replaces
        // the live UsageSnapshot without losing the retained verified scan coverage on the spend source.
        let pendingOutcome = self.makePendingOpenCodeGoOutcome(now: now)
        store._test_providerFetchOutcomeOverride = { _ in pendingOutcome }
        await store.refreshProvider(.opencodego, allowDisabled: true)
        #expect(store.snapshots[.opencodego]?.opencodegoUsage?.localHistoryPending == true)
        #expect(store.snapshots[.opencodego]?.opencodegoUsage?.localDailyScan == nil)

        let pendingRequest = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        #expect(pendingRequest.confirmedEmptySourceIDs.contains("opencodego"))
        #expect(pendingRequest.verifiedScanWindows["opencodego"] == todayScan.localDailyScan)
        store.spendDashboardPublication = self.makeOpenCodeGoPublication(
            revision: 3,
            request: pendingRequest,
            codexSnapshot: codexSnapshot,
            now: now)
        let pendingModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .opencodego],
            includeOverviewTrend: true,
            now: now)
        let pendingTrend = try #require(pendingModel.overviewTrend)
        #expect(pendingTrend.providers == [.codex, .opencodego])
        #expect(pendingTrend.week.buckets.last?.total == .init(value: 100, isPartial: false))
        #expect(pendingTrend.week.total == .init(value: 100, isPartial: true))
        #expect(pendingTrend.month.total == .init(value: 100, isPartial: true))

        // After a day rollover, the stale yesterday-only empty scan no longer covers the new day.
        let tomorrow = try #require(displayCalendar.date(byAdding: .day, value: 1, to: now))
        let rolledModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .opencodego],
            includeOverviewTrend: true,
            now: tomorrow)
        let rolledTrend = try #require(rolledModel.overviewTrend)
        #expect(rolledTrend.week.buckets.last?.total.isPartial == true)
        #expect(rolledTrend.week.total == .init(value: 100, isPartial: true))

        // A verified 30-day empty local scan covers all 7D and 30D buckets (exact 100).
        var thirtyDayEmpty = todayScan
        let endKey = CostUsageLocalDay.key(from: now, calendar: displayCalendar)
        let startDate = try #require(displayCalendar.date(byAdding: .day, value: -29, to: now))
        let startKey = CostUsageLocalDay.key(from: startDate, calendar: displayCalendar)
        thirtyDayEmpty.localDailyScan = OpenCodeGoUsageSnapshot.LocalDailyScan(
            startDay: startKey,
            endDay: endKey,
            timeZoneIdentifier: displayCalendar.timeZone.identifier,
            scannedAt: now)
        let thirtyDayUsage = thirtyDayEmpty.toUsageSnapshot()
        store._setSnapshotForTesting(thirtyDayUsage, provider: .opencodego)
        store.publishProviderDerivedTokenSnapshot(from: thirtyDayUsage, for: .opencodego)
        let exactRequest = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly,
            now: now)
        store.spendDashboardPublication = self.makeOpenCodeGoPublication(
            revision: 4,
            request: exactRequest,
            codexSnapshot: codexSnapshot,
            now: now)
        let exactModel = controller.overviewSpendDashboardModel(
            providers: [.codex, .opencodego],
            includeOverviewTrend: true,
            now: now)
        let exactTrend = try #require(exactModel.overviewTrend)
        #expect(exactTrend.providers == [.codex])
        #expect(exactTrend.week.total == .init(value: 100, isPartial: false))
        #expect(exactTrend.month.total == .init(value: 100, isPartial: false))
    }
}
