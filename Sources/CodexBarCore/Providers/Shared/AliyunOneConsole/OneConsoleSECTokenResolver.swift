import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Resolves the Aliyun OneConsole `sec_token` for a given authenticated
/// session. The token is required for every gateway API call; it lives
/// either in the dashboard HTML (as an inline JS constant), on the user-info
/// endpoint, or as a cookie scoped to the console host. Providers configure
/// which sources to probe and how to recognize their login page.
public struct OneConsoleSECTokenResolver: Sendable {
    public struct Configuration: Sendable {
        /// Resolves the dashboard URL for the current environment (host override aware).
        public let dashboardURL: @Sendable ([String: String]) -> URL
        /// Path under the dashboard host to the user-info JSON endpoint (typically "tool/user/info.json").
        public let userInfoPath: String
        /// Provider-specific login-page detector. OneConsole providers use
        /// different passport hosts and login markup, so the provider owns this
        /// classification instead of flattening alternatives into shared rules.
        public let isLoginPage: @Sendable (String) -> Bool
        /// Additional regex patterns the provider wants to try beyond the
        /// built-in set (secToken, sec_token, csrfToken).
        public let extraHTMLPatterns: [String]

        public init(
            dashboardURL: @escaping @Sendable ([String: String]) -> URL,
            userInfoPath: String,
            isLoginPage: @escaping @Sendable (String) -> Bool,
            extraHTMLPatterns: [String] = [])
        {
            self.dashboardURL = dashboardURL
            self.userInfoPath = userInfoPath
            self.isLoginPage = isLoginPage
            self.extraHTMLPatterns = extraHTMLPatterns
        }
    }

    public enum Source: String, Sendable {
        case dashboardHTML = "dashboard-html"
        case cookie
        case userInfo = "user-info"
    }

    public struct Resolved: Sendable, Equatable {
        public let value: String
        public let source: Source
    }

    public let configuration: Configuration

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public func resolve(
        cookieHeader: String,
        environment: [String: String],
        transport: any ProviderHTTPTransport) async throws -> Resolved
    {
        let dashboardURL = self.configuration.dashboardURL(environment)

        func fetch(_ url: URL, accept: String) async throws -> (Data, URLResponse) {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.setValue(accept, forHTTPHeaderField: "Accept")
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            return try await transport.data(for: request)
        }

        // Prefer the freshly injected dashboard token. Retain transport and server errors
        // in case neither fallback has a token.
        var dashboardFailure: Error = OneConsoleSECTokenError.notFound
        do {
            let (data, response) = try await fetch(dashboardURL, accept: "text/html,application/xhtml+xml")
            guard let http = response as? HTTPURLResponse, !(500...599).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            if http.statusCode == 200, let html = String(data: data, encoding: .utf8),
               !self.configuration.isLoginPage(html),
               let token = Self.extractToken(from: html, extraPatterns: self.configuration.extraHTMLPatterns)
            {
                return Resolved(value: token, source: .dashboardHTML)
            }
        } catch {
            if Self.isCancellationError(error) { throw error }
            dashboardFailure = error
        }

        try Task.checkCancellation()
        if let token = Self.secTokenCookieValue(from: cookieHeader, host: dashboardURL.host) {
            return Resolved(value: token, source: .cookie)
        }

        guard let host = dashboardURL.host else { throw dashboardFailure }
        var components = URLComponents()
        components.scheme = dashboardURL.scheme ?? "https"
        components.host = host
        components.port = dashboardURL.port
        components.path = self.configuration.userInfoPath
        guard let url = components.url else { throw dashboardFailure }

        do {
            let (data, response) = try await fetch(url, accept: "application/json, text/plain, */*")
            if (response as? HTTPURLResponse)?.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data),
               let token = OneConsoleJSON.findFirstString(
                   forKeys: ["secToken", "sec_token", "csrfToken", "token"],
                   in: OneConsoleJSON.expandEmbeddedJSON(json))
            {
                return Resolved(value: token, source: .userInfo)
            }
        } catch OneConsoleSECTokenError.notFound {
            // A retained dashboard failure is more accurate than missing credentials.
        }
        throw dashboardFailure
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private static func extractToken(from html: String, extraPatterns: [String]) -> String? {
        let patterns = [
            #""secToken"\s*:\s*"([^"]+)""#,
            #""sec_token"\s*:\s*"([^"]+)""#,
            #"secToken['"]?\s*[:=]\s*['"]([^'"]+)['"]"#,
            #"sec_token['"]?\s*[:=]\s*['"]([^'"]+)['"]"#,
            #"csrfToken['"]?\s*[:=]\s*['"]([^'"]+)['"]"#,
        ] + extraPatterns
        for pattern in patterns {
            if let token = Self.firstMatchGroup(pattern: pattern, in: html) { return token }
        }
        return nil
    }

    static func firstMatchGroup(pattern: String, in text: String) -> String? {
        OneConsoleJSON.string(TextParsing.firstCapture(pattern: pattern, text: text))
    }

    // MARK: - Cookie fallback

    private static func secTokenCookieValue(from cookieHeader: String, host: String?) -> String? {
        var fallback: String?
        for pair in CookieHeaderNormalizer.pairs(from: cookieHeader) {
            guard pair.name.lowercased() == "sec_token", !pair.value.isEmpty else { continue }
            if let host, pair.value.contains(host) {
                return pair.value
            }
            fallback = pair.value
        }
        return fallback
    }
}

public enum OneConsoleSECTokenError: LocalizedError, Sendable {
    case notFound

    public var errorDescription: String? {
        "sec_token not found in dashboard, cookies, or user-info"
    }
}
