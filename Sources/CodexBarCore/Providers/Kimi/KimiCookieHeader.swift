import Foundation

public struct KimiCookieOverride: Sendable {
    public let token: String

    public init(token: String) {
        self.token = token
    }
}

public enum KimiCookieHeader {
    public static func resolveCookieOverride(context: ProviderFetchContext) -> KimiCookieOverride? {
        if context.settings?.kimi?.cookieSource == .off {
            return nil
        }
        if let settings = context.settings?.kimi, settings.cookieSource == .manual,
           let manual = SettingsValue.cleaned(settings.manualCookieHeader)
        {
            return self.override(from: manual)
        }
        return self.override(from: context.env["KIMI_MANUAL_COOKIE"])
            ?? self.override(from: KimiSettingsReader.authToken(environment: context.env))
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
