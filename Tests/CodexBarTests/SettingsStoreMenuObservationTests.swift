import CodexBarCore
import Observation
import Testing
@testable import CodexBar

@MainActor
struct SettingsStoreMenuObservationTests {
    @Test
    func `a display toggle updates menus without invalidating sidebar filters`() {
        let store = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        let sidebarChanged = LockIsolated(false)
        let menuChanged = LockIsolated(false)
        withObservationTracking {
            _ = store.providersEnabledOnly
            _ = store.debugMenuEnabled
            _ = store.hasAutomaticProviderSort
        } onChange: {
            sidebarChanged.setValue(true)
        }
        withObservationTracking {
            _ = store.menuObservationToken
        } onChange: {
            menuChanged.setValue(true)
        }

        store.usageBarsShowUsed.toggle()
        #expect(!sidebarChanged.value)
        #expect(menuChanged.value)
    }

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
