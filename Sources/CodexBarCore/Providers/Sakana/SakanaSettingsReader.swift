import Foundation

public enum SakanaSettingsReader {
    public static let cookieHeaderKey = "SAKANA_COOKIE"
    /// Sakana Code can use SAKANA_API_KEY and the same login file for custom upstreams.
    public static let apiKeyKey = "CODEXBAR_SAKANA_API_KEY"

    public static func cookieHeader(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        CookieHeaderNormalizer.normalize(SettingsValue.cleaned(environment[self.cookieHeaderKey]))
    }

    public static func apiKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let cleaned = SettingsValue.cleaned(environment[self.apiKeyKey]) else { return nil }
        if cleaned.lowercased().hasPrefix("bearer ") {
            return SettingsValue.cleaned(String(cleaned.dropFirst(7)))
        }
        return cleaned
    }
}
