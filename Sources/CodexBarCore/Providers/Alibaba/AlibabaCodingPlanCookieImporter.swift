import Foundation

#if os(macOS)
import SweetCookieKit

/// Alibaba-specific entry point for the shared OneConsole cookie importer.
public enum AlibabaCodingPlanCookieImporter {
    public typealias SessionInfo = AliyunOneConsoleCookieImporter.SessionInfo

    static let importOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.alibaba]?.browserCookieOrder ?? Browser.defaultImportOrder

    private static let cookieDomains = [
        "bailian-singapore-cs.alibabacloud.com",
        "bailian-cs.console.aliyun.com",
        "bailian-beijing-cs.aliyuncs.com",
        "modelstudio.console.alibabacloud.com",
        "bailian.console.aliyun.com",
        "free.aliyun.com",
        "account.aliyun.com",
        "signin.aliyun.com",
        "passport.alibabacloud.com",
        "console.alibabacloud.com",
        "console.aliyun.com",
        "alibabacloud.com",
        "aliyun.com",
    ]

    #if DEBUG
    typealias SessionOverride = (([HTTPCookie]) -> Bool, ((String) -> Void)?) throws -> SessionInfo

    final class ImportSessionOverrideStore: @unchecked Sendable {
        let importSession: SessionOverride

        init(importSession: @escaping SessionOverride) {
            self.importSession = importSession
        }
    }

    @TaskLocal private static var taskImportSessionOverrideStore: ImportSessionOverrideStore?

    static func withImportSessionOverrideForTesting<T>(
        _ override: SessionOverride?,
        operation: () throws -> T) rethrows -> T
    {
        try self.$taskImportSessionOverrideStore.withValue(override.map(ImportSessionOverrideStore.init)) {
            try operation()
        }
    }

    static func withImportSessionOverrideForTesting<T>(
        _ override: SessionOverride?,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$taskImportSessionOverrideStore.withValue(override.map(ImportSessionOverrideStore.init)) {
            try await operation()
        }
    }
    #endif

    public static func importSession(
        browserDetection: BrowserDetection,
        region: AlibabaCodingPlanAPIRegion? = nil,
        quotaURL: URL? = nil,
        dashboardURL: URL? = nil,
        logger: ((String) -> Void)? = nil) throws -> SessionInfo
    {
        let accepts: ([HTTPCookie]) -> Bool = { cookies in
            self.isAuthenticatedSession(cookies: cookies, region: region, quotaURL: quotaURL)
        }
        #if DEBUG
        if let override = self.taskImportSessionOverrideStore?.importSession {
            return try override(accepts, logger)
        }
        #endif
        let domains = self.cookieDomains(for: region, quotaURL: quotaURL, dashboardURL: dashboardURL)
        guard !domains.isEmpty else { throw AlibabaCodingPlanSettingsError.missingCookie() }
        do {
            return try AliyunOneConsoleCookieImporter.importSession(
                browserDetection: browserDetection,
                domains: domains,
                isAuthenticatedSession: accepts,
                logPrefix: "alibaba-cookie",
                sessionLabel: "Alibaba",
                importOrder: self.importOrder,
                logger: logger)
        } catch let error as AliyunOneConsoleCookieImportError {
            throw AlibabaCodingPlanSettingsError.missingCookie(details: error.details)
        }
    }

    static func cookieDomains(
        for region: AlibabaCodingPlanAPIRegion?, quotaURL: URL?, dashboardURL: URL?) -> [String]
    {
        guard let region else { return self.cookieDomains }
        let dashboard = dashboardURL?.host ?? region.consoleDomain
        let quota = (quotaURL ?? region.consoleRPCURL).host ?? ""
        return self.cookieDomains.filter { domain in
            self.matchesCookieDomain(dashboard, patterns: [domain]) ||
                self.matchesCookieDomain(quota, patterns: [domain])
        }
    }

    static func isAuthenticatedSession(
        cookies: [HTTPCookie], region: AlibabaCodingPlanAPIRegion? = nil, quotaURL: URL? = nil) -> Bool
    {
        let target = quotaURL ?? region?.consoleRPCURL
        let names = Set(cookies.compactMap { cookie -> String? in
            if let target, !OneConsoleCookieHeaderBuilder.matchesRequestURL(cookie: cookie, url: target) { return nil }
            guard !cookie.value.isEmpty, cookie.expiresDate ?? .distantFuture > Date() else { return nil }
            return cookie.name
        })
        let hasTicket = names.contains("login_aliyunid_ticket")
        let hasAccount =
            names.contains("login_aliyunid_pk") ||
            names.contains("login_current_pk") ||
            names.contains("login_aliyunid")
        return hasTicket && hasAccount
    }

    static func matchesCookieDomain(_ domain: String, patterns: [String] = Self.cookieDomains) -> Bool {
        AliyunOneConsoleCookieImporter.matchesCookieDomain(domain, patterns: patterns)
    }
}
#endif
