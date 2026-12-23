import CodexBarCore
import Foundation

extension SettingsStore {
    var t3ChatCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .t3chat, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .t3chat) }
    }
}
