import Foundation

public enum CodexTokenRefresher {
    public enum RefreshError: LocalizedError, Sendable {
        case expired
        case revoked
        case reused
        case networkError(Error)
        case invalidResponse(String)

        public var errorDescription: String? {
            switch self {
            case .expired:
                "Refresh token expired. Please run `codex` to log in again."
            case .revoked:
                "Refresh token was revoked. Please run `codex` to log in again."
            case .reused:
                "Refresh token was already used. Please run `codex` to log in again."
            case let .networkError(error):
                "Network error during token refresh: \(error.localizedDescription)"
            case let .invalidResponse(message):
                "Invalid refresh response: \(message)"
            }
        }
    }

    private static func extractErrorCode(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any], let code = error["code"] as? String { return code }
        if let error = json["error"] as? String { return error }
        return json["code"] as? String
    }

    private static func refreshFailureError(statusCode: Int, data: Data) -> RefreshError {
        if let errorCode = extractErrorCode(from: data) {
            switch errorCode.lowercased() {
            case "refresh_token_expired":
                return .expired
            case "refresh_token_reused":
                return .reused
            case "invalid_grant", "refresh_token_invalidated":
                return .revoked
            default:
                break
            }
        }

        if statusCode == 401 {
            return .expired
        }

        return .invalidResponse("Status \(statusCode)")
    }
}

#if DEBUG
extension CodexTokenRefresher {
    static func _refreshFailureErrorForTesting(statusCode: Int, data: Data) -> RefreshError {
        self.refreshFailureError(statusCode: statusCode, data: data)
    }
}
#endif
