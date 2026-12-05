import CodexBarCore
import Foundation

extension SettingsStore {
    var raycastUsageDataSource: RaycastUsageDataSource {
        get { RaycastUsageDataSource(sourceMode: self.configSnapshot.providerConfig(for: .raycast)?.source) }
        set {
            self.updateProviderConfig(provider: .raycast) { entry in
                entry.source = newValue == .auto ? nil : newValue.sourceMode
            }
            self.logProviderModeChange(provider: .raycast, field: "usageSource", value: newValue.rawValue)
        }
    }
}
