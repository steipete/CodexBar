import CodexBarCore
import Observation
import Testing
@testable import CodexBar

@MainActor
struct SettingsStoreMenuObservationTests {
    @Test
    func `menu observation follows stored dependencies without unrelated revisions`() {
        let store = testSettingsStore(
            suiteName: "SettingsStoreTests-menu-observation-storage",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        let mutations: [(String, (SettingsStore) -> Void)] = [
            ("defaults", { $0.defaultsState.paceVisible.toggle() }),
            ("order", { $0.providerOrder.reverse() }),
            ("enablement", { $0.providerEnablement[.codex] = true }),
            ("config", { $0.configRevision &+= 1 }),
        ]
        for (name, mutate) in mutations {
            let changed = LockIsolated(false)
            withObservationTracking {
                _ = store.menuObservationToken
            } onChange: {
                changed.setValue(true)
            }
            mutate(store)
            #expect(changed.value, "Missing menu observation for \(name)")
        }

        let changed = LockIsolated(false)
        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            changed.setValue(true)
        }
        store.providerDetailSettingsRevision &+= 1
        store.backgroundWorkSettingsRevision &+= 1
        store.costUsageSettingsRevision &+= 1
        store.selectedMenuProvider = .claude
        store.mergedMenuLastSelectedWasOverview.toggle()
        #expect(!changed.value)
    }
}
