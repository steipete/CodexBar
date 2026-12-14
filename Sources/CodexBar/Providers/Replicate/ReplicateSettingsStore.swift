import CodexBarCore
import Foundation

extension SettingsStore {
    var replicateCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .replicate, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .replicate) }
    }
}
