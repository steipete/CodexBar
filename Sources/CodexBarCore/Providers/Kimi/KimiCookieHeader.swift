import Foundation

public struct KimiCookieOverride: Sendable {
    public let token: String

    public init(token: String) {
        self.token = token
    }
}

public enum KimiCookieHeader {
    public static func resolveCookieOverride(context: ProviderFetchContext) -> KimiCookieOverride? {
        self.resolveCookieOverride(settings: context.settings?.kimi, environment: context.env)
    }

    static func resolveCookieOverride(
        settings: KimiProviderSettings?,
        environment: [String: String]) -> KimiCookieOverride?
    {
        guard settings?.cookieSource != .off else { return nil }
        if settings?.cookieSource == .manual,
           let manual = SettingsValue.cleaned(settings?.manualCookieHeader)
        {
            return self.override(from: manual)
        }
        return self.override(from: environment["KIMI_MANUAL_COOKIE"])
            ?? self.override(from: KimiSettingsReader.authToken(environment: environment))
    }

    static func fallbackToken(settings: KimiProviderSettings?, environment: [String: String]) -> String? {
        guard settings?.cookieSource != .off,
              settings?.cookieSource != .manual || SettingsValue.cleaned(settings?.manualCookieHeader) == nil
        else { return nil }
        return KimiSettingsReader.authToken(environment: environment)
    }

    public static func override(from raw: String?) -> KimiCookieOverride? {
        guard let raw = SettingsValue.cleaned(raw) else { return nil }

        if let token = CookieHeaderNormalizer.extractHeader(from: raw, patterns: [
            #"(?i)kimi-auth=([A-Za-z0-9._\-+=/]+)"#,
            #"(?i)kimi-auth:\s*([A-Za-z0-9._\-+=/]+)"#,
        ]) {
            return KimiCookieOverride(token: token)
        }

        if raw.hasPrefix("eyJ"), raw.split(separator: ".").count == 3 {
            return KimiCookieOverride(token: raw)
        }

        return nil
    }
}
