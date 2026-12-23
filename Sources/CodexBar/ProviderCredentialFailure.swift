import CodexBarCore
import Foundation

/// Credential failures only. Never infer authentication from an arbitrary message containing "token" or "login".
enum ProviderCredentialFailure {
    static func isAuthenticationFailure(_ error: Error) -> Bool {
        (error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure ?? false
    }
}
