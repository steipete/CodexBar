import CodexBarCore
import Foundation

extension SettingsStore {
    var windsurfUsageDataSource: WindsurfUsageDataSource {
        get {
            let source = self.configSnapshot.providerConfig(for: .windsurf)?.source
            return source.flatMap { WindsurfUsageDataSource(rawValue: $0.rawValue) } ?? .auto
        }
        set {
            self.updateProviderConfig(provider: .windsurf) { entry in
                entry.source = ProviderSourceMode(rawValue: newValue.rawValue)
            }
            self.logProviderModeChange(provider: .windsurf, field: "usageSource", value: newValue.rawValue)
        }
    }

    var windsurfCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .windsurf, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .windsurf) }
    }

    var windsurfCookieHeader: String {
        get { self[providerConfig: .windsurf, field: .cookieHeader] }
        set { self[providerConfig: .windsurf, field: .cookieHeader] = newValue }
    }
}

extension SettingsStore {
    func windsurfSettingsSnapshot(
        tokenOverride: TokenAccountOverride?) -> ProviderSettingsSnapshot.WindsurfProviderSettings
    {
        let cookieSettings: ProviderSettingsSnapshot.CookieProviderSettings = self.resolvedCookieSettings(
            provider: .windsurf,
            configuredSource: self.windsurfCookieSource,
            configuredHeader: self.windsurfCookieHeader,
            tokenOverride: tokenOverride)
        return ProviderSettingsSnapshot.WindsurfProviderSettings(
            usageDataSource: self.windsurfUsageDataSource,
            cookieSource: cookieSettings.cookieSource,
            manualCookieHeader: cookieSettings.manualCookieHeader)
    }
}
