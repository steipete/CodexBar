import Foundation

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

// MARK: - Typed reads

extension CostUsageStore {
    func fetchMetadata() -> CostUsageStoreMetadata {
        self.withDatabase(default: .empty) { database in
            try Self.readSingleton(
                CostUsageStoreMetadata.self, database: database, table: "scan_metadata", home: self.home) ?? .empty
        }
    }
}

// MARK: - Read implementations

extension CostUsageStore {
    static func readSnapshot(
        _ database: OpaquePointer,
        home: String,
        loadTokenSnapshots: Bool = true,
        loadUsageRows: Bool = true,
        nativeOnly: Bool = false,
        recorder: CostUsageStoreReadWorkRecorder?) throws -> CostUsageStoreSnapshot
    {
        let files = try self.readFiles(database, home: home, recorder: recorder)
        let hasSource = files.contains(where: \.belongsToOpenCodeLocalHistory)
        let snapshot = try CostUsageStoreSnapshot(
            metadata: self.readSingleton(
                CostUsageStoreMetadata.self,
                database: database,
                table: "scan_metadata",
                home: home) ?? .empty,
            files: files,
            tokenSnapshots: loadTokenSnapshots
                ? self.readTokenSnapshots(database, path: nil, home: home, recorder: recorder) : [],
            usageRows: loadUsageRows ? self.readUsageRows(database, path: nil, home: home, recorder: recorder) : [],
            fileDayAggregates: self.readFileDayAggregates(database, path: nil, home: home, nativeOnly: nativeOnly),
            dayAggregates: nativeOnly && hasSource ? []
                : self.readDayAggregates(database, home: home, sinceDay: nil, untilDay: nil),
            forkLineage: self.readForkLineage(database, path: nil, home: home),
            bufferedLines: self.readBufferedLines(database, path: nil, home: home, kind: nil, recorder: recorder),
            discoveryState: self.readSingleton(
                CostUsageStoreDiscoveryState.self,
                database: database,
                table: "discovery_state",
                home: home),
            lookbackState: self.readSingleton(
                CostUsageStoreLookbackState.self,
                database: database,
                table: "lookback_state",
                home: home),
            accumulators: self.readAccumulators(database, path: nil, home: home, recorder: recorder),
            requestLedgers: loadTokenSnapshots
                ? self.readRequestLedgers(database, path: nil, home: home, recorder: recorder) : [:])
        if loadTokenSnapshots {
            recorder?.recordFullSnapshot()
        } else {
            recorder?.recordScannerSnapshot()
        }
        return snapshot
    }

    static let fileSelectSQL = """
    SELECT path, inode, mtime_ms, size, parsed_bytes, anchor_indexed_bytes,
           anchor_window_start, anchor_sha256, scan_state, scan_target_size,
           scan_complete, session_id, coverage_since_day, coverage_until_day, updated_at_ms
    FROM files f
    """

    static func readFiles(
        _ database: OpaquePointer,
        home: String? = nil,
        recorder: CostUsageStoreReadWorkRecorder? = nil) throws -> [CostUsageStoreFile]
    {
        let statement = try self.prepare(
            database,
            self.fileSelectSQL + self.fileScopeSQL(path: nil, home: home) + " ORDER BY path")
        self.bindFileScope(path: nil, home: home, to: statement)
        defer { sqlite3_finalize(statement) }
        var values: [CostUsageStoreFile] = []
        let decoder = JSONDecoder()
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            recorder?.recordFile()
            try values.append(self.decodeFile(statement, decoder: decoder))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static func readFile(_ database: OpaquePointer, path: String) throws -> CostUsageStoreFile? {
        let statement = try self.prepare(database, self.fileSelectSQL + " WHERE path = ?")
        defer { sqlite3_finalize(statement) }
        self.bind(path, to: statement, at: 1)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw StoreError.sqlite(result) }
        return try self.decodeFile(statement)
    }

    static func decodeFile(
        _ statement: OpaquePointer,
        decoder: JSONDecoder = JSONDecoder()) throws -> CostUsageStoreFile
    {
        guard let path = self.columnText(statement, at: 0),
              let stateData = self.columnData(statement, at: 8)
        else { throw StoreError.invalidData }
        var state = try decoder.decode(CostUsageStoreScanState.self, from: stateData)
        state.targetSize = self.columnInt64(statement, at: 9)
        state.isComplete = sqlite3_column_int(statement, 10) == 1
        let anchor: CostUsageStoreValidationAnchor? = if let sha = self.columnText(statement, at: 7),
                                                         let indexedBytes = self.columnInt64(statement, at: 5),
                                                         let windowStart = self.columnInt64(statement, at: 6)
        {
            .init(indexedBytes: indexedBytes, windowStart: windowStart, sha256: sha)
        } else {
            nil
        }
        return CostUsageStoreFile(
            path: path,
            inode: self.columnInt64(statement, at: 1),
            mtimeUnixMs: sqlite3_column_int64(statement, 2),
            size: sqlite3_column_int64(statement, 3),
            parsedBytes: self.columnInt64(statement, at: 4),
            anchor: anchor,
            scanState: state,
            sessionID: self.columnText(statement, at: 11),
            coverageSinceDay: self.columnText(statement, at: 12),
            coverageUntilDay: self.columnText(statement, at: 13),
            updatedAtUnixMs: sqlite3_column_int64(statement, 14))
    }

    static func tokenSnapshotQuerySQL(path: String?, home: String?) -> String {
        var sql = """
        SELECT f.path, t.event_index, t.timestamp, t.timestamp_ms, t.day,
               t.last_input, t.last_cached, t.last_output, t.last_reasoning,
               t.total_input, t.total_cached, t.total_output, t.total_reasoning, t.end_offset
        FROM files f CROSS JOIN token_snapshots t ON f.id = t.file_id
        """
        sql += self.fileScopeSQL(path: path, home: home)
        sql += " ORDER BY f.path, t.event_index"
        return sql
    }

    static func readTokenSnapshots(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil,
        recorder: CostUsageStoreReadWorkRecorder? = nil) throws -> [CostUsageStoreTokenSnapshot]
    {
        let statement = try self.prepare(database, self.tokenSnapshotQuerySQL(path: path, home: home))
        defer { sqlite3_finalize(statement) }
        self.bindFileScope(path: path, home: home, to: statement)
        var values: [CostUsageStoreTokenSnapshot] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0),
                  let eventIndex = Int(exactly: sqlite3_column_int64(statement, 1)),
                  let timestamp = self.columnText(statement, at: 2)
            else { throw StoreError.invalidData }
            recorder?.recordTokenSnapshot()
            values.append(CostUsageStoreTokenSnapshot(
                path: path,
                eventIndex: eventIndex,
                timestamp: timestamp,
                timestampUnixMs: self.columnInt64(statement, at: 3),
                day: self.columnText(statement, at: 4),
                last: self.decodeTotals(statement, startingAt: 5),
                total: self.decodeTotals(statement, startingAt: 9),
                endOffset: self.columnInt64(statement, at: 13)))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static func readRequestLedgers(
        _ database: OpaquePointer,
        path: String?,
        home: String,
        recorder: CostUsageStoreReadWorkRecorder?) throws -> [String: Data]
    {
        let statement = try self.prepare(
            database,
            "SELECT f.path, l.payload FROM request_ledgers l JOIN files f ON f.id = l.file_id"
                + self.fileScopeSQL(path: path, home: home))
        defer { sqlite3_finalize(statement) }
        self.bindFileScope(path: path, home: home, to: statement)
        var payloads: [String: Data] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0), let payload = self.columnData(statement, at: 1)
            else { throw StoreError.invalidData }
            recorder?.recordRequestLedger()
            payloads[path] = payload
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return payloads
    }

    /// The writer replaces a whole session when changing formats. Probe its first header and count
    /// the index entries, including malformed rows, without materializing the payloads.
    static func codexRowInventory(_ database: OpaquePointer, home: String) throws -> DecodedCodexUsageRows {
        let statement = try self.prepare(database, """
        SELECT f.path, (SELECT COUNT(*) FROM usage_rows WHERE file_id = f.id),
               (SELECT substr(payload, 1, 11) FROM usage_rows WHERE file_id = f.id ORDER BY row_index LIMIT 1)
        FROM files f WHERE f.home = ?
          AND COALESCE(json_extract(CAST(f.scan_state AS TEXT), '$.source'), 'nativeCodexSessionLogs')
              = 'nativeCodexSessionLogs'
        """)
        defer { sqlite3_finalize(statement) }
        self.bind(home, to: statement, at: 1)
        var inventory = DecodedCodexUsageRows()
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0) else { throw StoreError.invalidData }
            let count = Int(sqlite3_column_int64(statement, 1))
            if count > 0 {
                inventory.rowCounts[path] = count
                let header = self.columnData(statement, at: 2)
                if header?.withUnsafeBytes(CostUsageScanner.CodexUsageRow.isPacked) != true {
                    inventory.outdatedPaths.insert(path)
                } else if header?.withUnsafeBytes(CostUsageScanner.CodexUsageRow.hasPackedEventIndex) != true {
                    // Older aggregate fallbacks replaced the whole prefix with unindexed rows.
                    inventory.unindexedPaths.insert(path)
                }
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return inventory
    }

    static func readUsageRows(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil,
        recorder: CostUsageStoreReadWorkRecorder? = nil) throws -> [CostUsageStoreUsageRow]
    {
        var values: [CostUsageStoreUsageRow] = []
        try self.forEachUsageRow(database, path: path, home: home, recorder: recorder) { path, rowIndex, payload in
            values.append(CostUsageStoreUsageRow(path: path, rowIndex: rowIndex, payload: Data(payload)))
        }
        recorder?.recordMaterializedUsageRows(count: values.count)
        return values
    }

    static func usageRowQuerySQL(path: String?, home: String?, nativeOnly: Bool) -> String {
        var sql = """
        SELECT f.path, r.row_index, r.payload, f.id
        FROM files f CROSS JOIN usage_rows r ON f.id = r.file_id
        """
        sql += self.fileScopeSQL(path: path, home: home)
        if nativeOnly {
            sql += (path == nil && home == nil ? " WHERE " : " AND ")
                + Self.nativeFileSQL
        }
        sql += " ORDER BY f.path, r.row_index"
        return sql
    }

    static func forEachUsageRow(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil,
        recorder: CostUsageStoreReadWorkRecorder? = nil,
        nativeOnly: Bool = false,
        visit: (_ path: String, _ rowIndex: Int, _ payload: UnsafeRawBufferPointer) -> Void) throws
    {
        let statement = try self.prepare(
            database,
            self.usageRowQuerySQL(path: path, home: home, nativeOnly: nativeOnly))
        defer { sqlite3_finalize(statement) }
        self.bindFileScope(path: path, home: home, to: statement)
        var file: (id: Int64, path: String)?
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let id = sqlite3_column_int64(statement, 3)
            if file?.id != id { file = self.columnText(statement, at: 0).map { (id, $0) } }
            guard let file, let rowIndex = Int(exactly: sqlite3_column_int64(statement, 1)),
                  sqlite3_column_type(statement, 2) != SQLITE_NULL
            else { throw StoreError.invalidData }
            // The pointer is only valid until the next step. An empty payload has none.
            let payload = UnsafeRawBufferPointer(
                start: sqlite3_column_blob(statement, 2),
                count: Int(sqlite3_column_bytes(statement, 2)))
            recorder?.recordUsageRow(payloadBytes: payload.count)
            visit(file.path, rowIndex, payload)
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
    }

    static let summedDayColumns = """
    day, model, SUM(input_tokens), SUM(cached_tokens), SUM(output_tokens),
    SUM(reasoning_tokens), SUM(request_count), SUM(authoritative_cost_nanos),
    SUM(standard_input_tokens), SUM(standard_cached_tokens), SUM(standard_output_tokens),
    SUM(priority_input_tokens), SUM(priority_cached_tokens), SUM(priority_output_tokens),
    SUM(standard_tokens), SUM(priority_tokens),
    SUM(ultrafast_input_tokens), SUM(ultrafast_cached_tokens), SUM(ultrafast_output_tokens),
    SUM(ultrafast_tokens)
    """

    private static let nativeFileSQL = """
    COALESCE(json_extract(CAST(f.scan_state AS TEXT), '$.source'), 'nativeCodexSessionLogs') = 'nativeCodexSessionLogs'
    """

    private static func containsExternalFiles(_ database: OpaquePointer, home: String) throws -> Bool {
        let query = try self.prepare(database, """
        SELECT 1 FROM files f WHERE f.home = ? AND NOT (\(Self.nativeFileSQL)) LIMIT 1
        """)
        defer { sqlite3_finalize(query) }
        Self.bind(home, to: query, at: 1)
        let result = sqlite3_step(query)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return result == SQLITE_ROW
    }

    static func readDayAggregates(
        _ database: OpaquePointer,
        home: String,
        sinceDay: String?,
        untilDay: String?,
        nativeOnly: Bool = false) throws -> [CostUsageStoreDayAggregate]
    {
        // A shared home stores both adapters in day_aggregates. Rebuild just the
        // requested native subtotals in memory, leaving the shared rows untouched.
        let mixed = try nativeOnly && Self.containsExternalFiles(database, home: home)
        var sql = mixed ? """
        SELECT \(Self.summedDayColumns)
        FROM file_day_aggregates a JOIN files f ON f.id = a.file_id
        WHERE f.home = ? AND \(Self.nativeFileSQL)
        """ : """
        SELECT day, model, input_tokens, cached_tokens, output_tokens, reasoning_tokens,
               request_count, authoritative_cost_nanos,
               standard_input_tokens, standard_cached_tokens, standard_output_tokens,
               priority_input_tokens, priority_cached_tokens, priority_output_tokens,
               standard_tokens, priority_tokens,
               ultrafast_input_tokens, ultrafast_cached_tokens, ultrafast_output_tokens, ultrafast_tokens
        FROM day_aggregates WHERE home = ?
        """
        if sinceDay != nil, untilDay != nil {
            sql += " AND day >= ? AND day <= ?"
        }
        if mixed { sql += " GROUP BY day, model" }
        sql += " ORDER BY day, model"
        let statement = try self.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        self.bind(home, to: statement, at: 1)
        if let sinceDay, let untilDay {
            self.bind(sinceDay, to: statement, at: 2)
            self.bind(untilDay, to: statement, at: 3)
        }
        var values: [CostUsageStoreDayAggregate] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let day = self.columnText(statement, at: 0),
                  let model = self.columnText(statement, at: 1)
            else { throw StoreError.invalidData }
            values.append(CostUsageStoreDayAggregate(
                day: day,
                model: model,
                inputTokens: sqlite3_column_int64(statement, 2),
                cachedTokens: sqlite3_column_int64(statement, 3),
                outputTokens: sqlite3_column_int64(statement, 4),
                reasoningTokens: sqlite3_column_int64(statement, 5),
                requestCount: sqlite3_column_int64(statement, 6),
                authoritativeCostNanos: sqlite3_column_int64(statement, 7),
                standardInputTokens: sqlite3_column_int64(statement, 8),
                standardCachedTokens: sqlite3_column_int64(statement, 9),
                standardOutputTokens: sqlite3_column_int64(statement, 10),
                priorityInputTokens: sqlite3_column_int64(statement, 11),
                priorityCachedTokens: sqlite3_column_int64(statement, 12),
                priorityOutputTokens: sqlite3_column_int64(statement, 13),
                standardTokens: sqlite3_column_int64(statement, 14),
                priorityTokens: sqlite3_column_int64(statement, 15),
                ultrafastInputTokens: sqlite3_column_int64(statement, 16),
                ultrafastCachedTokens: sqlite3_column_int64(statement, 17),
                ultrafastOutputTokens: sqlite3_column_int64(statement, 18),
                ultrafastTokens: sqlite3_column_int64(statement, 19)))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    /// Restrict the ownership evidence to the same home and days as the retained report.
    static func retainedFileTotals(
        _ database: OpaquePointer, home: String, days: Set<String>) throws -> [String: CostUsageFileUsage]
    {
        let query = try Self.prepare(database, """
        SELECT f.path, a.model, a.input_tokens, a.cached_tokens, a.output_tokens, a.standard_tokens, a.priority_tokens
        FROM file_day_aggregates a JOIN files f ON f.id = a.file_id
        WHERE a.day = ? AND f.home = ? AND \(Self.nativeFileSQL)
        """)
        defer { sqlite3_finalize(query) }
        var files: [String: CostUsageFileUsage] = [:]
        for day in days {
            sqlite3_reset(query)
            Self.bind(day, to: query, at: 1)
            Self.bind(home, to: query, at: 2)
            var result = sqlite3_step(query)
            while result == SQLITE_ROW {
                guard let path = Self.columnText(query, at: 0), let model = Self.columnText(query, at: 1)
                else { throw StoreError.invalidData }
                let packed = (2...4).map { Int(sqlite3_column_int64(query, Int32($0))) }
                if files[path] == nil {
                    files[path] = CostUsageFileUsage(
                        mtimeUnixMs: 0, size: 0, days: [:], codexStandardTokens: [:], codexPriorityTokens: [:])
                }
                files[path]?.days[day, default: [:]][model] = packed
                let standard = Int(sqlite3_column_int64(query, 5))
                let priority = Int(sqlite3_column_int64(query, 6))
                if standard > 0 { files[path]?.codexStandardTokens?[day, default: [:]][model] = standard }
                if priority > 0 { files[path]?.codexPriorityTokens?[day, default: [:]][model] = priority }
                result = sqlite3_step(query)
            }
            guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        }
        return files
    }

    /// Windowed file day aggregates for one registered source file. The adapter's
    /// read-side summary (#4752 point 2) must stay bounded by the reporting window —
    /// never a whole-history row array.
    static func readFileDayAggregates(
        _ database: OpaquePointer,
        path: String,
        sinceDay: String?,
        untilDay: String) throws -> [CostUsageStoreFileDayAggregate]
    {
        var sql = self.fileDayAggregatesSQL + " WHERE f.path = ? AND a.day <= ?"
        var boundValues: [String] = [path, untilDay]
        if let sinceDay {
            sql += " AND a.day >= ?"
            boundValues.append(sinceDay)
        }
        sql += " ORDER BY a.day, a.model"
        let statement = try Self.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        for (index, value) in boundValues.enumerated() {
            Self.bind(value, to: statement, at: Int32(index + 1))
        }
        return try self.fileDayAggregates(from: statement)
    }

    /// Point-lookup of usage-row payloads for a replacement swap: the adapter re-evaluates
    /// an updated source row and must negate the previously emitted contribution of the
    /// row it is about to replace (#4752 point 4, mutation reconciliation).
    static func readUsagePayloads(
        _ database: OpaquePointer,
        path: String,
        rowIndices: [Int64]) throws -> [Int64: Data]
    {
        guard !rowIndices.isEmpty else { return [:] }
        let placeholders = rowIndices.map { _ in "?" }.joined(separator: ",")
        let statement = try Self.prepare(database, """
        SELECT r.row_index, substr(r.payload, 1, 8193)
        FROM usage_rows r
        WHERE r.file_id = (SELECT id FROM files WHERE path = ?) AND r.row_index IN (\(placeholders))
        """)
        defer { sqlite3_finalize(statement) }
        Self.bind(path, to: statement, at: 1)
        for (index, value) in rowIndices.enumerated() {
            sqlite3_bind_int64(statement, Int32(index + 2), Int64(value))
        }
        var values: [Int64: Data] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let rowIndex = sqlite3_column_int64(statement, 0)
            if let payload = self.columnData(statement, at: 1) {
                values[rowIndex] = payload
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static func readUsageRowsPage(
        _ database: OpaquePointer, path: String, after: Int64, limit: Int) throws -> [CostUsageStoreUsageRow]
    {
        let statement = try Self.prepare(database, """
        SELECT row_index, substr(payload, 1, 8193) FROM usage_rows
        WHERE file_id = (SELECT id FROM files WHERE path = ?) AND row_index > ?
        ORDER BY row_index LIMIT ?
        """)
        defer { sqlite3_finalize(statement) }
        Self.bind(path, to: statement, at: 1)
        sqlite3_bind_int64(statement, 2, after)
        sqlite3_bind_int64(statement, 3, Int64(limit))
        var rows: [CostUsageStoreUsageRow] = []
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            if let payload = Self.columnData(statement, at: 1) {
                rows.append(.init(path: path, rowIndex: Int(sqlite3_column_int64(statement, 0)), payload: payload))
            }
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else { throw StoreError.sqlite(code) }
        return rows
    }

    private static let fileDayAggregatesSQL = """
    SELECT f.path, a.day, a.model, a.input_tokens, a.cached_tokens, a.output_tokens,
           a.reasoning_tokens, a.request_count, a.authoritative_cost_nanos,
           a.standard_input_tokens, a.standard_cached_tokens, a.standard_output_tokens,
           a.priority_input_tokens, a.priority_cached_tokens, a.priority_output_tokens,
           a.standard_tokens, a.priority_tokens,
           a.ultrafast_input_tokens, a.ultrafast_cached_tokens, a.ultrafast_output_tokens, a.ultrafast_tokens
    FROM files f CROSS JOIN file_day_aggregates a ON f.id = a.file_id
    """

    private static func fileDayAggregates(from statement: OpaquePointer) throws -> [CostUsageStoreFileDayAggregate] {
        var values: [CostUsageStoreFileDayAggregate] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0),
                  let day = self.columnText(statement, at: 1),
                  let model = self.columnText(statement, at: 2)
            else { throw StoreError.invalidData }
            values.append(CostUsageStoreFileDayAggregate(
                path: path,
                aggregate: CostUsageStoreDayAggregate(
                    day: day,
                    model: model,
                    inputTokens: sqlite3_column_int64(statement, 3),
                    cachedTokens: sqlite3_column_int64(statement, 4),
                    outputTokens: sqlite3_column_int64(statement, 5),
                    reasoningTokens: sqlite3_column_int64(statement, 6),
                    requestCount: sqlite3_column_int64(statement, 7),
                    authoritativeCostNanos: sqlite3_column_int64(statement, 8),
                    standardInputTokens: sqlite3_column_int64(statement, 9),
                    standardCachedTokens: sqlite3_column_int64(statement, 10),
                    standardOutputTokens: sqlite3_column_int64(statement, 11),
                    priorityInputTokens: sqlite3_column_int64(statement, 12),
                    priorityCachedTokens: sqlite3_column_int64(statement, 13),
                    priorityOutputTokens: sqlite3_column_int64(statement, 14),
                    standardTokens: sqlite3_column_int64(statement, 15),
                    priorityTokens: sqlite3_column_int64(statement, 16),
                    ultrafastInputTokens: sqlite3_column_int64(statement, 17),
                    ultrafastCachedTokens: sqlite3_column_int64(statement, 18),
                    ultrafastOutputTokens: sqlite3_column_int64(statement, 19),
                    ultrafastTokens: sqlite3_column_int64(statement, 20))))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static func fileDayAggregateQuerySQL(path: String?, home: String?, nativeOnly: Bool) -> String {
        var sql = self.fileDayAggregatesSQL
        sql += self.fileScopeSQL(path: path, home: home)
        if nativeOnly {
            sql += (path == nil && home == nil ? " WHERE " : " AND ")
                + Self.nativeFileSQL
        }
        sql += " ORDER BY f.path, a.day, a.model"
        return sql
    }

    static func readFileDayAggregates(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil,
        nativeOnly: Bool = false) throws -> [CostUsageStoreFileDayAggregate]
    {
        let statement = try self.prepare(
            database,
            self.fileDayAggregateQuerySQL(path: path, home: home, nativeOnly: nativeOnly))
        defer { sqlite3_finalize(statement) }
        self.bindFileScope(path: path, home: home, to: statement)
        return try self.fileDayAggregates(from: statement)
    }
}

extension CostUsageStore {
    static func readForkLineage(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil) throws -> [CostUsageStoreForkLineage]
    {
        var sql = """
        SELECT f.path, l.session_id, l.forked_from_id, l.fork_timestamp,
               l.dependency_key, l.subagent_state, l.accounting_state
        FROM fork_lineage l JOIN files f ON f.id = l.file_id
        """
        sql += self.fileScopeSQL(path: path, home: home)
        sql += " ORDER BY f.path"
        let statement = try self.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        self.bindFileScope(path: path, home: home, to: statement)
        var values: [CostUsageStoreForkLineage] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0) else { throw StoreError.invalidData }
            values.append(CostUsageStoreForkLineage(
                path: path,
                sessionID: self.columnText(statement, at: 1),
                forkedFromID: self.columnText(statement, at: 2),
                forkTimestamp: self.columnText(statement, at: 3),
                dependencyKey: self.columnText(statement, at: 4),
                subagentState: self.columnData(statement, at: 5),
                accountingState: self.columnData(statement, at: 6)))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static let retryBufferPresenceQuerySQL = """
    SELECT f.path, 'subagent' AS kind
    FROM files f
    WHERE f.home = ? AND EXISTS (
        SELECT 1 FROM buffered_lines b
        WHERE b.file_id = f.id AND b.kind = 'subagent'
    )
    UNION ALL
    SELECT f.path, 'unresolvedFork' AS kind
    FROM files f
    WHERE f.home = ? AND EXISTS (
        SELECT 1 FROM buffered_lines b
        WHERE b.file_id = f.id AND b.kind = 'unresolvedFork'
    )
    """

    static func readRetryBufferPresence(
        _ database: OpaquePointer,
        home: String,
        recorder: CostUsageStoreReadWorkRecorder?) throws -> [String: CostUsageCodexRetryBufferPresence]
    {
        // A retained retry row keeps read-only coverage incomplete even if its body is malformed.
        // Body decoding and recovery belong to the full scanner path, not this presence query.
        // Correlated EXISTS avoids the GROUP BY temp B-tree and stops on the first matching row per kind.
        let statement = try self.prepare(database, self.retryBufferPresenceQuerySQL)
        defer { sqlite3_finalize(statement) }
        self.bind(home, to: statement, at: 1)
        self.bind(home, to: statement, at: 2)
        var values: [String: CostUsageCodexRetryBufferPresence] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0),
                  let kind = self.columnText(statement, at: 1) else { throw StoreError.invalidData }
            recorder?.recordRetryPresence()
            if kind == CostUsageStoreBufferedLineKind.subagent.rawValue {
                values[path, default: .init()].subagent = true
            } else {
                values[path, default: .init()].unresolvedFork = true
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static func bufferedLineQuerySQL(
        path: String?,
        home: String?,
        kind: CostUsageStoreBufferedLineKind?) -> String
    {
        var sql = """
        SELECT f.path, b.kind, b.line_index, b.ordinal, b.end_offset, b.payload
        FROM files f CROSS JOIN buffered_lines b ON f.id = b.file_id
        """
        sql += self.fileScopeSQL(path: path, home: home)
        if kind != nil {
            sql += (path == nil && home == nil ? " WHERE " : " AND ") + "b.kind = ?"
        }
        sql += " ORDER BY f.path, b.kind, b.line_index"
        return sql
    }

    static func readBufferedLines(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil,
        kind: CostUsageStoreBufferedLineKind?,
        recorder: CostUsageStoreReadWorkRecorder? = nil) throws -> [CostUsageStoreBufferedLine]
    {
        let statement = try self.prepare(database, self.bufferedLineQuerySQL(path: path, home: home, kind: kind))
        defer { sqlite3_finalize(statement) }
        let index = self.bindFileScope(path: path, home: home, to: statement)
        if let kind { self.bind(kind.rawValue, to: statement, at: index) }
        var values: [CostUsageStoreBufferedLine] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0),
                  let rawKind = self.columnText(statement, at: 1),
                  let kind = CostUsageStoreBufferedLineKind(rawValue: rawKind),
                  let lineIndex = Int(exactly: sqlite3_column_int64(statement, 2)),
                  let payload = self.columnData(statement, at: 5)
            else { throw StoreError.invalidData }
            recorder?.recordBufferedLine(payloadBytes: payload.count)
            values.append(CostUsageStoreBufferedLine(
                path: path,
                kind: kind,
                lineIndex: lineIndex,
                ordinal: self.columnInt64(statement, at: 3).flatMap(Int.init(exactly:)),
                endOffset: self.columnInt64(statement, at: 4),
                payload: payload))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }

    static func readAccumulators(
        _ database: OpaquePointer,
        path: String?,
        home: String? = nil,
        recorder: CostUsageStoreReadWorkRecorder? = nil) throws -> [CostUsageStoreAccumulator]
    {
        var sql = """
        SELECT f.path, a.event_count, a.next_usage_row_index,
               a.counted_input, a.counted_cached, a.counted_output, a.counted_reasoning,
               a.baseline_input, a.baseline_cached, a.baseline_output, a.baseline_reasoning,
               a.watermark_input, a.watermark_cached, a.watermark_output, a.watermark_reasoning,
               a.saw_divergent, a.saw_interleaved, a.seen_raw_totals, a.updated_at_ms
        FROM accumulators a JOIN files f ON f.id = a.file_id
        """
        sql += self.fileScopeSQL(path: path, home: home)
        sql += " ORDER BY f.path"
        let statement = try self.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        self.bindFileScope(path: path, home: home, to: statement)
        var values: [CostUsageStoreAccumulator] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let path = self.columnText(statement, at: 0),
                  let eventCount = Int(exactly: sqlite3_column_int64(statement, 1)),
                  let seenData = self.columnData(statement, at: 17)
            else { throw StoreError.invalidData }
            recorder?.recordAccumulator()
            let seen = try JSONDecoder().decode([CostUsageStoreTotals].self, from: seenData)
            values.append(CostUsageStoreAccumulator(
                path: path,
                eventCount: eventCount,
                nextUsageRowIndex: self.columnInt64(statement, at: 2).flatMap(Int.init(exactly:)),
                countedTotals: self.decodeTotals(statement, startingAt: 3),
                rawTotalsBaseline: self.decodeTotals(statement, startingAt: 7),
                rawTotalsWatermark: self.decodeTotals(statement, startingAt: 11),
                sawDivergentTotals: sqlite3_column_int(statement, 15) == 1,
                sawInterleavedTotals: sqlite3_column_int(statement, 16) == 1,
                seenRawTotals: seen,
                updatedAtUnixMs: sqlite3_column_int64(statement, 18)))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw StoreError.sqlite(result) }
        return values
    }
}

// MARK: - Read helpers

extension CostUsageStore {
    static func fileScopeSQL(path: String?, home: String?) -> String {
        var clauses: [String] = []
        if path != nil { clauses.append("f.path = ?") }
        if home != nil { clauses.append("f.home = ?") }
        return clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
    }

    @discardableResult
    static func bindFileScope(path: String?, home: String?, to statement: OpaquePointer) -> Int32 {
        var index: Int32 = 1
        for value in [path, home].compactMap(\.self) {
            self.bind(value, to: statement, at: index)
            index += 1
        }
        return index
    }

    static func readSingleton<Value: Decodable>(
        _ type: Value.Type,
        database: OpaquePointer,
        table: String,
        home: String?) throws -> Value?
    {
        let sql = "SELECT payload FROM \(table) WHERE id = 1" + (home == nil ? "" : " AND home = ?")
        let statement = try self.prepare(database, sql)
        if let home { self.bind(home, to: statement, at: 1) }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE {
            return nil
        }
        guard result == SQLITE_ROW, let payload = self.columnData(statement, at: 0) else {
            throw StoreError.sqlite(result)
        }
        return try JSONDecoder().decode(type, from: payload)
    }

    static func decodeTotals(_ statement: OpaquePointer, startingAt index: Int32) -> CostUsageStoreTotals? {
        guard let input = self.columnInt64(statement, at: index),
              let cached = self.columnInt64(statement, at: index + 1),
              let output = self.columnInt64(statement, at: index + 2)
        else { return nil }
        return CostUsageStoreTotals(
            input: input,
            cached: cached,
            output: output,
            reasoning: self.columnInt64(statement, at: index + 3))
    }

    static func inReadTransaction<T>(_ database: OpaquePointer, _ operation: () throws -> T) throws -> T {
        try self.execute(database, "BEGIN")
        do {
            let value = try operation()
            try self.execute(database, "COMMIT")
            return value
        } catch {
            try? self.execute(database, "ROLLBACK")
            throw error
        }
    }
}
