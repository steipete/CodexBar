import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

#if canImport(SQLite3) || canImport(CSQLite3)
extension AntigravityLocalReader {
    /// Outcome of a recognized history table's schema inspection.
    enum SQLiteTableSupport {
        /// An ordinary table with the stored columns the payload scan needs.
        case supported
        /// The schema walk completed and described tables, none matching the requested table.
        case foreign
        /// Everything else: a failed inspection, an unreadable schema, or a requested table
        /// whose layout the payload scan does not support.
        case unsupported
    }

    private final class SchemaTracker {
        let budget: Budget
        let chargeBudget: Bool
        var entries = 0
        var columns = 0
        var bytes = 0

        init(budget: Budget, chargeBudget: Bool) {
            self.budget = budget
            self.chargeBudget = chargeBudget
        }

        func recordEntry() throws {
            self.entries += 1
            if self.chargeBudget {
                self.budget.statistics.schemaEntries += 1
            }
            guard self.entries <= self.budget.limits.schemaEntries else { throw ScanFailure.schemaExhausted }
        }

        func recordColumn() throws {
            self.columns += 1
            if self.chargeBudget {
                self.budget.statistics.schemaColumns += 1
            }
            guard self.columns <= min(self.budget.limits.schemaColumns, 64) else { throw ScanFailure.schemaExhausted }
        }

        func chargeBytes(_ count: Int) throws {
            if self.chargeBudget {
                try self.budget.chargeSchemaBytes(count)
            } else {
                try self.budget.check()
                let (attempted, overflow) = self.bytes.addingReportingOverflow(count)
                self.bytes = overflow ? Int.max : attempted
                guard !overflow, attempted <= self.budget.limits.schemaBytes else { throw ScanFailure.schemaExhausted }
            }
        }
    }

    static func inspectSQLiteTableSupport(
        _ database: OpaquePointer,
        table: String = "gen_metadata",
        idColumn: String = "idx",
        payloadColumn: String = "data",
        budget: Budget,
        chargeBudget: Bool = true) throws -> SQLiteTableSupport
    {
        let tracker = SchemaTracker(budget: budget, chargeBudget: chargeBudget)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // sqlite_master works on older SQLite versions too. Virtual tables and views have no root b-tree page.
        let query = "SELECT name, type, rootpage FROM main.sqlite_master LIMIT ?"
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              let statement else { return .unsupported }
        let cap = min(budget.limits.schemaEntries, 128)
        sqlite3_bind_int64(statement, 1, Int64(cap + 1))
        var entries = 0
        while true {
            try budget.check()
            let step = sqlite3_step(statement)
            // A completed walk over a described schema is evidence, not a failure. An empty database
            // describes nothing and stays unsupported, exactly as a failed inspection does. A walk that
            // the LIMIT truncated never proved the requested table absent, so it stays unsupported too.
            if step == SQLITE_DONE { return entries > 0 && entries <= cap ? .foreign : .unsupported }
            guard step == SQLITE_ROW else { return .unsupported }
            entries += 1
            try tracker.recordEntry()
            guard let name = try self.schemaText(statement, column: 0, tracker: tracker),
                  let type = try self.schemaText(statement, column: 1, tracker: tracker)
            else { return .unsupported }
            guard name.lowercased() == table.lowercased() else { continue }
            guard type == "table", sqlite3_column_type(statement, 2) == SQLITE_INTEGER,
                  sqlite3_column_int64(statement, 2) > 0 else { return .unsupported }
            return try self.hasStoredSQLiteColumns(
                database,
                table: table,
                idColumn: idColumn,
                payloadColumn: payloadColumn,
                tracker: tracker) ? .supported : .unsupported
        }
    }

    private static func hasStoredSQLiteColumns(
        _ database: OpaquePointer,
        table: String,
        idColumn: String,
        payloadColumn: String,
        tracker: SchemaTracker) throws -> Bool
    {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // table_info omits generated columns. An unknown table_xinfo pragma returns no columns: fail closed.
        guard sqlite3_prepare_v2(database, "PRAGMA main.table_xinfo('\(table)')", -1, &statement, nil) == SQLITE_OK,
              let statement, sqlite3_column_count(statement) >= 7 else { return false }
        var columns = Set<String>()
        while true {
            try tracker.budget.check()
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE {
                return columns.isSuperset(of: [idColumn.lowercased(), payloadColumn.lowercased()])
            }
            guard step == SQLITE_ROW else { return false }
            try tracker.recordColumn()
            guard sqlite3_column_type(statement, 6) == SQLITE_INTEGER,
                  sqlite3_column_int(statement, 6) == 0 else { return false }
            guard let name = try self.schemaText(statement, column: 1, tracker: tracker) else { return false }
            _ = try self.schemaText(statement, column: 2, tracker: tracker)
            _ = try self.schemaText(statement, column: 4, tracker: tracker)
            columns.insert(name.lowercased())
        }
    }

    private static func schemaText(
        _ statement: OpaquePointer,
        column: Int32,
        tracker: SchemaTracker) throws -> String?
    {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        try tracker.chargeBytes(count)
        return String(bytes: UnsafeBufferPointer(start: pointer, count: count), encoding: .utf8)
    }

    struct SQLitePayload {
        let byteCount: Int
        private let pointer: UnsafeRawPointer?

        init(statement: OpaquePointer) {
            let isBlob = sqlite3_column_type(statement, 2) == SQLITE_BLOB
            self.pointer = isBlob ? sqlite3_column_blob(statement, 2) : nil
            self.byteCount = isBlob ? Int(sqlite3_column_bytes(statement, 2)) : 0
        }

        func copy(declaredCount: Int, limit: Int) -> [UInt8]? {
            guard self.byteCount > 0, self.byteCount == declaredCount, self.byteCount <= limit,
                  let pointer = self.pointer else { return nil }
            // Both pointer and count belong to column 2. Never use a separate SQL expression as a buffer length.
            return Array(UnsafeBufferPointer(start: pointer.assumingMemoryBound(to: UInt8.self), count: self.byteCount))
        }
    }
}
#endif
