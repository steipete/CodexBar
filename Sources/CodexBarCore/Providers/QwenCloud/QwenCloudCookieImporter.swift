#if os(macOS)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SweetCookieKit

/// Qwen Cloud (`home.qwencloud.com` / `cs-data.qwencloud.com`) uses Aliyun one-console
/// session cookies scoped to `qwencloud.com` domains.
public enum QwenCloudCookieImport {
    static let cookieDomains: [String] = [
        "qwencloud.com",
        "home.qwencloud.com",
        "account.qwencloud.com",
        "signin.qwencloud.com",
        "www.qwencloud.com",
    ]

    /// Cookie names that prove an authenticated Qwen Cloud session. Locale
    /// preferences, account-id markers, and CSRF tokens are intentionally
    /// excluded: a browser profile that merely visited qwencloud.com already
    /// carries them while logged out, and treating such a profile as
    /// authenticated would make the fetcher send a ticketless request, receive
    /// `loginRequired`, and keep re-importing the same profile forever.
    static let authTicketCookies: Set<String> = [
        "login_aliyunid_ticket",
        "login_qwencloud_ticket",
        "qwen_sso_ticket",
    ]

    public static func importSession(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil,
        importOrder: BrowserCookieImportOrder = Browser.defaultImportOrder)
        throws -> AliyunOneConsoleCookieImporter.SessionInfo
    {
        try AliyunOneConsoleCookieImporter.importSession(
            browserDetection: browserDetection,
            domains: self.cookieDomains,
            isAuthenticatedSession: { self.isAuthenticatedSession(cookies: $0) },
            logPrefix: "qwen-cloud-cookie",
            sessionLabel: "Qwen Cloud",
            importOrder: importOrder,
            logger: logger)
    }

    static func isAuthenticatedSession(cookies: [HTTPCookie], now: Date = Date()) -> Bool {
        let targets = [
            QwenCloudUsageFetcher.dashboardURL(environment: [:]),
            QwenCloudUsageFetcher.resolveQuotaURL(environment: [:]),
        ]
        return cookies.contains { cookie in
            guard self.authTicketCookies.contains(cookie.name),
                  !cookie.value.isEmpty,
                  cookie.expiresDate ?? .distantFuture > now
            else { return false }
            return targets.contains { OneConsoleCookieHeaderBuilder.matchesRequestURL(cookie: cookie, url: $0) }
        }
    }
}
#endif
