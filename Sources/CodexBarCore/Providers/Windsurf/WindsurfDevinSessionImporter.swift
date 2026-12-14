import Foundation
#if os(macOS)
import SweetCookieKit
#endif

#if os(macOS)
enum WindsurfDevinSessionImporter {
    #if DEBUG
    typealias ImportOverride = @Sendable (BrowserDetection, ((String) -> Void)?) -> [SessionInfo]
    @TaskLocal static var preferredOverride: ImportOverride?
    @TaskLocal static var fallbackOverride: ImportOverride?
    #endif
    static let defaultPreferredBrowsers: [Browser] = [.chrome]
    static let fallbackBrowsers = ChromiumLocalStorageDiscovery.defaultBrowsers.filter { $0 != .chrome }

    struct SessionInfo: Equatable {
        let session: WindsurfDevinSessionAuth
        let sourceLabel: String
    }

    static func deduplicateSessions(_ sessions: [SessionInfo]) -> [SessionInfo] {
        var seenSessionTokens = Set<String>()
        return sessions.filter { seenSessionTokens.insert($0.session.sessionToken).inserted }
    }

    static func session(from storage: [String: String], sourceLabel: String) -> SessionInfo? {
        guard let sessionToken = storage["devin_session_token"],
              let auth1Token = storage["devin_auth1_token"],
              let accountID = storage["devin_account_id"],
              let primaryOrgID = storage["devin_primary_org_id"]
        else {
            return nil
        }

        return SessionInfo(
            session: WindsurfDevinSessionAuth(
                sessionToken: sessionToken,
                auth1Token: auth1Token,
                accountID: accountID,
                primaryOrgID: primaryOrgID),
            sourceLabel: sourceLabel)
    }

    static func decodedStorageValue(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        if let decoded = try? JSONDecoder().decode(String.self, from: Data(trimmed.utf8)) {
            return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct LocalStorageSnapshot: Equatable {
        let storage: [String: String]
        let sourceSuffix: String?
    }

    typealias LocalStorageOriginEntries = (
        origin: URL,
        entries: [SweetCookieKit.ChromiumLocalStorageEntry])

    static let localStorageOrigins = [
        URL(string: "https://app.devin.ai")!,
        URL(string: "https://windsurf.com")!,
    ]

    static func importSessions(
        browserDetection: BrowserDetection,
        browsers: [Browser],
        logger: ((String) -> Void)?) -> [SessionInfo]
    {
        #if DEBUG
        if let override = browsers == self.defaultPreferredBrowsers ? self.preferredOverride : self.fallbackOverride {
            return override(browserDetection, logger)
        }
        #endif
        let log: (String) -> Void = { logger?("[windsurf-storage] \($0)") }
        var sessions: [SessionInfo] = []
        let candidates = ChromiumLocalStorageDiscovery.candidates(
            browserDetection: browserDetection,
            browsers: browsers)
        if !candidates.isEmpty {
            log("Chrome local storage candidates: \(candidates.count)")
        }

        for candidate in candidates {
            let snapshots = self.readLocalStorageSnapshots(from: candidate.url, logger: log)
            for snapshot in snapshots {
                let sourceLabel = snapshot.sourceSuffix.map { "\(candidate.label) (\($0))" } ?? candidate.label
                guard let session = self.session(from: snapshot.storage, sourceLabel: sourceLabel) else { continue }
                log("Found Windsurf devin session in \(sourceLabel)")
                sessions.append(session)
            }
        }

        return self.deduplicateSessions(sessions)
    }

    private static func readLocalStorageSnapshots(
        from levelDBURL: URL,
        logger: @escaping (String) -> Void) -> [LocalStorageSnapshot]
    {
        let originEntries = Self.localStorageOrigins.map { origin in
            let entries = SweetCookieKit.ChromiumLocalStorageReader.readEntries(
                for: origin.absoluteString,
                in: levelDBURL,
                logger: logger)
            return (origin: origin, entries: entries)
        }

        let textEntries = SweetCookieKit.ChromiumLocalStorageReader.readTextEntries(
            in: levelDBURL,
            logger: logger)
        return self.localStorageSnapshots(from: originEntries, textEntries: textEntries)
    }

    static func localStorageSnapshots(
        from originEntries: [LocalStorageOriginEntries],
        textEntries: [SweetCookieKit.ChromiumLevelDBTextEntry] = []) -> [LocalStorageSnapshot]
    {
        var snapshots = originEntries.compactMap { originEntry -> LocalStorageSnapshot? in
            self.snapshot(
                from: originEntry.entries.lazy.map { ($0.key, $0.value) },
                suffix: originEntry.origin.host ?? originEntry.origin.absoluteString)
        }
        if let text = self.snapshot(from: textEntries.lazy.map { ($0.key, $0.value) }, suffix: nil) {
            snapshots.append(text)
        }
        return snapshots
    }

    private static func snapshot(
        from entries: some Sequence<(String, String)>,
        suffix: String?) -> LocalStorageSnapshot?
    {
        var storage: [String: String] = [:]
        for (key, value) in entries where storage[key] == nil && Self.targetKeys.contains(key) {
            storage[key] = self.decodedStorageValue(value)
            if storage.count == Self.targetKeys.count {
                return LocalStorageSnapshot(storage: storage, sourceSuffix: suffix)
            }
        }
        return nil
    }

    private static let targetKeys: Set<String> = [
        "devin_session_token",
        "devin_auth1_token",
        "devin_account_id",
        "devin_primary_org_id",
    ]
}
#endif
