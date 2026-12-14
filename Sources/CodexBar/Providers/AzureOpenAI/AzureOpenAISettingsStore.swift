import CodexBarCore
import Foundation

extension SettingsStore {
    var azureOpenAIAPIVersion: String {
        get { self.configSnapshot.providerConfig(for: .azureopenai)?.sanitizedAzureOpenAIAPIVersion ?? "" }
        set {
            self.updateProviderConfig(provider: .azureopenai) { entry in
                entry.azureOpenAIAPIVersion = self.normalizedConfigValue(newValue)
            }
        }
    }

    var azureOpenAIAPIKey: String {
        get { self[providerConfig: .azureopenai, field: .apiKey] }
        set { self[providerConfig: .azureopenai, field: .apiKey] = newValue }
    }

    var azureOpenAIEndpoint: String {
        get { self[providerConfig: .azureopenai, field: .endpoint] }
        set { self[providerConfig: .azureopenai, field: .endpoint] = newValue }
    }

    var azureOpenAIDeploymentName: String {
        get { self[providerConfig: .azureopenai, field: .workspace] }
        set { self[providerConfig: .azureopenai, field: .workspace] = newValue }
    }
}
