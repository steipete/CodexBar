#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A finished Codex history, before the names that Codex can change at any time are filled in.
struct CodexHistoryReport: Sendable {
    let daily: CostUsageDailyReport
    let projects: [CostUsageProjectBreakdown]
    let sessions: [CostUsageSessionBreakdown]
    let projectSessionIDs: [String: Set<String>]
    let coverage: CostUsageStoreReadView.HistoryCoverage
    let hasCurrentProjects: Bool
    /// Only the menu reads them, and they are the largest part of a long history.
    let includesQuotaSlices: Bool
}

/// Everything a scan reads besides its ledger and the priority turns, which are compared separately.
/// The ledger remembers those of its last scan, so a restart alone does not call for another one.
struct CodexHistorySources: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        let since: String
        let until: String
        let scanSince: String
        let scanUntil: String
        let timeZone: String

        init(_ range: CostUsageScanner.CostUsageDayRange) {
            self.since = range.sinceKey
            self.until = range.untilKey
            self.scanSince = range.scanSinceKey
            self.scanUntil = range.scanUntilKey
            self.timeZone = range.calendar.timeZone.identifier
        }
    }

    var window: Window
    let sessionFiles: Data
    /// The scan's own key, so prices of other providers do not count as a change.
    let prices: String
    /// A new version can read more from the same sessions.
    var parser = CodexParserHash.value

    /// Whether a scan of these sources leaves nothing to scan for `other`. A scan passes over sessions from outside
    /// its window, so it says nothing about a longer one. The ledger's days follow the time zone.
    func includes(_ other: Self) -> Bool {
        self.sessionFiles == other.sessionFiles && self.prices == other.prices && self.parser == other.parser
            && self.window.timeZone == other.window.timeZone
            && self.window.scanSince <= other.window.scanSince && other.window.scanUntil <= self.window.scanUntil
    }

    func scanned(_ range: CostUsageScanner.CostUsageDayRange) -> Self {
        var scanned = self
        scanned.window = Window(range)
        return scanned
    }

    /// Returns nil for folders that cannot be read or are links. What those mean is up to the scan.
    static func read(
        options: CostUsageScanner.Options,
        range: CostUsageScanner.CostUsageDayRange,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> Self?
    {
        var digest = SHA256()
        for root in CostUsageScanner.codexSessionsRoots(options: options) {
            digest.update(data: Data("\(root.path)\n".utf8))
            guard try self.add(folder: root.path, to: &digest, checkCancellation: checkCancellation)
            else { return nil }
        }
        return Self(
            window: Window(range),
            sessionFiles: Data(digest.finalize()),
            prices: CostUsageScanner.codexPricingKey(
                modelsDevArtifact: ModelsDevCache.load(cacheRoot: options.cacheRoot).artifact))
    }

    /// Costs one `stat` per session, of the target if it is a link.
    private static func add(
        folder path: String,
        to digest: inout SHA256,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> Bool
    {
        try checkCancellation?()
        guard let stream = opendir(path) else { return errno == ENOENT }
        defer { closedir(stream) }
        var sessions: [String] = []
        var folders: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { return false }
                break
            }
            let type = Int(entry.pointee.d_type)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, { bytes in
                String(validatingCString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
            }) else { return false }
            if name.hasPrefix(".") { continue }
            // Compressing a session replaces it by an archive, so both decide what the history holds.
            let isSession = name.lowercased().hasSuffix(".jsonl") || name.lowercased().hasSuffix(".jsonl.zst")
            if type == Int(DT_DIR) {
                folders.append(name)
            } else if type != Int(DT_REG), self.isFolder(path + "/" + name) {
                return false
            } else if isSession {
                sessions.append(name)
            }
        }
        for name in sessions.sorted() {
            // A file that vanished since the listing changes the next digest.
            guard let stamp = try? CostUsageClaudeFileStamp.readIfPresent(atPath: path + "/" + name) else { continue }
            digest.update(data: Data(
                "\(name)|\(stamp.fileID)|\(stamp.size)|\(stamp.modifiedSeconds)|\(stamp.modifiedNanoseconds)\n".utf8))
        }
        for name in folders.sorted() {
            digest.update(data: Data("\(name)/\n".utf8))
            guard try self.add(folder: path + "/" + name, to: &digest, checkCancellation: checkCancellation)
            else { return false }
        }
        digest.update(data: Data("..\n".utf8))
        return true
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }
}

/// A finished history of a ledger. Most updates find nothing new, and reading the whole ledger only to build the same
/// report again was most of what the app did while idle.
struct KeptCodexHistory: Sendable {
    let sources: CodexHistorySources
    /// What the last scan read, whose window can be longer.
    let scanned: CodexHistorySources
    let priorityTurns: [String: CostUsageScanner.CodexPriorityTurnMetadata]
    let ledgerStamp: CostUsageStore.DatabaseStamp
    let report: CodexHistoryReport

    /// `sources` were read before the scan, so a session that grew meanwhile differs at the next update.
    init?(
        _ report: CodexHistoryReport,
        view: CostUsageStoreReadView,
        sources: CodexHistorySources,
        ledgerStamp: CostUsageStore.DatabaseStamp,
        options: CostUsageScanner.Options)
    {
        view.seedPriorityTurns(options: options)
        // A scan that was postponed or could not save leaves the sources of an older one behind.
        guard let scanned = view.scannedSources, scanned.includes(sources),
              !view.hasPendingScan, report.coverage != .unavailable, report.hasCurrentProjects,
              let turns = Self.priorityTurns(window: sources.window, options: options),
              view.hasPriced(turns)
        else { return nil }
        self.sources = sources
        self.scanned = scanned
        self.priorityTurns = turns
        self.ledgerStamp = ledgerStamp
        self.report = report
    }

    func answers(window: CodexHistorySources.Window, needsQuotaSlices: Bool) -> Bool {
        self.sources.window == window && (self.report.includesQuotaSlices || !needsQuotaSlices)
    }

    /// Whether the ledger still holds everything in `sources`, whose window can be another one.
    func isCurrent(for sources: CodexHistorySources, options: CostUsageScanner.Options) -> Bool {
        self.scanned.includes(sources)
            && Self.priorityTurns(window: self.sources.window, options: options) == self.priorityTurns
    }

    /// Codex records the service tier of a turn in its own database, sometimes after the turn's usage. The database
    /// also holds unrelated logs, so its change time says nothing. A lookup reads only what was added since the last.
    private static func priorityTurns(
        window: CodexHistorySources.Window,
        options: CostUsageScanner.Options) -> [String: CostUsageScanner.CodexPriorityTurnMetadata]?
    {
        let resolution = CostUsageScanner.resolveCodexPriorityTurns(
            databaseURL: options.codexTraceDatabaseURL,
            sinceDayKey: window.scanSince,
            untilDayKey: window.scanUntil)
        return resolution.validationPending ? nil : resolution.turns
    }
}

extension CostUsageStore {
    /// Any write to the ledger, by this process or another, moves its stamp.
    func currentKeptCodexHistories() -> [KeptCodexHistory] {
        let stamp = self.currentDatabaseStamp()
        self.keptCodexHistories.removeAll { $0.ledgerStamp != stamp }
        return self.keptCodexHistories
    }

    /// The menu and the spend overview load different windows right after each other, so both have a place.
    func keep(_ history: KeptCodexHistory) {
        self.keptCodexHistories.removeAll { $0.sources.window == history.sources.window }
        self.keptCodexHistories = self.keptCodexHistories.suffix(1) + [history]
    }

    func forgetKeptCodexHistories() {
        self.keptCodexHistories = []
    }
}
