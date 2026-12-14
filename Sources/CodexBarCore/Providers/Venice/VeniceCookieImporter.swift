import Foundation

#if os(macOS)
import SweetCookieKit

public enum VeniceCookieImporter {
    private static let log = CodexBarLog.logger(LogCategories.provider(.venice, scope: "cookie"))
    private static let cookieClient = BrowserCookieClient()
    private static let cookieDomains = ["venice.ai"]
    private static let cookieImportOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.venice]?.browserCookieOrder ?? Browser.defaultImportOrder

    static func sessionCandidates(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil,
        loadRecords: @escaping (Browser, BrowserCookieQuery, ((String) -> Void)?) throws
            -> [BrowserCookieStoreRecords] = { try cookieClient.codexBarRecords(matching: $1, in: $0, logger: $2) })
        throws -> AnySequence<VeniceResolvedSession>
    {
        let log: (String) -> Void = { message in
            logger?("[venice-cookie] \(message)")
            self.log.debug("\(message)")
        }
        return try BrowserCookieImportSupport.collectSessions(
            from: self.cookieImportOrder.lazyCookieImportCandidates(using: browserDetection),
            missingError: VeniceUsageError.missingCredentials,
            logger: log,
            load: { browser in
                let query = BrowserCookieQuery(domains: self.cookieDomains, domainMatch: .exact)
                let sources = try loadRecords(browser, query, log)
                return BrowserCookieProfiles.merge(sources).compactMap { profile in
                    let records = profile.records.filter { VeniceCookieHeader.isSessionCookieName($0.name) }
                    guard !records.isEmpty else { return nil }
                    let cookies = BrowserCookieClient.makeHTTPCookies(records, origin: query.origin)
                    guard let header = VeniceCookieHeader.header(from: cookies) else { return nil }
                    let names = Set(cookies.map(\.name)).sorted().joined(separator: ", ")
                    log("Found Venice session cookie (\(names)) in \(profile.label)")
                    return VeniceResolvedSession(cookieHeader: header, sourceLabel: profile.label)
                }
            })
    }
}
#endif
