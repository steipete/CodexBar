import Foundation
#if os(macOS)
import SQLite3
import SweetCookieKit

enum FactoryLocalStorageImporter {
    @TaskLocal static var safariWebsiteDataRoot: URL?

    struct TokenInfo {
        let refreshToken: String
        let accessToken: String?
        let sourceLabel: String

        var organizationID: String? {
            guard let accessToken, accessToken.split(separator: ".").count == 3 else { return nil }
            return UsageFetcher.parseJWT(accessToken)?["org_id"] as? String
        }
    }

    static func importWorkOSTokens(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)? = nil) -> [TokenInfo]
    {
        let log: (String) -> Void = { msg in logger?("[factory-storage] \(msg)") }
        var tokens: [TokenInfo] = []

        let safariCandidates = self.safariLocalStorageCandidates()
        let chromeCandidates = ChromiumLocalStorageDiscovery.candidates(
            browserDetection: browserDetection,
            browsers: [
                .chrome,
                .chromeBeta,
                .chromeCanary,
                .arc,
                .arcBeta,
                .arcCanary,
                .dia,
                .chatgptAtlas,
                .chromium,
                .helium,
            ])
        if !safariCandidates.isEmpty {
            log("Safari local storage candidates: \(safariCandidates.count)")
        }
        if !chromeCandidates.isEmpty {
            log("Chrome local storage candidates: \(chromeCandidates.count)")
        }

        for candidate in safariCandidates {
            guard let token = self.readWorkOSTokenFromSafariSQLite(
                dbURL: candidate.url, label: candidate.label, logger: log)
            else { continue }
            log("Found WorkOS refresh token in \(candidate.label)")
            tokens.append(token)
        }
        for candidate in chromeCandidates {
            guard let token = self.readWorkOSToken(from: candidate.url, label: candidate.label) else { continue }
            log("Found WorkOS refresh token in \(candidate.label)")
            tokens.append(token)
        }

        if tokens.isEmpty {
            log("No WorkOS refresh token found in browser local storage")
        }

        return tokens
    }

    private static func safariLocalStorageCandidates() -> [(label: String, url: URL)] {
        let root = self.safariWebsiteDataRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/WebKit/WebsiteData/Default")
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let targets = ["app.factory.ai", "auth.factory.ai"]
        var candidates: [(label: String, url: URL)] = []
        var seen = Set<String>()

        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles])
        else { return [] }

        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent == "origin",
                  (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(
                      contentsOf: fileURL,
                      options: [.mappedIfSafe]) else { continue }
            let ascii = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            guard let host = targets.first(where: { ascii.contains($0) }) else { continue }

            let storageURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent("LocalStorage")
                .appendingPathComponent("localstorage.sqlite3")
            guard FileManager.default.fileExists(atPath: storageURL.path),
                  seen.insert(storageURL.path).inserted else { continue }
            candidates.append(("Safari (\(host))", storageURL))
        }
        return candidates
    }

    // MARK: - Token extraction

    private static func readWorkOSToken(from levelDBURL: URL, label: String) -> TokenInfo? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: levelDBURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])
        else { return nil }

        let files = entries.filter { url in
            let ext = url.pathExtension.lowercased()
            return ext == "ldb" || ext == "log"
        }
        .sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            return (left ?? .distantPast) > (right ?? .distantPast)
        }

        for file in files {
            guard let data = try? Data(contentsOf: file, options: [.mappedIfSafe]) else { continue }
            if let match = self.extractWorkOSToken(from: data, label: label) {
                return match
            }
        }
        return nil
    }

    private static func extractWorkOSToken(from data: Data, label: String) -> TokenInfo? {
        guard let contents = String(data: data, encoding: .utf8) ??
            String(data: data, encoding: .isoLatin1),
            contents.contains("workos:refresh-token") else { return nil }

        let refreshToken = self.matchToken(
            in: contents,
            pattern: "workos:refresh-token[^A-Za-z0-9_-]*([A-Za-z0-9_-]{20,})")
        guard let refreshToken else { return nil }

        let accessToken = self.matchToken(
            in: contents,
            pattern: "workos:access-token[^A-Za-z0-9_-]*([A-Za-z0-9_-]{20,})")

        return TokenInfo(refreshToken: refreshToken, accessToken: accessToken, sourceLabel: label)
    }

    private static func readWorkOSTokenFromSafariSQLite(
        dbURL: URL,
        label: String,
        logger: (String) -> Void) -> TokenInfo?
    {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let c = sqlite3_errmsg(db) {
                logger("Safari local storage open failed: \(String(cString: c))")
            }
            return nil
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 250)
        let tables = self.fetchTableNames(db: db, logger: logger)
        if tables.isEmpty {
            logger("Safari local storage table lookup returned no tables")
        }
        let table = tables
            .contains("ItemTable") ? "ItemTable" : (tables.contains("localstorage") ? "localstorage" : nil)
        guard let table else {
            logger("Safari local storage missing ItemTable/localstorage tables (found: \(tables.sorted()))")
            return nil
        }

        let refreshToken = self.fetchLocalStorageValue(db: db, table: table, key: "workos:refresh-token")
        guard let refreshToken, !refreshToken.isEmpty else {
            logger("Safari local storage missing workos:refresh-token")
            return nil
        }
        let accessToken = self.fetchLocalStorageValue(db: db, table: table, key: "workos:access-token")

        return TokenInfo(refreshToken: refreshToken, accessToken: accessToken, sourceLabel: label)
    }

    private static func fetchTableNames(db: OpaquePointer?, logger: (String) -> Void) -> Set<String> {
        let sql = "SELECT name FROM sqlite_master WHERE type='table'"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            if let c = sqlite3_errmsg(db) {
                logger("Safari local storage table query failed: \(String(cString: c))")
            }
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var names = Set<String>()
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) {
                    names.insert(String(cString: c))
                }
            } else {
                if step != SQLITE_DONE, let c = sqlite3_errmsg(db) {
                    logger("Safari local storage table query failed: \(String(cString: c))")
                }
                break
            }
        }
        return names
    }

    private static func fetchLocalStorageValue(db: OpaquePointer?, table: String, key: String) -> String? {
        let sql = "SELECT value FROM \(table) WHERE key = ? LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = key.withCString { cString in
            sqlite3_bind_text(stmt, 1, cString, -1, transient)
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        switch sqlite3_column_type(stmt, 0) {
        case SQLITE_TEXT:
            guard let c = sqlite3_column_text(stmt, 0) else { return nil }
            return String(cString: c)
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            let data = Data(bytes: bytes, count: count)
            let decoded = String(data: data, encoding: .utf16LittleEndian)
                ?? String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
            return decoded?.trimmingCharacters(in: .controlCharacters)
        default:
            return nil
        }
    }

    private static func matchToken(in contents: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(contents.startIndex..<contents.endIndex, in: contents)
        guard let match = regex.matches(in: contents, options: [], range: range).last,
              match.numberOfRanges > 1,
              let tokenRange = Range(match.range(at: 1), in: contents)
        else { return nil }
        return String(contents[tokenRange])
    }
}
#endif
