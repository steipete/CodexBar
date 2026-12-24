import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
struct SettingsStoreRefreshDefaultTests {
    enum PreviousLaunchMarker: CaseIterable, Sendable {
        case providerDetection
        case appGroupMigration

        func seed(_ defaults: UserDefaults) {
            switch self {
            case .providerDetection:
                defaults.set(true, forKey: "providerDetectionCompleted")
            case .appGroupMigration:
                defaults.set(AppGroupSupport.migrationVersion, forKey: AppGroupSupport.migrationVersionKey)
            }
        }
    }

    @Test
    func `fresh install defaults to adaptive and persists the choice`() {
        let suite = "SettingsStoreRefreshDefaultTests-fresh-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let configStore = testConfigStore(suiteName: suite)

        let store = testSettingsStore(userDefaults: defaults, configStore: configStore)

        #expect(store.refreshFrequency == .adaptive)
        #expect(store.refreshFrequency.seconds == nil)
        #expect(defaults.string(forKey: "refreshFrequency") == RefreshFrequency.adaptive.rawValue)
        #expect(store.adaptiveActivityScanConsent == .undecided)
        #expect(defaults.string(forKey: "adaptiveActivityScanConsent") == "undecided")
        #expect(!store.shouldRequestAdaptiveActivityScanConsent)

        defaults.set(true, forKey: "providerDetectionCompleted")
        let reloaded = testSettingsStore(userDefaults: defaults, configStore: configStore)
        #expect(reloaded.refreshFrequency == .adaptive)
        #expect(reloaded.adaptiveActivityScanConsent == .undecided)
    }

    @Test
    func `unrecognized refresh frequency keeps the legacy fallback`() {
        let defaults = InMemoryUserDefaults()
        defaults.set("legacyValue", forKey: "refreshFrequency")

        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        #expect(store.refreshFrequency == .fiveMinutes)
        #expect(defaults.string(forKey: "refreshFrequency") == RefreshFrequency.fiveMinutes.rawValue)
    }

    @Test(arguments: PreviousLaunchMarker.allCases)
    func `legacy unset refresh keeps five minute fallback`(marker: PreviousLaunchMarker) {
        let defaults = InMemoryUserDefaults()
        marker.seed(defaults)

        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        #expect(store.refreshFrequency == .fiveMinutes)
        #expect(defaults.string(forKey: "refreshFrequency") == RefreshFrequency.fiveMinutes.rawValue)
    }

    @Test
    func `existing config without launch markers keeps five minute fallback`() throws {
        let suite = "SettingsStoreRefreshDefaultTests-existing-config-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let configStore = testConfigStore(suiteName: suite)
        try configStore.save(CodexBarConfig.makeDefault())

        let store = testSettingsStore(userDefaults: defaults, configStore: configStore)

        #expect(store.refreshFrequency == .fiveMinutes)
        #expect(defaults.string(forKey: "refreshFrequency") == RefreshFrequency.fiveMinutes.rawValue)
    }

    @Test
    func `non string refresh value keeps five minute fallback`() {
        let defaults = InMemoryUserDefaults()
        defaults.set(17, forKey: "refreshFrequency")

        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        #expect(store.refreshFrequency == .fiveMinutes)
        #expect(defaults.string(forKey: "refreshFrequency") == RefreshFrequency.fiveMinutes.rawValue)
    }

    @Test
    func `every valid stored refresh frequency remains authoritative`() {
        let markers: [PreviousLaunchMarker?] = [nil, .providerDetection, .appGroupMigration]
        for frequency in RefreshFrequency.allCases {
            for marker in markers {
                let defaults = InMemoryUserDefaults()
                defaults.set(frequency.rawValue, forKey: "refreshFrequency")
                marker?.seed(defaults)

                let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

                #expect(store.refreshFrequency == frequency)
                #expect(defaults.string(forKey: "refreshFrequency") == frequency.rawValue)
                #expect(store.adaptiveActivityScanConsent == .undecided)
                #expect(defaults.string(forKey: "adaptiveActivityScanConsent") == "undecided")
                #expect(store.shouldRequestAdaptiveActivityScanConsent == (frequency == .adaptiveAgentAware))
            }
        }
    }

    @Test
    func `adaptive activity consent is explicit and persists`() {
        let suite = "SettingsStoreRefreshDefaultTests-consent-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let configStore = testConfigStore(suiteName: suite)
        let store = testSettingsStore(userDefaults: defaults, configStore: configStore)

        store.refreshFrequency = .adaptiveAgentAware
        #expect(!store.adaptiveActivityScanningEnabled)
        #expect(store.shouldRequestAdaptiveActivityScanConsent)

        store.adaptiveActivityScanConsent = .allowed
        #expect(store.adaptiveActivityScanningEnabled)
        #expect(!store.shouldRequestAdaptiveActivityScanConsent)
        #expect(defaults.string(forKey: "adaptiveActivityScanConsent") == "allowed")

        let reloaded = testSettingsStore(userDefaults: defaults, configStore: configStore)
        #expect(reloaded.adaptiveActivityScanConsent == .allowed)
        #expect(reloaded.adaptiveActivityScanningEnabled)

        reloaded.adaptiveActivityScanConsent = .declined
        #expect(!reloaded.adaptiveActivityScanningEnabled)
        #expect(defaults.string(forKey: "adaptiveActivityScanConsent") == "declined")
    }

    @Test
    func `invalid consent fails closed and requests a decision`() {
        let defaults = InMemoryUserDefaults()
        defaults.set(RefreshFrequency.adaptiveAgentAware.rawValue, forKey: "refreshFrequency")
        defaults.set("legacy", forKey: "adaptiveActivityScanConsent")

        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        #expect(store.adaptiveActivityScanConsent == .undecided)
        #expect(!store.adaptiveActivityScanningEnabled)
        #expect(store.shouldRequestAdaptiveActivityScanConsent)
        #expect(defaults.string(forKey: "adaptiveActivityScanConsent") == "undecided")
    }

    @Test
    func `plain adaptive never requests consent or scans`() {
        let defaults = InMemoryUserDefaults()
        defaults.set(true, forKey: "providerDetectionCompleted")
        defaults.set(RefreshFrequency.adaptive.rawValue, forKey: "refreshFrequency")

        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        #expect(store.refreshFrequency == .adaptive)
        #expect(store.adaptiveActivityScanConsent == .undecided)
        #expect(!store.adaptiveActivityScanningEnabled)
        #expect(!store.shouldRequestAdaptiveActivityScanConsent)

        store.adaptiveActivityScanConsent = .allowed
        #expect(!store.adaptiveActivityScanningEnabled)
    }

    @Test
    func `consent prompt is limited to agent aware adaptive`() {
        let defaults = InMemoryUserDefaults()
        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        #expect(!store.shouldRequestAdaptiveActivityScanConsent)

        store.refreshFrequency = .adaptiveAgentAware
        #expect(store.shouldRequestAdaptiveActivityScanConsent)

        store.agentSessionsEnabled = true
        #expect(store.shouldRequestAdaptiveActivityScanConsent)

        store.adaptiveActivityScanConsent = .allowed
        #expect(store.adaptiveActivityScanningEnabled)
        store.refreshFrequency = .adaptive
        #expect(!store.adaptiveActivityScanningEnabled)
        #expect(!store.shouldRequestAdaptiveActivityScanConsent)
    }

    @Test
    func `reselecting agent aware adaptive after decline requests consent again`() {
        let defaults = InMemoryUserDefaults()
        let store = testSettingsStore(suiteName: #function, userDefaults: defaults)

        store.adaptiveActivityScanConsent = .declined
        store.refreshFrequency = .adaptiveAgentAware

        #expect(store.adaptiveActivityScanConsent == .undecided)
        #expect(store.shouldRequestAdaptiveActivityScanConsent)
    }
}
