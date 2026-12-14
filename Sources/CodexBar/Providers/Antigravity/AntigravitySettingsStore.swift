import CodexBarCore
import Foundation

extension SettingsStore {
    var antigravityAdditionalProfileHomes: [String] {
        get { self.configSnapshot.providerConfig(for: .antigravity)?.antigravityAdditionalProfileHomes ?? [] }
        set {
            self.updateProviderConfig(provider: .antigravity) { $0.antigravityAdditionalProfileHomes = newValue }
        }
    }

    var antigravityPrioritizeExhaustedQuotas: Bool {
        get {
            self.configSnapshot.providerConfig(for: .antigravity)?.antigravityPrioritizeExhaustedQuotas ?? false
        }
        set {
            self.updateProviderConfig(provider: .antigravity) { entry in
                entry.antigravityPrioritizeExhaustedQuotas = newValue
            }
            self.logProviderModeChange(
                provider: .antigravity,
                field: "prioritizeExhaustedQuotas",
                value: "\(newValue)")
        }
    }

    var antigravityUsageDataSource: AntigravityUsageDataSource {
        get {
            let source = self.configSnapshot.providerConfig(for: .antigravity)?.source
            return source == .statusline ? .statusline : .auto
        }
        set {
            let source: ProviderSourceMode? = switch newValue {
            case .auto: .auto
            case .statusline: .statusline
            }
            self.updateProviderConfig(provider: .antigravity) { entry in
                entry.source = source
            }
            self.logProviderModeChange(provider: .antigravity, field: "usageSource", value: newValue.rawValue)
        }
    }
}
