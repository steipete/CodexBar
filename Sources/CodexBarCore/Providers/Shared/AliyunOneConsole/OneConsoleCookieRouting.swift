import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension HTTPURLResponse {
    var isQwenLoginRedirect: Bool {
        self.isAlibabaLoginRedirect || self.isLoginRedirect(to: ["login.qwencloud.com", "account.alibabacloud.com"])
    }

    var isAlibabaLoginRedirect: Bool {
        self.isLoginRedirect(to: ["signin.aliyun.com", "account.aliyun.com", "passport.alibabacloud.com"])
    }
}

/// Redirect policy for Aliyun OneConsole sessions with distinct dashboard and API cookie scopes.
///
/// Trusted dashboard/API redirects receive the matching cookie header. Cross-origin
/// redirects are followed only as credential-free GET/HEAD navigations; body-bearing
/// redirects are rejected so a 307/308 cannot forward `sec_token` or request parameters.
public struct OneConsoleCookieRouting: Sendable {
    private static let redirectStatusCodes: Set<Int> = [301, 302, 303, 307, 308]

    public let apiURL: URL
    public let dashboardURL: URL
    public let apiCookieHeader: String
    public let dashboardCookieHeader: String

    public init(
        apiURL: URL,
        dashboardURL: URL,
        apiCookieHeader: String,
        dashboardCookieHeader: String)
    {
        self.apiURL = apiURL
        self.dashboardURL = dashboardURL
        self.apiCookieHeader = apiCookieHeader
        self.dashboardCookieHeader = dashboardCookieHeader
    }

    public func redirectedRequest(
        forRedirectFrom original: URLRequest,
        response: HTTPURLResponse,
        to redirected: URLRequest) -> URLRequest?
    {
        guard Self.redirectStatusCodes.contains(response.statusCode),
              let originalURL = original.url, Self.isHTTPSWithoutUserInfo(originalURL),
              let redirectedURL = redirected.url, Self.isHTTPSWithoutUserInfo(redirectedURL), redirectedURL.host != nil
        else { return nil }

        let sourceURL = response.url ?? originalURL
        guard Self.isHTTPSWithoutUserInfo(sourceURL) else { return nil }
        let targetsAPI = Self.isSameOrigin(redirectedURL, self.apiURL)
        let targetsDashboard = Self.isSameOrigin(redirectedURL, self.dashboardURL)
        guard targetsAPI || targetsDashboard else { return Self.sanitizedNavigation(from: redirected) }
        // Stop an external login host from restoring credentials through a chain of return redirects.
        guard Self.isSameOrigin(sourceURL, self.apiURL) || Self.isSameOrigin(sourceURL, self.dashboardURL)
        else { return nil }
        let acceptsHTML = original.value(forHTTPHeaderField: "Accept")?.contains("text/html") == true
        var routed = redirected
        if !Self.isSameOrigin(sourceURL, redirectedURL) {
            guard let sanitized = Self.sanitizedNavigation(from: redirected) else { return nil }
            routed = sanitized
        }
        if targetsAPI,
           redirectedURL.path == self.apiURL.path,
           !acceptsHTML
        {
            routed.setValue(self.apiCookieHeader, forHTTPHeaderField: "Cookie")
            return routed
        }
        if targetsDashboard {
            routed.setValue(self.dashboardCookieHeader, forHTTPHeaderField: "Cookie")
            return routed
        }

        return Self.sanitizedNavigation(from: routed)
    }

    private static func isHTTPSWithoutUserInfo(_ url: URL) -> Bool {
        url.scheme?.caseInsensitiveCompare("https") == .orderedSame && url.user == nil && url.password == nil
    }

    private static func sanitizedNavigation(from request: URLRequest) -> URLRequest? {
        let method = request.httpMethod?.uppercased() ?? "GET"
        guard let url = request.url, method == "GET" || method == "HEAD",
              request.httpBody == nil, request.httpBodyStream == nil else { return nil }
        var sanitized = URLRequest(
            url: url,
            cachePolicy: request.cachePolicy,
            timeoutInterval: request.timeoutInterval)
        sanitized.httpMethod = method
        for header in ["Accept", "Accept-Language", "User-Agent"] {
            if let value = request.value(forHTTPHeaderField: header) {
                sanitized.setValue(value, forHTTPHeaderField: header)
            }
        }
        return sanitized
    }

    private static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        // Both URLs must be HTTPS to match, so a missing port means 443.
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && (lhs.port ?? 443) == (rhs.port ?? 443)
    }
}
