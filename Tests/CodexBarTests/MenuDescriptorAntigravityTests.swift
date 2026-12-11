import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct MenuDescriptorAntigravityTests {
    @Test
    func `antigravity identity only snapshot shows limits unavailable`() {
        let suite = "MenuDescriptorAntigravityTests-unavailable"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: "user@example.com",
                accountOrganization: nil,
                loginMethod: "Paid"))
        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        let model = store.menuCardModel(for: .antigravity)
        #expect(model.placeholder == "Limits not available")
    }

    @Test
    func `antigravity menu does not add unavailable notes for missing families`() {
        let suite = "MenuDescriptorAntigravityTests-missing-gemini"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 10,
                windowMinutes: nil,
                resetsAt: Date().addingTimeInterval(3600),
                resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        let model = store.menuCardModel(for: .antigravity)
        #expect(model.metrics.count == 1)
        #expect(model.usageNotes.isEmpty)
        #expect(model.placeholder == nil)
    }

    @Test
    func `antigravity weekly primary uses weekly pace`() throws {
        let suite = "MenuDescriptorAntigravityTests-weekly-primary-pace"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false
        settings.paceVisible = true

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 80,
                windowMinutes: 10080,
                resetsAt: Date().addingTimeInterval(2 * 24 * 3600),
                resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        let model = store.menuCardModel(for: .antigravity)
        let metric = try #require(model.metrics.first)
        #expect(metric.pacePercent != nil)
    }
}
