import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
@Suite(.serialized)
struct DeepSeekSpendDashboardHistoryTests {
    // MARK: - Fix #1: Window-scoped missing costs

    @Test(arguments: ["oldest", "middle", "newest"])
    func `missing cost buckets stay inside originating window without clearing disjoint chunks or today`(
        badChunkPosition: String) async throws
    {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z"))
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let plan = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let badIndex = badChunkPosition == "oldest" ? 2 : (badChunkPosition == "middle" ? 1 : 0)
        let badWindow = plan.chunks[badIndex]

        struct ChunkSpec: Sendable {
            let window: DeepSeekUsageWindow
            let time: Int
            let tokens: Int
            let cost: String
            let requests: Int
        }
        let chunkSpecs = [
            ChunkSpec(
                window: plan.chunks[0],
                time: plan.chunks[0].endSeconds - 43200,
                tokens: 1000,
                cost: "1.50",
                requests: 10),
            ChunkSpec(
                window: plan.chunks[1],
                time: plan.chunks[1].startSeconds + 43200,
                tokens: 2000,
                cost: "2.50",
                requests: 20),
            ChunkSpec(
                window: plan.chunks[2],
                time: plan.chunks[2].startSeconds + 43200,
                tokens: 3000,
                cost: "3.50",
                requests: 30),
        ]
        let transport = DeepSeekTestScriptedTransport(bodyBuilder: { url, start, end in
            let isAmount = url.path.hasSuffix("/amount")
            guard let spec = chunkSpecs.first(where: {
                $0.window.startSeconds == start && $0.window.endSeconds == end
            }) else {
                return DeepSeekLongHistoryTests.emptyByKeyJSON(isAmount: isAmount)
            }
            if isAmount {
                return DeepSeekLongHistoryTests.amountJSON(series: [
                    DeepSeekLongHistoryTests.amountSeries(
                        keyID: "key-1",
                        model: "deepseek-chat",
                        buckets: [(spec.time, spec.tokens, spec.requests)]),
                ])
            }
            var series: [[String: Any]] = [
                DeepSeekLongHistoryTests.costSeries(
                    keyID: "key-1",
                    model: "deepseek-chat",
                    buckets: [(spec.time, spec.cost)]),
            ]
            if start == badWindow.startSeconds, end == badWindow.endSeconds {
                series.append(["api_key": "key-null", "model": "deepseek-reasoner", "buckets": NSNull()])
            }
            return DeepSeekLongHistoryTests.costJSON(blocks: [("USD", series)])
        })

        let summary = try await DeepSeekUsageFetcher.fetchUsageSummary(
            platformToken: "synthetic-platform-token",
            period: .rolling(days: 90),
            now: now,
            localCalendar: utc,
            transport: transport)
        let dailyByDate = Dictionary(uniqueKeysWithValues: summary.daily.map { ($0.date, $0) })
        let keys = chunkSpecs.map {
            CostUsageLocalDay.key(from: Date(timeIntervalSince1970: TimeInterval($0.time)), calendar: utc)
        }

        #expect(summary.currency == "USD")
        #expect(summary.currentMonthCost == nil)
        #expect(summary.currentMonthTokens == 6000)
        #expect(summary.currentMonthRequestCount == 60)
        for offset in 0..<30 {
            let key = CostUsageLocalDay.key(
                from: Date(timeIntervalSince1970: TimeInterval(badWindow.startSeconds + offset * 86400)),
                calendar: utc)
            #expect(try #require(dailyByDate[key]).cost == nil)
        }

        let snapshot = summary.toCostUsageTokenSnapshot(calendar: utc)
        let cost30 = Self.dashboardTotalCost(snapshot: snapshot, days: 30, now: now, calendar: utc)
        let cost90 = Self.dashboardTotalCost(snapshot: snapshot, days: 90, now: now, calendar: utc)
        #expect(cost90 == nil)
        #expect(summary.todayCost == (badIndex == 0 ? nil : 1.50))
        #expect(dailyByDate[keys[0]]?.cost == (badIndex == 0 ? nil : 1.50))
        #expect(dailyByDate[keys[1]]?.cost == (badIndex == 1 ? nil : 2.50))
        #expect(dailyByDate[keys[2]]?.cost == (badIndex == 2 ? nil : 3.50))
        #expect(cost30 == (badIndex == 0 ? nil : 1.50))
    }

    @Test
    func `bad cost window with zero token rows never fabricates zero in dashboard slices`() async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z"))
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let plan = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let (chunk0, chunk1, chunk2) = (plan.chunks[0], plan.chunks[1], plan.chunks[2])
        let (day1Time, day2Time) = (chunk1.startSeconds + 43200, chunk2.startSeconds + 43200)

        let transport = DeepSeekTestScriptedTransport(bodyBuilder: { url, start, end in
            let isAmount = url.path.hasSuffix("/amount")
            if start == chunk0.startSeconds, end == chunk0.endSeconds {
                return isAmount
                    ? DeepSeekLongHistoryTests.emptyByKeyJSON(isAmount: true)
                    : DeepSeekLongHistoryTests.costJSON(blocks: [(
                        "USD",
                        [["api_key": "key-null", "model": "deepseek-chat", "buckets": NSNull()]])])
            }
            if start == chunk1.startSeconds, end == chunk1.endSeconds {
                return DeepSeekLongHistoryTests.chunkPayload(
                    url: url, time: day1Time, tokens: 200, cost: "2.00", requests: 2)
            }
            if start == chunk2.startSeconds, end == chunk2.endSeconds {
                return DeepSeekLongHistoryTests.chunkPayload(
                    url: url, time: day2Time, tokens: 300, cost: "3.00", requests: 3)
            }
            return DeepSeekLongHistoryTests.emptyByKeyJSON(isAmount: isAmount)
        })

        let summary = try await DeepSeekUsageFetcher.fetchUsageSummary(
            platformToken: "synthetic-platform-token",
            period: .rolling(days: 90),
            now: now,
            localCalendar: utc,
            transport: transport)
        let dailyByDate = Dictionary(uniqueKeysWithValues: summary.daily.map { ($0.date, $0) })

        #expect(summary.todayCost == nil && summary.currentMonthCost == nil)
        #expect(dailyByDate[CostUsageLocalDay.key(
            from: Date(timeIntervalSince1970: TimeInterval(day1Time)),
            calendar: utc)]?.cost == 2.00)
        #expect(dailyByDate[CostUsageLocalDay.key(
            from: Date(timeIntervalSince1970: TimeInterval(day2Time)),
            calendar: utc)]?.cost == 3.00)
        for offset in 0..<30 {
            let key = CostUsageLocalDay.key(
                from: Date(timeIntervalSince1970: TimeInterval(chunk0.startSeconds + offset * 86400)),
                calendar: utc)
            let entry = try #require(dailyByDate[key])
            #expect(entry.totalTokens == 0 && entry.cost == nil)
        }

        let snapshot = summary.toCostUsageTokenSnapshot(calendar: utc)
        #expect(Self.dashboardTotalCost(snapshot: snapshot, days: 30, now: now, calendar: utc) == nil)
        #expect(Self.dashboardTotalCost(snapshot: snapshot, days: 90, now: now, calendar: utc) == nil)
    }

    @Test
    func `missing cost buckets do not bleed across currencies and preserve currency preference`() async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z"))
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let plan = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let (chunk0, chunk1) = (plan.chunks[0], plan.chunks[1])
        let (day0Time, day1Time) = (chunk0.endSeconds - 43200, chunk1.startSeconds + 43200)

        // Case A: Unselected CNY has missing buckets in chunk0 -> USD remains untouched.
        let cleanTransport = DeepSeekTestScriptedTransport(bodyBuilder: { url, start, end in
            let isAmount = url.path.hasSuffix("/amount")
            if start == chunk0.startSeconds, end == chunk0.endSeconds {
                return isAmount
                    ? DeepSeekLongHistoryTests.amountJSON(series: [
                        DeepSeekLongHistoryTests.amountSeries(
                            keyID: "k1",
                            model: "deepseek-chat",
                            buckets: [(day0Time, 500, 5)]),
                    ])
                    : DeepSeekLongHistoryTests.costJSON(blocks: [
                        (
                            "USD",
                            [DeepSeekLongHistoryTests.costSeries(
                                keyID: "k1",
                                model: "deepseek-chat",
                                buckets: [(day0Time, "1.50")])]),
                        ("CNY", [["api_key": "k2", "model": "deepseek-chat", "buckets": NSNull()]]),
                    ])
            }
            if start == chunk1.startSeconds, end == chunk1.endSeconds {
                return DeepSeekLongHistoryTests.chunkPayload(
                    url: url,
                    time: day1Time,
                    tokens: 500,
                    cost: "2.50",
                    requests: 5)
            }
            return DeepSeekLongHistoryTests.emptyByKeyJSON(isAmount: isAmount)
        })
        let clean = try await DeepSeekUsageFetcher.fetchUsageSummary(
            platformToken: "synthetic-platform-token",
            period: .rolling(days: 90),
            now: now,
            localCalendar: utc,
            transport: cleanTransport)
        #expect(clean.currency == "USD" && clean.todayCost == 1.50 && clean.currentMonthCost == 4.00)

        // Case B: Selected USD has $2 in chunk0 + null buckets in chunk1 while CNY has 1 -> USD still wins.
        let prefTransport = DeepSeekTestScriptedTransport(bodyBuilder: { url, start, end in
            let isAmount = url.path.hasSuffix("/amount")
            if start == chunk0.startSeconds, end == chunk0.endSeconds {
                return isAmount
                    ? DeepSeekLongHistoryTests.amountJSON(series: [
                        DeepSeekLongHistoryTests.amountSeries(
                            keyID: "k1",
                            model: "deepseek-chat",
                            buckets: [(day0Time, 500, 5)]),
                    ])
                    : DeepSeekLongHistoryTests.costJSON(blocks: [
                        (
                            "USD",
                            [DeepSeekLongHistoryTests.costSeries(
                                keyID: "k1",
                                model: "deepseek-chat",
                                buckets: [(day0Time, "2.00")])]),
                        (
                            "CNY",
                            [DeepSeekLongHistoryTests.costSeries(
                                keyID: "k2",
                                model: "deepseek-chat",
                                buckets: [(day0Time, "1.00")])]),
                    ])
            }
            if start == chunk1.startSeconds, end == chunk1.endSeconds {
                return isAmount
                    ? DeepSeekLongHistoryTests.amountJSON(series: [
                        DeepSeekLongHistoryTests.amountSeries(
                            keyID: "k1",
                            model: "deepseek-chat",
                            buckets: [(day1Time, 400, 4)]),
                    ])
                    : DeepSeekLongHistoryTests.costJSON(blocks: [(
                        "USD",
                        [["api_key": "k1", "model": "deepseek-chat", "buckets": NSNull()]])])
            }
            return DeepSeekLongHistoryTests.emptyByKeyJSON(isAmount: isAmount)
        })
        let pref = try await DeepSeekUsageFetcher.fetchUsageSummary(
            platformToken: "synthetic-platform-token",
            period: .rolling(days: 90),
            now: now,
            localCalendar: utc,
            transport: prefTransport)
        let byDate = Dictionary(uniqueKeysWithValues: pref.daily.map { ($0.date, $0) })
        let day0Key = CostUsageLocalDay.key(from: Date(timeIntervalSince1970: TimeInterval(day0Time)), calendar: utc)
        let day1Key = CostUsageLocalDay.key(from: Date(timeIntervalSince1970: TimeInterval(day1Time)), calendar: utc)
        #expect(pref.currency == "USD" && pref.todayCost == 2.00 && pref.currentMonthCost == nil)
        #expect(byDate[day0Key]?.cost == 2.00 && byDate[day1Key]?.cost == nil)
    }

    // MARK: - Fix #2: Dashboard selected range demand, isolation, caching, and stale rejection

    @Test
    func `dashboard 90d and bounded all load missing coverage while menu stays 30d and narrowing reuses cache`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let planAll = DeepSeekHistoryPlan.make(period: .allTime, now: now, calendar: utc)
        let gate = DeepSeekTestChunkGate()
        let shouldGateChunk1 = DeepSeekTestFlagBox(true)
        let widgetSaveCount = DeepSeekTestCounterBox()
        let transport = Self.makeUniformPlanTransport(plan: planAll, beforeResponse: { url, start, end in
            if url.path.hasSuffix("/amount"),
               start == plan90.chunks[1].startSeconds,
               end == plan90.chunks[1].endSeconds,
               await shouldGateChunk1.value
            {
                await gate.waitForRelease(window: plan90.chunks[1])
            }
        })

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_widgetSnapshotSaveOverride = { _ in await widgetSaveCount.increment() }
        store._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(plan: plan30, now: now, calendar: utc, transport: transport)
        }

        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 30))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil { !controller.isRefreshing && store.snapshots[.deepseek]?.costUsage?.historyDays == 30 }

        let headBounds = (plan30.chunks[0].startSeconds, plan30.chunks[0].endSeconds)
        let initialBounds = await Self.amountBounds(from: transport)
        #expect(initialBounds.map(\.0) == [headBounds.0] && initialBounds.map(\.1) == [headBounds.1])
        #expect(controller.model.groups.first?.totalCost == 1.0)

        controller.selectPeriod(.rolling(days: 90))
        await gate.waitUntilPaused(window: plan90.chunks[1])
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 30)
        #expect(store.snapshots[.deepseek]?.costUsage?.periodLabel == "Last 30 days")
        #expect(store.deepseekDashboardTokenSnapshot == nil)
        #expect(controller.model.groups.first?.totalCost == 1.0)

        await shouldGateChunk1.set(false)
        await gate.releaseAll()
        await store.deepseekHistoryTask?.value
        await Self.waitUntil {
            !controller.isRefreshing
                && store.deepseekDashboardTokenSnapshot?.historyDays == 90
                && controller.model.groups.first?.totalCost == 3.0
        }

        let older90 = await Self.amountBounds(from: transport).filter { $0 != headBounds }
        #expect(older90.map(\.0) == [plan90.chunks[1].startSeconds, plan90.chunks[2].startSeconds])
        #expect(older90.map(\.1) == [plan90.chunks[1].endSeconds, plan90.chunks[2].endSeconds])
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 30)
        #expect(store.snapshots[.deepseek]?.costUsage?.last30DaysCostUSD == 1.0)
        #expect(store.deepseekDashboardTokenSnapshot?.historyScanIsPartial == false)
        #expect(await widgetSaveCount.value == 0)

        // Bounded All (365d) reuses chunks 0..2, fetches only chunks 3..12, and never stamps "All".
        controller.selectPeriod(.allTime)
        await Self.waitUntil {
            !controller.isRefreshing
                && store.deepseekDashboardTokenSnapshot?.historyDays == 365
                && controller.model.groups.first?.totalCost == 13.0
        }
        let olderAll = await Self.amountBounds(from: transport).filter { $0 != headBounds }
        let expectedOlderAll = Array(planAll.chunks.dropFirst())
        #expect(olderAll.map(\.0) == expectedOlderAll.map(\.startSeconds))
        #expect(olderAll.map(\.1) == expectedOlderAll.map(\.endSeconds))
        #expect(store.deepseekDashboardTokenSnapshot?.historyLabel == "Last 365 days")
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 30)

        // All -> 90d -> 30d -> 7d uses cached coverage with ZERO extra HTTP requests.
        let countBeforeNarrowing = await transport.requests.count
        controller.selectPeriod(.rolling(days: 90))
        #expect(controller.model.groups.first?.totalCost == 3.0)
        controller.selectPeriod(.rolling(days: 30))
        #expect(controller.model.groups.first?.totalCost == 1.0)
        controller.selectPeriod(.rolling(days: 7))
        #expect(controller.model.groups.first?.totalCost == 1.0)
        #expect(await transport.requests.count == countBeforeNarrowing)
    }

    @Test
    func `menu today stays 1d while dashboard 90d fetches full 30-day chunks and routine poll does not cancel worker`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let planToday = DeepSeekHistoryPlan.make(period: .rolling(days: 1), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let gate = DeepSeekTestChunkGate()
        let chunk1FetchCount = DeepSeekTestCounterBox()
        let balanceBox = DeepSeekTestDoubleBox(10.0)
        let transport = Self.makeUniformPlanTransport(
            plan: plan90,
            extraWindow: (planToday.chunks[0], 50, "0.50"),
            beforeResponse: { url, start, end in
                if url.path.hasSuffix("/amount"),
                   start == plan90.chunks[1].startSeconds,
                   end == plan90.chunks[1].endSeconds
                {
                    await chunk1FetchCount.increment()
                    await gate.waitForRelease(window: plan90.chunks[1])
                }
            })

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 1), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(
                balance: balanceBox.value,
                plan: planToday,
                now: now,
                calendar: utc,
                transport: transport)
        }

        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 90))
        store.startSharedSpendDashboardPublication()
        await gate.waitUntilPaused(window: plan90.chunks[1])
        #expect(await chunk1FetchCount.value == 1)

        // Routine menu refresh (Today) must not cancel/duplicate the in-flight dashboard 90d worker.
        await balanceBox.set(9.25)
        await ProviderInteractionContext.$current.withValue(.background) {
            await store.refreshProvider(.deepseek)
        }
        #expect(store.deepseekHistoryTask != nil)
        #expect(await chunk1FetchCount.value == 1)
        #expect(store.snapshots[.deepseek]?.primary?.resetDescription?.contains("$9.25") == true)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 1)

        await gate.releaseAll()
        await store.deepseekHistoryTask?.value
        await Self.waitUntil { !controller.isRefreshing && controller.model.groups.first?.totalCost == 3.0 }

        let request = await SpendDashboardSource.makeRequest(
            settings: store.settings, store: store, mode: .refreshMissing, selectedPeriod: .rolling(days: 90), now: now)
        #expect(request.independentRefreshPending == false)
        #expect(await chunk1FetchCount.value == 1)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 1)
        #expect(store.deepseekDashboardTokenSnapshot?.historyDays == 90)
        #expect(store.deepseekDashboardTokenSnapshot?.historyScanIsPartial == false)
    }

    @Test(arguments: [
        "profileSwitch",
        "rapidPeriodChange",
        "optionalUsageOff",
        "midnightRollover",
        "offsetChange",
        "disabled",
    ])
    func `delayed dashboard history result is rejected after scope invalidation`(scenario: String) async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-15T23:55:00Z"))
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let gate = DeepSeekTestChunkGate()
        let clock = DeepSeekTestClockBox(now)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { clock.current }

        let headFold = DeepSeekLongHistoryTests.makeFold(
            window: plan30.chunks[0], day: plan30.anchorDayKey, tokens: 100, cost: 1.0, req: 1)
        let staleChunk1 = DeepSeekLongHistoryTests.makeChunkFold(plan90.chunks[1], tokens: 9999, cost: 99.0, req: 99)
        store._test_providerFetchOutcomeOverride = { _ in
            DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan30, recentFold: headFold) { window in
                await gate.waitForReleaseIgnoringCancellation(window: window)
                return staleChunk1
            }
        }

        store.setSpendDashboardVisible(true)
        _ = store.noteDeepSeekDashboardPeriodSelected(.rolling(days: 90))
        await DeepSeekDashboardRefreshContext.$current.withValue(
            DeepSeekDashboardRefreshIntent(period: .rolling(days: 90), retryFailedOlderPages: false))
        {
            await store.refreshProvider(.deepseek)
        }
        await gate.waitUntilPaused(window: plan90.chunks[1])
        let activeTask = store.deepseekHistoryTask

        switch scenario {
        case "profileSwitch": store.beginDeepSeekProfileTransition()
        case "rapidPeriodChange": _ = store.noteDeepSeekDashboardPeriodSelected(.rolling(days: 7))
        case "optionalUsageOff": store.settings.showOptionalCreditsAndExtraUsage = false
        case "midnightRollover": clock.set(now.addingTimeInterval(600))
        case "offsetChange": store.settings.costUsageBucketTimeZoneIdentifier = "Asia/Tokyo"
        case "disabled":
            let metadata = try #require(ProviderRegistry.shared.metadata[.deepseek])
            store.settings.setProviderEnabled(provider: .deepseek, metadata: metadata, enabled: false)
        default: Issue.record("Unexpected scenario \(scenario)")
        }

        await gate.releaseAll()
        await activeTask?.value
        #expect(store.deepseekDashboardTokenSnapshot == nil && store.deepseekHistoryTask == nil)
    }

    // MARK: - Fix #3: Manual dashboard Refresh retries failed older pages under background interaction context

    @Test(arguments: [30, 90])
    func `manual dashboard refresh retries only failed older page under background context`(
        menuDays: Int) async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let menuPlan = DeepSeekHistoryPlan.make(period: .rolling(days: menuDays), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let failChunk1 = DeepSeekTestFlagBox(true)
        let recordedContexts = DeepSeekTestInteractionContextBox()
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let transport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: failChunk1,
            plan: plan90,
            base: Self.makeUniformPlanTransport(plan: plan90),
            windowFetchCounts: windowFetchCounts)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: menuDays), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await recordedContexts.record(ProviderInteractionContext.current)
            return await Self.scriptedDeepSeekOutcome(plan: menuPlan, now: now, calendar: utc, transport: transport)
        }

        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 90))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekHistoryTask == nil && controller.model.groups.first?
                .coveredDayCount == 60
        }
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
        #expect(controller.model.groups.first?.totalCost == 2.0)

        // Recover chunk 1: picker switch and refreshMissing must NOT auto-retry chunk 1.
        await failChunk1.set(false)
        controller.selectPeriod(.rolling(days: 30))
        controller.selectPeriod(.rolling(days: 90))
        _ = await SpendDashboardSource.makeRequest(
            settings: store.settings, store: store, mode: .refreshMissing, selectedPeriod: .rolling(days: 90), now: now)
        await store.deepseekHistoryTask?.value
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)

        // Manual dashboard Refresh stays .background, retries ONLY chunk 1, reuses chunk 2, publishes 90/90.
        await ProviderInteractionContext.$current.withValue(.background) {
            controller.refresh()
            await Self.waitUntil {
                !controller.isRefreshing
                    && store.deepseekHistoryTask == nil
                    && controller.model.groups.first?.coveredDayCount == 90
                    && controller.model.groups.first?.totalCost == 3.0
            }
        }
        let contexts = await recordedContexts.values
        #expect(!contexts.isEmpty && contexts.allSatisfy { $0 == .background })
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 2)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
    }

    @Test
    func `selected token account path retries failed dashboard page under background context and stops on 429`()
        async throws
    {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z"))
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let failChunk1 = DeepSeekTestFlagBox(true)
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let recordedContexts = DeepSeekTestInteractionContextBox()

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store.setSpendDashboardVisible(true)
        store.settings.addTokenAccount(provider: .deepseek, label: "Work", token: "sk-test-token")
        let account = try #require(store.settings.effectiveSelectedTokenAccount(for: .deepseek))

        let headFold = DeepSeekLongHistoryTests.makeFold(
            window: plan30.chunks[0], day: plan30.anchorDayKey, tokens: 100, cost: 1.0, req: 1)
        let chunk1Fold = DeepSeekLongHistoryTests.makeChunkFold(plan90.chunks[1], tokens: 200, cost: 2.0, req: 2)
        let chunk2Fold = DeepSeekLongHistoryTests.makeChunkFold(plan90.chunks[2], tokens: 300, cost: 3.0, req: 3)
        let makeOutcome: () -> ProviderFetchOutcome = {
            DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan30, recentFold: headFold) { window in
                await windowFetchCounts.increment(window)
                if window == plan90.chunks[1] {
                    if await failChunk1.value { throw DeepSeekUsageError.apiError("HTTP 503") }
                    return chunk1Fold
                }
                return chunk2Fold
            }
        }

        for (retry, expectedFailed) in [(false, true), (true, false)] {
            await failChunk1.set(expectedFailed)
            await ProviderInteractionContext.$current.withValue(.background) {
                await DeepSeekDashboardRefreshContext.$current.withValue(
                    DeepSeekDashboardRefreshIntent(period: .rolling(days: 90), retryFailedOlderPages: retry))
                {
                    await recordedContexts.record(ProviderInteractionContext.current)
                    await store.applySelectedOutcome(
                        makeOutcome(),
                        provider: .deepseek,
                        account: account,
                        fallbackSnapshot: nil)
                }
            }
            await store.deepseekHistoryTask?.value
        }
        #expect(await recordedContexts.values.allSatisfy { $0 == .background })
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 2)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
        #expect(store.deepseekDashboardTokenSnapshot?.historyScanIsPartial == false)
        #expect(store.deepseekDashboardTokenSnapshot?.last30DaysCostUSD == 6.0)

        // Terminal 429 on chunk 1 stops immediately without fetching chunk 2.
        let store429 = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store429.stopSharedSpendDashboardPublication() }
        store429._test_deepseekNowProvider = { now }
        store429.setSpendDashboardVisible(true)
        let counts429 = DeepSeekTestWindowCounterBox()
        store429._test_providerFetchOutcomeOverride = { _ in
            DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan30, recentFold: headFold) { window in
                await counts429.increment(window)
                if window == plan90.chunks[1] { throw DeepSeekUsageError.rateLimited }
                return chunk2Fold
            }
        }
        await ProviderInteractionContext.$current.withValue(.background) {
            await DeepSeekDashboardRefreshContext.$current.withValue(
                DeepSeekDashboardRefreshIntent(period: .rolling(days: 90), retryFailedOlderPages: true))
            {
                await store429.refreshProvider(.deepseek)
            }
        }
        await store429.deepseekHistoryTask?.value
        #expect(await counts429.count(plan90.chunks[1]) == 1)
        #expect(await counts429.count(plan90.chunks[2]) == 0)
        #expect(store429.deepseekDashboardTokenSnapshot?.historyLabel == "Last 30 of 90 days")
    }

    @Test(arguments: [401, 403, 429])
    func `terminal error in menu stage stops sibling dashboard stage without extra pairs or retry loop`(
        terminalStatus: Int) async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan60 = DeepSeekHistoryPlan.make(period: .rolling(days: 60), now: now, calendar: utc)
        let planAll = DeepSeekHistoryPlan.make(period: .allTime, now: now, calendar: utc)
        let injectTerminal = DeepSeekTestFlagBox(true)
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let transport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: injectTerminal,
            plan: planAll,
            failureStatusCode: terminalStatus,
            base: Self.makeUniformPlanTransport(plan: planAll),
            windowFetchCounts: windowFetchCounts)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 60), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(plan: plan60, now: now, calendar: utc, transport: transport)
        }

        // Launch combined worker (menu 60d + wider dashboard All) in one pass.
        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.allTime)
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !controller.isRefreshing
                && store.deepseekHistoryTask == nil
                && store.deepseekDashboardTokenSnapshot != nil
        }

        // Menu chunk1 hit terminal 401/403/429 -> sibling dashboard stage MUST make zero extra older HTTP pairs.
        #expect(await windowFetchCounts.count(planAll.chunks[1]) == 1)
        for olderWindow in planAll.chunks.dropFirst(2) {
            #expect(await windowFetchCounts.count(olderWindow) == 0)
        }
        #expect(store.snapshots[.deepseek]?.costUsage?.historyLabel == "Last 30 of 60 days")
        #expect(store.snapshots[.deepseek]?.costUsage?.last30DaysCostUSD == 1.0)
        #expect(store.deepseekDashboardTokenSnapshot?.historyLabel == "Last 30 of 365 days")
        #expect(store.deepseekDashboardTokenSnapshot?.historyScanIsPartial == true)
        #expect(store.deepseekDashboardTokenSnapshot?.coveredDayIntervals == [
            CostUsageDayInterval(startDay: planAll.chunks[0].startDayKey, endDay: planAll.chunks[0].endDayKey),
        ])
        #expect(controller.model.groups.first?.totalCost == 1.0)

        // Routine observation / refreshMissing must NOT auto-retry chunk1 or start chunk2..12.
        await injectTerminal.set(false)
        _ = await SpendDashboardSource.makeRequest(
            settings: store.settings,
            store: store,
            mode: .refreshMissing,
            selectedPeriod: .allTime,
            now: now)
        await store.deepseekHistoryTask?.value
        #expect(await windowFetchCounts.count(planAll.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(planAll.chunks[2]) == 0)

        // Later explicit manual Refresh with a fresh valid continuation retries missing pages and completes 365/365.
        await ProviderInteractionContext.$current.withValue(.background) {
            controller.refresh()
            await Self.waitUntil {
                !controller.isRefreshing
                    && store.deepseekHistoryTask == nil
                    && controller.model.groups.first?.coveredDayCount == 365
                    && controller.model.groups.first?.totalCost == 13.0
            }
        }
        #expect(await windowFetchCounts.count(planAll.chunks[1]) == 2)
        #expect(await windowFetchCounts.count(planAll.chunks[2]) == 1)
        #expect(store.deepseekDashboardTokenSnapshot?.historyLabel == "Last 365 days")
    }

    @Test
    func `non-terminal 503 in menu stage still allows sibling dashboard stage to fetch remaining chunks`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan60 = DeepSeekHistoryPlan.make(period: .rolling(days: 60), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let failChunk1 = DeepSeekTestFlagBox(true)
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let transport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: failChunk1,
            plan: plan90,
            failureStatusCode: 503,
            base: Self.makeUniformPlanTransport(plan: plan90),
            windowFetchCounts: windowFetchCounts)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 60), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(plan: plan60, now: now, calendar: utc, transport: transport)
        }

        store.setSpendDashboardVisible(true)
        await ProviderInteractionContext.$current.withValue(.background) {
            await DeepSeekDashboardRefreshContext.$current.withValue(
                DeepSeekDashboardRefreshIntent(period: .rolling(days: 90), retryFailedOlderPages: false))
            {
                await store.refreshProvider(.deepseek)
            }
        }
        await store.deepseekHistoryTask?.value

        // 503 is NOT terminal: chunk2 still loads for 90d dashboard -> 60/90 partial ($2.00).
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyLabel == "Last 30 of 60 days")
        #expect(store.deepseekDashboardTokenSnapshot?.historyLabel == "Last 60 of 90 days")
        #expect(store.deepseekDashboardTokenSnapshot?.last30DaysCostUSD == 2.0)
    }

    @Test
    func `replacing a non-cooperative dashboard worker awaits drain before starting successor older pair`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let planAll = DeepSeekHistoryPlan.make(period: .allTime, now: now, calendar: utc)
        let gate = DeepSeekTestChunkGate()
        let tracker = DeepSeekOlderPairConcurrencyTracker()
        let balanceBox = DeepSeekTestDoubleBox(10.0)
        let headFold = DeepSeekLongHistoryTests.makeFold(
            window: plan30.chunks[0],
            day: plan30.anchorDayKey,
            tokens: 100,
            cost: 1.0,
            req: 1)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            let balance = await balanceBox.value
            return DeepSeekLongHistoryTests.makeWideOutcome(
                balance: balance,
                updatedAt: now,
                plan: plan30,
                recentFold: headFold)
            { window in
                let isFirstCall = await tracker.enterOlderPair(window: window)
                if window == plan90.chunks[1], isFirstCall {
                    // Non-cooperative transport ignores cancellation until gate releases, returning stale sentinel
                    // cost.
                    await gate.waitForReleaseIgnoringCancellation(window: window)
                    await tracker.exitOlderPair(markPredecessorDrained: true)
                    return DeepSeekLongHistoryTests.makeChunkFold(window, tokens: 9999, cost: 99.0, req: 99)
                }
                let fold = DeepSeekLongHistoryTests.makeChunkFold(window, tokens: 100, cost: 1.0, req: 1)
                await tracker.exitOlderPair(markPredecessorDrained: false)
                return fold
            }
        }

        // 1. Start dashboard 90d worker and pause non-cooperatively inside chunk 1.
        store.setSpendDashboardVisible(true)
        _ = store.noteDeepSeekDashboardPeriodSelected(.rolling(days: 90))
        await DeepSeekDashboardRefreshContext.$current.withValue(
            DeepSeekDashboardRefreshIntent(period: .rolling(days: 90), retryFailedOlderPages: false))
        {
            await store.refreshProvider(.deepseek)
        }
        await gate.waitUntilPaused(window: plan90.chunks[1])
        #expect(await tracker.maxConcurrent == 1)
        #expect(await tracker.totalStarts == 1)

        // 2. Replace dashboard period 90d -> All while predecessor is still suspended in chunk 1.
        #expect(store.noteDeepSeekDashboardPeriodSelected(.allTime) == true)
        await DeepSeekDashboardRefreshContext.$current.withValue(
            DeepSeekDashboardRefreshIntent(period: .allTime, retryFailedOlderPages: false))
        {
            await store.refreshProvider(.deepseek)
        }
        let replacementGeneration = store.deepseekHistoryGeneration
        let replacementTask = try #require(store.deepseekHistoryTask)
        #expect(store.deepseekHistoryState?.dashboardActiveScope?.period == .allTime)

        // 3. Routine menu tick runs immediately without blocking MainActor or restarting the queued replacement.
        await balanceBox.set(8.75)
        await ProviderInteractionContext.$current.withValue(.background) {
            await store.refreshProvider(.deepseek)
        }
        #expect(store.snapshots[.deepseek]?.primary?.resetDescription?.contains("$8.75") == true)
        #expect(store.deepseekHistoryGeneration == replacementGeneration)
        // Successor MUST NOT have started any older pair while predecessor is still held at the gate.
        #expect(await tracker.totalStarts == 1)
        #expect(await tracker.maxConcurrent == 1)

        // 4. Release predecessor gate; stale $99 result cannot publish or clear replacement, and successor completes.
        await gate.releaseAll()
        await replacementTask.value

        #expect(await tracker.maxConcurrent == 1)
        #expect(await tracker.successorStartedAfterDrain == true)
        #expect(store.deepseekHistoryTask == nil)
        #expect(store.deepseekDrainingHistoryTask == nil)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 30)
        #expect(store.snapshots[.deepseek]?.primary?.resetDescription?.contains("$8.75") == true)
        #expect(store.deepseekDashboardTokenSnapshot?.historyDays == 365)
        #expect(store.deepseekDashboardTokenSnapshot?.historyLabel == "Last 365 days")
        #expect(store.deepseekDashboardTokenSnapshot?.last30DaysCostUSD == 13.0)
        #expect(await tracker.totalStarts == planAll.chunks.count) // 1 predecessor + 12 successor older chunks
    }
}

extension DeepSeekSpendDashboardHistoryTests {
    @Test(arguments: [30, 90])
    func `narrowing period while manual refresh is gated before provider result ignores stale retry intent`(
        menuDays: Int) async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let menuPlan = DeepSeekHistoryPlan.make(period: .rolling(days: menuDays), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let failChunk1 = DeepSeekTestFlagBox(true)
        let shouldGateFetch = DeepSeekTestFlagBox(false)
        let fetchGate = DeepSeekTestChunkGate()
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let transport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: failChunk1,
            plan: plan90,
            base: Self.makeUniformPlanTransport(plan: plan90),
            windowFetchCounts: windowFetchCounts)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: menuDays), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            if await shouldGateFetch.value {
                await fetchGate.waitForRelease(window: menuPlan.chunks[0])
            }
            return await Self.scriptedDeepSeekOutcome(plan: menuPlan, now: now, calendar: utc, transport: transport)
        }

        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 90))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekHistoryTask == nil
                && controller.model.groups.first?.coveredDayCount == 60
        }
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)

        // Recover chunk 1, gate the manual refresh before initial provider result returns, and narrow 90d -> 30d.
        await failChunk1.set(false)
        await shouldGateFetch.set(true)
        await ProviderInteractionContext.$current.withValue(.background) {
            controller.refresh()
            await fetchGate.waitUntilPaused(window: menuPlan.chunks[0])
            controller.selectPeriod(.rolling(days: 30))
            await shouldGateFetch.set(false)
            await fetchGate.releaseAll()
            await Self.waitUntil {
                !controller.isRefreshing
                    && store.deepseekHistoryTask == nil
                    && !store._test_hasPendingSpendDashboardTokenPublicationSync
            }
        }

        #expect(store.deepseekDashboardDemandedPeriod == .rolling(days: 30))
        #expect(controller.selectedPeriod == .rolling(days: 30))
        #expect(controller.model.groups.first?.coveredDayCount == 30)
        #expect(controller.model.groups.first?.totalCost == 1.0)
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
    }

    @Test
    func `expanding period while manual refresh is gated before provider result loads missing coverage cleanly`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let shouldGateFetch = DeepSeekTestFlagBox(false)
        let fetchGate = DeepSeekTestChunkGate()
        let recordedContexts = DeepSeekTestInteractionContextBox()
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let transport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: DeepSeekTestFlagBox(false),
            plan: plan90,
            base: Self.makeUniformPlanTransport(plan: plan90),
            windowFetchCounts: windowFetchCounts)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await recordedContexts.record(ProviderInteractionContext.current)
            if await shouldGateFetch.value {
                await fetchGate.waitForRelease(window: plan30.chunks[0])
            }
            return await Self.scriptedDeepSeekOutcome(plan: plan30, now: now, calendar: utc, transport: transport)
        }

        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 30))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !controller.isRefreshing && store.snapshots[.deepseek]?.costUsage?.historyDays == 30
        }
        #expect(await windowFetchCounts.count(plan90.chunks[0]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 0)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 0)

        await shouldGateFetch.set(true)
        await ProviderInteractionContext.$current.withValue(.background) {
            controller.refresh()
            await fetchGate.waitUntilPaused(window: plan30.chunks[0])
            controller.selectPeriod(.rolling(days: 90))
            await shouldGateFetch.set(false)
            await fetchGate.releaseAll()
            await Self.waitUntil(timeout: .seconds(2)) {
                !controller.isRefreshing
                    && store.deepseekHistoryTask == nil
                    && !store._test_hasPendingSpendDashboardTokenPublicationSync
                    && controller.model.groups.first?.coveredDayCount == 90
            }
        }

        let contexts = await recordedContexts.values
        #expect(!contexts.isEmpty && contexts.allSatisfy { $0 == .background })
        #expect(store.deepseekDashboardDemandedPeriod == .rolling(days: 90))
        #expect(controller.selectedPeriod == .rolling(days: 90))
        #expect(store.deepseekDashboardTokenSnapshot?.historyDays == 90)
        #expect(store.deepseekDashboardTokenSnapshot?.historyScanIsPartial == false)
        #expect(controller.model.groups.first?.coveredDayCount == 90)
        #expect(controller.model.groups.first?.totalCost == 3.0)
        #expect(await windowFetchCounts.count(plan90.chunks[0]) == 2)
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
    }

    @Test
    func `expanding period after manual refresh provider fetch settles via deferred ordinary load`() async throws {
        let (utc, now) = try Self.utcNoonToday()
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let shouldGateLoader = DeepSeekTestFlagBox(false)
        let loaderGate = DeepSeekTestChunkGate()
        let recordedContexts = DeepSeekTestInteractionContextBox()
        let windowFetchCounts = DeepSeekTestWindowCounterBox()
        let transport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: DeepSeekTestFlagBox(false),
            plan: plan90,
            base: Self.makeUniformPlanTransport(plan: plan90),
            windowFetchCounts: windowFetchCounts)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await recordedContexts.record(ProviderInteractionContext.current)
            return await Self.scriptedDeepSeekOutcome(plan: plan30, now: now, calendar: utc, transport: transport)
        }

        let controller = SpendDashboardController(
            userDefaults: InMemoryUserDefaults(),
            requestBuilder: { mode in
                let selectedPeriod = store.sharedSpendDashboardControllerStorage?.selectedPeriod
                return await SpendDashboardSource.makeRequest(
                    settings: store.settings,
                    store: store,
                    mode: mode,
                    selectedPeriod: selectedPeriod,
                    now: now)
            },
            loader: { request in
                if request.force, await shouldGateLoader.value {
                    await loaderGate.waitForRelease(window: plan30.chunks[0])
                }
                return await SpendDashboardSource.load(request)
            },
            nowProvider: { now },
            periodSelectionNeedsLoad: { period in
                store.noteDeepSeekDashboardPeriodSelected(period)
            })
        store.sharedSpendDashboardControllerStorage = controller
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 30))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !controller.isRefreshing && store.snapshots[.deepseek]?.costUsage?.historyDays == 30
        }
        #expect(await windowFetchCounts.count(plan90.chunks[0]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 0)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 0)

        // Pause after makeRequest(.forceRefresh) already completed DeepSeek 30d, then expand 30d -> 90d.
        await shouldGateLoader.set(true)
        await ProviderInteractionContext.$current.withValue(.background) {
            controller.refresh()
            await loaderGate.waitUntilPaused(window: plan30.chunks[0])
            controller.selectPeriod(.rolling(days: 90))
            await shouldGateLoader.set(false)
            await loaderGate.releaseAll()
            await Self.waitUntil(timeout: .seconds(2)) {
                !controller.isRefreshing
                    && store.deepseekHistoryTask == nil
                    && !store._test_hasPendingSpendDashboardTokenPublicationSync
                    && controller.model.groups.first?.coveredDayCount == 90
            }
        }

        let contexts = await recordedContexts.values
        #expect(!contexts.isEmpty && contexts.allSatisfy { $0 == .background })
        #expect(store.deepseekDashboardDemandedPeriod == .rolling(days: 90))
        #expect(controller.selectedPeriod == .rolling(days: 90))
        #expect(store.deepseekDashboardTokenSnapshot?.historyDays == 90)
        #expect(store.deepseekDashboardTokenSnapshot?.historyScanIsPartial == false)
        #expect(controller.model.groups.first?.coveredDayCount == 90)
        #expect(controller.model.groups.first?.totalCost == 3.0)
        #expect(await windowFetchCounts.count(plan90.chunks[0]) == 3)
        #expect(await windowFetchCounts.count(plan90.chunks[1]) == 1)
        #expect(await windowFetchCounts.count(plan90.chunks[2]) == 1)
    }

    // MARK: - Cache-only while Usage & Spend pane is closed

    @Test(arguments: [(1, 90), (30, 90), (30, 365)])
    func `cold start while closed makes zero dashboard-only older pairs while menu and overview stay intact`(
        menuDays: Int,
        dashboardDays: Int) async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let menuPeriod = CostReportingPeriod.rolling(days: menuDays)
        let dashPeriod: CostReportingPeriod = dashboardDays == 365 ? .allTime : .rolling(days: dashboardDays)
        let menuPlan = DeepSeekHistoryPlan.make(period: menuPeriod, now: now, calendar: utc)
        let dashPlan = DeepSeekHistoryPlan.make(period: dashPeriod, now: now, calendar: utc)
        let transport = Self.makeUniformPlanTransport(
            plan: dashPlan,
            extraWindow: menuDays == 1 ? (menuPlan.chunks[0], 50, "0.50") : nil)

        let store = DeepSeekLongHistoryTests().makeStore(period: menuPeriod, timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(plan: menuPlan, now: now, calendar: utc, transport: transport)
        }

        #expect(store.isSpendDashboardVisible == false)
        let controller = store.sharedSpendDashboardController()
        controller.selectPeriod(dashPeriod)
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !controller.isRefreshing && store.snapshots[.deepseek]?.costUsage?.historyDays == menuDays
        }

        let headBounds = (menuPlan.chunks[0].startSeconds, menuPlan.chunks[0].endSeconds)
        let coldBounds = await Self.amountBounds(from: transport)
        #expect(await transport.requests.count == 2)
        #expect(coldBounds.map(\.0) == [headBounds.0] && coldBounds.map(\.1) == [headBounds.1])
        #expect(coldBounds.filter { $0 != headBounds }.isEmpty)
        #expect(store.deepseekHistoryTask == nil && store.deepseekDashboardTokenSnapshot == nil)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == menuDays)
        #expect(store.spendDashboardPublication.inputs.contains { $0.id == "deepseek" })
    }

    @Test
    func `closing pane mid-fetch drains active chunk without extra pairs and serializes reopen before drain`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let planAll = DeepSeekHistoryPlan.make(period: .allTime, now: now, calendar: utc)
        let headFold = DeepSeekLongHistoryTests.makeFold(
            window: plan30.chunks[0], day: plan30.anchorDayKey, tokens: 100, cost: 1.0, req: 1)

        // Part A: Close while paused in chunk 1 -> chunk 1 drains, 0 further pairs start, stale $99 ignored.
        let gate1 = DeepSeekTestChunkGate()
        let tracker1 = DeepSeekOlderPairConcurrencyTracker()
        let widgetSaves = DeepSeekTestCounterBox()
        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_widgetSnapshotSaveOverride = { _ in await widgetSaves.increment() }
        store._test_providerFetchOutcomeOverride = { _ in
            DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan30, recentFold: headFold) { window in
                _ = await tracker1.enterOlderPair(window: window)
                await gate1.waitForReleaseIgnoringCancellation(window: window)
                await tracker1.exitOlderPair(markPredecessorDrained: true)
                return DeepSeekLongHistoryTests.makeChunkFold(window, tokens: 9999, cost: 99.0, req: 99)
            }
        }

        let controller = store.sharedSpendDashboardController()
        controller.selectPeriod(.rolling(days: 90))
        store.setSpendDashboardVisible(true)
        store.startSharedSpendDashboardPublication()
        await gate1.waitUntilPaused(window: plan90.chunks[1])
        #expect(await tracker1.totalStarts == 1)

        store.setSpendDashboardVisible(false)
        let draining = try #require(store.deepseekDrainingHistoryTask)
        #expect(store.deepseekHistoryTask == nil && store.deepseekHistoryState?.dashboardActiveScope == nil)
        await gate1.releaseAll()
        await draining.value
        #expect(await tracker1.totalStarts == 1)
        #expect(store.deepseekDashboardTokenSnapshot == nil && store.deepseekDrainingHistoryTask == nil)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 30)
        #expect(store.deepseekHistoryState?.chunksByWindow[plan30.chunks[0]] == headFold)
        #expect(await widgetSaves.value == 0)

        // Part B: Close then reopen on All BEFORE chunk 1 drains -> successor awaits drain with maxConcurrent == 1.
        let gate2 = DeepSeekTestChunkGate()
        let tracker2 = DeepSeekOlderPairConcurrencyTracker()
        store._test_providerFetchOutcomeOverride = { _ in
            DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan30, recentFold: headFold) { window in
                let isFirst = await tracker2.enterOlderPair(window: window)
                if window == planAll.chunks[1], isFirst {
                    await gate2.waitForReleaseIgnoringCancellation(window: window)
                    await tracker2.exitOlderPair(markPredecessorDrained: true)
                    return DeepSeekLongHistoryTests.makeChunkFold(window, tokens: 9999, cost: 99.0, req: 99)
                }
                let fold = DeepSeekLongHistoryTests.makeChunkFold(window, tokens: 100, cost: 1.0, req: 1)
                await tracker2.exitOlderPair(markPredecessorDrained: false)
                return fold
            }
        }
        controller.selectPeriod(.allTime)
        store.setSpendDashboardVisible(true)
        await gate2.waitUntilPaused(window: planAll.chunks[1])

        store.setSpendDashboardVisible(false)
        store.setSpendDashboardVisible(true)
        await Self.waitUntil { store.deepseekHistoryTask != nil }
        let successor = try #require(store.deepseekHistoryTask)
        #expect(await tracker2.totalStarts == 1)
        #expect(await tracker2.maxConcurrent == 1)

        await gate2.releaseAll()
        await successor.value
        await Self.waitUntil { !controller.isRefreshing && controller.model.groups.first?.totalCost == 13.0 }
        #expect(await tracker2.maxConcurrent == 1)
        #expect(await tracker2.successorStartedAfterDrain == true)
        #expect(store.deepseekDashboardTokenSnapshot?.historyDays == 365)
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 30)
    }

    @Test
    func `closing pane during combined menu stage or gated refresh preserves menu and drops dashboard work`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan60 = DeepSeekHistoryPlan.make(period: .rolling(days: 60), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let gate = DeepSeekTestChunkGate()
        let counts = DeepSeekTestWindowCounterBox()
        let headFold = DeepSeekLongHistoryTests.makeFold(
            window: plan60.chunks[0], day: plan60.anchorDayKey, tokens: 100, cost: 1.0, req: 1)

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 60), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan60, recentFold: headFold) { window in
                await counts.increment(window)
                if window == plan60.chunks[1] { await gate.waitForRelease(window: window) }
                return DeepSeekLongHistoryTests.makeChunkFold(window, tokens: 100, cost: 1.0, req: 1)
            }
        }

        let controller = store.sharedSpendDashboardController()
        store.setSpendDashboardVisible(true)
        controller.selectPeriod(.rolling(days: 90))
        store.startSharedSpendDashboardPublication()
        await gate.waitUntilPaused(window: plan60.chunks[1])

        // Close during menu stage: menu 60d finishes cleanly while dashboard-only chunk 2 never starts.
        store.setSpendDashboardVisible(false)
        await gate.releaseAll()
        await Self.waitUntil { !controller.isRefreshing && store.deepseekHistoryTask == nil }
        #expect(store.snapshots[.deepseek]?.costUsage?.historyDays == 60)
        #expect(store.snapshots[.deepseek]?.costUsage?.last30DaysCostUSD == 2.0)
        #expect(await counts.count(plan60.chunks[1]) == 1)
        #expect(await counts.count(plan90.chunks[2]) == 0)
        #expect(store.deepseekDashboardTokenSnapshot == nil)

        // Gated manual refresh closed before provider result returns ignores stale DeepSeekDashboardRefreshContext.
        let fetchGate = DeepSeekTestChunkGate()
        let shouldGate = DeepSeekTestFlagBox(true)
        store._test_providerFetchOutcomeOverride = { _ in
            if await shouldGate.value { await fetchGate.waitForRelease(window: plan60.chunks[0]) }
            return DeepSeekLongHistoryTests.makeWideOutcome(updatedAt: now, plan: plan60, recentFold: headFold) { win in
                await counts.increment(win)
                return DeepSeekLongHistoryTests.makeChunkFold(win, tokens: 100, cost: 1.0, req: 1)
            }
        }
        store.setSpendDashboardVisible(true)
        await ProviderInteractionContext.$current.withValue(.background) {
            controller.refresh()
            await fetchGate.waitUntilPaused(window: plan60.chunks[0])
            controller.selectPeriod(.allTime)
            store.setSpendDashboardVisible(false)
            await shouldGate.set(false)
            await fetchGate.releaseAll()
            await Self.waitUntil {
                !controller.isRefreshing && store.deepseekHistoryTask == nil
                    && !store._test_hasPendingSpendDashboardTokenPublicationSync
            }
        }
        #expect(await counts.count(plan90.chunks[2]) == 0 && store.deepseekDashboardTokenSnapshot == nil)
    }

    @Test
    func `closed menu ticks make zero older pairs and cached reopen makes zero requests including partial`()
        async throws
    {
        let (utc, now) = try Self.utcNoonToday()
        let plan30 = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: utc)
        let plan90 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: now, calendar: utc)
        let balanceBox = DeepSeekTestDoubleBox(10.0)
        let headCostBox = DeepSeekTestSyncDoubleBox(1.0)
        let headWindow = plan30.chunks[0]
        let transport = DeepSeekTestScriptedTransport(bodyBuilder: { url, start, end in
            if start == headWindow.startSeconds, end == headWindow.endSeconds {
                return DeepSeekLongHistoryTests.chunkPayload(
                    url: url,
                    time: headWindow.endSeconds - 43200,
                    tokens: 100,
                    cost: String(format: "%.2f", headCostBox.value),
                    requests: 1)
            }
            return DeepSeekLongHistoryTests.chunkPayload(
                url: url, time: start + 43200, tokens: 100, cost: "1.00", requests: 1)
        })

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { now }
        store._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(
                balance: balanceBox.value, plan: plan30, now: now, calendar: utc, transport: transport)
        }

        // 1. Cold start while closed: 2 requests (menu head only, 0 older pairs).
        let controller = store.sharedSpendDashboardController()
        controller.selectPeriod(.rolling(days: 90))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil { !controller.isRefreshing && store.snapshots[.deepseek]?.costUsage?.historyDays == 30 }
        let coldRequests = await transport.requests.count
        #expect(coldRequests == 2)

        // 2. Open pane -> fetches 90d (head + chunk1 + chunk2 = 6 requests).
        store.setSpendDashboardVisible(true)
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekHistoryTask == nil && controller.model.groups.first?
                .totalCost == 3.0
        }
        #expect(await transport.requests.count == 8)

        // 3. Close pane -> ordinary menu tick updates balance/head with 0 older pairs (2 requests for menu head).
        store.setSpendDashboardVisible(false)
        let beforeClosedTick = await transport.requests.count
        await balanceBox.set(8.50)
        headCostBox.set(1.50)
        await ProviderInteractionContext.$current.withValue(.background) {
            await store.refreshProvider(.deepseek)
        }
        await Self.waitUntil { !controller.isRefreshing && !store._test_hasPendingSpendDashboardTokenPublicationSync }
        let closedRequests = await transport.requests.count - beforeClosedTick
        let headBounds = (headWindow.startSeconds, headWindow.endSeconds)
        #expect(closedRequests == 2)
        #expect(await Self.amountBounds(from: transport).suffix(1).allSatisfy { $0 == headBounds })
        #expect(store.snapshots[.deepseek]?.primary?.resetDescription?.contains("$8.50") == true)
        #expect(store.snapshots[.deepseek]?.costUsage?.last30DaysCostUSD == 1.5)

        // 4. Reopen same day -> 0 HTTP requests, updated cached 90d projects to $3.50 off-MainActor.
        let beforeReopen = await transport.requests.count
        store.setSpendDashboardVisible(true)
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekDashboardHeadProjectionTask == nil
                && controller.model.groups.first?.totalCost == 3.5
        }
        let reopenRequests = await transport.requests.count - beforeReopen
        #expect(reopenRequests == 0)

        // 5. Already-attempted partial (60/90) never auto-retries on reopen (0 HTTP requests).
        let failChunk1 = DeepSeekTestFlagBox(true)
        let partialCounts = DeepSeekTestWindowCounterBox()
        let partialTransport = DeepSeekMutableStatusTransport(
            shouldFailChunk1: failChunk1,
            plan: plan90,
            base: Self.makeUniformPlanTransport(plan: plan90),
            windowFetchCounts: partialCounts)
        let partialStore = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { partialStore.stopSharedSpendDashboardPublication() }
        partialStore._test_deepseekNowProvider = { now }
        partialStore._test_providerFetchOutcomeOverride = { _ in
            await Self.scriptedDeepSeekOutcome(plan: plan30, now: now, calendar: utc, transport: partialTransport)
        }
        let partialController = partialStore.sharedSpendDashboardController()
        partialStore.setSpendDashboardVisible(true)
        partialController.selectPeriod(.rolling(days: 90))
        partialStore.startSharedSpendDashboardPublication()
        await Self.waitUntil {
            !partialController.isRefreshing && partialStore.deepseekHistoryTask == nil
                && partialController.model.groups.first?.coveredDayCount == 60
        }
        await failChunk1.set(false)
        partialStore.setSpendDashboardVisible(false)
        partialStore.setSpendDashboardVisible(true)
        await Self.waitUntil { !partialController.isRefreshing && partialStore.deepseekHistoryTask == nil }
        #expect(await partialCounts.count(plan90.chunks[0]) == 1)
        #expect(await partialCounts.count(plan90.chunks[1]) == 1)
        #expect(await partialCounts.count(plan90.chunks[2]) == 1)
        #expect(partialController.model.groups.first?.coveredDayCount == 60)
    }

    @Test
    func `midnight rollover and timezone offset change while closed fetch zero older pairs and reopen cleanly`()
        async throws
    {
        let day1 = try #require(ISO8601DateFormatter().date(from: "2026-06-15T12:00:00Z"))
        let day2 = try #require(ISO8601DateFormatter().date(from: "2026-06-16T12:00:00Z"))
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let tokyo = try DeepSeekLongHistoryTests.calendar("Asia/Tokyo")
        let clock = DeepSeekTestClockBox(day1)
        let recordedContexts = DeepSeekTestInteractionContextBox()
        let transport = DeepSeekTestScriptedTransport(bodyBuilder: { url, start, _ in
            DeepSeekLongHistoryTests.chunkPayload(
                url: url, time: start + 43200, tokens: 100, cost: "1.00", requests: 1)
        })

        let store = DeepSeekLongHistoryTests().makeStore(period: .rolling(days: 30), timeZoneIdentifier: "UTC")
        defer { store.stopSharedSpendDashboardPublication() }
        store._test_deepseekNowProvider = { clock.current }
        store._test_providerFetchOutcomeOverride = { _ in
            await recordedContexts.record(ProviderInteractionContext.current)
            let now = clock.current
            let cal = store.settings.costUsageBucketTimeZoneIdentifier == "Asia/Tokyo" ? tokyo : utc
            let menuPlan = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: now, calendar: cal)
            return await Self.scriptedDeepSeekOutcome(plan: menuPlan, now: now, calendar: cal, transport: transport)
        }
        let controller = SpendDashboardController(
            userDefaults: InMemoryUserDefaults(),
            requestBuilder: { mode in
                await SpendDashboardSource.makeRequest(
                    settings: store.settings,
                    store: store,
                    mode: mode,
                    selectedPeriod: store.sharedSpendDashboardControllerStorage?.selectedPeriod,
                    now: clock.current)
            },
            nowProvider: { clock.current },
            periodSelectionNeedsLoad: { store.noteDeepSeekDashboardPeriodSelected($0) })
        store.sharedSpendDashboardControllerStorage = controller
        controller.selectPeriod(.rolling(days: 90))
        store.startSharedSpendDashboardPublication()
        await Self.waitUntil { !controller.isRefreshing && store.snapshots[.deepseek]?.costUsage?.historyDays == 30 }
        #expect(await transport.requests.count == 2) // cold closed

        // Open Day 1 -> loads 90d (chunks 0, 1, 2).
        let plan90Day1 = DeepSeekHistoryPlan.make(period: .rolling(days: 90), now: day1, calendar: utc)
        let reusableChunk1 = plan90Day1.chunks[1]
        store.setSpendDashboardVisible(true)
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekHistoryTask == nil && controller.model.groups.first?
                .coveredDayCount == 90
        }
        #expect(await transport.requests.count == 8)

        // Close, advance past midnight to Day 2, run ordinary menu tick -> 0 older pairs while closed.
        store.setSpendDashboardVisible(false)
        clock.set(day2)
        let beforeRolloverClosed = await transport.requests.count
        await ProviderInteractionContext.$current.withValue(.background) {
            await store.refreshProvider(.deepseek)
        }
        await Self.waitUntil { !controller.isRefreshing && !store._test_hasPendingSpendDashboardTokenPublicationSync }
        #expect(await transport.requests.count - beforeRolloverClosed == 2)
        #expect(store.deepseekDashboardTokenSnapshot == nil)
        #expect(store.deepseekHistoryState?.chunksByWindow[reusableChunk1] != nil)

        // Reopen on Day 2 -> reuses Day 1's chunk 1 (count stays 1) and fetches only head + 2 boundary gaps.
        let beforeRolloverReopen = await transport.requests.count
        store.setSpendDashboardVisible(true)
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekHistoryTask == nil
                && store.deepseekDashboardTokenSnapshot?.historyDays == 90
                && controller.model.groups.first?.coveredDayCount == 90
        }
        let rolloverReopenRequests = await transport.requests.count - beforeRolloverReopen
        let chunk1Fetches = await Self.amountBounds(from: transport).count {
            $0.0 == reusableChunk1.startSeconds && $0.1 == reusableChunk1.endSeconds
        }
        #expect(rolloverReopenRequests == 6 && chunk1Fetches == 1)

        // Timezone-offset change while closed (UTC -> Asia/Tokyo) -> 0 dashboard older pairs while closed.
        store.setSpendDashboardVisible(false)
        let beforeTZClosed = await transport.requests.count
        store.settings.costUsageBucketTimeZoneIdentifier = "Asia/Tokyo"
        await ProviderInteractionContext.$current.withValue(.background) {
            await store.refreshProvider(.deepseek)
        }
        await Self.waitUntil { !controller.isRefreshing && !store._test_hasPendingSpendDashboardTokenPublicationSync }
        let tokyoHead = DeepSeekHistoryPlan.make(period: .rolling(days: 30), now: day2, calendar: tokyo).chunks[0]
        let tzClosedBounds = await Self.amountBounds(from: transport).dropFirst(beforeTZClosed / 2)
        #expect(!tzClosedBounds.isEmpty)
        #expect(tzClosedBounds.allSatisfy { $0.0 == tokyoHead.startSeconds && $0.1 == tokyoHead.endSeconds })
        #expect(store.deepseekDashboardTokenSnapshot == nil)

        // Reopen in Asia/Tokyo -> loads full Asia/Tokyo 90d cleanly under .background context.
        let beforeTZReopen = await transport.requests.count
        store.setSpendDashboardVisible(true)
        await Self.waitUntil {
            !controller.isRefreshing && store.deepseekHistoryTask == nil
                && store.deepseekDashboardTokenSnapshot?.historyDays == 90
                && controller.model.groups.first?.coveredDayCount == 90
        }
        #expect(await transport.requests.count - beforeTZReopen == 6)
        #expect(await recordedContexts.values.allSatisfy { $0 == .background })
    }
}

extension DeepSeekSpendDashboardHistoryTests {
    // MARK: - Helpers

    private static func utcNoonToday() throws -> (Calendar, Date) {
        let utc = try DeepSeekLongHistoryTests.calendar("UTC")
        let now = try #require(utc.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        return (utc, now)
    }

    private static func dashboardTotalCost(
        snapshot: CostUsageTokenSnapshot,
        days: Int,
        now: Date,
        calendar: Calendar) -> Double?
    {
        SpendDashboardModel.build(
            inputs: [SpendDashboardModel.ProviderInput(
                provider: .deepseek,
                displayName: "DeepSeek",
                snapshot: snapshot)],
            reportingPeriod: .rolling(days: days),
            now: now,
            calendar: calendar,
            preferredCurrencyCode: "USD").groups.first?.totalCost
    }

    private static func makeUniformPlanTransport(
        plan: DeepSeekHistoryPlan,
        extraWindow: (window: DeepSeekUsageWindow, tokens: Int, cost: String)? = nil,
        beforeResponse: DeepSeekTestScriptedTransport.BeforeResponse? = nil) -> DeepSeekTestScriptedTransport
    {
        DeepSeekTestScriptedTransport(
            bodyBuilder: { url, start, end in
                if let extraWindow, start == extraWindow.window.startSeconds, end == extraWindow.window.endSeconds {
                    return DeepSeekLongHistoryTests.chunkPayload(
                        url: url,
                        time: extraWindow.window.endSeconds - 43200,
                        tokens: extraWindow.tokens,
                        cost: extraWindow.cost,
                        requests: 1)
                }
                guard let index = plan.chunks.firstIndex(where: { $0.startSeconds == start && $0.endSeconds == end })
                else {
                    return DeepSeekLongHistoryTests.emptyByKeyJSON(isAmount: url.path.hasSuffix("/amount"))
                }
                let dayTime = index == 0 ? plan.chunks[0].endSeconds - 43200 : plan.chunks[index].startSeconds + 43200
                return DeepSeekLongHistoryTests.chunkPayload(
                    url: url,
                    time: dayTime,
                    tokens: 100,
                    cost: "1.00",
                    requests: 1)
            },
            beforeResponse: beforeResponse)
    }

    private static func scriptedDeepSeekOutcome(
        balance: Double = 10.0,
        plan: DeepSeekHistoryPlan,
        now: Date,
        calendar: Calendar,
        transport: any ProviderHTTPTransport) async -> ProviderFetchOutcome
    {
        do {
            let recentFold = try await DeepSeekUsageFetcher.fetchByAPIKeyChunk(
                platformToken: "synthetic-platform-token",
                window: plan.recentChunk,
                calendar: calendar,
                transport: transport)
            let summary = DeepSeekUsageCostParser.mergeByAPIKeyChunks([recentFold], plan: plan)
            let continuation = DeepSeekWideHistoryContinuation(
                metadata: DeepSeekHistorySessionMetadata(
                    profileID: "chrome:Default",
                    ownerTokenDigest: "digest-owner-1",
                    plan: plan,
                    recentFold: recentFold),
                fetchChunk: { window in
                    try await DeepSeekUsageFetcher.fetchByAPIKeyChunk(
                        platformToken: "synthetic-platform-token",
                        window: window,
                        calendar: calendar,
                        transport: transport)
                })
            return DeepSeekLongHistoryTests.makeDeepSeekOutcome(
                balance: balance,
                updatedAt: now,
                summary: summary,
                continuation: continuation)
        } catch {
            return ProviderFetchOutcome(result: .failure(error), attempts: [])
        }
    }

    private static func amountBounds(from transport: DeepSeekTestScriptedTransport) async -> [(Int, Int)] {
        await transport.requests.compactMap { request in
            guard request.url?.path.hasSuffix("/by_api_key/amount") == true,
                  let items = try? DeepSeekLongHistoryTests.query(request),
                  let start = items["start"].flatMap(Int.init),
                  let end = items["end"].flatMap(Int.init)
            else { return nil }
            return (start, end)
        }
    }

    private static func waitUntil(timeout: Duration = .seconds(5), condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private actor DeepSeekTestDoubleBox {
    private(set) var value: Double
    init(_ initial: Double) { self.value = initial }
    func set(_ newValue: Double) { self.value = newValue }
}

private final class DeepSeekTestSyncDoubleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Double
    init(_ initial: Double) { self.storage = initial }
    var value: Double {
        self.lock.withLock { self.storage }
    }

    func set(_ newValue: Double) { self.lock.withLock { self.storage = newValue } }
}

private actor DeepSeekTestInteractionContextBox {
    private(set) var values: [ProviderInteraction] = []
    func record(_ context: ProviderInteraction) { self.values.append(context) }
}

private actor DeepSeekOlderPairConcurrencyTracker {
    private var current = 0
    private(set) var maxConcurrent = 0
    private(set) var totalStarts = 0
    private var predecessorDrained = false
    private(set) var successorStartedAfterDrain = true

    func enterOlderPair(window _: DeepSeekUsageWindow) -> Bool {
        self.totalStarts += 1
        let isFirst = self.totalStarts == 1
        if !isFirst, !self.predecessorDrained {
            self.successorStartedAfterDrain = false
        }
        self.current += 1
        self.maxConcurrent = max(self.maxConcurrent, self.current)
        return isFirst
    }

    func exitOlderPair(markPredecessorDrained: Bool) {
        if markPredecessorDrained {
            self.predecessorDrained = true
        }
        self.current = max(0, self.current - 1)
    }
}

private actor DeepSeekMutableStatusTransport: ProviderHTTPTransport {
    let shouldFailChunk1: DeepSeekTestFlagBox
    let plan: DeepSeekHistoryPlan
    let failureStatusCode: Int
    let base: DeepSeekTestScriptedTransport
    let windowFetchCounts: DeepSeekTestWindowCounterBox

    init(
        shouldFailChunk1: DeepSeekTestFlagBox,
        plan: DeepSeekHistoryPlan,
        failureStatusCode: Int = 503,
        base: DeepSeekTestScriptedTransport,
        windowFetchCounts: DeepSeekTestWindowCounterBox)
    {
        self.shouldFailChunk1 = shouldFailChunk1
        self.plan = plan
        self.failureStatusCode = failureStatusCode
        self.base = base
        self.windowFetchCounts = windowFetchCounts
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let items = try DeepSeekLongHistoryTests.query(request)
        let start = items["start"].flatMap(Int.init) ?? 0
        let end = items["end"].flatMap(Int.init) ?? 0
        if url.path.hasSuffix("/by_api_key/amount"),
           let window = self.plan.chunks.first(where: { $0.startSeconds == start && $0.endSeconds == end })
        {
            await self.windowFetchCounts.increment(window)
        }
        let chunk1 = self.plan.chunks[1]
        if start == chunk1.startSeconds, end == chunk1.endSeconds, await self.shouldFailChunk1.value {
            return try (
                Data(),
                #require(HTTPURLResponse(
                    url: url,
                    statusCode: self.failureStatusCode,
                    httpVersion: nil,
                    headerFields: nil)))
        }
        return try await self.base.data(for: request)
    }
}
