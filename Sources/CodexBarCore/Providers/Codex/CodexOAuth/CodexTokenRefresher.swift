import Foundation

public enum CodexTokenRefresher {
    public enum RefreshError: LocalizedError, Sendable, ProviderAuthenticationFailure {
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

        package var isAuthenticationFailure: Bool {
            switch self {
            case .expired, .revoked, .reused: true
            default: false
            }
        }
    }
}
