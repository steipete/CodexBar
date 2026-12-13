import Foundation

public enum GoogleAIUltraUsageError: LocalizedError, Sendable, Equatable {
    case missingCredentials
    case accountStoreInvalid(String)
    case accessTokenExpired(String)
    case signInExpired(String)

    /// CodexBar never renews the access token. Hermes Agent does, for the account its command names.
    public static let renewalHint = "Hermes Agent renews it the next time it uses a Google model. To renew it now, "
        + "run `hermes auth refresh google-ai-ultra`; with several Google accounts, add the account as "
        + "`hermes auth list google-ai-ultra` shows it."

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Google AI Ultra sign-in not found. Run `hermes auth add google-ai-ultra` to sign in with Hermes Agent, "
                + "or set GOOGLE_AI_ULTRA_ACCESS_TOKEN."
        case let .accountStoreInvalid(path):
            "Hermes account store at \(path) has no active Google account with an access token. "
                + "Run `hermes auth add google-ai-ultra` to sign in."
        case let .accessTokenExpired(path):
            "Google access token in \(path) has expired. " + Self.renewalHint
        case let .signInExpired(path):
            "Google AI Ultra sign-in in \(path) has expired. Google ends it after 7 days; "
                + "run `hermes auth add google-ai-ultra` to sign in again."
        }
    }
}
