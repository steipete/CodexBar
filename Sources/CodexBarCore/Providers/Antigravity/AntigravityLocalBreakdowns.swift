import Foundation
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

enum AntigravityLocalBreakdowns {
    static let defaultSummaryMaxDuration: TimeInterval = 2.0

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
            let modelBreakdowns = Self.sessionModelBreakdowns(from: merged.entries)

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

    private struct SessionModelBreakdownAccumulator {
        var modelName = ""
        var sourceRecorded = false
        var tokenMix = CostUsageTokenMix()
        var requestCount = CostUsageDailyReport.OptionalCountAccumulator()
        var totalTokens = CostUsageDailyReport.OptionalCountAccumulator()
        var totalTokensAreComplete = true
        var costUSD: Double = 0
        var sawCost = false
        var costIsValid = true
        var standardCostUSD: Double = 0
        var sawStandardCost = false
        var priorityCostUSD: Double = 0
        var sawPriorityCost = false
        var standardTokens = CostUsageDailyReport.OptionalCountAccumulator()
        var priorityTokens = CostUsageDailyReport.OptionalCountAccumulator()
        var incompleteRequestCount = 0

        mutating func add(_ breakdown: CostUsageDailyReport.ModelBreakdown) {
            self.modelName = breakdown.modelName
            self.sourceRecorded = self.sourceRecorded || breakdown.sourceRecorded == true
            self.tokenMix.merge(CostUsageTokenMix(
                inputTokens: breakdown.inputTokens,
                outputTokens: breakdown.outputTokens,
                cacheReadTokens: breakdown.cacheReadTokens,
                cacheCreationTokens: breakdown.cacheCreationTokens,
                reasoningTokens: breakdown.reasoningTokens))
            self.requestCount.add(breakdown.requestCount)
            self.incompleteRequestCount = CostUsageIncompleteRequests.sum([
                self.incompleteRequestCount, breakdown.incompleteRequestCount ?? 0,
            ])
            self.totalTokens.add(breakdown.totalTokens)
            if let totalTokens = breakdown.totalTokens {
                self.totalTokensAreComplete = self.totalTokensAreComplete && totalTokens >= 0
            } else if (breakdown.requestCount ?? 0) > 0 || (breakdown.costUSD ?? 0) > 0 {
                self.totalTokensAreComplete = false
            }
            if let costUSD = breakdown.costUSD {
                if !costUSD.isFinite || costUSD < 0 {
                    self.costIsValid = false
                } else {
                    let sum = self.costUSD + costUSD
                    if sum.isFinite {
                        self.costUSD = sum
                        self.sawCost = true
                    } else {
                        self.costIsValid = false
                    }
                }
            }
            if let standardCostUSD = breakdown.standardCostUSD {
                self.standardCostUSD += standardCostUSD
                self.sawStandardCost = true
            }
            if let priorityCostUSD = breakdown.priorityCostUSD {
                self.priorityCostUSD += priorityCostUSD
                self.sawPriorityCost = true
            }
            self.standardTokens.add(breakdown.standardTokens)
            self.priorityTokens.add(breakdown.priorityTokens)
        }

        func build() -> CostUsageDailyReport.ModelBreakdown {
            CostUsageDailyReport.ModelBreakdown(
                modelName: self.modelName,
                costUSD: self.sawCost && self.costIsValid ? self.costUSD : nil,
                totalTokens: self.totalTokensAreComplete ? self.totalTokens.value : nil,
                requestCount: self.requestCount.value,
                inputTokens: self.tokenMix.inputTokens,
                outputTokens: self.tokenMix.outputTokens,
                cacheReadTokens: self.tokenMix.cacheReadTokens,
                cacheCreationTokens: self.tokenMix.cacheCreationTokens,
                reasoningTokens: self.tokenMix.reasoningTokens,
                standardCostUSD: self.sawStandardCost ? self.standardCostUSD : nil,
                priorityCostUSD: self.sawPriorityCost ? self.priorityCostUSD : nil,
                standardTokens: self.standardTokens.value,
                priorityTokens: self.priorityTokens.value,
                incompleteRequestCount: self.incompleteRequestCount > 0 ? self.incompleteRequestCount : nil,
                sourceRecorded: self.sourceRecorded ? true : nil)
        }
    }

    private static func sessionModelBreakdowns(
        from entries: [CostUsageDailyReport.Entry]) -> [CostUsageDailyReport.ModelBreakdown]
    {
        var accumulators: [String: SessionModelBreakdownAccumulator] = [:]
        for entry in entries {
            for breakdown in entry.modelBreakdowns ?? [] {
                accumulators[breakdown.provenanceKey, default: SessionModelBreakdownAccumulator()].add(breakdown)
            }
        }
        return CostUsageDailyReport.sortedModelBreakdowns(accumulators.values.map { $0.build() })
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
        maxDuration: TimeInterval = AntigravityLocalBreakdowns.defaultSummaryMaxDuration,
        checkCancellation: () throws -> Void = {}) throws -> [String: String]
    {
        try checkCancellation()
        try Task.checkCancellation()
        guard !sessionIDs.isEmpty else { return [:] }
        var titles: [String: String] = [:]
        #if canImport(SQLite3) || canImport(CSQLite3)
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, maxDuration)
        for databaseURL in Self.summaryDatabaseURLs(context: context) {
            try checkCancellation()
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let missing = sessionIDs.filter { titles[$0] == nil }
            guard !missing.isEmpty else { break }
            try Self.readSummaryTitles(
                from: databaseURL,
                sessionIDs: missing.sorted(),
                into: &titles,
                deadline: deadline,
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
        static let progressIntervalOps: Int32 = 64
    }

    private enum SummaryOpenMode {
        case readOnly
        case immutable
    }

    private struct SummaryAttempt {
        let titles: [String: String]
        let cannotOpen: Bool
        let timedOut: Bool
    }

    private final class SummaryProgressState: @unchecked Sendable {
        let deadline: TimeInterval
        let checkCancellation: () throws -> Void
        var cancelled = false
        var timedOut = false
        var cancellationError: Error?

        init(deadline: TimeInterval, checkCancellation: @escaping () throws -> Void) {
            self.deadline = deadline
            self.checkCancellation = checkCancellation
        }

        func advance() -> Int32 {
            if Task.isCancelled {
                self.cancelled = true
                self.cancellationError = CancellationError()
                return 1
            }
            do {
                try self.checkCancellation()
            } catch {
                self.cancelled = true
                self.cancellationError = error
                return 1
            }
            if ProcessInfo.processInfo.systemUptime >= self.deadline {
                self.timedOut = true
                return 1
            }
            return 0
        }
    }

    private static func readSummaryTitles(
        from databaseURL: URL,
        sessionIDs: [String],
        into titles: inout [String: String],
        deadline: TimeInterval,
        checkCancellation: () throws -> Void) throws
    {
        let attempt = try Self.readSummaryTitles(
            from: databaseURL,
            mode: .readOnly,
            sessionIDs: sessionIDs,
            deadline: deadline,
            checkCancellation: checkCancellation)
        if !attempt.cannotOpen || attempt.timedOut {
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
            deadline: deadline,
            checkCancellation: checkCancellation)
        guard SQLiteIdleDatabaseState.read(at: databaseURL) == before else { return }
        for (sessionID, title) in fallback.titles where titles[sessionID] == nil {
            titles[sessionID] = title
        }
    }

    private enum SummaryStepOutcome {
        case row(String?)
        case done
        case tooBig
        case stop(cannotOpen: Bool, timedOut: Bool)
    }

    private enum SummaryPrepareOutcome {
        case prepared(OpaquePointer)
        case stop(cannotOpen: Bool, timedOut: Bool)
    }

    private static func readSummaryTitles(
        from databaseURL: URL,
        mode: SummaryOpenMode,
        sessionIDs: [String],
        deadline: TimeInterval,
        checkCancellation: () throws -> Void) throws -> SummaryAttempt
    {
        try checkCancellation()
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            return SummaryAttempt(titles: [:], cannotOpen: false, timedOut: true)
        }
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
            return SummaryAttempt(titles: [:], cannotOpen: cannotOpen, timedOut: false)
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 100)
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, SummaryLimits.valueBytes)

        return try withoutActuallyEscaping(checkCancellation) { escapingCheckCancellation in
            let progressState = SummaryProgressState(
                deadline: deadline,
                checkCancellation: escapingCheckCancellation)
            sqlite3_progress_handler(
                database,
                SummaryLimits.progressIntervalOps,
                { pointer in
                    guard let pointer else { return 1 }
                    return Unmanaged<SummaryProgressState>.fromOpaque(pointer)
                        .takeUnretainedValue()
                        .advance()
                },
                Unmanaged.passUnretained(progressState).toOpaque())
            defer {
                withExtendedLifetime(progressState) {
                    sqlite3_progress_handler(database, 0, nil, nil)
                }
            }

            let titleQuery = """
            SELECT substr(title, 1, 256)
            FROM conversation_summaries
            WHERE conversation_id = ?1
            LIMIT 1
            """
            let titleStatement: OpaquePointer
            switch try Self.prepareSummaryStatement(
                database: database, query: titleQuery, progressState: progressState)
            {
            case let .prepared(statement):
                titleStatement = statement
            case let .stop(cannotOpen, timedOut):
                return SummaryAttempt(titles: [:], cannotOpen: cannotOpen, timedOut: timedOut)
            }
            defer { sqlite3_finalize(titleStatement) }

            let previewQuery = """
            SELECT substr(preview, 1, 256)
            FROM conversation_summaries
            WHERE conversation_id = ?1
            LIMIT 1
            """
            let previewStatement: OpaquePointer
            switch try Self.prepareSummaryStatement(
                database: database, query: previewQuery, progressState: progressState)
            {
            case let .prepared(statement):
                previewStatement = statement
            case let .stop(cannotOpen, timedOut):
                return SummaryAttempt(titles: [:], cannotOpen: cannotOpen, timedOut: timedOut)
            }
            defer { sqlite3_finalize(previewStatement) }

            var localTitles: [String: String] = [:]
            for sessionID in sessionIDs {
                switch try Self.stepSummaryValue(
                    database: database,
                    statement: titleStatement,
                    sessionID: sessionID,
                    localTitlesEmpty: localTitles.isEmpty,
                    progressState: progressState)
                {
                case let .row(title):
                    if let title {
                        localTitles[sessionID] = title
                        continue
                    }
                case .done:
                    continue
                case .tooBig:
                    break
                case let .stop(cannotOpen, timedOut):
                    return SummaryAttempt(titles: localTitles, cannotOpen: cannotOpen, timedOut: timedOut)
                }

                switch try Self.stepSummaryValue(
                    database: database,
                    statement: previewStatement,
                    sessionID: sessionID,
                    localTitlesEmpty: localTitles.isEmpty,
                    progressState: progressState)
                {
                case let .row(preview):
                    if let preview {
                        localTitles[sessionID] = preview
                    }
                case .done, .tooBig:
                    continue
                case let .stop(cannotOpen, timedOut):
                    return SummaryAttempt(titles: localTitles, cannotOpen: cannotOpen, timedOut: timedOut)
                }
            }
            return SummaryAttempt(titles: localTitles, cannotOpen: false, timedOut: false)
        }
    }

    private static func prepareSummaryStatement(
        database: OpaquePointer,
        query: String,
        progressState: SummaryProgressState) throws -> SummaryPrepareOutcome
    {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        if progressState.cancelled {
            sqlite3_finalize(statement)
            throw progressState.cancellationError ?? CancellationError()
        }
        if progressState.timedOut || status == SQLITE_INTERRUPT {
            sqlite3_finalize(statement)
            return .stop(cannotOpen: false, timedOut: true)
        }
        guard status == SQLITE_OK, let statement else {
            let errCode = sqlite3_errcode(database)
            let cannotOpen = status == SQLITE_CANTOPEN || status == SQLITE_READONLY
                || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY
            return .stop(cannotOpen: cannotOpen, timedOut: false)
        }
        return .prepared(statement)
    }

    private static func stepSummaryValue(
        database: OpaquePointer,
        statement: OpaquePointer,
        sessionID: String,
        localTitlesEmpty: Bool,
        progressState: SummaryProgressState) throws -> SummaryStepOutcome
    {
        try progressState.checkCancellation()
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime < progressState.deadline else {
            return .stop(cannotOpen: false, timedOut: true)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_text(statement, 1, sessionID, -1, transient)
        let stepStatus = sqlite3_step(statement)
        if progressState.cancelled {
            throw progressState.cancellationError ?? CancellationError()
        }
        if progressState.timedOut || stepStatus == SQLITE_INTERRUPT {
            return .stop(cannotOpen: false, timedOut: true)
        }
        try progressState.checkCancellation()
        try Task.checkCancellation()
        if stepStatus == SQLITE_ROW {
            return .row(Self.trimmedSQLiteString(statement, column: 0))
        }
        if stepStatus == SQLITE_DONE {
            return .done
        }
        if stepStatus == SQLITE_TOOBIG {
            return .tooBig
        }
        let errCode = sqlite3_errcode(database)
        let cannotOpen = localTitlesEmpty && (
            stepStatus == SQLITE_CANTOPEN || stepStatus == SQLITE_READONLY
                || errCode == SQLITE_CANTOPEN || errCode == SQLITE_READONLY)
        // Abandon this database on SQLITE_BUSY or other step errors instead of repeating busy waits.
        return .stop(cannotOpen: cannotOpen, timedOut: false)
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
