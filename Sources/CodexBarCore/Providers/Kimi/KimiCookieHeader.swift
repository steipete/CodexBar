import Foundation

public struct KimiCookieOverride: Sendable {
    public let token: String

    public init(token: String) {
        self.token = token
    }
}

public enum KimiCookieHeader {
    public static func resolveCookieOverride(context: ProviderFetchContext) -> KimiCookieOverride? {
        if let settings = context.settings?.kimi, settings.cookieSource == .manual,
           let manual = settings.manualCookieHeader, !manual.isEmpty
        {
            return self.override(from: manual)
        }
        return self.environmentCookieOverride(environment: context.env)
    }

    static func environmentCookieOverride(environment: [String: String]) -> KimiCookieOverride? {
        self.override(from: environment["KIMI_MANUAL_COOKIE"])
            ?? self.override(from: KimiSettingsReader.authToken(environment: environment))
    }

    public static func override(from raw: String?) -> KimiCookieOverride? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        if let token = CookieHeaderNormalizer.extractHeader(from: raw, patterns: [
            #"(?i)kimi-auth=([A-Za-z0-9._\-+=/]+)"#,
            #"(?i)kimi-auth:\s*([A-Za-z0-9._\-+=/]+)"#,
        ]) {
            return KimiCookieOverride(token: token)
        }

        if let cleaned = SettingsValue.cleaned(raw),
           cleaned.hasPrefix("eyJ"), cleaned.split(separator: ".").count == 3
        {
            return KimiCookieOverride(token: cleaned)
        }

        return nil
    }
}
