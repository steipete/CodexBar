import CodexBarCore
import Foundation

extension SettingsStore {
    private static func factorySource(_ source: ProviderSourceMode?) -> ProviderSourceMode {
        switch source {
        case .api: .api
        case .web: .web
        case .auto, .cli, .oauth, .statusline, .none: .auto
        }
    }

    var factoryUsageDataSource: ProviderSourceMode {
        get { Self.factorySource(self.configSnapshot.providerConfig(for: .factory)?.source) }
        set {
            let source = Self.factorySource(newValue)
            self.updateProviderConfig(provider: .factory) { entry in
                entry.source = source
            }
            self.logProviderModeChange(provider: .factory, field: "usageSource", value: newValue.rawValue)
        }
    }

    var factoryAPIKey: String {
        get { self[providerConfig: .factory, field: .apiKey] }
        set { self[providerConfig: .factory, field: .apiKey] = newValue }
    }

    var factoryCookieHeader: String {
        get { self[providerConfig: .factory, field: .cookieHeader] }
        set { self[providerConfig: .factory, field: .cookieHeader] = newValue }
    }

    var factoryCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .factory, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .factory) }
    }
}
