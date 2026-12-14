import Foundation

#if os(macOS)
import SweetCookieKit

// MARK: - Abacus Cookie Importer

public enum AbacusCookieImporter {
    private static let log = CodexBarLog.logger(LogCategories.provider(.abacus, scope: "cookie"))
    private static let cookieClient = BrowserCookieClient()
    private static let cookieDomains = ["abacus.ai", "apps.abacus.ai"]
    private static let cookieImportOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.abacus]?.browserCookieOrder ?? Browser.defaultImportOrder

    /// Keep "token" alone out of the match because it also catches CSRF cookies.
    private static let sessionCookieSubstrings = ["session", "auth", "sid", "jwt"]

    /// Cookie name prefixes that indicate a non-session cookie even when a
    /// substring match would otherwise accept it (e.g. "csrftoken").
    private static let excludedCookiePrefixes = ["csrf", "_ga", "_gid", "tracking", "analytics"]

    public typealias SessionInfo = BrowserCookieImportSupport.SessionInfo<AbacusCookieImporter>

    /// Returns all candidate sessions across browsers/profiles, ordered by
    /// import priority.  Callers should try each in turn so that a stale
    /// session in the first source doesn't block a valid one further down.
    ///
    /// Pass an empty list to use the full descriptor-defined import order.
    public static func importSessions(
        browserDetection: BrowserDetection = BrowserDetection(),
        preferredBrowsers: [Browser] = [.chrome],
        logger: ((String) -> Void)? = nil) -> [SessionInfo]
    {
        var candidates: [SessionInfo] = []
        let installedBrowsers = preferredBrowsers.isEmpty
            ? self.cookieImportOrder.cookieImportCandidates(using: browserDetection)
            : preferredBrowsers.cookieImportCandidates(using: browserDetection)

        for browserSource in installedBrowsers {
            do {
                let query = BrowserCookieQuery(domains: self.cookieDomains)
                let sources = try Self.cookieClient.codexBarRecords(
                    matching: query,
                    in: browserSource,
                    logger: { msg in self.emit(msg, logger: logger) })
                for source in sources where !source.records.isEmpty {
                    let httpCookies = BrowserCookieClient.makeHTTPCookies(source.records, origin: query.origin)
                    guard !httpCookies.isEmpty else { continue }

                    guard Self.containsSessionCookie(httpCookies) else {
                        self.emit(
                            "Skipping \(source.label): no session cookie found",
                            logger: logger)
                        continue
                    }

                    self.emit(
                        "Found \(httpCookies.count) session cookies in \(source.label)",
                        logger: logger)
                    candidates.append(SessionInfo(cookies: httpCookies, sourceLabel: source.label))
                }
            } catch {
                BrowserCookieAccessGate.recordIfNeeded(error)
                self.emit(
                    "\(browserSource.displayName) cookie import failed: \(error.localizedDescription)",
                    logger: logger)
            }
        }

        return candidates
    }

    private static func containsSessionCookie(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains { cookie in
            let lower = cookie.name.lowercased()
            if lower == "access_token" { return true }
            if self.excludedCookiePrefixes.contains(where: { lower.hasPrefix($0) }) { return false }
            return self.sessionCookieSubstrings.contains { lower.contains($0) }
        }
    }

    private static func emit(_ message: String, logger: ((String) -> Void)?) {
        logger?("[abacus-cookie] \(message)")
        self.log.debug(message)
    }
}
#endif
