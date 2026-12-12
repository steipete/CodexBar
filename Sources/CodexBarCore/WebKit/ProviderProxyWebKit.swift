#if os(macOS)
import Foundation
import WebKit

extension ProviderNetworkProxy {
    @MainActor private static let configuredWebKitStores = NSHashTable<WKWebsiteDataStore>.weakObjects()

    @MainActor
    public static func configureWebKit(_ configuration: WKWebViewConfiguration) throws {
        let store = configuration.websiteDataStore
        if !self.configuredWebKitStores.contains(store) {
            if let proxies = try self.webKitConfigurations() { store.proxyConfigurations = proxies }
            self.configuredWebKitStores.add(store)
        }
        guard !store.proxyConfigurations.isEmpty else { return }
        // These APIs can open sockets or invoke OS services outside the data-store proxy.
        let selector = NSSelectorFromString("_features")
        let setter = NSSelectorFromString("_setEnabled:forFeature:")
        let getter = NSSelectorFromString("_isEnabledForFeature:")
        let preferences = configuration.preferences
        guard WKPreferences.responds(to: selector), preferences.responds(to: setter),
              preferences.responds(to: getter),
              let features = WKPreferences.perform(selector)?.takeUnretainedValue() as? [NSObject]
        else { throw ProviderProxyError.webKitProtectionUnavailable }
        let setEnabled = unsafeBitCast(
            preferences.method(for: setter),
            to:
            (@convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void).self)
        let isEnabled = unsafeBitCast(
            preferences.method(for: getter),
            to:
            (@convention(c) (AnyObject, Selector, AnyObject) -> Bool).self)
        for key in ["WebTransportEnabled", "PeerConnectionEnabled", "WebAuthenticationEnabled"] {
            guard let feature = features.first(where: { $0.value(forKey: "key") as? String == key }) else {
                // WebTransport is absent on older supported WebKit; the other APIs must be restricted.
                guard key == "WebTransportEnabled" else { throw ProviderProxyError.webKitProtectionUnavailable }
                continue
            }
            setEnabled(preferences, setter, false, feature)
            guard !isEnabled(preferences, getter, feature) else { throw ProviderProxyError.webKitProtectionUnavailable }
        }
    }
}
#endif
