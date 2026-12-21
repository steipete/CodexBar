import Foundation

public enum FreebuffUsageError: LocalizedError, Sendable, Equatable {
    case missingCredentials
    case keychainTokenUnsupported
    case unauthorized
    case accountSuspended
    case countryBlocked(countryCode: String?, message: String?)
    case endpointNotFound
    case rateLimited
    case serviceUnavailable(Int)
    case apiError(Int)
    case networkError(String)
    case parseFailed(String)

    public static let missingToken: FreebuffUsageError = .missingCredentials

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Freebuff API token not configured. Set FREEBUFF_API_KEY or run `freebuff login` to " +
                "populate ~/.config/manicode/credentials.json."
        case .keychainTokenUnsupported:
            "Freebuff stores its token in the macOS Keychain, but CodexBar could not read it. " +
                "Click Refresh in the Freebuff menu to allow access, run `freebuff login` again, " +
                "or set FREEBUFF_API_KEY."
        case .unauthorized:
            "Unauthorized. Please sign in to Freebuff again. If the Codebuff card works with the same file, " +
                "the shared ~/.config/manicode/credentials.json token was rejected for Freebuff only."
        case .accountSuspended:
            "Freebuff account is suspended or blocked. Check the Freebuff account state before retrying."
        case let .countryBlocked(countryCode, message):
            {
                var text = "Freebuff is not available in your region"
                if let countryCode, !countryCode.isEmpty {
                    text += " (\(countryCode))"
                }
                text += "."
                if let message, !message.isEmpty {
                    text += " \(message)"
                }
                return text
            }()
        case .endpointNotFound:
            "Freebuff usage endpoint not found."
        case .rateLimited:
            "Freebuff API rate limit reached. Try again later."
        case let .serviceUnavailable(status):
            "Freebuff API is temporarily unavailable (status \(status))."
        case let .apiError(status):
            "Freebuff API returned an unexpected status (\(status))."
        case let .networkError(message):
            "Freebuff API error: \(message)"
        case let .parseFailed(message):
            "Could not parse Freebuff usage: \(message)"
        }
    }

    public var isAuthRelated: Bool {
        switch self {
        case .unauthorized, .missingCredentials, .keychainTokenUnsupported: true
        default: false
        }
    }
}
