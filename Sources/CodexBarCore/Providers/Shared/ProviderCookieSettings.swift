import Foundation

public protocol ProviderCookieSettings: Sendable {
    var cookieSource: ProviderCookieSource { get }
    var manualCookieHeader: String? { get }
    var manualCookieOrigin: String? { get }

    init(cookieSource: ProviderCookieSource, manualCookieHeader: String?)
    init(cookieSource: ProviderCookieSource, manualCookieHeader: String?, manualCookieOrigin: String?)
}

extension ProviderCookieSettings {
    public var manualCookieOrigin: String? {
        nil
    }

    public init(cookieSource: ProviderCookieSource, manualCookieHeader: String?, manualCookieOrigin _: String?) {
        self.init(cookieSource: cookieSource, manualCookieHeader: manualCookieHeader)
    }
}

/// The provider tag preserves distinct types; protocol defaults keep origin metadata discarded.
public struct CookieHeaderProviderSettings<Provider>: ProviderCookieSettings {
    public let cookieSource: ProviderCookieSource
    public let manualCookieHeader: String?

    public init(cookieSource: ProviderCookieSource = .auto, manualCookieHeader: String? = nil) {
        self.cookieSource = cookieSource
        self.manualCookieHeader = manualCookieHeader
    }
}

public struct CookieProviderSettings: ProviderCookieSettings {
    public let cookieSource: ProviderCookieSource
    public let manualCookieHeader: String?
    public let manualCookieOrigin: String?
    public var selectedBrowserProfile: ProviderBrowserProfile?
    public var preferredBrowserID: String?
    public var accountIndex: String?

    public init(cookieSource: ProviderCookieSource = .auto, manualCookieHeader: String? = nil) {
        self.init(cookieSource: cookieSource, manualCookieHeader: manualCookieHeader, manualCookieOrigin: nil)
    }

    public init(cookieSource: ProviderCookieSource, manualCookieHeader: String?, manualCookieOrigin: String?) {
        self.cookieSource = cookieSource
        self.manualCookieHeader = manualCookieHeader
        self.manualCookieOrigin = manualCookieOrigin
    }
}

extension ProviderSettingsSnapshot {
    public typealias CookieProviderSettings = CodexBarCore.CookieProviderSettings
}
