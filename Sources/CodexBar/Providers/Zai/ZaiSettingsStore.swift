import CodexBarCore
import Foundation

extension SettingsStore {
    var zaiAPIRegion: ZaiAPIRegion {
        get {
            let raw = self.configSnapshot.providerConfig(for: .zai)?.region
            return ZaiAPIRegion(rawValue: raw ?? "") ?? .global
        }
        set {
            self.updateProviderConfig(provider: .zai) { entry in
                entry.region = newValue.rawValue
            }
        }
    }

    var zaiAPIToken: String {
        get { self[providerConfig: .zai, field: .apiKey] }
        set { self[providerConfig: .zai, field: .apiKey] = newValue }
    }

    func zaiSettingsSnapshot(tokenOverride: TokenAccountOverride?) -> ZaiProviderSettings {
        let account = ProviderTokenAccountSelection.selectedAccount(
            provider: .zai,
            settings: self,
            override: tokenOverride)
        return ZaiProviderSettings(apiRegion: self.zaiAPIRegion, account: account)
    }

    func zaiEffectiveUsageScope() -> ZaiUsageScope {
        ZaiUsageScope(account: self.effectiveSelectedTokenAccount(for: .zai))
    }
}
