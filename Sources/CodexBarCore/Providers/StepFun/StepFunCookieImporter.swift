import Foundation
#if os(macOS)
import SweetCookieKit
#endif

public enum StepFunCookieImporter {
    public struct SessionInfo: Sendable {
        public let token: String
        public let sourceLabel: String

        public init(token: String, sourceLabel: String) {
            self.token = token
            self.sourceLabel = sourceLabel
        }
    }

    #if os(macOS)
    private static let cookieClient = BrowserCookieClient()
    private static let cookieImportOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.stepfun]?.browserCookieOrder ?? Browser.defaultImportOrder

    static func sessionCandidates(
        browserDetection: BrowserDetection,
        region: StepFunRegion = .chinaMainland,
        logger: ((String) -> Void)? = nil,
        loadRecords: @escaping (Browser, BrowserCookieQuery, ((String) -> Void)?) throws
            -> [BrowserCookieStoreRecords] = { try cookieClient.codexBarRecords(matching: $1, in: $0, logger: $2) })
        throws -> AnySequence<SessionInfo>
    {
        try BrowserCookieImportSupport.collectSessions(
            from: self.cookieImportOrder.lazyCookieImportCandidates(using: browserDetection),
            missingError: StepFunUsageError.missingCredentials,
            logger: { logger?("[stepfun-cookie] \($0)") },
            load: { browser in
                let query = self.cookieQuery(region: region)
                return try self.sessionInfos(from: loadRecords(browser, query, logger), region: region)
            })
    }

    static func sessionInfos(
        from sources: [BrowserCookieStoreRecords],
        region: StepFunRegion = .chinaMainland) -> [SessionInfo]
    {
        BrowserCookieProfiles.merge(sources).compactMap { profile in
            guard let record = profile.records
                .filter({ self.isApplicable($0, region: region) && $0.name == "Oasis-Token" })
                .max(by: { $0.path.count < $1.path.count })
            else {
                return nil
            }
            let token = StepFunTokenNormalizer.normalize(record.value)
            guard !token.isEmpty else { return nil }
            return SessionInfo(token: token, sourceLabel: profile.label)
        }
    }

    static func cookieQuery(
        region: StepFunRegion = .chinaMainland,
        referenceDate: Date = Date()) -> BrowserCookieQuery
    {
        BrowserCookieQuery(
            domains: region.cookieDomains,
            domainMatch: .exact,
            includeExpired: false,
            referenceDate: referenceDate)
    }

    private static func isApplicable(_ record: BrowserCookieRecord, region: StepFunRegion) -> Bool {
        let domain = record.domain.lowercased()
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        guard region.cookieDomains.contains(host) else { return false }

        let destination = "/api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit"
        let path = record.path.isEmpty ? "/" : record.path
        guard destination.hasPrefix(path) else { return false }
        return path == destination || path.hasSuffix("/") || destination.dropFirst(path.count).first == "/"
    }
    #endif
}
