import CodexBarCore
import Foundation

extension SettingsStore {
    var stepfunRegion: StepFunRegion {
        get { self.providerConfig(for: .stepfun)?.stepfunRegion ?? .chinaMainland }
        set { self.updateProviderConfig(provider: .stepfun) { $0.stepfunRegion = newValue } }
    }

    /// Username for StepFun login — stored in the apiKey config field.
    var stepfunUsername: String {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.sanitizedAPIKey ?? "" }
        set {
            let normalized = self.normalizedConfigValue(newValue)
            self.updateProviderConfig(provider: .stepfun) { entry in
                if entry.sanitizedAPIKey != normalized {
                    for region in StepFunRegion.allCases {
                        entry.invalidateStepFunSession(for: region)
                    }
                }
                entry.apiKey = normalized
                if normalized == nil {
                    entry.stepfunPassword = nil
                }
            }
            self.logProviderModeChange(
                provider: .stepfun,
                field: "username",
                value: newValue.isEmpty ? "(cleared)" : "(updated)")
        }
    }

    /// Password for StepFun login — stored in the cookieHeader config field (secure storage).
    var stepfunPassword: String {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.stepfunPassword ?? "" }
        set {
            self.updateProviderConfig(provider: .stepfun) { entry in
                let password = self.normalizedConfigValue(newValue)
                guard entry.stepfunPassword != password else { return }
                let previousOwner = entry.stepfunPasswordOwnerRegion
                if let previousOwner, previousOwner != entry.stepfunRegion {
                    entry.invalidateStepFunSession(for: previousOwner)
                }
                entry.invalidateStepFunSession(for: entry.stepfunRegion)
                entry.stepfunPassword = password
            }
            self.logSecretUpdate(provider: .stepfun, field: "password", value: newValue)
        }
    }

    /// Manual Oasis-Token — stored in the region config field (repurposed for token).
    var stepfunToken: String {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.region ?? "" }
        set {
            self.updateProviderConfig(provider: .stepfun) { entry in
                entry.region = self.normalizedConfigValue(newValue)
            }
            self.logSecretUpdate(provider: .stepfun, field: "token", value: newValue)
        }
    }

    var stepfunCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .stepfun, fallback: self.stepfunToken.isEmpty ? .auto : .manual) }
        set { self.setCookieSource(newValue, provider: .stepfun) }
    }

    func stepfunSettingsSnapshot(tokenOverride: TokenAccountOverride?) -> ProviderSettingsSnapshot
        .StepFunProviderSettings
    {
        var config = self.configSnapshot.providerConfig(for: .stepfun)
        config?.cookieSource = self.stepfunCookieSource
        let account = ProviderTokenAccountSelection.selectedAccount(
            provider: .stepfun, settings: self, override: tokenOverride)
        return StepFunProviderDescriptor.settings(.init(config: config, account: account))
    }
}
