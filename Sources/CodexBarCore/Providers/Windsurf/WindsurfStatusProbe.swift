import Foundation

// MARK: - Cached Plan Info (Codable)

public struct WindsurfCachedPlanInfo: Codable, Sendable {
    public let planName: String?
    public let startTimestamp: Int64?
    public let endTimestamp: Int64?
    public let usage: Usage?
    public let quotaUsage: QuotaUsage?

    public struct Usage: Codable, Sendable {
        public let messages: Int?
        public let usedMessages: Int?
        public let remainingMessages: Int?
        public let flowActions: Int?
        public let usedFlowActions: Int?
        public let remainingFlowActions: Int?
        public let flexCredits: Int?
        public let usedFlexCredits: Int?
        public let remainingFlexCredits: Int?
    }

    public struct QuotaUsage: Codable, Sendable {
        public let dailyRemainingPercent: Double?
        public let weeklyRemainingPercent: Double?
        public let dailyResetAtUnix: Int64?
        public let weeklyResetAtUnix: Int64?
    }
}

// MARK: - Errors & Probe

#if os(macOS)

import SQLite3

public enum WindsurfStatusProbeError: LocalizedError, Sendable, Equatable {
    case dbNotFound(String)
    case sqliteFailed(String)
    case noData
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .dbNotFound(path):
            "Windsurf database not found at \(path). Ensure Windsurf is installed and has been launched at least once."
        case let .sqliteFailed(message):
            "SQLite error reading Windsurf data: \(message)"
        case .noData:
            "No plan data found in Windsurf database. Sign in to Windsurf first."
        case let .parseFailed(message):
            "Could not parse Windsurf plan data: \(message)"
        }
    }
}

// MARK: - Probe

public struct WindsurfStatusProbe: Sendable {
    private static let defaultDBPath = NSHomeDirectory() +
        "/Library/Application Support/Windsurf/User/globalStorage/state.vscdb"

    private static let query = "SELECT value FROM ItemTable WHERE key = 'windsurf.settings.cachedPlanInfo' LIMIT 1;"

    private let dbPath: String

    public init(dbPath: String? = nil) {
        self.dbPath = dbPath ?? Self.defaultDBPath
    }

    public func fetch() throws -> WindsurfCachedPlanInfo {
        guard FileManager.default.fileExists(atPath: self.dbPath) else {
            throw WindsurfStatusProbeError.dbNotFound(self.dbPath)
        }

        var db: OpaquePointer?
        func sqliteError() -> WindsurfStatusProbeError {
            .sqliteFailed(db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error")
        }
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(self.dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw sqliteError()
        }
        sqlite3_busy_timeout(db, 250)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, Self.query, -1, &stmt, nil) == SQLITE_OK else {
            throw sqliteError()
        }
        defer { sqlite3_finalize(stmt) }

        let stepResult = sqlite3_step(stmt)
        guard stepResult == SQLITE_ROW else {
            if stepResult == SQLITE_DONE {
                throw WindsurfStatusProbeError.noData
            }
            throw sqliteError()
        }

        guard let jsonData = Self.decodeSQLiteValue(stmt: stmt) else {
            throw WindsurfStatusProbeError.noData
        }

        do {
            return try JSONDecoder().decode(WindsurfCachedPlanInfo.self, from: jsonData)
        } catch {
            throw WindsurfStatusProbeError.parseFailed(error.localizedDescription)
        }
    }

    private static func decodeSQLiteValue(stmt: OpaquePointer?) -> Data? {
        switch sqlite3_column_type(stmt, 0) {
        case SQLITE_TEXT:
            guard let c = sqlite3_column_text(stmt, 0) else { return nil }
            return Data(String(cString: c).utf8)
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            // VSCode/Windsurf state.vscdb schema declares value as BLOB;
            // only accept decodes that still parse as JSON to avoid UTF-16 mojibake.
            for encoding in [String.Encoding.utf8, .utf16LittleEndian] {
                guard let decoded = String(data: data, encoding: encoding) else { continue }
                let json = Data(decoded.trimmingCharacters(in: .controlCharacters).utf8)
                if (try? JSONSerialization.jsonObject(with: json)) != nil { return json }
            }
            return nil
        default:
            return nil
        }
    }
}
#else

// MARK: - Windsurf (Unsupported)

public enum WindsurfStatusProbeError: LocalizedError, Sendable, Equatable {
    case notSupported

    public var errorDescription: String? {
        "Windsurf is only supported on macOS."
    }
}

public struct WindsurfStatusProbe: Sendable {
    public init(dbPath _: String? = nil) {}

    public func fetch() throws -> WindsurfCachedPlanInfo {
        throw WindsurfStatusProbeError.notSupported
    }
}

#endif

// MARK: - Conversion to UsageSnapshot

extension WindsurfCachedPlanInfo {
    public func toUsageSnapshot() -> UsageSnapshot {
        let daily = Self.quotaWindow(self.quotaUsage?.dailyRemainingPercent, reset: self.quotaUsage?.dailyResetAtUnix)
        let weekly = Self.quotaWindow(
            self.quotaUsage?.weeklyRemainingPercent,
            reset: self.quotaUsage?.weeklyResetAtUnix)
        let end = self.endTimestamp.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        return UsageSnapshot(
            primary: daily ?? Self.makeUsageWindow(
                used: self.usage?.usedMessages,
                remaining: self.usage?.remainingMessages,
                total: self.usage?.messages,
                unit: "messages"),
            secondary: weekly ?? Self.makeUsageWindow(
                used: self.usage?.usedFlowActions,
                remaining: self.usage?.remainingFlowActions,
                total: self.usage?.flowActions,
                unit: "flow actions"),
            updatedAt: Date(),
            identity: WindsurfGetPlanStatusResponse.identity(plan: self.planName, end: end))
    }

    private static func quotaWindow(_ remaining: Double?, reset: Int64?) -> RateWindow? {
        guard let remaining else { return nil }
        let date = reset.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return RateWindow(
            usedPercent: max(0, min(100, 100 - remaining)),
            windowMinutes: nil,
            resetsAt: date,
            resetDescription: UsageFormatter.compactResetDescription(date))
    }

    private static func makeUsageWindow(
        used rawUsed: Int?,
        remaining rawRemaining: Int?,
        total rawTotal: Int?,
        unit: String) -> RateWindow?
    {
        guard let total = rawTotal, total > 0 else { return nil }
        let inferredUsed = rawUsed ?? rawRemaining.map { total - $0 }
        guard let used = inferredUsed else { return nil }
        let clampedUsed = max(0, min(total, used))
        let usedPercent = Double(clampedUsed) / Double(total) * 100
        return RateWindow(
            usedPercent: usedPercent,
            windowMinutes: nil,
            resetsAt: nil,
            resetDescription: "\(clampedUsed) / \(total) \(unit)")
    }
}
