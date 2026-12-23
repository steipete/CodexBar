import AppKit
import Dispatch
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct MemoryPressureCacheTrimTests {
    @Test
    func `memory pressure monitor trims app caches and releases idle scans`() async {
        var handlerCalls = 0
        let releaseProbe = MemoryPressureReleaseProbe()
        let monitor = MemoryPressureMonitor(
            trimAppCaches: {
                handlerCalls += 1
                return MemoryPressureCacheTrimSummary(menuCardHeights: 1)
            },
            releaseMemory: {
                releaseProbe.signal()
            })

        monitor.handleMemoryPressureForTesting(isWarning: true, isCritical: false)

        #expect(handlerCalls == 1)
        let releaseCompleted = await Task.detached {
            releaseProbe.wait(timeout: .now() + 40)
        }.value
        #expect(releaseCompleted)
    }

    @Test
    func `memory relief drops the decoded Codex ledger once its scan is done`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 1, rowsPerFile: 4)
        defer { fixture.remove() }
        // The shared registry is process-wide, so parallel tests could evict this store.
        var hooks = CostUsageStoreTestHooks.current
        hooks.scanStoreOverride = fixture.store
        await CostUsageStoreTestHooks.$current.withValue(hooks) {
            let scan = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
            await CostUsageStoreAccess.releaseIdleScans()
            #expect(await fixture.store.keepsDecodedScan, "An active scan keeps its rows")
            scan.release()
            _ = await fixture.store.loadCodexReadView(calendar: fixture.calendar, purpose: .activity)
            #expect(await fixture.store.keepsDecodedScan)
            #expect(await fixture.store.retainedCodexRead != nil)
            await CostUsageStoreAccess.releaseIdleScans()
            #expect(await !fixture.store.keepsDecodedScan)
            #expect(await fixture.store.retainedCodexRead == nil)
        }
    }

    @Test
    func `a later relief request restarts the running cycle`() throws {
        let store = UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: testSettingsStore(
                suiteName: "MemoryPressureCacheTrimTests-relief-restart",
                userDefaults: InMemoryUserDefaults(),
                keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true })),
            startupBehavior: .testing)
        store.scheduleMemoryPressureRelief()
        let first = try #require(store.memoryPressureReliefTask)
        store.scheduleMemoryPressureRelief()
        let second = try #require(store.memoryPressureReliefTask)
        defer { second.cancel() }

        #expect(first.isCancelled)
        #expect(!second.isCancelled)
        #expect(first != second)
    }

    @Test
    func `memory pressure event handler runs from utility queue and hops to main actor`() async {
        let probe = MemoryPressureEventHandlerProbe()
        let handler = MemoryPressureMonitor.makeEventHandler(
            eventReader: { [.warning] },
            handle: { isWarning, isCritical in
                probe.record(
                    isWarning: isWarning,
                    isCritical: isCritical,
                    handledOnMainThread: Thread.isMainThread)
            })

        DispatchQueue.global(qos: .utility).async {
            probe.recordInvocationThread(isMainThread: Thread.isMainThread)
            handler()
        }

        let completed = await Task.detached {
            probe.wait(timeout: .now() + 40)
        }.value
        #expect(completed)

        let snapshot = probe.snapshot()
        #expect(snapshot.invokedOnMainThread == false)
        #expect(snapshot.isWarning)
        #expect(!snapshot.isCritical)
        #expect(snapshot.handledOnMainThread)
    }

    @Test
    func `memory pressure source event handler can read source data from utility queue`() async {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility))
        source.setEventHandler {}
        source.resume()
        defer { source.cancel() }

        let probe = MemoryPressureEventHandlerProbe()
        let handler = MemoryPressureMonitor.makeEventHandler(
            source: source,
            handle: { isWarning, isCritical in
                probe.record(
                    isWarning: isWarning,
                    isCritical: isCritical,
                    handledOnMainThread: Thread.isMainThread)
            })

        DispatchQueue.global(qos: .utility).async {
            probe.recordInvocationThread(isMainThread: Thread.isMainThread)
            handler()
        }

        let completed = await Task.detached {
            probe.wait(timeout: .now() + 40)
        }.value
        #expect(completed)

        let snapshot = probe.snapshot()
        #expect(snapshot.invokedOnMainThread == false)
        #expect(snapshot.handledOnMainThread)
    }

    @Test
    func `status controller trims rebuildable menu caches on memory pressure`() {
        let controller = self.makeController()
        defer { controller.releaseStatusItemsForTesting() }

        let key = StatusItemController.MenuCardHeightCacheKey(
            id: "card",
            scope: UsageProvider.codex.rawValue,
            width: 30000,
            textScale: StatusItemController.menuCardHeightTextScaleToken(),
            fingerprint: "content:stable")
        let menu = NSMenu()
        let entry = CachedMergedSwitcherMenuContent(
            requiredMenuContentVersion: 0,
            menuWidth: 300,
            codexAccountDisplay: nil,
            tokenAccountDisplay: nil,
            localizationSignature: "",
            items: [])

        controller.menuCardHeightCache[key] = 42
        controller.measuredStandardMenuWidthCache["width"] = 300
        controller.mergedSwitcherContentCaches[ObjectIdentifier(menu)] = [
            .overview: entry,
            .provider(.codex): entry,
        ]
        controller.menuCardViewRecyclePool["card"] = NSView()

        let summary = controller.trimRebuildableCachesForMemoryPressure()

        #expect(summary.menuCardHeights == 1)
        #expect(summary.menuWidths == 1)
        #expect(summary.mergedSwitcherSelections == 2)
        #expect(summary.recycledMenuCardViews == 1)
        #expect(controller.menuCardHeightCache.isEmpty)
        #expect(controller.measuredStandardMenuWidthCache.isEmpty)
        #expect(controller.mergedSwitcherContentCaches.isEmpty)
        #expect(controller.menuCardViewRecyclePool.isEmpty)
    }

    @Test
    func `usage store trims OpenAI web debug cache without interrupting active refresh state`() {
        let store = self.makeStore()
        let taskToken = UUID()

        store.openAIWebDebugLines = ["line 1", "line 2", "line 3"]
        store.openAIDashboardCookieImportDebugLog = "line 1\nline 2\nline 3"
        store.isRefreshing = true
        store.refreshingProviders = [.codex]
        store.tokenRefreshInFlight = [.codex]
        store.openAIDashboardRefreshTaskKey = "codex@example.com:manual"
        store.openAIDashboardRefreshTaskToken = taskToken

        let summary = store.trimRebuildableCachesForMemoryPressure()

        #expect(summary.openAIWebDebugLines == 3)
        #expect(store.openAIWebDebugLines.isEmpty)
        #expect(store.openAIDashboardCookieImportDebugLog == nil)
        #expect(store.isRefreshing)
        #expect(store.refreshingProviders == [.codex])
        #expect(store.tokenRefreshInFlight == [.codex])
        #expect(store.openAIDashboardRefreshTaskKey == "codex@example.com:manual")
        #expect(store.openAIDashboardRefreshTaskToken == taskToken)
    }

    private func makeController() -> StatusItemController {
        let settings = self.makeSettings()
        let store = self.makeStore(settings: settings)
        return StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: .system)
    }

    private func makeStore(settings: SettingsStore? = nil) -> UsageStore {
        let resolvedSettings = settings ?? self.makeSettings()
        return UsageStore(
            fetcher: UsageFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: resolvedSettings)
    }

    private func makeSettings() -> SettingsStore {
        let suite = "MemoryPressureCacheTrimTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = false
        settings.providerDetectionCompleted = true
        return settings
    }
}

private final class MemoryPressureReleaseProbe: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    func signal() {
        self.semaphore.signal()
    }

    func wait(timeout: DispatchTime) -> Bool {
        self.semaphore.wait(timeout: timeout) == .success
    }
}

private final class MemoryPressureEventHandlerProbe: @unchecked Sendable {
    struct Snapshot {
        let invokedOnMainThread: Bool?
        let isWarning: Bool
        let isCritical: Bool
        let handledOnMainThread: Bool
    }

    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var invokedOnMainThread: Bool?
    private var isWarning = false
    private var isCritical = false
    private var handledOnMainThread = false

    func recordInvocationThread(isMainThread: Bool) {
        self.lock.withLock {
            self.invokedOnMainThread = isMainThread
        }
    }

    func record(isWarning: Bool, isCritical: Bool, handledOnMainThread: Bool) {
        self.lock.withLock {
            self.isWarning = isWarning
            self.isCritical = isCritical
            self.handledOnMainThread = handledOnMainThread
        }
        self.semaphore.signal()
    }

    func wait(timeout: DispatchTime) -> Bool {
        self.semaphore.wait(timeout: timeout) == .success
    }

    func snapshot() -> Snapshot {
        self.lock.withLock {
            Snapshot(
                invokedOnMainThread: self.invokedOnMainThread,
                isWarning: self.isWarning,
                isCritical: self.isCritical,
                handledOnMainThread: self.handledOnMainThread)
        }
    }
}

extension CostUsageStore {
    fileprivate var keepsDecodedScan: Bool {
        self.retainedCodexScan != nil
    }
}
