#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Independent OpenCodex usage cache. Never writes Codex `cost-usage.sqlite`.
public struct OpenCodexUsageStore: Sendable {
    /// Schema v2 lives in a versioned filename so a v1 build keeps using `opencodex-usage.sqlite`.
    /// Leave that older file alone; do not delete it.
    public static let databaseFilename = "opencodex-usage-v2.sqlite"
    private static let schemaVersion = 2
    private static let cursorMetaKey = "parseCursor"

    private let databaseURL: URL

    public init(cacheRoot: URL) {
        self.databaseURL = cacheRoot.appendingPathComponent(Self.databaseFilename, isDirectory: false)
    }

    /// Test-only. Unset in production; the optional call in `incrementalReload` is a no-op.
    @TaskLocal private static var incrementalPostParseHookForTesting: (@Sendable () -> Void)?

    static func withLogReadRecorderForTesting<T>(
        _ recorder: OpenCodexUsageParser.LogReadRecorder,
        operation: () throws -> T) rethrows -> T
    {
        try OpenCodexUsageParser.withLogReadRecorderForTesting(recorder, operation: operation)
    }

    static func withIncrementalPostParseHookForTesting<T>(
        _ hook: @escaping @Sendable () -> Void,
        operation: () throws -> T) rethrows -> T
    {
        try self.$incrementalPostParseHookForTesting.withValue(hook) {
            try operation()
        }
    }

    static func incrementalPostParseHookInstalledForTesting() -> Bool {
        self.incrementalPostParseHookForTesting != nil
    }

    public func loadSnapshot(
        logURL: URL,
        now: Date,
        historyDays: Int,
        calendar: Calendar,
        customPricing: CostUsageCustomPricing = .empty,
        fileManager: FileManager = .default) throws -> CostUsageTokenSnapshot
    {
        let entries = try self.loadEntries(logURL: logURL, fileManager: fileManager)
        return OpenCodexUsageAggregator.snapshot(
            entries: entries,
            now: now,
            historyDays: historyDays,
            calendar: calendar,
            customPricing: customPricing)
    }

    public func loadEntries(logURL: URL, fileManager: FileManager = .default) throws -> [OpenCodexUsageEntry] {
        var shouldRetryStaleWrite = true
        while true {
            guard let identity = try Self.statLog(at: logURL) else { return [] }
            if let cached = self.readCachedState(for: identity) {
                if identity.size == cached.parseCursor.parsedOffset {
                    return cached.entries
                }
                if let entries = try self.incrementalReload(
                    logURL: logURL,
                    identity: identity,
                    cursor: cached.parseCursor,
                    existing: cached.entries,
                    fileManager: fileManager)
                {
                    return entries
                }
                if shouldRetryStaleWrite {
                    // Another loader changed the durable cursor. Re-run the cursor path once
                    // against that durable state, then fall back to a full reload.
                    shouldRetryStaleWrite = false
                    continue
                }
                return try self.fullReload(logURL: logURL, identity: identity, fileManager: fileManager)
            }
            return try self.fullReload(logURL: logURL, identity: identity, fileManager: fileManager)
        }
    }

    func parseCursorForTesting() -> (
        parsedOffset: Int64,
        prefixDigest: String,
        fileIdentity: String,
        path: String)?
    {
        guard let cursor = self.readCursor() else { return nil }
        return (cursor.parsedOffset, cursor.prefixDigest, cursor.fileIdentity, cursor.path)
    }

    func writeIncrementalEntriesForTesting(
        _ entries: [OpenCodexUsageEntry],
        path: String,
        fileIdentity: String,
        parsedOffset: Int64,
        prefixDigest: String)
    {
        let cursor = ParseCursor(
            path: path,
            fileIdentity: fileIdentity,
            parsedOffset: parsedOffset,
            prefixDigest: prefixDigest)
        _ = self.writeEntries(entries, cursor: cursor, baseCursor: cursor)
    }

    private func fullReload(
        logURL: URL,
        identity: LogIdentity,
        fileManager: FileManager,
        allowRetry: Bool = true) throws -> [OpenCodexUsageEntry]
    {
        let parsed: OpenCodexUsageParser.JSONLParseResult
        do {
            parsed = try OpenCodexUsageParser.parseLog(fileURL: logURL, from: 0, fileManager: fileManager)
        } catch is OpenCodexUsageParser.ChangedUnderReadError where allowRetry {
            guard let current = try Self.statLog(at: logURL) else { return [] }
            return try self.fullReload(logURL: logURL, identity: current, fileManager: fileManager, allowRetry: false)
        }
        guard let parsedIdentity = parsed.fileIdentity else { return [] }
        let pathIdentity: LogIdentity?
        do {
            pathIdentity = try Self.statLog(at: logURL)
        } catch where allowRetry {
            guard let current = try Self.statLog(at: logURL) else { return [] }
            return try self.fullReload(logURL: logURL, identity: current, fileManager: fileManager, allowRetry: false)
        }
        guard let pathIdentity else { return [] }
        if pathIdentity.fileIdentity != parsedIdentity {
            if allowRetry {
                return try self.fullReload(
                    logURL: logURL,
                    identity: pathIdentity,
                    fileManager: fileManager,
                    allowRetry: false)
            }
            return OpenCodexUsageEntry.dedupedAndSorted(parsed.entries)
        }
        let entries = OpenCodexUsageEntry.dedupedAndSorted(parsed.entries)
        let cursor = ParseCursor(
            path: identity.path,
            fileIdentity: parsedIdentity,
            parsedOffset: parsed.nextOffset,
            prefixDigest: parsed.prefixDigest)
        let committed = parsed.newlineTerminatedEntryCount == parsed.entries.count
            ? entries : OpenCodexUsageEntry.dedupedAndSorted(parsed.newlineTerminatedEntries)
        self.writeEntries(committed, cursor: cursor)
        return entries
    }

    /// Returns `nil` when the incremental write observed a durable cursor that is not `cursor`.
    private func incrementalReload(
        logURL: URL,
        identity: LogIdentity,
        cursor: ParseCursor,
        existing: [OpenCodexUsageEntry],
        fileManager: FileManager) throws -> [OpenCodexUsageEntry]?
    {
        let parsed: OpenCodexUsageParser.JSONLParseResult
        do {
            parsed = try OpenCodexUsageParser.parseLog(
                fileURL: logURL,
                from: cursor.parsedOffset,
                fileManager: fileManager,
                previousPrefixDigest: cursor.prefixDigest)
        } catch is OpenCodexUsageParser.ChangedUnderReadError {
            return try self.fullReload(logURL: logURL, identity: identity, fileManager: fileManager)
        }
        Self.incrementalPostParseHookForTesting?()
        // Closes the TOCTOU window between the pre-read `canReuseCursor` check and this tail
        // parse: a rotation or replacement in that window would otherwise merge cached rows from
        // the old file with bytes from the new one and persist a cursor for a path that no longer
        // names that file. A replacement that preserves path, st_dev, st_ino, size, AND the first
        // min(64 KiB, parsedOffset) bytes remains undetectable. `parsed.fileIdentity` is the
        // descriptor we actually read.
        guard let parsedIdentity = parsed.fileIdentity,
              let postIdentity = try Self.statLog(at: logURL) else { return [] }
        if parsedIdentity != identity.fileIdentity
            || !Self.isSameLogAfterTailRead(preRead: identity, postRead: postIdentity, cursor: cursor)
        {
            return try self.fullReload(logURL: logURL, identity: postIdentity, fileManager: fileManager)
        }
        if parsed.nextOffset != cursor.parsedOffset {
            let next = ParseCursor(
                path: identity.path,
                fileIdentity: parsedIdentity,
                parsedOffset: parsed.nextOffset,
                prefixDigest: parsed.prefixDigest)
            if self.writeEntries(parsed.newlineTerminatedEntries, cursor: next, baseCursor: cursor) == .stale {
                return nil
            }
        }
        return parsed.entries.isEmpty ? existing : OpenCodexUsageEntry.dedupedAndSorted(existing + parsed.entries)
    }

    private func readCachedState(for identity: LogIdentity)
    -> (parseCursor: ParseCursor, entries: [OpenCodexUsageEntry])? {
        guard let db = self.open(readOnly: true) else { return nil }
        defer { sqlite3_close(db) }
        guard Self.userVersion(db) == Self.schemaVersion,
              sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }
        defer { _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        guard let cursor = Self.parseCursor(from: db),
              Self.canReuseCursor(cursor, identity: identity),
              let entries = Self.readEntries(from: db)
        else { return nil }
        return (parseCursor: cursor, entries: entries)
    }

    private static func readEntries(from db: OpaquePointer) -> [OpenCodexUsageEntry]? {
        let sql = """
        SELECT request_id, timestamp, provider, model, usage_status, account_label, surface, conversation_id, \
        input_tokens, output_tokens, cached_input_tokens, cache_read_input_tokens, \
        cache_creation_input_tokens, reasoning_output_tokens, usage_total_tokens, total_tokens
        FROM entries
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { return nil }
        defer { sqlite3_finalize(statement) }
        var entries: [OpenCodexUsageEntry] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let requestID = CostUsageStore.columnText(statement, at: 0),
               let provider = CostUsageStore.columnText(statement, at: 2),
               let model = CostUsageStore.columnText(statement, at: 3),
               let statusRaw = CostUsageStore.columnText(statement, at: 4)
            {
                entries.append(OpenCodexUsageEntry(
                    requestID: requestID,
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                    provider: provider,
                    model: model,
                    usageStatus: OpenCodexUsageStatus(rawValue: statusRaw) ?? .unreported,
                    accountLogLabel: CostUsageStore.columnText(statement, at: 5),
                    surface: CostUsageStore.columnText(statement, at: 6),
                    conversationID: CostUsageStore.columnText(statement, at: 7),
                    usage: Self.tokenUsage(statement),
                    totalTokens: CostUsageStore.columnInt64(statement, at: 15).map(Int.init)))
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { return nil }
        return OpenCodexUsageEntry.dedupedAndSorted(entries)
    }

    @discardableResult
    private func writeEntries(
        _ entries: [OpenCodexUsageEntry],
        cursor: ParseCursor,
        baseCursor: ParseCursor? = nil) -> CachedWriteResult
    {
        guard let db = self.open(readOnly: false) else { return .applied }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return .applied }
        // Incremental appends only: after BEGIN IMMEDIATE, re-read the
        // durable cursor. Reject the write whenever it differs from the exact base cursor this
        // parse was derived from — another writer replaced the cache, including a different
        // home/path. Full reloads re-derived the whole file and must still replace even a newer
        // cursor (truncation, rotation, schema rebuild).
        if let baseCursor, Self.parseCursor(from: db) != baseCursor {
            _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            return .stale
        }
        if baseCursor == nil {
            _ = sqlite3_exec(db, "DELETE FROM entries", nil, nil, nil)
        }
        Self.setCursor(db, cursor)
        guard Self.insertEntries(db, entries) else {
            _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            return .applied
        }
        _ = sqlite3_exec(db, "COMMIT", nil, nil, nil)
        return .applied
    }

    private func open(readOnly: Bool) -> OpaquePointer? {
        if !readOnly {
            try? FileManager.default.createDirectory(
                at: self.databaseURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
        }
        var db: OpaquePointer?
        let flags = readOnly
            ? SQLITE_OPEN_READONLY
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(self.databaseURL.path, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 250)
        if !readOnly {
            _ = sqlite3_exec(db, "PRAGMA journal_mode = WAL", nil, nil, nil)
            _ = sqlite3_exec(db, "PRAGMA synchronous = NORMAL", nil, nil, nil)
            Self.ensureSchema(db)
        }
        return db
    }

    private func readCursor() -> ParseCursor? {
        guard let db = self.open(readOnly: true) else { return nil }
        defer { sqlite3_close(db) }
        guard Self.userVersion(db) == Self.schemaVersion else { return nil }
        return Self.parseCursor(from: db)
    }

    private static func parseCursor(from db: OpaquePointer) -> ParseCursor? {
        guard let statement = try? CostUsageStore.prepare(db, "SELECT value FROM meta WHERE key = ?") else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(Self.cursorMetaKey, to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let data = CostUsageStore.columnData(statement, at: 0)
        else { return nil }
        return try? JSONDecoder().decode(ParseCursor.self, from: data)
    }

    /// Threat model: the digest covers only the first min(64 KiB, parsedOffset) bytes, so an
    /// in-place rewrite past 64 KiB that preserves size and inode is not detected. Rotation
    /// changes the inode and truncation trips `size >= parsedOffset`. Acceptable because the log
    /// is append-only.
    private static func canReuseCursor(_ cursor: ParseCursor, identity: LogIdentity) -> Bool {
        cursor.parserVersion == 1
            && cursor.path == identity.path
            && cursor.fileIdentity == identity.fileIdentity
            && identity.size >= cursor.parsedOffset
            && self.prefixDigest(fileURL: identity.url, parsedOffset: cursor.parsedOffset) == cursor.prefixDigest
    }

    private static func isSameLogAfterTailRead(
        preRead: LogIdentity,
        postRead: LogIdentity,
        cursor: ParseCursor) -> Bool
    {
        postRead.path == preRead.path
            && postRead.fileIdentity == preRead.fileIdentity
            && self.canReuseCursor(cursor, identity: postRead)
    }

    private static func ensureSchema(_ db: OpaquePointer) {
        // Schema v2 lives in `opencodex-usage-v2.sqlite` so a v1 build keeps using
        // `opencodex-usage.sqlite`. Never delete that older file.
        // `!= schemaVersion` still rebuilds THIS file if the version is wrong (corrupt header,
        // leftover user_version 0, or a copied v1 payload).
        guard self.userVersion(db) != self.schemaVersion else { return }
        let sql = """
        DROP TABLE IF EXISTS entries;
        DROP TABLE IF EXISTS meta;
        CREATE TABLE meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE entries (
            request_id TEXT PRIMARY KEY,
            timestamp REAL NOT NULL,
            provider TEXT NOT NULL,
            model TEXT NOT NULL,
            usage_status TEXT NOT NULL,
            account_label TEXT,
            surface TEXT,
            conversation_id TEXT,
            input_tokens INTEGER,
            output_tokens INTEGER,
            cached_input_tokens INTEGER,
            cache_read_input_tokens INTEGER,
            cache_creation_input_tokens INTEGER,
            reasoning_output_tokens INTEGER,
            usage_total_tokens INTEGER,
            total_tokens INTEGER
        );
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return }
        _ = sqlite3_exec(db, "PRAGMA user_version = \(Self.schemaVersion)", nil, nil, nil)
    }

    private static func insertEntries(_ db: OpaquePointer, _ entries: [OpenCodexUsageEntry]) -> Bool {
        let sql = """
        INSERT OR REPLACE INTO entries(
            request_id, timestamp, provider, model, usage_status, account_label, surface, conversation_id,
            input_tokens, output_tokens, cached_input_tokens, cache_read_input_tokens,
            cache_creation_input_tokens, reasoning_output_tokens, usage_total_tokens, total_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { return false }
        defer { sqlite3_finalize(statement) }
        for entry in entries {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            CostUsageStore.bind(entry.requestID, to: statement, at: 1)
            sqlite3_bind_double(statement, 2, entry.timestamp.timeIntervalSince1970)
            CostUsageStore.bind(entry.provider, to: statement, at: 3)
            CostUsageStore.bind(entry.model, to: statement, at: 4)
            CostUsageStore.bind(entry.usageStatus.rawValue, to: statement, at: 5)
            CostUsageStore.bind(entry.accountLogLabel, to: statement, at: 6)
            CostUsageStore.bind(entry.surface, to: statement, at: 7)
            CostUsageStore.bind(entry.conversationID, to: statement, at: 8)
            CostUsageStore.bind(entry.usage?.inputTokens, to: statement, at: 9)
            CostUsageStore.bind(entry.usage?.outputTokens, to: statement, at: 10)
            CostUsageStore.bind(entry.usage?.cachedInputTokens, to: statement, at: 11)
            CostUsageStore.bind(entry.usage?.cacheReadInputTokens, to: statement, at: 12)
            CostUsageStore.bind(entry.usage?.cacheCreationInputTokens, to: statement, at: 13)
            CostUsageStore.bind(entry.usage?.reasoningOutputTokens, to: statement, at: 14)
            CostUsageStore.bind(entry.usage?.totalTokens, to: statement, at: 15)
            CostUsageStore.bind(entry.totalTokens, to: statement, at: 16)
            guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        }
        return true
    }

    private static func userVersion(_ db: OpaquePointer) -> Int {
        (try? Int(CostUsageStore.scalarInt(db, "PRAGMA user_version"))) ?? 0
    }

    private static func setCursor(_ db: OpaquePointer, _ cursor: ParseCursor) {
        let sql = "INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
        guard let data = try? JSONEncoder().encode(cursor),
              let statement = try? CostUsageStore.prepare(db, sql) else { return }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(Self.cursorMetaKey, to: statement, at: 1)
        CostUsageStore.bind(String(data: data, encoding: .utf8), to: statement, at: 2)
        _ = sqlite3_step(statement)
    }

    private static func tokenUsage(_ statement: OpaquePointer) -> OpenCodexTokenUsage? {
        guard (8...14).contains(where: { sqlite3_column_type(statement, $0) != SQLITE_NULL }) else { return nil }
        return OpenCodexTokenUsage(
            inputTokens: CostUsageStore.columnInt64(statement, at: 8).map(Int.init),
            outputTokens: CostUsageStore.columnInt64(statement, at: 9).map(Int.init),
            cachedInputTokens: CostUsageStore.columnInt64(statement, at: 10).map(Int.init),
            cacheReadInputTokens: CostUsageStore.columnInt64(statement, at: 11).map(Int.init),
            cacheCreationInputTokens: CostUsageStore.columnInt64(statement, at: 12).map(Int.init),
            reasoningOutputTokens: CostUsageStore.columnInt64(statement, at: 13).map(Int.init),
            totalTokens: CostUsageStore.columnInt64(statement, at: 14).map(Int.init))
    }

    private static func statLog(at url: URL) throws -> LogIdentity? {
        try url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else {
                throw POSIXError(.EINVAL)
            }
            var status = stat()
            guard stat(pointer, &status) == 0 else {
                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    return nil
                }
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            return LogIdentity(
                url: url,
                path: url.path,
                fileIdentity: "\(status.st_dev):\(status.st_ino)",
                size: Int64(status.st_size))
        }
    }

    /// Covers only the first min(64 KiB, parsedOffset) bytes; see `canReuseCursor` for the threat model.
    private static func prefixDigest(fileURL: URL, parsedOffset: Int64) -> String? {
        let length = min(Int64(OpenCodexUsageParser.prefixDigestByteLimit), max(0, parsedOffset))
        let prefix: Data
        if length == 0 {
            prefix = Data()
        } else {
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Int(length)), data.count == Int(length) else {
                return nil
            }
            prefix = data
        }
        return SHA256.hash(data: prefix).map { String(format: "%02x", $0) }.joined()
    }

    private enum CachedWriteResult: Equatable {
        case applied
        case stale
    }

    private struct ParseCursor: Equatable, Sendable, Codable {
        // Missing on caches written before checked numeric conversion, including older writers.
        var parserVersion: Int? = 1
        var path: String
        var fileIdentity: String
        var parsedOffset: Int64
        var prefixDigest: String
    }

    private struct LogIdentity: Equatable, Sendable {
        var url: URL
        var path: String
        var fileIdentity: String
        var size: Int64
    }
}
