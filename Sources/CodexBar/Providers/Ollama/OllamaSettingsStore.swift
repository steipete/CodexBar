import CodexBarCore
import Foundation

extension SettingsStore {
    var ollamaUsageDataSource: ProviderSourceMode {
        get { self.configSnapshot.providerConfig(for: .ollama)?.source ?? .auto }
        set {
            self.updateProviderConfig(provider: .ollama) { entry in
                entry.source = newValue == .auto ? nil : newValue
            }
            self.logProviderModeChange(provider: .ollama, field: "source", value: newValue.rawValue)
        }
    }

    var ollamaCookieHeader: String {
        get { self[providerConfig: .ollama, field: .cookieHeader] }
        set { self[providerConfig: .ollama, field: .cookieHeader] = newValue }
    }

    var ollamaCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .ollama, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .ollama) }
    }
}
