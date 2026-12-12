import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
@Suite(.serialized)
struct UsageStoreCodexCostCatchUpTests {
    @Test(arguments: [CodexCurrentWindowFixture.Kind.historical, .unresolved], ["normal", "low-power", "thermal"])
    func `cached native readiness is checked before the first duty-cycle or resource-pause sleep`(
        _ kind: CodexCurrentWindowFixture.Kind, resource: String) async throws
    {
        let fixture = try CodexCurrentWindowFixture(kind: kind)
        defer { fixture.base.remove() }
        let store = try Self.makeStore(suite: "native-pre-sleep")
        defer { store.cancelCodexCostCatchUp() }
        store.settings.costUsageHistoryDays = 1
        store.settings.backgroundWorkLowPowerModePreference = .off
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, resource == "low-power", resource == "thermal" ? .serious : .nominal)
        }
        var advances = 0
        var sleeps = 0
        var widgets: [WidgetSnapshot] = []
        store._test_widgetSnapshotSaveOverride = { widgets.append($0) }
        store._setSnapshotForTesting(
            UsageSnapshot(primary: nil, secondary: nil, updatedAt: fixture.base.now), provider: .codex)
        store._test_codexCostCatchUpStatusOverride = { _ in
            await CostUsageFetcher(scannerOptions: fixture.base.options).codexScanCatchUpStatus()
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, days in
            #expect(days == 1)
            return await fixture.strictSnapshot().map { ($0.snapshot, $0.lastRefreshAt, $0.staleSnapshotUpdatedAt) }
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advances += 1
            return .init(pending: false, progressKey: "unexpected-scan")
        }
        store._test_codexCostCatchUpSleepOverride = { delay in
            sleeps += 1
            #expect(delay == (resource == "normal" ? 0 : CodexCostCatchUpPolicy.constrainedRetryDelay))
            #expect(advances == 0)
            if resource != "normal" {
                #expect(store.codexCostCatchUpActivity?.phase == .paused)
                #expect(store.codexCostCatchUpActivity?.pauseReason == (resource == "thermal" ? .thermal : .lowPower))
            }
            if kind == .historical {
                #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == 52)
                #expect(store.tokenSnapshot(for: .codex)?.updatedAt == fixture.base.now)
                #expect(store.lastTokenFetchAt[.codex] == fixture.base.now)
            } else {
                #expect(store.tokenSnapshot(for: .codex) == nil)
                #expect(store.lastTokenFetchAt[.codex] == nil)
            }
            throw CancellationError()
        }

        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value

        #expect(sleeps == 1)
        #expect(advances == 0)
        if kind == .historical {
            let widget = try #require(widgets.last?.entries.first { $0.provider == .codex })
            #expect(widget.tokenUsage?.last30DaysTokens == 52)
            #expect(widget.tokenUsage?.updatedAt == fixture.base.now)
        }
        store._test_widgetSnapshotSaveOverride = nil
    }

    @Test
    func `a ready native window publishes before a genuine no-progress pause`() async throws {
        let fixture = try CodexCurrentWindowFixture(kind: .incompleteCost)
        defer { fixture.base.remove() }
        let store = try Self.makeStore(suite: "native-no-progress")
        defer { store.cancelCodexCostCatchUp() }
        store.settings.costUsageHistoryDays = 1
        store.settings.backgroundWorkLowPowerModePreference = .off
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }
        let fetcher = CostUsageFetcher(scannerOptions: fixture.base.options)
        let initialStatus = await fetcher.codexScanCatchUpStatus()
        #expect(await fixture.strictSnapshot() == nil)
        var advances = 0
        var sleeps: [TimeInterval] = []
        store._test_codexCostCatchUpStatusOverride = { _ in await fetcher.codexScanCatchUpStatus() }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            await fixture.strictSnapshot().map { ($0.snapshot, $0.lastRefreshAt, $0.staleSnapshotUpdatedAt) }
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advances += 1
            var cache = CostUsageStoreAccess.read(
                cacheRoot: fixture.base.env.cacheRoot,
                home: fixture.base.env.codexStoreHome,
                calendar: fixture.base.calendar)
            cache.files[fixture.pendingURL.path]?.codexCostCacheComplete = true
            CostUsageStoreAccess.replace(
                cacheRoot: fixture.base.env.cacheRoot,
                home: fixture.base.env.codexStoreHome,
                cache: cache,
                calendar: fixture.base.calendar)
            let status = await fetcher.codexScanCatchUpStatus()
            #expect(status.pending)
            #expect(status.progressKey == initialStatus.progressKey)
            return status
        }
        store._test_codexCostCatchUpSleepOverride = { delay in sleeps.append(delay) }

        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value

        #expect(advances == 1)
        #expect(sleeps == [0])
        #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == 52)
        #expect(store.tokenSnapshot(for: .codex)?.updatedAt == fixture.base.now)
        #expect(store.codexCostCatchUpActivity?.pauseReason == .noProgress)
    }

    @Test(arguments: [0.1, 0.75])
    func `automatic discovery yields after its accumulated time or page budget`(duration: TimeInterval) async throws {
        let store = try Self.makeStore(suite: "bounded-discovery")
        defer { store.cancelCodexCostCatchUp() }
        store.settings.backgroundWorkLowPowerModePreference = .off
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }
        store._test_codexCostCatchUpStatusOverride = { _ in .init(pending: true, progressKey: "start") }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        store._test_codexCostCatchUpActiveDuration = duration
        var advances = 0
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advances += 1
            return .init(pending: true, progressKey: "page-\(advances)")
        }
        var delayed = false
        store._test_codexCostCatchUpSleepOverride = { delay in
            guard delay > 0 else { return }
            delayed = true
            #expect(advances == (duration == 0.1 ? 8 : 3))
            #expect(abs(delay - Double(advances) * duration * 999) < 0.000001)
            throw CancellationError()
        }
        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        #expect(delayed)
    }

    @Test(arguments: [false, true])
    func `accelerated work does not accumulate automatic sleep debt`(switchDuringYield: Bool) async throws {
        let store = try Self.makeStore(suite: "acceleration-debt-\(switchDuringYield)")
        defer { store.cancelCodexCostCatchUp() }
        store.settings.backgroundWorkLowPowerModePreference = .off
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }
        store._test_codexCostCatchUpStatusOverride = { _ in .init(pending: true, progressKey: "start") }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        store._test_codexCostCatchUpActiveDuration = 2
        let expectedAdvances = switchDuringYield ? 4 : 3
        var advances = 0
        var switched = false
        var delayed = false
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advances += 1
            guard advances <= expectedAdvances else { throw CancellationError() }
            if advances == 3, !switchDuringYield {
                #expect(store.codexCostCatchUpPassIsRunning)
                switched = true
                store.startCodexCostCatchUpIfNeeded(mode: .automatic)
            }
            return .init(pending: true, progressKey: "page-\(advances)")
        }
        store._test_codexCostCatchUpSleepOverride = { delay in
            if switchDuringYield, advances == 3, !switched {
                #expect(delay == 0)
                #expect(!store.codexCostCatchUpPassIsRunning)
                switched = true
                store.startCodexCostCatchUpIfNeeded(mode: .automatic)
                return
            }
            guard delay > 0 else { return }
            delayed = true
            #expect(delay == 1998)
            #expect(advances == expectedAdvances)
            throw CancellationError()
        }
        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        let original = try #require(store.codexCostCatchUpTask)
        await original.value
        await store.codexCostCatchUpTask?.value
        #expect(advances == expectedAdvances)
        #expect(delayed)
        #expect(switched)
        #expect(store.codexCostCatchUpMode == .automatic)
    }

    @Test
    func `automatic sleep uses active scan duration instead of awaited latency`() async throws {
        let store = try Self.makeStore(suite: "active-duration")
        store.settings.backgroundWorkLowPowerModePreference = .off
        var sleeps: [TimeInterval] = []
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }
        store._test_codexCostCatchUpStatusOverride = { _ in
            .init(pending: true, progressKey: "pending")
        }
        store._test_codexCostCatchUpActiveDuration = 2
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            try await Task.sleep(for: .milliseconds(20))
            return .init(pending: true, progressKey: "progressed")
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { now, _, _ in
            (Self.tokenSnapshot(cost: 1, now: now), now, nil)
        }
        store._test_codexCostCatchUpSleepOverride = { delay in
            sleeps.append(delay)
            if sleeps.count == 2 { throw CancellationError() }
        }
        store.startCodexCostCatchUpIfNeeded()
        let task = try #require(store.codexCostCatchUpTask)
        await task.value
        #expect(sleeps == [0, 1998])
    }

    @Test(arguments: [CodexCostCatchUpPowerSource.ac, .battery, .unknown])
    func `app low power mode floors automatic catch-up decisions`(source: CodexCostCatchUpPowerSource) throws {
        let store = try Self.makeStore(suite: "app-low-power-policy")
        let resources = (source, false, ProcessInfo.ThermalState.nominal)
        store.settings.backgroundWorkLowPowerModePreference = .on
        let decision = store.codexCostCatchUpDecision(
            mode: .automatic, previousActiveDuration: 0.1, resourceState: resources)
        #expect(decision.action == .runAfter(1800))
        #expect(store.codexCostCatchUpDecision(
            mode: .accelerated, previousActiveDuration: 0.1, resourceState: resources).action == .runAfter(0))
        store.settings.backgroundWorkLowPowerModePreference = .off
        #expect(store.codexCostCatchUpDecision(
            mode: .automatic, previousActiveDuration: 0.1, resourceState: resources)
            == CodexCostCatchUpPolicy().decision(for: .init(
                mode: .automatic,
                previousActiveDuration: 0.1,
                powerSource: source,
                lowPowerModeEnabled: false,
                thermalState: .nominal)))
        store.settings.backgroundWorkLowPowerModePreference = .on
        #expect(store.codexCostCatchUpDecision(
            mode: .automatic,
            previousActiveDuration: nil,
            resourceState: (.ac, false, .nominal)).action == .runAfter(1800))
        #expect(store.codexCostCatchUpDecision(
            mode: .automatic,
            previousActiveDuration: 0.1,
            resourceState: (source, true, .nominal)).action == .pause(60, .lowPower))
        #expect(store.codexCostCatchUpDecision(
            mode: .automatic,
            previousActiveDuration: 0.1,
            resourceState: (source, true, .serious)).action == .pause(60, .thermal))
    }

    @Test(arguments: [CodexCostCatchUpMode.automatic, .accelerated])
    func `app low power preference survives current window priority`(mode: CodexCostCatchUpMode) async throws {
        let store = try Self.makeStore(suite: "app-low-power-worker")
        store.settings.backgroundWorkLowPowerModePreference = .on
        var sleeps: [TimeInterval] = []
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(pending: true, progressKey: "pending")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            CostUsageFetcher.CodexScanCatchUpStatus(pending: true, progressKey: "progressed")
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        store._test_codexCostCatchUpSleepOverride = { delay in
            sleeps.append(delay)
            if sleeps.count == 2 { throw CancellationError() }
        }
        store.startCodexCostCatchUpIfNeeded(mode: mode)
        let task = try #require(store.codexCostCatchUpTask)
        await task.value
        #expect(sleeps.count == 2)
        if mode == .automatic {
            #expect(sleeps == [1800, 1800])
        } else {
            #expect(sleeps == [0, 0])
        }
    }

    @Test
    func `combined low power and thermal pressure publishes thermal pause without scanning`() async throws {
        let store = try Self.makeStore(suite: "combined-thermal-pause")
        var advanceCount = 0
        var sleepDurations: [TimeInterval] = []
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(pending: true, progressKey: "pending")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(pending: false, progressKey: "complete")
        }
        store._test_codexCostCatchUpResourceStateOverride = { (.battery, true, .serious) }
        store._test_codexCostCatchUpSleepOverride = { duration in
            sleepDurations.append(duration)
            throw CancellationError()
        }

        store.startCodexCostCatchUpIfNeeded()
        let task = try #require(store.codexCostCatchUpTask)
        await task.value

        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(store.codexCostCatchUpActivity?.pauseReason == .thermal)
        #expect(sleepDurations == [CodexCostCatchUpPolicy.constrainedRetryDelay])
        #expect(advanceCount == 0)
    }

    @Test
    func `incomplete refresh cannot replace an established same-scope snapshot`() throws {
        let store = try Self.makeStore(suite: "retains-established")
        store.publishTokenSnapshot(Self.tokenSnapshot(cost: 3, now: Date()), for: .codex)
        let establishedRevision = store.tokenSnapshotPublicationRevision(for: .codex)

        store.publishTokenSnapshot(
            Self.tokenSnapshot(
                cost: 9,
                now: Date().addingTimeInterval(1),
                historyCoverageIsEstablished: false),
            for: .codex)

        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 3)
        #expect(store.tokenSnapshot(for: .codex)?.historyCoverageIsEstablished == true)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == establishedRevision)

        store.publishTokenSnapshot(
            Self.tokenSnapshot(cost: 4, now: Date().addingTimeInterval(2)),
            for: .codex)

        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 4)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == establishedRevision + 1)
    }

    @Test
    func `incomplete refresh does not retain an established snapshot from another scope`() throws {
        let store = try Self.makeStore(suite: "scope-change")
        store.publishTokenSnapshot(Self.tokenSnapshot(cost: 3, now: Date()), for: .codex)

        store.settings.costUsageHistoryDays = 7
        store.publishTokenSnapshot(
            Self.tokenSnapshot(
                cost: 9,
                now: Date().addingTimeInterval(1),
                historyCoverageIsEstablished: false),
            for: .codex)

        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 9)
        #expect(store.tokenSnapshot(for: .codex)?.historyCoverageIsEstablished == false)
    }

    @Test
    func `bounded catch-up republishes current window before historical completion`() async throws {
        let store = try Self.makeStore(suite: "publishes-final")
        var snapshotLoadCount = 0
        var advanceCount = 0
        var sleepDurations: [TimeInterval] = []
        store._test_codexCostCatchUpActiveDuration = 2
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            snapshotLoadCount += 1
            return Self.tokenSnapshot(cost: Double(snapshotLoadCount), now: now)
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { now, _, _ in
            let cost = advanceCount == 2 ? 1 : Double(2 + advanceCount * 2)
            return (Self.tokenSnapshot(cost: cost, now: now), now, nil)
        }
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(
                pending: advanceCount < 2,
                progressKey: "status-\(advanceCount)")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: advanceCount < 2,
                progressKey: "advance-\(advanceCount)")
        }
        store._test_codexCostCatchUpSleepOverride = { duration in
            sleepDurations.append(duration)
            if advanceCount == 1 {
                #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 4)
            }
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        await store.refreshTokenUsage(.codex, force: true)
        await Self.waitUntil { store.codexCostCatchUpTask == nil }

        #expect(advanceCount == 2)
        #expect(snapshotLoadCount == 1)
        #expect(sleepDurations == [0, 1998])
        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 1)
        #expect(store.tokenError(for: .codex) == nil)
    }

    @Test
    func `catch-up stops after one bounded pass that makes no progress`() async throws {
        let store = try Self.makeStore(suite: "no-progress")
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        var snapshotLoadCount = 0
        var advanceCount = 0
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            snapshotLoadCount += 1
            return Self.tokenSnapshot(cost: 1, now: now)
        }
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpSleepOverride = { _ in
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        await store.refreshTokenUsage(.codex, force: true)
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil && advanceCount == 1
        }

        #expect(advanceCount == 1)
        #expect(snapshotLoadCount == 1)
        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 1)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == 1)
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(store.codexCostCatchUpActivity?.pauseReason == .noProgress)
    }

    @Test(arguments: [false, true])
    func `an observation-driven refresh does not resume a terminal catch-up pause`(throwsError: Bool) async throws {
        let store = try Self.makeStore(suite: "terminal-pause-refresh-\(throwsError)")
        defer { store.cancelCodexCostCatchUp() }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        var statusLoadCount = 0
        var advanceCount = 0
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            Self.tokenSnapshot(cost: 1, now: now)
        }
        store._test_codexCostCatchUpStatusOverride = { _ in
            statusLoadCount += 1
            return .init(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            if throwsError {
                throw NSError(domain: "SyntheticCatchUp", code: 1)
            }
            return .init(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpSleepOverride = { _ in await Task.yield() }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        await store.refreshTokenUsage(.codex, force: true)
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil && advanceCount == 1
        }
        #expect(store.codexCostCatchUpActivity?.phase == .paused)

        store.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)

        #expect(store.codexCostCatchUpTask == nil)
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(advanceCount == 1)
        #expect(statusLoadCount == 1)

        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            store.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)
        }
        #expect(store.codexCostCatchUpTask != nil)
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil && advanceCount == 2
        }
        #expect(statusLoadCount == 2)
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
    }

    @Test(arguments: [false, true])
    func `an observation-driven refresh resumes a resource-limited catch-up pause`(thermal: Bool) async throws {
        let store = try Self.makeStore(suite: "resource-pause-refresh")
        defer { store.cancelCodexCostCatchUp() }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        store._test_codexCostCatchUpStatusOverride = { _ in
            .init(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, !thermal, thermal ? .serious : .nominal)
        }
        var sleeps = 0
        store._test_codexCostCatchUpSleepOverride = { delay in
            guard delay > 0 else { return }
            sleeps += 1
            #expect(store.codexCostCatchUpActivity?.pauseReason == (thermal ? .thermal : .lowPower))
            throw CancellationError()
        }

        store.startCodexCostCatchUpIfNeeded()
        await Self.waitUntil { store.codexCostCatchUpTask == nil }
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(store.codexCostCatchUpActivity?.pauseReason == (thermal ? .thermal : .lowPower))

        store.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)

        #expect(store.codexCostCatchUpTask != nil)
        await Self.waitUntil { store.codexCostCatchUpTask == nil }
        #expect(sleeps == 2)
        #expect(store.codexCostCatchUpActivity?.pauseReason == (thermal ? .thermal : .lowPower))
    }

    @Test(arguments: [false, true])
    func `terminal pauses discard a refresh queued during the pass`(throwsError: Bool) async throws {
        let store = try Self.makeStore(suite: "terminal-queued-restart-\(throwsError)")
        defer { store.cancelCodexCostCatchUp() }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in nil }
        var statusLoadCount = 0
        var advanceCount = 0
        store._test_codexCostCatchUpStatusOverride = { _ in
            statusLoadCount += 1
            return .init(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpAdvanceOverride = { [weak store] _, _, _ in
            advanceCount += 1
            if advanceCount == 1 {
                store?.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)
                #expect(store?.codexCostCatchUpRestartRequested == true)
            }
            if throwsError {
                throw NSError(domain: "SyntheticCatchUp", code: 1)
            }
            return .init(pending: true, progressKey: "unchanged")
        }
        store._test_codexCostCatchUpSleepOverride = { _ in await Task.yield() }
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }

        store.startCodexCostCatchUpIfNeeded()
        await Self.waitUntil { store.codexCostCatchUpTask == nil }

        #expect(statusLoadCount == 1)
        #expect(advanceCount == 1)
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(!store.codexCostCatchUpRestartRequested)

        store.startCodexCostCatchUpIfNeeded()
        await Self.waitUntil { store.codexCostCatchUpTask == nil }
        #expect(statusLoadCount == 2)
        #expect(advanceCount == 2)
    }

    @Test
    func `catch-up stops when bounded progress revisits an earlier semantic state`() async throws {
        let store = try Self.makeStore(suite: "cyclic-progress")
        let progressKeys = ["validation-1", "validation-2", "validation-0"]
        var advanceCount = 0
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(
                pending: true,
                progressKey: "validation-0")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: true,
                progressKey: progressKeys[min(advanceCount - 1, progressKeys.count - 1)])
        }
        store._test_codexCostCatchUpSleepOverride = { _ in
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil
        }

        #expect(advanceCount == 3)
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(store.codexCostCatchUpActivity?.pauseReason == .noProgress)
    }

    @Test
    func `catch-up continues when existing complete file backlog advances`() async throws {
        let store = try Self.makeStore(suite: "existing-complete-backlog")
        let first = CostUsageScanner.makeFileUsage(
            mtimeUnixMs: 1,
            size: 125,
            days: [:],
            parsedBytes: 125,
            codexScanFileId: "1:1",
            codexScanComplete: true)
        let second = CostUsageScanner.makeFileUsage(
            mtimeUnixMs: 1,
            size: 125,
            days: [:],
            parsedBytes: 125,
            codexScanFileId: "2:2",
            codexScanComplete: true)
        let files = [
            "/sessions/first.jsonl": first,
            "/sessions/second.jsonl": second,
        ]
        var caches = [CostUsageCache(), CostUsageCache(), CostUsageCache()]
        caches[0].codexScanCompletedFiles = 0
        caches[1].codexScanCompletedFiles = 1
        caches[2].codexScanCompletedFiles = 2
        let keys = caches.map {
            CostUsageFetcher.codexScanProgressKey(cache: $0, scopedFiles: files)
        }
        var statusLoadCount = 0
        var advanceCount = 0
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            Self.tokenSnapshot(cost: 1, now: now)
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { now, _, _ in
            guard advanceCount == 2 else { return nil }
            return (Self.tokenSnapshot(cost: 1, now: now), now, nil)
        }
        store._test_codexCostCatchUpStatusOverride = { _ in
            statusLoadCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: statusLoadCount == 1,
                progressKey: statusLoadCount == 1 ? keys[0] : keys[2])
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: advanceCount < 2,
                progressKey: keys[advanceCount])
        }
        store._test_codexCostCatchUpSleepOverride = { _ in
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil
        }

        #expect(Set(keys).count == 3)
        #expect(advanceCount == 2)
        #expect(store.codexCostCatchUpActivity?.phase == .complete)
    }

    @Test
    func `a same-mode refresh queues a worker after the completing task`() async throws {
        let store = try Self.makeStore(suite: "same-mode-restart")
        var statusLoadCount = 0
        var advanceCount = 0
        store._test_cachedCodexTokenSnapshotLoaderOverride = { now, _, _ in
            guard advanceCount > 0 else { return nil }
            return (Self.tokenSnapshot(cost: 1, now: now), now, nil)
        }
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            Self.tokenSnapshot(cost: 1, now: now)
        }
        store._test_codexCostCatchUpStatusOverride = { _ in
            statusLoadCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: statusLoadCount == 2,
                progressKey: "status-\(statusLoadCount)")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: false,
                progressKey: "complete")
        }
        store._test_codexCostCatchUpSleepOverride = { _ in
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        store.startCodexCostCatchUpIfNeeded()
        store.startCodexCostCatchUpIfNeeded()
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil && statusLoadCount == 3
        }

        #expect(statusLoadCount == 3)
        #expect(advanceCount == 1)
        #expect(store.codexCostCatchUpActivity?.phase == .complete)
    }

    @Test
    func `accelerated catch-up runs without an inter-pass delay and publishes progress`() async throws {
        let store = try Self.makeStore(suite: "accelerated")
        var statusLoadCount = 0
        var didAdvance = false
        store._test_cachedCodexTokenSnapshotLoaderOverride = { now, _, _ in
            guard didAdvance else { return nil }
            return (Self.tokenSnapshot(cost: 1, now: now), now, nil)
        }
        var sleepDurations: [TimeInterval] = []
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            Self.tokenSnapshot(cost: 1, now: now)
        }
        store._test_codexCostCatchUpStatusOverride = { _ in
            statusLoadCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: statusLoadCount == 1,
                progressKey: "status-\(statusLoadCount)",
                processedBytes: statusLoadCount == 1 ? 25 : 100,
                totalBytes: 100,
                completedFiles: statusLoadCount == 1 ? 0 : 1,
                totalFiles: 1)
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            didAdvance = true
            return CostUsageFetcher.CodexScanCatchUpStatus(
                pending: false,
                progressKey: "complete",
                processedBytes: 100,
                totalBytes: 100,
                completedFiles: 1,
                totalFiles: 1)
        }
        store._test_codexCostCatchUpSleepOverride = { duration in
            sleepDurations.append(duration)
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.battery, true, .serious)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil
        }

        #expect(sleepDurations.first == 0)
        #expect(store.codexCostCatchUpActivity?.phase == .complete)
        #expect(store.codexCostCatchUpActivity?.mode == .accelerated)
        #expect(store.codexCostCatchUpActivity?.fractionCompleted == 1)
    }

    @Test
    func `stop during an idle delay preserves progress without starting a pass`() async throws {
        let store = try Self.makeStore(suite: "stop-idle")
        var advanceCount = 0
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(
                pending: true,
                progressKey: "partial",
                processedBytes: 50,
                totalBytes: 100)
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanceCount += 1
            return CostUsageFetcher.CodexScanCatchUpStatus(pending: false, progressKey: "unexpected")
        }
        store._test_codexCostCatchUpSleepOverride = { _ in
            store.stopCodexCostCatchUp()
            await Task.yield()
        }
        store._test_codexCostCatchUpResourceStateOverride = {
            (.ac, false, .nominal)
        }

        store.startCodexCostCatchUpIfNeeded()
        await Self.waitUntil {
            store.codexCostCatchUpTask == nil
        }

        #expect(advanceCount == 0)
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        #expect(store.codexCostCatchUpActivity?.pauseReason == .user)
        #expect(store.codexCostCatchUpActivity?.fractionCompleted == 0.5)

        store.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)
        #expect(store.codexCostCatchUpTask == nil)
        #expect(store.codexCostCatchUpActivity?.pauseReason == .user)
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            store.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)
        }
        #expect(store.codexCostCatchUpTask != nil)
        store.cancelCodexCostCatchUp()
    }

    @Test
    func `stopping an active pass clears a queued restart`() throws {
        let store = try Self.makeStore(suite: "stop-clears-restart")
        store.codexCostCatchUpTask = Task {}
        store.codexCostCatchUpPassIsRunning = true
        store.codexCostCatchUpRestartRequested = true

        store.stopCodexCostCatchUp()
        ProviderInteractionContext.$current.withValue(.userInitiated) {
            store.startCodexCostCatchUpIfNeeded(afterRefreshing: .codex)
        }

        #expect(store.codexCostCatchUpStopRequested)
        #expect(!store.codexCostCatchUpRestartRequested)
        store.cancelCodexCostCatchUp()
    }

    private static func makeStore(suite: String) throws -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "UsageStoreCodexCostCatchUpTests-\(suite)",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { false }))
        settings.costUsageEnabled = true
        settings.costUsageHistoryDays = 30
        let metadata = try #require(ProviderRegistry.shared.metadata[.codex])
        settings.setProviderEnabled(provider: .codex, metadata: metadata, enabled: true)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store._test_cachedCodexTokenSnapshotLoaderOverride = { now, _, _ in
            (Self.tokenSnapshot(cost: 1, now: now), now, nil)
        }
        return store
    }

    private static func tokenSnapshot(
        cost: Double,
        now: Date,
        historyCoverageIsEstablished: Bool = true) -> CostUsageTokenSnapshot
    {
        CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: cost,
            last30DaysTokens: 10,
            last30DaysCostUSD: cost,
            historyCoverageIsEstablished: historyCoverageIsEstablished,
            daily: [CostUsageDailyReport.Entry(
                date: "2026-07-30",
                inputTokens: 4,
                outputTokens: 6,
                totalTokens: 10,
                costUSD: cost,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            updatedAt: now)
    }

    private static func waitUntil(
        _ condition: @escaping @MainActor () -> Bool) async
    {
        for _ in 0..<1000 {
            if condition() {
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        Issue.record("Timed out waiting for Codex cost catch-up task")
    }
}

extension UsageStoreCodexCostCatchUpTests {
    @Test
    func `settled fork gap replaces an established same-scope snapshot`() throws {
        let store = try Self.makeStore(suite: "settled-fork-gap")
        store.publishTokenSnapshot(Self.tokenSnapshot(cost: 3, now: Date()), for: .codex)
        let establishedRevision = store.tokenSnapshotPublicationRevision(for: .codex)
        let measured = Self.tokenSnapshot(cost: 9, now: Date().addingTimeInterval(1))
        let marker = CostUsageDailyReport.Entry(
            date: "2026-07-29",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: nil,
            costUSD: nil,
            modelsUsed: nil,
            modelBreakdowns: nil,
            unmeteredRequestCount: 1)
        var settled = CostUsageTokenSnapshot(
            sessionTokens: measured.sessionTokens,
            sessionCostUSD: measured.sessionCostUSD,
            last30DaysTokens: measured.last30DaysTokens,
            last30DaysCostUSD: measured.last30DaysCostUSD,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: [marker] + measured.daily,
            updatedAt: measured.updatedAt)
        settled.hasSettledMissingParentGap = true

        store.publishTokenSnapshot(settled, for: .codex)

        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 9)
        #expect(store.tokenSnapshot(for: .codex)?.historyScanIsPartial == true)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == establishedRevision + 1)
    }

    @Test
    func `pending refresh keeps a published settled fork gap`() throws {
        let store = try Self.makeStore(suite: "settled-fork-gap-retained")
        let measured = Self.tokenSnapshot(cost: 9, now: Date())
        var settled = CostUsageTokenSnapshot(
            sessionTokens: measured.sessionTokens,
            sessionCostUSD: measured.sessionCostUSD,
            last30DaysTokens: measured.last30DaysTokens,
            last30DaysCostUSD: measured.last30DaysCostUSD,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: measured.daily,
            updatedAt: measured.updatedAt)
        settled.hasSettledMissingParentGap = true
        store.publishTokenSnapshot(settled, for: .codex)
        let settledRevision = store.tokenSnapshotPublicationRevision(for: .codex)
        let older = Self.tokenSnapshot(cost: 7, now: Date().addingTimeInterval(1))
        let stale = CostUsageTokenSnapshot(
            sessionTokens: older.sessionTokens,
            sessionCostUSD: older.sessionCostUSD,
            last30DaysTokens: older.last30DaysTokens,
            last30DaysCostUSD: older.last30DaysCostUSD,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: older.daily,
            updatedAt: older.updatedAt)

        store.publishTokenSnapshot(stale, for: .codex)

        #expect(store.tokenSnapshot(for: .codex)?.last30DaysCostUSD == 9)
        #expect(store.tokenSnapshot(for: .codex)?.hasSettledMissingParentGap == true)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == settledRevision)
    }

    @Test
    func `empty settled fork gap publishes a zero lower bound`() throws {
        let store = try Self.makeStore(suite: "settled-fork-gap-empty")
        var empty = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: [],
            updatedAt: Date())
        empty.hasSettledMissingParentGap = true
        #expect(try !store.regularTokenSnapshotIsConfirmedEmpty(empty, for: .codex))
    }
}
