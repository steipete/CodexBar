import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
struct PlanUsageChartSelectionPersistenceTests {
    @Test
    func `plan usage remembers each chart independently across menu and settings rebuilds`() {
        let defaults = InMemoryUserDefaults()
        func settings() -> SettingsStore {
            testSettingsStore(suiteName: "PlanUsageTabs", userDefaults: defaults)
        }
        let store = settings()
        var changes = 0
        var overview = store.planUsageChartTabs(for: .codex) { changes += 1 }
        #expect(overview.burndown.id == nil)
        #expect(defaults.object(forKey: "planUsageChartTabs.codex") == nil)
        #expect(changes == 0)
        overview.burndown.select("weekly:10080")
        overview.burndown.select("weekly:10080")
        overview.utilization.select("monthly:43200")
        #expect(changes == 2)
        #expect(defaults.dictionary(forKey: "planUsageChartTabs.codex") as? [String: String] == [
            "burndown": "weekly:10080", "utilization": "monthly:43200",
        ])

        var provider = store.planUsageChartTabs(for: .codex)
        #expect(provider.burndown.id == "weekly:10080")
        provider.burndown.select("session:300")
        let reopened = settings().planUsageChartTabs(for: .codex)
        #expect(reopened.burndown.id == "session:300")
        #expect(reopened.utilization.id == "monthly:43200")
        #expect(store.planUsageChartTabs(for: .claude).burndown.id == nil)

        // The older Overview copy must not write back its stale burndown choice.
        overview.utilization.select("weekly:10080")
        let latest = settings().planUsageChartTabs(for: .codex)
        #expect(latest.burndown.id == "session:300")
        #expect(latest.utilization.id == "weekly:10080")
    }

    @Test
    func `a missing tab falls back without replacing the saved choice`() {
        let store = testSettingsStore(suiteName: "PlanUsageTabs", userDefaults: InMemoryUserDefaults())
        var tabs = store.planUsageChartTabs(for: .codex)
        tabs.burndown.select("weekly:10080")
        let session = PlanUtilizationHistoryChartMenuView.SeriesSelection(name: .session, windowMinutes: 300)
        let weekly = PlanUtilizationHistoryChartMenuView.SeriesSelection(name: .weekly, windowMinutes: 10080)
        let restored = store.planUsageChartTabs(for: .codex).burndown
        #expect(restored.selected(in: [session]) == session)
        #expect(store.planUsageChartTabs(for: .codex).burndown.selected(in: [session, weekly]) == weekly)
    }
}
