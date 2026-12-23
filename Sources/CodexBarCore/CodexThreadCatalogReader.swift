import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct CodexThreadCatalog: Sendable {
    static let empty = CodexThreadCatalog(entriesById: [:], entriesByRolloutPath: [:], fingerprint: nil)

    let entriesById: [String: CodexThreadCatalogEntry]
    let entriesByRolloutPath: [String: CodexThreadCatalogEntry]
    let fingerprint: String?

    func entry(sessionId: String?, rolloutPath: String) -> CodexThreadCatalogEntry? {
        if let sessionId, let entry = self.entriesById[sessionId] {
            return entry
        }
        return self.entriesByRolloutPath[URL(fileURLWithPath: rolloutPath).standardizedFileURL.path]
    }
}

enum CodexThreadCatalogCompleteness: Sendable, Equatable {
    case complete
    case unavailable(CodexThreadCatalogFailure)
}

enum CodexThreadCatalogFailure: Sendable, Equatable {
    case missing
    case locked
    case corrupt
    case incompatible
    case unreadable
}

struct CodexThreadCatalogReadResult: Sendable {
    let catalog: CodexThreadCatalog
    let completeness: CodexThreadCatalogCompleteness

    var isComplete: Bool {
        self.completeness == .complete
    }
}

struct CodexThreadCatalogEntry: Sendable, Equatable {
    let id: String
    let rolloutPath: String
    let cwd: String?
    let title: String?
    let preview: String?
    let modelProvider: String?
    let model: String?
    let reasoningEffort: String?
    let createdAtUnixMs: Int64?
    let updatedAtUnixMs: Int64?
    let archived: Bool
}

enum CodexThreadCatalogReader {
    static func load(options: CostUsageScanner.Options) -> CodexThreadCatalog {
        self.loadResult(options: options).catalog
    }

    static func loadResult(options: CostUsageScanner.Options) -> CodexThreadCatalogReadResult {
        let url = CodexLocalDataScope.resolve(options: options).stateDatabaseURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return CodexThreadCatalogReadResult(
                catalog: .empty,
                completeness: .unavailable(.missing))
        }

        #if canImport(SQLite3) || canImport(CSQLite3)
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let db else {
            sqlite3_close(db)
            return self.failure(openResult)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 250)
        sqlite3_exec(db, "PRAGMA query_only = ON", nil, nil, nil)

        let sql = "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'threads')"
        guard let exists = try? CostUsageStore.scalarInt(db, sql) else { return self.failure(sqlite3_errcode(db)) }
        guard exists != 0 else {
            return CodexThreadCatalogReadResult(catalog: .empty, completeness: .unavailable(.incompatible))
        }
        guard let entries = self.readEntries(db) else { return self.failure(sqlite3_errcode(db)) }
        let fingerprint = self.fingerprint(databaseURL: url, db: db)
        let catalog = CodexThreadCatalog(
            entriesById: Dictionary(uniqueKeysWithValues: entries.lazy.map { ($0.id, $0) }),
            entriesByRolloutPath: Dictionary(uniqueKeysWithValues: entries.lazy.map {
                (URL(fileURLWithPath: $0.rolloutPath).standardizedFileURL.path, $0)
            }),
            fingerprint: fingerprint)
        return CodexThreadCatalogReadResult(catalog: catalog, completeness: .complete)
        #else
        return CodexThreadCatalogReadResult(
            catalog: .empty,
            completeness: .unavailable(.incompatible))
        #endif
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private static func failure(_ code: Int32) -> CodexThreadCatalogReadResult {
        let failure: CodexThreadCatalogFailure = switch code {
        case SQLITE_BUSY, SQLITE_LOCKED: .locked
        case SQLITE_CORRUPT, SQLITE_NOTADB: .corrupt
        default: .unreadable
        }
        return CodexThreadCatalogReadResult(catalog: .empty, completeness: .unavailable(failure))
    }

    private static func readEntries(_ db: OpaquePointer) -> [CodexThreadCatalogEntry]? {
        let query = """
        SELECT id, rollout_path, cwd, title, preview, model_provider, model, reasoning_effort,
               created_at_ms, updated_at_ms, created_at, updated_at, archived
        FROM threads
        """
        guard let stmt = try? CostUsageStore.prepare(db, query) else { return nil }
        defer { sqlite3_finalize(stmt) }

        var entries: [CodexThreadCatalogEntry] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { return nil }
            guard let id = CostUsageStore.columnText(stmt, at: 0),
                  let rolloutPath = CostUsageStore.columnText(stmt, at: 1)
            else { continue }
            entries.append(CodexThreadCatalogEntry(
                id: id,
                rolloutPath: rolloutPath,
                cwd: CostUsageStore.columnText(stmt, at: 2),
                title: CodexThreadMetadataReader.string(stmt, column: 3),
                preview: CodexThreadMetadataReader.string(stmt, column: 4),
                modelProvider: CodexThreadMetadataReader.string(stmt, column: 5),
                model: CodexThreadMetadataReader.string(stmt, column: 6),
                reasoningEffort: CodexThreadMetadataReader.string(stmt, column: 7),
                createdAtUnixMs: self.integer(stmt, preferredColumn: 8, fallbackColumn: 10),
                updatedAtUnixMs: self.integer(stmt, preferredColumn: 9, fallbackColumn: 11),
                archived: sqlite3_column_int(stmt, 12) != 0))
        }
        return entries
    }

    private static func fingerprint(databaseURL: URL, db: OpaquePointer) -> String {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: databaseURL.path)) ?? [:]
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let walAttributes = (try? FileManager.default.attributesOfItem(atPath: walURL.path)) ?? [:]
        let walSize = (walAttributes[.size] as? NSNumber)?.int64Value ?? -1
        let walMtime = (walAttributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        let summary = self.catalogSummary(db)
        return [
            databaseURL.standardizedFileURL.path,
            "size=\(size)",
            "mtime=\(Int64(mtime * 1000))",
            "walSize=\(walSize)",
            "walMtime=\(Int64(walMtime * 1000))",
            "rows=\(summary.rowCount)",
            "maxUpdated=\(summary.maxUpdatedAtUnixMs ?? -1)",
        ].joined(separator: "|")
    }

    private static func catalogSummary(_ db: OpaquePointer) -> (rowCount: Int64, maxUpdatedAtUnixMs: Int64?) {
        let sql = """
        SELECT COUNT(*), MAX(CASE WHEN updated_at_ms IS NOT NULL THEN updated_at_ms
            ELSE updated_at * 1000 END) FROM threads
        """
        guard let stmt = try? CostUsageStore.prepare(db, sql) else { return (0, nil) }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, nil) }
        return (sqlite3_column_int64(stmt, 0), CostUsageStore.columnInt64(stmt, at: 1))
    }

    private static func integer(
        _ stmt: OpaquePointer,
        preferredColumn: Int32,
        fallbackColumn: Int32) -> Int64?
    {
        CostUsageStore.columnInt64(stmt, at: preferredColumn)
            ?? CostUsageStore.columnInt64(stmt, at: fallbackColumn).map { $0 * 1000 }
    }
    #endif
}
