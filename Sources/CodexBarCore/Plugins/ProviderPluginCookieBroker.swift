import Foundation

#if os(macOS)
import SweetCookieKit
#endif

/// One origin-bound candidate. Its opaque ID prevents a late rejection from targeting its successor.
public struct ProviderPluginCookieSession: Codable, Equatable, Sendable {
    public let id: String
    public let header: String
    public let source: String
    public let origin: String
    public let cachedAt: TimeInterval?
    public let records: [ProviderPluginCookieRecord]?
    let headersByHost: [String: String]?
    let cacheKey: String?
    let permitsEmptyHosts: Set<String>

    public init(
        header: String,
        source: String,
        origin: String,
        id: String = UUID().uuidString,
        cachedAt: TimeInterval? = nil,
        records: [ProviderPluginCookieRecord]? = nil,
        headersByHost: [String: String]? = nil,
        cacheKey: String? = nil,
        permitsEmptyHosts: Set<String> = [])
    {
        self.id = id
        self.header = header
        self.source = source
        self.origin = origin
        self.cachedAt = cachedAt
        self.records = records
        self.headersByHost = headersByHost
        self.cacheKey = cacheKey
        self.permitsEmptyHosts = permitsEmptyHosts
    }

    var redactionValues: [String] {
        let headers = [self.header] + Array(self.headersByHost?.values ?? [:].values)
        return headers + headers.flatMap { CookieHeaderNormalizer.pairs(from: $0).map(\.value) }
            + (self.records ?? []).map(\.value)
    }

    func json(opaque: Bool = false) throws -> String {
        var value: [String: Any] = ["id": self.id, "source": self.source, "origin": self.origin]
        if !opaque { value["header"] = self.header }
        if let cachedAt { value["cachedAt"] = cachedAt }
        if let cacheKey { value["cacheKey"] = cacheKey }
        let data = try JSONSerialization.data(withJSONObject: value)
        guard let json = String(data: data, encoding: .utf8) else {
            throw ProviderPluginError.secretAccess("cookie session encoding failed")
        }
        return json
    }
}

final class ProviderPluginCookieBroker: @unchecked Sendable {
    typealias BatchImporter = @Sendable (String, Int) throws -> [(header: String, source: String)]?
    typealias JarImporter = @Sendable (Int) throws -> [ProviderPluginCookieSession]?

    private struct Issued {
        let session: ProviderPluginCookieSession
        let cacheEntry: CookieHeaderCache.Entry?
        let cacheScope: CookieHeaderCache.Scope?
    }

    private let provider: UsageProvider
    private let domains: Set<String>
    private let settings: ProviderSettingsSnapshot.CookieProviderSettings
    private let importer: BatchImporter
    private var importBatches: [String: Int] = [:]
    private var exhaustedImports = Set<String>()
    private let lock = NSLock()
    private let accessFailureLock = NSLock()
    private var cookieAccessFailure: ProviderFetchClassifiedError?
    #if os(macOS)
    private var browserAccessFailures: [(browser: Browser, profileDenied: Bool)] = []
    #endif
    private var observed: [String: Issued] = [:]
    private var issuedSessions: [String: Issued] = [:]
    private var visited = Set<String>()
    private var imported: [String: [(header: String, source: String)]] = [:]
    private var seen: [String: Set<String>] = [:]
    private var manualDomain: String?
    private let jarImporter: JarImporter?
    private var jarCandidates: [ProviderPluginCookieSession] = []
    private var jarImportBatch: Int? = 0
    private let persistent: ProviderPluginPersistentCookies?
    private let policy: ProviderPluginCookiePolicy?
    private let selectedProfile: ProviderPluginSelectedProfile?
    private let legacyUnscopedCacheDomain: String?

    convenience init(
        provider: UsageProvider,
        domains: Set<String>,
        context: ProviderFetchContext,
        importer: BatchImporter? = nil,
        policy: ProviderPluginCookiePolicy? = nil,
        legacyUnscopedCacheDomain: String? = nil,
        settingsOverride: ProviderSettingsSnapshot.CookieProviderSettings? = nil)
    {
        let interaction = ProviderInteractionContext.current
        let canImport = policy?.allowsImportAttempt(runtime: context.runtime, interaction: interaction)
            ?? (context.runtime == .app && interaction == .userInitiated)
        let jarImporter: JarImporter? = if policy != nil {
            { batch in
                guard canImport else { return nil }
                return try Self.importCookieJars(
                    provider: provider, domains: domains, browserDetection: context.browserDetection, batch: batch)
            }
        } else {
            nil
        }
        self.init(
            provider: provider,
            domains: domains,
            settings: settingsOverride ?? context.settings.flatMap {
                ProviderDescriptorRegistry.descriptor(for: provider).settingsSection.cookieSettings(from: $0)
            } ?? .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: importer ?? { domain, batch in
                try Self.importCookieHeaders(
                    provider: provider, domain: domain, browserDetection: context.browserDetection, batch: batch)
            },
            jarImporter: jarImporter,
            policy: policy,
            background: ProviderInteractionContext.current != .userInitiated,
            legacyUnscopedCacheDomain: legacyUnscopedCacheDomain)
    }

    init(
        provider: UsageProvider,
        domains: Set<String>,
        settings: ProviderSettingsSnapshot.CookieProviderSettings,
        batches: @escaping BatchImporter,
        jarImporter: JarImporter? = nil,
        policy: ProviderPluginCookiePolicy? = nil,
        background: Bool = false,
        sessionFileURL: URL? = nil,
        profileReader: ProviderPluginSelectedProfile.Reader? = nil,
        legacyUnscopedCacheDomain: String? = nil)
    {
        self.provider = provider
        self.domains = domains
        self.settings = settings
        #if os(macOS)
        let importBatch = BrowserCookieAccessGate.operationPreservingAccessContext { (input: (String, Int)) in
            try batches(input.0, input.1)
        }
        self.importer = { try importBatch(($0, $1)) }
        self.jarImporter = jarImporter.map { BrowserCookieAccessGate.operationPreservingAccessContext($0) }
        #else
        self.importer = batches
        self.jarImporter = jarImporter
        #endif
        self.policy = policy
        self.selectedProfile = policy.flatMap {
            $0.selectedProfile ? ProviderPluginSelectedProfile(
                provider: provider,
                profile: settings.selectedBrowserProfile,
                policy: $0,
                domains: domains,
                reader: profileReader) : nil
        }
        self.persistent = policy.flatMap {
            $0.cache == .validatedSingleEntry
                ? ProviderPluginPersistentCookies(
                    provider: provider,
                    policy: $0,
                    background: background,
                    fileURL: sessionFileURL)
                : nil
        }
        let normalizedLegacyDomain = legacyUnscopedCacheDomain.map(Self.normalizedDomain)
        self.legacyUnscopedCacheDomain = normalizedLegacyDomain.flatMap { domains.contains($0) ? $0 : nil }
    }

    var cookieSource: ProviderCookieSource {
        self.settings.cookieSource
    }

    func finish(_ result: Result<ProviderPluginResult, Error>) throws -> ProviderPluginResult {
        try self.lock.withLock {
            let result = result.mapError { self.preferredFailure(over: $0) }
            return try self.selectedProfile?.finish(result) ?? result.get()
        }
    }

    func cookieHeader(domain: String) throws -> String {
        try self.lock.withLock {
            try self.validate(domain)
            guard self.jarImporter == nil, self.selectedProfile == nil else {
                throw ProviderPluginError.secretAccess("cookie jars do not expose headers")
            }
            if let issued = self.observed[domain] { return issued.session.header }
            guard let session = try self.advance(domain: domain) else {
                if let failure = self.accessFailureLock.withLock({ self.cookieAccessFailure }) { throw failure }
                throw ProviderPluginError.secretAccess("no session cookies were found for this domain")
            }
            return session.header
        }
    }

    func nextSession(domain: String, cachedOnly: Bool = false) throws -> ProviderPluginCookieSession? {
        try self.lock.withLock {
            try self.validate(domain)
            return try self.advance(domain: domain, cachedOnly: cachedOnly)
        }
    }

    func acceptCookie(domain: String, id: String) throws {
        try self.lock.withLock {
            try self.validate(domain)
            guard let persistent else { throw ProviderPluginError.secretAccess("cookie persistence is not declared") }
            try persistent.accept(domain: domain, id: id)
        }
    }

    func rejectCookie(domain: String, id: String? = nil) {
        self.lock.withLock {
            if let persistent, let id {
                persistent.reject(domain: domain, id: id)
                return
            }
            guard self.domains.contains(domain),
                  let issued = id.flatMap({ self.issuedSessions[$0] }) ?? self.observed[domain],
                  id == nil || id == issued.session.id,
                  issued.session.origin == "https://\(domain)" else { return }
            if self.observed[domain]?.session.id == issued.session.id { self.observed[domain] = nil }
            self.issuedSessions[issued.session.id] = nil
            if let expected = issued.cacheEntry {
                CookieHeaderCache.clearIfCurrent(provider: self.provider, scope: issued.cacheScope, expected: expected)
            }
        }
    }

    func preferredFailure(over error: Error) -> Error {
        guard let classified = error as? ProviderFetchClassifiedError,
              classified.kind == .missingCredential || classified.kind == .authenticationExpired
        else { return error }
        return self.accessFailureLock.withLock { self.cookieAccessFailure as Error? } ?? error
    }

    private func importCandidates<Candidate>(_ operation: () throws -> [Candidate]?) throws -> [Candidate]? {
        #if os(macOS)
        return try BrowserCookieAccessGate.withAccessFailureObserver {
            self.recordAccessFailure(for: $0, profileDenied: $1)
        } operation: {
            do {
                return try operation()
            } catch let error as BrowserCookieError {
                guard case .accessDenied = error else { throw error }
                BrowserCookieAccessGate.recordIfNeeded(error)
                return []
            }
        }
        #else
        return try operation()
        #endif
    }

    #if os(macOS)
    private func recordAccessFailure(for browser: Browser, profileDenied: Bool) {
        self.accessFailureLock.withLock {
            if let index = self.browserAccessFailures.firstIndex(where: { $0.browser == browser }) {
                // A decryption denial supersedes a skipped profile only for the same browser.
                self.browserAccessFailures[index].profileDenied =
                    self.browserAccessFailures[index].profileDenied && profileDenied
            } else {
                self.browserAccessFailures.append((browser: browser, profileDenied: profileDenied))
            }
            let message = self.browserAccessFailures
                .sorted { $0.profileDenied && !$1.profileDenied }
                .map { failure in
                    if failure.browser == .safari {
                        return "Safari cookies need Full Disk Access for CodexBar in System Settings → "
                            + "Privacy & Security → Full Disk Access, then refresh."
                    }
                    if failure.profileDenied {
                        return "Cannot read \(failure.browser.displayName)'s profile. In System Settings → "
                            + "Privacy & Security → Files & Folders, turn on \(failure.browser.displayName) "
                            + "under CodexBar, then refresh."
                    }
                    let permission = failure.browser.usesKeychainForCookieDecryption
                        ? "Keychain permission" : "browser permission"
                    return "\(failure.browser.displayName) cookie access needs \(permission) — "
                        + "use Refresh beside Cookie source or Refresh in the provider menu to allow it, "
                        + "or paste a Cookie header in Manual mode."
                }
                .joined(separator: " ")
            self.cookieAccessFailure = ProviderFetchClassifiedError(kind: .permissionDenied, message: message)
        }
    }
    #endif

    private func validate(_ domain: String) throws {
        guard self.domains.contains(domain) else {
            throw ProviderPluginError.secretAccess("cookie domain is not declared")
        }
        guard self.settings.cookieSource != .off else {
            throw ProviderPluginError.secretAccess("browser cookies are disabled for this provider")
        }
    }

    private func advance(domain: String, cachedOnly: Bool = false) throws -> ProviderPluginCookieSession? {
        self.observed[domain] = nil
        if let selectedProfile {
            guard self.settings.cookieSource == .auto else {
                throw ProviderPluginError.secretAccess("selected profiles require automatic browser cookies")
            }
            return try selectedProfile.next(domain: domain, cachedOnly: cachedOnly)
        }
        if self.settings.cookieSource == .manual {
            // Legacy origin-less headers are pinned to the first selected domain for this fetch.
            let origin = self.settings.manualCookieOrigin ?? self.manualDomain.map { "https://\($0)" }
            guard origin == nil || origin == "https://\(domain)",
                  !self.visited.contains(domain),
                  let header = CookieHeaderNormalizer.normalize(self.settings.manualCookieHeader)
                  ?? (self.policy?.missingCookies == .omit ? "" : nil)
            else { return nil }
            self.manualDomain = domain
            self.visited.insert(domain)
            return self.issue(header: header, source: "manual", domain: domain, cacheEntry: nil)
        }
        if let jarImporter {
            if let persistent {
                return try persistent.next(domain: domain, cachedOnly: cachedOnly) { batch in
                    try self.importCandidates { try jarImporter(batch) }
                }
            }
            guard !cachedOnly else { return nil }
            while true {
                if self.jarCandidates.isEmpty {
                    guard let batch = self.jarImportBatch else { return nil }
                    let candidates = try self.importCandidates { try jarImporter(batch) }
                    self.jarImportBatch = candidates == nil ? nil : batch + 1
                    self.jarCandidates = candidates ?? []
                    continue
                }
                let candidate = self.jarCandidates.removeFirst()
                let records = self.policy.map { $0.selected(candidate.records ?? [], domain: domain) } ?? candidate
                    .records
                if self.policy != nil, records == nil { continue }
                let session = ProviderPluginCookieSession(
                    header: "", source: candidate.source, origin: "https://\(domain)", records: records)
                let issued = Issued(session: session, cacheEntry: nil, cacheScope: nil)
                self.observed[domain] = issued
                self.issuedSessions[session.id] = issued
                return session
            }
        }
        if self.visited.insert(domain).inserted,
           let (cached, scope) = self.cachedEntry(domain: domain),
           let header = CookieHeaderNormalizer.normalize(cached.cookieHeader)
        {
            self.seen[domain, default: []].insert(header)
            return self.issue(
                header: header,
                source: cached.sourceLabel,
                domain: domain,
                cacheEntry: cached,
                cacheScope: scope,
                cachedAt: cached.storedAt.timeIntervalSince1970)
        }
        guard !cachedOnly else { return nil }
        while !self.exhaustedImports.contains(domain) {
            if self.imported[domain]?.isEmpty != false {
                let batch = self.importBatches[domain, default: 0]
                self.importBatches[domain] = batch + 1
                guard let candidates = try self.importCandidates({ try self.importer(domain, batch) }) else {
                    self.exhaustedImports.insert(domain)
                    break
                }
                self.imported[domain] = candidates
                if candidates.isEmpty { continue }
            }
            var candidates = self.imported[domain] ?? []
            let candidate = candidates.removeFirst()
            self.imported[domain] = candidates
            guard let header = CookieHeaderNormalizer.normalize(candidate.header),
                  self.seen[domain, default: []].insert(header).inserted else { continue }
            // Cache dates round to whole seconds. Keep the issued identity even if persistence fails.
            let entry = CookieHeaderCache.Entry(
                cookieHeader: header,
                storedAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
                sourceLabel: candidate.source)
            CookieHeaderCache.store(
                provider: self.provider,
                scope: self.scope(domain),
                cookieHeader: header,
                sourceLabel: entry.sourceLabel,
                now: entry.storedAt)
            return self.issue(
                header: header,
                source: candidate.source,
                domain: domain,
                cacheEntry: entry,
                cacheScope: self.scope(domain))
        }
        return nil
    }

    private func issue(
        header: String,
        source: String,
        domain: String,
        cacheEntry: CookieHeaderCache.Entry?,
        cacheScope: CookieHeaderCache.Scope? = nil,
        cachedAt: TimeInterval? = nil)
        -> ProviderPluginCookieSession
    {
        let session = ProviderPluginCookieSession(
            header: header,
            source: source,
            origin: "https://\(domain)",
            cachedAt: cachedAt,
            permitsEmptyHosts: self.policy?.missingCookies == .omit ? self.policy?.requestHosts ?? [] : [])
        let issued = Issued(session: session, cacheEntry: cacheEntry, cacheScope: cacheScope)
        self.observed[domain] = issued
        self.issuedSessions[session.id] = issued
        return session
    }

    private func cachedEntry(domain: String) -> (CookieHeaderCache.Entry, CookieHeaderCache.Scope?)? {
        let scope = self.scope(domain)
        if let entry = CookieHeaderCache.load(provider: self.provider, scope: scope) { return (entry, scope) }
        // Older fetchers stored credentials in the unscoped cache either with a regional host suffix
        // or under the single domain declared before multi-domain expansion.
        if scope != nil, let legacy = CookieHeaderCache.load(provider: self.provider),
           self.matchesLegacyUnscopedCache(domain: domain, sourceLabel: legacy.sourceLabel)
        {
            return (legacy, nil)
        }
        return nil
    }

    private func matchesLegacyUnscopedCache(domain: String, sourceLabel: String) -> Bool {
        if sourceLabel.hasSuffix(" / \(domain)") { return true }
        guard let legacyDomain = self.legacyUnscopedCacheDomain, legacyDomain == domain else { return false }
        return !self.domains.contains { other in other != domain && sourceLabel.hasSuffix(" / \(other)") }
    }

    private func scope(_ domain: String) -> CookieHeaderCache.Scope? {
        self.domains.count == 1 ? nil : .providerVariant(domain)
    }

    static func importCookieHeaders(
        provider: UsageProvider? = nil, domain: String, browserDetection: BrowserDetection, batch: Int = 0) throws
        -> [(header: String, source: String)]?
    {
        #if os(macOS)
        let query = Self.cookieQuery(domain: domain)
        return try Self.importRecords(
            provider: provider, query: query, browserDetection: browserDetection, batch: batch)?.compactMap { source in
            let cookies = Self.cookiesForRequest(
                Self.httpCookies(from: source.records, origin: query.origin), domain: domain)
            let rawHeader = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            return CookieHeaderNormalizer.normalize(rawHeader).map { ($0, source.label) }
        }
        #else
        return nil
        #endif
    }

    static func importCookieJars(
        provider: UsageProvider, domains: Set<String>, browserDetection: BrowserDetection, batch: Int = 0) throws
        -> [ProviderPluginCookieSession]?
    {
        #if os(macOS)
        let query = BrowserCookieQuery(domains: domains.sorted(), domainMatch: .exact)
        let records = try Self.importRecords(
            provider: provider, query: query, browserDetection: browserDetection, batch: batch)
        return records.map { sources in
            BrowserCookieProfiles.merge(sources).map { profile in
                ProviderPluginCookieSession(
                    header: "", source: profile.label, origin: "", records: profile.records
                        .filter { domains.contains(Self.normalizedDomain($0.domain)) }
                        .map(ProviderPluginCookieRecord.init))
            }
        }
        #else
        return nil
        #endif
    }

    #if os(macOS)
    private static func importRecords(
        provider: UsageProvider?, query: BrowserCookieQuery, browserDetection: BrowserDetection, batch: Int) throws
        -> [BrowserCookieStoreRecords]?
    {
        let browsers = BrowserCookieImportSupport.importOrder(for: provider)
        guard browsers.indices.contains(batch) else { return nil }
        return try Array(BrowserCookieImportSupport.collectSessions(
            from: [browsers[batch]].lazyCookieImportCandidates(using: browserDetection),
            missingError: nil,
            logger: { _ in },
            load: { try BrowserCookieClient().codexBarRecords(matching: query, in: $0) }))
    }

    static func httpCookies(
        from records: [BrowserCookieRecord],
        origin: BrowserCookieOriginStrategy = .domainBased) -> [HTTPCookie]
    {
        records.compactMap { record in
            let normalized = Self.normalizedDomain(record.domain)
            guard !normalized.isEmpty else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .domain: record.scope == .domain ? ".\(normalized)" : normalized,
                .path: record.path.isEmpty ? "/" : record.path,
                .name: record.name,
                .value: record.value,
                .secure: record.isSecure,
            ]
            switch origin {
            case .domainBased:
                if let originURL = URL(string: "https://\(normalized)") {
                    properties[.originURL] = originURL
                }
            case let .fixed(url):
                properties[.originURL] = url
            case let .custom(resolver):
                if let originURL = resolver(normalized) {
                    properties[.originURL] = originURL
                }
            }
            if record.isHTTPOnly {
                properties[.init("HttpOnly")] = "TRUE"
            }
            if let expires = record.expires {
                properties[.expires] = expires
            }
            return HTTPCookie(properties: properties)
        }
    }

    static func cookiesForRequest(_ cookies: [HTTPCookie], domain: String) -> [HTTPCookie] {
        let domain = Self.normalizedDomain(domain)
        var chosen: [String: HTTPCookie] = [:]
        var order: [String] = []
        for cookie in cookies where Self.matches(cookieDomain: cookie.domain, domain: domain) {
            if let existing = chosen[cookie.name] {
                if Self.prefers(cookie, over: existing, for: domain) {
                    chosen[cookie.name] = cookie
                }
            } else {
                chosen[cookie.name] = cookie
                order.append(cookie.name)
            }
        }
        return order.compactMap { chosen[$0] }
    }

    private static func prefers(_ candidate: HTTPCookie, over existing: HTTPCookie, for domain: String) -> Bool {
        // A host-specific session must not be shadowed by its parent-domain cookie.
        let candidateHost = Self.normalizedDomain(candidate.domain)
        let existingHost = Self.normalizedDomain(existing.domain)
        let candidateIsExact = candidateHost == domain
        let existingIsExact = existingHost == domain
        if candidateIsExact != existingIsExact {
            return candidateIsExact
        }
        return candidateHost.count > existingHost.count
    }

    static func cookieQuery(domain: String) -> BrowserCookieQuery {
        BrowserCookieQuery(domains: self.queryDomains(for: domain), domainMatch: .exact)
    }
    #endif

    static func queryDomains(for domain: String) -> [String] {
        let normalized = Self.normalizedDomain(domain)
        let parents = Self.parentDomains(of: normalized)
        if parents.isEmpty {
            return [normalized, "www.\(normalized)"]
        }
        return [normalized] + parents
    }

    private static let twoLabelPublicSuffixes: Set<String> = [
        "ac.uk", "co.in", "co.jp", "co.kr", "co.nz", "co.uk", "co.za",
        "com.au", "com.br", "com.cn", "com.hk", "com.mx", "com.sg", "com.tw",
        "gov.cn", "gov.uk", "net.au", "net.cn", "org.au", "org.cn", "org.uk",
    ]

    private static func parentDomains(of domain: String) -> [String] {
        let labels = domain.split(separator: ".").map(String.init)
        guard labels.count >= 3 else { return [] }
        var parents: [String] = []
        for index in 1..<(labels.count - 1) {
            let candidate = labels[index...].joined(separator: ".")
            if labels.count - index == 2, Self.twoLabelPublicSuffixes.contains(candidate) {
                continue
            }
            parents.append(candidate)
        }
        return parents
    }

    private static func normalizedDomain(_ domain: String) -> String {
        domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    static func matches(cookieDomain: String, domain: String) -> Bool {
        let domain = Self.normalizedDomain(domain)
        let trimmedCookie = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isDomainCookie = trimmedCookie.hasPrefix(".")
        let cookieHost = Self.normalizedDomain(trimmedCookie)
        guard !cookieHost.isEmpty, !domain.isEmpty else { return false }
        if cookieHost == domain || cookieHost == "www.\(domain)" || domain == "www.\(cookieHost)" {
            return true
        }
        return isDomainCookie && Self.parentDomains(of: domain).contains(cookieHost)
    }
}

public enum UserProviderPluginCookieBroker {
    typealias Resolvers = (
        header: ProviderPluginRuntime.InstanceCookieResolver,
        session: ProviderPluginRuntime.CookieSessionResolver,
        invalidate: ProviderPluginRuntime.CookieInvalidator,
        invalidateSession: ProviderPluginRuntime.CookieSessionInvalidator)

    public static func resolver(
        browserDetection: BrowserDetection) -> ProviderPluginRuntime.InstanceCookieResolver
    {
        self.resolver(batches: self.importer(browserDetection: browserDetection))
    }

    static func resolver(
        batches: @escaping ProviderPluginCookieBroker.BatchImporter) -> ProviderPluginRuntime.InstanceCookieResolver
    {
        // Header-only callers may reuse this closure across refreshes.
        { provider, domain in try await self.resolvers(batches: batches).header(provider, domain) }
    }

    static func resolvers(browserDetection: BrowserDetection) -> Resolvers {
        self.resolvers(batches: self.importer(browserDetection: browserDetection))
    }

    private static func importer(browserDetection: BrowserDetection) -> ProviderPluginCookieBroker.BatchImporter {
        #if os(macOS)
        let load = BrowserCookieAccessGate.operationPreservingAccessContext { (input: (String, Int)) in
            try ProviderPluginCookieBroker.importCookieHeaders(
                domain: input.0, browserDetection: browserDetection, batch: input.1)
        }
        return { try load(($0, $1)) }
        #else
        return { _, _ in nil }
        #endif
    }

    static func resolvers(batches: @escaping ProviderPluginCookieBroker.BatchImporter) -> Resolvers {
        let cursor = UserPluginCookieCursor(importer: batches)
        return (
            header: { _, domain in try cursor.header(domain: domain) },
            session: { domain, cachedOnly in
                guard !cachedOnly else { return nil }
                return try cursor.next(domain: domain)
            },
            invalidate: { cursor.reject(domain: $0) },
            invalidateSession: { cursor.reject(domain: $0, id: $1) })
    }
}

private final class UserPluginCookieCursor: @unchecked Sendable {
    private struct Position {
        var batch = 0
        var pending: [(header: String, source: String)] = []
        var current: ProviderPluginCookieSession?
        var exhausted = false
    }

    private let importer: ProviderPluginCookieBroker.BatchImporter
    private let lock = NSLock()
    private var positions: [String: Position] = [:]

    init(importer: @escaping ProviderPluginCookieBroker.BatchImporter) {
        self.importer = importer
    }

    func header(domain: String) throws -> String {
        try self.lock.withLock {
            if let current = self.positions[domain]?.current { return current.header }
            guard let session = try self.advance(domain: domain) else {
                throw ProviderPluginError.secretAccess("no browser session cookies were found")
            }
            return session.header
        }
    }

    func next(domain: String) throws -> ProviderPluginCookieSession? {
        try self.lock.withLock { try self.advance(domain: domain) }
    }

    func reject(domain: String, id: String? = nil) {
        self.lock.withLock {
            guard let current = self.positions[domain]?.current,
                  id == nil || id == current.id else { return }
            self.positions[domain]?.current = nil
        }
    }

    private func advance(domain: String) throws -> ProviderPluginCookieSession? {
        var position = self.positions[domain] ?? Position()
        defer { self.positions[domain] = position }
        while position.pending.isEmpty, !position.exhausted {
            try Task.checkCancellation()
            guard let candidates = try self.importer(domain, position.batch) else {
                position.exhausted = true
                return nil
            }
            position.batch += 1
            position.pending = candidates
        }
        guard !position.pending.isEmpty else { return nil }
        let candidate = position.pending.removeFirst()
        let session = ProviderPluginCookieSession(
            header: candidate.header, source: candidate.source, origin: "https://\(domain)")
        position.current = session
        return session
    }
}

extension ProviderPluginCookieSession {
    /// Existing injected header resolvers represent one candidate per domain, not a profile iterator.
    static func legacyResolver(
        provider: ProviderInstanceID,
        source: ProviderCookieSource,
        resolver: ProviderPluginRuntime.CookieResolver?,
        instanceResolver: ProviderPluginRuntime.InstanceCookieResolver?) -> ProviderPluginRuntime.CookieSessionResolver?
    {
        guard (provider.firstPartyProvider != nil && resolver != nil) || instanceResolver != nil else { return nil }
        let state = LegacySessionDomains()
        return { domain, cachedOnly in
            guard !cachedOnly, state.take(domain, manual: source == .manual) else { return nil }
            let header: String
            if let firstParty = provider.firstPartyProvider, let resolver {
                header = try await resolver(firstParty, domain)
            } else if let instanceResolver {
                header = try await instanceResolver(provider, domain)
            } else {
                return nil
            }
            return Self(header: header, source: source == .manual ? "manual" : "browser", origin: "https://\(domain)")
        }
    }
}

private final class LegacySessionDomains: @unchecked Sendable {
    private let lock = NSLock()
    private var domains = Set<String>()

    func take(_ domain: String, manual: Bool) -> Bool {
        self.lock.withLock {
            guard !manual || self.domains.isEmpty else { return false }
            return self.domains.insert(domain).inserted
        }
    }
}
