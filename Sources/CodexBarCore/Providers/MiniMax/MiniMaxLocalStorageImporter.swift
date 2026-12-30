import Foundation
#if os(macOS)
import CoreFoundation
import SweetCookieKit
#endif

#if os(macOS)
enum MiniMaxLocalStorageImporter {
    struct TokenInfo {
        let accessToken: String
        let groupID: String?
        let sourceLabel: String
    }

    static func importCredentials(
        browserDetection: BrowserDetection,
        logger: @escaping (String) -> Void) -> (tokens: [TokenInfo], groupIDs: [String: String])
    {
        self.importCredentials(
            origins: self.origins,
            domainTokens: MiniMaxAPIRegion.allCases.flatMap(\.localStorageDomainTokens),
            indexedDBStorage: self.indexedDBStorage,
            browserDetection: browserDetection,
            logger: logger)
    }

    static func importCredentials(
        region: MiniMaxAPIRegion,
        browserDetection: BrowserDetection,
        logger: @escaping (String) -> Void) -> (tokens: [TokenInfo], groupIDs: [String: String])
    {
        self.importCredentials(
            origins: region.localStorageOrigins,
            domainTokens: region.localStorageDomainTokens,
            indexedDBStorage: self.indexedDBStorage(for: region),
            browserDetection: browserDetection,
            logger: logger)
    }

    private static func importCredentials(
        origins: [String],
        domainTokens: [String],
        indexedDBStorage: ChromiumLocalStorageDiscovery.Storage,
        browserDetection: BrowserDetection,
        logger: @escaping (String) -> Void) -> (tokens: [TokenInfo], groupIDs: [String: String])
    {
        let log: (String) -> Void = { logger("[minimax-storage] \($0)") }
        var tokens: [TokenInfo] = []
        var groupIDs: [String: String] = [:]
        func append(_ token: String, groupID: String?, label: String) {
            let hint = token.contains(".") ? "jwt" : "opaque"
            log("Found MiniMax access token in \(label): \(token.count) chars (\(hint))")
            tokens.append(TokenInfo(accessToken: token, groupID: groupID, sourceLabel: label))
        }

        let local = self.storageCandidates(browserDetection: browserDetection, storage: .localStorage)
        if !local.isEmpty { log("Chrome local storage candidates: \(local.count)") }
        for candidate in local {
            let snapshot = self.readLocalStorage(
                from: candidate.url,
                origins: origins,
                domainTokens: domainTokens,
                logger: log)
            // A profile without local tokens can still supply a group for a later storage fallback.
            if let id = snapshot.groupID, groupIDs[candidate.label] == nil {
                groupIDs[candidate.label] = id
            }
            let groupID = snapshot.groupID ?? snapshot.tokens.first.flatMap(self.groupID(fromJWT:))
            if groupID != nil { log("Found MiniMax group id in \(candidate.label)") }
            for token in snapshot.tokens {
                append(token, groupID: groupID, label: candidate.label)
            }
        }

        func fallback(
            _ storage: ChromiumLocalStorageDiscovery.Storage,
            name: String,
            read: (URL, ((String) -> Void)?) -> [String])
        {
            guard tokens.isEmpty else { return }
            let candidates = self.storageCandidates(browserDetection: browserDetection, storage: storage)
            if !candidates.isEmpty { log("Chrome \(name) candidates: \(candidates.count)") }
            for candidate in candidates {
                let values = read(candidate.url, log)
                for token in values {
                    append(token, groupID: self.groupID(fromJWT: token), label: candidate.label)
                }
            }
        }
        fallback(.sessionStorage, name: "session storage") { url, logger in
            self.readSessionStorageTokens(from: url, origins: origins, logger: logger)
        }
        fallback(indexedDBStorage, name: "IndexedDB", read: self.readIndexedDBTokens)
        if tokens.isEmpty { log("No MiniMax access token found in browser storage") }
        return (tokens, groupIDs)
    }

    // MARK: - Chromium storage discovery

    private static let origins = MiniMaxAPIRegion.allCases.flatMap(\.localStorageOrigins)
    static let indexedDBStorage = Self.indexedDBStorage(origins: Self.origins)

    static func indexedDBStorage(for region: MiniMaxAPIRegion) -> ChromiumLocalStorageDiscovery.Storage {
        self.indexedDBStorage(origins: region.localStorageOrigins)
    }

    private static func indexedDBStorage(origins: [String]) -> ChromiumLocalStorageDiscovery.Storage {
        .indexedDB(originPrefixes: origins.map { $0.replacingOccurrences(of: "://", with: "_") + "_" })
    }

    static func storageCandidates(
        browserDetection: BrowserDetection,
        storage: ChromiumLocalStorageDiscovery.Storage,
        homeDirectories: [URL]? = nil) -> [ChromiumLocalStorageDiscovery.Candidate]
    {
        ChromiumLocalStorageDiscovery.candidates(
            browserDetection: browserDetection,
            browsers: ChromiumLocalStorageDiscovery.defaultBrowsers,
            storage: storage,
            homeDirectories: homeDirectories)
    }

    // MARK: - Token extraction

    private struct LocalStorageSnapshot {
        let tokens: [String]
        let groupID: String?
    }

    private static func readLocalStorage(
        from levelDBURL: URL,
        origins: [String],
        domainTokens: [String],
        logger: ((String) -> Void)? = nil) -> LocalStorageSnapshot
    {
        var entries: [SweetCookieKit.ChromiumLocalStorageEntry] = []
        for origin in origins {
            entries.append(contentsOf: SweetCookieKit.ChromiumLocalStorageReader.readEntries(
                for: origin,
                in: levelDBURL,
                logger: logger))
        }

        var tokens: [String] = []
        var seen = Set<String>()
        var groupID: String?
        var hasMinimaxSignal = !entries.isEmpty

        for entry in entries {
            let extracted = self.extractAccessTokens(from: entry.value)
            for token in extracted where !seen.contains(token) {
                seen.insert(token)
                tokens.append(token)
            }
            if groupID == nil, let match = self.extractGroupID(from: entry.value) {
                groupID = match
            }
        }

        if tokens.isEmpty {
            let textEntries = SweetCookieKit.ChromiumLocalStorageReader.readTextEntries(
                in: levelDBURL,
                logger: logger)
            let candidateEntries = textEntries.filter { entry in
                let key = entry.key.lowercased()
                let value = entry.value.lowercased()
                return domainTokens.contains { token in
                    key.contains(token) || value.contains(token)
                }
            }
            if !candidateEntries.isEmpty {
                logger?("[minimax-storage] Local storage text entries: \(candidateEntries.count)")
                hasMinimaxSignal = true
            }
            for entry in candidateEntries {
                let extracted = self.extractAccessTokens(from: entry.value)
                for token in extracted where !seen.contains(token) {
                    if token.contains("."), !self.isMiniMaxJWT(token) {
                        continue
                    }
                    seen.insert(token)
                    tokens.append(token)
                }
                if groupID == nil, let match = self.extractGroupID(from: entry.value) {
                    groupID = match
                }
            }
        }

        if tokens.isEmpty, hasMinimaxSignal {
            let rawCandidates = SweetCookieKit.ChromiumLocalStorageReader.readTokenCandidates(
                in: levelDBURL,
                minimumLength: 60,
                logger: logger)
            if !rawCandidates.isEmpty {
                logger?("[minimax-storage] Local storage raw token candidates: \(rawCandidates.count)")
            }
            for candidate in rawCandidates
                where self.looksLikeToken(candidate) && self.isMiniMaxJWT(candidate) && !seen.contains(candidate)
            {
                seen.insert(candidate)
                tokens.append(candidate)
                if groupID == nil {
                    groupID = self.groupID(fromJWT: candidate)
                }
            }
        }

        return LocalStorageSnapshot(tokens: tokens, groupID: groupID)
    }

    private static func readSessionStorageTokens(
        from levelDBURL: URL,
        origins: [String],
        logger: ((String) -> Void)? = nil) -> [String]
    {
        let entries = SweetCookieKit.ChromiumLocalStorageReader.readTextEntries(
            in: levelDBURL,
            logger: logger)
        guard !entries.isEmpty else { return [] }

        let mapIDs = self.sessionStorageMapIDs(in: entries, origins: origins, logger: logger)
        if mapIDs.isEmpty {
            logger?("[minimax-storage] No MiniMax session storage namespaces found")
            return []
        }

        let mapEntries = entries.filter { entry in
            guard let mapID = self.sessionStorageMapID(fromKey: entry.key) else { return false }
            return mapIDs.contains(mapID)
        }
        if mapEntries.isEmpty {
            logger?("[minimax-storage] No MiniMax session storage map entries found")
            return []
        }

        return self.uniqueTokens(in: mapEntries)
    }

    private static func uniqueTokens(in entries: [SweetCookieKit.ChromiumLevelDBTextEntry]) -> [String] {
        var seen = Set<String>()
        var tokens: [String] = []
        for entry in entries {
            for token in self.extractAccessTokens(from: entry.value) where seen.insert(token).inserted {
                tokens.append(token)
            }
        }
        return tokens
    }

    private static func readIndexedDBTokens(
        from levelDBURL: URL,
        logger: ((String) -> Void)? = nil) -> [String]
    {
        let entries = SweetCookieKit.ChromiumLocalStorageReader.readTextEntries(
            in: levelDBURL,
            logger: logger)
        let tokens = self.uniqueTokens(in: entries)
        guard tokens.isEmpty else { return tokens }
        let rawCandidates = SweetCookieKit.ChromiumLocalStorageReader.readTokenCandidates(
            in: levelDBURL,
            minimumLength: 60,
            logger: logger)
        if !rawCandidates.isEmpty {
            logger?("[minimax-storage] IndexedDB raw token candidates: \(rawCandidates.count)")
        }
        var seen = Set<String>()
        return rawCandidates.filter { self.looksLikeToken($0) && seen.insert($0).inserted }
    }

    private static func sessionStorageMapIDs(
        in entries: [SweetCookieKit.ChromiumLevelDBTextEntry],
        origins: [String],
        logger: ((String) -> Void)? = nil) -> Set<Int>
    {
        var mapIDs = Set<Int>()
        for entry in entries where entry.key.hasPrefix("namespace-") {
            if origins.contains(where: entry.key.localizedCaseInsensitiveContains),
               let mapID = Int(entry.value.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                mapIDs.insert(mapID)
            }
        }
        if !mapIDs.isEmpty {
            let values = mapIDs.map(String.init).sorted().joined(separator: ", ")
            logger?("[minimax-storage] Session storage map ids for MiniMax: \(values)")
        }
        return mapIDs
    }

    private static func sessionStorageMapID(fromKey key: String) -> Int? {
        guard key.hasPrefix("map-") else { return nil }
        let parts = key.split(separator: "-", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        return Int(parts[1])
    }

    private static let tokenPatterns = ["access_token", "accessToken", "id_token", "idToken"].compactMap {
        try? NSRegularExpression(pattern: $0 + #"[^A-Za-z0-9._\-+=/]+([A-Za-z0-9._\-+=/]{20,})"#)
    }

    private static let jwtPattern = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#)

    static func extractAccessTokens(from value: String) -> [String] {
        var tokens = Set<String>()
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        for pattern in self.tokenPatterns {
            for match in pattern.matches(in: value, range: range) {
                if let token = Range(match.range(at: 1), in: value) {
                    tokens.insert(String(value[token]))
                }
            }
        }

        if let jsonTokens = self.extractTokensFromJSON(value) {
            tokens.formUnion(jsonTokens)
        }

        for match in self.jwtPattern?.matches(in: value, range: range) ?? [] {
            if let token = Range(match.range, in: value) {
                tokens.insert(String(value[token]))
            }
        }

        let preferred = tokens.filter { $0.count >= 60 }
        return preferred.isEmpty ? Array(tokens) : Array(preferred)
    }

    private static func extractTokensFromJSON(_ value: String) -> [String]? {
        guard let data = value.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: [])
        else { return nil }
        return self.collectTokens(from: json)
    }

    private static func collectTokens(from value: Any) -> [String] {
        var tokens: [String] = []
        switch value {
        case let dict as [String: Any]:
            for child in dict.values {
                tokens.append(contentsOf: self.collectTokens(from: child))
            }
        case let array as [Any]:
            for child in array {
                tokens.append(contentsOf: self.collectTokens(from: child))
            }
        case let string as String:
            if self.looksLikeToken(string) {
                tokens.append(string)
            } else if let nested = self.extractTokensFromJSON(string) {
                tokens.append(contentsOf: nested)
            }
        default:
            break
        }
        return tokens
    }

    private static func looksLikeToken(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("."), trimmed.split(separator: ".").count >= 3 {
            return trimmed.count >= 60
        }
        return trimmed.count >= 60 && trimmed.range(of: #"^[A-Za-z0-9._\-+=/]+$"#, options: .regularExpression) != nil
    }

    static func isMiniMaxJWT(_ token: String) -> Bool {
        guard let claims = self.decodeJWTClaims(token) else { return false }
        if let iss = claims["iss"] as? String, iss.localizedCaseInsensitiveContains("minimax") {
            return true
        }
        let signalKeys = [
            "GroupID",
            "GroupName",
            "UserName",
            "SubjectID",
            "Mail",
            "TokenType",
        ]
        return signalKeys.contains { claims[$0] != nil }
    }

    static func extractGroupID(from value: String) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: Data(value.utf8)) {
            return self.extractGroupID(from: json)
        }

        let markers = [
            "groups\":[",
            "groupId\":\"",
            "group_id\":\"",
        ]
        for marker in markers {
            guard let range = value.range(of: marker) else { continue }
            let tail = value[range.upperBound...].prefix(200)
            if let match = self.longestDigitSequence(in: String(tail)) {
                return match
            }
        }
        return nil
    }

    private static let groupIDKeys = ["GroupID", "group_id", "groupId", "groupID"]

    private static func extractGroupID(from value: Any) -> String? {
        switch value {
        case let dict as [String: Any]:
            for key in self.groupIDKeys {
                if let match = self.stringID(from: dict[key]) { return match }
            }
            for child in dict.values {
                if let nested = self.extractGroupID(from: child) { return nested }
            }
        case let array as [Any]:
            for child in array {
                if let match = self.extractGroupID(from: child) {
                    return match
                }
            }
        default:
            break
        }
        return nil
    }

    static func groupID(fromJWT token: String) -> String? {
        guard let claims = self.decodeJWTClaims(token) else { return nil }

        for key in self.groupIDKeys + ["gid", "tenant_id", "tenantId", "org_id", "orgId"] {
            if let match = self.stringID(from: claims[key]) { return match }
        }
        return nil
    }

    private static func decodeJWTClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        let payload = String(parts[1])
        guard let data = self.base64URLDecode(payload),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = object as? [String: Any]
        else { return nil }
        return dict
    }

    private static func base64URLDecode(_ value: String) -> Data? {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = (4 - base64.count % 4) % 4
        if padding > 0 {
            base64.append(String(repeating: "=", count: padding))
        }
        return Data(base64Encoded: base64)
    }

    private static func stringID(from value: Any?) -> String? {
        switch value {
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.stringValue
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        default:
            return nil
        }
    }

    private static func longestDigitSequence(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"[0-9]{4,}"#, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        let candidates = matches.compactMap { match -> String? in
            guard let tokenRange = Range(match.range(at: 0), in: text) else { return nil }
            return String(text[tokenRange])
        }
        return candidates.max(by: { $0.count < $1.count })
    }
}
#endif
