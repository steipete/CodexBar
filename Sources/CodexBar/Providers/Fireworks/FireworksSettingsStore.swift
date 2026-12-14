import CodexBarCore
import Foundation

extension SettingsStore {
    var fireworksAPIToken: String {
        get { self[providerConfig: .fireworks, field: .apiKey] }
        set { self[providerConfig: .fireworks, field: .apiKey] = newValue }
    }

    var fireworksAccountSlug: String {
        get { self.providerConfig(for: .fireworks)?.sanitizedAccountSlug ?? "" }
        set {
            self.updateProviderConfig(provider: .fireworks) { entry in
                entry.accountSlug = self.normalizedConfigValue(newValue)
            }
        }
    }
}
