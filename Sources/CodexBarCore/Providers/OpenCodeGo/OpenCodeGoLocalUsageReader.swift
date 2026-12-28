import Foundation

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

public enum OpenCodeGoLocalUsageError: LocalizedError, Sendable, Equatable {
    case notDetected
    case historyUnavailable(String)
    case sqliteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notDetected:
            "OpenCode Go not detected. Log in with OpenCode Go or use it locally first."
        case let .historyUnavailable(message):
            "OpenCode Go local usage history is unavailable: \(message)"
        case let .sqliteFailed(message):
            "SQLite error reading OpenCode Go usage: \(message)"
        }
    }
}

public struct OpenCodeGoLocalUsageReader: Sendable {
    private static let fiveHours: TimeInterval = 5 * 60 * 60
    private static let week: TimeInterval = 7 * 24 * 60 * 60
    private static let limits = (session: 12.0, weekly: 30.0, monthly: 60.0)

    private static let sharedCache = CacheBox()
    private let cache: CacheBox
    private let authURL: URL
    private let databaseURL: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let openCodeDirectory = homeDirectory.appendingPathComponent(".local/share/opencode", isDirectory: true)
        self.cache = Self.sharedCache
        self.authURL = openCodeDirectory.appendingPathComponent("auth.json", isDirectory: false)
        self.databaseURL = openCodeDirectory.appendingPathComponent("opencode.db", isDirectory: false)
    }

    public init(authURL: URL, databaseURL: URL) {
        self.cache = CacheBox()
        self.authURL = authURL
        self.databaseURL = databaseURL
    }

    #if DEBUG
    @TaskLocal static var scanObserverForTesting: (@Sendable () -> Void)?
    @TaskLocal static var dailyEntryObserverForTesting: (@Sendable () -> Void)?
    #endif

    public func fetch(
        now: Date = Date(),
        historyDays: Int = 30,
        calendar: Calendar = .current) throws -> OpenCodeGoUsageSnapshot
    {
        guard FileManager.default.fileExists(atPath: self.databaseURL.path) else {
            throw self.missingHistory("database not found")
        }
        let snapshot = try self.cache.read(
            at: self.databaseURL,
            now: now,
            historyDays: historyDays,
            calendar: calendar)
        {
            #if DEBUG
            Self.scanObserverForTesting?()
            #endif
            return try self.withDatabase { try self.readRows(db: $0) }
        }
        guard let snapshot else { throw self.missingHistory("no local usage rows") }
        return snapshot
    }

    private func withDatabase<T>(_ read: (OpaquePointer?) throws -> T) throws -> T {
        let url = self.databaseURL.resolvingSymlinksInPath()
        func open(immutable: Bool) throws -> T {
            var db: OpaquePointer?
            let filename = immutable ? "\(url.absoluteURL.absoluteString)?immutable=1" : url.path
            let flags = immutable ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READONLY
            let result = sqlite3_open_v2(filename, &db, flags, nil)
            defer { sqlite3_close(db) }
            guard result == SQLITE_OK else { throw Self.sqliteFailure(db: db, resultCode: result) }
            sqlite3_busy_timeout(db, 250)
            return try read(db)
        }
        do {
            return try open(immutable: false)
        } catch let failure as SQLiteReadFailure {
            // A clean WAL shutdown can remove both sidecars while leaving the header in WAL mode.
            // Never bypass an active or unreadable WAL, including when the database is a symlink.
            guard failure.code == SQLITE_CANTOPEN,
                  (try? Self.fileExists(at: URL(fileURLWithPath: url.path + "-wal"))) == false,
                  (try? Self.fileExists(at: URL(fileURLWithPath: url.path + "-shm"))) == false
            else { throw OpenCodeGoLocalUsageError.sqliteFailed(failure.message) }
            do {
                return try open(immutable: true)
            } catch let fallbackFailure as SQLiteReadFailure {
                throw OpenCodeGoLocalUsageError.sqliteFailed(fallbackFailure.message)
            }
        }
    }

    private func readRows(db: OpaquePointer?) throws -> [UsageRow] {
        let hasMessages = try Self.hasTable(named: "message", db: db)
        let hasParts = try Self.hasTable(named: "part", db: db)
        let hasV2 = try Self.hasTable(named: "session_message", db: db)
        guard hasMessages || hasV2 else { throw Self.sqliteFailure(db: db, resultCode: SQLITE_ERROR) }
        let legacySQL = hasMessages
            ? (hasParts ? Self.messageAndPartUsageSQL
                : "SELECT createdMs, cost, modelID, tokens, messageID FROM (\(Self.providerMessagesSQL)) WHERE hasCost")
            : "SELECT NULL AS createdMs, NULL AS cost, NULL AS modelID, NULL AS tokens, NULL AS messageID WHERE 0"
        // Deduplicate only usable legacy costs; malformed copies must not hide a valid v2 request.
        // Let SQLite inline the shared queries instead of materializing another copy of the selected history.
        let sql = """
        WITH legacy_usage AS NOT MATERIALIZED (\(legacySQL))
        SELECT * FROM legacy_usage
        \(hasV2 ? Self.sessionMessageUsageSQL : "")
        """

        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepareResult == SQLITE_OK else {
            throw Self.sqliteFailure(db: db, resultCode: prepareResult)
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [UsageRow] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(stmt) }
            let createdMs = sqlite3_column_int64(stmt, 0)
            let cost = sqlite3_column_double(stmt, 1)
            guard createdMs > 0, cost >= 0, cost.isFinite else { continue }
            let model = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let tokens = sqlite3_column_text(stmt, 3).flatMap { json in
                try? JSONDecoder().decode(TokenCounts.self, from: Data(String(cString: json).utf8))
            }
            rows.append(UsageRow(
                createdMs: createdMs,
                cost: cost,
                model: model,
                tokens: tokens.flatMap { $0.isValid ? $0 : nil }))
        }
        guard step == SQLITE_DONE else { throw Self.sqliteFailure(db: db, resultCode: step) }
        return rows
    }

    private static func sqliteFailure(db: OpaquePointer?, resultCode: Int32) -> SQLiteReadFailure {
        SQLiteReadFailure(
            code: db.map { sqlite3_errcode($0) } ?? resultCode,
            message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error")
    }

    private static func hasTable(named name: String, db: OpaquePointer?) throws -> Bool {
        let result = sqlite3_table_column_metadata(db, nil, name, nil, nil, nil, nil, nil, nil)
        switch result {
        case SQLITE_OK: return true
        case SQLITE_ERROR: return false
        default: throw Self.sqliteFailure(db: db, resultCode: result)
        }
    }

    private static let providerMessagesSQL = """
        SELECT
          id AS messageID,
          CAST(COALESCE(json_extract(data, '$.time.created'), time_created) AS INTEGER) AS createdMs,
          CAST(json_extract(data, '$.cost') AS REAL) AS cost,
          json_type(data, '$.cost') IN ('integer', 'real') AS hasCost,
          COALESCE(json_extract(data, '$.modelID'), '') AS modelID,
          CASE WHEN json_type(data, '$.tokens') = 'object'
            THEN json_extract(data, '$.tokens') END AS tokens
        FROM message
        WHERE json_valid(data)
          AND json_extract(data, '$.providerID') = 'opencode-go'
          AND json_extract(data, '$.role') = 'assistant'
    """

    /// A literal first root type rules these parts out; every other JSON shape keeps the full predicate.
    static let messageAndPartUsageSQL = """
        WITH provider_messages AS (\(Self.providerMessagesSQL))
        SELECT
          CASE WHEN p.message_id IS NULL THEN m.createdMs ELSE
            CAST(COALESCE(json_extract(p.data, '$.time.created'), p.time_created, m.createdMs) AS INTEGER)
            END AS createdMs,
          CASE WHEN p.message_id IS NULL THEN m.cost ELSE CAST(json_extract(p.data, '$.cost') AS REAL) END AS cost,
          m.modelID AS modelID,
          CASE WHEN p.message_id IS NULL THEN m.tokens
            WHEN json_type(p.data, '$.tokens') = 'object' THEN json_extract(p.data, '$.tokens') END AS tokens,
          m.messageID AS messageID
        FROM provider_messages m
        LEFT JOIN part p ON m.messageID = p.message_id
          AND CASE WHEN substr(p.data, 1, 15) IN ('{"type":"tool",', '{"type":"text",')
            THEN 0 WHEN json_valid(p.data) THEN
              json_extract(p.data, '$.type') = 'step-finish'
              AND json_type(p.data, '$.cost') IN ('integer', 'real') ELSE 0 END
        WHERE p.message_id IS NOT NULL OR m.hasCost
    """

    private static let sessionMessageUsageSQL = """
        UNION ALL
        SELECT
          CAST(COALESCE(json_extract(s.data, '$.time.created'), s.time_created) AS INTEGER) AS createdMs,
          CAST(json_extract(s.data, '$.cost') AS REAL) AS cost,
          COALESCE(json_extract(s.data, '$.model.id'), '') AS modelID,
          CASE WHEN json_type(s.data, '$.tokens') = 'object'
            THEN json_extract(s.data, '$.tokens') END AS tokens,
          s.id AS messageID
        FROM session_message s
        WHERE s.type IN ('assistant', 'compaction')
          AND json_valid(s.data)
          AND json_extract(s.data, '$.model.providerID') = 'opencode-go'
          AND json_type(s.data, '$.cost') IN ('integer', 'real')
          AND NOT EXISTS (
            SELECT 1 FROM legacy_usage m WHERE m.messageID = s.id
              AND m.createdMs > 0 AND m.cost BETWEEN 0 AND \(Double.greatestFiniteMagnitude))
    """

    private struct DatabaseFingerprint: Equatable {
        let path: String
        let fileNumber: UInt64
        let size: UInt64
        let modificationDate: Date
        let walFileNumber: UInt64?
        let walSize: UInt64?
        let walModificationDate: Date?

        static func current(for url: URL) -> Self? {
            let url = url.resolvingSymlinksInPath()
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let fileNumber = attrs[.systemFileNumber] as? UInt64,
                  let size = attrs[.size] as? UInt64,
                  let mtime = attrs[.modificationDate] as? Date
            else { return nil }
            let walAttrs = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")
            return Self(
                path: url.path,
                fileNumber: fileNumber,
                size: size,
                modificationDate: mtime,
                walFileNumber: walAttrs?[.systemFileNumber] as? UInt64,
                walSize: walAttrs?[.size] as? UInt64,
                walModificationDate: walAttrs?[.modificationDate] as? Date)
        }
    }

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var entry: (fingerprint: DatabaseFingerprint, rows: [UsageRow]?, aggregate: Aggregate?)?
        private static let byteLimit = 4 * 1024 * 1024

        func read(
            at url: URL,
            now: Date,
            historyDays: Int,
            calendar: Calendar,
            scan: () throws -> [UsageRow]) rethrows -> OpenCodeGoUsageSnapshot?
        {
            self.lock.lock()
            defer { self.lock.unlock() }
            let fingerprint = DatabaseFingerprint.current(for: url)
            let cached = self.entry.flatMap { $0.fingerprint == fingerprint ? $0 : nil }
            if cached?.rows?.isEmpty == true { return nil }
            if let snapshot = cached?.aggregate?.snapshot(now: now, historyDays: historyDays, calendar: calendar) {
                return snapshot
            }

            self.entry = nil
            let rows = try cached?.rows ?? scan()
            let result = OpenCodeGoLocalUsageReader.snapshot(
                rows: rows, now: now, historyDays: historyDays, calendar: calendar)
            guard let fingerprint, DatabaseFingerprint.current(for: url) == fingerprint else { return result?.snapshot }
            guard let result else {
                self.entry = (fingerprint, [], nil)
                return nil
            }

            // Keep small scans for changes of reporting day or range. Use the remaining budget
            // for the same moving-window projection that already serves large histories.
            let rowStorage = rows.capacity * MemoryLayout<UsageRow>.stride
            let rowBytes = rowStorage > Self.byteLimit ? rowStorage
                : rows.reduce(rowStorage) { $0 + $1.model.utf8.count }
            let keepRows = rowBytes <= Self.byteLimit
            let aggregate = Aggregate(
                rows: rows,
                snapshot: result.snapshot,
                monthEndMs: result.monthEndMs,
                historyDays: historyDays,
                calendar: calendar,
                byteLimit: Self.byteLimit - (keepRows ? rowBytes : 0))
            if keepRows || aggregate != nil {
                self.entry = (fingerprint, keepRows ? rows : nil, aggregate)
            }
            return result.snapshot
        }
    }

    private struct Aggregate {
        private struct RollingCost {
            let createdMs: Int64
            let cost: Double
        }

        private let base: OpenCodeGoUsageSnapshot
        private let rolling: [RollingCost]
        private let historyDays: Int
        private let calendar: Calendar
        private let weekEndMs: Int64
        private let monthEndMs: Int64
        private let validUntil: Date

        init?(
            rows: [UsageRow],
            snapshot: OpenCodeGoUsageSnapshot,
            monthEndMs: Int64,
            historyDays: Int,
            calendar: Calendar,
            byteLimit: Int)
        {
            let historyDays = max(1, historyDays)
            guard calendar.date(byAdding: .day, value: -(historyDays - 1), to: snapshot.updatedAt) != nil else {
                return nil
            }
            var bytes = MemoryLayout<Self>.stride
                + snapshot.daily.capacity * MemoryLayout<CostUsageDailyReport.Entry>.stride
            for day in snapshot.daily {
                bytes += day.date.utf8.count
                let models = day.modelsUsed ?? []
                bytes += models.capacity * MemoryLayout<String>.stride
                for model in models {
                    bytes += model.utf8.count
                }
                let breakdowns = day.modelBreakdowns ?? []
                bytes += breakdowns.capacity * MemoryLayout<CostUsageDailyReport.ModelBreakdown>.stride
                for model in breakdowns {
                    bytes += model.modelName.utf8.count
                }
                guard bytes <= byteLimit else { return nil }
            }
            let now = snapshot.updatedAt
            let nowMs = Int64(now.timeIntervalSince1970 * 1000)
            let sessionStart = nowMs - Int64(OpenCodeGoLocalUsageReader.fiveHours * 1000)
            // Scaling a fractional timestamp can round up to the next integer millisecond.
            let roundedNowIsFuture = Date(timeIntervalSince1970: TimeInterval(nowMs) / 1000) > now
            var rolling: [RollingCost] = []
            var nextFutureMs: Int64?
            for row in rows {
                if row.createdMs > nowMs || (row.createdMs == nowMs && roundedNowIsFuture) {
                    nextFutureMs = min(nextFutureMs ?? row.createdMs, row.createdMs)
                } else if row.createdMs >= sessionStart {
                    bytes += MemoryLayout<RollingCost>.stride
                    guard bytes <= byteLimit else { return nil }
                    rolling.append(RollingCost(createdMs: row.createdMs, cost: row.cost))
                }
            }
            let spareBytes = (rolling.capacity - rolling.count) * MemoryLayout<RollingCost>.stride
            guard bytes + spareBytes <= byteLimit,
                  let dayEnd = calendar.dateInterval(of: .day, for: now)?.end
            else { return nil }
            self.weekEndMs = Int64((OpenCodeGoLocalUsageReader.startOfUTCWeek(now: now).timeIntervalSince1970
                    + OpenCodeGoLocalUsageReader.week) * 1000)
            self.monthEndMs = monthEndMs
            let untilMs = min(min(self.weekEndMs, self.monthEndMs), nextFutureMs ?? Int64.max)
            let validUntil = min(dayEnd, Date(timeIntervalSince1970: Double(untilMs) / 1000))
            guard validUntil.timeIntervalSince1970.isFinite, validUntil > now else { return nil }
            self.base = snapshot
            self.rolling = rolling
            self.historyDays = historyDays
            self.calendar = calendar
            self.validUntil = validUntil
        }

        func snapshot(now: Date, historyDays: Int, calendar: Calendar) -> OpenCodeGoUsageSnapshot? {
            let historyDays = max(1, historyDays)
            guard now >= self.base.updatedAt, now < self.validUntil,
                  calendar == self.calendar, historyDays <= self.historyDays
            else { return nil }
            let nowMs = Int64(now.timeIntervalSince1970 * 1000)
            let fiveHoursMs = Int64(OpenCodeGoLocalUsageReader.fiveHours * 1000)
            var cost = 0.0
            var oldestMs = nowMs
            for row in self.rolling where row.createdMs >= nowMs - fiveHoursMs && row.createdMs < nowMs {
                cost += row.cost
                oldestMs = min(oldestMs, row.createdMs)
            }
            let daily: [CostUsageDailyReport.Entry]
            if historyDays == self.historyDays {
                daily = self.base.daily
            } else if let since = calendar.date(byAdding: .day, value: -(historyDays - 1), to: now) {
                let sinceKey = CostUsageScanner.CostUsageDayRange.dayKey(
                    from: calendar.startOfDay(for: since), calendar: calendar)
                daily = self.base.daily.filter { $0.date >= sinceKey }
            } else {
                daily = []
            }
            var snapshot = OpenCodeGoUsageSnapshot(
                hasMonthlyUsage: true,
                rollingUsagePercent: OpenCodeGoLocalUsageReader.percent(
                    used: cost, limit: OpenCodeGoLocalUsageReader.limits.session),
                weeklyUsagePercent: self.base.weeklyUsagePercent,
                monthlyUsagePercent: self.base.monthlyUsagePercent,
                rollingResetInSec: max(0, Int((oldestMs + fiveHoursMs - nowMs) / 1000)),
                weeklyResetInSec: max(0, Int((self.weekEndMs - nowMs) / 1000)),
                monthlyResetInSec: max(0, Int((self.monthEndMs - nowMs) / 1000)),
                daily: daily,
                updatedAt: now)
            snapshot.localDailyScan = OpenCodeGoLocalUsageReader.localDailyScan(
                now: now,
                historyDays: historyDays,
                calendar: calendar)
            return snapshot
        }
    }

    private struct UsageRow {
        let createdMs: Int64
        let cost: Double
        /// The underlying model behind the `opencode-go` Zen proxy; empty when unattributed.
        let model: String
        let tokens: TokenCounts?
    }

    private struct TokenCounts: Decodable {
        struct Cache: Decodable {
            let read: Int?
            let write: Int?
        }

        let total: Int?
        let input: Int?
        let output: Int?
        let reasoning: Int?
        let cache: Cache?

        private var components: [Int?] {
            [self.input, self.output, self.reasoning, self.cache?.read, self.cache?.write]
        }

        var resolvedTotal: Int? {
            // OpenCode separates output from reasoning and input from cache counts.
            self.total ?? (self.components.allSatisfy { $0 != nil }
                ? CheckedSum.integers(self.components.compactMap(\.self)) : nil)
        }

        var isValid: Bool {
            (self.components + [self.total]).allSatisfy { ($0 ?? 0) >= 0 } && self.resolvedTotal != nil
        }
    }

    private struct SQLiteReadFailure: Error {
        let code: Int32
        let message: String
    }

    private func missingHistory(_ reason: String) -> OpenCodeGoLocalUsageError {
        guard let data = try? Data(contentsOf: self.authURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = object["opencode-go"] as? [String: Any],
              let key = entry["key"] as? String,
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .notDetected }
        return .historyUnavailable(reason)
    }

    private static func snapshot(
        rows: [UsageRow],
        now: Date,
        historyDays: Int,
        calendar: Calendar) -> (snapshot: OpenCodeGoUsageSnapshot, monthEndMs: Int64)?
    {
        guard let anchorMs = rows.lazy.map(\.createdMs).min() else { return nil }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let sessionStart = nowMs - Int64(Self.fiveHours * 1000)
        let weekStartMs = Int64(self.startOfUTCWeek(now: now).timeIntervalSince1970 * 1000)
        let weekEndMs = weekStartMs + Int64(Self.week * 1000)
        let monthBounds = self.monthBounds(now: now, anchorMs: anchorMs)

        var sessionCost = 0.0
        var weeklyCost = 0.0
        var monthlyCost = 0.0
        var oldestSessionMs = nowMs
        for row in rows {
            if row.createdMs >= sessionStart, row.createdMs < nowMs {
                sessionCost += row.cost
                oldestSessionMs = min(oldestSessionMs, row.createdMs)
            }
            if row.createdMs >= weekStartMs, row.createdMs < weekEndMs {
                weeklyCost += row.cost
            }
            if row.createdMs >= monthBounds.startMs, row.createdMs < monthBounds.endMs {
                monthlyCost += row.cost
            }
        }
        let rollingResetInSec = max(0, Int((oldestSessionMs + Int64(Self.fiveHours * 1000) - nowMs) / 1000))

        var snapshot = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: self.percent(used: sessionCost, limit: self.limits.session),
            weeklyUsagePercent: self.percent(used: weeklyCost, limit: self.limits.weekly),
            monthlyUsagePercent: self.percent(used: monthlyCost, limit: self.limits.monthly),
            rollingResetInSec: rollingResetInSec,
            weeklyResetInSec: max(0, Int((weekEndMs - nowMs) / 1000)),
            monthlyResetInSec: max(0, Int((monthBounds.endMs - nowMs) / 1000)),
            daily: self.dailyEntries(rows: rows, now: now, historyDays: historyDays, calendar: calendar),
            updatedAt: now)
        snapshot.localDailyScan = Self.localDailyScan(now: now, historyDays: historyDays, calendar: calendar)
        return (snapshot, monthBounds.endMs)
    }

    private static func localDailyScan(
        now: Date,
        historyDays: Int,
        calendar: Calendar) -> OpenCodeGoUsageSnapshot.LocalDailyScan
    {
        let days = max(1, historyDays)
        let endDay = calendar.startOfDay(for: now)
        let startDay = calendar.date(byAdding: .day, value: -(days - 1), to: endDay)
            .map(calendar.startOfDay(for:)) ?? endDay
        return OpenCodeGoUsageSnapshot.LocalDailyScan(
            startDay: CostUsageScanner.CostUsageDayRange.dayKey(from: startDay, calendar: calendar),
            endDay: CostUsageScanner.CostUsageDayRange.dayKey(from: endDay, calendar: calendar),
            timeZoneIdentifier: calendar.timeZone.identifier,
            scannedAt: now)
    }

    /// Buckets local `opencode-go` costs in the requested calendar, defaulting to device-local days.
    private static func dailyEntries(
        rows: [UsageRow],
        now: Date,
        historyDays: Int,
        calendar: Calendar) -> [CostUsageDailyReport.Entry]
    {
        guard let since = calendar.date(byAdding: .day, value: -(max(1, historyDays) - 1), to: now) else {
            return []
        }
        let sinceStartOfDay = calendar.startOfDay(for: since)

        let entries = rows.lazy.compactMap { row -> CostUsageDailyReport.Entry? in
            let date = Date(timeIntervalSince1970: TimeInterval(row.createdMs) / 1000)
            guard date >= sinceStartOfDay, date <= now else { return nil }
            let key = CostUsageScanner.CostUsageDayRange.dayKey(from: date, calendar: calendar)
            let trimmedModel = row.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = trimmedModel.isEmpty ? "unknown" : trimmedModel
            let tokens = row.tokens
            let breakdown = CostUsageDailyReport.ModelBreakdown(
                modelName: model,
                costUSD: row.cost,
                totalTokens: tokens?.resolvedTotal,
                requestCount: 1,
                inputTokens: tokens?.input,
                outputTokens: tokens?.output,
                cacheReadTokens: tokens?.cache?.read,
                cacheCreationTokens: tokens?.cache?.write,
                reasoningTokens: tokens?.reasoning)
            #if DEBUG
            Self.dailyEntryObserverForTesting?()
            #endif
            return CostUsageDailyReport.Entry(
                date: key,
                inputTokens: tokens?.input,
                outputTokens: tokens?.output,
                cacheReadTokens: tokens?.cache?.read,
                cacheCreationTokens: tokens?.cache?.write,
                reasoningTokens: tokens?.reasoning,
                totalTokens: breakdown.totalTokens,
                requestCount: 1,
                costUSD: row.cost,
                modelsUsed: [model],
                modelBreakdowns: [breakdown])
        }
        return CostUsageDailyReport.mergedEntries(from: entries, calendar: calendar)
    }

    private static func percent(used: Double, limit: Double) -> Double {
        guard used.isFinite, limit > 0 else { return 0 }
        let value = max(0, min(100, used / limit * 100))
        return (value * 10).rounded() / 10
    }

    private static func startOfUTCWeek(now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        return calendar.date(from: components) ?? now
    }

    private static func monthBounds(now: Date, anchorMs: Int64) -> (startMs: Int64, endMs: Int64) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current

        let anchor = Date(timeIntervalSince1970: TimeInterval(anchorMs) / 1000)
        let anchorComponents = calendar.dateComponents([.day, .hour, .minute, .second, .nanosecond], from: anchor)

        var startMonthComponents = calendar.dateComponents([.year, .month], from: now)
        var start = self.anchoredMonth(calendar: calendar, month: startMonthComponents, anchor: anchorComponents)
        if start > now, let previous = calendar.date(byAdding: .month, value: -1, to: start) {
            startMonthComponents = calendar.dateComponents([.year, .month], from: previous)
            start = self.anchoredMonth(calendar: calendar, month: startMonthComponents, anchor: anchorComponents)
        }
        let end = self.anchoredMonth(
            calendar: calendar,
            month: self.monthComponents(after: startMonthComponents, calendar: calendar),
            anchor: anchorComponents)
        return (Int64(start.timeIntervalSince1970 * 1000), Int64(end.timeIntervalSince1970 * 1000))
    }

    private static func monthComponents(after month: DateComponents, calendar: Calendar) -> DateComponents {
        let monthStart = calendar.date(from: month) ?? Date()
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
        return calendar.dateComponents([.year, .month], from: nextMonth)
    }

    private static func anchoredMonth(
        calendar: Calendar,
        month: DateComponents,
        anchor: DateComponents) -> Date
    {
        var components = anchor
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = month.year
        components.month = month.month

        if let date = calendar.date(from: components),
           calendar.component(.month, from: date) == month.month
        {
            return date
        }

        components.day = calendar.range(of: .day, in: .month, for: calendar.date(from: month) ?? Date())?.count
        return calendar.date(from: components) ?? Date()
    }
}

extension OpenCodeGoLocalUsageReader {
    static func loadCLICredential(
        environment: [String: String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date()) throws -> String?
    {
        let dataHome = environment["XDG_DATA_HOME"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        } ?? homeDirectory.appendingPathComponent(".local/share", isDirectory: true)
        // Provider-specific by design: Go uses the OpenCode CLI's existing credential store.
        let directory = dataHome.appendingPathComponent("opencode", isDirectory: true)
        let filename = environment["OPENCODE_DB"] ?? "opencode.db"
        guard filename != ":memory:" else { return nil }
        let database = filename.hasPrefix("/") ? URL(fileURLWithPath: filename)
            : directory.appendingPathComponent(filename)
        return try Self(authURL: directory.appendingPathComponent("auth.json"), databaseURL: database)
            .loadCLICredential(now: now)
    }

    func loadCLICredential(now: Date = Date()) throws -> String? {
        do {
            guard try Self.fileExists(at: self.databaseURL) else { return try self.legacyCredential() }
            return try self.withDatabase { db in
                guard try Self.hasTable(named: "credential", db: db) else {
                    return try self.legacyCredential()
                }
                return try Self.activeCredential(db: db, now: now)
            }
        } catch {
            // Do not expose database contents, tokens, or decoding diagnostics in a user-facing error.
            throw OpenCodeGoUsageError.invalidCredentials
        }
    }

    private static func activeCredential(db: OpaquePointer?, now: Date) throws -> String? {
        let sql = """
        SELECT integration_id, value FROM credential
        WHERE active = 1 AND integration_id IN ('opencode-go', 'opencode')
        ORDER BY CASE integration_id WHEN 'opencode-go' THEN 0 ELSE 1 END
        LIMIT 2
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Self.sqliteFailure(db: db, resultCode: sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        let first = sqlite3_step(statement)
        if first == SQLITE_DONE { return nil }
        guard first == SQLITE_ROW, let integration = sqlite3_column_text(statement, 0),
              sqlite3_column_type(statement, 1) == SQLITE_TEXT,
              let bytes = sqlite3_column_blob(statement, 1)
        else { throw OpenCodeGoUsageError.invalidCredentials }
        let selectedIntegration = String(cString: integration)
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
        // Two active rows for the chosen integration are ambiguous; never pick an arbitrary account.
        let next = sqlite3_step(statement)
        guard next == SQLITE_DONE || (next == SQLITE_ROW &&
            sqlite3_column_text(statement, 0).map { String(cString: $0) } != selectedIntegration)
        else { throw OpenCodeGoUsageError.invalidCredentials }
        let credential = try JSONDecoder().decode(CLICredential.self, from: data)
        switch credential.type {
        case "key":
            return try Self.credentialToken(credential.key)
        case "oauth":
            guard let expires = credential.expires, expires.isFinite, expires >= 0,
                  expires.rounded(.towardZero) == expires, expires / 1000 > now.timeIntervalSince1970
            else { throw OpenCodeGoUsageError.invalidCredentials }
            return try Self.credentialToken(credential.access)
        default:
            throw OpenCodeGoUsageError.invalidCredentials
        }
    }

    private func legacyCredential() throws -> String? {
        guard try Self.fileExists(at: self.authURL) else { return nil }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: self.authURL))
        guard let entries = object as? [String: Any] else { throw OpenCodeGoUsageError.invalidCredentials }
        guard let entry = entries["opencode-go"] else { return nil }
        guard let value = entry as? [String: Any] else { throw OpenCodeGoUsageError.invalidCredentials }
        guard value["type"] as? String == "api" else { return nil }
        return try Self.credentialToken(value["key"] as? String)
    }

    private static func credentialToken(_ value: String?) throws -> String {
        guard let value, !value.isEmpty,
              value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { throw OpenCodeGoUsageError.invalidCredentials }
        return value
    }

    private static func fileExists(at url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
    }

    private struct CLICredential: Decodable {
        let type: String
        let key: String?
        let access: String?
        let expires: Double?
    }
}
