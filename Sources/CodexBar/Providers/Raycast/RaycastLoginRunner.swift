import CodexBarCore
import Foundation

enum RaycastLoginRunner {
    enum Phase {
        case waitingBrowser
    }

    struct Result {
        typealias Outcome = OAuthLoopbackLoginOutcome

        let outcome: Outcome
    }

    static func run(
        timeout: TimeInterval = 120,
        tokenClient: RaycastOAuthTokenClient = RaycastOAuthTokenClient(),
        credentialsStore store: RaycastOAuthCredentialsStore,
        openURL: OAuthLoopbackLogin.URLOpener = OAuthLoopbackLogin.openInBrowser,
        onPhaseChange: (@Sendable (Phase) -> Void)? = nil,
        onCredentialsCreated: (@Sendable () -> Void)? = nil) async -> Result
    {
        let verifier = RaycastPKCE.verifier()
        let challenge = RaycastPKCE.challenge(for: verifier)
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let server = OAuthLoopbackServer(expectedState: state, callbackPath: "/")

        let outcome = await OAuthLoopbackLogin.run(
            server: server,
            timeout: timeout,
            openURL: openURL,
            makeAuthorizationURL: { redirectURL in
                try Self.makeAuthorizationURL(
                    redirectURI: redirectURL.absoluteString,
                    challenge: challenge,
                    state: state)
            },
            onWaitingBrowser: { onPhaseChange?(.waitingBrowser) },
            complete: { callback, redirectURL in
                if callback.stateMismatch {
                    return .failed("Raycast login state mismatch.")
                }
                if let error = callback.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                    return error == "access_denied" ? .cancelled : .failed(error)
                }
                guard callback.returnedState == state else {
                    return .failed("Raycast login state mismatch.")
                }
                guard let code = callback.code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty
                else {
                    return .failed("Raycast login did not return an authorization code.")
                }

                let credentials = try await tokenClient.exchange(
                    code: code,
                    verifier: verifier,
                    redirectURI: redirectURL.absoluteString)
                // Locked so an in-flight refresh can't overwrite this sign-in.
                try await store.lockedSave(credentials)
                onCredentialsCreated?()
                return .success(credentials.displayIdentity)
            })
        return Result(outcome: outcome)
    }

    static func makeAuthorizationURL(redirectURI: String, challenge: String, state: String) throws -> URL {
        guard var components = URLComponents(url: RaycastOAuthConfig.authorizeURL, resolvingAgainstBaseURL: false)
        else {
            throw RaycastLoginError.invalidAuthorizationURL
        }
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: RaycastOAuthConfig.clientID),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
        ]
        guard let url = components.url else {
            throw RaycastLoginError.invalidAuthorizationURL
        }
        return url
    }
}

private enum RaycastLoginError: LocalizedError {
    case invalidAuthorizationURL

    var errorDescription: String? {
        switch self {
        case .invalidAuthorizationURL:
            "Could not build the Raycast login URL."
        }
    }
}
