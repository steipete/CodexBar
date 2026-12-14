import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Qwen Cloud cookie-header pair.
///
/// Wraps the shared `OneConsoleCookieHeaders` so the rest of the codebase
/// keeps referring to `QwenCloudCookieHeaders`. The cached-header round-trip
/// uses a namespace unique to Qwen Cloud so it can never collide with
/// Alibaba Token Plan or another provider's cached entry.
public typealias QwenCloudCookieHeaders = OneConsoleCookieHeaders

extension OneConsoleCookieHeaders {
    static let qwenCloudCacheNamespace = "qwen_cloud"

    public init?(qwenCloudCachedHeader raw: String?) {
        self.init(cachedHeader: raw, cacheNamespace: Self.qwenCloudCacheNamespace)
    }

    public func cacheQwenCloudCookieHeader() -> String {
        self.cacheCookieHeader(namespace: Self.qwenCloudCacheNamespace)
    }
}

enum QwenCloudCookieHeader {
    static func headers(
        from cookies: [HTTPCookie],
        environment: [String: String] = ProcessInfo.processInfo.environment) -> QwenCloudCookieHeaders?
    {
        guard let apiHeader = OneConsoleCookieHeaderBuilder.header(
            from: cookies,
            targetURL: QwenCloudUsageFetcher.resolveQuotaURL(environment: environment)),
            let dashboardHeader = OneConsoleCookieHeaderBuilder.header(
                from: cookies,
                targetURL: QwenCloudUsageFetcher.dashboardURL(environment: environment))
        else {
            return nil
        }
        return QwenCloudCookieHeaders(apiCookieHeader: apiHeader, dashboardCookieHeader: dashboardHeader)
    }
}
