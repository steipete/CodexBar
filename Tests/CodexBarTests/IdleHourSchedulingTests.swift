import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

private actor IdleHourClock {
    private let origin = ContinuousClock.now
    private var elapsed = Duration.zero
    private(set) var wakeups = 0

    func now() -> ContinuousClock.Instant { self.origin + self.elapsed }

    func sleep(for duration: Duration) throws {
        guard self.elapsed + duration <= .seconds(3600) else { throw CancellationError() }
        self.elapsed += duration
        self.wakeups += 1
    }
}

@MainActor
private final class IdleHourCounts {
    var providerCalls = 0
}

@MainActor
@Suite(.serialized)
struct IdleHourSchedulingTests {
    @Test
    func `unchanged idle hour preserves cadence without extra icon renders`() async throws {
        let settings = testSettingsStore(
            suiteName: "IdleHourSchedulingTests",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        settings.refreshFrequency = .fiveMinutes
        settings.statusChecksEnabled = false
        settings.providerDetectionCompleted = true
        settings.mergeIcons = false
        settings.selectedMenuProvider = .synthetic
        settings.menuBarShowsBrandIconWithPercent = false
        settings.randomBlinkEnabled = false
        settings.debugLogLevel = .verbose
        settings[providerConfig: .synthetic, field: .apiKey] = "synthetic-fixture"
        enableTestProviders([.synthetic], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil)
        store._setSnapshotForTesting(
            UsageSnapshot(primary: window, secondary: nil, updatedAt: now),
            provider: .synthetic)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            menuCardRenderingEnabled: false,
            menuRefreshEnabled: false,
            observeProviderConfigNotifications: false)
        defer { controller.releaseStatusItemsForTesting() }
        let button = try #require(controller.statusItems[.synthetic]?.button)
        #expect(button.image != nil)
        let counts = IdleHourCounts()
        store._test_providerRefreshOverride = { [weak store] _ in
            counts.providerCalls += 1
            store?._setSnapshotForTesting(
                UsageSnapshot(
                    primary: window,
                    secondary: nil,
                    updatedAt: now.addingTimeInterval(Double(counts.providerCalls) * 300)),
                provider: .synthetic)
        }
        defer { store._test_providerRefreshOverride = nil }
        let baseline = controller.storeIconObservationSignature()
        store.isRefreshing = true
        defer { store.isRefreshing = false }
        controller.iconPerfRefreshCycleMetrics = IconPerfRefreshCycleMetrics()
        let clock = IdleHourClock()
        let refresh: @MainActor @Sendable () async -> Void = {
            // Force an observer pass so coalesced or undelivered notifications cannot make zero renders vacuous.
            controller.lastObservedStoreIconWorkSignature = "awaiting-idle-hour-observer"
            await store.refreshProvider(.synthetic)
            await Self.waitForObserver(controller, signature: baseline)
        }
        try await UsageStore.runFixedRefreshTimer(
            interval: .seconds(#require(settings.refreshFrequency.seconds)),
            now: { await clock.now() },
            sleep: { try await clock.sleep(for: $0) },
            refresh: refresh)

        #expect(await clock.wakeups == 12)
        #expect(counts.providerCalls == 12)
        let metrics = try #require(controller.iconPerfRefreshCycleMetrics)
        #expect(metrics.updateIconsCalls == 12)
        #expect(metrics.renderedCalls == 0)
        #expect(metrics.skippedCalls == 12)
        #expect(controller.storeIconObservationSignature() == baseline)
        print("IDLE-HOUR fixed-wakeups=12 stub-provider-calls=12 observer-passes=\(metrics.updateIconsCalls) "
            + "renders=\(metrics.renderedCalls) cache-hits=\(metrics.skippedCalls)")

        // The same observer and counter must detect an actual render when its image cache is invalidated.
        controller.lastAppliedProviderIconRenderSignatures.removeValue(forKey: .synthetic)
        controller.lastObservedStoreIconWorkSignature = "awaiting-positive-control"
        store._setSnapshotForTesting(
            UsageSnapshot(primary: window, secondary: nil, updatedAt: now.addingTimeInterval(3900)),
            provider: .synthetic)
        await Self.waitForObserver(controller, signature: baseline)
        #expect(controller.iconPerfRefreshCycleMetrics?.renderedCalls == 1)

        var adaptiveNow = now
        var adaptiveWakeups = 0
        while adaptiveNow < now.addingTimeInterval(3600) {
            let decision = UsageStore.adaptiveRefreshDecision(
                now: adaptiveNow, lastMenuOpenAt: nil, lowPowerModeEnabled: false, thermalState: .nominal)
            adaptiveNow += TimeInterval(decision.delay.components.seconds)
            adaptiveWakeups += 1
        }
        #expect(adaptiveWakeups == 2)
        print("IDLE-HOUR long-idle-adaptive-wakeups=\(adaptiveWakeups) subprocesses=0 (stubbed providers)")
    }

    private static func waitForObserver(_ controller: StatusItemController, signature: String) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while controller.lastObservedStoreIconWorkSignature != signature, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.lastObservedStoreIconWorkSignature == signature)
    }
}
