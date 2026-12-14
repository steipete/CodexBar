import CodexBarCore
import Foundation

struct PlanUsageChartTab {
    var id: String?
    var onSelect: ((String) -> Void)?

    func selected<Series: Identifiable>(in series: [Series]) -> Series? where Series.ID == String {
        series.first { $0.id == self.id } ?? series.first
    }

    mutating func select(_ id: String) {
        guard self.id != id else { return }
        self.id = id
        self.onSelect?(id)
    }
}

extension SettingsStore {
    func planUsageChartTabs(
        for provider: UsageProvider,
        onChange: @escaping () -> Void = {}) -> (burndown: PlanUsageChartTab, utilization: PlanUsageChartTab)
    {
        let key = "planUsageChartTabs.\(provider.rawValue)"
        let defaults = self.userDefaults
        let stored = { defaults.dictionary(forKey: key)?.compactMapValues { $0 as? String } ?? [:] }
        let tabs = stored()
        func tab(_ chart: String) -> PlanUsageChartTab {
            PlanUsageChartTab(id: tabs[chart]) { id in
                // Re-read so a retained menu copy cannot overwrite the other chart's newer choice.
                var current = stored()
                current[chart] = id
                defaults.set(current, forKey: key)
                onChange()
            }
        }
        return (tab("burndown"), tab("utilization"))
    }
}
