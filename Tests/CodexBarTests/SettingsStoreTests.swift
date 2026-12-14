import CodexBarCore
import Foundation
import Observation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
// swiftlint:disable:next type_body_length
struct SettingsStoreTests {
    private final class ObservationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func set() {
            self.lock.lock()
            self.value = true
            self.lock.unlock()
        }

        func get() -> Bool {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.value
        }
    }

    private final class BoolRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []

        func append(_ value: Bool) {
            self.lock.lock()
            self.values.append(value)
            self.lock.unlock()
        }

        func get() -> [Bool] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.values
        }
    }

    @Test
    func `persists refresh frequency across instances`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        storeA.refreshFrequency = .fifteenMinutes

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.refreshFrequency == .fifteenMinutes)
        #expect(storeB.refreshFrequency.seconds == 900)
    }

    @Test
    func `preserves an explicit five minute selection under the adaptive default`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(RefreshFrequency.fiveMinutes.rawValue, forKey: "refreshFrequency")

        let store = try fixture.makeStore()

        #expect(store.refreshFrequency == .fiveMinutes)
        #expect(store.refreshFrequency.seconds == 300)
    }

    @Test(arguments: [
        ("refreshAllProvidersOnMenuOpen", false),
        ("menuBarShowsResetTimeWhenExhausted", false),
        ("confettiOnWeeklyLimitResetsEnabled", true),
        ("confettiOnSessionLimitResetsEnabled", true),
        ("providerStorageFootprintsEnabled", true),
        ("providersSortedAlphabetically", true),
        ("providerChangelogLinksEnabled", true),
        ("menuBarHidesCritters", true),
        ("menuBarHighContrastOnInactiveDisplays", true),
        ("costComparisonPeriodsEnabled", false),
    ])
    func `boolean preferences default off and persist`(name: String, reopenDefaults: Bool) throws {
        let preferences: [String: ReferenceWritableKeyPath<SettingsStore, Bool>] = [
            "refreshAllProvidersOnMenuOpen": \.refreshAllProvidersOnMenuOpen,
            "menuBarShowsResetTimeWhenExhausted": \.menuBarShowsResetTimeWhenExhausted,
            "confettiOnWeeklyLimitResetsEnabled": \.confettiOnWeeklyLimitResetsEnabled,
            "confettiOnSessionLimitResetsEnabled": \.confettiOnSessionLimitResetsEnabled,
            "providerStorageFootprintsEnabled": \.providerStorageFootprintsEnabled,
            "providersSortedAlphabetically": \.providersSortedAlphabetically,
            "providerChangelogLinksEnabled": \.providerChangelogLinksEnabled,
            "menuBarHidesCritters": \.menuBarHidesCritters,
            "menuBarHighContrastOnInactiveDisplays": \.menuBarHighContrastOnInactiveDisplays,
            "costComparisonPeriodsEnabled": \.costComparisonPeriodsEnabled,
        ]
        let keyPath = try #require(preferences[name])
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()
        #expect(store[keyPath: keyPath] == false)
        #expect(fixture.defaults.bool(forKey: name) == false)

        store[keyPath: keyPath] = true

        let reloaded = try fixture.makeStore(reopenDefaults: reopenDefaults)
        #expect(reloaded[keyPath: keyPath] == true)
    }

    @Test
    func `alphabetical provider order puts enabled first then sorts by name`() {
        let metadata = ProviderDescriptorRegistry.metadata
        let enabled: Set<UsageProvider> = [.cursor, .claude, .codex]
        let ordered = CodexBarConfig.alphabeticalProviderOrder(
            enablement: { enabled.contains($0) })

        #expect(Set(ordered) == Set(UsageProvider.allCases))

        let displayName: (UsageProvider) -> String = { metadata[$0]?.displayName ?? $0.rawValue }
        let enabledPart = ordered.filter { enabled.contains($0) }
        let disabledPart = ordered.filter { !enabled.contains($0) }
        // Enabled providers occupy the top of the list, ahead of every disabled provider.
        #expect(Array(ordered.prefix(enabled.count)) == enabledPart)
        #expect(ordered == enabledPart + disabledPart)
        let isSortedByName: ([UsageProvider]) -> Bool = { group in
            group == group.sorted {
                displayName($0).localizedCaseInsensitiveCompare(displayName($1)) == .orderedAscending
            }
        }
        #expect(isSortedByName(enabledPart))
        #expect(isSortedByName(disabledPart))
    }

    @Test
    func `persists selected menu provider across instances`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        storeA.selectedMenuProvider = .claude

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.selectedMenuProvider == .claude)
    }

    @Test
    func `persists merged menu last selected was overview across instances`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        storeA.mergedMenuLastSelectedWasOverview = true

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.mergedMenuLastSelectedWasOverview == true)
    }

    @Test
    func `merged overview selected providers persists and normalizes across instances`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        storeA.mergedOverviewSelectedProviders = [
            .opencode,
            .codex,
            .opencode,
            .claude,
            .cursor,
            .warp,
            .gemini,
            .grok,
        ]
        let expectedProviders: [ProviderInstanceID] = [.opencode, .codex, .claude, .cursor, .warp, .gemini]
        #expect(storeA.mergedOverviewSelectedProviders == expectedProviders)

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.mergedOverviewSelectedProviders == expectedProviders)
    }

    @Test
    func `merged overview selected providers ignores invalid raw values`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            ["codex", "INVALID PROVIDER", "claude", "codex"],
            forKey: "mergedOverviewSelectedProviders")
        let store = try fixture.makeStore()

        #expect(store.mergedOverviewSelectedProviders == [.codex, .claude])
    }

    @Test
    func `resolved merged overview providers defaults to first six when selection empty`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor, .opencode, .warp, .gemini, .grok]
        let resolved = store.resolvedMergedOverviewProviders(activeProviders: activeProviders)

        #expect(resolved == [.codex, .claude, .cursor, .opencode, .warp, .gemini])
    }

    @Test
    func `resolved merged overview providers honors explicit empty selection`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.mergedOverviewSelectedProviders = []
        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor, .opencode, .warp, .gemini, .grok]
        let resolved = store.resolvedMergedOverviewProviders(activeProviders: activeProviders)

        #expect(resolved == [])
    }

    @Test
    func `resolved merged overview providers uses provider order not selection order`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.mergedOverviewSelectedProviders = [.opencode, .codex, .cursor]
        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor, .opencode, .warp, .gemini, .grok]
        let resolved = store.resolvedMergedOverviewProviders(activeProviders: activeProviders)

        #expect(resolved == [.codex, .cursor, .opencode])
    }

    @Test
    func `reconcile merged overview selection removes unavailable without auto fill`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.mergedOverviewSelectedProviders = [.codex, .claude, .opencode]
        let activeProviders: [ProviderInstanceID] = [.codex, .cursor, .gemini, .opencode, .warp, .grok, .amp]

        let resolved = store.reconcileMergedOverviewSelectedProviders(activeProviders: activeProviders)

        #expect(resolved == [.codex, .opencode])
        #expect(store.mergedOverviewSelectedProviders == [.codex, .opencode])
    }

    @Test
    func `reconcile merged overview selection does not clobber stored preference when six or fewer`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.mergedOverviewSelectedProviders = [.codex, .claude, .cursor]
        let activeProviders: [ProviderInstanceID] = [.codex, .claude]

        let resolved = store.reconcileMergedOverviewSelectedProviders(activeProviders: activeProviders)

        #expect(resolved == [.codex, .claude])
        #expect(store.mergedOverviewSelectedProviders == [.codex, .claude, .cursor])
    }

    @Test
    func `reconcile merged overview selection ignores stale subset without persisting auto fill when six or fewer`()
        throws
    {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.mergedOverviewSelectedProviders = [.codex]
        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor]

        let resolved = store.reconcileMergedOverviewSelectedProviders(activeProviders: activeProviders)

        #expect(resolved == [.codex, .claude, .cursor])
        #expect(store.mergedOverviewSelectedProviders == [.codex])
    }

    @Test
    func `merged overview selection allows deselecting providers when six or fewer`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor]
        #expect(store.resolvedMergedOverviewProviders(activeProviders: activeProviders) == activeProviders)

        _ = store.setMergedOverviewProviderSelection(
            provider: .claude,
            isSelected: false,
            activeProviders: activeProviders)

        #expect(store.mergedOverviewSelectedProviders == [.codex, .cursor])
        #expect(store.resolvedMergedOverviewProviders(activeProviders: activeProviders) == [.codex, .cursor])
    }

    @Test
    func `merged overview selection applies when same active set is reordered`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        let initialActiveProviders: [ProviderInstanceID] = [.codex, .claude, .cursor]
        _ = store.setMergedOverviewProviderSelection(
            provider: .claude,
            isSelected: false,
            activeProviders: initialActiveProviders)

        let reorderedActiveProviders: [ProviderInstanceID] = [.cursor, .codex, .claude]
        let resolved = store.resolvedMergedOverviewProviders(activeProviders: reorderedActiveProviders)

        #expect(resolved == [.cursor, .codex])
    }

    @Test
    func `merged overview selection allows deselecting providers when more than six active`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.mergedOverviewSelectedProviders = [.codex, .claude, .cursor]
        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor, .opencode, .warp, .gemini, .grok]

        _ = store.setMergedOverviewProviderSelection(
            provider: .cursor,
            isSelected: false,
            activeProviders: activeProviders)

        #expect(store.mergedOverviewSelectedProviders == [.codex, .claude])
        #expect(store.resolvedMergedOverviewProviders(activeProviders: activeProviders) == [.codex, .claude])
    }

    @Test
    func `reconcile merged overview selection preserves stored subset when active drops to six or fewer`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor, .opencode, .warp, .gemini, .grok]
        _ = store.setMergedOverviewProviderSelection(
            provider: .claude,
            isSelected: false,
            activeProviders: activeProviders)
        _ = store.setMergedOverviewProviderSelection(
            provider: .grok,
            isSelected: true,
            activeProviders: activeProviders)
        let expectedSelection: [ProviderInstanceID] = [.codex, .cursor, .opencode, .warp, .gemini, .grok]
        #expect(store.mergedOverviewSelectedProviders == expectedSelection)

        let reducedActiveProviders: [ProviderInstanceID] = [.codex, .claude, .cursor]
        let resolvedWhenReduced = store.reconcileMergedOverviewSelectedProviders(
            activeProviders: reducedActiveProviders)

        #expect(resolvedWhenReduced == [.codex, .claude, .cursor])
        #expect(store.mergedOverviewSelectedProviders == expectedSelection)

        let resolvedWhenRestored = store.resolvedMergedOverviewProviders(activeProviders: activeProviders)
        #expect(resolvedWhenRestored == expectedSelection)
    }

    @Test
    func `reconcile merged overview selection clears preference when no providers active`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        let activeProviders: [ProviderInstanceID] = [.codex, .claude, .cursor, .opencode, .warp, .gemini, .grok]
        _ = store.setMergedOverviewProviderSelection(
            provider: .codex,
            isSelected: false,
            activeProviders: activeProviders)
        #expect(store.resolvedMergedOverviewProviders(activeProviders: activeProviders) == [
            .claude,
            .cursor,
            .opencode,
            .warp,
            .gemini,
        ])

        let resolvedWhenEmpty = store.reconcileMergedOverviewSelectedProviders(activeProviders: [])
        #expect(resolvedWhenEmpty == [])

        let resolvedAfterReenable = store.resolvedMergedOverviewProviders(activeProviders: activeProviders)
        #expect(resolvedAfterReenable == [.codex, .claude, .cursor, .opencode, .warp, .gemini])
    }

    @Test
    func `persists open code workspace ID across instances`() throws {
        let suite = "SettingsStoreTests-opencode-workspace-\(UUID().uuidString)"
        let defaultsA = try #require(UserDefaults(suiteName: suite))
        defer { defaultsA.removePersistentDomain(forName: suite) }
        let configStore = testConfigStore(suiteName: suite)
        let storeA = SettingsStore(
            userDefaults: defaultsA,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore())

        storeA.opencodeWorkspaceID = "wrk_01KEJ50SHK9YR41HSRSJ6QTFCM"

        let defaultsB = try #require(UserDefaults(suiteName: suite))
        let storeB = SettingsStore(
            userDefaults: defaultsB,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore())

        #expect(storeB.opencodeWorkspaceID == "wrk_01KEJ50SHK9YR41HSRSJ6QTFCM")
    }

    @Test
    func `defaults session quota notifications to enabled`() throws {
        let key = "sessionQuotaNotificationsEnabled"
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()
        #expect(store.sessionQuotaNotificationsEnabled == true)
        #expect(fixture.defaults.bool(forKey: key) == true)
    }

    @Test
    func `defaults quota warnings to disabled with global thresholds and sound`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        #expect(store.quotaWarningNotificationsEnabled == false)
        #expect(store.quotaWarningThresholds == [50, 20])
        #expect(store.quotaWarningWindowEnabled(.session) == true)
        #expect(store.quotaWarningWindowEnabled(.weekly) == true)
        #expect(store.quotaWarningSoundEnabled == true)
        #expect(store.quotaWarningOnScreenAlertEnabled == false)
        #expect(store.quotaWarningMarkersVisible == true)
        #expect(fixture.defaults.array(forKey: "quotaWarningThresholds") as? [Int] == [50, 20])
        #expect(fixture.defaults.object(forKey: "quotaWarningSessionEnabled") as? Bool == true)
        #expect(fixture.defaults.object(forKey: "quotaWarningWeeklyEnabled") as? Bool == true)
        #expect(fixture.defaults.bool(forKey: "quotaWarningSoundEnabled") == true)
        #expect(fixture.defaults.object(forKey: "quotaWarningOnScreenAlertEnabled") as? Bool == false)
        #expect(fixture.defaults.object(forKey: "quotaWarningMarkersVisible") as? Bool == true)
    }

    @Test
    func `on-screen quota warning preference persists`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.quotaWarningOnScreenAlertEnabled = true

        let reloaded = try fixture.makeStore()
        #expect(reloaded.quotaWarningOnScreenAlertEnabled == true)
    }

    @Test
    func `global quota warning windows persist independently`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.setQuotaWarningWindowEnabled(.weekly, enabled: false)

        #expect(store.quotaWarningWindowEnabled(.session) == true)
        #expect(store.quotaWarningWindowEnabled(.weekly) == false)
        #expect(fixture.defaults.object(forKey: "quotaWarningWeeklyEnabled") as? Bool == false)
    }

    @Test
    func `sanitizes invalid quota warning thresholds from defaults`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set([120, 20, 20, -5, 50], forKey: "quotaWarningThresholds")
        let store = try fixture.makeStore()

        #expect(store.quotaWarningThresholds == [99, 50, 20, 0])
        #expect(fixture.defaults.array(forKey: "quotaWarningThresholds") as? [Int] == [99, 50, 20, 0])
    }

    @Test
    func `quota warning threshold pair resolves blanks and clamps bounds`() {
        #expect(QuotaWarningThresholds.resolved(upper: nil, lower: nil) == [50, 20])
        #expect(QuotaWarningThresholds.resolved(upper: nil, lower: 10) == [50, 10])
        #expect(QuotaWarningThresholds.resolved(upper: 10, lower: nil) == [10, 0])
        #expect(QuotaWarningThresholds.resolved(upper: 120, lower: -5) == [99, 0])
    }

    @Test
    func `provider quota warning override resolves before global thresholds`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()
        store.quotaWarningThresholds = [50, 20]

        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .session) == [50, 20])
        #expect(store.explicitQuotaWarningThresholds(provider: .codex, window: .session) == nil)
        store.setQuotaWarningThresholds(provider: .codex, window: .session, thresholds: [10])
        #expect(store.explicitQuotaWarningThresholds(provider: .codex, window: .session) == [10])
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .session) == [10])
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .weekly) == [50, 20])

        store.setQuotaWarningThresholds(provider: .codex, window: .session, thresholds: nil)
        #expect(store.explicitQuotaWarningThresholds(provider: .codex, window: .session) == nil)
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .session) == [50, 20])
    }

    @Test
    func `provider quota warning stale editor save does not restore cleared override`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()
        store.quotaWarningThresholds = [50, 20]
        store.setQuotaWarningOverride(provider: .codex, window: .session, thresholds: [70, 30], enabled: true)
        let staleEditorThresholds = store.resolvedQuotaWarningThresholds(provider: .codex, window: .session)

        store.setQuotaWarningOverride(provider: .codex, window: .session, thresholds: nil, enabled: nil)
        store.setQuotaWarningThresholdsIfOverridden(
            provider: .codex,
            window: .session,
            thresholds: staleEditorThresholds)

        #expect(store.hasQuotaWarningOverride(provider: .codex, window: .session) == false)
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .session) == [50, 20])
    }

    @Test
    func `provider quota warning inherited thresholds stay inherited after no-op editor save`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()
        store.quotaWarningThresholds = [50, 20]
        store.setQuotaWarningOverride(provider: .codex, window: .session, thresholds: nil, enabled: true)

        let resolvedEditorThresholds = store.resolvedQuotaWarningThresholds(provider: .codex, window: .session)
        store.setQuotaWarningThresholdsIfOverridden(
            provider: .codex,
            window: .session,
            thresholds: resolvedEditorThresholds)

        let sessionConfig = store.providerConfig(for: .codex)?.quotaWarnings?.session
        #expect(sessionConfig?.enabled == true)
        #expect(sessionConfig?.thresholds == nil)

        store.quotaWarningThresholds = [80, 40]
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .session) == [80, 40])
    }

    @Test
    func `global quota warning thresholds resolve independently by window`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.setQuotaWarningThresholds(.session, thresholds: [25])
        store.setQuotaWarningThresholds(.weekly, thresholds: [75, 10])

        #expect(store.quotaWarningThresholds(.session) == [25])
        #expect(store.quotaWarningThresholds(.weekly) == [75, 10])
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .session) == [25])
        #expect(store.resolvedQuotaWarningThresholds(provider: .codex, window: .weekly) == [75, 10])
    }

    @Test
    func `provider quota warning windows override global enablement independently`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.setQuotaWarningWindowEnabled(.weekly, enabled: false)
        #expect(store.quotaWarningEnabled(provider: .codex, window: .weekly) == false)

        store.setQuotaWarningWindowEnabled(provider: .codex, window: .weekly, enabled: true)
        store.setQuotaWarningWindowEnabled(provider: .codex, window: .session, enabled: false)
        #expect(store.quotaWarningEnabled(provider: .codex, window: .weekly) == true)
        #expect(store.quotaWarningEnabled(provider: .codex, window: .session) == false)
        #expect(store.hasQuotaWarningOverride(provider: .codex, window: .weekly) == true)
        #expect(store.hasQuotaWarningOverride(provider: .codex, window: .session) == true)

        store.setQuotaWarningWindowEnabled(provider: .codex, window: .weekly, enabled: nil)
        #expect(store.quotaWarningEnabled(provider: .codex, window: .weekly) == false)
    }

    @Test
    func `defaults claude usage source to auto`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        #expect(store.claudeUsageDataSource == .auto)
    }

    @Test
    func `defaults codex usage source to auto`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        #expect(store.codexUsageDataSource == .auto)
    }

    @Test
    func `defaults kilo usage source to auto`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        #expect(store.kiloUsageDataSource == .auto)
    }

    @Test
    func `persists kilo usage source across instances`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        storeA.kiloUsageDataSource = .cli

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.kiloUsageDataSource == .cli)
    }

    @Test
    func `kilo extras only apply in auto mode`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        store.kiloExtrasEnabled = true
        #expect(store.kiloExtrasEnabled)

        store.kiloUsageDataSource = .api
        #expect(!store.kiloExtrasEnabled)

        store.kiloUsageDataSource = .auto
        #expect(store.kiloExtrasEnabled)
    }

    @Test
    @MainActor
    func `apply external config does not broadcast`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        final class NotificationCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                self.lock.lock()
                self.value += 1
                self.lock.unlock()
            }

            func get() -> Int {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.value
            }
        }

        let notifications = NotificationCounter()
        let token = NotificationCenter.default.addObserver(
            forName: .codexbarProviderConfigDidChange,
            object: store,
            queue: .main)
        { _ in
            notifications.increment()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        store.applyExternalConfig(store.configSnapshot, reason: "test-external")

        #expect(notifications.get() == 0)
    }

    @Test
    func `config notifications classify order and provider changes`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()
        let impacts = BoolRecorder()
        let token = NotificationCenter.default.addObserver(
            forName: .codexbarProviderConfigDidChange,
            object: store,
            queue: .main)
        { notification in
            impacts.append(notification.userInfo?["affectsBackgroundWork"] as? Bool ?? true)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        store.setProviderOrder(Array(store.orderedProviders().reversed()))
        store.codexUsageDataSource = .cli

        #expect(impacts.get() == [false, true])
    }

    @Test
    func `external config ignores order-only changes for background work`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        let initialConfigRevision = store.configRevision
        let initialBackgroundRevision = store.backgroundWorkSettingsRevision
        var reordered = store.configSnapshot
        reordered.providers.reverse()
        store.applyExternalConfig(reordered, reason: "order-only")

        #expect(store.configRevision == initialConfigRevision + 1)
        #expect(store.backgroundWorkSettingsRevision == initialBackgroundRevision)
        #expect(store.orderedProviders() == reordered.providers.map(\.id))

        var changed = store.configSnapshot
        let codexIndex = try #require(changed.providers.firstIndex(where: { $0.id == .codex }))
        changed.providers[codexIndex].source = .cli
        store.applyExternalConfig(changed, reason: "provider-source", affectsBackgroundWork: false)

        #expect(store.backgroundWorkSettingsRevision == initialBackgroundRevision + 1)
    }

    @Test
    func `persists zai API region across instances`() throws {
        let suite = "SettingsStoreTests-zai-region-\(UUID().uuidString)"
        let defaultsA = try #require(UserDefaults(suiteName: suite))
        defer { defaultsA.removePersistentDomain(forName: suite) }
        let configStore = testConfigStore(suiteName: suite)
        let storeA = SettingsStore(
            userDefaults: defaultsA,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore())

        storeA.zaiAPIRegion = .bigmodelCN

        let defaultsB = try #require(UserDefaults(suiteName: suite))
        let storeB = SettingsStore(
            userDefaults: defaultsB,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore())

        #expect(storeB.zaiAPIRegion == .bigmodelCN)
    }

    @Test
    func `persists mini max API region across instances`() throws {
        let suite = "SettingsStoreTests-minimax-region-\(UUID().uuidString)"
        let defaultsA = try #require(UserDefaults(suiteName: suite))
        defer { defaultsA.removePersistentDomain(forName: suite) }
        let configStore = testConfigStore(suiteName: suite)
        let storeA = SettingsStore(
            userDefaults: defaultsA,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore())

        storeA.minimaxAPIRegion = .chinaMainland

        let defaultsB = try #require(UserDefaults(suiteName: suite))
        let storeB = SettingsStore(
            userDefaults: defaultsB,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore())

        #expect(storeB.minimaxAPIRegion == .chinaMainland)
    }

    @Test
    func `defaults open AI web access to disabled`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(false, forKey: "debugDisableKeychainAccess")

        let store = try fixture.makeStore()

        #expect(store.openAIWebAccessEnabled == false)
        #expect(fixture.defaults.bool(forKey: "openAIWebAccessEnabled") == false)
        #expect(store.openAIWebBatterySaverEnabled == false)
        #expect(fixture.defaults.bool(forKey: "openAIWebBatterySaverEnabled") == false)
        #expect(store.codexCookieSource == .off)
    }

    @Test
    func `infers open AI web access enabled for legacy configured codex cookies`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.removeObject(forKey: "openAIWebAccessEnabled")
        fixture.defaults.set(false, forKey: "debugDisableKeychainAccess")
        try fixture.configStore.save(CodexBarConfig(providers: [
            ProviderConfig(id: .codex, cookieSource: .auto),
        ]))

        let store = try fixture.makeStore()

        #expect(store.openAIWebAccessEnabled == true)
        #expect(fixture.defaults.bool(forKey: "openAIWebAccessEnabled") == true)
        #expect(store.openAIWebBatterySaverEnabled == false)
        #expect(fixture.defaults.bool(forKey: "openAIWebBatterySaverEnabled") == false)
        #expect(store.codexCookieSource == .auto)
    }

    @Test
    func `imports legacy open AI web access defaults key`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.removeObject(forKey: "openAIWebAccessEnabled")
        fixture.defaults.set(false, forKey: "openAIWebAccess")
        fixture.defaults.set(false, forKey: "debugDisableKeychainAccess")
        try fixture.configStore.save(CodexBarConfig(providers: [
            ProviderConfig(id: .codex, cookieSource: .auto),
        ]))

        let store = try fixture.makeStore()

        #expect(store.openAIWebAccessEnabled == false)
        #expect(fixture.defaults.bool(forKey: "openAIWebAccessEnabled") == false)
    }

    @Test
    func `infers open AI web access enabled for legacy codex config with implicit auto cookies`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.removeObject(forKey: "openAIWebAccessEnabled")
        fixture.defaults.set(false, forKey: "debugDisableKeychainAccess")
        try fixture.configStore.save(CodexBarConfig(providers: [
            ProviderConfig(id: .codex),
        ]))

        let store = try fixture.makeStore()

        #expect(store.openAIWebAccessEnabled == true)
        #expect(fixture.defaults.bool(forKey: "openAIWebAccessEnabled") == true)
        #expect(store.openAIWebBatterySaverEnabled == false)
        #expect(fixture.defaults.bool(forKey: "openAIWebBatterySaverEnabled") == false)
        #expect(store.codexCookieSource == .auto)
    }

    @Test
    func `disabling open AI web access turns codex cookie source off`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(false, forKey: "debugDisableKeychainAccess")

        let store = try fixture.makeStore()

        store.codexCookieSource = .auto
        #expect(store.codexCookieSource == .auto)

        store.openAIWebAccessEnabled = false
        #expect(store.codexCookieSource == .off)
        #expect(fixture.defaults.bool(forKey: "openAIWebAccessEnabled") == false)

        store.openAIWebAccessEnabled = true
        #expect(store.codexCookieSource == .auto)
        #expect(fixture.defaults.bool(forKey: "openAIWebAccessEnabled") == true)
    }

    @Test
    func `open AI web battery saver persists separately from extras availability`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(false, forKey: "debugDisableKeychainAccess")

        let store = try fixture.makeStore()

        #expect(store.openAIWebBatterySaverEnabled == false)

        store.openAIWebBatterySaverEnabled = false
        #expect(fixture.defaults.bool(forKey: "openAIWebBatterySaverEnabled") == false)

        store.openAIWebAccessEnabled = true
        #expect(store.openAIWebBatterySaverEnabled == false)
    }

    @Test
    func `codex spark usage visibility defaults on persists and refreshes only menus`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = try fixture.makeStore()

        #expect(store.codexSparkUsageVisible)
        let backgroundRevision = store.backgroundWorkSettingsRevision
        let menuDidChange = ObservationFlag()
        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            menuDidChange.set()
        }
        store.codexSparkUsageVisible = false
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(store.backgroundWorkSettingsRevision == backgroundRevision)
        #expect(menuDidChange.get())

        let reloaded = try fixture.makeStore()
        #expect(reloaded.codexSparkUsageVisible == false)
    }

    @Test
    func `menu observation token updates on defaults change`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        let didChange = ObservationFlag()

        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            didChange.set()
        }

        store.statusChecksEnabled.toggle()
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(didChange.get() == true)
    }

    @Test
    func `menu observation token updates on cost summary display style changes`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        let didChange = ObservationFlag()

        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            didChange.set()
        }

        store.costSummaryDisplayStyle = .costSubmenu
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(didChange.get() == true)
    }

    @Test
    func `menu observation token ignores merged switcher selection churn`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        let didChange = ObservationFlag()

        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            didChange.set()
        }

        store.selectedMenuProvider = .claude
        store.mergedMenuLastSelectedWasOverview.toggle()
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(didChange.get() == false)
    }

    @Test
    func `menu observation token updates on per-window quota threshold changes`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        func expectObservation(
            for window: QuotaWarningWindow,
            thresholds: [Int]) async
        {
            let didChange = ObservationFlag()
            withObservationTracking {
                _ = store.menuObservationToken
            } onChange: {
                didChange.set()
            }

            store.setQuotaWarningThresholds(window, thresholds: thresholds)
            try? await Task.sleep(nanoseconds: 50_000_000)

            #expect(didChange.get() == true)
        }

        await expectObservation(for: .session, thresholds: [70, 30])
        await expectObservation(for: .weekly, thresholds: [80, 40])
    }

    @Test
    func `quota warning threshold setters ignore unchanged values`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()
        store.setQuotaWarningThresholds(.session, thresholds: [70, 30])

        let didChange = ObservationFlag()
        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            didChange.set()
        }

        store.setQuotaWarningThresholds(.session, thresholds: [70, 30])
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(didChange.get() == false)
    }

    @Test
    func `menu observation token updates on workday display changes`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        func expectObservation(_ update: () -> Void) async {
            let didChange = ObservationFlag()
            withObservationTracking {
                _ = store.menuObservationToken
            } onChange: {
                didChange.set()
            }
            update()
            try? await Task.sleep(nanoseconds: 50_000_000)
            #expect(didChange.get() == true)
        }

        await expectObservation { store.weeklyProgressWorkDays = 5 }
        await expectObservation { store.workdayTickAppearance = .highContrast }
    }

    @Test
    func `config backed settings trigger observation`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        let didChange = ObservationFlag()

        withObservationTracking {
            _ = store.codexCookieSource
        } onChange: {
            didChange.set()
        }

        store.codexCookieSource = .manual
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(didChange.get() == true)
    }

    @Test
    func `menu observation token updates on codex active source change`() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        let didChange = ObservationFlag()

        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            didChange.set()
        }

        store.codexActiveSource = .liveSystem
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(didChange.get() == true)
    }

    @Test
    func `provider order defaults to all cases`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        #expect(store.orderedProviders() == UsageProvider.allCases.map(\.instanceID))
    }

    @Test
    func `provider order persists and appends new providers`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        // Partial list to mimic "older version" missing providers.
        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .gemini),
            ProviderConfig(id: .codex),
        ])
        try fixture.configStore.save(config)

        let storeA = try fixture.makeStore()

        let legacyOrder: [UsageProvider] = [.gemini, .codex]
        let appendedProviders = UsageProvider.allCases.filter { !legacyOrder.contains($0) }
        #expect(storeA.orderedProviders() == (legacyOrder + appendedProviders).map(\.instanceID))

        // Move one provider; ensure it's persisted across instances.
        let antigravityIndex = try #require(storeA.orderedProviders().firstIndex(of: .antigravity))
        storeA.moveVisibleProviders(
            storeA.orderedProviders(),
            fromOffsets: IndexSet(integer: antigravityIndex),
            toOffset: 0)

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.orderedProviders().first == .antigravity)
    }

    @Test
    func `setting alibaba API key enables provider`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let store = try fixture.makeStore()

        let metadata = try #require(ProviderDescriptorRegistry.metadata[.alibaba])
        store.setProviderEnabled(provider: .alibaba, metadata: metadata, enabled: false)

        store.alibabaCodingPlanAPIToken = "cpk-test-token"

        #expect(store.isProviderEnabled(provider: .alibaba, metadata: metadata))
    }

    @Test
    func `alibaba provider auto enables on startup when token exists`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .alibaba, enabled: false, apiKey: "cpk-startup-token"),
        ])
        try fixture.configStore.save(config)

        let store = try fixture.makeStore()

        let metadata = try #require(ProviderDescriptorRegistry.metadata[.alibaba])
        #expect(store.isProviderEnabled(provider: .alibaba, metadata: metadata))
    }

    @Test
    func `cost summary display style defaults to both and persists`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        #expect(storeA.costSummaryDisplayStyle == .both)

        storeA.costSummaryDisplayStyle = .costSubmenu

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.costSummaryDisplayStyle == .costSubmenu)

        storeB.costSummaryDisplayStyleRaw = "legacy-style"
        #expect(storeB.costSummaryDisplayStyle == .both)
    }

    @Test
    func `missing cost summary display style preserves existing enabled cost summary`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(true, forKey: "tokenCostUsageEnabled")
        fixture.defaults.removeObject(forKey: "costSummaryDisplayStyle")

        let store = try fixture.makeStore()

        #expect(store.costSummaryDisplayStyle == .both)
        #expect(fixture.defaults.string(forKey: "costSummaryDisplayStyle") == CostSummaryDisplayStyle.both.rawValue)
    }

    @Test
    func `enabling cost summary preserves both display style across relaunch`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let storeA = try fixture.makeStore()

        #expect(storeA.costSummaryDisplayStyle == .both)
        #expect(fixture.defaults.string(forKey: "costSummaryDisplayStyle") == nil)

        storeA.costUsageEnabled = true

        #expect(storeA.costSummaryDisplayStyle == .both)
        #expect(fixture.defaults.string(forKey: "costSummaryDisplayStyle") == nil)

        let storeB = try fixture.makeStore(reopenDefaults: true)

        #expect(storeB.costSummaryDisplayStyle == .both)
    }

    @MainActor
    private struct Fixture {
        let suite = "SettingsStoreTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        let configStore: CodexBarConfigStore

        init() throws {
            self.defaults = try #require(UserDefaults(suiteName: self.suite))
            self.configStore = testConfigStore(suiteName: self.suite)
        }

        func makeStore(reopenDefaults: Bool = false) throws -> SettingsStore {
            let defaults = try reopenDefaults ? #require(UserDefaults(suiteName: self.suite)) : self.defaults
            return SettingsStore(
                userDefaults: defaults,
                configStore: self.configStore,
                zaiTokenStore: NoopZaiTokenStore(),
                syntheticTokenStore: NoopSyntheticTokenStore())
        }

        func cleanup() {
            self.defaults.removePersistentDomain(forName: self.suite)
        }
    }
}
