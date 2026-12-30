import CodexBarCore
import Foundation

extension SettingsStore {
    var zaiConfiguredAPIRegion: ZaiAPIRegion? {
        self.configSnapshot.providerConfig(for: .zai)?.sanitizedRegion.flatMap(ZaiAPIRegion.init(rawValue:))
    }

    var zaiAPIRegion: ZaiAPIRegion {
        get {
            self.zaiConfiguredAPIRegion ?? .global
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
        return ZaiProviderSettings(configuredAPIRegion: self.zaiConfiguredAPIRegion, account: account)
    }

    func zaiEffectiveUsageScope() -> ZaiUsageScope {
        ZaiUsageScope(account: self.effectiveSelectedTokenAccount(for: .zai))
    }
}
