import Foundation

public enum ManusSettingsReader {
    public static let sessionTokenEnvironmentKeys = [
        "MANUS_SESSION_TOKEN",
        "manus_session_token",
        "MANUS_SESSION_ID",
        "manus_session_id",
    ]

    public static let cookieEnvironmentKeys = [
        "MANUS_COOKIE",
        "manus_cookie",
    ]

    public static func sessionToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let rawToken = self.sessionTokenEnvironmentKeys.lazy.compactMap { environment[$0] }.first
        if let token = ManusCookieHeader.token(from: SettingsValue.cleaned(rawToken)) {
            return token
        }

        let rawCookie = self.cookieEnvironmentKeys.lazy.compactMap { environment[$0] }.first
        return ManusCookieHeader.token(from: SettingsValue.cleaned(rawCookie))
    }
}
