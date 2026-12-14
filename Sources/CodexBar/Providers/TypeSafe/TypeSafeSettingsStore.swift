import CodexBarCore
import Foundation

extension SettingsStore {
    var typesafeCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .typesafe, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .typesafe) }
    }
}
