import CodexBarCore
import Foundation

extension SettingsStore {
    var notionCookieHeader: String {
        get { self[providerConfig: .notion, field: .cookieHeader] }
        set { self[providerConfig: .notion, field: .cookieHeader] = newValue }
    }

    var notionCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .notion, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .notion) }
    }

    var notionWorkspaceID: String {
        get { self[providerConfig: .notion, field: .workspace] }
        set { self[providerConfig: .notion, field: .workspace] = newValue }
    }
}

extension SettingsStore {
    func notionSettingsSnapshot(
        tokenOverride: TokenAccountOverride?) -> ProviderSettingsSnapshot.NotionProviderSettings
    {
        let resolved: CookieProviderSettings = self.resolvedCookieSettings(
            provider: .notion,
            tokenOverride: tokenOverride)
        return ProviderSettingsSnapshot.NotionProviderSettings(
            cookieSource: resolved.cookieSource,
            manualCookieHeader: resolved.manualCookieHeader,
            workspaceID: self.configSnapshot.providerConfig(for: .notion)?.sanitizedWorkspaceID)
    }
}
