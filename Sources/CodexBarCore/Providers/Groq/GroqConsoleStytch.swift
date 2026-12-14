import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Exchanges the long-lived Groq console session cookie (`stytch_session`,
/// ~30 days) for a fresh, short-lived session JWT via Stytch's B2B frontend
/// SDK endpoint — the same call the console web app makes. This keeps
/// background polling working even when no console tab is open to refresh the
/// short-lived `stytch_session_jwt` cookie on its own.
enum GroqConsoleStytch {
    /// Public (publishable) token for Groq's Stytch B2B project. Publishable by
    /// design — it only authorizes SDK calls from the allowed `console.groq.com`
    /// origin. Overridable in case Groq rotates it.
    static let defaultPublicToken = "public-token-live-58df57a9-a1f5-4066-bc0c-2ff942db684f"
    static let publicTokenEnvironmentKey = "GROQ_STYTCH_PUBLIC_TOKEN"
    static let baseURLEnvironmentKey = "GROQ_STYTCH_URL"
    private static let defaultBaseURL = "https://api.stytchb2b.groq.com"
    private static let origin = "https://console.groq.com"
    private static let sdkVersion = "5.43.0"

    private struct AuthenticateResponse: Decodable {
        struct Payload: Decodable {
            let sessionJWT: String?
            enum CodingKeys: String, CodingKey { case sessionJWT = "session_jwt" }
        }

        let data: Payload?
    }

    static func refreshSessionJWT(
        sessionToken: String,
        environment: [String: String],
        transport: any ProviderHTTPTransport) async throws -> String
    {
        let token = sessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GroqConsoleError.missingSession }

        let publicToken = GroqConsoleSession.trimmed(environment[self.publicTokenEnvironmentKey]) ?? self
            .defaultPublicToken
        let base = GroqConsoleSession.trimmed(environment[self.baseURLEnvironmentKey]) ?? self.defaultBaseURL
        guard let url = URL(string: base + "/sdk/v1/b2b/sessions/authenticate") else {
            throw GroqConsoleError.invalidSession("invalid Stytch URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        // Stytch SDK auth: Basic base64(publicToken:sessionToken).
        let credential = Data("\(publicToken):\(token)".utf8).base64EncodedString()
        request.setValue("Basic \(credential)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(self.origin, forHTTPHeaderField: "Origin")
        request.setValue(self.origin, forHTTPHeaderField: "X-SDK-Parent-Host")
        request.setValue(self.sdkClientHeader(), forHTTPHeaderField: "X-SDK-Client")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "session_token": token,
            "session_duration_minutes": 30,
        ])

        let response = try await transport.response(for: request)
        guard (200..<300).contains(response.statusCode) else {
            let summary = String(bytes: response.data.prefix(300), encoding: .utf8) ?? ""
            if response.statusCode == 401 || response.statusCode == 403 {
                throw GroqConsoleError.accessDenied(summary)
            }
            throw GroqConsoleError.apiError("Stytch HTTP \(response.statusCode): \(summary)")
        }

        guard let jwt = self.sessionJWT(from: response, url: url) else {
            throw GroqConsoleError.parseFailed("Stytch response missing session_jwt")
        }
        return jwt
    }

    /// Stytch now returns an empty `session_jwt` in the body and delivers the
    /// JWT only as a `stytch_session_jwt` Set-Cookie, so fall back to that.
    static func sessionJWT(from response: ProviderHTTPResponse, url: URL) -> String? {
        let body = try? JSONDecoder().decode(AuthenticateResponse.self, from: response.data)
        if let jwt = GroqConsoleSession.trimmed(body?.data?.sessionJWT) { return jwt }

        let headers = response.response.allHeaderFields.reduce(into: [String: String]()) { result, field in
            if let key = field.key as? String, let value = field.value as? String { result[key] = value }
        }
        let cookieJWT = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
            .first { $0.name == GroqConsoleSession.jwtCookieName }?.value
        return GroqConsoleSession.trimmed(cookieJWT)
    }

    /// Base64 telemetry blob the Stytch SDK expects; identifies the calling app
    /// by hostname (matched against the project's allowed domains).
    private static func sdkClientHeader() -> String {
        let blob = "{\"app\":{\"identifier\":\"console.groq.com\"}," +
            "\"sdk\":{\"identifier\":\"Stytch.js Javascript SDK\",\"version\":\"\(self.sdkVersion)\"}}"
        return Data(blob.utf8).base64EncodedString()
    }
}
