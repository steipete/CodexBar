import Foundation

public enum ManusSettingsReader {
    private static let tokenKeys = [
        "MANUS_SESSION_TOKEN",
        "manus_session_token",
        "MANUS_SESSION_ID",
        "manus_session_id",
    ]
    private static let cookieKeys = ["MANUS_COOKIE", "manus_cookie"]
    static let environmentKeys = Self.tokenKeys + Self.cookieKeys

    public static func sessionToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for keys in [self.tokenKeys, self.cookieKeys] {
            let raw = keys.lazy.compactMap { environment[$0] }.first
            if let token = ManusCookieHeader.token(from: SettingsValue.cleaned(raw)) { return token }
        }
        return nil
    }
}
