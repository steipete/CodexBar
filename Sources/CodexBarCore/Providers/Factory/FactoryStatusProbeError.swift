import Foundation
#if os(macOS)
import SweetCookieKit
#endif

public enum FactoryStatusProbeError: LocalizedError, Sendable, Equatable {
    case notSupported
    case notLoggedIn
    case missingAPIKey
    case unauthorizedAPIKey
    case networkError(String)
    case parseFailed(String)
    case noSessionCookie

    var isAuthorizationFailure: Bool {
        switch self {
        case .notLoggedIn: true
        case let .networkError(message): message.contains("HTTP 401") || message.contains("HTTP 403")
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notSupported:
            "Factory browser-cookie auth is only supported on macOS. Use FACTORY_API_KEY / --source api on Linux."
        case .notLoggedIn:
            #if os(macOS)
            "No usable Droid session found. Log in to app.factory.ai in \(factoryCookieImportOrder.loginHint), " +
                "then refresh Droid."
            #else
            "No usable Droid session found. Log in to app.factory.ai, then refresh Droid."
            #endif
        case .missingAPIKey:
            UsageFormatter.localized("Check your API key in Settings.") +
                " `codexbar config set-api-key --provider factory --stdin`."
        case .unauthorizedAPIKey:
            "Droid API authentication failed (401/403). Refresh FACTORY_API_KEY or regenerate a key at " +
                "app.factory.ai/settings/api-keys."
        case let .networkError(msg):
            "Factory API error: \(msg)"
        case let .parseFailed(msg):
            "Could not parse Factory usage: \(msg)"
        case .noSessionCookie:
            #if os(macOS)
            "No Factory session found. Please log in to app.factory.ai in \(factoryCookieImportOrder.loginHint)."
            #else
            "No Factory session found. Please log in to app.factory.ai."
            #endif
        }
    }
}
