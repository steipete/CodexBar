import CodexBarCore
import Foundation

extension SettingsStore {
    var moonshotAPIToken: String {
        get {
            guard let config = self.configSnapshot.providerConfig(for: .moonshot),
                  config.sanitizedAPIKeyRegion == self.moonshotRegion.rawValue
            else { return "" }
            return config.sanitizedAPIKey ?? ""
        }
        set {
            self.updateProviderConfig(provider: .moonshot) { entry in
                let region = self.moonshotRegion.rawValue
                entry.apiKey = self.normalizedConfigValue(newValue)
                if entry.apiKey == nil {
                    entry.apiKeyRegion = nil
                } else {
                    entry.region = entry.sanitizedRegion ?? region
                    entry.apiKeyRegion = region
                }
            }
            self.logSecretUpdate(provider: .moonshot, field: "apiKey", value: newValue)
        }
    }

    var moonshotRegion: MoonshotRegion {
        get {
            let raw = self.configSnapshot.providerConfig(for: .moonshot)?.region
            return MoonshotRegion(rawValue: raw ?? "") ?? .international
        }
        set {
            self.updateProviderConfig(provider: .moonshot) { entry in
                entry.region = newValue.rawValue
            }
        }
    }

    var configuredMoonshotRegion: MoonshotRegion? {
        self.configSnapshot.providerConfig(for: .moonshot)?.region
            .flatMap { MoonshotRegion(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
