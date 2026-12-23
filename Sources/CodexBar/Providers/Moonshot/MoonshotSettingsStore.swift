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
                entry.apiKey = self.normalizedConfigValue(newValue)
                entry.apiKeyRegion = entry.apiKey == nil ? nil : self.moonshotRegion.rawValue
            }
            self.logSecretUpdate(provider: .moonshot, field: "apiKey", value: newValue)
        }
    }

    var moonshotRegion: MoonshotRegion {
        get { self.configuredMoonshotRegion ?? .international }
        set {
            self.updateProviderConfig(provider: .moonshot) { entry in
                entry.region = newValue.rawValue
            }
        }
    }

    var configuredMoonshotRegion: MoonshotRegion? {
        self.providerConfig(for: .moonshot)?.moonshotRegion
    }

    func moonshotDashboardURL(environment: [String: String]) -> URL {
        (self.configuredMoonshotRegion ?? MoonshotSettingsReader.region(environment: environment)).consoleURL
    }
}
