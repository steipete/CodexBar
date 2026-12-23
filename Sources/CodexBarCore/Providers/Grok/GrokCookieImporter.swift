import Foundation

#if os(macOS)
import SweetCookieKit

enum GrokCookieImporter {
    private static let log = CodexBarLog.logger(LogCategories.providers)
    private static let cookieClient = BrowserCookieClient()
    private static let cookieDomains = ["grok.com"]
    private static let cookieImportOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.grok]?.browserCookieOrder ?? Browser.defaultImportOrder

    typealias SessionInfo = BrowserCookieImportSupport.SessionInfo<GrokCookieImporter>

    static func sessionCandidates(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil,
        loadRecords: @escaping (Browser, BrowserCookieQuery, ((String) -> Void)?) throws
            -> [BrowserCookieStoreRecords] = { try cookieClient.codexBarRecords(matching: $1, in: $0, logger: $2) })
        throws -> AnySequence<SessionInfo>
    {
        try BrowserCookieImportSupport.collectSessions(
            from: self.cookieImportOrder.lazyCookieImportCandidates(using: browserDetection),
            missingError: GrokWebBillingError.missingCredentials,
            logger: { self.emit($0, logger: logger) },
            load: { try self.sessions(from: $0, logger: logger, loadRecords: loadRecords) })
    }

    private static func sessions(
        from browserSource: Browser,
        logger: ((String) -> Void)?,
        loadRecords: (Browser, BrowserCookieQuery, ((String) -> Void)?) throws -> [BrowserCookieStoreRecords])
        throws -> [SessionInfo]
    {
        let query = BrowserCookieQuery(domains: self.cookieDomains)
        let log: (String) -> Void = { msg in self.emit(msg, logger: logger) }
        let sources = try loadRecords(browserSource, query, log)

        var sessions: [SessionInfo] = []

        for profile in BrowserCookieProfiles.merge(sources) {
            let label = profile.label
            let mergedRecords = profile.records
            guard mergedRecords.contains(where: { $0.name == "sso" || $0.name == "sso-rw" }) else { continue }
            let httpCookies = BrowserCookieClient.makeHTTPCookies(mergedRecords, origin: query.origin)
            guard !httpCookies.isEmpty else { continue }
            log("Found Grok session cookies in \(label)")
            sessions.append(SessionInfo(cookies: httpCookies, sourceLabel: label))
        }
        return sessions
    }

    /// `sessionCandidates` throws unless some browser holds a session, so a returned sequence is never empty.
    static func hasSession(browserDetection: BrowserDetection) -> Bool {
        (try? self.sessionCandidates(browserDetection: browserDetection)) != nil
    }

    private static func emit(_ message: String, logger: ((String) -> Void)?) {
        logger?("[grok-cookie] \(message)")
        self.log.debug("\(message)")
    }
}
#endif
