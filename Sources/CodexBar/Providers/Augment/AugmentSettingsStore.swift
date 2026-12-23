import CodexBarCore
import Foundation

extension SettingsStore {
    var augmentCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .augment, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .augment) }
    }
}
