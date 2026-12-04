import CodexBarCore
import Foundation

enum AntigravityLoginRunner {
    enum Phase {
        case waitingBrowser
    }

    struct Result {
        typealias Outcome = OAuthLoopbackLoginOutcome

        let outcome: Outcome
    }

    typealias CodeExchange = @Sendable (
        _ code: String,
        _ redirectURL: URL,
        _ oauthClient: AntigravityOAuthClient) async throws -> OAuthLoopbackLoginOutcome

    static func run(
        timeout: TimeInterval = 120,
        openURL: OAuthLoopbackLogin.URLOpener = OAuthLoopbackLogin.openInBrowser,
        oauthClient suppliedClient: AntigravityOAuthClient? = nil,
        exchangeCode: CodeExchange? = nil,
        onPhaseChange: (@Sendable (Phase) -> Void)? = nil,
        onCredentialsCreated: (@Sendable () -> Void)? = nil) async -> Result
    {
        guard let oauthClient = suppliedClient ?? AntigravityOAuthConfig.resolvedClient() else {
            return Result(outcome: .failed(AntigravityOAuthConfig.missingCredentialsMessage))
        }

        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let server = OAuthLoopbackServer(expectedState: state, callbackPath: "/callback")

        let outcome = await OAuthLoopbackLogin.run(
            server: server,
            timeout: timeout,
            openURL: openURL,
            makeAuthorizationURL: { redirectURL in
                try Self.makeAuthorizationURL(redirectURL: redirectURL, state: state, oauthClient: oauthClient)
            },
            onWaitingBrowser: { onPhaseChange?(.waitingBrowser) },
            complete: { callback, redirectURL in
                // The page was already chosen from this same verdict.
                try await OAuthLoopbackLogin.finish(
                    callback,
                    missingState: "Google login state mismatch.",
                    mismatchedState: "State mismatch.",
                    missingCode: "Google login did not return an authorization code.")
                { code in
                    if let exchangeCode {
                        return try await exchangeCode(code, redirectURL, oauthClient)
                    }
                    let tokenResponse = try await Self.exchangeCodeForTokens(
                        code: code,
                        redirectURL: redirectURL,
                        oauthClient: oauthClient)
                    let email = try await Self.fetchUserEmail(accessToken: tokenResponse.accessToken)
                    let credentials = AntigravityOAuthCredentials(
                        accessToken: tokenResponse.accessToken,
                        refreshToken: tokenResponse.refreshToken,
                        expiryDate: Date().addingTimeInterval(TimeInterval(tokenResponse.expiresIn)),
                        idToken: tokenResponse.idToken,
                        email: email,
                        projectID: nil,
                        clientID: oauthClient.clientID,
                        clientSecret: oauthClient.clientSecret)
                    try AntigravityOAuthCredentialsStore().save(credentials)
                    onCredentialsCreated?()
                    return .success(email)
                }
            })
        return Result(outcome: outcome)
    }

    static func makeAuthorizationURL(
        redirectURL: URL,
        state: String,
        oauthClient: AntigravityOAuthClient) throws -> URL
    {
        guard var components = URLComponents(url: AntigravityOAuthConfig.authURL, resolvingAgainstBaseURL: false) else {
            throw AntigravityLoginError.invalidAuthorizationURL
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: oauthClient.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURL.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: AntigravityOAuthConfig.scopes.joined(separator: " ")),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let url = components.url else {
            throw AntigravityLoginError.invalidAuthorizationURL
        }
        return url
    }

    private static func exchangeCodeForTokens(
        code: String,
        redirectURL: URL,
        oauthClient: AntigravityOAuthClient) async throws -> TokenResponse
    {
        var request = URLRequest(url: AntigravityOAuthConfig.tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([
            "code": code,
            "client_id": oauthClient.clientID,
            "client_secret": oauthClient.clientSecret,
            "redirect_uri": redirectURL.absoluteString,
            "grant_type": "authorization_code",
        ])

        let (data, response) = try await ProviderHTTPClient.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AntigravityLoginError.failed("Invalid token response.")
        }
        guard httpResponse.statusCode == 200 else {
            throw AntigravityLoginError.failed(Self.tokenExchangeFailureMessage(
                data: data, statusCode: httpResponse.statusCode))
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw AntigravityLoginError.failed("Could not decode token response.")
        }
    }

    static func tokenExchangeFailureMessage(data: Data, statusCode: Int) -> String {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if body?["error"] as? String == "invalid_client" {
            return """
            Google rejected the Antigravity OAuth client (invalid_client). Update Antigravity.app, or set \
            ANTIGRAVITY_OAUTH_CLIENT_ID and ANTIGRAVITY_OAUTH_CLIENT_SECRET to a matching pair before retrying.
            """
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "HTTP \(statusCode)"
    }

    private static func fetchUserEmail(accessToken: String) async throws -> String? {
        var request = URLRequest(url: AntigravityOAuthConfig.userInfoURL)
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await ProviderHTTPClient.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                return nil
            }
            let userInfo = try JSONDecoder().decode(UserInfoResponse.self, from: data)
            let email = userInfo.email?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (email?.isEmpty == false) ? email : nil
        } catch {
            return nil
        }
    }

    private static func formBody(_ values: [String: String]) -> Data? {
        values
            .map { key, value in
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? key
                let encodedValue = value.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? value
                return "\(encodedKey)=\(encodedValue)"
            }
            .joined(separator: "&")
            .data(using: .utf8)
    }
}

private enum AntigravityLoginError: LocalizedError {
    case invalidAuthorizationURL
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidAuthorizationURL:
            "Could not build the Antigravity login URL."
        case let .failed(message):
            message
        }
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int
    let idToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case idToken = "id_token"
    }
}

private struct UserInfoResponse: Decodable {
    let email: String?
}

extension CharacterSet {
    fileprivate static let urlQueryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        return allowed
    }()
}
