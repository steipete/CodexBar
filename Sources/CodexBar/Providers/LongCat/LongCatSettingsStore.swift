import CodexBarCore
import Foundation

extension SettingsStore {
    var longcatUsageDataSource: ProviderSourceMode {
        get { self.configSnapshot.providerConfig(for: .longcat)?.source ?? .auto }
        set {
            let source: ProviderSourceMode? = switch newValue {
            case .auto: .auto
            case .web: .web
            case .api, .cli, .oauth, .statusline: .auto
            }
            self.updateProviderConfig(provider: .longcat) { entry in
                entry.source = source
            }
            self.logProviderModeChange(provider: .longcat, field: "usageSource", value: newValue.rawValue)
        }
    }

    var longcatManualCookieHeader: String {
        get { self[providerConfig: .longcat, field: .cookieHeader] }
        set { self[providerConfig: .longcat, field: .cookieHeader] = newValue }
    }

    var longcatCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .longcat, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .longcat) }
    }
}
