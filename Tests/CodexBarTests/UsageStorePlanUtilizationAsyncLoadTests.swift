import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct UsageStorePlanUtilizationAsyncLoadTests {
    @MainActor
    @Test
    func `retired history backfill preserves its waiting replacement`() async throws {
        let suite = "UsageStorePlanUtilizationAsyncLoad-backfill-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suite)
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            planUtilizationHistoryStore: historyStore,
            startupBehavior: .testing,
            environmentBase: [:],
            planUtilizationHistoryLoadGateForTesting: gate)
        defer {
            store._test_codexPlanHistoryBackfillWillRecord = nil
            store._cancelPlanUtilizationHistoryLoadForTesting()
            store.cancelCodexPlanHistoryBackfill()
        }
        let capturedAt = Date()
        store.snapshots[.codex] = UsageSnapshot(
            primary: RateWindow(usedPercent: 42, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: capturedAt)
        let entered = PlanUtilizationHistoryLoadGate()
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            entered.cancel()
        }
        defer { timeout.cancel() }
        store._test_codexPlanHistoryBackfillWillRecord = { entered.open() }
        store.scheduleCodexPlanHistoryBackfill(minimumSnapshotUpdatedAt: capturedAt)
        guard await entered.wait() else {
            Issue.record("History backfill did not reach recording")
            let task = store.codexPlanHistoryBackfillTask
            store._cancelPlanUtilizationHistoryLoadForTesting()
            store.cancelCodexPlanHistoryBackfill()
            await task?.value
            return
        }
        let first = try #require(store.codexPlanHistoryBackfillTask)
        store.scheduleCodexPlanHistoryBackfill(minimumSnapshotUpdatedAt: capturedAt.addingTimeInterval(3600))
        let replacement = try #require(store.codexPlanHistoryBackfillTask)
        gate.open()
        await first.value

        #expect(store.codexPlanHistoryBackfillTask == replacement)
        store.cancelCodexPlanHistoryBackfill()
        #expect(replacement.isCancelled)
        replacement.cancel()
        await replacement.value
        #expect(store.codexPlanHistoryBackfillTask == nil)
    }

    @MainActor
    @Test
    func `cancelled backfill clears its own handle when no snapshot arrived`() async throws {
        let settings = testSettingsStore(suiteName: "backfill-cancel", userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store.scheduleCodexPlanHistoryBackfill(minimumSnapshotUpdatedAt: .distantFuture)
        let task = try #require(store.codexPlanHistoryBackfillTask)
        task.cancel()
        await task.value
        #expect(store.codexPlanHistoryBackfillTask == nil)
    }

    @MainActor
    @Test
    func `testing startup without an injected history store skips disk loading`() {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-default-test-\(UUID().uuidString)"
        let store = Self.makeStore(suiteName: suiteName)

        #expect(store.planUtilizationHistoryLoadTask == nil)
        #expect(store.planUtilizationHistoryLoaded == true)
        #expect(store.planUtilizationHistory.isEmpty)
        #expect(store.planUtilizationHistoryStore.directoryURL == nil)
    }

    @MainActor
    @Test
    func `testing startup without an explicit gate skips background load`() {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-testing-\(UUID().uuidString)"
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        historyStore.save([.codex: PlanUtilizationHistoryBuckets(
            preferredAccountKey: nil,
            unscoped: [planSeries(
                name: .session,
                windowMinutes: 300,
                entries: [planEntry(at: Date(timeIntervalSince1970: 1_700_000_000), usedPercent: 42)])],
            accounts: [:])])
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore)

        #expect(store.planUtilizationHistoryLoadTask == nil)
        #expect(store.planUtilizationHistoryLoaded)
        #expect(store.planUtilizationHistory.isEmpty)
    }

    @MainActor
    @Test
    func `init returns before disk load completes`() {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-init-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: false)
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        defer { store._cancelPlanUtilizationHistoryLoadForTesting() }

        // The gate is still closed, so the background load has not run.
        #expect(store.planUtilizationHistory.isEmpty)
        #expect(store.planUtilizationHistoryLoaded == false)
        #expect(gate.isOpen == false)
    }

    @MainActor
    @Test
    func `gate release publishes loaded history and bumps revision once`() async {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-release-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        let codexSeries = planSeries(
            name: .session,
            windowMinutes: 300,
            entries: [planEntry(at: Date(timeIntervalSince1970: 1_700_000_000), usedPercent: 42)])
        let buckets = PlanUtilizationHistoryBuckets(
            preferredAccountKey: nil,
            unscoped: [codexSeries],
            accounts: [:])
        historyStore.save([.codex: buckets])
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        defer { store._cancelPlanUtilizationHistoryLoadForTesting() }

        let revisionBeforeOpen = store.planUtilizationHistoryRevision
        gate.open()
        await store._waitForPlanUtilizationHistoryLoadForTesting()

        #expect(store.planUtilizationHistoryLoaded == true)
        #expect(store.planUtilizationHistory[.codex]?.unscoped.first?.name == .session)
        // Revision must increment by exactly one when the load completes.
        #expect(store.planUtilizationHistoryRevision == revisionBeforeOpen + 1)
    }

    @MainActor
    @Test
    func `sync menu accessor returns empty stub while loading`() {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-menuGate-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        // Pre-populate disk so a loaded store would return real history.
        let series = planSeries(
            name: .weekly,
            windowMinutes: 10080,
            entries: [planEntry(at: Date(timeIntervalSince1970: 1_700_000_000), usedPercent: 88)])
        historyStore.save([.claude: PlanUtilizationHistoryBuckets(
            preferredAccountKey: nil,
            unscoped: [series],
            accounts: [:])])
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        defer { store._cancelPlanUtilizationHistoryLoadForTesting() }

        let selection = store.planUtilizationHistorySelection(for: .claude)
        #expect(selection.accountKey == nil)
        #expect(selection.histories.isEmpty)
        #expect(store.planUtilizationHistory[.claude]?.preferredAccountKey == nil)
    }

    @MainActor
    @Test
    func `empty directory loads to empty dictionary without error`() async {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-empty-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        defer { store._cancelPlanUtilizationHistoryLoadForTesting() }

        gate.open()
        await store._waitForPlanUtilizationHistoryLoadForTesting()

        #expect(store.planUtilizationHistory.isEmpty)
        #expect(store.planUtilizationHistoryLoaded == true)
    }

    @MainActor
    @Test
    func `corrupt file loads best-effort empty`() async throws {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-corrupt-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        // Write a file that does not parse as the expected schema.
        let directoryURL = try #require(historyStore.directoryURL)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let badURL = directoryURL.appendingPathComponent("codex.json")
        try? Data("{not valid json".utf8).write(to: badURL)
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        defer { store._cancelPlanUtilizationHistoryLoadForTesting() }

        gate.open()
        await store._waitForPlanUtilizationHistoryLoadForTesting()

        // Best-effort empty: no panic, no providers populated, loaded flag set.
        #expect(store.planUtilizationHistory.isEmpty)
        #expect(store.planUtilizationHistoryLoaded == true)
    }

    @MainActor
    @Test
    func `multi-provider multi-account ownership preserved after load`() async {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-multi-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        let codexSession = planSeries(
            name: .session,
            windowMinutes: 300,
            entries: [planEntry(at: Date(timeIntervalSince1970: 1_700_000_000), usedPercent: 31)])
        let claudeWeekly = planSeries(
            name: .weekly,
            windowMinutes: 10080,
            entries: [planEntry(at: Date(timeIntervalSince1970: 1_700_000_001), usedPercent: 65)])
        let accountKey = "hashed-account-key"
        let buckets = PlanUtilizationHistoryBuckets(
            preferredAccountKey: accountKey,
            unscoped: [],
            accounts: [accountKey: [codexSession, claudeWeekly]])
        historyStore.save([.codex: buckets, .claude: buckets])
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        defer { store._cancelPlanUtilizationHistoryLoadForTesting() }

        gate.open()
        await store._waitForPlanUtilizationHistoryLoadForTesting()

        #expect(store.planUtilizationHistory[.codex]?.accounts[accountKey]?.count == 2)
        #expect(store.planUtilizationHistory[.claude]?.accounts[accountKey]?.count == 2)
        #expect(store.planUtilizationHistory[.codex]?.preferredAccountKey == accountKey)
    }

    @MainActor
    @Test
    func `record waits for disk load then merges and persists history`() async {
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-record-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        let oldCapture = Date(timeIntervalSince1970: 1_700_000_000)
        let newCapture = oldCapture.addingTimeInterval(3700)
        historyStore.save([.claude: PlanUtilizationHistoryBuckets(
            preferredAccountKey: nil,
            unscoped: [planSeries(
                name: .session,
                windowMinutes: 300,
                entries: [planEntry(at: oldCapture, usedPercent: 20)])],
            accounts: [:])])
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 42,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondary: nil,
            updatedAt: newCapture,
            identity: nil)

        var recordStarted = false
        var recordCompleted = false
        let recordTask = Task { @MainActor in
            recordStarted = true
            await store.recordPlanUtilizationHistorySample(
                provider: .claude,
                snapshot: snapshot,
                now: newCapture)
            recordCompleted = true
        }
        for _ in 0..<1000 where !recordStarted {
            await Task.yield()
        }
        #expect(recordStarted)
        #expect(!recordCompleted)
        #expect(store.planUtilizationHistory.isEmpty)

        gate.open()
        await store._waitForPlanUtilizationHistoryLoadForTesting()
        await recordTask.value

        let inMemory = findSeries(
            store.planUtilizationHistory[.claude]?.unscoped ?? [],
            name: .session,
            windowMinutes: 300)
        var persisted: PlanUtilizationSeriesHistory?
        for _ in 0..<100 {
            persisted = findSeries(
                historyStore.load()[.claude]?.unscoped ?? [],
                name: .session,
                windowMinutes: 300)
            if persisted == inMemory { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(inMemory?.entries.map(\.capturedAt) == [oldCapture, newCapture])
        #expect(inMemory?.entries.map(\.usedPercent) == [20, 42])
        #expect(persisted == inMemory)
    }

    @MainActor
    @Test
    func `cancel before load wait is registered still drains the task`() async throws {
        // Cancel immediately after init, intentionally without yielding. The
        // cancellation state must remain visible when the load task later
        // reaches `wait()`; otherwise the wakeup can be lost and the task leaks.
        let suiteName = "UsageStorePlanUtilizationAsyncLoad-cancel-\(UUID().uuidString)"
        let gate = PlanUtilizationHistoryLoadGate()
        let historyStore = testPlanUtilizationHistoryStore(suiteName: suiteName, reset: true)
        let store = Self.makeStore(suiteName: suiteName, historyStore: historyStore, gate: gate)

        let loadTask = try #require(store.planUtilizationHistoryLoadTask)
        store._cancelPlanUtilizationHistoryLoadForTesting()
        await loadTask.value

        #expect(gate.isCancelled == true)
        #expect(store.planUtilizationHistoryLoaded == true)
        #expect(store.planUtilizationHistory.isEmpty)
        gate.open()
        #expect(gate.isOpen == false)
    }

    // MARK: - Helpers

    @MainActor
    private static func makeStore(
        suiteName: String,
        historyStore: PlanUtilizationHistoryStore? = nil,
        gate: PlanUtilizationHistoryLoadGate? = nil) -> UsageStore
    {
        UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: testSettingsStore(suiteName: suiteName, userDefaults: InMemoryUserDefaults()),
            planUtilizationHistoryStore: historyStore,
            startupBehavior: .testing,
            planUtilizationHistoryLoadGateForTesting: gate)
    }
}
