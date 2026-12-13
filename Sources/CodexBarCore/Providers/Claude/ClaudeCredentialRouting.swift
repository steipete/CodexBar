import Foundation

public enum ClaudeCredentialRouting: Sendable, Equatable {
    case none
    case oauth(accessToken: String)
    case webCookie(header: String)
    case adminAPIKey(String)

    public static func resolve(tokenAccountToken: String?, manualCookieHeader: String?) -> Self {
        if let tokenAccountToken,
           let route = self.resolvePrimaryCredential(tokenAccountToken)
        {
            return route
        }

        guard let manualCookieHeader = self.normalizedWebCookie(manualCookieHeader) else {
            return .none
        }
        return .webCookie(header: manualCookieHeader)
    }

    public var oauthAccessToken: String? {
        guard case let .oauth(accessToken) = self else { return nil }
        return accessToken
    }

    public var manualCookieHeader: String? {
        guard case let .webCookie(header) = self else { return nil }
        return header
    }

    public var isOAuth: Bool {
        if case .oauth = self { return true }
        return false
    }

    public var adminAPIKey: String? {
        guard case let .adminAPIKey(key) = self else { return nil }
        return key
    }

    private static func resolvePrimaryCredential(_ raw: String) -> Self? {
        if let adminKey = self.normalizedToken(raw, prefix: "sk-ant-admin") {
            return .adminAPIKey(adminKey)
        }
        if let accessToken = self.normalizedToken(raw, prefix: "sk-ant-oat") {
            return .oauth(accessToken: accessToken)
        }
        if let cookieHeader = self.normalizedWebCookie(raw) {
            return .webCookie(header: cookieHeader)
        }
        return nil
    }

    private static func normalizedToken(_ raw: String?, prefix: String) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        guard !lower.contains("cookie:"), !trimmed.contains("=") else { return nil }
        if lower.hasPrefix("bearer ") {
            let token = trimmed.dropFirst("bearer ".count).trimmingCharacters(in: .whitespacesAndNewlines)
            return token.lowercased().hasPrefix(prefix) ? token : nil
        }
        return lower.hasPrefix(prefix) ? trimmed : nil
    }

    private static func normalizedWebCookie(_ raw: String?) -> String? {
        guard let normalized = CookieHeaderNormalizer.normalize(raw) else { return nil }
        if normalized.contains("=") {
            return normalized
        }
        return "sessionKey=\(normalized)"
    }
}
