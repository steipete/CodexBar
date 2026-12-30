import Foundation

#if os(macOS)
import SweetCookieKit

private let minimaxCookieImportOrder: BrowserCookieImportOrder =
    ProviderDefaults.metadata[.minimax]?.browserCookieOrder ?? Browser.defaultImportOrder

public enum MiniMaxCookieImporter {
    private static let log = CodexBarLog.logger(LogCategories.provider(.minimax, scope: "cookie"))
    private static let cookieClient = BrowserCookieClient()
    static var cookieQuery: BrowserCookieQuery {
        BrowserCookieQuery(
            domains: MiniMaxAPIRegion.allCases.flatMap(\.cookieDomains),
            domainMatch: .exact)
    }

    static func cookieQuery(for region: MiniMaxAPIRegion) -> BrowserCookieQuery {
        BrowserCookieQuery(domains: region.cookieDomains, domainMatch: .exact)
    }

    public typealias SessionInfo = BrowserCookieImportSupport.SessionInfo<MiniMaxCookieImporter>

    public static func importSessions(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        try Array(self.sessionCandidates(browserDetection: browserDetection, logger: logger))
    }

    public static func importSessions(
        region: MiniMaxAPIRegion,
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        try Array(self.sessionCandidates(region: region, browserDetection: browserDetection, logger: logger))
    }

    static func sessionCandidates(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil,
        loadRecords: ((Browser, BrowserCookieQuery, ((String) -> Void)?) throws -> [BrowserCookieStoreRecords])? = nil)
        throws -> AnySequence<SessionInfo>
    {
        try self.sessionCandidates(
            query: self.cookieQuery,
            browserDetection: browserDetection,
            logger: logger,
            loadRecords: loadRecords)
    }

    static func sessionCandidates(
        region: MiniMaxAPIRegion,
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil,
        loadRecords: ((Browser, BrowserCookieQuery, ((String) -> Void)?) throws -> [BrowserCookieStoreRecords])? = nil)
        throws -> AnySequence<SessionInfo>
    {
        try self.sessionCandidates(
            query: self.cookieQuery(for: region),
            browserDetection: browserDetection,
            logger: logger,
            loadRecords: loadRecords)
    }

    private static func sessionCandidates(
        query: BrowserCookieQuery,
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)?,
        loadRecords: ((Browser, BrowserCookieQuery, ((String) -> Void)?) throws -> [BrowserCookieStoreRecords])?)
        throws -> AnySequence<SessionInfo>
    {
        try BrowserCookieImportSupport.collectSessions(
            from: minimaxCookieImportOrder.lazyCookieImportCandidates(using: browserDetection),
            missingError: MiniMaxCookieImportError.noCookies,
            logger: { self.emit($0, logger: logger) },
            load: { try self.sessions(from: $0, query: query, logger: logger, loadRecords: loadRecords) })
    }

    public static func importSessions(
        from browserSource: Browser,
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        try self.sessions(from: browserSource, query: self.cookieQuery, logger: logger, loadRecords: nil)
    }

    public static func importSessions(
        from browserSource: Browser,
        region: MiniMaxAPIRegion,
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        try self.sessions(from: browserSource, query: self.cookieQuery(for: region), logger: logger, loadRecords: nil)
    }

    private static func sessions(
        from browserSource: Browser,
        query: BrowserCookieQuery,
        logger: ((String) -> Void)?,
        loadRecords: ((Browser, BrowserCookieQuery, ((String) -> Void)?) throws -> [BrowserCookieStoreRecords])?)
        throws -> [SessionInfo]
    {
        let log: (String) -> Void = { message in self.emit(message, logger: logger) }
        let records = try loadRecords?(browserSource, query, log)
            ?? self.cookieClient.codexBarRecords(matching: query, in: browserSource, logger: log)
        let profiles = BrowserCookieImportSupport.httpCookieProfiles(from: records, origin: query.origin)
        var sessions: [SessionInfo] = []
        for (label, httpCookies) in profiles {
            log("Found \(httpCookies.count) MiniMax cookies in \(label)")
            log("\(label) cookie names: \(self.cookieNames(from: httpCookies))")
            if let token = httpCookies.first(where: { $0.name == "HERTZ-SESSION" })?.value {
                let hint = token.contains(".") ? "jwt" : "opaque"
                log("\(label) HERTZ-SESSION: \(token.count) chars (\(hint))")
            }
            sessions.append(SessionInfo(cookies: httpCookies, sourceLabel: label))
        }
        return sessions
    }

    public static func hasSession(browserDetection: BrowserDetection, logger: ((String) -> Void)? = nil) -> Bool {
        (try? self.sessionCandidates(browserDetection: browserDetection, logger: logger)
            .contains(where: { _ in true })) ?? false
    }

    public static func hasSession(
        region: MiniMaxAPIRegion,
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) -> Bool
    {
        (try? self.sessionCandidates(region: region, browserDetection: browserDetection, logger: logger)
            .contains(where: { _ in true })) ?? false
    }

    private static func cookieNames(from cookies: [HTTPCookie]) -> String {
        let names = Set(cookies.map { "\($0.name)@\($0.domain)" }).sorted()
        return names.joined(separator: ", ")
    }

    private static func emit(_ message: String, logger: ((String) -> Void)?) {
        logger?("[minimax-cookie] \(message)")
        self.log.debug(message)
    }
}

enum MiniMaxCookieImportError: LocalizedError {
    case noCookies

    var errorDescription: String? {
        switch self {
        case .noCookies:
            "No MiniMax session cookies found in browsers."
        }
    }
}
#endif
