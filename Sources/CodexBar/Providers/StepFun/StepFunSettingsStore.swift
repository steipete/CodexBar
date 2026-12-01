import CodexBarCore
import Foundation

extension SettingsStore {
    /// Username for StepFun login — stored in the apiKey config field.
    var stepfunUsername: String {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.sanitizedAPIKey ?? "" }
        set {
            self.updateProviderConfig(provider: .stepfun) { entry in
                entry.apiKey = self.normalizedConfigValue(newValue)
            }
            self.logProviderModeChange(
                provider: .stepfun,
                field: "username",
                value: newValue.isEmpty ? "(cleared)" : "(updated)")
        }
    }

    /// Password for StepFun login — stored in the cookieHeader config field (secure storage).
    var stepfunPassword: String {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.sanitizedCookieHeader ?? "" }
        set {
            self.updateProviderConfig(provider: .stepfun) { entry in
                entry.cookieHeader = self.normalizedConfigValue(newValue)
            }
            self.logSecretUpdate(provider: .stepfun, field: "password", value: newValue)
        }
    }

    /// Manual Oasis-Token — stored in the redacted secretKey field.
    var stepfunToken: String {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.stepfunManualToken ?? "" }
        set {
            self.updateProviderConfig(provider: .stepfun) { entry in
                entry.stepfunManualToken = self.normalizedConfigValue(newValue)
            }
            self.logSecretUpdate(provider: .stepfun, field: "token", value: newValue)
        }
    }

    var stepfunRegion: StepFunRegion {
        get { self.configSnapshot.providerConfig(for: .stepfun)?.stepfunRegion ?? .chinaMainland }
        set {
            self.updateProviderConfig(provider: .stepfun) { entry in
                entry.stepfunRegion = newValue
            }
            self.logProviderModeChange(provider: .stepfun, field: "region", value: newValue.rawValue)
        }
    }

    var stepfunCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .stepfun, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .stepfun) }
    }

    func stepfunSettingsSnapshot(tokenOverride: TokenAccountOverride?) -> ProviderSettingsSnapshot
        .StepFunProviderSettings
    {
        let cookieSettings: ProviderSettingsSnapshot.CookieProviderSettings = self.resolvedCookieSettings(
            provider: .stepfun,
            configuredSource: self.stepfunCookieSource,
            configuredHeader: self.stepfunToken,
            tokenOverride: tokenOverride)
        return ProviderSettingsSnapshot.StepFunProviderSettings(
            cookieSource: cookieSettings.cookieSource,
            manualToken: cookieSettings.manualCookieHeader ?? "",
            username: self.stepfunUsername,
            password: self.stepfunPassword,
            region: self.stepfunRegion)
    }
}
