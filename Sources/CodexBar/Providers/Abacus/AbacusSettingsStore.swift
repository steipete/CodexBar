import CodexBarCore
import Foundation

extension SettingsStore {
    var abacusCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .abacus, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .abacus) }
    }
}
