import Foundation

/// In-memory working set for one bounded scan. Codex persists this shape as normalized
/// `CostUsageStore` rows; Claude and Vertex use their independent compact JSON cache.
struct CostUsageCache: Codable, Equatable, @unchecked Sendable {
    var version: Int = 1
    var lastScanUnixMs: Int64 = 0
    var scanSinceKey: String?
    var scanUntilKey: String?
    var timeZoneIdentifier: String?
    var codexPricingKey: String?
    var codexPriorityMetadataKey: String?
    var codexProjectMetadataVersion: Int?
    var codexPriorityTurnKeys: [String: String]?
    var codexPriorityTurnIDsByDay: [String: [String]]?
    var codexPriorityTurnsCursor: CostUsageScanner.CodexPriorityTurnsPersistedCursor?
    /// Last validated report evidence; an empty map is distinct from an older cache without it.
    var codexResolvedPriorityTurns: [String: CostUsageScanner.CodexPriorityTurnMetadata]?
    var codexScanCatchUpPending: Bool?
    var codexScanProcessedBytes: Int64?
    var codexScanTotalBytes: Int64?
    var codexScanCompletedFiles: Int?
    var codexScanTotalFiles: Int?
    var codexScanInventoryPaths: [String]?
    var codexPreviousReport: CostUsageCodexPreviousReport?
    var codexSessionDiscovery: CostUsageCodexSessionDiscovery?
    var codexActiveLookbackState: CostUsageCodexActiveLookbackState?
    var codexScannedSources: CodexHistorySources?
    /// The last day that archives nobody has read yet can add usage to.
    var codexArchivesPendingUntil: String?
    var files: [String: CostUsageFileUsage] = [:]
    var days: [String: [String: [Int]]] = [:]
    var roots: [String: Int64]?
}

struct CostUsageCodexLiveDiscovery: Codable, Equatable, Sendable {
    struct Directory: Codable, Equatable, Sendable {
        let path: String
        let modifiedSince: Int64
    }

    var directories: [Directory] = []
    var offset: Int64 = 0
}

struct CostUsageCodexActiveLookbackState: Codable, Equatable {
    var scanSinceKey: String
    var rootPaths: [String]
    var nextDayKeyByRoot: [String: String] = [:]
    var nextDirectoryOffsetByRoot: [String: Int64]?
    var completedRootPaths: [String] = []
    var pendingFilePaths: [String] = []
    var legacyRecursivePendingRootPaths: [String] = []
    var currentWindowNextDayKeyByRoot: [String: String]?
    var currentWindowDirectoryOffsetByRoot: [String: Int64]?
    var completedCurrentWindowRootPaths: [String]?
    var currentWindowFlatDirectoryOffsetByRoot: [String: Int64]?
    var completedCurrentWindowFlatRootPaths: [String]?
    var cacheWideMigrationQueueActive: Bool?
    var nextLiveFileIndex: Int?
    var liveDiscovery: CostUsageCodexLiveDiscovery?
}

struct CostUsageCodexSessionDiscovery: Codable, Equatable {
    struct DirectoryStamp: Codable, Equatable {
        var mtimeUnixMs: Int64
        var jsonlFileCount: Int
    }

    struct FileStamp: Codable, Equatable {
        var mtimeUnixMs: Int64
        var size: Int64
        var fileId: String?
    }

    struct HeadScan: Codable, Equatable {
        var path: String
        var offset: Int64
        var resumeState: CostUsageJsonl.ResumeState?
    }

    var roots: [String]
    var generation: String?
    var directoryStamps: [String: DirectoryStamp]
    var directoryPaths: [String]
    var nextDirectoryIndex: Int
    var filePaths: [String]
    var nextFileIndex: Int
    var fileStamps: [String: FileStamp]
    var headScan: HeadScan?
    var filePathBySessionId: [String: String]
    var missingSessionIds: [String]
    var pendingSessionIds: [String]
    var validationDirectoryIndex: Int
    var isComplete: Bool
}

struct CostUsageCodexPreviousReport: Codable, Equatable {
    /// These development builds can have a Standard-priced report for an Ultrafast append.
    /// Keep this rule in the report model so the parser fingerprint changes when adopting
    /// stores already stamped by a build that carried the old report forward.
    static let replayPredecessors: Set<String> = [
        "9f227640dd9e5692", // Adopted startup replay reports without invalidating them.
        "edae2eb2df3dad7d",
        "b29c97211aca8d49",
        "249e94195990b546",
        "95029708477b4aab",
        "5e4a7bdf052638ae",
        "dfe84ab5a7150ece",
        "af2d40d27487f437",
        "a6e039c17642a340",
        "1fad2ab4b93e4045",
        "44e91865a734cc24",
    ]

    struct ModelBreakdown: Codable, Equatable {
        var modelName: String
        var costUSD: Double?
        var totalTokens: Int?
        var requestCount: Int?
        var inputTokens: Int?
        var outputTokens: Int?
        var cacheReadTokens: Int?
        var reasoningTokens: Int?
        var standardCostUSD: Double?
        var priorityCostUSD: Double?
        var standardTokens: Int?
        var priorityTokens: Int?

        init(_ breakdown: CostUsageDailyReport.ModelBreakdown) {
            self.modelName = breakdown.modelName
            self.costUSD = breakdown.costUSD
            self.totalTokens = breakdown.totalTokens
            self.requestCount = breakdown.requestCount
            self.inputTokens = breakdown.inputTokens
            self.outputTokens = breakdown.outputTokens
            self.cacheReadTokens = breakdown.cacheReadTokens
            self.reasoningTokens = breakdown.reasoningTokens
            self.standardCostUSD = breakdown.standardCostUSD
            self.priorityCostUSD = breakdown.priorityCostUSD
            self.standardTokens = breakdown.standardTokens
            self.priorityTokens = breakdown.priorityTokens
        }

        var dailyReportValue: CostUsageDailyReport.ModelBreakdown {
            CostUsageDailyReport.ModelBreakdown(
                modelName: self.modelName,
                costUSD: self.costUSD,
                totalTokens: self.totalTokens,
                requestCount: self.requestCount,
                inputTokens: self.inputTokens,
                outputTokens: self.outputTokens,
                cacheReadTokens: self.cacheReadTokens,
                reasoningTokens: self.reasoningTokens,
                standardCostUSD: self.standardCostUSD,
                priorityCostUSD: self.priorityCostUSD,
                standardTokens: self.standardTokens,
                priorityTokens: self.priorityTokens)
        }
    }

    struct Entry: Codable, Equatable {
        var cacheSavings: CostUsageCacheSavings?
        var date: String
        var inputTokens: Int?
        var cacheReadTokens: Int?
        var cacheCreationTokens: Int?
        var outputTokens: Int?
        var reasoningTokens: Int?
        var totalTokens: Int?
        var requestCount: Int?
        var costUSD: Double?
        var modelsUsed: [String]?
        var modelBreakdowns: [ModelBreakdown]?
        var unpricedRequestCount: Int?
        var pricedRequestCount: Int?
        var unmeteredRequestCount: Int?
        var estimatedRequestCount: Int?

        init(_ entry: CostUsageDailyReport.Entry) {
            self.cacheSavings = entry.cacheSavings
            self.date = entry.date
            self.inputTokens = entry.inputTokens
            self.cacheReadTokens = entry.cacheReadTokens
            self.cacheCreationTokens = entry.cacheCreationTokens
            self.outputTokens = entry.outputTokens
            self.reasoningTokens = entry.reasoningTokens
            self.totalTokens = entry.totalTokens
            self.requestCount = entry.requestCount
            self.costUSD = entry.costUSD
            self.modelsUsed = entry.modelsUsed
            self.modelBreakdowns = entry.modelBreakdowns?.map(ModelBreakdown.init)
            self.unpricedRequestCount = entry.unpricedRequestCount
            self.pricedRequestCount = entry.pricedRequestCount
            self.unmeteredRequestCount = entry.unmeteredRequestCount
            self.estimatedRequestCount = entry.estimatedRequestCount
        }

        var dailyReportValue: CostUsageDailyReport.Entry {
            var entry = CostUsageDailyReport.Entry(
                date: self.date,
                inputTokens: self.inputTokens,
                outputTokens: self.outputTokens,
                cacheReadTokens: self.cacheReadTokens,
                cacheCreationTokens: self.cacheCreationTokens,
                reasoningTokens: self.reasoningTokens,
                totalTokens: self.totalTokens,
                requestCount: self.requestCount,
                costUSD: self.costUSD,
                modelsUsed: self.modelsUsed,
                modelBreakdowns: self.modelBreakdowns?.map(\.dailyReportValue),
                unpricedRequestCount: self.unpricedRequestCount,
                unmeteredRequestCount: self.unmeteredRequestCount,
                estimatedRequestCount: self.estimatedRequestCount,
                pricedRequestCount: self.pricedRequestCount)
            entry.cacheSavings = self.cacheSavings
            return entry
        }
    }

    struct Summary: Codable, Equatable {
        var totalInputTokens: Int?
        var totalOutputTokens: Int?
        var cacheReadTokens: Int?
        var cacheCreationTokens: Int?
        var totalTokens: Int?
        var totalCostUSD: Double?

        init(_ summary: CostUsageDailyReport.Summary) {
            self.totalInputTokens = summary.totalInputTokens
            self.totalOutputTokens = summary.totalOutputTokens
            self.cacheReadTokens = summary.cacheReadTokens
            self.cacheCreationTokens = summary.cacheCreationTokens
            self.totalTokens = summary.totalTokens
            self.totalCostUSD = summary.totalCostUSD
        }

        var dailyReportValue: CostUsageDailyReport.Summary {
            CostUsageDailyReport.Summary(
                totalInputTokens: self.totalInputTokens,
                totalOutputTokens: self.totalOutputTokens,
                cacheReadTokens: self.cacheReadTokens,
                cacheCreationTokens: self.cacheCreationTokens,
                totalTokens: self.totalTokens,
                totalCostUSD: self.totalCostUSD)
        }
    }

    struct HourlyEntry: Codable, Equatable {
        var hourUnixMs: Int64
        var totalTokens: Int?
        var costUSD: Double?
        var tokensAreComplete: Bool?
        var costIsComplete: Bool?

        init(_ entry: CostUsageHourlyEntry) {
            self.hourUnixMs = Int64((entry.hour.timeIntervalSince1970 * 1000).rounded())
            self.totalTokens = entry.totalTokens
            self.costUSD = entry.costUSD
            self.tokensAreComplete = entry.tokensAreComplete
            self.costIsComplete = entry.costIsComplete
        }

        var hourlyValue: CostUsageHourlyEntry {
            CostUsageHourlyEntry(
                hour: Date(timeIntervalSince1970: Double(self.hourUnixMs) / 1000),
                totalTokens: self.totalTokens,
                costUSD: self.costUSD,
                tokensAreComplete: self.tokensAreComplete ?? (self.totalTokens != nil),
                costIsComplete: self.costIsComplete ?? (self.costUSD != nil))
        }
    }

    struct QuotaSlice: Codable, Equatable {
        var timestampUnixMs: Int64
        var totalTokens: Int?
        var costUSD: Double?
        var tokensAreComplete: Bool?
        var costIsComplete: Bool?

        init(_ entry: CostUsageTimedEntry) {
            self.timestampUnixMs = Int64((entry.timestamp.timeIntervalSince1970 * 1000).rounded())
            self.totalTokens = entry.totalTokens
            self.costUSD = entry.costUSD
            self.tokensAreComplete = entry.tokensAreComplete
            self.costIsComplete = entry.costIsComplete
        }

        var timedValue: CostUsageTimedEntry {
            CostUsageTimedEntry(
                timestamp: Date(timeIntervalSince1970: Double(self.timestampUnixMs) / 1000),
                totalTokens: self.totalTokens,
                costUSD: self.costUSD,
                tokensAreComplete: self.tokensAreComplete ?? (self.totalTokens != nil),
                costIsComplete: self.costIsComplete ?? (self.costUSD != nil))
        }
    }

    var data: [Entry]
    var summary: Summary?
    var hourly: [HourlyEntry]?
    var quotaSlices: [QuotaSlice]?
    var updatedAtUnixMs: Int64
    var scanSinceKey: String?
    var scanUntilKey: String?
    var timeZoneIdentifier: String?
    var roots: [String: Int64]?
    /// The day span, clamped to the captured window, touched by forks whose parent is confirmed
    /// missing. Reuse over an overlapping range is a lower bound. Optional so reports persisted
    /// before these fields decode as `nil` (no gap).
    var missingParentGapSinceKey: String?
    var missingParentGapUntilKey: String?
    /// A measured subtotal can advance before the inventory proves coverage.
    var isPartial: Bool?

    init?(
        report: CostUsageDailyReport,
        cache: CostUsageCache,
        reportSinceKey: String,
        reportUntilKey: String,
        calendar: Calendar? = nil)
    {
        let span = Self.missingParentGapSpan(
            cache: cache, sinceKey: reportSinceKey, untilKey: reportUntilKey, calendar: calendar)
        guard !report.data.isEmpty || span != nil else { return nil }
        self.data = report.data.map(Entry.init)
        self.summary = report.summary.map(Summary.init)
        self.hourly = report.hourly.isEmpty ? nil : report.hourly.map(HourlyEntry.init)
        self.quotaSlices = report.quotaSlices.isEmpty ? nil : report.quotaSlices.map(QuotaSlice.init)
        self.updatedAtUnixMs = cache.lastScanUnixMs
        self.scanSinceKey = reportSinceKey
        self.scanUntilKey = reportUntilKey
        self.timeZoneIdentifier = cache.timeZoneIdentifier
        self.roots = cache.roots
        self.missingParentGapSinceKey = span?.sinceKey
        self.missingParentGapUntilKey = span?.untilKey
    }

    /// Whether reusing this report over `sinceKey...untilKey` overlaps a missing-parent gap.
    func hasMissingParentGap(sinceKey: String, untilKey: String) -> Bool {
        guard let gapSince = self.missingParentGapSinceKey, let gapUntil = self.missingParentGapUntilKey
        else { return false }
        return gapSince <= untilKey && gapUntil >= sinceKey
    }

    private static func missingParentGapSpan(
        cache: CostUsageCache,
        sinceKey: String,
        untilKey: String,
        calendar: Calendar?) -> (sinceKey: String, untilKey: String)?
    {
        let dayCalendar = calendar ?? {
            var fallback = CostUsageScanner.CostUsageDayRange.localGregorianCalendar()
            if let identifier = cache.timeZoneIdentifier, let timeZone = TimeZone(identifier: identifier) {
                fallback.timeZone = timeZone
            }
            return fallback
        }()
        func dayKey(_ unixMs: Int64) -> String {
            CostUsageScanner.CostUsageDayRange.dayKey(
                from: Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000),
                calendar: dayCalendar)
        }
        var span: (sinceKey: String, untilKey: String)?
        // Match `historyCoverage`: only forks whose parent is confirmed missing, not still pending.
        for usage in cache.files.values
            where CostUsageScanner.isUnresolvedMissingParentFork(usage)
            && usage.forkBaselineDependencyKey != nil
            && usage.touchesCodexScanWindow(sinceKey: sinceKey, untilKey: untilKey, calendar: dayCalendar)
        {
            // Mirror `touchesCodexScanWindow`: billed days plus the observed event span; an unknown
            // span covers the whole window.
            var keys = usage.days.keys.filter {
                CostUsageScanner.CostUsageDayRange.isInRange(dayKey: $0, since: sinceKey, until: untilKey)
            }
            if let first = usage.codexSession?.startedAtUnixMs, let last = usage.codexSession?.latestActivityUnixMs {
                let firstKey = dayKey(first)
                let lastKey = dayKey(last)
                if firstKey <= untilKey, lastKey >= sinceKey {
                    keys.append(max(firstKey, sinceKey))
                    keys.append(min(lastKey, untilKey))
                }
            } else {
                keys.append(contentsOf: [sinceKey, untilKey])
            }
            guard let lower = keys.min(), let upper = keys.max() else { continue }
            span = (min(span?.sinceKey ?? lower, lower), max(span?.untilKey ?? upper, upper))
        }
        return span
    }

    var report: CostUsageDailyReport {
        CostUsageDailyReport(
            data: self.data.map(\.dailyReportValue),
            summary: self.summary?.dailyReportValue,
            hourly: (self.hourly ?? []).map(\.hourlyValue),
            quotaSlices: (self.quotaSlices ?? []).map(\.timedValue))
    }

    var updatedAt: Date? {
        guard self.updatedAtUnixMs > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(self.updatedAtUnixMs) / 1000)
    }

    func matches(
        scanSinceKey: String,
        scanUntilKey: String,
        timeZoneIdentifier: String,
        roots: [String: Int64]) -> Bool
    {
        guard self.timeZoneIdentifier == timeZoneIdentifier,
              self.roots == roots,
              let cachedSince = self.scanSinceKey,
              let cachedUntil = self.scanUntilKey
        else { return false }
        return scanSinceKey >= cachedSince && scanUntilKey <= cachedUntil
    }
}

extension CostUsageDailyReport.Entry {
    func preservesCodexCost(_ previousCost: Double?) -> Bool {
        let previous = previousCost ?? 0
        let current = self.costUSD ?? 0
        if current >= previous { return true }
        // Merging many sessions in a different order can change the last digits of a daily sum.
        // Cap the difference between reported subtotals at half a ledger unit.
        guard current > 0, previous.isFinite else { return false }
        let tolerance = min(previous * 1e-12, 0.5 / CostUsageScanner.costScale)
        return previous - current <= tolerance
    }
}

extension CostUsageTokenSnapshot {
    package func retainsCodexHistory(over next: Self) -> Bool {
        guard !next.historyCoverageIsEstablished, !next.hasSettledMissingParentGap else { return false }
        if self.historyCoverageIsEstablished || self.hasSettledMissingParentGap || self.historyScanIsPartial {
            return !next.historyScanIsPartial || !next.advancesCodexSubtotal(from: self)
        }
        return false
    }

    package func advancesCodexSubtotal(from previous: Self) -> Bool {
        guard self.updatedAt >= previous.updatedAt else { return false }
        let calendar = self.bucketCalendar ?? .current
        // A retained report may keep its write timestamp when the reporting day rolls over.
        let end = self.historyEndDate ?? self.updatedAt
        let order = calendar.compare(end, to: previous.historyEndDate ?? previous.updatedAt, toGranularity: .day)
        guard order != .orderedAscending else { return false }
        let rolled = order == .orderedDescending
        let prior = rolled ? CostReportingPeriod.rolling(days: self.historyDays).entries(
            previous.daily, now: end, calendar: calendar) : previous.daily
        let byDay = Dictionary(self.daily.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        var advanced = rolled || self.daily.count > prior.count
        for old in prior {
            guard let new = byDay[old.date],
                  (new.totalTokens ?? 0) >= (old.totalTokens ?? 0),
                  new.preservesCodexCost(old.costUSD) else { return false }
            if (new.totalTokens ?? 0) > (old.totalTokens ?? 0) { advanced = true }
        }
        return advanced
    }
}

struct CostUsageCodexRetryBufferPresence: Codable, Equatable, Sendable {
    var subagent = false
    var unresolvedFork = false
}

struct CostUsageFileUsage: Codable, Equatable {
    /// Which requests of a session file were counted, and which copies of them to expect.
    /// This is most of what the store knows about a file, and only a file that grew needs it.
    enum RequestLedger: Codable, Equatable {
        case loaded(CostUsageScanner.CodexRequestLedgerState)
        /// `CodexScanHistoryHydrator` loads it before the file is scanned.
        case stored
    }

    /// Increment for native parser corrections; older or absent revisions use bounded reparsing.
    /// Revision 16 keeps cached reads inside total input for bare `usage` rows.
    static let currentCodexParserRevision = 16

    var mtimeUnixMs: Int64
    var size: Int64
    var days: [String: [String: [Int]]]
    var parsedBytes: Int64?
    var lastModel: String?
    var lastTotals: CostUsageCodexTotals?
    var lastCountedTotals: CostUsageCodexTotals?
    var lastRawTotalsBaseline: CostUsageCodexTotals?
    var lastRawTotalsWatermark: CostUsageCodexTotals?
    var seenRawTotals: [CostUsageCodexTotals]?
    var hasDivergentTotals: Bool?
    var hasInterleavedTotals: Bool?
    var lastCodexTurnID: String?
    var sessionId: String?
    var forkedFromId: String?
    var forkBaselineDependencyKey: String?
    var projectPath: String?
    var canonicalProjectPath: String?
    var codexCostCacheComplete: Bool?
    var codexSession: CostUsageCodexSessionMetadata?
    var codexCostNanos: [String: [String: Int64]]?
    var codexPrioritySurchargeNanos: [String: [String: Int64]]?
    var codexStandardCostNanos: [String: [String: Int64]]?
    var codexPriorityCostNanos: [String: [String: Int64]]?
    var codexStandardTokens: [String: [String: Int]]?
    var codexPriorityTokens: [String: [String: Int]]?
    var codexTurnIDs: [String]?
    var codexWorkspaceContentFingerprint: String?
    enum RequestRows: Codable, Equatable {
        case loaded([CostUsageScanner.CodexUsageRow])
        case stored([CostUsageStoreDayAggregate], count: Int)

        var requiredRows: [CostUsageScanner.CodexUsageRow] {
            switch self {
            case let .loaded(rows): return rows
            case .stored:
                CostUsageUnloadedRequests.record()
                return []
            }
        }
    }

    var codexRequests: RequestRows?
    var storedAggregates: [CostUsageStoreDayAggregate]? {
        guard case let .stored(aggregates, _) = self.codexRequests else { return nil }
        return aggregates
    }

    mutating func loadRequests(_ rows: [CostUsageScanner.CodexUsageRow]) {
        guard let aggregates = self.storedAggregates else { return }
        self.codexRequests = .loaded(rows.isEmpty ? CostUsageStore.aggregateRows(from: aggregates) : rows)
        if self.codexTurnIDs != nil { self.codexTurnIDs = CostUsageScanner.codexTurnIDs(rows: rows) ?? [] }
    }

    var codexNextUsageRowIndex: Int?
    var codexPendingPricing: [String: CostUsageScanner.CodexPricingEvidence]?
    var codexPendingSourcePricing: [CostUsageScanner.CodexSourcePricingKey: CostUsageScanner.CodexPricingEvidence]?
    var codexPendingSourcePricingAnchor: CostUsageCodexTokenIndexAnchor?
    var codexTokenSnapshots: [CostUsageCodexTokenSnapshot]?
    var codexTokenCheckpoints: [CostUsageCodexTokenCheckpoint]?
    var codexTokenTimestampsMonotonic: Bool?
    var codexTokenIndexAnchor: CostUsageCodexTokenIndexAnchor?
    var claudeRows: [CostUsageScanner.ClaudeUsageRow]?
    var codexScanFileId: String?
    var codexScanTargetSize: Int64?
    var codexScanComplete: Bool?
    var codexJSONLResumeState: CostUsageJsonl.ResumeState?
    var codexForkAccountingState: CostUsageScanner.CodexForkAccountingState?
    var codexRequestLedger: RequestLedger?
    var codexTurnPerformance: [String: CostUsageScanner.CodexTurnPerformanceState]?
    var codexBufferedSubagentLines: [CostUsageScanner.CodexBufferedFastLine]?
    var codexBufferedUnresolvedForkLines: [CostUsageScanner.CodexBufferedFastLine]?
    /// Only the store's private read-view adapter uses presence without loading replay bodies.
    var codexReadRetryBufferPresence: CostUsageCodexRetryBufferPresence?
    var codexParserRevision: Int? = CostUsageFileUsage.currentCodexParserRevision

    var codexArchived: Bool?

    /// Reports need the turn performance of every file, so it stays outside the rest of the request ledger.
    var codexRequestLedgerState: CostUsageScanner.CodexRequestLedgerState? {
        get {
            guard case var .loaded(state) = self.codexRequestLedger else { return nil }
            state.turnPerformance = self.codexTurnPerformance
            return state
        }
        set {
            self.codexTurnPerformance = newValue?.turnPerformance
            self.codexRequestLedger = newValue.map { state in
                var state = state
                state.turnPerformance = nil
                return .loaded(state)
            }
        }
    }

    var hasCurrentCodexParser: Bool {
        self.codexArchived == true || self.codexParserRevision == Self.currentCodexParserRevision
    }

    var hasBufferedCodexSubagentLines: Bool {
        self.codexReadRetryBufferPresence?.subagent ?? (self.codexBufferedSubagentLines?.isEmpty == false)
    }

    var hasBufferedCodexUnresolvedForkLines: Bool {
        self.codexReadRetryBufferPresence?.unresolvedFork ?? (self.codexBufferedUnresolvedForkLines?.isEmpty == false)
    }

    var hasBufferedCodexForkRetryLines: Bool {
        self.hasBufferedCodexSubagentLines || self.hasBufferedCodexUnresolvedForkLines
    }

    var hasPendingCodexForkRetry: Bool {
        // A confirmed missing parent settles scheduling. Keep its buffer for dependency changes.
        self.hasBufferedCodexForkRetryLines
            && (self.forkBaselineDependencyKey == nil || !CostUsageScanner.isUnresolvedMissingParentFork(self))
    }

    var hasPendingCodexScanWork: Bool {
        // The active lookback owns archive catch-up. A paused frame outside it must not block coverage.
        (self.codexScanComplete == false && self.codexArchived != true) || self.hasPendingCodexForkRetry
    }
}

struct CostUsageCodexSessionMetadata: Codable, Equatable {
    var sessionId: String?
    var forkedFromId: String?
    var cwd: String?
    var title: String?
    var startedAtUnixMs: Int64?
    var latestActivityUnixMs: Int64?
    /// Whether the leaf `session_meta` named a ChatGPT creator account. `nil` means not yet parsed.
    var hasCreatorAccount: Bool?

    var isEmpty: Bool {
        self.sessionId == nil && self.forkedFromId == nil && self.cwd == nil && self.title == nil
            && self.startedAtUnixMs == nil && self.latestActivityUnixMs == nil && self.hasCreatorAccount == nil
    }

    func merging(_ newer: CostUsageCodexSessionMetadata) -> CostUsageCodexSessionMetadata {
        CostUsageCodexSessionMetadata(
            sessionId: newer.sessionId ?? self.sessionId,
            forkedFromId: newer.forkedFromId ?? self.forkedFromId,
            cwd: newer.cwd ?? self.cwd,
            title: newer.title ?? self.title,
            startedAtUnixMs: [self.startedAtUnixMs, newer.startedAtUnixMs].compactMap(\.self).min(),
            latestActivityUnixMs: [self.latestActivityUnixMs, newer.latestActivityUnixMs].compactMap(\.self).max(),
            hasCreatorAccount: newer.hasCreatorAccount ?? self.hasCreatorAccount)
    }
}

struct CostUsageCodexTotals: Codable, Equatable {
    var input: Int
    var cached: Int
    var output: Int
    var reasoning: Int?
}

struct CostUsageCodexTokenSnapshot: Codable, Equatable {
    var timestamp: String
    var last: CostUsageCodexTotals?
    var total: CostUsageCodexTotals?
    var endOffset: Int64?

    init(
        timestamp: String,
        last: CostUsageCodexTotals?,
        total: CostUsageCodexTotals?,
        endOffset: Int64? = nil)
    {
        self.timestamp = timestamp
        self.last = last
        self.total = total
        self.endOffset = endOffset
    }
}

struct CostUsageCodexTokenAccumulatorState: Codable, Equatable {
    var countedTotals: CostUsageCodexTotals?
    var rawTotalsBaseline: CostUsageCodexTotals?
    var sawDivergentTotals: Bool
    var rawTotalsWatermark: CostUsageCodexTotals?
    var seenRawTotals: [CostUsageCodexTotals]
    var sawInterleavedTotals: Bool
}

struct CostUsageCodexTokenCheckpoint: Codable, Equatable {
    var eventIndex: Int
    var timestamp: String
    var endOffset: Int64
    var state: CostUsageCodexTokenAccumulatorState
}

struct CostUsageCodexTokenIndexAnchor: Codable, Equatable {
    var indexedBytes: Int64
    var windowStart: Int64
    var sha256: String
}
