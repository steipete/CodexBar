import CodexBarCore
import Foundation
import Observation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
struct ClaudeScopedWeeklySettingsTests {
    @Test
    func `Claude model scoped widget usage defaults off persists and refreshes only menus`() async throws {
        let suite = "ClaudeScopedWeeklySettingsTests-claude-model-scoped-widget-usage-visible"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let configStore = testConfigStore(suiteName: suite)
        let store = SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())

        #expect(store.claudeModelScopedWeeklyUsageVisible == false)
        let backgroundRevision = store.backgroundWorkSettingsRevision
        let menuDidChange = LockIsolated(false)
        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            menuDidChange.setValue(true)
        }
        store.claudeModelScopedWeeklyUsageVisible = true
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(store.backgroundWorkSettingsRevision == backgroundRevision)
        #expect(menuDidChange.value)

        let reloaded = SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        #expect(reloaded.claudeModelScopedWeeklyUsageVisible)
    }
}
