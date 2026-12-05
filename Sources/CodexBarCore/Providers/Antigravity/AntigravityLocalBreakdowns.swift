import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

enum AntigravityLocalBreakdowns {
    struct Result: Sendable {
        let projects: [CostUsageProjectBreakdown]
        let sessions: [CostUsageSessionBreakdown]
        let isComplete: Bool
    }

    private struct WindowedEvent {
        let event: AntigravityLocalReader.Event
        let entry: CostUsageDailyReport.Entry
        let day: String
        let timestampMs: Int64
    }

    static func build(
        from reportResult: AntigravityLocalReader.DailyReportResult,
        allowedDays: Set<String>,
        calendar: Calendar,
        pricing: AntigravityLocalReader.Pricing?,
        context: AntigravityLocalReader.Context? = nil,
        checkCancellation: () throws -> Void = {},
        summaryTitlesForSessions: ((Set<String>) throws -> [String: String])? = nil) throws -> Result
    {
        try checkCancellation()
        try Task.checkCancellation()
        guard !allowedDays.isEmpty, !reportResult.reconciledEvents.isEmpty else {
            return Result(projects: [], sessions: [], isComplete: true)
        }

        var isComplete = true
        var inWindow: [WindowedEvent] = []
        inWindow.reserveCapacity(reportResult.reconciledEvents.count)
        for event in reportResult.reconciledEvents {
            try checkCancellation()
            try Task.checkCancellation()
            guard let timestampMs = event.turn.timestampMs else {
                isComplete = false
                continue
            }
            let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000)
            let day = CostUsageLocalDay.key(from: date, calendar: calendar)
            guard allowedDays.contains(day) else { continue }
            guard let entry = AntigravityLocalReader.entry(
                event,
                models: reportResult.labelModels,
                conflicts: reportResult.labelConflicts,
                calendar: calendar,
                pricing: pricing)
            else {
                isComplete = false
                continue
            }
            inWindow.append(WindowedEvent(event: event, entry: entry, day: day, timestampMs: timestampMs))
        }

        guard !inWindow.isEmpty else {
            return Result(projects: [], sessions: [], isComplete: isComplete)
        }

        var eventsBySession: [String: [WindowedEvent]] = [:]
        var eventsByProject: [String: [WindowedEvent]] = [:]
        for item in inWindow {
            try checkCancellation()
            try Task.checkCancellation()
            eventsBySession[item.event.session, default: []].append(item)
            let projectKey = Self.normalizedProjectPath(reportResult.projectPathsBySession[item.event.session]) ?? ""
            eventsByProject[projectKey, default: []].append(item)
        }

        let sessionIDs = Set(eventsBySession.keys)
        let summaryTitles: [String: String] = if let summaryTitlesForSessions {
            try summaryTitlesForSessions(sessionIDs)
        } else if let context {
            try Self.readSummaryTitles(for: sessionIDs, context: context, checkCancellation: checkCancellation)
        } else {
            [:]
        }

        let sessionBuild = try Self.buildSessions(
            eventsBySession: eventsBySession,
            projectPathsBySession: reportResult.projectPathsBySession,
            summaryTitles: summaryTitles,
            checkCancellation: checkCancellation)
        let projectBuild = try Self.buildProjects(
            eventsByProject: eventsByProject,
            checkCancellation: checkCancellation)

        return Result(
            projects: projectBuild.projects,
            sessions: sessionBuild.sessions,
            isComplete: isComplete && sessionBuild.isComplete && projectBuild.isComplete)
    }

    private static func buildSessions(
        eventsBySession: [String: [WindowedEvent]],
        projectPathsBySession: [String: String],
        summaryTitles: [String: String],
        checkCancellation: () throws -> Void) throws -> (sessions: [CostUsageSessionBreakdown], isComplete: Bool)
    {
        var isComplete = true
        var sessions: [CostUsageSessionBreakdown] = []
        sessions.reserveCapacity(eventsBySession.count)

        for (sessionID, items) in eventsBySession {
            try checkCancellation()
            try Task.checkCancellation()
            guard !items.isEmpty else { continue }
            let maxTimestampMs = items.map(\.timestampMs).max() ?? 0
            let lastActivity = Date(timeIntervalSince1970: Double(maxTimestampMs) / 1000)

            let sumInput = CheckedSum.integers(items.map(\.event.input))
            let sumCacheRead = CheckedSum.integers(items.map { $0.event.turn.usage?.cacheRead ?? 0 })
            let sumCacheWrite = CheckedSum.integers(items.map(\.event.cacheWrite))
            let sumOutput = CheckedSum.integers(items.map { $0.event.turn.usage?.output ?? 0 })
            let sumReasoning = CheckedSum.integers(items.map { $0.event.turn.usage?.reasoning ?? 0 })
            let sumTotal = CheckedSum.integers(items.map(\.event.total))

            let inclusiveInput: Int? = if let sumInput, let sumCacheRead, let sumCacheWrite {
                CheckedSum.integers([sumInput, sumCacheRead, sumCacheWrite])
            } else {
                nil
            }
            let inclusiveOutput: Int? = if let sumOutput, let sumReasoning {
                CheckedSum.integers([sumOutput, sumReasoning])
            } else {
                nil
            }
            if inclusiveInput == nil || sumCacheRead == nil || inclusiveOutput == nil
                || sumReasoning == nil || sumTotal == nil
            {
                isComplete = false
            }

            let merged = try Self.mergedDailyEntries(for: items, checkCancellation: checkCancellation)
            if !merged.isComplete { isComplete = false }
            let costs = merged.entries.compactMap(\.costUSD)
            let costUSD = costs.isEmpty ? nil : costs.reduce(0, +)
            let summaries = CostUsageDailyReport.modelCostSummaries(from: merged.entries)
            let modelBreakdowns = CostUsageDailyReport.sortedModelBreakdowns(summaries)

            let projectPath = Self.normalizedProjectPath(projectPathsBySession[sessionID])
            let projectName = projectPath.map { Self.projectDisplayName(path: $0) }
            sessions.append(CostUsageSessionBreakdown(
                sessionID: sessionID,
                lastActivity: lastActivity,
                inputTokens: inclusiveInput,
                cachedInputTokens: sumCacheRead,
                outputTokens: inclusiveOutput,
                reasoningTokens: sumReasoning,
                totalTokens: sumTotal,
                requestCount: items.count,
                costUSD: costUSD,
                modelBreakdowns: modelBreakdowns,
                projectPath: projectPath,
                projectName: projectName,
                title: summaryTitles[sessionID]))
        }

        sessions.sort { lhs, rhs in
            if lhs.lastActivity != rhs.lastActivity {
                return lhs.lastActivity > rhs.lastActivity
            }
            return lhs.sessionID > rhs.sessionID
        }
        return (sessions, isComplete)
    }

    private static func buildProjects(
        eventsByProject: [String: [WindowedEvent]],
        checkCancellation: () throws -> Void) throws -> (projects: [CostUsageProjectBreakdown], isComplete: Bool)
    {
        var isComplete = true
        var projects: [CostUsageProjectBreakdown] = []
        projects.reserveCapacity(eventsByProject.count)

        for (projectKey, items) in eventsByProject {
            try checkCancellation()
            try Task.checkCancellation()
            let merged = try Self.mergedDailyEntries(for: items, checkCancellation: checkCancellation)
            if !merged.isComplete { isComplete = false }
            guard !merged.entries.isEmpty else { continue }

            let totalTokens = CheckedSum.integers(merged.entries.compactMap(\.totalTokens))
            if totalTokens == nil { isComplete = false }
            let costs = merged.entries.compactMap(\.costUSD)
            let totalCostUSD = costs.isEmpty ? nil : costs.reduce(0, +)
            let summaries = CostUsageDailyReport.modelCostSummaries(from: merged.entries)
            let modelBreakdowns = summaries.isEmpty ? nil : CostUsageDailyReport.sortedModelBreakdowns(summaries)

            let path = projectKey.isEmpty ? nil : projectKey
            let name = path.map { Self.projectDisplayName(path: $0) } ?? CostUsageProjectBreakdown.unknownProjectName
            let source = CostUsageProjectSourceBreakdown(
                name: name,
                path: path,
                totalTokens: totalTokens,
                totalCostUSD: totalCostUSD,
                daily: merged.entries,
                modelBreakdowns: modelBreakdowns)
            projects.append(CostUsageProjectBreakdown(
                name: name,
                path: path,
                totalTokens: totalTokens,
                totalCostUSD: totalCostUSD,
                daily: merged.entries,
                modelBreakdowns: modelBreakdowns,
                sources: [source]))
        }

        projects.sort { lhs, rhs in
            let lhsRank = (lhs.totalCostUSD ?? -1, lhs.totalTokens ?? -1)
            let rhsRank = (rhs.totalCostUSD ?? -1, rhs.totalTokens ?? -1)
            if lhsRank != rhsRank {
                return lhsRank > rhsRank
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return (projects, isComplete)
    }

    private static func mergedDailyEntries(
        for items: [WindowedEvent],
        checkCancellation: () throws -> Void) throws -> (entries: [CostUsageDailyReport.Entry], isComplete: Bool)
    {
        var entriesByDay: [String: CostUsageDailyReport.Entry] = [:]
        var isComplete = true
        for item in items {
            try checkCancellation()
            try Task.checkCancellation()
            if let existing = entriesByDay[item.day] {
                guard let merged = AntigravityLocalReader.checkedMergeEntry(existing, item.entry) else {
                    isComplete = false
                    continue
                }
                entriesByDay[item.day] = merged
            } else {
                entriesByDay[item.day] = item.entry
            }
        }
        return (entriesByDay.values.sorted { $0.date < $1.date }, isComplete)
    }

    private static func normalizedProjectPath(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private static func projectDisplayName(path: String) -> String {
        let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        return name.isEmpty ? path : name
    }

    static func readSummaryTitles(
        for sessionIDs: Set<String>,
        context: AntigravityLocalReader.Context,
        checkCancellation: () throws -> Void = {}) throws -> [String: String]
    {
        try checkCancellation()
        try Task.checkCancellation()
        guard !sessionIDs.isEmpty else { return [:] }
        var titles: [String: String] = [:]
        #if canImport(SQLite3) || canImport(CSQLite3)
        for databaseURL in Self.summaryDatabaseURLs(context: context) {
            try checkCancellation()
            try Task.checkCancellation()
            let missing = sessionIDs.filter { titles[$0] == nil }
            guard !missing.isEmpty else { break }
            try Self.readSummaryTitles(
                from: databaseURL,
                sessionIDs: missing.sorted(),
                into: &titles,
                checkCancellation: checkCancellation)
        }
        #endif
        return titles
    }

    static func summaryDatabaseURLs(context: AntigravityLocalReader.Context) -> [URL] {
        let homes = AntigravityOfflineStore.geminiHomeDirectories(
            home: context.home,
            env: context.environment,
            additionalProfileHomes: context.additionalProfileHomes)
        var urls: [URL] = []
        var seen = Set<String>()
        for home in homes {
            let candidates = [
                home.appendingPathComponent("antigravity/conversation_summaries.db", isDirectory: false),
                home.appendingPathComponent("antigravity-cli/conversation_summaries.db", isDirectory: false),
                home.appendingPathComponent("conversation_summaries.db", isDirectory: false),
            ]
            for url in candidates {
                let key = url.standardizedFileURL.resolvingSymlinksInPath().path
                if seen.insert(key).inserted {
                    urls.append(url)
                }
            }
        }
        return urls
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private enum SummaryLimits {
        static let valueBytes: Int32 = 64 * 1024
    }

    private enum SummaryOpenMode {
        case readOnly
        case immutable
    }

    private struct SummaryAttempt {
        let titles: [String: String]
        let cannotOpen: Bool
    }

    private static func readSummaryTitles(
        from databaseURL: URL,
        sessionIDs: [String],
        into titles: inout [String: String],
        checkCancellation: () throws -> Void) throws
    {
        let attempt = try Self.readSummaryTitles(
            from: databaseURL,
            mode: .readOnly,
            sessionIDs: sessionIDs,
            checkCancellation: checkCancellation)
        if !attempt.cannotOpen {
            for (sessionID, title) in attempt.titles where titles[sessionID] == nil {
                titles[sessionID] = title
            }
            return
        }
        // Only fall back to immutable when no -wal sidecar is present and the file stays unchanged throughout.
        guard let before = SQLiteIdleDatabaseState.read(at: databaseURL) else { return }
        let fallback = try Self.readSummaryTitles(
            from: databaseURL,
            mode: .immutable,
            sessionIDs: sessionIDs,
            checkCancellation: checkCancellation)
        guard SQLiteIdleDatabaseState.read(at: databaseURL) == before else { return }
        for (sessionID, title) in fallback.titles where titles[sessionID] == nil {
            titles[sessionID] = title
        }
    }

    private static func readSummaryTitles(
        from databaseURL: URL,
        mode: SummaryOpenMode,
        sessionIDs: [String],
        checkCancellation: () throws -> Void) throws -> SummaryAttempt
    {
        try checkCancellation()
        try Task.checkCancellation()
        var database: OpaquePointer?
        let openStatus: Int32 = switch mode {
        case .readOnly:
            sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil)
        case .immutable:
            if let uri = SQLiteIdleDatabaseState.immutableURI(for: databaseURL) {
                sqlite3_open_v2(uri, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
            } else {
                SQLITE_ERROR
            }
        }
        guard openStatus == SQLITE_OK, let database else {
            let errCode = database.map { sqlite3_errcode($0) } ?? openStatus
            sqlite3_close(database)
            let cannotOpen = openStatus == SQLITE_CANTOPEN || openStatus == SQLITE_READONLY
                || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY
            return SummaryAttempt(titles: [:], cannotOpen: cannotOpen)
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 100)
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, SummaryLimits.valueBytes)

        let titleQuery = """
        SELECT substr(title, 1, 256)
        FROM conversation_summaries
        WHERE conversation_id = ?1
        LIMIT 1
        """
        var titleStatement: OpaquePointer?
        let titlePrepare = sqlite3_prepare_v2(database, titleQuery, -1, &titleStatement, nil)
        guard titlePrepare == SQLITE_OK, let titleStatement else {
            let errCode = sqlite3_errcode(database)
            let cannotOpen = titlePrepare == SQLITE_CANTOPEN || titlePrepare == SQLITE_READONLY
                || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY
            return SummaryAttempt(titles: [:], cannotOpen: cannotOpen)
        }
        defer { sqlite3_finalize(titleStatement) }

        let previewQuery = """
        SELECT substr(preview, 1, 256)
        FROM conversation_summaries
        WHERE conversation_id = ?1
        LIMIT 1
        """
        var previewStatement: OpaquePointer?
        let previewPrepare = sqlite3_prepare_v2(database, previewQuery, -1, &previewStatement, nil)
        guard previewPrepare == SQLITE_OK, let previewStatement else {
            let errCode = sqlite3_errcode(database)
            let cannotOpen = previewPrepare == SQLITE_CANTOPEN || previewPrepare == SQLITE_READONLY
                || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY
            return SummaryAttempt(titles: [:], cannotOpen: cannotOpen)
        }
        defer { sqlite3_finalize(previewStatement) }

        var localTitles: [String: String] = [:]
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for sessionID in sessionIDs {
            try checkCancellation()
            try Task.checkCancellation()
            sqlite3_reset(titleStatement)
            sqlite3_clear_bindings(titleStatement)
            sqlite3_bind_text(titleStatement, 1, sessionID, -1, transient)
            let titleStep = sqlite3_step(titleStatement)
            if titleStep == SQLITE_ROW {
                if let title = Self.trimmedSQLiteString(titleStatement, column: 0) {
                    localTitles[sessionID] = title
                    continue
                }
            } else if titleStep == SQLITE_DONE {
                continue
            } else if titleStep != SQLITE_TOOBIG {
                let errCode = sqlite3_errcode(database)
                let cannotOpen = localTitles.isEmpty && (
                    titleStep == SQLITE_CANTOPEN || titleStep == SQLITE_READONLY
                        || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY)
                // Abandon this database on SQLITE_BUSY or other step errors instead of repeating busy waits.
                return SummaryAttempt(titles: localTitles, cannotOpen: cannotOpen)
            }

            try checkCancellation()
            try Task.checkCancellation()
            sqlite3_reset(previewStatement)
            sqlite3_clear_bindings(previewStatement)
            sqlite3_bind_text(previewStatement, 1, sessionID, -1, transient)
            let previewStep = sqlite3_step(previewStatement)
            if previewStep == SQLITE_ROW {
                if let preview = Self.trimmedSQLiteString(previewStatement, column: 0) {
                    localTitles[sessionID] = preview
                }
            } else if previewStep == SQLITE_DONE || previewStep == SQLITE_TOOBIG {
                continue
            } else {
                let errCode = sqlite3_errcode(database)
                let cannotOpen = localTitles.isEmpty && (
                    previewStep == SQLITE_CANTOPEN || previewStep == SQLITE_READONLY
                        || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY)
                return SummaryAttempt(titles: localTitles, cannotOpen: cannotOpen)
            }
        }
        return SummaryAttempt(titles: localTitles, cannotOpen: false)
    }

    private static func trimmedSQLiteString(_ statement: OpaquePointer?, column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(statement, column)
        else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0 else { return nil }
        let raw = String(bytes: UnsafeBufferPointer(start: pointer, count: count), encoding: .utf8)
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
    #endif
}
