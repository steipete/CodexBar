import CoreFoundation
import Foundation

// swiftlint:disable:next type_body_length
enum PiSessionCostScanner {
    @TaskLocal static var sessionParseObserverForTesting: (@Sendable () -> Void)?

    struct Options {
        var piSessionsRoot: URL?
        var ompSessionsRoot: URL?
        var cacheRoot: URL?
        var calendar: Calendar
        var refreshMinIntervalSeconds: TimeInterval = 60
        var forceRescan: Bool = false
        @ProcessEnvironment var environment: [String: String]
        var workingDirectory: URL?
        var workingDirectories: [URL]
        var processContexts: [PiSessionProcessContext]

        init(
            piSessionsRoot: URL? = nil,
            ompSessionsRoot: URL? = nil,
            cacheRoot: URL? = nil,
            calendar: Calendar = .current,
            refreshMinIntervalSeconds: TimeInterval = 60,
            forceRescan: Bool = false,
            environment: [String: String] = ProcessInfo.processInfo.environment,
            workingDirectory: URL? = nil,
            workingDirectories: [URL] = [],
            processContexts: [PiSessionProcessContext] = [])
        {
            self.piSessionsRoot = piSessionsRoot
            self.ompSessionsRoot = ompSessionsRoot
            self.cacheRoot = cacheRoot
            self.calendar = calendar
            self.refreshMinIntervalSeconds = refreshMinIntervalSeconds
            self.forceRescan = forceRescan
            self.environment = environment
            self.workingDirectory = workingDirectory
            self.workingDirectories = workingDirectories
            self.processContexts = processContexts
        }
    }

    /// Session facts carried across tail parses: the first header's id and cwd, and the latest title.
    private struct SessionMetadata {
        var sessionID: String?
        var projectPath: String?
        var title: String?
        /// An OMP title line owns the title even when empty, matching the live session parser.
        var titleSlotSeen = false

        /// Returns whether `object` was a metadata record; such records carry no usage.
        mutating func apply(type: String, object: [String: Any]) -> Bool {
            switch type {
            case "session":
                self.sessionID = self.sessionID ?? PiSessionCostScanner.sessionIdentifier(from: object)
                self.projectPath = self.projectPath
                    ?? CostUsageScanner.normalizedCodexProjectPath(object["cwd"] as? String)
                if !self.titleSlotSeen, self.title == nil, let headerTitle = object["title"] as? String {
                    self.title = PiFamilySessionFileParser.sanitizedTitle(headerTitle)
                }
            case "title":
                self.titleSlotSeen = true
                self.title = (object["title"] as? String).flatMap(PiFamilySessionFileParser.sanitizedTitle)
            case "session_info":
                // The latest Pi rename wins; an empty name clears the title.
                if let name = object["name"] as? String {
                    self.title = PiFamilySessionFileParser.sanitizedTitle(name)
                }
            default:
                return false
            }
            return true
        }
    }

    private typealias SessionRoot = PiFamilySessionScanner.CostSessionRoot

    private struct AssistantIdentity {
        let provider: UsageProvider
        let modelName: String
        let pricingProvider: UsageProvider?
    }

    /// One scan looks up each model once and uses the same prices throughout.
    private struct PricingContext {
        let catalog: ModelsDevCatalog
        let customPricing: CostUsageCustomPricing
        let codex: CostUsagePricing.CodexResolver
        let claude: CostUsagePricing.ClaudeResolver
        let pricingKey: String
    }

    private struct ScanContext {
        let range: CostUsageScanner.CostUsageDayRange
        /// Files that may hold replies from this day on are read again even if they did not change.
        let rereadSince: Date?
        let ignoreUnfinishedOnReread: Bool
        let unfinishedFiles: [String: PiSessionCostCacheIO.UnfinishedFileEntry]
        let forcedReparsePaths: Set<String>
        let keepsPartialScan: Bool
        let pricingContext: PricingContext
        let checkCancellation: CostUsageScanner.CancellationCheck?
    }

    private struct ReadResult {
        let usage: PiSessionFileUsage
        let contentSHA256: String?
        let hasCrossDayDuplicateEntryID: Bool
        let scannedSinceKey: String
        let scannedUntilKey: String
        let wasAppend: Bool

        var unfinishedEntry: PiSessionCostCacheIO.UnfinishedFileEntry? {
            guard let contentSHA256 else { return nil }
            return PiSessionCostCacheIO.UnfinishedFileEntry(
                usage: self.usage,
                contentSHA256: contentSHA256,
                hasCrossDayDuplicateEntryID: self.hasCrossDayDuplicateEntryID,
                scannedSinceKey: self.hasCrossDayDuplicateEntryID ? self.scannedSinceKey : nil,
                scannedUntilKey: self.hasCrossDayDuplicateEntryID ? self.scannedUntilKey : nil)
        }

        func canReuse(for range: CostUsageScanner.CostUsageDayRange) -> Bool {
            if self.hasCrossDayDuplicateEntryID || self.wasAppend {
                return self.scannedSinceKey == range.scanSinceKey
                    && self.scannedUntilKey == range.scanUntilKey
            }
            return !self.usage.skippedDays.isReached(by: range)
        }
    }

    private struct ScanUpdates {
        var reads: [String: ReadResult] = [:]
        var reusedUnfinished: [String: PiSessionCostCacheIO.UnfinishedFileEntry] = [:]
        var invalidatedPaths: Set<String> = []

        var unfinishedEntries: [String: PiSessionCostCacheIO.UnfinishedFileEntry] {
            self.reads.compactMapValues(\.unfinishedEntry)
        }
    }

    static let costScale = 1_000_000_000.0
    /// Bump for Pi-only cost formula changes not represented by the parser or pricing fingerprints.
    private static let costFormulaVersion = 5
    static let maxLineBytes = 16 * 1024 * 1024
    private static let sessionStartFilenameRegex = try? NSRegularExpression(
        pattern: "^(\\d{4}-\\d{2}-\\d{2})T(\\d{2})-(\\d{2})-(\\d{2})-(\\d{3})Z_")

    static func loadDailyReport(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date = Date(),
        options: Options = Options()) -> CostUsageDailyReport
    {
        (
            try? self.loadDailyReportCancellable(
                provider: provider,
                since: since,
                until: until,
                now: now,
                options: options,
                checkCancellation: nil)) ?? CostUsageDailyReport(data: [], summary: nil)
    }

    struct DailyReportResult {
        let report: CostUsageDailyReport
        let isComplete: Bool
        let lastScanAt: Date?
        /// The scope represented by `report`, which may be the prior cache scope when a
        /// newly requested root set could not be inspected completely.
        let scopeFingerprint: String?
        /// Pi-only rows that partition `report`; mirror reads leave them empty.
        var projects: [CostUsageProjectBreakdown] = []
        var sessions: [CostUsageSessionBreakdown] = []
        var detailsAreComplete = false
    }

    static func loadDailyReportCancellable(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date = Date(),
        options: Options = Options(),
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> CostUsageDailyReport
    {
        try self.loadDailyReportResultCancellable(
            provider: provider,
            since: since,
            until: until,
            now: now,
            options: options,
            checkCancellation: checkCancellation).report
    }

    static func loadDailyReportResultCancellable(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date = Date(),
        options: Options = Options(),
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> DailyReportResult
    {
        // Provider-specific by design: Pi exposes native vendor mirrors and its standalone backend history.
        guard provider == .codex || provider == .claude || provider == .pi else {
            return DailyReportResult(
                report: CostUsageDailyReport(data: [], summary: nil),
                isComplete: true,
                lastScanAt: nil,
                scopeFingerprint: nil)
        }

        let range = CostUsageScanner.CostUsageDayRange(
            since: since,
            until: until,
            calendar: options.calendar)
        var cache = PiSessionCostCacheIO.load(cacheRoot: options.cacheRoot)
        if cache.timeZoneIdentifier != range.calendar.timeZone.identifier {
            cache = PiSessionCostCache()
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let refreshMs = Int64(max(0, options.refreshMinIntervalSeconds) * 1000)
        let pricingContext = self.pricingContext(now: now, cacheRoot: options.cacheRoot)
        let roots = self.defaultSessionRoots(
            options: options,
            previousSessionRootsFingerprint: cache.sessionRootsFingerprint)
        let sessionRootsFingerprint = self.sessionRootsFingerprint(roots)
        let windowExpanded = self.requestedWindowExpandsCache(range: range, cache: cache)
        let pricingChanged = cache.pricingKey != pricingContext.pricingKey
        let sessionRootsChanged = cache.sessionRootsFingerprint != sessionRootsFingerprint
        // Reuse validated reports on a debounced read. A forced reparse replaces them anyway.
        let cachedReports = pricingChanged ? nil : self.checkedReports(cache: cache, range: range)
        var reports = options.forceRescan || windowExpanded ? nil : cachedReports
        let cacheBeforeScan = cache
        let shouldRefresh = reports == nil
            || sessionRootsChanged
            || refreshMs == 0
            || cache.lastScanUnixMs == 0
            || nowMs - cache.lastScanUnixMs > refreshMs
        var scanIsComplete = roots.allSatisfy(\.resolutionIsComplete)

        var scanRange = self.keepingLongestPeriod(range, cache: cache)
        var scanUpdates = ScanUpdates()
        var savedCompleteCache = false
        var disableUnfinishedBorrowing = false

        if shouldRefresh {
            let outcome = try self.refreshAndPersist(
                roots: roots,
                range: range,
                scanRange: &scanRange,
                cache: &cache,
                cacheBeforeScan: cacheBeforeScan,
                cachedReports: cachedReports,
                updates: &scanUpdates,
                rootsAreComplete: scanIsComplete,
                sessionRootsFingerprint: sessionRootsFingerprint,
                sessionRootsChanged: sessionRootsChanged,
                pricingChanged: pricingChanged,
                pricingContext: pricingContext,
                nowMs: nowMs,
                options: options,
                checkCancellation: checkCancellation)
            scanIsComplete = outcome.isComplete
            reports = outcome.reports
            savedCompleteCache = outcome.savedCompleteCache
            disableUnfinishedBorrowing = outcome.disableUnfinishedBorrowing
        } else {
            scanIsComplete = self.cachedSourceFilesAreCurrent(cache: cache, roots: roots, calendar: options.calendar)
        }

        if reports == nil {
            cache = cacheBeforeScan
            scanIsComplete = false
            reports = self.checkedReports(cache: cache, range: range)
        }
        if shouldRefresh, !savedCompleteCache, !disableUnfinishedBorrowing {
            try checkCancellation?()
            try PiSessionCostCacheIO.updateUnfinishedFiles(
                newlyParsed: scanUpdates.unfinishedEntries,
                invalidatedPaths: scanUpdates.invalidatedPaths,
                pricingKey: pricingContext.pricingKey,
                cacheRoot: options.cacheRoot,
                calendar: range.calendar,
                fileMatchesCurrentDisk: { path, usage in
                    self.sessionFileMetadata(at: URL(fileURLWithPath: path))?.matches(usage) == true
                },
                checkCancellation: checkCancellation)
        }
        guard let reports else {
            return DailyReportResult(
                report: CostUsageDailyReport(data: [], summary: nil),
                isComplete: false,
                lastScanAt: nil,
                scopeFingerprint: nil)
        }
        // Provider-specific by design: Pi aggregates native vendor mirrors and standalone backend sessions.
        let lastScanAt = cache.lastScanUnixMs > 0
            ? Date(timeIntervalSince1970: TimeInterval(cache.lastScanUnixMs) / 1000)
            : nil
        if provider == .pi {
            let isComplete = scanIsComplete && !self.hasUnsupportedHistory(cache: cache, range: range)
            let breakdowns = try self.breakdowns(
                cache: cache,
                range: range,
                checkCancellation: checkCancellation)
            return DailyReportResult(
                report: reports.pi,
                isComplete: isComplete,
                lastScanAt: lastScanAt,
                scopeFingerprint: cache.sessionRootsFingerprint,
                projects: breakdowns?.projects ?? [],
                sessions: breakdowns?.sessions ?? [],
                // A cache with usage but no session rows cannot partition the total.
                detailsAreComplete: isComplete && breakdowns != nil
                    && (reports.pi.data.isEmpty || !cache.sessions.isEmpty))
        }
        return DailyReportResult(
            report: provider == .codex ? reports.codex : reports.claude,
            isComplete: scanIsComplete,
            lastScanAt: lastScanAt,
            scopeFingerprint: cache.sessionRootsFingerprint)
    }

    private typealias ReportsTuple = (
        codex: CostUsageDailyReport,
        claude: CostUsageDailyReport,
        pi: CostUsageDailyReport)

    private struct RefreshOutcome {
        let isComplete: Bool
        let reports: ReportsTuple?
        let savedCompleteCache: Bool
        let disableUnfinishedBorrowing: Bool
    }

    private static func revalidatePartial(
        reusedUnfinished: [String: PiSessionCostCacheIO.UnfinishedFileEntry],
        pricingKey: String,
        cacheRoot: URL?,
        calendar: Calendar,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> PiSessionCostCacheIO.RevalidationOutcome
    {
        let revalidation = PiSessionCostCacheIO.revalidateReusedUnfinished(
            reusedUnfinished: reusedUnfinished,
            pricingKey: pricingKey,
            cacheRoot: cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: { path, usage in
                self.sessionFileMetadata(at: URL(fileURLWithPath: path))?.matches(usage) == true
            },
            checkCancellation: checkCancellation)
        if revalidation == .cancelled {
            throw CancellationError()
        }
        return revalidation
    }

    private static func saveComplete(
        cache: PiSessionCostCache,
        reusedUnfinished: [String: PiSessionCostCacheIO.UnfinishedFileEntry],
        options: Options,
        calendar: Calendar,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> PiSessionCostCacheIO.CompleteSaveOutcome
    {
        let saveOutcome = PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: cache,
            reusedUnfinished: reusedUnfinished,
            pricingKey: cache.pricingKey ?? "",
            cacheRoot: options.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: { path, usage in
                self.sessionFileMetadata(at: URL(fileURLWithPath: path))?.matches(usage) == true
            },
            checkCancellation: checkCancellation)
        if saveOutcome == .cancelled {
            throw CancellationError()
        }
        return saveOutcome
    }

    // swiftlint:disable:next function_parameter_count
    private static func refreshAndPersist(
        roots: [SessionRoot],
        range: CostUsageScanner.CostUsageDayRange,
        scanRange: inout CostUsageScanner.CostUsageDayRange,
        cache: inout PiSessionCostCache,
        cacheBeforeScan: PiSessionCostCache,
        cachedReports: ReportsTuple?,
        updates: inout ScanUpdates,
        rootsAreComplete: Bool,
        sessionRootsFingerprint: String,
        sessionRootsChanged: Bool,
        pricingChanged: Bool,
        pricingContext: PricingContext,
        nowMs: Int64,
        options: Options,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> RefreshOutcome
    {
        var unfinishedFiles = PiSessionCostCacheIO.loadUnfinishedEntries(
            pricingKey: pricingContext.pricingKey,
            cacheRoot: options.cacheRoot,
            calendar: range.calendar)
        var forcedReparsePaths = Set<String>()
        var disableUnfinishedBorrowing = false
        var skipLockOnRetry = false
        let maxValidationRetries = 2

        func refreshCache() throws -> Bool {
            cache = cacheBeforeScan
            updates.reusedUnfinished.removeAll()
            return try self.scan(
                roots: roots,
                cache: &cache,
                updates: &updates,
                context: ScanContext(
                    range: scanRange,
                    rereadSince: cachedReports == nil
                        ? .distantPast
                        : options.forceRescan ? self.start(range) : nil,
                    ignoreUnfinishedOnReread: options.forceRescan,
                    unfinishedFiles: disableUnfinishedBorrowing ? [:] : unfinishedFiles,
                    forcedReparsePaths: forcedReparsePaths,
                    // Never mix roots or catalog versions after a failure.
                    keepsPartialScan: !sessionRootsChanged && !pricingChanged,
                    pricingContext: pricingContext,
                    checkCancellation: checkCancellation))
        }

        func handleRevalidationFailure(_ rejectedPaths: Set<String>) -> RefreshOutcome? {
            guard attempt < maxValidationRetries else {
                cache = cacheBeforeScan
                return RefreshOutcome(
                    isComplete: false,
                    reports: self.checkedReports(cache: cache, range: range),
                    savedCompleteCache: false,
                    disableUnfinishedBorrowing: disableUnfinishedBorrowing)
            }
            attempt += 1
            forcedReparsePaths.formUnion(rejectedPaths)
            for path in rejectedPaths {
                unfinishedFiles.removeValue(forKey: path)
            }
            return nil
        }

        func handleValidationUnavailable() -> RefreshOutcome? {
            guard attempt < maxValidationRetries else {
                cache = cacheBeforeScan
                return RefreshOutcome(
                    isComplete: false,
                    reports: self.checkedReports(cache: cache, range: range),
                    savedCompleteCache: false,
                    disableUnfinishedBorrowing: disableUnfinishedBorrowing)
            }
            attempt += 1
            forcedReparsePaths.formUnion(updates.reusedUnfinished.keys)
            disableUnfinishedBorrowing = true
            skipLockOnRetry = true
            unfinishedFiles.removeAll()
            return nil
        }

        var attempt = 0
        while true {
            var isComplete = try refreshCache()
            if !isComplete, rootsAreComplete, scanRange.scanSinceKey < range.scanSinceKey {
                // A damaged older file must not hold up a shorter period.
                scanRange = range
                isComplete = try refreshCache()
            }
            let reports = self.checkedReports(cache: cache, range: range)
            if !isComplete {
                if reports != nil,
                   !updates.reusedUnfinished.isEmpty,
                   !sessionRootsChanged,
                   !pricingChanged
                {
                    let revalidation = try self.revalidatePartial(
                        reusedUnfinished: updates.reusedUnfinished,
                        pricingKey: pricingContext.pricingKey,
                        cacheRoot: options.cacheRoot,
                        calendar: range.calendar,
                        checkCancellation: checkCancellation)
                    switch revalidation {
                    case .valid, .cancelled:
                        break
                    case let .revalidationFailed(rejectedPaths):
                        if let fallback = handleRevalidationFailure(rejectedPaths) { return fallback }
                        continue
                    case .validationUnavailable:
                        if let fallback = handleValidationUnavailable() { return fallback }
                        continue
                    }
                }
                return RefreshOutcome(
                    isComplete: false,
                    reports: reports,
                    savedCompleteCache: false,
                    disableUnfinishedBorrowing: disableUnfinishedBorrowing)
            }
            guard reports != nil else {
                return RefreshOutcome(
                    isComplete: isComplete,
                    reports: reports,
                    savedCompleteCache: false,
                    disableUnfinishedBorrowing: disableUnfinishedBorrowing)
            }

            cache.scanSinceKey = scanRange.scanSinceKey
            cache.scanUntilKey = scanRange.scanUntilKey
            cache.pricingKey = pricingContext.pricingKey
            cache.sessionRootsFingerprint = sessionRootsFingerprint
            cache.lastScanUnixMs = nowMs
            try checkCancellation?()
            if skipLockOnRetry {
                return RefreshOutcome(
                    isComplete: true,
                    reports: reports,
                    savedCompleteCache: false,
                    disableUnfinishedBorrowing: true)
            }
            let saveOutcome = try self.saveComplete(
                cache: cache,
                reusedUnfinished: updates.reusedUnfinished,
                options: options,
                calendar: range.calendar,
                checkCancellation: checkCancellation)
            switch saveOutcome {
            case .saved, .cancelled:
                return RefreshOutcome(
                    isComplete: true,
                    reports: reports,
                    savedCompleteCache: true,
                    disableUnfinishedBorrowing: disableUnfinishedBorrowing)
            case let .revalidationFailed(rejectedPaths):
                if let fallback = handleRevalidationFailure(rejectedPaths) { return fallback }
            case .validationUnavailable:
                if let fallback = handleValidationUnavailable() { return fallback }
            case .lockTimedOut:
                if !updates.reusedUnfinished.isEmpty {
                    if let fallback = handleValidationUnavailable() { return fallback }
                    continue
                }
                return RefreshOutcome(
                    isComplete: true, reports: reports, savedCompleteCache: false, disableUnfinishedBorrowing: true)
            case .writeFailed:
                return RefreshOutcome(
                    isComplete: true,
                    reports: reports,
                    savedCompleteCache: false,
                    disableUnfinishedBorrowing: disableUnfinishedBorrowing)
            }
        }
    }

    /// The menu asks for a shorter period than the spend overview, and both move on every day. The one cache they
    /// share keeps the longest period, or each would undo the other's scan.
    private static func keepingLongestPeriod(
        _ range: CostUsageScanner.CostUsageDayRange,
        cache: PiSessionCostCache) -> CostUsageScanner.CostUsageDayRange
    {
        func date(_ key: String) -> Date? {
            CostUsageLocalDay.date(fromKey: key, calendar: range.calendar)
        }
        guard let since = cache.scanSinceKey, let until = cache.scanUntilKey,
              let start = date(since), let end = date(until), let newEnd = date(max(until, range.scanUntilKey)),
              let days = range.calendar.dateComponents([.day], from: end, to: newEnd).day,
              let newStart = range.calendar.date(byAdding: .day, value: days, to: start)
        else { return range }
        return range.retainingScanWindow(
            since: CostUsageLocalDay.key(from: newStart, calendar: range.calendar), until: until)
    }

    /// Returns whether every file of the period was read.
    private static func scan(
        roots: [SessionRoot],
        cache: inout PiSessionCostCache,
        updates: inout ScanUpdates,
        context: ScanContext) throws -> Bool
    {
        try context.checkCancellation?()
        let cacheBeforeScan = cache
        var isComplete = roots.allSatisfy(\.resolutionIsComplete)
        let calendar = context.range.calendar
        var files: [URL] = []
        var seenFilePaths = Set<String>()
        // Deduplicate in root order and sort canonical paths within each root.
        for root in roots where root.resolutionIsComplete {
            let result = self.listPiSessionFiles(
                root: root,
                startCutoffLocal: self.start(context.range),
                calendar: calendar)
            isComplete = isComplete && result.isComplete
            let candidates = result.files.map(self.canonicalSessionFileURL)
                .filter { seenFilePaths.insert($0.path).inserted }
            files.append(contentsOf: candidates.sorted { $0.path < $1.path })
        }
        for file in files {
            let wasRead = try self.scanPiSessionFile(
                fileURL: file,
                cache: &cache,
                updates: &updates,
                context: context)
            isComplete = isComplete && wasRead
        }
        try context.checkCancellation?()

        guard isComplete || context.keepsPartialScan else {
            cache = cacheBeforeScan
            return false
        }
        for path in cache.files.keys where !seenFilePaths.contains(path) {
            if isComplete {
                cache.files.removeValue(forKey: path)
            } else {
                // Inaccessible roots retain their usage after visible files in deduplication order.
                files.append(URL(fileURLWithPath: path))
            }
        }
        guard try self.rebuildDailyUsage(
            cache: &cache, files: files, range: context.range, checkCancellation: context.checkCancellation)
        else {
            cache = cacheBeforeScan
            return false
        }
        return isComplete
    }

    typealias CachedDailyReportResult = DailyReportResult

    static func loadCachedDailyReportResult(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date = Date(),
        cacheRoot: URL? = nil,
        calendar: Calendar = .current,
        options: Options? = nil,
        allowEstablishedEmpty: Bool = false) -> CachedDailyReportResult?
    {
        // Provider-specific by design: cached Pi history includes native mirrors and standalone backend history.
        guard provider == .codex || provider == .claude || provider == .pi else { return nil }

        let range = CostUsageScanner.CostUsageDayRange(since: since, until: until, calendar: calendar)
        let cache = PiSessionCostCacheIO.load(cacheRoot: cacheRoot)
        guard cache.timeZoneIdentifier == range.calendar.timeZone.identifier else { return nil }
        var sourcesAreComplete = false
        if let options {
            let expectedRoots = self.defaultSessionRoots(
                options: options,
                previousSessionRootsFingerprint: cache.sessionRootsFingerprint)
            guard self.sessionRootsFingerprint(expectedRoots) == cache.sessionRootsFingerprint else { return nil }
            sourcesAreComplete = self.cachedSourceFilesAreCurrent(
                cache: cache,
                roots: expectedRoots,
                calendar: range.calendar)
        }
        guard !allowEstablishedEmpty || cache.lastScanUnixMs > 0 else { return nil }
        guard allowEstablishedEmpty || !cache.daysByProvider.isEmpty else { return nil }
        guard !self.requestedWindowExpandsCache(range: range, cache: cache) else { return nil }

        let pricingContext = self.pricingContext(now: now, cacheRoot: cacheRoot)
        guard cache.pricingKey == pricingContext.pricingKey else { return nil }
        guard let reports = self.checkedReports(cache: cache, range: range) else { return nil }
        guard provider != .pi || !self.hasUnsupportedHistory(cache: cache, range: range) else { return nil }
        // Provider-specific by design: Pi's aggregate includes Bedrock without adding it to native mirrors.
        let report = if provider == .pi {
            reports.pi
        } else {
            provider == .codex ? reports.codex : reports.claude
        }
        guard allowEstablishedEmpty || !report.data.isEmpty else { return nil }
        let lastScanAt = cache.lastScanUnixMs > 0
            ? Date(timeIntervalSince1970: TimeInterval(cache.lastScanUnixMs) / 1000)
            : nil
        return CachedDailyReportResult(
            report: report,
            isComplete: sourcesAreComplete,
            lastScanAt: lastScanAt,
            scopeFingerprint: cache.sessionRootsFingerprint)
    }

    private static func hasUnsupportedHistory(
        cache: PiSessionCostCache,
        range: CostUsageScanner.CostUsageDayRange) -> Bool
    {
        cache.files.contains { path, file in
            file.unsupportedAssistantDayKeys.contains(where: range.contains)
                || (file.hasUndatedUnsupportedAssistant && self.mayHoldReplies(
                    since: self.start(range),
                    filename: URL(fileURLWithPath: path).lastPathComponent,
                    modifiedAt: Date(timeIntervalSince1970: TimeInterval(file.mtimeUnixMs) / 1000),
                    calendar: range.calendar))
        }
    }

    private static func pricingContext(now: Date, cacheRoot: URL?) -> PricingContext {
        let modelsDevArtifact = ModelsDevCache.load(now: now, cacheRoot: cacheRoot).artifact
        let catalog = modelsDevArtifact?.catalog ?? ModelsDevCatalog(providers: [:])
        let customPricing = CostUsageCustomPricing.load()
        return PricingContext(
            catalog: catalog,
            customPricing: customPricing,
            codex: CostUsagePricing.CodexResolver(catalog: catalog),
            claude: CostUsagePricing.ClaudeResolver(catalog: catalog),
            pricingKey: CostUsagePricingKey.codex(
                modelsDevArtifact: modelsDevArtifact,
                formulaVersion: Self.costFormulaVersion,
                parserHash: CodexParserHash.value,
                modelsDevProviderIDs: CostUsagePricing.codexModelsDevProviderIDs.union(
                    Set(CostUsagePricing.claudeFirstPartyModelsDevProviderIDs + ["amazon-bedrock"])),
                customPricingFingerprint: customPricing.fingerprint))
    }

    private static func requestedWindowExpandsCache(
        range: CostUsageScanner.CostUsageDayRange,
        cache: PiSessionCostCache) -> Bool
    {
        guard let since = cache.scanSinceKey, let until = cache.scanUntilKey else { return true }
        return range.scanSinceKey < since || range.scanUntilKey > until
    }

    private static func defaultSessionRoots(
        options: Options,
        previousSessionRootsFingerprint: String?) -> [SessionRoot]
    {
        if options.piSessionsRoot != nil || options.ompSessionsRoot != nil {
            return [options.piSessionsRoot, options.ompSessionsRoot]
                .compactMap(\.self)
                .map { SessionRoot(url: $0, missingIsKnownEmpty: false) }
        }

        let resolved = PiFamilySessionScanner.costSessionRoots(
            environment: options.environment,
            baseDirectories: options.workingDirectories.isEmpty
                ? options.workingDirectory.map { [$0] }
                : options.workingDirectories,
            processContexts: options.processContexts)
        if !resolved.isEmpty {
            return self.appendingPreviousSessionRoots(resolved, fingerprint: previousSessionRootsFingerprint)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        // Provider-specific by design: Pi-family stores use the fixed .pi and .omp home directories.
        let fallbackRoots = [".pi", ".omp"].map { directory in
            SessionRoot(
                url: home
                    .appendingPathComponent(directory, isDirectory: true)
                    .appendingPathComponent("agent", isDirectory: true)
                    .appendingPathComponent("sessions", isDirectory: true),
                missingIsKnownEmpty: true)
        }
        return self.appendingPreviousSessionRoots(
            fallbackRoots,
            fingerprint: previousSessionRootsFingerprint)
    }

    private static func appendingPreviousSessionRoots(
        _ roots: [SessionRoot],
        fingerprint: String?) -> [SessionRoot]
    {
        var output = PiFamilySessionScanner.CostSessionRoots()
        for root in roots {
            output.append(root)
        }
        guard let fingerprint, !fingerprint.isEmpty else { return output.roots }
        let currentRetentionKeys = Set(roots.flatMap(\.retentionKeys))
        let hasSettingsSelector = currentRetentionKeys.contains { $0.hasPrefix("settings:") }
        for component in fingerprint.split(separator: "\u{1E}", omittingEmptySubsequences: true) {
            let fields = component.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            guard fields.count >= 4, fields[3] == "live" else { continue }
            let path = String(fields[0])
            guard !path.isEmpty, !path.hasPrefix("/.codexbar-unresolved-") else { continue }
            var retentionKey = fields.count >= 5 && !fields[4].isEmpty ? String(fields[4]) : nil
            // A selector that now resolves elsewhere replaces its prior root. Legacy fingerprints
            // without provenance cannot safely override a current settings selector either.
            if let retentionKey, currentRetentionKeys.contains(retentionKey) { continue }
            if retentionKey == nil, hasSettingsSelector { continue }
            var url = URL(fileURLWithPath: path, isDirectory: true)
            var complete = fields[2] == "resolved"
            if let key = retentionKey, key.hasPrefix("settings:") {
                switch PiFamilySessionScanner.retainedSettingsRootResolution(retentionKey: key) {
                case .removed:
                    continue
                case let .resolved(resolved, resolvedKey):
                    url = resolved
                    retentionKey = resolvedKey
                    complete = true
                case .unavailable:
                    // Keep cached history when the settings file cannot be revalidated.
                    complete = false
                }
            }
            output.append(SessionRoot(
                url: url.standardizedFileURL,
                missingIsKnownEmpty: fields[1] == "known-empty",
                resolutionIsComplete: complete,
                preserveAfterProcessExit: true,
                retentionKey: retentionKey))
        }
        return output.roots
    }

    private static func sessionRootsFingerprint(_ roots: [SessionRoot]) -> String {
        roots
            .flatMap { root in
                (root.retentionKeys.isEmpty ? [""] : root.retentionKeys.sorted()).map { retentionKey in
                    [
                        root.url.path,
                        root.missingIsKnownEmpty ? "known-empty" : "required",
                        root.resolutionIsComplete ? "resolved" : "unresolved",
                        root.preserveAfterProcessExit ? "live" : "configured",
                        retentionKey,
                    ].joined(separator: "\u{1F}")
                }
            }
            // Discovery order follows working directories and process contexts; it is not part of the scope.
            .sorted()
            .joined(separator: "\u{1E}")
    }

    /// Returns the root scope represented by a Pi scanner configuration. Cached
    /// reads use this to reject a report produced for a different live or
    /// configured project root before publishing it.
    package static func scopeFingerprint(options: Options) -> String {
        let cache = PiSessionCostCacheIO.load(cacheRoot: options.cacheRoot)
        let roots = self.defaultSessionRoots(
            options: options,
            previousSessionRootsFingerprint: cache.sessionRootsFingerprint)
        // An incomplete root resolution restores the cached report wholesale. Advertise that
        // retained scope so callers do not reject the report as belonging to a different dataset.
        if roots.contains(where: { !$0.resolutionIsComplete }),
           let cachedScope = cache.sessionRootsFingerprint,
           !cachedScope.isEmpty
        {
            return cachedScope
        }
        return self.sessionRootsFingerprint(roots)
    }

    private struct SessionFileListResult {
        let files: [URL]
        let isComplete: Bool
    }

    private struct SessionFileMetadata: Equatable {
        let fileIdentity: String
        let mtimeUnixMs: Int64
        let size: Int64

        func matches(_ cached: PiSessionFileUsage) -> Bool {
            cached.fileIdentity == self.fileIdentity &&
                cached.mtimeUnixMs == self.mtimeUnixMs &&
                cached.size == self.size &&
                cached.parsedBytes == cached.size
        }
    }

    private static func sessionFileMetadata(at url: URL) -> SessionFileMetadata? {
        let path = url.path
        guard FileManager.default.isReadableFile(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let modifiedAt = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size >= 0
        else { return nil }
        return SessionFileMetadata(
            fileIdentity: "\(device):\(inode)",
            mtimeUnixMs: Int64(modifiedAt.timeIntervalSince1970 * 1000),
            size: size)
    }

    private static func cachedSourceFilesAreCurrent(
        cache: PiSessionCostCache,
        roots: [SessionRoot],
        calendar: Calendar) -> Bool
    {
        guard !roots.isEmpty,
              roots.allSatisfy(\.resolutionIsComplete),
              cache.lastScanUnixMs > 0,
              let sinceKey = cache.scanSinceKey,
              let cutoff = CostUsageLocalDay.date(fromKey: sinceKey, calendar: calendar)
        else { return false }

        // Compare the persisted scan window, even when the caller displays a narrower period.
        var paths = Set<String>()
        for root in roots {
            let inventory = self.listPiSessionFiles(root: root, startCutoffLocal: cutoff, calendar: calendar)
            guard inventory.isComplete else { return false }
            for candidate in inventory.files {
                let url = self.canonicalSessionFileURL(candidate)
                guard paths.insert(url.path).inserted else { continue }
                guard let cached = cache.files[url.path],
                      let metadata = self.sessionFileMetadata(at: url),
                      metadata.matches(cached)
                else { return false }
            }
        }
        return paths.count == cache.files.count
    }

    private static func listPiSessionFiles(
        root sessionRoot: SessionRoot,
        startCutoffLocal: Date,
        calendar: Calendar) -> SessionFileListResult
    {
        let root = sessionRoot.url
        guard FileManager.default.fileExists(atPath: root.path) else {
            // A missing default store is a known empty store, but a missing configured root may
            // indicate an unmounted or unavailable location and must keep the scan incomplete.
            return SessionFileListResult(files: [], isComplete: sessionRoot.missingIsKnownEmpty)
        }

        let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey])
        guard rootValues?.isDirectory == true, FileManager.default.isReadableFile(atPath: root.path) else {
            return SessionFileListResult(files: [], isComplete: false)
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        var isComplete = true
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in
                isComplete = false
                return true
            })
        else {
            return SessionFileListResult(files: [], isComplete: false)
        }

        var output: [URL] = []
        while let item = enumerator.nextObject() as? URL {
            guard item.pathExtension.lowercased() == "jsonl" else { continue }
            let values: URLResourceValues
            do {
                values = try item.resourceValues(forKeys: keys)
            } catch {
                isComplete = false
                continue
            }
            guard values.isRegularFile == true else { continue }

            if self.mayHoldReplies(
                since: startCutoffLocal,
                filename: item.lastPathComponent,
                modifiedAt: values.contentModificationDate,
                calendar: calendar)
            {
                output.append(item)
            }
        }
        // The scanner sorts canonical paths after deduplication. Cache validation only needs membership.
        return SessionFileListResult(files: output, isComplete: isComplete)
    }

    private static func start(_ range: CostUsageScanner.CostUsageDayRange) -> Date {
        CostUsageLocalDay.date(fromKey: range.scanSinceKey, calendar: range.calendar) ?? .distantPast
    }

    private static func mayHoldReplies(
        since cutoff: Date,
        filename: String,
        modifiedAt: Date?,
        calendar: Calendar) -> Bool
    {
        [modifiedAt, self.parseSessionStartFromFilename(filename)].contains { date in
            date.map { self.localMidnight($0, calendar: calendar) >= cutoff } == true
        }
    }

    private static func canReuseUnfinishedEntry(
        _ entry: PiSessionCostCacheIO.UnfinishedFileEntry,
        for range: CostUsageScanner.CostUsageDayRange) -> Bool
    {
        if entry.hasCrossDayDuplicateEntryID {
            return entry.scannedSinceKey == range.scanSinceKey
                && entry.scannedUntilKey == range.scanUntilKey
        }
        return !entry.usage.skippedDays.isReached(by: range)
    }

    private static func scanPiSessionFile(
        fileURL: URL,
        cache: inout PiSessionCostCache,
        updates: inout ScanUpdates,
        context: ScanContext)
        throws -> Bool
    {
        try context.checkCancellation?()
        let path = fileURL.path
        guard let metadata = self.sessionFileMetadata(at: fileURL) else {
            if context.ignoreUnfinishedOnReread {
                updates.invalidatedPaths.insert(path)
            }
            return false
        }
        let isReread = context.rereadSince.map {
            self.mayHoldReplies(
                since: $0,
                filename: fileURL.lastPathComponent,
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(metadata.mtimeUnixMs) / 1000),
                calendar: context.range.calendar)
        } == true
        let forceReparse = context.forcedReparsePaths.contains(path)
        let readCandidate: PiSessionFileUsage? = forceReparse ? nil : updates.reads[path].flatMap {
            $0.canReuse(for: context.range) ? $0.usage : nil
        }
        let complete = isReread || forceReparse ? nil : cache.files[path]
        let completeCandidate = complete.flatMap { !$0.skippedDays.isReached(by: context.range) ? $0 : nil }
        let unfinishedEntry = (context.ignoreUnfinishedOnReread && isReread) || forceReparse
            ? nil
            : context.unfinishedFiles[path]
        let unfinishedCandidate = unfinishedEntry.flatMap {
            self.canReuseUnfinishedEntry($0, for: context.range) ? $0 : nil
        }

        if let current = readCandidate, metadata.matches(current) {
            cache.files[path] = current
            updates.reusedUnfinished.removeValue(forKey: path)
            return true
        }
        if let current = completeCandidate, metadata.matches(current) {
            let entry = unfinishedEntry.flatMap { metadata.matches($0.usage) ? $0 : nil }
            let agrees = entry.map {
                current.hasMatchingParsedContent(with: $0.usage)
                    || (!$0.hasCrossDayDuplicateEntryID
                        && (current.coversParsedContent(of: $0.usage)
                            || $0.usage.coversParsedContent(of: current)))
            } ?? true
            if agrees {
                cache.files[path] = current
                updates.reusedUnfinished.removeValue(forKey: path)
                return true
            }
            if let borrowed = unfinishedCandidate, metadata.matches(borrowed.usage) {
                cache.files[path] = borrowed.usage
                updates.reusedUnfinished[path] = borrowed
                return true
            }
            // Same-metadata conflict with an unusable unfinished entry: fall through to fresh disk parse.
        }
        if let borrowed = unfinishedCandidate, metadata.matches(borrowed.usage) {
            cache.files[path] = borrowed.usage
            updates.reusedUnfinished[path] = borrowed
            return true
        }

        let unread = PiSessionFileUsage(
            mtimeUnixMs: metadata.mtimeUnixMs,
            size: metadata.size,
            parsedBytes: 0,
            fileIdentity: metadata.fileIdentity)
        let growingCandidates = [readCandidate, completeCandidate].compactMap(\.self)
        let growing = growingCandidates.first { usage in
            usage.fileIdentity == metadata.fileIdentity &&
                !usage.requiresFullReparseOnChange &&
                metadata.size > usage.size &&
                usage.parsedBytes > 0 && usage.parsedBytes <= metadata.size
        }
        let start = growing ?? unread
        guard let parsed = try self.parsePiSessionFile(
            fileURL: fileURL, fileMetadata: metadata, continuing: start, context: context),
            self.sessionFileMetadata(at: fileURL) == metadata
        else {
            updates.reads.removeValue(forKey: path)
            updates.reusedUnfinished.removeValue(forKey: path)
            if isReread, context.ignoreUnfinishedOnReread {
                updates.invalidatedPaths.insert(path)
            }
            return false
        }
        cache.files[path] = parsed.usage
        updates.reads[path] = ReadResult(
            usage: parsed.usage,
            contentSHA256: parsed.contentSHA256,
            hasCrossDayDuplicateEntryID: parsed.hasCrossDayDuplicateEntryID,
            scannedSinceKey: context.range.scanSinceKey,
            scannedUntilKey: context.range.scanUntilKey,
            wasAppend: start.parsedBytes > 0)
        updates.reusedUnfinished.removeValue(forKey: path)
        updates.invalidatedPaths.remove(path)
        return true
    }

    private static func parsePiSessionFile(
        fileURL: URL,
        fileMetadata: SessionFileMetadata,
        continuing start: PiSessionFileUsage,
        context: ScanContext)
        throws -> (usage: PiSessionFileUsage, contentSHA256: String?, hasCrossDayDuplicateEntryID: Bool)?
    {
        self.sessionParseObserverForTesting?()
        let range = context.range
        var file = start
        file.mtimeUnixMs = fileMetadata.mtimeUnixMs
        file.size = fileMetadata.size
        guard var replies = start.replies.byEntryID() else { return nil }
        var metadata = SessionMetadata(
            sessionID: start.sessionID, projectPath: start.projectPath, title: start.title)
        var isComplete = true
        var contentHasher = start.parsedBytes == 0 ? PiSessionCostCacheIO.ParsedContentHasher() : nil
        var hasCrossDayDuplicateEntryID = false

        func add(
            provider: UsageProvider,
            dayKey: String,
            modelName: String,
            usage: PiPackedUsage,
            entryID: String?)
        {
            guard !usage.isZero else { return }
            let providerKey = provider.rawValue
            let delta = [providerKey: [dayKey: [modelName: usage]]]
            guard self.applyContributions(daysByProvider: &file.contributions, contributions: delta) else {
                isComplete = false
                return
            }

            if let entryID {
                if let previous = replies[entryID], previous.dayKey != dayKey {
                    hasCrossDayDuplicateEntryID = true
                }
                replies[entryID] = PiSessionReply(
                    providerRawValue: providerKey,
                    dayKey: dayKey,
                    modelName: modelName,
                    usage: usage)
            } else if !self.applyContributions(daysByProvider: &file.unkeyedContributions, contributions: delta) {
                isComplete = false
            }
        }

        do {
            file.parsedBytes = try CostUsageJsonl.scan(
                fileURL: fileURL,
                offset: start.parsedBytes,
                maxLineBytes: Self.maxLineBytes,
                prefixBytes: Self.maxLineBytes,
                checkCancellation: context.checkCancellation,
                onLine: { line in
                    guard !line.bytes.isEmpty else { return }
                    if line.wasTruncated {
                        // Dropping an oversized record must not advance the cache past usage we
                        // could not parse; retain the previous file snapshot and retry later.
                        isComplete = false
                        return
                    }
                    contentHasher?.update(line: line)
                    autoreleasepool {
                        guard let objectValue = try? JSONSerialization.jsonObject(with: line.bytes),
                              let object = objectValue as? [String: Any]
                        else {
                            // A terminated but malformed/non-object record means the file was not
                            // fully interpreted; keep the prior cache snapshot and retry later.
                            isComplete = false
                            return
                        }
                        guard let type = object["type"] as? String else { return }

                        if metadata.apply(type: type, object: object) { return }

                        if type == "model_change" {
                            file.lastModelContext = self.modelContext(from: object)
                            return
                        }

                        guard type == "message", let message = object["message"] as? [String: Any],
                              (message["role"] as? String) == "assistant" else { return }

                        let identity = self.resolveAssistantIdentity(
                            entry: object,
                            message: message,
                            fallback: file.lastModelContext)
                        let date = self.parseTimestampValue(message["timestamp"])
                            ?? self.parseTimestampValue(object["timestamp"])
                        let day = date.map {
                            CostUsageScanner.CostUsageDayRange.dayKey(from: $0, calendar: range.calendar)
                        }
                        if let day, !range.scans(day) {
                            file.skippedDays.skip(day, outside: range)
                            return
                        }
                        if let date {
                            let unixMs = Int64(date.timeIntervalSince1970 * 1000)
                            file.lastAssistantUnixMs = max(file.lastAssistantUnixMs ?? unixMs, unixMs)
                        }
                        if let identity, let date, let day,
                           let usage = self.extractUsage(
                               identity: identity,
                               message: message,
                               pricingDate: date,
                               pricingContext: context.pricingContext)
                        {
                            add(
                                provider: identity.provider,
                                dayKey: day,
                                modelName: identity.modelName,
                                usage: usage,
                                entryID: self.identifier(object["id"] as? String))
                            return
                        }

                        // Incomplete unsupported rows affect only standalone history; native failures
                        // must prevent cache advancement even when their date or model is unknown.
                        guard self.isUnsupportedBackend(
                            identity: identity, entry: object, message: message, fallback: file.lastModelContext)
                        else {
                            isComplete = false
                            return
                        }
                        if let day {
                            file.unsupportedAssistantDayKeys.insert(day)
                        } else {
                            file.hasUndatedUnsupportedAssistant = true
                        }
                    }
                })
            // A scan can stop at the last complete newline while an active writer leaves a
            // partial JSON object at EOF. The committed offset then trails the file size, so
            // keep the cache incomplete and retry the tail on a later refresh.
            // The caller rechecks the full identity and size after parsing.
            guard file.size == file.parsedBytes else { return nil }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }

        guard isComplete else { return nil }
        if metadata.sessionID != nil {
            // Within a session, the last reply with an entry ID replaces the earlier ones.
            file.contributions = file.unkeyedContributions
            guard replies.values.allSatisfy({ self.add($0, to: &file.contributions) }) else { return nil }
        }
        file.replies = PiSessionReplies(replies)
        file.sessionID = metadata.sessionID
        file.projectPath = metadata.projectPath
        file.title = metadata.title
        let contentSHA256 = contentHasher?.finalizeHex()
        return (file, contentSHA256, hasCrossDayDuplicateEntryID)
    }

    private static func sessionIdentifier(from object: [String: Any]) -> String? {
        self.identifier(object["id"] as? String ?? object["sessionId"] as? String ?? object["session_id"] as? String)
    }

    private static func identifier(_ value: String?) -> String? {
        let candidate = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !candidate.isEmpty, candidate.utf8.count <= 1024 else { return nil }
        return candidate
    }

    private static func rebuildDailyUsage(
        cache: inout PiSessionCostCache,
        files: [URL],
        range: CostUsageScanner.CostUsageDayRange,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> Bool
    {
        let filesPerSession = Dictionary(
            files.compactMap { cache.files[$0.path]?.sessionID }.map { ($0, 1) }, uniquingKeysWith: +)
        var seenEntriesBySessionID: [String: Set<String>] = [:]
        var days: [String: [String: [String: PiPackedUsage]]] = [:]
        var sessions: [String: PiSessionUsage] = [:]
        var newestMtimeBySessionKey: [String: Int64] = [:]
        var newestReplyBySessionKey: [String: Int64] = [:]

        for file in files {
            try checkCancellation?()
            guard let usage = cache.files[file.path] else { continue }
            // Pi names files `<timestamp>_<uuid>.jsonl`, so a stem cannot collide with a header id.
            let sessionKey = usage.sessionID ?? file.deletingPathExtension().lastPathComponent
            var session = sessions[sessionKey]
                ?? PiSessionUsage(lastActivityUnixMs: usage.mtimeUnixMs, contributions: [:])
            // Metadata follows the most recently modified copy; activity follows the newest reply.
            if usage.mtimeUnixMs > newestMtimeBySessionKey[sessionKey] ?? .min {
                newestMtimeBySessionKey[sessionKey] = usage.mtimeUnixMs
                session.projectPath = usage.projectPath
                session.projectSlug = usage.projectPath == nil ? Self.piProjectSlug(fileURL: file) : nil
                session.title = usage.title
            }
            if let reply = usage.lastAssistantUnixMs {
                newestReplyBySessionKey[sessionKey] = max(newestReplyBySessionKey[sessionKey] ?? reply, reply)
            }
            session.lastActivityUnixMs = newestReplyBySessionKey[sessionKey]
                ?? newestMtimeBySessionKey[sessionKey]
                ?? usage.mtimeUnixMs
            // Sessions receive exactly the deltas the totals receive, so they partition `days`.
            func apply(_ contributions: [String: [String: [String: PiPackedUsage]]]) -> Bool {
                self.applyContributions(daysByProvider: &days, contributions: contributions, including: range.scans)
                    && self.applyContributions(
                        daysByProvider: &session.contributions,
                        contributions: contributions,
                        including: range.scans)
            }
            defer { sessions[sessionKey] = session }
            guard let sessionID = usage.sessionID, filesPerSession[sessionID] != 1 else {
                guard apply(usage.contributions) else { return false }
                continue
            }

            guard let replies = usage.replies.byEntryID(), apply(usage.unkeyedContributions) else { return false }

            var seenEntries = seenEntriesBySessionID[sessionID] ?? []
            for (entryID, reply) in replies where range.scans(reply.dayKey) && seenEntries.insert(entryID).inserted {
                guard self.add(reply, to: &days), self.add(reply, to: &session.contributions) else { return false }
            }
            seenEntriesBySessionID[sessionID] = seenEntries
        }
        cache.daysByProvider = days
        cache.sessions = sessions
        return true
    }

    private static func modelContext(from object: [String: Any]) -> PiModelContext? {
        guard let providerText = (object["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        let rawModelName = (object["modelId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let provider = self.mappedProvider(fromPiProvider: providerText) else {
            return PiModelContext(
                providerRawValue: providerText, modelName: rawModelName, isUnsupportedBackend: true)
        }
        guard let modelName = self.normalizeModelName(rawModelName, provider: provider) else { return nil }
        return PiModelContext(providerRawValue: provider.rawValue, modelName: modelName)
    }

    private static func resolveAssistantIdentity(
        entry: [String: Any],
        message: [String: Any],
        fallback: PiModelContext?) -> AssistantIdentity?
    {
        let explicitProviderText = self.extractProviderText(entry: entry, message: message)
        let explicitProvider = explicitProviderText.flatMap(self.mappedProvider(fromPiProvider:))
        let explicitModelText = self.firstNonemptyText([
            message["model"], entry["model"], message["modelId"], entry["modelId"],
        ])

        if let backend = explicitProviderText ??
            (fallback?.isUnsupportedBackend == true ? fallback?.providerRawValue : nil),
            self.mappedProvider(fromPiProvider: backend) == nil
        {
            let model = explicitModelText ?? (fallback?.providerRawValue == backend ? fallback?.modelName : nil)
            guard !backend.isEmpty, let model, !model.isEmpty else { return nil }
            return AssistantIdentity(provider: .pi, modelName: "\(backend)/\(model)", pricingProvider: nil)
        }

        guard let provider = explicitProvider ?? fallback.flatMap({ UsageProvider(rawValue: $0.providerRawValue) }),
              let rawModel = explicitModelText ?? fallback.flatMap({
                  !$0.isUnsupportedBackend && $0.providerRawValue == provider.rawValue ? $0.modelName : nil
              }),
              let model = self.normalizeModelName(rawModel, provider: provider)
        else { return nil }
        return AssistantIdentity(provider: provider, modelName: model, pricingProvider: provider)
    }

    private static func isUnsupportedBackend(
        identity: AssistantIdentity?,
        entry: [String: Any],
        message: [String: Any],
        fallback: PiModelContext?) -> Bool
    {
        if let identity {
            identity.pricingProvider == nil
        } else if let explicit = self.extractProviderText(entry: entry, message: message) {
            self.mappedProvider(fromPiProvider: explicit) == nil
        } else {
            fallback?.isUnsupportedBackend == true
        }
    }

    private static func extractProviderText(entry: [String: Any], message: [String: Any]) -> String? {
        self.firstNonemptyText([message["provider"], entry["provider"]])
    }

    private static func firstNonemptyText(_ values: [Any?]) -> String? {
        for value in values {
            if let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private static func normalizeModelName(_ raw: String, provider: UsageProvider) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Provider-specific by design: Pi model IDs require the vendor-specific Codex/Claude pricing normalizers.
        return switch provider {
        case .codex:
            CostUsagePricing.normalizeCodexModel(trimmed)
        case .claude:
            CostUsagePricing.normalizeClaudeModel(trimmed)
        default:
            trimmed
        }
    }

    private static func parseTimestampValue(_ value: Any?) -> Date? {
        let raw: Double
        switch value {
        case let number as NSNumber:
            // JSON booleans bridge to NSNumber on Darwin; they are not timestamps.
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            raw = number.doubleValue
        case let string as String:
            guard let numeric = Double(string) else { return CostUsageScanner.dateFromTimestamp(string) }
            raw = numeric
        default:
            return nil
        }
        guard raw.isFinite else { return nil }
        return Date(timeIntervalSince1970: raw > 1_000_000_000_000 ? raw / 1000 : raw)
    }

    private static func extractUsage(
        identity: AssistantIdentity,
        message: [String: Any],
        pricingDate: Date,
        pricingContext: PricingContext) -> PiPackedUsage?
    {
        guard let usage = message["usage"] as? [String: Any] else { return nil }
        var hasCounter = false
        // First present spelling wins, including malformed values rejected by the shared reader.
        func read(_ keys: [String], fallback: Any? = nil) -> Int? {
            for key in keys {
                if let value = usage[key] {
                    hasCounter = true
                    return Self.readNonNegativeInt(value)
                }
            }
            if fallback != nil { hasCounter = true }
            return Self.readNonNegativeInt(fallback)
        }
        let input = read(["input", "inputTokens", "input_tokens", "promptTokens", "prompt_tokens"])
        let cacheRead = read([
            "cacheRead",
            "cacheReadTokens",
            "cache_read",
            "cache_read_tokens",
            "cacheReadInputTokens",
            "cache_read_input_tokens",
        ])
        let cacheWrite = read([
            "cacheWrite",
            "cacheWriteTokens",
            "cache_write",
            "cache_write_tokens",
            "cacheCreationTokens",
            "cache_creation_tokens",
            "cacheCreationInputTokens",
            "cache_creation_input_tokens",
        ])
        let cttl = usage["cttl"] as? [String: Any]
        let cacheWrite1h = read(
            ["cacheWrite1h", "cache_write_1h"],
            fallback: cttl?["ephemeral1h"] ?? cttl?["ephemeral_1h"])
        let output = read(["output", "outputTokens", "output_tokens", "completionTokens", "completion_tokens"])
        let directTotal = read(["totalTokens", "total_tokens", "tokenCount", "token_count", "tokens"])
        guard hasCounter, let input, let cacheRead, let cacheWrite, let cacheWrite1h,
              cacheWrite1h <= cacheWrite, let output, let directTotal,
              let derivedTotal = CheckedSum.integers([input, cacheRead, cacheWrite, output])
        else { return nil }
        let totalTokens = max(directTotal, derivedTotal)

        var rawUsage = PiPackedUsage(
            inputTokens: input,
            cacheReadTokens: cacheRead,
            cacheWriteTokens: cacheWrite,
            outputTokens: output,
            totalTokens: totalTokens)
        let costUSD = totalTokens == derivedTotal ? self.computedCostUSD(
            identity: identity,
            usage: rawUsage,
            cacheWrite1h: cacheWrite1h,
            pricingDate: pricingDate,
            pricingContext: pricingContext) : nil
        let costNanos = costUSD.flatMap { value -> Int64? in
            guard value.isFinite, value >= 0 else { return nil }
            return Int64(exactly: (value * self.costScale).rounded())
        }

        rawUsage.costNanos = costNanos ?? 0
        rawUsage.costSampleCount = costNanos == nil ? 0 : 1
        rawUsage.usageSampleCount = 1
        return rawUsage
    }

    private static func computedCostUSD(
        identity: AssistantIdentity,
        usage: PiPackedUsage,
        cacheWrite1h: Int,
        pricingDate: Date,
        pricingContext: PricingContext) -> Double?
    {
        // Unknown backends contribute standalone tokens without borrowing another provider's prices.
        guard let provider = identity.pricingProvider else { return nil }
        let modelName = identity.modelName
        // Provider-specific by design: Pi delegates disjoint token costs to the shared tariff calculators.
        switch provider {
        case .codex:
            // Pi records input, cache reads, and cache writes as disjoint counts. Codex pricing
            // expects cached/write tokens to be subsets of total input, so reconstruct that total
            // here and pass writes separately (1.25x input for GPT-5.6 when rates are known).
            return CostUsagePricing.codexCostUSD(
                model: modelName,
                inputTokens: usage.inputTokens + usage.cacheReadTokens + usage.cacheWriteTokens,
                cachedInputTokens: usage.cacheReadTokens,
                outputTokens: usage.outputTokens,
                cacheWriteInputTokens: usage.cacheWriteTokens,
                pricingDate: pricingDate,
                modelsDevCatalog: pricingContext.catalog,
                customPricing: pricingContext.customPricing,
                pricingResolver: pricingContext.codex)
        // Provider-specific by design: Claude uses its own first-party input/cache/output tariff.
        case .claude:
            return pricingContext.claude.costUSD(
                model: modelName,
                inputTokens: usage.inputTokens,
                cacheReadInputTokens: usage.cacheReadTokens,
                cacheCreationInputTokens: usage.cacheWriteTokens,
                cacheCreationInputTokens1h: cacheWrite1h,
                outputTokens: usage.outputTokens,
                pricingDate: pricingDate)
        // Provider-specific by design: Bedrock stays in Pi and must match its full regional catalog ID.
        case .pi:
            guard let pricing = pricingContext.catalog.pricing(
                providerID: "amazon-bedrock", modelID: modelName, exactModelID: true)?.pricing
            else { return nil }
            return CostUsagePricing.claudeCostUSD(
                pricing: pricing,
                tokens: .init(
                    input: usage.inputTokens,
                    cacheRead: usage.cacheReadTokens,
                    cacheCreation: usage.cacheWriteTokens,
                    cacheCreation1h: cacheWrite1h,
                    output: usage.outputTokens))
        default:
            return nil
        }
    }

    private static func readNonNegativeInt(_ value: Any?) -> Int? {
        guard let value else { return 0 }
        let text: String
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            text = number.stringValue
        } else if let string = value as? String {
            text = string
        } else {
            return nil
        }
        if let integer = Int(text) { return integer >= 0 ? integer : nil }
        guard let numeric = Double(text), numeric.isFinite, numeric >= 0 else { return nil }
        return Int(exactly: numeric.rounded())
    }
}

extension PiSessionCostScanner {
    private static func mappedProvider(fromPiProvider provider: String) -> UsageProvider? {
        // Provider-specific by design: Pi keeps native mirrors separate from Bedrock-only history.
        switch provider.lowercased() {
        case "openai-codex":
            .codex
        case "anthropic":
            .claude
        case "amazon-bedrock":
            .pi
        default:
            nil
        }
    }

    private static func parseSessionStartFromFilename(_ filename: String) -> Date? {
        guard let regex = self.sessionStartFilenameRegex else { return nil }
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        guard let match = regex.firstMatch(in: filename, range: range), (1...5).allSatisfy({ Range(
            match.range(at: $0),
            in: filename) != nil }) else { return nil }
        let date = String(filename[Range(match.range(at: 1), in: filename)!])
        let hour = String(filename[Range(match.range(at: 2), in: filename)!])
        let minute = String(filename[Range(match.range(at: 3), in: filename)!])
        let second = String(filename[Range(match.range(at: 4), in: filename)!])
        let millis = String(filename[Range(match.range(at: 5), in: filename)!])
        return CostUsageScanner.dateFromTimestamp("\(date)T\(hour):\(minute):\(second).\(millis)Z")
    }

    private static func localMidnight(_ date: Date, calendar: Calendar) -> Date {
        let calendar = CostUsageScanner.CostUsageDayRange.localGregorianCalendar(matching: calendar)
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return calendar.date(from: components) ?? date
    }

    private static func canonicalSessionFileURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }
}
