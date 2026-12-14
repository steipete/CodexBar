import CodexBarCore
import Foundation

extension SettingsStore {
    var veniceUsageDataSource: VeniceUsageDataSource {
        get {
            let source = self.configSnapshot.providerConfig(for: .venice)?.source
            return source.flatMap { VeniceUsageDataSource(rawValue: $0.rawValue) } ?? .auto
        }
        set {
            self.updateProviderConfig(provider: .venice) { entry in
                entry.source = ProviderSourceMode(rawValue: newValue.rawValue)
            }
            self.logProviderModeChange(provider: .venice, field: "usageSource", value: newValue.rawValue)
        }
    }

    var veniceCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .venice, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .venice) }
    }

    var veniceCookieHeader: String {
        get { self[providerConfig: .venice, field: .cookieHeader] }
        set { self[providerConfig: .venice, field: .cookieHeader] = newValue }
    }
}
