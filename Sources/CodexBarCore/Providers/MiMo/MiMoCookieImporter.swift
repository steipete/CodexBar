import CoreFoundation
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MiMoCookieHeader {
    private struct CookieScope {
        let requestURL: URL
        let requiredCookieNames: Set<String>
        let knownCookieNames: Set<String>
    }

    private static let currentScope = CookieScope(
        requestURL: URL(string: "https://mimo.mi.com/api/v1/balance")!,
        requiredCookieNames: [
            "mimo-mi-st_serviceToken",
            "userId",
        ],
        knownCookieNames: [
            "mimo-mi-st_serviceToken",
            "mimo-mi-st_ph",
            "mimo-mi-st_slh",
            "userId",
        ])

    private static let legacyScope = CookieScope(
        requestURL: URL(string: "https://platform.xiaomimimo.com/api/v1/balance")!,
        requiredCookieNames: [
            "api-platform_serviceToken",
            "userId",
        ],
        knownCookieNames: [
            "api-platform_serviceToken",
            "api-platform_ph",
            "api-platform_slh",
            "userId",
        ])

    private static let scopes: [CookieScope] = [
        currentScope,
        legacyScope,
    ]

    static let knownCookieNames: Set<String> = currentScope.knownCookieNames.union(legacyScope.knownCookieNames)

    static func normalizedHeader(from raw: String?) -> String? {
        guard let normalized = CookieHeaderNormalizer.normalize(raw) else { return nil }
        let pairs = CookieHeaderNormalizer.pairs(from: normalized)
        guard !pairs.isEmpty else { return nil }

        for scope in self.scopes {
            var byName: [String: String] = [:]
            for pair in pairs {
                let name = pair.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard scope.knownCookieNames.contains(name), !value.isEmpty else { continue }
                byName[name] = value
            }

            guard scope.requiredCookieNames.isSubset(of: Set(byName.keys)) else { continue }
            return byName.keys.sorted().compactMap { name in
                guard let value = byName[name] else { return nil }
                return "\(name)=\(value)"
            }.joined(separator: "; ")
        }

        return nil
    }

    static func header(from cookies: [HTTPCookie]) -> String? {
        for scope in self.scopes {
            if let header = self.header(from: cookies, scope: scope) {
                return header
            }
        }
        return nil
    }

    private static func header(from cookies: [HTTPCookie], scope: CookieScope) -> String? {
        var byName: [String: HTTPCookie] = [:]
        for cookie in cookies {
            guard scope.knownCookieNames.contains(cookie.name) else { continue }
            guard !cookie.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let expiry = cookie.expiresDate, expiry < Date() { continue }
            guard Self.matchesRequestURL(cookie: cookie, url: scope.requestURL) else { continue }

            if let existing = byName[cookie.name] {
                if Self.cookieSortKey(for: cookie) >= Self.cookieSortKey(for: existing) {
                    byName[cookie.name] = cookie
                }
            } else {
                byName[cookie.name] = cookie
            }
        }

        guard scope.requiredCookieNames.isSubset(of: Set(byName.keys)) else { return nil }
        return byName.keys.sorted().compactMap { name in
            guard let cookie = byName[name] else { return nil }
            return "\(cookie.name)=\(cookie.value)"
        }.joined(separator: "; ")
    }

    private static func matchesRequestURL(cookie: HTTPCookie, url: URL) -> Bool {
        guard let host = url.host else { return false }
        let normalizedDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalizedDomain.isEmpty else { return false }
        guard host == normalizedDomain || host.hasSuffix(".\(normalizedDomain)") else { return false }

        let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
        let requestPath = url.path.isEmpty ? "/" : url.path
        if requestPath == cookiePath {
            return true
        }
        guard requestPath.hasPrefix(cookiePath) else { return false }
        guard cookiePath != "/" else { return true }
        if cookiePath.hasSuffix("/") {
            return true
        }
        guard
            let boundaryIndex = requestPath.index(
                cookiePath.startIndex,
                offsetBy: cookiePath.count,
                limitedBy: requestPath.endIndex),
            boundaryIndex < requestPath.endIndex
        else {
            return true
        }
        return requestPath[boundaryIndex] == "/"
    }

    private static func cookieSortKey(for cookie: HTTPCookie) -> (Int, Int, Date) {
        let pathLength = cookie.path.count
        let normalizedDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let domainLength = normalizedDomain.count
        let expiry = cookie.expiresDate ?? .distantPast
        return (pathLength, domainLength, expiry)
    }
}

#if os(macOS)
import SweetCookieKit

private let miMoCookieImportOrder: BrowserCookieImportOrder =
    ProviderDefaults.metadata[.mimo]?.browserCookieOrder ?? Browser.defaultImportOrder

public enum MiMoCookieImporter {
    private static let log = CodexBarLog.logger(LogCategories.provider(.mimo, scope: "cookie"))
    private static let cookieClient = BrowserCookieClient()
    private static let cookieDomains = [
        "mimo.mi.com",
        "mi.com",
        "platform.xiaomimimo.com",
        "xiaomimimo.com",
    ]

    public struct SessionInfo: Sendable {
        public let cookieHeader: String
        public let sourceLabel: String

        public init(cookieHeader: String, sourceLabel: String) {
            self.cookieHeader = cookieHeader
            self.sourceLabel = sourceLabel
        }
    }

    #if DEBUG
    final class ImportSessionsOverrideStore: @unchecked Sendable {
        let importSessions: (BrowserDetection, ((String) -> Void)?) throws -> [SessionInfo]

        init(importSessions: @escaping (BrowserDetection, ((String) -> Void)?) throws -> [SessionInfo]) {
            self.importSessions = importSessions
        }
    }

    @TaskLocal private static var taskImportSessionsOverrideStore: ImportSessionsOverrideStore?

    static func withImportSessionsOverrideForTesting<T>(
        _ override: ((BrowserDetection, ((String) -> Void)?) throws -> [SessionInfo])?,
        operation: () throws -> T) rethrows -> T
    {
        try self.$taskImportSessionsOverrideStore.withValue(override.map(ImportSessionsOverrideStore.init)) {
            try operation()
        }
    }

    static func withImportSessionsOverrideForTesting<T>(
        _ override: ((BrowserDetection, ((String) -> Void)?) throws -> [SessionInfo])?,
        operation: () async throws -> T) async rethrows -> T
    {
        try await self.$taskImportSessionsOverrideStore.withValue(override.map(ImportSessionsOverrideStore.init)) {
            try await operation()
        }
    }
    #endif

    public static func importSessions(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        try Array(self.sessionCandidates(browserDetection: browserDetection, logger: logger))
    }

    static func sessionCandidates(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) throws -> AnySequence<SessionInfo>
    {
        #if DEBUG
        if let override = self.taskImportSessionsOverrideStore?.importSessions {
            return try AnySequence(override(browserDetection, logger))
        }
        #endif
        return try self.importSessions(
            browserDetection: browserDetection,
            logger: logger,
            loadRecords: { try Self.cookieClient.codexBarRecords(matching: $1, in: $0, logger: $2) })
    }

    static func importSessions(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil,
        loadRecords: @escaping (Browser, BrowserCookieQuery, ((String) -> Void)?) throws
            -> [BrowserCookieStoreRecords],
        loadStores: @escaping (Browser) throws -> [BrowserCookieStore] = { try cookieClient.codexBarStores(for: $0) })
        throws -> AnySequence<SessionInfo>
    {
        let log: (String) -> Void = { msg in
            logger?("[mimo-cookie] \(msg)")
            Self.log.debug("\(msg)")
        }
        var accessDeniedHints: [String] = []
        let query = BrowserCookieQuery(domains: self.cookieDomains, domainMatch: .exact)
        let installed = miMoCookieImportOrder.lazyCookieImportCandidates(using: browserDetection)
        log("Cookie import order: \(miMoCookieImportOrder.map(\.displayName).joined(separator: ", "))")
        return try BrowserCookieImportSupport.collectSessions(
            from: installed,
            missingError: accessDeniedHints.isEmpty ? nil : MiMoSettingsError.missingCookie(
                details: Array(Set(accessDeniedHints)).sorted().joined(separator: " ")),
            logger: log,
            load: { browser in
                do {
                    let sources = try loadRecords(browser, query, log)
                    let stores = browser.usesGeckoProfileStore ? try loadStores(browser) : []
                    let resolvedSources = self.recordsIncludingFirefoxSessionCookies(
                        from: sources, browser: browser, stores: stores, logger: log)
                    let recordCount = sources.reduce(0) { $0 + $1.records.count }
                    let resolvedRecordCount = resolvedSources.reduce(0) { $0 + $1.records.count }
                    if resolvedRecordCount == recordCount {
                        log("\(browser.displayName): \(sources.count) store(s), \(recordCount) record(s)")
                    } else {
                        log(
                            "\(browser.displayName): \(sources.count) store(s), " +
                                "\(recordCount) persisted record(s), \(resolvedRecordCount) " +
                                "record(s) after session restore")
                    }
                    let sessions = self.sessionInfos(from: resolvedSources, origin: query.origin)
                    log("Produced \(sessions.count) session(s) from \(browser.displayName)")
                    return sessions
                } catch let error as BrowserCookieError {
                    if let hint = error.accessDeniedHint { accessDeniedHints.append(hint) }
                    throw error
                }
            })
    }

    static func recordsIncludingFirefoxSessionCookies(
        from sources: [BrowserCookieStoreRecords],
        browser: Browser,
        stores: [BrowserCookieStore],
        logger: ((String) -> Void)? = nil) -> [BrowserCookieStoreRecords]
    {
        guard browser.usesGeckoProfileStore else { return sources }

        var resolvedByProfileID = Dictionary(uniqueKeysWithValues: sources.map { ($0.store.profile.id, $0) })
        var orderedProfileIDs = sources.map(\.store.profile.id)

        for store in stores where store.browser == browser {
            let profileID = store.profile.id
            let source = resolvedByProfileID[profileID] ?? BrowserCookieStoreRecords(store: store, records: [])
            guard let profileDirectory = store.databaseURL?.deletingLastPathComponent() else { continue }
            let loadOutcome = MiMoFirefoxSessionCookieImporter.load(
                profileDirectory: profileDirectory,
                logger: logger)
            let sessionRecords: [BrowserCookieRecord]
            switch loadOutcome {
            case let .loaded(records):
                sessionRecords = records
            case .unavailable, .resourceLimited:
                if resolvedByProfileID[profileID] == nil {
                    continue
                }
                resolvedByProfileID[profileID] = source
                continue
            }
            let sessionCookies = BrowserCookieClient.makeHTTPCookies(sessionRecords, origin: .domainBased)
            guard MiMoCookieHeader.header(from: sessionCookies) != nil else {
                if resolvedByProfileID[profileID] == nil {
                    continue
                }
                resolvedByProfileID[profileID] = source
                continue
            }

            logger?(
                "\(source.label): recovered \(sessionRecords.count) MiMo session cookie(s) " +
                    "from Firefox session restore")
            resolvedByProfileID[profileID] = BrowserCookieStoreRecords(
                store: source.store,
                records: sessionRecords)

            if !orderedProfileIDs.contains(profileID) {
                orderedProfileIDs.append(profileID)
            }
        }

        return orderedProfileIDs.compactMap { resolvedByProfileID[$0] }
    }

    static func sessionInfos(
        from sources: [BrowserCookieStoreRecords],
        origin: BrowserCookieOriginStrategy = .domainBased) -> [SessionInfo]
    {
        var sessions: [SessionInfo] = []
        for profile in BrowserCookieProfiles.merge(sources) {
            let label = profile.label
            let mergedRecords = profile.records
            guard !mergedRecords.isEmpty else { continue }
            let cookies = BrowserCookieClient.makeHTTPCookies(mergedRecords, origin: origin)
            guard let cookieHeader = MiMoCookieHeader.header(from: cookies) else {
                let cookieNames = mergedRecords.map(\.name).joined(separator: ", ")
                let message = "\(label): \(mergedRecords.count) cookie(s) (\(cookieNames))"
                Self.log.debug(
                    "\(message) - missing required [mimo-mi-st_serviceToken or api-platform_serviceToken, userId]")
                continue
            }
            sessions.append(SessionInfo(cookieHeader: cookieHeader, sourceLabel: label))
        }
        return sessions
    }
}

enum MiMoFirefoxSessionCookieImporter {
    enum ResourceLimit: Equatable, Sendable {
        case inputBytes
        case outputBytes
        case cookieRecords
    }

    enum ImportError: LocalizedError {
        case resourceLimit(ResourceLimit)
        case invalidData(String)

        var errorDescription: String? {
            switch self {
            case .resourceLimit(.inputBytes):
                "Firefox session restore file exceeds the 64 MiB safety limit."
            case .resourceLimit(.outputBytes):
                "Firefox session restore data exceeds the 128 MiB safety limit."
            case .resourceLimit(.cookieRecords):
                "Firefox session restore contains too many cookie records."
            case let .invalidData(message):
                message
            }
        }
    }

    enum LoadOutcome {
        case loaded([BrowserCookieRecord])
        case unavailable
        case resourceLimited(ResourceLimit)
    }

    struct Limits: Sendable {
        var inputBytes: Int
        var outputBytes: Int
        var cookieRecords: Int

        static let `default` = Limits(
            inputBytes: MiMoFirefoxSessionCookieImporter.maxInputBytes,
            outputBytes: MiMoFirefoxSessionCookieImporter.maxOutputBytes,
            cookieRecords: MiMoFirefoxSessionCookieImporter.maxCookieRecords)
    }

    private static let maxInputBytes = 64 * 1024 * 1024
    private static let maxOutputBytes = 128 * 1024 * 1024
    private static let maxCookieRecords = 4096
    private static let sessionRestoreFileNames = [
        "recovery.jsonlz4",
        "recovery.baklz4",
        "previous.jsonlz4",
    ]
    private static let mozillaLZ4Magic = Data([0x6D, 0x6F, 0x7A, 0x4C, 0x7A, 0x34, 0x30, 0x00])

    static func records(
        profileDirectory: URL,
        now: Date = Date(),
        logger: ((String) -> Void)? = nil) -> [BrowserCookieRecord]
    {
        switch self.load(profileDirectory: profileDirectory, now: now, logger: logger) {
        case let .loaded(records): records
        case .unavailable, .resourceLimited: []
        }
    }

    static func load(
        profileDirectory: URL,
        now: Date = Date(),
        limits: Limits = .default,
        logger: ((String) -> Void)? = nil) -> LoadOutcome
    {
        let files = self.sessionRestoreFiles(profileDirectory: profileDirectory)
        for file in files {
            do {
                let data = try self.readData(from: file, maxBytes: limits.inputBytes)
                let jsonData = try self.decodeSessionRestoreData(data, maxOutputBytes: limits.outputBytes)
                let records = try self.cookieRecords(
                    fromJSONData: jsonData,
                    now: now,
                    maxRecords: limits.cookieRecords)
                logger?(
                    "\(profileDirectory.lastPathComponent): read \(records.count) MiMo session cookie(s) " +
                        "from \(file.lastPathComponent)")
                // The first valid Firefox state is authoritative, even when it records logout or partial auth.
                return .loaded(records)
            } catch let ImportError.resourceLimit(limit) {
                logger?(
                    "\(profileDirectory.lastPathComponent): rejected unsafe Firefox session restore " +
                        "\(file.lastPathComponent)")
                return .resourceLimited(limit)
            } catch {
                logger?(
                    "\(profileDirectory.lastPathComponent): could not read Firefox session restore " +
                        "\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return .unavailable
    }

    static func readData(
        from file: URL,
        maxBytes: Int = MiMoFirefoxSessionCookieImporter.maxInputBytes) throws -> Data
    {
        guard maxBytes >= 0, maxBytes < Int.max else { throw ImportError.resourceLimit(.inputBytes) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw ImportError.resourceLimit(.inputBytes) }
        return data
    }

    static func sessionRestoreFiles(profileDirectory: URL) -> [URL] {
        let backupDirectory = profileDirectory.appendingPathComponent("sessionstore-backups", isDirectory: true)
        let upgradeFiles = (try? FileManager.default.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])) ?? []
        let files = self.orderedSessionRestoreFileCandidates(
            profileDirectory: profileDirectory,
            upgradeFiles: upgradeFiles)

        var seen = Set<String>()
        return files.filter { file in
            guard FileManager.default.fileExists(atPath: file.path), !seen.contains(file.path) else { return false }
            seen.insert(file.path)
            return true
        }
    }

    static func orderedSessionRestoreFileCandidates(
        profileDirectory: URL,
        upgradeFiles: [URL]) -> [URL]
    {
        let backupDirectory = profileDirectory.appendingPathComponent("sessionstore-backups", isDirectory: true)
        let newestUpgrade = upgradeFiles
            .filter { $0.lastPathComponent.hasPrefix("upgrade.jsonlz4-") }
            .max { $0.lastPathComponent < $1.lastPathComponent }
        return [profileDirectory.appendingPathComponent("sessionstore.jsonlz4")] +
            self.sessionRestoreFileNames.map { backupDirectory.appendingPathComponent($0) } +
            (newestUpgrade.map { [$0] } ?? [])
    }

    static func decodeSessionRestoreData(
        _ data: Data,
        maxOutputBytes: Int = MiMoFirefoxSessionCookieImporter.maxOutputBytes) throws -> Data
    {
        guard maxOutputBytes >= 0 else { throw ImportError.resourceLimit(.outputBytes) }
        guard data.starts(with: self.mozillaLZ4Magic) else {
            throw ImportError.invalidData("Invalid Firefox session restore header.")
        }
        let payload = data.dropFirst(self.mozillaLZ4Magic.count)
        guard payload.count >= 4 else {
            throw ImportError.invalidData("Invalid Firefox session restore size header.")
        }
        let sizeBytes = Array(payload.prefix(4))
        let declaredSize = Int(sizeBytes[0]) |
            (Int(sizeBytes[1]) << 8) |
            (Int(sizeBytes[2]) << 16) |
            (Int(sizeBytes[3]) << 24)
        guard declaredSize <= maxOutputBytes else { throw ImportError.resourceLimit(.outputBytes) }
        let decoded = try self.decodeLZ4Block(Data(payload.dropFirst(4)), maxOutputBytes: maxOutputBytes)
        guard decoded.count == declaredSize else {
            throw ImportError.invalidData("Firefox session restore decoded size does not match its header.")
        }
        return decoded
    }

    static func cookieRecords(
        fromJSONData data: Data,
        now: Date = Date(),
        maxRecords: Int = MiMoFirefoxSessionCookieImporter.maxCookieRecords) throws -> [BrowserCookieRecord]
    {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ImportError.invalidData("Firefox session restore root is not an object.")
        }
        guard let rawCookies = root["cookies"] else { return [] }
        guard let cookies = rawCookies as? [Any] else {
            throw ImportError.invalidData("Firefox session restore cookies are not an array.")
        }
        guard cookies.count <= maxRecords else {
            throw ImportError.resourceLimit(.cookieRecords)
        }
        var records: [BrowserCookieRecord] = []
        for rawCookie in cookies {
            guard let cookie = rawCookie as? [String: Any] else {
                throw ImportError.invalidData("Firefox session restore contains a malformed cookie record.")
            }
            if let record = self.cookieRecord(from: cookie, now: now) {
                records.append(record)
            }
        }
        return records
    }

    private static func cookieRecord(from dictionary: [String: Any], now: Date) -> BrowserCookieRecord? {
        guard let name = dictionary["name"] as? String,
              MiMoCookieHeader.knownCookieNames.contains(name),
              let value = dictionary["value"] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let host = (dictionary["host"] as? String) ?? (dictionary["domain"] as? String)
        else {
            return nil
        }
        guard self.hasDefaultOriginAttributes(dictionary) else { return nil }

        let domain = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard self.domainMatchesMiMo(domain) else { return nil }

        let expiry = self.expiryDate(from: dictionary["expires"] ?? dictionary["expiry"])
        if let expiry, expiry < now { return nil }

        let path = self.cookiePath(from: dictionary)
        return BrowserCookieRecord(
            domain: domain,
            name: name,
            path: path,
            value: value,
            expires: expiry,
            isSecure: dictionary["secure"] as? Bool ?? false,
            isHTTPOnly: (dictionary["httponly"] as? Bool) ?? (dictionary["httpOnly"] as? Bool) ?? false)
    }

    private static func hasDefaultOriginAttributes(_ dictionary: [String: Any]) -> Bool {
        if let isPartitioned = dictionary["isPartitioned"] {
            guard self.isBoolean(isPartitioned, equalTo: false) else { return false }
        }
        guard let rawAttributes = dictionary["originAttributes"] else { return true }
        if let attributes = rawAttributes as? String {
            return attributes.isEmpty
        }
        guard let attributes = rawAttributes as? [String: Any] else { return false }
        for (key, value) in attributes {
            switch key {
            case "userContextId", "privateBrowsingId":
                guard self.isZero(value) else { return false }
            case "firstPartyDomain", "geckoViewSessionContextId", "partitionKey":
                guard let text = value as? String, text.isEmpty else { return false }
            default:
                return false
            }
        }
        return true
    }

    private static func isZero(_ value: Any) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["f", "d"].contains(String(cString: number.objCType))
        else { return false }
        return number.int64Value == 0
    }

    private static func isBoolean(_ value: Any, equalTo expected: Bool) -> Bool {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue == expected
    }

    private static func cookiePath(from dictionary: [String: Any]) -> String {
        guard let path = dictionary["path"] as? String, !path.isEmpty else {
            return "/"
        }
        return path
    }

    private static func domainMatchesMiMo(_ domain: String) -> Bool {
        let lowercased = domain.lowercased()
        return lowercased == "mimo.mi.com"
            || lowercased == "mi.com"
            || lowercased.hasSuffix(".mimo.mi.com")
            || lowercased == "xiaomimimo.com"
            || lowercased == "platform.xiaomimimo.com"
            || lowercased.hasSuffix(".xiaomimimo.com")
    }

    private static func expiryDate(from value: Any?) -> Date? {
        switch value {
        case let int as Int:
            guard int > 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(int))
        case let int64 as Int64:
            guard int64 > 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(int64))
        case let double as Double:
            guard double > 0 else { return nil }
            return Date(timeIntervalSince1970: double)
        default:
            return nil
        }
    }

    private static func decodeLZ4Block(_ input: Data, maxOutputBytes: Int) throws -> Data {
        let bytes = [UInt8](input)
        var index = 0
        var output: [UInt8] = []

        while index < bytes.count {
            let token = bytes[index]
            index += 1

            var literalLength = Int(token >> 4)
            if literalLength == 15 {
                literalLength += try self.readExtendedLength(
                    bytes: bytes,
                    index: &index,
                    limit: maxOutputBytes - literalLength)
            }
            guard literalLength <= bytes.count - index else {
                throw ImportError.invalidData("Invalid LZ4 literal length.")
            }
            guard literalLength <= maxOutputBytes - output.count else {
                throw ImportError.resourceLimit(.outputBytes)
            }
            output.append(contentsOf: bytes[index..<index + literalLength])
            index += literalLength

            guard index < bytes.count else { break }
            guard bytes.count - index >= 2 else {
                throw ImportError.invalidData("Invalid LZ4 offset.")
            }

            let offset = Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
            index += 2
            guard offset > 0, offset <= output.count else {
                throw ImportError.invalidData("Invalid LZ4 back reference.")
            }

            var matchLength = Int(token & 0x0F) + 4
            if token & 0x0F == 15 {
                matchLength += try self.readExtendedLength(
                    bytes: bytes,
                    index: &index,
                    limit: maxOutputBytes - matchLength)
            }
            guard matchLength <= maxOutputBytes - output.count else {
                throw ImportError.resourceLimit(.outputBytes)
            }

            for _ in 0..<matchLength {
                output.append(output[output.count - offset])
            }
        }

        return Data(output)
    }

    private static func readExtendedLength(bytes: [UInt8], index: inout Int, limit: Int) throws -> Int {
        var length = 0
        while index < bytes.count {
            let next = Int(bytes[index])
            index += 1
            guard length <= limit, next <= limit - length else {
                throw ImportError.resourceLimit(.outputBytes)
            }
            length += next
            if next != 255 { break }
        }
        return length
    }
}
#endif
