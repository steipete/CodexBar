import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

/// Covers the timer plumbing added on top of the pure `AdaptiveRefreshPolicy` (see
/// `AdaptiveRefreshPolicyTests`): how `UsageStore.startTimer()` wires live signals into the
/// policy, and how manual/fixed/adaptive modes drive (or don't drive) `refresh()` over time.
@MainActor
struct AdaptiveRefreshTimerTests {
    @Test
    func `timer fixture seeds disabled providers without enabling web access`() throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-fixture-state", frequency: .oneMinute)
        let metadata = ProviderRegistry.shared.metadata
        for provider in UsageProvider.allCases where metadata[provider] != nil {
            let entry = try #require(settings.configSnapshot.providerConfig(for: provider.instanceID))
            #expect(entry.enabled == false)
        }
        #expect(settings.enabledProvidersOrdered(metadataByProvider: metadata).isEmpty)
        #expect(settings.refreshFrequency == .oneMinute)
        #expect(settings.providerDetectionCompleted)
        #expect(settings.backgroundWorkLowPowerModePreference == .off)
        #expect(!settings.openAIWebAccessEnabled)
    }

    @Test
    func `launch with no menu history begins at thirty minutes`() {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-launch", frequency: .adaptive)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)

        #expect(store.lastMenuOpenAt == nil)
        let decision = UsageStore.adaptiveRefreshDecision(
            now: Date(),
            lastMenuOpenAt: store.lastMenuOpenAt,
            lowPowerModeEnabled: false,
            thermalState: .nominal)
        #expect(decision.reason == .longIdle)
        #expect(decision.delay == .seconds(30 * 60))
    }

    @Test
    func `menu-open signal changes the next adaptive decision`() {
        let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

        let beforeOpen = UsageStore.adaptiveRefreshDecision(
            now: now, lastMenuOpenAt: nil, lowPowerModeEnabled: false, thermalState: .nominal)
        #expect(beforeOpen.reason == .longIdle)

        let afterOpen = UsageStore.adaptiveRefreshDecision(
            now: now, lastMenuOpenAt: now, lowPowerModeEnabled: false, thermalState: .nominal)
        #expect(afterOpen.reason == .recentInteraction)
    }

    @Test
    func `menu open advances a long idle timer during refresh without postponing an earlier tick`() async throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-advance", frequency: .adaptive)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        store.restartTimerWithSleepOverrideForTesting(.seconds(10))
        try await Self.waitUntil { store.adaptiveRefreshScheduledAt != nil }

        let longIdleSchedule = try #require(store.adaptiveRefreshScheduledAt)
        let now = Date()
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 50,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(30),
                    resetDescription: nil),
                secondary: nil,
                updatedAt: now,
                identity: nil),
            provider: .codex)
        store.scheduleResetBoundaryRefreshIfNeeded(normalRefreshInterval: 30 * 60, now: now)
        defer { store.cancelResetBoundaryRefresh() }
        let resetBoundarySchedule = try #require(store.scheduledResetBoundaryRefreshAt)

        store.isRefreshing = true
        defer { store.isRefreshing = false }
        store.noteMenuOpened()
        try await Self.waitUntil {
            guard let scheduledAt = store.adaptiveRefreshScheduledAt else { return false }
            return scheduledAt < longIdleSchedule
        }
        let interactionSchedule = try #require(store.adaptiveRefreshScheduledAt)
        #expect(store.isRefreshing)
        #expect(store.scheduledResetBoundaryRefreshAt == resetBoundarySchedule)

        store.noteMenuOpened(at: Date().addingTimeInterval(30))
        #expect(store.adaptiveRefreshScheduledAt == interactionSchedule)
    }

    @Test
    func `coding activity advances a long idle timer without postponing an earlier tick`() async throws {
        let settings = Self.makeSettingsStore(
            suite: "AdaptiveRefreshTimerTests-activity-advance",
            frequency: .adaptiveAgentAware)
        settings.adaptiveActivityScanConsent = .allowed
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        store.restartTimerWithSleepOverrideForTesting(.seconds(10))
        try await Self.waitUntil { store.adaptiveRefreshScheduledAt != nil }

        let longIdleSchedule = try #require(store.adaptiveRefreshScheduledAt)
        let observedAt = Date()
        store.noteCodingActivityObserved(at: observedAt, now: observedAt)
        try await Self.waitUntil {
            guard let scheduledAt = store.adaptiveRefreshScheduledAt else { return false }
            return scheduledAt < longIdleSchedule
        }
        let activitySchedule = try #require(store.adaptiveRefreshScheduledAt)
        #expect(store.lastCodingActivityAt == observedAt)

        // An older observation is ignored. A newer observation is retained, but cannot push an
        // already earlier provider refresh later.
        store.noteCodingActivityObserved(
            at: observedAt.addingTimeInterval(-1),
            now: observedAt.addingTimeInterval(30))
        #expect(store.lastCodingActivityAt == observedAt)
        store.noteCodingActivityObserved(
            at: observedAt.addingTimeInterval(1),
            now: observedAt.addingTimeInterval(30))
        #expect(store.lastCodingActivityAt == observedAt.addingTimeInterval(1))
        #expect(store.adaptiveRefreshScheduledAt == activitySchedule)
    }

    @Test
    func `plain adaptive ignores coding activity`() async throws {
        let settings = Self.makeSettingsStore(
            suite: "AdaptiveRefreshTimerTests-plain-adaptive-activity",
            frequency: .adaptive)
        settings.adaptiveActivityScanConsent = .allowed
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        store.restartTimerWithSleepOverrideForTesting(.seconds(10))
        try await Self.waitUntil { store.adaptiveRefreshScheduledAt != nil }
        let scheduledAt = try #require(store.adaptiveRefreshScheduledAt)

        store.noteCodingActivityObserved(at: Date())

        #expect(store.adaptiveRefreshScheduledAt == scheduledAt)
        #expect(store.lastCodingActivityAt == nil)
    }

    @Test
    func `noting a menu open records the signal without starting a refresh`() {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-noteMenuOpened", frequency: .manual)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)

        #expect(store.completedRefreshCountForTesting == 0)
        #expect(store.isRefreshing == false)

        store.noteMenuOpened()

        #expect(store.lastMenuOpenAt != nil)
        #expect(store.completedRefreshCountForTesting == 0)
        #expect(store.isRefreshing == false)
    }

    @Test
    func `noting coding activity outside agent aware mode is a no-op`() {
        let settings = Self.makeSettingsStore(
            suite: "AdaptiveRefreshTimerTests-noteCodingActivity",
            frequency: .fiveMinutes)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        let observedAt = Date()

        store.noteCodingActivityObserved(at: observedAt)

        #expect(store.lastCodingActivityAt == nil)
        #expect(store.adaptiveRefreshScheduledAt == nil)
        #expect(store.completedRefreshCountForTesting == 0)
    }

    @Test
    func `clearing coding activity removes the adaptive input`() {
        let settings = Self.makeSettingsStore(
            suite: "AdaptiveRefreshTimerTests-clearCodingActivity",
            frequency: .adaptiveAgentAware)
        settings.adaptiveActivityScanConsent = .allowed
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        store.noteCodingActivityObserved(at: Date(timeIntervalSinceReferenceDate: 100))
        #expect(store.lastCodingActivityAt != nil)

        store.clearCodingActivityObservation()

        #expect(store.lastCodingActivityAt == nil)
    }

    @Test
    func `opportunistic timer refresh is a no-op while another refresh is already in flight`() async {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-coalesce", frequency: .manual)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)

        store.isRefreshing = true
        await store.refresh(enrichmentMode: .automatic)

        // The guard at the top of runRefresh() returned immediately: no completion was recorded and the
        // flag was left untouched by this call. This is the invariant every timer tick (fixed or
        // adaptive) relies on to avoid overlapping with a refresh already in flight.
        #expect(store.completedRefreshCountForTesting == 0)
        #expect(store.isRefreshing == true)
    }

    @Test
    func `manual mode performs the initial refresh but no recurring ticks`() async throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-manual", frequency: .manual)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .full)
        try await Self.waitUntil { store.completedRefreshCountForTesting >= 1 }
        #expect(store.timerTask == nil)
        #expect(store.completedRefreshCountForTesting == 1)
    }

    @Test
    func `fixed mode ticks recur at the overridden cadence`() async {
        let harness = FixedTimerLoopHarness()

        await UsageStore.runFixedRefreshTimer(
            interval: .seconds(60),
            sleepOverride: .milliseconds(20),
            now: { await harness.now() },
            sleep: { duration in try await harness.sleep(for: duration) },
            refresh: { await harness.refresh() })

        #expect(await harness.recordedStarts() == [.milliseconds(20), .milliseconds(40)])
    }

    @Test
    func `fixed timer uses global low power interval without changing test sleep override`() throws {
        let settings = Self.makeSettingsStore(
            suite: "AdaptiveRefreshTimerTests-fixed-global-low-power",
            frequency: .fiveMinutes)
        settings.backgroundWorkLowPowerModePreference = .on
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)

        store.restartTimerWithSleepOverrideForTesting(.seconds(10))

        let computedInterval = try #require(store.fixedRefreshIntervalForTesting)
        #expect(computedInterval == 30 * 60)
        #expect(store.refreshTimerSleepOverrideForTesting == .seconds(10))
    }

    @Test
    func `adaptive timer publishes clamped schedule while preserving test sleep override`() async throws {
        let settings = Self.makeSettingsStore(
            suite: "AdaptiveRefreshTimerTests-adaptive-global-low-power",
            frequency: .adaptive)
        settings.backgroundWorkLowPowerModePreference = .on
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        let now = Date()
        store.noteMenuOpened(at: now.addingTimeInterval(-10 * 60))
        store.restartTimerWithSleepOverrideForTesting(.seconds(10))

        let beforeSchedule = Date()
        let sleepDuration = try #require(await UsageStore.nextAdaptiveTimerSleepDuration(for: store))
        let afterSchedule = Date()

        let computedInterval = try #require(store.adaptiveRefreshComputedIntervalForTesting)
        #expect(computedInterval == 30 * 60)
        #expect(sleepDuration == .seconds(10))
        let scheduledAt = try #require(store.adaptiveRefreshScheduledAt)
        #expect(scheduledAt >= beforeSchedule.addingTimeInterval(computedInterval))
        #expect(scheduledAt <= afterSchedule.addingTimeInterval(computedInterval))
    }

    @Test
    func `fixed cadence advances from scheduled tick instead of refresh completion`() {
        let interval = Duration.milliseconds(100)
        let start = ContinuousClock.now
        let firstScheduledAt = start + interval

        let nextAfterExactTick = UsageStore.nextFixedTimerScheduledAt(
            previousScheduledAt: firstScheduledAt,
            completedAt: firstScheduledAt,
            interval: interval)
        #expect(nextAfterExactTick == start + .milliseconds(200))

        let nextJustBeforeFollowingTick = UsageStore.nextFixedTimerScheduledAt(
            previousScheduledAt: firstScheduledAt,
            completedAt: firstScheduledAt + .milliseconds(100) - .nanoseconds(1),
            interval: interval)
        #expect(nextJustBeforeFollowingTick == start + .milliseconds(200))

        let nextAtFollowingTick = UsageStore.nextFixedTimerScheduledAt(
            previousScheduledAt: firstScheduledAt,
            completedAt: firstScheduledAt + .milliseconds(100),
            interval: interval)
        #expect(nextAtFollowingTick == start + .milliseconds(300))

        let nextAfterSlowRefresh = UsageStore.nextFixedTimerScheduledAt(
            previousScheduledAt: firstScheduledAt,
            completedAt: firstScheduledAt + .milliseconds(60),
            interval: interval)
        #expect(nextAfterSlowRefresh == start + .milliseconds(200))

        let nextAfterMissedTicks = UsageStore.nextFixedTimerScheduledAt(
            previousScheduledAt: firstScheduledAt,
            completedAt: firstScheduledAt + .milliseconds(260),
            interval: interval)
        #expect(nextAfterMissedTicks == start + .milliseconds(400))
    }

    @Test
    func `fixed timer loop stays interval aligned after a slow refresh`() async {
        let harness = FixedTimerLoopHarness()

        await UsageStore.runFixedRefreshTimer(
            interval: .milliseconds(100),
            now: { await harness.now() },
            sleep: { duration in try await harness.sleep(for: duration) },
            refresh: { await harness.refresh(taking: .milliseconds(160)) })

        #expect(await harness.recordedStarts() == [.milliseconds(100), .milliseconds(300)])
        #expect(await harness.maximumConcurrentRefreshes() == 1)
    }

    @Test
    func `adaptive mode keeps recomputing and refreshing across menu-open changes`() async throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-adaptive", frequency: .adaptive)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .full)
        store.restartTimerWithSleepOverrideForTesting(.milliseconds(20))
        try await Self.waitUntil { store.completedRefreshCountForTesting >= 1 }
        let countBeforeMenuOpen = store.completedRefreshCountForTesting

        store.noteMenuOpened()

        // The loop kept looping (recomputing the decision from a fresh Input) after lastMenuOpenAt
        // changed, rather than sleeping once on a captured delay and stopping.
        try await Self.waitUntil { store.completedRefreshCountForTesting > countBeforeMenuOpen }
    }

    @Test
    func `changing frequency away from fixed cancels the pending tick`() async throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-cancel", frequency: .oneMinute)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .full)
        let timer = try #require(store.timerTask)
        try await Self.waitUntil { store.completedRefreshCountForTesting >= 1 }

        let countBeforeSwitch = store.completedRefreshCountForTesting
        settings.refreshFrequency = .manual

        // The settings observer restarts the timer before requesting its own refresh.
        try await Self.waitUntil { store.completedRefreshCountForTesting > countBeforeSwitch }
        #expect(timer.isCancelled)
        #expect(store.fixedRefreshIntervalForTesting == nil)
    }

    @Test
    func `restarting the timer cancels a pending fixed tick without an extra refresh`() async throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-cancel-fixed", frequency: .oneMinute)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        store.restartTimerWithSleepOverrideForTesting(nil)
        let pending = try #require(store.timerTask)

        store.restartTimerWithSleepOverrideForTesting(nil)
        try #require(pending.isCancelled)
        await pending.value
        #expect(store.completedRefreshCountForTesting == 0)
    }

    @Test
    func `restarting the timer cancels a pending adaptive tick without an extra refresh`() async throws {
        let settings = Self.makeSettingsStore(suite: "AdaptiveRefreshTimerTests-cancel-adaptive", frequency: .adaptive)
        let store = Self.makeUsageStore(settings: settings, startupBehavior: .testing)
        store.restartTimerWithSleepOverrideForTesting(nil)
        let pending = try #require(store.timerTask)
        try await Self.waitUntil { store.adaptiveRefreshScheduledAt != nil }

        store.restartTimerWithSleepOverrideForTesting(nil)
        try #require(pending.isCancelled)
        await pending.value
        #expect(store.completedRefreshCountForTesting == 0)
    }

    /// Count main-actor turns so unrelated work cannot use up the budget while this test is suspended.
    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition(), "Timer state did not advance")
    }

    private static func makeSettingsStore(suite: String, frequency: RefreshFrequency) -> SettingsStore {
        let settings = testSettingsStore(
            suiteName: suite,
            config: testConfigWithAllProvidersDisabled(),
            prepareDefaults: { defaults in
                // An existing config otherwise opts this fresh fixture into OpenAI web access.
                defaults.set(false, forKey: "openAIWebAccessEnabled")
            })
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = frequency
        return settings
    }

    private static func makeUsageStore(
        settings: SettingsStore,
        startupBehavior: UsageStore.StartupBehavior) -> UsageStore
    {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: startupBehavior,
            environmentBase: [:])
    }
}

private actor FixedTimerLoopHarness {
    private let origin = ContinuousClock.now
    private var elapsed = Duration.zero
    private var remainingSleeps = 2
    private var starts: [Duration] = []
    private var activeRefreshes = 0
    private var maximumActiveRefreshes = 0

    func now() -> ContinuousClock.Instant {
        self.origin + self.elapsed
    }

    func sleep(for duration: Duration) throws {
        guard self.remainingSleeps > 0 else { throw CancellationError() }
        self.remainingSleeps -= 1
        self.elapsed += duration
    }

    func refresh(taking duration: Duration = .zero) {
        self.activeRefreshes += 1
        self.maximumActiveRefreshes = max(self.maximumActiveRefreshes, self.activeRefreshes)
        self.starts.append(self.elapsed)
        self.elapsed += duration
        self.activeRefreshes -= 1
    }

    func recordedStarts() -> [Duration] {
        self.starts
    }

    func maximumConcurrentRefreshes() -> Int {
        self.maximumActiveRefreshes
    }
}
