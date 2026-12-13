// swiftlint:disable file_length
import Foundation

public enum CostUsageError: LocalizedError, Sendable {
    case unsupportedProvider(UsageProvider)
    case timedOut(seconds: Int)
    case cursorPaginationIncomplete(expected: Int?, received: Int)
    case cursorPaginationInconsistent(expected: Int, received: Int)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedProvider(provider):
            return "Cost summary is not supported for \(provider.rawValue)."
        case let .timedOut(seconds):
            if seconds >= 60, seconds % 60 == 0 {
                return "Cost refresh timed out after \(seconds / 60)m."
            }
            return "Cost refresh timed out after \(seconds)s."
        case let .cursorPaginationIncomplete(expected, received):
            if let expected {
                return "Grok Build cost refresh was incomplete (received \(received) of \(expected) events)."
            }
            return "Grok Build cost refresh reached its pagination safety limit after \(received) events."
        case let .cursorPaginationInconsistent(expected, received):
            return "Grok Build cost pagination was inconsistent (expected \(expected), received \(received) events)."
        }
    }
}

// swiftlint:disable:next type_body_length
public struct CostUsageFetcher: Sendable {
    private static let codexAutomaticScanDurationPerRefresh: TimeInterval = 2

    package static func piRootScope(environment: [String: String]) async throws -> String {
        let contexts = await LocalAgentSessionScanner().piSessionProcessContexts(environment: environment)
        return try await CostUsageScanExecutor.run { checkCancellation in
            try checkCancellation()
            return PiSessionCostScanner.scopeFingerprint(
                options: PiSessionCostScanner.Options(
                    environment: environment,
                    processContexts: contexts))
        }
    }

    package struct CachedCodexTokenSnapshotResult: Sendable {
        package let snapshot: CostUsageTokenSnapshot
        package var accounting: PiSnapshotAccounting?
        package let lastRefreshAt: Date?
        package let staleSnapshotUpdatedAt: Date?
    }

    package struct CodexScanCatchUpStatus: Sendable, Equatable {
        package let pending: Bool
        package let progressKey: String
        package let processedBytes: Int64
        package let totalBytes: Int64
        package let completedFiles: Int
        package let totalFiles: Int
        package let staleSnapshotUpdatedAt: Date?
        package var completionIsConfirmed: Bool
        package var yieldedBeforeFileAttempt: Bool

        var historyCoverageIsEstablished: Bool {
            !self.pending && self.progressKey != "scope-mismatch"
        }

        package init(
            pending: Bool,
            progressKey: String,
            processedBytes: Int64 = 0,
            totalBytes: Int64 = 0,
            completedFiles: Int = 0,
            totalFiles: Int = 0,
            staleSnapshotUpdatedAt: Date? = nil,
            completionIsConfirmed: Bool = false,
            yieldedBeforeFileAttempt: Bool = false)
        {
            self.pending = pending
            self.progressKey = progressKey
            self.processedBytes = max(0, processedBytes)
            self.totalBytes = max(0, totalBytes)
            self.completedFiles = max(0, completedFiles)
            self.totalFiles = max(0, totalFiles)
            self.staleSnapshotUpdatedAt = staleSnapshotUpdatedAt
            self.completionIsConfirmed = completionIsConfirmed
            self.yieldedBeforeFileAttempt = yieldedBeforeFileAttempt
        }
    }

    private let scannerOptions: CostUsageScanner.Options?

    public init(cacheRoot: URL? = nil, calendar: Calendar? = nil) {
        self.scannerOptions = cacheRoot == nil && calendar == nil
            ? nil : CostUsageScanner.Options(cacheRoot: cacheRoot, calendar: calendar ?? .current)
    }

    init(scannerOptions: CostUsageScanner.Options) {
        self.scannerOptions = scannerOptions
    }

    public func loadCachedCodexTokenSnapshot(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        calendar: Calendar? = nil) async -> CostUsageTokenSnapshot?
    {
        await Self.loadCachedCodexTokenSnapshot(
            now: now,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            scannerOptions: self.scannerOptions(calendar: calendar))
    }

    package func loadCachedCodexTokenActivity(
        now: Date = Date(),
        codexHomePath: String? = nil,
        maximumDays: Int = 365,
        calendar: Calendar? = nil) async -> CostUsageTokenActivityCache?
    {
        await Self.loadCachedCodexTokenActivity(
            now: now,
            codexHomePath: codexHomePath,
            maximumDays: maximumDays,
            scannerOptions: self.scannerOptions(calendar: calendar))
    }

    package func loadCachedCodexTokenSnapshotResult(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        includePiSessions: Bool = true,
        includeOpenCodeLocalHistory: Bool = false,
        calendar: Calendar? = nil,
        requireCompleteHistory: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment) async -> CachedCodexTokenSnapshotResult?
    {
        await Self.loadCachedCodexTokenSnapshotResult(
            now: now,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            allowScopedCodexHome: requireCompleteHistory,
            includePiSessions: includePiSessions,
            requireCompleteHistory: requireCompleteHistory,
            scannerOptions: self.scannerOptions(
                calendar: calendar,
                includeOpenCodeLocalHistory: includeOpenCodeLocalHistory),
            environment: environment)
    }

    package func loadCachedCodexTokenSnapshotForScopedHome(
        now: Date = Date(),
        codexHomePath: String,
        historyDays: Int = 30,
        includePiSessions: Bool = false,
        includeProjectAndSessionBreakdowns: Bool = false,
        calendar: Calendar? = nil) async -> CostUsageTokenSnapshot?
    {
        await Self.loadCachedCodexTokenSnapshot(
            now: now,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            allowScopedCodexHome: true,
            includePiSessions: includePiSessions,
            includeProjectAndSessionBreakdowns: includeProjectAndSessionBreakdowns,
            scannerOptions: self.scannerOptions(calendar: calendar))
    }

    public func loadCachedCodexLocalProjectUsageSnapshot(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        hidePersonalInfo: Bool) async -> CodexLocalProjectUsageSnapshot?
    {
        await Self.loadCachedCodexLocalProjectUsageSnapshot(
            now: now,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            hidePersonalInfo: hidePersonalInfo,
            scannerOptions: self.scannerOptions)
    }

    public func loadCodexLocalProjectUsageSnapshot(
        now: Date = Date(),
        forceRefresh: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        hidePersonalInfo: Bool,
        progress: (@Sendable (CodexLocalProjectUsageIndexProgress) -> Void)? = nil)
        async throws -> CodexLocalProjectUsageSnapshot
    {
        try await Self.loadCodexLocalProjectUsageSnapshot(
            now: now,
            forceRefresh: forceRefresh,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            hidePersonalInfo: hidePersonalInfo,
            progress: progress,
            scannerOptions: self.scannerOptions)
    }

    public func clearCachedCodexLocalProjectUsageSnapshot(codexHomePath: String? = nil) async {
        await Self.clearCachedCodexLocalProjectUsageSnapshot(
            codexHomePath: codexHomePath,
            scannerOptions: self.scannerOptions)
    }

    public func loadTokenSnapshot(
        provider: UsageProvider,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        antigravityAdditionalProfileHomes: [String] = [],
        now: Date = Date(),
        forceRefresh: Bool = false,
        allowVertexClaudeFallback: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        cursorCookieHeaderOverride: String? = nil,
        allowPricingRefresh: Bool = true,
        refreshPricingInBackground: Bool = true,
        includePiSessions: Bool = true,
        piWorkingDirectories: [URL] = [],
        piSessionProcessContexts: [PiSessionProcessContext] = [],
        bypassScannerDebounce: Bool = false,
        calendar: Calendar? = nil) async throws -> CostUsageTokenSnapshot
    {
        try await Self.loadTokenSnapshot(
            provider: provider,
            environment: environment,
            antigravityAdditionalProfileHomes: antigravityAdditionalProfileHomes,
            now: now,
            forceRefresh: forceRefresh,
            allowVertexClaudeFallback: allowVertexClaudeFallback,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            cursorCookieHeaderOverride: cursorCookieHeaderOverride,
            allowPricingRefresh: allowPricingRefresh,
            refreshPricingInBackground: refreshPricingInBackground,
            includePiSessions: includePiSessions,
            bypassScannerDebounce: bypassScannerDebounce,
            piWorkingDirectories: piWorkingDirectories,
            piSessionProcessContexts: piSessionProcessContexts,
            scannerOptions: self.scannerOptions(calendar: calendar))
    }

    package func loadTokenResult(
        provider: UsageProvider,
        claudeConfigDirectory: String? = nil,
        claudeCostDeclarations: [ClaudeCostDeclaration] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        antigravityAdditionalProfileHomes: [String] = [],
        now: Date = Date(),
        forceRefresh: Bool = false,
        allowVertexClaudeFallback: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        cursorCookieHeaderOverride: String? = nil,
        allowPricingRefresh: Bool = true,
        refreshPricingInBackground: Bool = true,
        includePiSessions: Bool = true,
        includeOpenCodeLocalHistory: Bool = false,
        piWorkingDirectories: [URL] = [],
        piSessionProcessContexts: [PiSessionProcessContext] = [],
        bypassScannerDebounce: Bool,
        calendar: Calendar? = nil,
        reportContext: CostUsageReportContext = .regular) async throws -> CostUsageTokenResult
    {
        var options = self.scannerOptions(calendar: calendar, includeOpenCodeLocalHistory: includeOpenCodeLocalHistory)
        // Provider-specific by design: Claude account claims partition only the existing combined transcript scan.
        if provider == .claude, claudeConfigDirectory == nil, !claudeCostDeclarations.isEmpty {
            options = options ?? CostUsageScanner.Options()
            options?.claudeCostDeclarations = claudeCostDeclarations
        }
        // Provider-specific by design: explicit account roots never include ambient or swap history.
        if provider == .claude, let claudeConfigDirectory {
            let roots = ClaudeConfigPaths.costProjectsRoots(
                accountConfigDirectory: claudeConfigDirectory, environment: environment)
            guard let root = roots.first, FileManager.default.isReadableFile(atPath: root.path) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            options = options ?? CostUsageScanner.Options()
            options?.claudeProjectsRoots = roots
        }
        return try await Self.loadTokenResult(
            provider: provider,
            environment: environment,
            antigravityAdditionalProfileHomes: antigravityAdditionalProfileHomes,
            now: now,
            forceRefresh: forceRefresh,
            allowVertexClaudeFallback: allowVertexClaudeFallback,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            cursorCookieHeaderOverride: cursorCookieHeaderOverride,
            allowPricingRefresh: allowPricingRefresh,
            refreshPricingInBackground: refreshPricingInBackground,
            includePiSessions: includePiSessions,
            bypassScannerDebounce: bypassScannerDebounce,
            piWorkingDirectories: piWorkingDirectories,
            piSessionProcessContexts: piSessionProcessContexts,
            scannerOptions: options,
            reportContext: reportContext)
    }

    @available(*, deprecated, message: "Codex token-cost scans are uncapped; this limit is ignored.")
    public func loadTokenSnapshot(
        provider: UsageProvider,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        forceRefresh: Bool = false,
        allowVertexClaudeFallback: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        allowPricingRefresh: Bool = true,
        refreshPricingInBackground: Bool = true,
        automaticCodexScanByteLimit _: Int64?) async throws -> CostUsageTokenSnapshot
    {
        try await self.loadTokenSnapshot(
            provider: provider,
            environment: environment,
            now: now,
            forceRefresh: forceRefresh,
            allowVertexClaudeFallback: allowVertexClaudeFallback,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            allowPricingRefresh: allowPricingRefresh,
            refreshPricingInBackground: refreshPricingInBackground)
    }

    private func scannerOptions(
        calendar: Calendar?, includeOpenCodeLocalHistory: Bool = false) -> CostUsageScanner.Options?
    {
        guard calendar != nil || self.scannerOptions != nil || includeOpenCodeLocalHistory else { return nil }
        var options = self.scannerOptions ?? CostUsageScanner.Options()
        options.includeOpenCodeLocalHistory = includeOpenCodeLocalHistory
        if let calendar {
            options.calendar = calendar
        }
        return options
    }

    package func codexScanCatchUpStatus(
        codexHomePath: String? = nil,
        calendar: Calendar? = nil,
        historyDays: Int? = nil,
        now: Date = Date(),
        includeOpenCodeLocalHistory: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment) async -> CodexScanCatchUpStatus
    {
        // Provider-specific by design: Codex exposes bounded background catch-up for its incremental JSONL scanner.
        let options = Self.resolvedScannerOptions(
            self.scannerOptions(calendar: calendar, includeOpenCodeLocalHistory: includeOpenCodeLocalHistory),
            provider: .codex,
            codexHomePath: codexHomePath)
        return await (try? CostUsageScanExecutor.run { checkCancellation in
            try checkCancellation()
            return Self.codexScanCatchUpStatus(
                options: options, historyDays: historyDays, now: now, environment: environment)
        }) ?? CodexScanCatchUpStatus(pending: false, progressKey: "unavailable")
    }

    package func advanceCodexScanCatchUp(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        scanDurationPerRefresh: TimeInterval? = nil,
        calendar: Calendar? = nil,
        includeOpenCodeLocalHistory: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment)
        async throws -> CostUsageScanExecutor.TimedResult<CodexScanCatchUpStatus>
    {
        var options = Self.resolvedScannerOptions(
            self.scannerOptions(calendar: calendar, includeOpenCodeLocalHistory: includeOpenCodeLocalHistory),
            provider: .codex, // Provider-specific by design: this catch-up operation is owned by Codex's ledger.
            codexHomePath: codexHomePath)
        options.forceRescan = false
        options.refreshMinIntervalSeconds = 0
        let clampedHistoryDays = max(1, historyDays)
        options.maxCodexScanDurationPerRefresh =
            scanDurationPerRefresh ?? Self.codexAutomaticScanDurationPerRefresh
        let since = CostReportingPeriod.rolling(days: clampedHistoryDays)
            .bounds(now: now, calendar: options.calendar).lowerBound
        let scanOptions = options
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: now, calendar: options.calendar)
        let scope = OpenCodeLocalHistoryAdapter.readScope(options: options, environment: environment, range: range)
        let sourceStart = Date()
        let sourceRefreshSucceeded = try await OpenCodeLocalHistoryAdapter.refresh(
            scope: scope, cacheRoot: options.cacheRoot, calendar: options.calendar)
        let sourceDuration = scope == nil ? 0 : Date().timeIntervalSince(sourceStart)
        // Provider-specific by design: this catch-up step advances only the Codex incremental scanner.
        let result = try await CostUsageScanExecutor.runTimed { checkCancellation in
            var options = scanOptions
            let yieldedBeforeAttempt = CostUsageScanExecutor.LockedState(false)
            options.codexScanDidYieldBeforeFileAttempt = { value in yieldedBeforeAttempt.withLock { $0 = value } }
            _ = try CostUsageScanner.loadDailyReportCancellable(
                provider: .codex,
                since: since,
                until: now,
                now: now,
                options: options,
                checkCancellation: checkCancellation)
            try checkCancellation()
            var status = Self.codexScanCatchUpStatus(
                options: options, historyDays: historyDays, now: now, environment: environment)
            status.completionIsConfirmed = status.completionIsConfirmed && sourceRefreshSucceeded
            status.yieldedBeforeFileAttempt = yieldedBeforeAttempt.withLock { $0 }
            return status
        }
        return .init(value: result.value, activeDuration: result.activeDuration + sourceDuration)
    }

    private static func codexScanCatchUpStatus(
        options: CostUsageScanner.Options,
        historyDays: Int? = nil,
        now: Date = Date(),
        environment: [String: String] = ProcessInfo.processInfo.environment) -> CodexScanCatchUpStatus
    {
        let roots = CostUsageScanner.codexSessionsRoots(options: options)
        let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: options)
        let requiredRange = historyDays.map { days in
            CostUsageScanner.CostUsageDayRange(
                since: CostReportingPeriod.rolling(days: max(1, days))
                    .bounds(now: now, calendar: options.calendar).lowerBound,
                until: now,
                calendar: options.calendar)
        }
        let sourceScope = OpenCodeLocalHistoryAdapter.readScope(
            options: options, environment: environment, range: requiredRange)
        let view = CostUsageStoreAccess.readView(
            cacheRoot: options.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: options),
            calendar: options.calendar,
            purpose: .status,
            sourceScope: sourceScope)
        return view.catchUpStatus(roots: roots, rootsFingerprint: rootsFingerprint, requiredRange: requiredRange)
    }

    private static let establishedEmptyCodexDailyReport = CostUsageDailyReport(data: [], summary: nil)

    private static func resolvedScannerOptions(
        _ override: CostUsageScanner.Options?,
        provider: UsageProvider,
        codexHomePath: String?) -> CostUsageScanner.Options
    {
        var options = override ?? CostUsageScanner.Options()
        // Provider-specific by design: Codex managed profiles relocate sessions and archived_sessions roots.
        if provider == .codex,
           let codexHomePath = codexHomePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !codexHomePath.isEmpty
        {
            options.codexSessionsRoot = URL(fileURLWithPath: codexHomePath, isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
        }
        return options
    }

    static func loadTokenSnapshot(
        provider: UsageProvider,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        antigravityAdditionalProfileHomes: [String] = [],
        now: Date = Date(),
        forceRefresh: Bool = false,
        allowVertexClaudeFallback: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        cursorCookieHeaderOverride: String? = nil,
        allowPricingRefresh: Bool = true,
        refreshPricingInBackground: Bool = true,
        includePiSessions: Bool = true,
        bypassScannerDebounce: Bool = false,
        piWorkingDirectories: [URL] = [],
        piSessionProcessContexts: [PiSessionProcessContext] = [],
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil,
        piScannerOptions overridePiScannerOptions: PiSessionCostScanner
            .Options? = nil,
        modelsDevClient: ModelsDevClient = ModelsDevClient(),
        retryUnknownPricing: Bool = true) async throws -> CostUsageTokenSnapshot
    {
        try await self.loadTokenResult(
            provider: provider,
            environment: environment,
            antigravityAdditionalProfileHomes: antigravityAdditionalProfileHomes,
            now: now,
            forceRefresh: forceRefresh,
            allowVertexClaudeFallback: allowVertexClaudeFallback,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            cursorCookieHeaderOverride: cursorCookieHeaderOverride,
            allowPricingRefresh: allowPricingRefresh,
            refreshPricingInBackground: refreshPricingInBackground,
            includePiSessions: includePiSessions,
            bypassScannerDebounce: bypassScannerDebounce,
            piWorkingDirectories: piWorkingDirectories,
            piSessionProcessContexts: piSessionProcessContexts,
            scannerOptions: overrideScannerOptions,
            piScannerOptions: overridePiScannerOptions,
            modelsDevClient: modelsDevClient,
            retryUnknownPricing: retryUnknownPricing).snapshot
    }

    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func loadTokenResult(
        provider: UsageProvider,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        antigravityAdditionalProfileHomes: [String] = [],
        now: Date = Date(),
        forceRefresh: Bool = false,
        allowVertexClaudeFallback: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        cursorCookieHeaderOverride: String? = nil,
        allowPricingRefresh: Bool = true,
        refreshPricingInBackground: Bool = true,
        includePiSessions: Bool = true,
        bypassScannerDebounce: Bool = false,
        piWorkingDirectories: [URL] = [],
        piSessionProcessContexts: [PiSessionProcessContext] = [],
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil,
        piScannerOptions overridePiScannerOptions: PiSessionCostScanner
            .Options? = nil,
        modelsDevClient: ModelsDevClient = ModelsDevClient(),
        retryUnknownPricing: Bool = true,
        reportContext: CostUsageReportContext? = nil) async throws -> CostUsageTokenResult
    {
        guard self.supportsTokenSnapshot(provider) else {
            throw CostUsageError.unsupportedProvider(provider)
        }

        let clampedHistoryDays = max(1, historyDays)

        var remoteSnapshot: CostUsageTokenSnapshot?
        var remoteError: Error?
        do {
            // Provider-specific by design: Bedrock uses AWS billing while Cursor uses its macOS dashboard session.
            let calendar = overrideScannerOptions?.calendar ?? .current
            let since = CostReportingPeriod.rolling(days: clampedHistoryDays).bounds(now: now, calendar: calendar)
                .lowerBound
            if provider == .bedrock {
                let daily = try await Self.loadBedrockDailyReport(
                    environment: environment,
                    since: since,
                    until: now,
                    forceRefresh: forceRefresh)
                remoteSnapshot = Self.tokenSnapshot(
                    from: CostUsageDailyReport(
                        data: CostReportingPeriod.rolling(days: clampedHistoryDays)
                            .entries(daily.report.data, now: now, calendar: calendar),
                        summary: nil),
                    now: now,
                    historyDays: clampedHistoryDays,
                    useCurrentLocalDayForSession: false,
                    calendar: calendar,
                    historyCoverageIsEstablished: CostUsageLocalDay.key(from: now, calendar: calendar)
                        <= CostUsageLocalDay.key(
                            from: now, calendar: CostUsageBucketTimeZone.calendar(identifier: "UTC")),
                    costProvenance: .vendorMetered,
                    updatedAt: daily.updatedAt)
            }

            #if os(macOS)
            // Provider-specific by design: Cursor retries failed web cost queries against local cache history.
            if provider == .cursor {
                remoteSnapshot = try await self.loadCursorTokenSnapshot(
                    now: now,
                    since: since,
                    historyDays: clampedHistoryDays,
                    calendar: calendar,
                    cookieHeaderOverride: cursorCookieHeaderOverride)
            }
            #endif
        } catch {
            // Local caches cannot establish the identity of an explicitly selected credential.
            if provider != .cursor || cursorCookieHeaderOverride != nil {
                throw error
            }
            remoteError = error
        }
        if let remoteSnapshot {
            return CostUsageTokenResult(snapshot: remoteSnapshot)
        }

        // Provider-specific by design: Cursor and Antigravity local readers backfill providers without remote history.
        let fallbackOptions = Self.resolvedScannerOptions(
            overrideScannerOptions,
            provider: provider,
            codexHomePath: codexHomePath)
        let fallbackCalendar = fallbackOptions.calendar
        if provider == .cursor {
            if let local = await self.loadCursorLocalSnapshot(
                now: now, historyDays: clampedHistoryDays, calendar: fallbackCalendar)
            {
                return CostUsageTokenResult(snapshot: local)
            }
            if let remoteError {
                throw remoteError
            }
            return CostUsageTokenResult(snapshot: Self.unavailableLocalSnapshot(
                now: now,
                historyDays: clampedHistoryDays,
                calendar: fallbackCalendar))
        }
        // Provider-specific by design: Antigravity uses recognized local stores without generic pricing or cache scans.
        if provider == .antigravity {
            let pricing = AntigravityPricingOptions(
                cacheRoot: overrideScannerOptions?.cacheRoot,
                refresh: PricingRefreshOptions(
                    provider: .antigravity,
                    isAllowed: allowPricingRefresh,
                    retryUnknown: retryUnknownPricing,
                    inBackground: refreshPricingInBackground || !forceRefresh),
                client: modelsDevClient)
            if let local = try await self.loadPricedAntigravityLocalSnapshot(
                context: .init(environment: environment, additionalProfileHomes: antigravityAdditionalProfileHomes),
                now: now,
                historyDays: clampedHistoryDays,
                calendar: fallbackCalendar,
                pricing: pricing)
            {
                return CostUsageTokenResult(snapshot: local)
            }
            if let remoteError {
                throw remoteError
            }
            return CostUsageTokenResult(snapshot: Self.unavailableLocalSnapshot(
                now: now,
                historyDays: clampedHistoryDays,
                calendar: fallbackCalendar))
        }
        // OpenCode Go shares the app's device-local reader and recorded-cost projection.
        if provider == .opencodego {
            let home = environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            return try await CostUsageScanExecutor.run { _ in
                do {
                    let usage = try OpenCodeGoLocalUsageReader(homeDirectory: home).fetch(
                        now: now, historyDays: clampedHistoryDays, calendar: fallbackCalendar)
                    return CostUsageTokenResult(snapshot: usage.toCostUsageTokenSnapshot(
                        historyDays: clampedHistoryDays, calendar: fallbackCalendar))
                } catch OpenCodeGoLocalUsageError.notDetected {
                    // Remote quota tracking does not require a local OpenCode install.
                    return CostUsageTokenResult(snapshot: Self.unavailableLocalSnapshot(
                        now: now,
                        historyDays: clampedHistoryDays,
                        calendar: fallbackCalendar))
                }
            }
        }
        // Provider-specific by design: Muse and Pi use independent local-history readers.
        if provider == .muse {
            return try await CostUsageTokenResult(snapshot: Self.loadMuseLocalSnapshot(
                environment: environment,
                now: now,
                historyDays: clampedHistoryDays,
                options: fallbackOptions))
        }
        if let remoteError {
            throw remoteError
        }

        // Provider-specific by design: Pi has an independent aggregate token-cost history over its local JSONL logs.
        if provider == .pi {
            var piOptionsOnly = overridePiScannerOptions ?? PiSessionCostScanner.Options()
            if piOptionsOnly.cacheRoot == nil {
                piOptionsOnly.cacheRoot = overrideScannerOptions?.cacheRoot
            }
            if piOptionsOnly.piSessionsRoot == nil, piOptionsOnly.ompSessionsRoot == nil {
                piOptionsOnly.environment = environment
            }
            // Provider-specific by design: Pi scans receive live process project roots for project-level settings.
            if piOptionsOnly.workingDirectories.isEmpty, !piWorkingDirectories.isEmpty {
                piOptionsOnly.workingDirectories = piWorkingDirectories
            }
            if piOptionsOnly.processContexts.isEmpty, !piSessionProcessContexts.isEmpty {
                piOptionsOnly.processContexts = piSessionProcessContexts
            }
            if overrideScannerOptions != nil {
                piOptionsOnly.calendar = Self.resolvedScannerOptions(
                    overrideScannerOptions,
                    provider: .pi,
                    codexHomePath: codexHomePath).calendar
            }
            if forceRefresh || bypassScannerDebounce {
                piOptionsOnly.refreshMinIntervalSeconds = 0
            }
            piOptionsOnly.forceRescan = piOptionsOnly.forceRescan || forceRefresh
            let piOptions = piOptionsOnly
            let piSince = piOptionsOnly.calendar.date(byAdding: .day, value: -(clampedHistoryDays - 1), to: now) ?? now
            await Self.refreshPricingIfAllowed(
                options: PricingRefreshOptions(
                    provider: .claude,
                    isAllowed: allowPricingRefresh,
                    retryUnknown: retryUnknownPricing,
                    inBackground: refreshPricingInBackground),
                now: now,
                cacheRoot: piOptionsOnly.cacheRoot,
                client: modelsDevClient)
            let piScanResult: PiSessionCostScanner.DailyReportResult = try await CostUsageScanExecutor
                .run { checkCancellation in
                    try PiSessionCostScanner.loadDailyReportResultCancellable(
                        // Provider-specific by design: this call reads Pi's local aggregate session ledger.
                        provider: .pi,
                        since: piSince,
                        until: now,
                        now: now,
                        options: piOptions,
                        checkCancellation: checkCancellation)
                }
            let piDaily = piScanResult.report
            if allowPricingRefresh, retryUnknownPricing {
                var didRefresh = false
                // Provider-specific by design: Pi model names reuse the Codex and Claude pricing catalogs.
                for pricingProvider in [UsageProvider.codex, UsageProvider.claude] {
                    if let request = Self.unknownPricingRefreshRequest(
                        provider: pricingProvider,
                        daily: piDaily,
                        now: now,
                        cacheRoot: piOptionsOnly.cacheRoot,
                        client: modelsDevClient),
                        await Self.refreshUnknownPricingIfNeeded(request, inBackground: refreshPricingInBackground)
                    {
                        didRefresh = true
                    }
                }
                if didRefresh, !refreshPricingInBackground {
                    return try await self.loadTokenResult(
                        provider: provider,
                        environment: environment,
                        now: now,
                        forceRefresh: forceRefresh,
                        allowVertexClaudeFallback: allowVertexClaudeFallback,
                        codexHomePath: codexHomePath,
                        historyDays: historyDays,
                        cursorCookieHeaderOverride: cursorCookieHeaderOverride,
                        allowPricingRefresh: allowPricingRefresh,
                        refreshPricingInBackground: false,
                        includePiSessions: includePiSessions,
                        piWorkingDirectories: piWorkingDirectories,
                        piSessionProcessContexts: piSessionProcessContexts,
                        scannerOptions: overrideScannerOptions,
                        piScannerOptions: piOptionsOnly,
                        modelsDevClient: modelsDevClient,
                        retryUnknownPricing: false,
                        reportContext: reportContext)
                }
            }
            let snapshot = Self.tokenSnapshot(
                from: piDaily,
                now: now,
                historyDays: clampedHistoryDays,
                calendar: piOptionsOnly.calendar,
                historyCoverageIsEstablished: piScanResult.isComplete,
                costProvenance: .listPriceEstimate,
                projects: piScanResult.projects,
                sessions: piScanResult.sessions,
                detailsAreComplete: piScanResult.detailsAreComplete,
                // An incomplete Pi scan may be serving a retained cache report. Keep its
                // original scan time so stale usage is not presented as freshly read.
                updatedAt: piScanResult.isComplete ? now : piScanResult.lastScanAt ?? now)
            return CostUsageTokenResult(
                snapshot: snapshot,
                accounting: piScanResult.scopeFingerprint.map { .piOnly(scope: $0) })
        }

        var options = Self.resolvedScannerOptions(
            overrideScannerOptions,
            provider: provider,
            codexHomePath: codexHomePath)
        // Rolling window is inclusive, so a 30-day display starts 29 days before `now`.
        let since = options.calendar.date(byAdding: .day, value: -(clampedHistoryDays - 1), to: now) ?? now
        let scopedCodexHomePath = codexHomePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Provider-specific by design: scoped Codex homes exclude ambient Pi sessions from managed-profile totals.
        let shouldMergePiUsage = provider != .codex || scopedCodexHomePath?.isEmpty != false
        await Self.refreshPricingIfAllowed(
            options: PricingRefreshOptions(
                provider: provider,
                isAllowed: allowPricingRefresh,
                retryUnknown: retryUnknownPricing,
                inBackground: refreshPricingInBackground),
            now: now,
            cacheRoot: options.cacheRoot,
            client: modelsDevClient)

        Self.configureScannerRefresh(
            &options,
            provider: provider,
            allowVertexClaudeFallback: allowVertexClaudeFallback,
            forceRefresh: forceRefresh,
            bypassScannerDebounce: bypassScannerDebounce)
        var resolvedPiOptions = overridePiScannerOptions ?? PiSessionCostScanner.Options()
        if resolvedPiOptions.cacheRoot == nil {
            resolvedPiOptions.cacheRoot = options.cacheRoot
        }
        if resolvedPiOptions.piSessionsRoot == nil, resolvedPiOptions.ompSessionsRoot == nil {
            resolvedPiOptions.environment = environment
        }
        if resolvedPiOptions.workingDirectories.isEmpty, !piWorkingDirectories.isEmpty {
            resolvedPiOptions.workingDirectories = piWorkingDirectories
        }
        if resolvedPiOptions.processContexts.isEmpty, !piSessionProcessContexts.isEmpty {
            resolvedPiOptions.processContexts = piSessionProcessContexts
        }
        resolvedPiOptions.calendar = options.calendar
        if forceRefresh || bypassScannerDebounce {
            resolvedPiOptions.refreshMinIntervalSeconds = 0
        }
        resolvedPiOptions.forceRescan = resolvedPiOptions.forceRescan || forceRefresh
        let piOptions = resolvedPiOptions

        let scanOptions = options
        let localScanOptions = LocalTokenScanOptions(
            allowVertexClaudeFallback: allowVertexClaudeFallback,
            includePiSessions: includePiSessions,
            shouldMergePiUsage: shouldMergePiUsage,
            scanOptions: scanOptions,
            environment: environment,
            piOptions: piOptions,
            reportContext: reportContext)
        let scanResult = try await Self.loadLocalTokenScanResult(
            provider: provider,
            since: since,
            now: now,
            options: localScanOptions)

        if allowPricingRefresh,
           retryUnknownPricing,
           let request = Self.unknownPricingRefreshRequest(
               provider: provider,
               daily: scanResult.inclusive.daily,
               now: now,
               cacheRoot: options.cacheRoot,
               client: modelsDevClient),
           await Self.refreshUnknownPricingIfNeeded(request, inBackground: refreshPricingInBackground)
        {
            return try await self.loadTokenResult(
                provider: provider,
                environment: environment,
                now: now,
                forceRefresh: forceRefresh,
                allowVertexClaudeFallback: allowVertexClaudeFallback,
                codexHomePath: codexHomePath,
                historyDays: historyDays,
                cursorCookieHeaderOverride: cursorCookieHeaderOverride,
                allowPricingRefresh: allowPricingRefresh,
                refreshPricingInBackground: false,
                includePiSessions: includePiSessions,
                piWorkingDirectories: piWorkingDirectories,
                piSessionProcessContexts: piSessionProcessContexts,
                scannerOptions: options,
                piScannerOptions: piOptions,
                modelsDevClient: modelsDevClient,
                retryUnknownPricing: false,
                reportContext: reportContext)
        }

        let snapshot = Self.tokenSnapshot(
            from: scanResult.inclusive.daily,
            now: now,
            historyDays: clampedHistoryDays,
            calendar: scanOptions.calendar,
            historyCoverageIsEstablished: scanResult.inclusive.historyCoverageIsEstablished,
            historyScanIsPartial: scanResult.inclusive.historyScanIsPartial,
            hasSettledMissingParentGap: scanResult.inclusive.hasSettledMissingParentGap,
            costProvenance: .listPriceEstimate,
            projects: scanResult.inclusive.projects,
            sessions: scanResult.inclusive.sessions,
            detailsAreComplete: scanResult.inclusive.detailsAreComplete,
            updatedAt: scanResult.inclusive.staleSnapshotUpdatedAt)
        // Provider-specific by design: native projections exist for the two transcript families.
        let accounting: PiSnapshotAccounting? = if let scope = scanResult.piScope {
            .includesPi(scope: scope, native: Self.tokenSnapshot(
                from: scanResult.native.daily,
                now: now,
                historyDays: clampedHistoryDays,
                calendar: scanOptions.calendar,
                historyCoverageIsEstablished: scanResult.native.historyCoverageIsEstablished,
                historyScanIsPartial: scanResult.native.historyScanIsPartial,
                hasSettledMissingParentGap: scanResult.native.hasSettledMissingParentGap,
                costProvenance: .listPriceEstimate,
                projects: scanResult.native.projects,
                sessions: scanResult.native.sessions,
                detailsAreComplete: scanResult.native.detailsAreComplete,
                updatedAt: scanResult.native.staleSnapshotUpdatedAt))
        } else if provider == .codex || provider == .claude {
            .nativeOnly
        } else {
            nil
        }
        return CostUsageTokenResult(snapshot: snapshot, accounting: accounting)
    }

    private struct LocalTokenScanReport: Sendable {
        let daily: CostUsageDailyReport
        let projects: [CostUsageProjectBreakdown]
        let sessions: [CostUsageSessionBreakdown]
        let staleSnapshotUpdatedAt: Date?
        let historyCoverageIsEstablished: Bool
        let historyScanIsPartial: Bool
        /// The only gap is a settled missing-parent fork; see `CostUsageTokenSnapshot.hasSettledMissingParentGap`.
        let hasSettledMissingParentGap: Bool
        let detailsAreComplete: Bool
    }

    private struct LocalTokenScanResult: Sendable {
        let inclusive: LocalTokenScanReport
        let native: LocalTokenScanReport
        let piScope: String?
    }

    private struct LocalTokenScanOptions: Sendable {
        let allowVertexClaudeFallback: Bool
        let includePiSessions: Bool
        let shouldMergePiUsage: Bool
        let scanOptions: CostUsageScanner.Options
        @ProcessEnvironment private(set) var environment: [String: String]
        let piOptions: PiSessionCostScanner.Options
        let reportContext: CostUsageReportContext?
    }

    private static func unavailableLocalSnapshot(
        now: Date,
        historyDays: Int,
        calendar: Calendar) -> CostUsageTokenSnapshot
    {
        self.tokenSnapshot(
            from: CostUsageDailyReport(data: [], summary: nil),
            now: now,
            historyDays: historyDays,
            calendar: calendar,
            historyCoverageIsEstablished: false)
    }

    // swiftlint:disable:next function_body_length
    private static func loadLocalTokenScanResult(
        provider: UsageProvider,
        since: Date,
        now: Date,
        options: LocalTokenScanOptions) async throws -> LocalTokenScanResult
    {
        try Task.checkCancellation()
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: now, calendar: options.scanOptions.calendar)
        // Provider-specific by design: OpenCode is an opt-in source of the ambient Codex ledger only.
        let sourceScope = provider == .codex ? OpenCodeLocalHistoryAdapter.readScope(
            options: options.scanOptions,
            environment: options.environment,
            reportContext: options.reportContext,
            range: range) : nil
        let sourceRefreshSucceeded = try await OpenCodeLocalHistoryAdapter.refresh(
            scope: sourceScope, cacheRoot: options.scanOptions.cacheRoot, calendar: options.scanOptions.calendar)

        // Provider-specific by design: Codex and Claude own project/session attribution and optional Pi merge
        // state, while Claude/Vertex share the transcript scanner with mutually exclusive filters.
        // These synchronous scans can run for minutes on large archives. The dedicated queue keeps
        // them off the cooperative pool and bridges task cancellation into scanner-level checks.
        return try await CostUsageScanExecutor.run { checkCancellation in
            var projects: [CostUsageProjectBreakdown] = []
            var sessions: [CostUsageSessionBreakdown] = []
            var daily: CostUsageDailyReport
            if provider == .claude {
                let claude = try CostUsageScanner.loadClaudeReportProjectionsCancellable(
                    since: since,
                    until: now,
                    now: now,
                    options: options.scanOptions,
                    reportContext: options.reportContext,
                    checkCancellation: checkCancellation)
                daily = claude.daily
                projects = claude.projects
                sessions = claude.sessions
            } else {
                daily = try CostUsageScanner.loadDailyReportCancellable(
                    provider: provider,
                    since: since,
                    until: now,
                    now: now,
                    options: options.scanOptions,
                    reportContext: options.reportContext,
                    checkCancellation: checkCancellation)
            }
            try checkCancellation()

            if provider == .vertexai,
               !options.allowVertexClaudeFallback,
               options.scanOptions.claudeLogProviderFilter == .vertexAIOnly,
               daily.data.isEmpty
            {
                var fallback = options.scanOptions
                fallback.claudeLogProviderFilter = .all
                daily = try CostUsageScanner.loadDailyReportCancellable(
                    provider: provider,
                    since: since,
                    until: now,
                    now: now,
                    options: fallback,
                    reportContext: options.reportContext,
                    checkCancellation: checkCancellation)
                try checkCancellation()
            }

            var piScanIsComplete = true
            var staleSnapshotUpdatedAt: Date?
            var detailsAreComplete = true
            var historyCoverageIsEstablished = provider != .codex
            var historyScanIsPartial = false
            var hasSettledMissingParentGap = false
            if provider == .codex {
                let roots = CostUsageScanner.codexSessionsRoots(options: options.scanOptions)
                let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: options.scanOptions)
                let range = CostUsageScanner.CostUsageDayRange(
                    since: since, until: now, calendar: options.scanOptions.calendar)
                let view = Self.codexReportView(options: options.scanOptions, range: range, sourceScope: sourceScope)
                let coverage = view.historyCoverage(
                    range: range,
                    rootsFingerprint: rootsFingerprint)
                historyCoverageIsEstablished = coverage == .established && sourceRefreshSucceeded
                historyScanIsPartial = coverage == .settledMissingParent && sourceRefreshSucceeded
                // The covered report and the pending refresh have separate completion state.
                hasSettledMissingParentGap = historyScanIsPartial
                // A settled gap's projects and sessions carry the fork as unmetered coverage, so they are final too.
                detailsAreComplete = (historyCoverageIsEstablished || historyScanIsPartial) &&
                    (view.days.isEmpty || view.projectMetadataVersion == CostUsageScanner.codexProjectMetadataVersion)
                if !historyCoverageIsEstablished, !historyScanIsPartial,
                   let previous = view.previousReport(range: range, rootsFingerprint: rootsFingerprint)
                {
                    staleSnapshotUpdatedAt = previous.updatedAt
                    daily = view.mergingSource(into: previous.report(in: range), range: range)
                    // A report captured with a missing-parent gap stays a lower bound when it is reused.
                    historyScanIsPartial = previous.hasMissingParentGap(
                        sinceKey: range.sinceKey,
                        untilKey: range.untilKey)
                    hasSettledMissingParentGap = historyScanIsPartial && sourceRefreshSucceeded
                        && view.sourceHistoryCovers(range)
                } else {
                    let reports = view.reports(range: range, cacheRoot: options.scanOptions.cacheRoot, roots: roots)
                    daily = reports.daily
                    (projects, sessions) = Self.codexBreakdownsWithMetadata(
                        reports.sessions,
                        projects: reports.projects,
                        projectSessionIDs: view.projectSessionIDs(range: range),
                        sessionsRoot: roots.first,
                        environment: options.environment)
                }
            }
            let native = LocalTokenScanReport(
                daily: daily,
                projects: projects,
                sessions: sessions,
                staleSnapshotUpdatedAt: staleSnapshotUpdatedAt,
                historyCoverageIsEstablished: historyCoverageIsEstablished,
                historyScanIsPartial: historyScanIsPartial,
                hasSettledMissingParentGap: hasSettledMissingParentGap,
                detailsAreComplete: detailsAreComplete)
            var piScope: String?
            if options.includePiSessions,
               provider == .claude || (provider == .codex && options.shouldMergePiUsage)
            {
                let piScanResult = try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: provider,
                    since: since,
                    until: now,
                    now: now,
                    options: options.piOptions,
                    checkCancellation: checkCancellation)
                try checkCancellation()
                piScanIsComplete = piScanResult.isComplete
                if !piScanResult.isComplete,
                   let piLastScanAt = piScanResult.lastScanAt
                {
                    staleSnapshotUpdatedAt = [staleSnapshotUpdatedAt, piLastScanAt]
                        .compactMap(\.self)
                        .min()
                }
                // Provider-specific by design: only the Codex and Claude local ledgers attribute native rows to
                // projects, so Pi rows join them as one unknown project and sessions stay native-only.
                if provider == .codex || provider == .claude {
                    if let project = Self.unknownProjectBreakdown(from: piScanResult.report) {
                        projects.append(project)
                        sessions = []
                    }
                }
                // The scanner can restore a previous cache scope after an incomplete root
                // transition; carry the scope that the returned report actually represents.
                piScope = piScanResult.scopeFingerprint
                // Provider-specific by design: Pi has no Claude directory owner and stays in Unassigned.
                let piDaily = provider == .claude ? CostUsageScanner.claudeUnassignedReport(
                    piScanResult.report,
                    declarations: options.scanOptions.claudeCostDeclarations,
                    scannedRoots: CostUsageScanner.defaultClaudeProjectsRoots(options: options.scanOptions))
                    : piScanResult.report
                daily = CostUsageDailyReport.merged(
                    [daily, piDaily],
                    calendar: options.scanOptions.calendar)
            }
            if provider == .codex || provider == .claude {
                projects = Self.mergedProjectBreakdowns(projects)
            }
            return LocalTokenScanResult(
                inclusive: LocalTokenScanReport(
                    daily: daily,
                    projects: projects,
                    sessions: sessions,
                    staleSnapshotUpdatedAt: staleSnapshotUpdatedAt,
                    historyCoverageIsEstablished: native.historyCoverageIsEstablished && piScanIsComplete,
                    historyScanIsPartial: native.historyScanIsPartial
                        || (native.historyCoverageIsEstablished && !piScanIsComplete),
                    // Unfinished Pi history is not final, so it cannot count as a settled gap.
                    hasSettledMissingParentGap: native.hasSettledMissingParentGap && piScanIsComplete,
                    detailsAreComplete: native.detailsAreComplete && piScanIsComplete && piScope == nil),
                native: native,
                piScope: piScope)
        }
    }

    /// Refresh presentation metadata once per database, without changing the cached accounting.
    static func codexBreakdownsWithMetadata(
        _ sessions: [CostUsageSessionBreakdown],
        projects: [CostUsageProjectBreakdown] = [],
        projectSessionIDs: [String: Set<String>] = [:],
        sessionsRoot: URL?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        projectMetadataLookup: (URL, Set<String>, Set<String>) -> CodexThreadMetadataReader.ProjectMetadata = {
            CodexThreadMetadataReader(databaseURL: $0).projectMetadata(for: $1, sessionIDs: $2)
        }) -> (projects: [CostUsageProjectBreakdown], sessions: [CostUsageSessionBreakdown])
    {
        var result = (projects: projects, sessions: sessions)
        guard !projects.isEmpty || !sessions.isEmpty,
              let sessionsRoot, sessionsRoot.lastPathComponent == "sessions"
        else { return result }
        let home = sessionsRoot.deletingLastPathComponent()
        let projectlessMetadata = CodexProjectlessWorkspaceMetadata.load(codexHomeDirectory: home)
        var databasesByWorkingDirectory: [String?: URL] = [:]
        var databasesBySQLiteHome: [URL: URL] = [:]
        func database(for workingDirectory: String?) -> URL {
            if let database = databasesByWorkingDirectory[workingDirectory] { return database }
            let sqliteHome = CodexThreadMetadataReader.sqliteHomeDirectory(
                codexHomeDirectory: home,
                environment: environment,
                resolvedWorkingDirectory: workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let database = databasesBySQLiteHome[sqliteHome] ?? CodexThreadMetadataReader.databaseURL(
                sqliteHomeDirectory: sqliteHome, fileManager: fileManager)
            databasesBySQLiteHome[sqliteHome] = database
            databasesByWorkingDirectory[workingDirectory] = database
            return database
        }
        var pathsByDatabase: [URL: Set<String>] = [:]
        var memberIDsByDatabase: [URL: Set<String>] = [:]
        let projectLookups = projects.map { project in
            // A canonical project may combine worktrees with different relative SQLite homes.
            project.sources.compactMap { source -> (database: URL, path: String)? in
                guard let path = source.path else { return nil }
                let database = database(for: path)
                pathsByDatabase[database, default: []].insert(path)
                memberIDsByDatabase[database, default: []].formUnion(projectSessionIDs[path] ?? [])
                return (database, path)
            }
        }
        let sessionGroups = Dictionary(grouping: sessions.indices) { index in
            let session = sessions[index]
            let database = database(for: session.workingDirectory)
            pathsByDatabase[database, default: []].formUnion(session.workingDirectory.map { [$0] } ?? [])
            memberIDsByDatabase[database, default: []].insert(session.sessionID)
            return database
        }
        let metadataByDatabase = Dictionary(uniqueKeysWithValues: pathsByDatabase.map { database, paths in
            let candidates = (memberIDsByDatabase[database] ?? []).intersection(projectlessMetadata?.threadIDs ?? [])
            return (database, projectMetadataLookup(database, paths, candidates))
        })
        var assignedSessionIDs: Set<String> = []
        for metadata in metadataByDatabase.values {
            assignedSessionIDs.formUnion(metadata.assignedSessionIDs)
            for path in metadata.ownedPaths {
                assignedSessionIDs.formUnion(projectSessionIDs[path] ?? [])
            }
        }
        for index in projects.indices {
            let lookups = projectLookups[index]
            guard !lookups.isEmpty, lookups.count == projects[index].sources.count else { continue }
            let names = lookups.compactMap { metadataByDatabase[$0.database]?.names[$0.path] }
            guard names.count == lookups.count, Set(names).count == 1,
                  let name = names.first else { continue }
            result.projects[index].name = name
        }
        let indexedNames = CodexThreadMetadataReader.indexedThreadNames(
            codexHomeDirectory: home, sessionIDs: Set(sessions.map(\.sessionID)))
        for (database, indices) in sessionGroups {
            let metadata = CodexThreadMetadataReader(databaseURL: database).metadata(
                for: Set(indices.map { sessions[$0].sessionID }), indexedNames: indexedNames)
            for index in indices {
                let session = sessions[index]
                if let title = metadata[session.sessionID]?.title {
                    result.sessions[index] = session.withTitle(title)
                }
                if let path = session.workingDirectory {
                    if let name = metadataByDatabase[database]?.names[path] {
                        result.sessions[index].projectName = name
                    }
                    if metadataByDatabase[database]?.ownedPaths.contains(path) == true {
                        assignedSessionIDs.insert(session.sessionID)
                    }
                }
            }
        }
        return Self.codexBreakdownsWithProjectlessMetadata(
            projects: result.projects,
            sessions: result.sessions,
            projectSessionIDs: projectSessionIDs,
            metadata: projectlessMetadata,
            assignedSessionIDs: assignedSessionIDs)
    }

    private static func codexReportView(
        options: CostUsageScanner.Options,
        range: CostUsageScanner.CostUsageDayRange,
        sourceScope: OpenCodeLocalHistoryAdapter.ReadScope? = nil,
        requireCompleteHistory: Bool = false) -> CostUsageStoreReadView
    {
        let roots = CostUsageScanner.codexSessionsRoots(options: options)
        let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: options)
        return CostUsageStoreAccess.reportView(
            cacheRoot: options.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: options),
            request: CodexReportViewRequest(
                calendar: options.calendar,
                roots: roots,
                range: range,
                rootsFingerprint: rootsFingerprint,
                sourceScope: sourceScope,
                requireCompleteHistory: requireCompleteHistory))
    }

    private struct PricingRefreshOptions: Sendable {
        let provider: UsageProvider
        let isAllowed: Bool
        let retryUnknown: Bool
        let inBackground: Bool
    }

    private struct AntigravityPricingOptions {
        let cacheRoot: URL?
        let refresh: PricingRefreshOptions
        let client: ModelsDevClient
    }

    private static func refreshPricingIfAllowed(
        options: PricingRefreshOptions,
        now: Date,
        cacheRoot: URL?,
        client: ModelsDevClient) async
    {
        guard options.isAllowed,
              options.retryUnknown,
              options.provider == .codex || options.provider == .claude || options.provider == .antigravity
        else { return }

        if options.inBackground {
            Task.detached(priority: .utility) {
                await ModelsDevPricingPipeline.refreshIfNeeded(now: now, cacheRoot: cacheRoot, client: client)
            }
        } else {
            await ModelsDevPricingPipeline.refreshIfNeeded(now: now, cacheRoot: cacheRoot, client: client)
        }
    }

    private static func loadPricedAntigravityLocalSnapshot(
        context: AntigravityLocalReader.Context,
        now: Date,
        historyDays: Int,
        calendar: Calendar,
        pricing: AntigravityPricingOptions) async throws -> CostUsageTokenSnapshot?
    {
        let snapshot = try await self.loadAntigravityLocalSnapshot(
            context: context,
            now: now,
            historyDays: historyDays,
            calendar: calendar,
            pricingCacheRoot: pricing.cacheRoot)
        // Provider-specific by design: Antigravity returns before the shared scan path, so it is the
        // one provider that has to request its own unknown-model pricing refresh; without it a
        // newly released model stays unpriced forever.
        guard let snapshot, !snapshot.daily.isEmpty,
              pricing.refresh.isAllowed,
              pricing.refresh.retryUnknown
        else { return snapshot }
        guard let request = Self.unknownPricingRefreshRequest(
            provider: .antigravity,
            daily: CostUsageDailyReport(data: snapshot.daily, summary: nil),
            now: now,
            cacheRoot: pricing.cacheRoot,
            client: pricing.client)
        else {
            await self.refreshPricingIfAllowed(
                options: PricingRefreshOptions(
                    provider: pricing.refresh.provider, isAllowed: true, retryUnknown: true, inBackground: true),
                now: now,
                cacheRoot: pricing.cacheRoot,
                client: pricing.client)
            return snapshot
        }
        guard await Self.refreshUnknownPricingIfNeeded(request, inBackground: pricing.refresh.inBackground)
        else { return snapshot }
        let repriced = try await self.loadAntigravityLocalSnapshot(
            context: context,
            now: now,
            historyDays: historyDays,
            calendar: calendar,
            pricingCacheRoot: pricing.cacheRoot)
        // A pricing download must not replace a complete scan with history truncated in the meantime.
        guard let repriced, snapshot.historyScanIsPartial || !repriced.historyScanIsPartial else { return snapshot }
        return repriced
    }

    private struct UnknownPricingRefreshRequest: Sendable {
        let targets: Set<ModelsDevPricingTarget>
        let now: Date
        let cacheRoot: URL?
        let client: ModelsDevClient
    }

    private static func unknownPricingRefreshRequest(
        provider: UsageProvider,
        daily: CostUsageDailyReport,
        now: Date,
        cacheRoot: URL?,
        client: ModelsDevClient) -> UnknownPricingRefreshRequest?
    {
        guard provider == .codex || provider == .claude || provider == .antigravity else { return nil }
        var targets = Set<ModelsDevPricingTarget>()
        for entry in daily.data {
            for breakdown in entry.modelBreakdowns ?? [] {
                guard breakdown.costUSD == nil else { continue }
                let pricingTargets: [(providerID: String, modelID: String)]
                if provider == .antigravity {
                    pricingTargets = AntigravityLocalReader.pricingRefreshTargets(for: breakdown.modelName)
                } else if provider == .codex {
                    guard OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: breakdown.modelName),
                          !CostUsagePricing.isCodexUnattributedModel(breakdown.modelName) else { continue }
                    pricingTargets = CostUsagePricing.codexModelsDevPricingTargets(for: breakdown.modelName)
                } else {
                    pricingTargets = CostUsagePricing.claudeModelsDevPricingTargets(for: breakdown.modelName)
                }
                for target in pricingTargets {
                    targets.insert(ModelsDevPricingTarget(providerID: target.providerID, modelID: target.modelID))
                }
            }
        }
        guard !targets.isEmpty else { return nil }

        return UnknownPricingRefreshRequest(
            targets: targets,
            now: now,
            cacheRoot: cacheRoot,
            client: client)
    }

    private static func refreshUnknownPricingIfNeeded(
        _ request: UnknownPricingRefreshRequest,
        inBackground: Bool) async -> Bool
    {
        func refreshTargets() async -> Bool {
            let targetsByProvider = Dictionary(grouping: request.targets, by: \.providerID)
            for providerID in targetsByProvider.keys.sorted() {
                let modelIDs = Set(targetsByProvider[providerID, default: []].map(\.modelID))
                let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
                    providerID: providerID,
                    modelIDs: modelIDs,
                    now: request.now,
                    cacheRoot: request.cacheRoot,
                    client: request.client)
                if outcome == .pricingAvailable {
                    return true
                }
            }
            // An earlier group may refresh the shared catalog without resolving its own alias.
            let catalog = ModelsDevCache.load(now: request.now, cacheRoot: request.cacheRoot).artifact?.catalog
            return request.targets.contains {
                catalog?.pricing(providerID: $0.providerID, modelID: $0.modelID) != nil
            }
        }

        if inBackground {
            Task.detached(priority: .utility) {
                _ = await refreshTargets()
            }
            return false
        }
        return await refreshTargets()
    }

    static func loadCachedCodexTokenSnapshot(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        allowScopedCodexHome: Bool = false,
        includePiSessions: Bool = true,
        includeProjectAndSessionBreakdowns: Bool = true,
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil,
        piScannerOptions: PiSessionCostScanner.Options? = nil) async -> CostUsageTokenSnapshot?
    {
        await self.loadCachedCodexTokenSnapshotResult(
            now: now,
            codexHomePath: codexHomePath,
            historyDays: historyDays,
            allowScopedCodexHome: allowScopedCodexHome,
            includePiSessions: includePiSessions,
            includeProjectAndSessionBreakdowns: includeProjectAndSessionBreakdowns,
            scannerOptions: overrideScannerOptions,
            piScannerOptions: piScannerOptions)?.snapshot
    }

    static func loadCachedCodexTokenActivity(
        now: Date = Date(),
        codexHomePath: String? = nil,
        maximumDays: Int = 365,
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil) async
        -> CostUsageTokenActivityCache?
    {
        try? await CostUsageScanExecutor.run { _ -> CostUsageTokenActivityCache? in
            // Provider-specific by design: cached activity is read from the Codex ledger's fixed scanner scope.
            let options = Self.resolvedScannerOptions(
                overrideScannerOptions,
                provider: .codex,
                codexHomePath: codexHomePath)
            let days = max(1, min(365, maximumDays))
            let since = options.calendar.date(byAdding: .day, value: -(days - 1), to: now) ?? now
            let requestedRange = CostUsageScanner.CostUsageDayRange(
                since: since,
                until: now,
                calendar: options.calendar)
            let roots = CostUsageScanner.codexSessionsRoots(options: options)
            let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: options)
            let cache = CostUsageStoreAccess.readView(
                cacheRoot: options.cacheRoot,
                home: CodexHomeCostStoreScope.key(options: options),
                calendar: options.calendar,
                purpose: .activity).scoped(to: roots)
            guard cache.timeZoneIdentifier == options.calendar.timeZone.identifier,
                  cache.roots == rootsFingerprint,
                  !cache.hasPendingScan,
                  let cachedSince = cache.scanSinceKey,
                  let cachedUntil = cache.scanUntilKey
            else { return nil }

            let coverageSince = max(cachedSince, requestedRange.scanSinceKey)
            let coverageUntil = min(cachedUntil, requestedRange.scanUntilKey)
            guard coverageSince <= coverageUntil else { return nil }
            let daily = cache.days.keys
                .filter { $0 >= coverageSince && $0 <= coverageUntil }
                .sorted()
                .map { day -> CostUsageDailyReport.Entry in
                    var total = 0
                    for (model, packed) in cache.days[day, default: [:]] {
                        guard OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: model) else {
                            continue
                        }
                        for value in [packed[safe: 0] ?? 0, packed[safe: 2] ?? 0] {
                            let addition = total.addingReportingOverflow(max(0, value))
                            total = addition.overflow ? Int.max : addition.partialValue
                        }
                    }
                    return CostUsageDailyReport.Entry(
                        date: day,
                        inputTokens: nil,
                        outputTokens: nil,
                        totalTokens: total,
                        costUSD: nil,
                        modelsUsed: nil,
                        modelBreakdowns: nil)
                }
            return CostUsageTokenActivityCache(
                daily: daily,
                coverageSinceKey: coverageSince,
                coverageUntilKey: coverageUntil)
        }
    }

    private static func piProcessContexts(
        requested: Bool,
        environment: [String: String]) async -> [PiSessionProcessContext]
    {
        guard requested else { return [] }
        return await LocalAgentSessionScanner().piSessionProcessContexts(environment: environment)
    }

    // swiftlint:disable:next function_body_length
    static func loadCachedCodexTokenSnapshotResult(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        allowScopedCodexHome: Bool = false,
        includePiSessions: Bool = true,
        includeProjectAndSessionBreakdowns: Bool = true,
        requireCompleteHistory: Bool = false,
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        piScannerOptions: PiSessionCostScanner.Options? = nil) async
        -> CachedCodexTokenSnapshotResult?
    {
        let scopedCodexHomePath = codexHomePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scopedCodexHomePath?.isEmpty != false || allowScopedCodexHome else { return nil }
        let piHistoryRequested = includePiSessions && scopedCodexHomePath?.isEmpty != false
        let processContexts = await Self.piProcessContexts(
            requested: piHistoryRequested && piScannerOptions == nil,
            environment: environment)

        // Snapshot assembly can touch many SQLite rows; keep it off the cooperative pool
        // alongside the scans themselves.
        return try? await CostUsageScanExecutor.run { check -> CachedCodexTokenSnapshotResult? in
            try check()
            let clampedHistoryDays = max(1, historyDays)
            // Provider-specific by design: cached Codex token publication uses the Codex scanner and its roots.
            let options = Self.resolvedScannerOptions(
                overrideScannerOptions,
                provider: .codex,
                codexHomePath: codexHomePath)
            let since = CostReportingPeriod.rolling(days: clampedHistoryDays)
                .bounds(now: now, calendar: options.calendar).lowerBound
            let range = CostUsageScanner.CostUsageDayRange(since: since, until: now, calendar: options.calendar)
            let roots = CostUsageScanner.codexSessionsRoots(options: options)
            let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: options)
            let sourceScope = OpenCodeLocalHistoryAdapter.readScope(
                options: options, environment: environment, range: range)
            let cache = Self.codexReportView(
                options: options,
                range: range,
                sourceScope: sourceScope,
                requireCompleteHistory: requireCompleteHistory)
            var reports: [CostUsageDailyReport] = []
            var projects: [CostUsageProjectBreakdown] = []
            var sessions: [CostUsageSessionBreakdown] = []
            // Raw inputs for the derived result fields below: the native cache's own scan
            // time, every constituent scan time, and whether a second source joined the merge.
            var nativeScanAt: Date?
            var scanTimes: [Date] = []
            var piHistoryIsComplete = false
            var staleSnapshotUpdatedAt: Date?
            var previousHasMissingParentGap = false
            let nativeHistoryCoverage = cache.historyCoverage(range: range, rootsFingerprint: rootsFingerprint)
            // Final catch-up publication must not fall back to the report from before a new pending scan.
            // A settled missing parent is final too; its snapshot carries lower-bound totals.
            guard !requireCompleteHistory || nativeHistoryCoverage != .unavailable else { return nil }

            if nativeHistoryCoverage == .unavailable,
               let previous = cache.previousReport(
                   range: range,
                   rootsFingerprint: rootsFingerprint)
            {
                reports.append(cache.mergingSource(into: previous.report(in: range), range: range))
                staleSnapshotUpdatedAt = previous.updatedAt
                previousHasMissingParentGap = previous.hasMissingParentGap(
                    sinceKey: range.sinceKey,
                    untilKey: range.untilKey)
                if let updatedAt = previous.updatedAt {
                    scanTimes.append(updatedAt)
                }
            } else if cache.timeZoneIdentifier == range.calendar.timeZone.identifier,
                      cache.hasHistory || nativeHistoryCoverage == .settledMissingParent,
                      cache.roots == rootsFingerprint,
                      !cache.windowExpandsCache(range)
            {
                let projections = cache.reports(
                    range: range,
                    cacheRoot: options.cacheRoot,
                    roots: roots,
                    includeBreakdowns: includeProjectAndSessionBreakdowns,
                    includeProjects: cache.projectMetadataVersion == CostUsageScanner.codexProjectMetadataVersion)
                let daily = projections.daily
                if !daily.data.isEmpty {
                    reports.append(daily)
                    if cache.lastScanUnixMs > 0 {
                        let scanAt = Date(timeIntervalSince1970: TimeInterval(cache.lastScanUnixMs) / 1000)
                        nativeScanAt = scanAt
                        scanTimes.append(scanAt)
                    }
                }
                if includeProjectAndSessionBreakdowns {
                    sessions = projections.sessions
                    projects = projections.projects
                    (projects, sessions) = Self.codexBreakdownsWithMetadata(
                        sessions,
                        projects: projects,
                        projectSessionIDs: cache.projectSessionIDs(range: range),
                        sessionsRoot: roots.first,
                        environment: environment)
                }
            }

            // A completed scan can legitimately have no rows (a fresh account or a quiet
            // window). Keep that established-empty state across app restarts instead of
            // collapsing it back to "unavailable" merely because the cache has no day map.
            // A settled missing parent with no other rows read the whole window too; it stays a lower bound.
            if reports.isEmpty, nativeHistoryCoverage != .unavailable {
                reports.append(Self.establishedEmptyCodexDailyReport)
                if cache.lastScanUnixMs > 0 {
                    let scanAt = Date(timeIntervalSince1970: TimeInterval(cache.lastScanUnixMs) / 1000)
                    nativeScanAt = scanAt
                    scanTimes.append(scanAt)
                }
            }

            // Retained reports keep their completed coverage; staleness separately gates the pending scan.
            let nativeHasSettledGap = nativeHistoryCoverage == .settledMissingParent
                || (previousHasMissingParentGap && cache.sourceHistoryCovers(range))
            let nativeHistoryScanIsPartial = nativeHasSettledGap || previousHasMissingParentGap
            let nativeHistoryIsEstablished = nativeHistoryCoverage == .established
                || (staleSnapshotUpdatedAt != nil && !previousHasMissingParentGap)
            let nativeDetailsAreComplete = includeProjectAndSessionBreakdowns && nativeHistoryCoverage != .unavailable
                && (cache.days.isEmpty || cache.projectMetadataVersion == CostUsageScanner.codexProjectMetadataVersion)
            let nativeSnapshot: CostUsageTokenSnapshot? = reports.isEmpty ? nil : Self.tokenSnapshot(
                from: CostUsageDailyReport.merged(reports, calendar: options.calendar),
                now: now,
                historyDays: clampedHistoryDays,
                calendar: options.calendar,
                historyCoverageIsEstablished: nativeHistoryIsEstablished,
                historyScanIsPartial: nativeHistoryScanIsPartial,
                hasSettledMissingParentGap: nativeHasSettledGap,
                costProvenance: .listPriceEstimate,
                projects: Self.mergedProjectBreakdowns(projects),
                sessions: sessions,
                detailsAreComplete: nativeDetailsAreComplete,
                updatedAt: scanTimes.min())
            var accounting: PiSnapshotAccounting = .nativeOnly

            if piHistoryRequested {
                let piOptions = piScannerOptions ?? PiSessionCostScanner.Options(
                    cacheRoot: options.cacheRoot,
                    calendar: options.calendar,
                    environment: environment,
                    processContexts: processContexts)
                // Provider-specific by design: this optional merge reads Pi's Codex-priced history into the
                // inclusive Codex cache publication.
                let piResult = PiSessionCostScanner.loadCachedDailyReportResult(
                    provider: .codex,
                    since: since,
                    until: now,
                    now: now,
                    cacheRoot: options.cacheRoot,
                    calendar: options.calendar,
                    options: piOptions,
                    allowEstablishedEmpty: true)
                // Missing or incompatible mirror history is not zero usage.
                piHistoryIsComplete = piResult?.isComplete == true && piResult?.scopeFingerprint != nil
                guard !requireCompleteHistory || piHistoryIsComplete else { return nil }
                if let piResult, let scope = piResult.scopeFingerprint {
                    accounting = nativeSnapshot.map { .includesPi(scope: scope, native: $0) } ?? .piOnly(scope: scope)
                    reports.append(piResult.report)
                    if let piLastScanAt = piResult.lastScanAt {
                        scanTimes.append(piLastScanAt)
                    }
                    if let piProject = Self.unknownProjectBreakdown(from: piResult.report) {
                        projects.append(piProject)
                        sessions = []
                    }
                }
            }

            try check()
            guard !reports.isEmpty else { return nil }
            // `previous` is an exact report captured before the current bounded refresh became
            // pending. Its rows remain established even though native catch-up is still active;
            // `staleSnapshotUpdatedAt` keeps refresh scheduling and stale presentation explicit.
            let displayedHistoryCoverageIsEstablished = nativeHistoryIsEstablished
                && (!piHistoryRequested || piHistoryIsComplete)
            // Match the fresh scan: established native rows with unfinished Pi history are a lower bound.
            let displayedHistoryScanIsPartial = nativeHistoryScanIsPartial
                || (nativeHistoryCoverage == .established && piHistoryRequested && !piHistoryIsComplete)
            // updatedAt keeps the caches' real (oldest) scan time; stamping the hydration time
            // would let stale token rows inherit app-start freshness (#1964). lastRefreshAt
            // drives TTL suppression and stays native-only: a merged load must never delay a
            // rescan on the strength of another source's scan.
            return CachedCodexTokenSnapshotResult(
                snapshot: Self.tokenSnapshot(
                    from: CostUsageDailyReport.merged(reports, calendar: options.calendar),
                    now: now,
                    historyDays: clampedHistoryDays,
                    calendar: options.calendar,
                    historyCoverageIsEstablished: displayedHistoryCoverageIsEstablished,
                    historyScanIsPartial: displayedHistoryScanIsPartial,
                    hasSettledMissingParentGap: nativeHasSettledGap && (!piHistoryRequested || piHistoryIsComplete),
                    costProvenance: .listPriceEstimate,
                    projects: Self.mergedProjectBreakdowns(projects),
                    sessions: sessions,
                    detailsAreComplete: nativeDetailsAreComplete && !piHistoryRequested,
                    updatedAt: scanTimes.min()),
                accounting: accounting,
                lastRefreshAt: piHistoryRequested || staleSnapshotUpdatedAt != nil ? nil : nativeScanAt,
                staleSnapshotUpdatedAt: staleSnapshotUpdatedAt)
        }
    }

    /// Providers whose token-cost snapshot `loadTokenSnapshot` can produce. Cursor is
    /// macOS-only because it reuses the macOS Cursor session resolution.
    static func supportsTokenSnapshot(_ provider: UsageProvider) -> Bool {
        ProviderDescriptorRegistry.descriptor(for: provider).tokenCost.supportsTokenSnapshot
    }

    static func loadCachedCodexLocalProjectUsageSnapshot(
        now: Date = Date(),
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        hidePersonalInfo: Bool,
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil) async -> CodexLocalProjectUsageSnapshot?
    {
        let cachedSnapshot: CodexLocalProjectUsageSnapshot?? = try? await CostUsageScanExecutor.run { _ in
            let options = Self.codexLocalScannerOptions(
                codexHomePath: codexHomePath,
                overrideScannerOptions: overrideScannerOptions)
            return CodexLocalProjectUsageIndexer.cachedSnapshot(
                now: now,
                historyDays: historyDays,
                options: CodexLocalProjectUsageIndexer.Options(scannerOptions: options))
        }
        return cachedSnapshot.flatMap(\.self)?.hidingPersonalInformation(hidePersonalInfo)
    }

    static func loadCodexLocalProjectUsageSnapshot(
        now: Date = Date(),
        forceRefresh: Bool = false,
        codexHomePath: String? = nil,
        historyDays: Int = 30,
        hidePersonalInfo: Bool,
        progress: (@Sendable (CodexLocalProjectUsageIndexProgress) -> Void)? = nil,
        scannerOptions overrideScannerOptions: CostUsageScanner
            .Options? = nil) async throws -> CodexLocalProjectUsageSnapshot
    {
        let options = Self.codexLocalScannerOptions(
            codexHomePath: codexHomePath,
            overrideScannerOptions: overrideScannerOptions)
        let scanOptions = options
        let snapshot = try await CostUsageScanExecutor.run { checkCancellation in
            try CodexLocalProjectUsageIndexer.loadSnapshot(
                now: now,
                historyDays: historyDays,
                forceRefresh: forceRefresh,
                options: CodexLocalProjectUsageIndexer.Options(scannerOptions: scanOptions),
                progress: progress,
                checkCancellation: checkCancellation)
        }
        return snapshot.hidingPersonalInformation(hidePersonalInfo)
    }

    static func clearCachedCodexLocalProjectUsageSnapshot(
        codexHomePath: String? = nil,
        scannerOptions overrideScannerOptions: CostUsageScanner.Options? = nil) async
    {
        _ = try? await CostUsageScanExecutor.run { _ in
            let options = Self.codexLocalScannerOptions(
                codexHomePath: codexHomePath,
                overrideScannerOptions: overrideScannerOptions)
            CodexWorkspaceUsageSidecar(cacheRoot: options.cacheRoot).clear()
        }
    }

    private static func codexLocalScannerOptions(
        codexHomePath: String?,
        overrideScannerOptions: CostUsageScanner.Options?) -> CostUsageScanner.Options
    {
        let options = Self.resolvedScannerOptions(
            overrideScannerOptions,
            provider: .codex, // Provider-specific by design: local history belongs to the selected Codex home.
            codexHomePath: codexHomePath)
        return CodexLocalDataScope.resolve(options: options).applying(to: options)
    }

    private static func loadBedrockDailyReport(
        environment: [String: String],
        since: Date,
        until: Date,
        forceRefresh: Bool) async throws -> (report: CostUsageDailyReport, updatedAt: Date)
    {
        let resolved = try await BedrockCredentialResolver.resolve(environment: environment)
        return try await BedrockUsageFetcher.fetchDailyReport(
            credentials: resolved.credentials,
            region: resolved.region,
            since: since,
            until: until,
            environment: environment,
            forceRefresh: forceRefresh,
            cache: environment[BedrockSettingsReader.apiURLKey] == nil ? .shared : nil)
    }

    #if os(macOS)
    /// Fetch Cursor's per-day token-cost plus its Cursor-metered total via the cookie-authenticated
    /// dashboard API, reusing the same session resolution as the Cursor status probe. Like Codex and
    /// Claude, the report covers the rolling `historyDays` window and the session line is tied to the
    /// current local day (so a stale latest entry is never labeled as Today).
    private static func loadCursorTokenSnapshot(
        now: Date,
        since: Date?,
        historyDays: Int,
        calendar: Calendar,
        cookieHeaderOverride: String? = nil) async throws -> CostUsageTokenSnapshot
    {
        let probe = CursorStatusProbe(browserDetection: BrowserDetection())
        let report = try await probe.fetchCostReport(
            since: since,
            until: now,
            calendar: calendar,
            cookieHeaderOverride: cookieHeaderOverride)
        return Self.tokenSnapshot(
            from: report.daily,
            now: now,
            historyDays: historyDays,
            useCurrentLocalDayForSession: true,
            calendar: calendar,
            meteredCostUSD: report.meteredCostUSD,
            cursorGrokBot: report.grokBot,
            costProvenance: Self.cursorCostProvenance(
                meteredCostUSD: report.meteredCostUSD,
                cursorGrokBot: report.grokBot,
                daily: report.daily.data),
            credentialScopeFingerprint: report.credentialScopeFingerprint)
    }
    #endif

    static func loadCursorLocalSnapshot(
        now: Date,
        historyDays: Int,
        calendar: Calendar = .current) async -> CostUsageTokenSnapshot?
    {
        #if os(macOS)
        let since = CostReportingPeriod.rolling(days: historyDays).bounds(now: now, calendar: calendar).lowerBound
        switch CursorLocalJSONReader.load(since: since, until: now, calendar: calendar) {
        case .absent:
            break
        case .unavailable:
            return nil
        case let .report(report):
            guard !report.daily.data.isEmpty || report.meteredCostUSD != nil || report.grokBot != nil else {
                return nil
            }
            var snapshot = Self.tokenSnapshot(
                from: report.daily,
                now: now,
                historyDays: historyDays,
                calendar: calendar,
                historyCoverageIsEstablished: report.isComplete,
                historyScanIsPartial: !report.isComplete,
                meteredCostUSD: report.meteredCostUSD,
                cursorGrokBot: report.grokBot,
                costProvenance: Self.cursorCostProvenance(
                    meteredCostUSD: report.meteredCostUSD,
                    cursorGrokBot: report.grokBot,
                    daily: report.daily.data))
            snapshot.isFromTokscaleCache = true
            return snapshot
        }
        #endif
        let allRows = CursorLocalCSVReader.cachedCSVPaths().flatMap { CursorLocalCSVReader.parseFile(at: $0) }
        guard !allRows.isEmpty else { return nil }
        let full = CursorLocalCSVReader.makeDailyReport(from: allRows, calendar: calendar)
        let daily = Self.windowedDailyReport(full, historyDays: historyDays, now: now, calendar: calendar)
        guard !daily.data.isEmpty else { return nil }
        var snapshot = Self.tokenSnapshot(
            from: daily,
            now: now,
            historyDays: historyDays,
            useCurrentLocalDayForSession: true,
            calendar: calendar,
            costProvenance: .listPriceEstimate)
        snapshot.isFromTokscaleCache = true
        return snapshot
    }

    private static func loadAntigravityLocalSnapshot(
        context: AntigravityLocalReader.Context,
        now: Date,
        historyDays: Int,
        calendar: Calendar = .current,
        pricingCacheRoot: URL?) async throws -> CostUsageTokenSnapshot?
    {
        let reportResult = try await CostUsageScanExecutor.run { checkCancellation in
            try AntigravityLocalReader.makeDailyReportWithStatus(
                context: context,
                calendar: calendar,
                estimateCost: true,
                pricingCacheRoot: pricingCacheRoot,
                checkCancellation: checkCancellation)
        }
        // A scan can be partial when an old Antigravity database has a missing WAL sidecar or the
        // safety budget stops early. Those rows are a trustworthy subset, so keep them as a marked
        // lower bound. Contradicted evidence is different in kind — the surviving rows may be
        // wrong, not merely incomplete — and stays unpublishable. The same applies to an
        // immutable SQLite read whose underlying files changed during the read.
        guard reportResult.isAvailable
            || (!reportResult.report.data.isEmpty && !reportResult.evidenceIsContradicted
                && !reportResult.evidenceIsUnstable)
        else { return nil }
        let report = reportResult.report
        guard !report.data.isEmpty || reportResult.isComplete else { return nil }
        let daily = Self.windowedDailyReport(report, historyDays: historyDays, now: now, calendar: calendar)
        return Self.tokenSnapshot(
            from: daily,
            now: now,
            historyDays: historyDays,
            useCurrentLocalDayForSession: true,
            calendar: calendar,
            // A truncated scan must not claim the window: absence of a row is not proof of a zero
            // day. `historyScanIsPartial` keeps the rows it did read usable as a marked lower
            // bound, which is what separates "read part of it" from "could not read it".
            historyCoverageIsEstablished: reportResult.isComplete,
            historyScanIsPartial: !reportResult.isComplete,
            costProvenance: daily.summary?.totalCostUSD == nil ? .unknown : .listPriceEstimate)
    }

    private static func windowedDailyReport(
        _ report: CostUsageDailyReport, historyDays: Int, now: Date, calendar: Calendar) -> CostUsageDailyReport
    {
        let period = CostReportingPeriod.rolling(days: historyDays)
        let entries = period.entries(report.data, now: now, calendar: calendar)
        let allowedDays = Set(entries.map(\.date))
        let hourly = report.hourly.filter { entry in
            allowedDays.contains(CostUsageLocalDay.key(from: entry.hour, calendar: calendar))
        }
        let quotaSlices = report.quotaSlices.filter { slice in
            allowedDays.contains(CostUsageLocalDay.key(from: slice.timestamp, calendar: calendar))
        }
        let summary = entries.isEmpty ? nil : CostUsageDailyReport.summary(for: entries)
        return CostUsageDailyReport(data: entries, summary: summary, hourly: hourly, quotaSlices: quotaSlices)
    }

    static func tokenSnapshot(
        from daily: CostUsageDailyReport,
        now: Date,
        historyDays: Int = 30,
        currencyCode: String = "USD",
        useCurrentLocalDayForSession: Bool = true,
        calendar: Calendar = .current,
        historyCoverageIsEstablished: Bool = true,
        historyScanIsPartial: Bool = false,
        hasSettledMissingParentGap: Bool = false,
        monetaryValuesAreAvailable: Bool = true,
        meteredCostUSD: Double? = nil,
        cursorGrokBot: CursorGrokBotSpend? = nil,
        costProvenance: CostProvenance = .unknown,
        credentialScopeFingerprint: String? = nil,
        historyLabel: String? = nil,
        projects: [CostUsageProjectBreakdown] = [],
        sessions: [CostUsageSessionBreakdown] = [],
        detailsAreComplete: Bool = false,
        updatedAt: Date? = nil) -> CostUsageTokenSnapshot
    {
        let sessionEntry = useCurrentLocalDayForSession
            ? CostUsageTokenSnapshot.entry(in: daily.data, forLocalDayContaining: now, calendar: calendar)
            : CostUsageTokenSnapshot.latestEntry(in: daily.data)
        let requests = daily.data.compactMap(\.requestCount)
        let requestsAreComplete = !requests.isEmpty && requests.count == daily.data.count
        // A settled missing-parent gap read the whole window too, so no rows is a proven (lower-bound) zero.
        let establishedEmptyHistory = (historyCoverageIsEstablished && !historyScanIsPartial
            || hasSettledMissingParentGap) && daily.data.isEmpty
        let emptySession: Int? = historyCoverageIsEstablished && !historyScanIsPartial ? 0 : nil
        let sessionCostUSD = monetaryValuesAreAvailable
            ? (sessionEntry.map(\.costUSD) ?? emptySession.map(Double.init)) : nil
        // Prefer summary totals when present; fall back to summing daily entries. A non-empty
        // row set where every row carries an explicit value is a known total even when it sums
        // to zero; keep nil only for genuinely missing values.
        let last30DaysCostUSD = monetaryValuesAreAvailable ? daily.summary?.totalCostUSD
            ?? (!daily.data.isEmpty && daily.data.allSatisfy { $0.costUSD != nil }
                ? daily.data.compactMap(\.costUSD).reduce(0, +)
                : establishedEmptyHistory ? 0 : nil) : nil
        let last30DaysTokens = daily.summary?.totalTokens
            ?? (!daily.data.isEmpty && daily.data.allSatisfy { $0.totalTokens != nil }
                ? CheckedSum.integers(daily.data.compactMap(\.totalTokens))
                : establishedEmptyHistory ? 0 : nil)

        var snapshot = CostUsageTokenSnapshot(
            sessionTokens: sessionEntry.map(\.totalTokens) ?? emptySession,
            sessionCostUSD: sessionCostUSD,
            sessionRequests: sessionEntry.map(\.requestCount) ?? (requests.isEmpty ? nil : emptySession),
            last30DaysTokens: last30DaysTokens,
            last30DaysCostUSD: last30DaysCostUSD,
            last30DaysRequests: requestsAreComplete ? CheckedSum.integers(requests) : nil,
            currencyCode: currencyCode,
            historyDays: historyDays,
            historyCoverageIsEstablished: historyCoverageIsEstablished,
            historyScanIsPartial: historyScanIsPartial,
            historyLabel: historyLabel,
            meteredCostUSD: monetaryValuesAreAvailable ? meteredCostUSD : nil,
            cursorGrokBot: monetaryValuesAreAvailable ? cursorGrokBot : nil,
            costProvenance: costProvenance,
            credentialScopeFingerprint: credentialScopeFingerprint,
            daily: daily.data,
            projects: projects,
            sessions: sessions,
            detailsAreComplete: detailsAreComplete,
            hourly: daily.hourly,
            quotaSlices: daily.quotaSlices,
            updatedAt: updatedAt ?? now)
        snapshot.hasSettledMissingParentGap = hasSettledMissingParentGap
        if let updatedAt, !calendar.isDate(updatedAt, inSameDayAs: now) {
            snapshot.historyEndDate = calendar.startOfDay(for: now)
            snapshot.bucketCalendar = calendar
        }
        return snapshot
    }

    package static func resolvedCodexScanDurationPerRefresh(
        provider: UsageProvider,
        bypassScannerDebounce: Bool,
        configuredDuration: TimeInterval?) -> TimeInterval?
    {
        // Provider-specific by design: only Codex refresh uses a bounded initial scan before background catch-up.
        guard provider == .codex,
              bypassScannerDebounce,
              configuredDuration == nil
        else { return configuredDuration }

        // UsageStore refreshes set bypassScannerDebounce. Bound that first app scan too,
        // so it can publish a partial snapshot and hand remaining work to the persistent
        // catch-up loop instead of consuming the whole 512 MiB byte budget continuously.
        return self.codexAutomaticScanDurationPerRefresh
    }

    private static func cursorCostProvenance(
        meteredCostUSD: Double?,
        cursorGrokBot: CursorGrokBotSpend? = nil,
        daily: [CostUsageDailyReport.Entry]) -> CostProvenance
    {
        let hasDailyCosts = daily.contains { $0.costUSD != nil }
        let hasMeteredCost = meteredCostUSD != nil || cursorGrokBot != nil
        if hasMeteredCost, hasDailyCosts {
            return .mixed
        }
        if hasMeteredCost {
            return .vendorMetered
        }
        if hasDailyCosts {
            return .listPriceEstimate
        }
        return .unknown
    }

    private static func configureScannerRefresh(
        _ options: inout CostUsageScanner.Options,
        provider: UsageProvider,
        allowVertexClaudeFallback: Bool,
        forceRefresh: Bool,
        bypassScannerDebounce: Bool)
    {
        if provider == .vertexai {
            options.claudeLogProviderFilter = allowVertexClaudeFallback ? .all : .vertexAIOnly
        } else if provider == .claude {
            options.claudeLogProviderFilter = .excludeVertexAI
        }
        if forceRefresh || bypassScannerDebounce {
            options.refreshMinIntervalSeconds = 0
        }
        options.maxCodexScanDurationPerRefresh = self.resolvedCodexScanDurationPerRefresh(
            provider: provider,
            bypassScannerDebounce: bypassScannerDebounce,
            configuredDuration: options.maxCodexScanDurationPerRefresh)
    }

    private static func unknownProjectBreakdown(from daily: CostUsageDailyReport) -> CostUsageProjectBreakdown? {
        guard !daily.data.isEmpty else { return nil }
        return CostUsageProjectBreakdown(
            name: CostUsageProjectBreakdown.unknownProjectName,
            path: nil,
            totalTokens: daily.summary?.totalTokens,
            totalCostUSD: daily.summary?.totalCostUSD,
            daily: daily.data,
            modelBreakdowns: self.projectModelBreakdowns(from: daily.data),
            sources: [
                CostUsageProjectSourceBreakdown(
                    name: CostUsageProjectBreakdown.unknownProjectName,
                    path: nil,
                    totalTokens: daily.summary?.totalTokens,
                    totalCostUSD: daily.summary?.totalCostUSD,
                    daily: daily.data,
                    modelBreakdowns: self.projectModelBreakdowns(from: daily.data)),
            ])
    }

    static func mergedProjectBreakdowns(
        _ projects: [CostUsageProjectBreakdown]) -> [CostUsageProjectBreakdown]
    {
        var dailyByPath: [String: [CostUsageDailyReport]] = [:]
        var namesByPath: [String: String] = [:]
        var projectlessByPath: [String: Bool] = [:]
        var sourceDailyByProjectPath: [String: [String: [CostUsageDailyReport]]] = [:]
        var sourceNamesByProjectPath: [String: [String: String]] = [:]
        for project in projects {
            let key = project.path ?? ""
            if namesByPath[key] == nil || projectlessByPath[key] != false || !project.isProjectless {
                namesByPath[key] = project.name
            }
            projectlessByPath[key] = (projectlessByPath[key] ?? true) && project.isProjectless
            dailyByPath[key, default: []].append(CostUsageDailyReport(data: project.daily, summary: nil))
            let sources = project.sources.isEmpty
                ? [
                    CostUsageProjectSourceBreakdown(
                        name: project.name,
                        path: project.path,
                        totalTokens: project.totalTokens,
                        totalCostUSD: project.totalCostUSD,
                        daily: project.daily,
                        modelBreakdowns: project.modelBreakdowns),
                ]
                : project.sources
            for source in sources {
                let sourceKey = source.path ?? ""
                sourceNamesByProjectPath[key, default: [:]][sourceKey] = source.name
                sourceDailyByProjectPath[key, default: [:]][sourceKey, default: []]
                    .append(CostUsageDailyReport(data: source.daily, summary: nil))
            }
        }
        return dailyByPath.map { key, reports in
            let merged = CostUsageDailyReport.merged(reports)
            return CostUsageProjectBreakdown(
                name: namesByPath[key] ?? CostUsageProjectBreakdown.unknownProjectName,
                path: key.isEmpty ? nil : key,
                totalTokens: merged.summary?.totalTokens,
                totalCostUSD: merged.summary?.totalCostUSD,
                daily: merged.data,
                modelBreakdowns: Self.projectModelBreakdowns(from: merged.data),
                sources: Self.mergedProjectSources(
                    sourceDailyByPath: sourceDailyByProjectPath[key] ?? [:],
                    sourceNamesByPath: sourceNamesByProjectPath[key] ?? [:]),
                isProjectless: projectlessByPath[key] == true)
        }
        .sorted { lhs, rhs in
            let lhsCost = lhs.totalCostUSD ?? -1
            let rhsCost = rhs.totalCostUSD ?? -1
            if lhsCost != rhsCost {
                return lhsCost > rhsCost
            }
            let lhsTokens = lhs.totalTokens ?? -1
            let rhsTokens = rhs.totalTokens ?? -1
            if lhsTokens != rhsTokens {
                return lhsTokens > rhsTokens
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func mergedProjectSources(
        sourceDailyByPath: [String: [CostUsageDailyReport]],
        sourceNamesByPath: [String: String]) -> [CostUsageProjectSourceBreakdown]
    {
        sourceDailyByPath.map { key, reports in
            let merged = CostUsageDailyReport.merged(reports)
            return CostUsageProjectSourceBreakdown(
                name: sourceNamesByPath[key] ?? CostUsageProjectBreakdown.unknownProjectName,
                path: key.isEmpty ? nil : key,
                totalTokens: merged.summary?.totalTokens,
                totalCostUSD: merged.summary?.totalCostUSD,
                daily: merged.data,
                modelBreakdowns: Self.projectModelBreakdowns(from: merged.data))
        }
        .sorted { lhs, rhs in
            let lhsCost = lhs.totalCostUSD ?? -1
            let rhsCost = rhs.totalCostUSD ?? -1
            if lhsCost != rhsCost {
                return lhsCost > rhsCost
            }
            let lhsTokens = lhs.totalTokens ?? -1
            let rhsTokens = rhs.totalTokens ?? -1
            if lhsTokens != rhsTokens {
                return lhsTokens > rhsTokens
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func projectModelBreakdowns(
        from entries: [CostUsageDailyReport.Entry]) -> [CostUsageDailyReport.ModelBreakdown]?
    {
        let summaries = CostUsageDailyReport.modelCostSummaries(from: entries)
        guard !summaries.isEmpty else { return nil }
        return CostUsageDailyReport.sortedModelBreakdowns(summaries)
    }
}

extension CostUsageFetcher {
    static func codexScanProgressKey(
        cache: CostUsageCache,
        scopedFiles: [String: CostUsageFileUsage]) -> String
    {
        var progressHasher = Hasher()
        progressHasher.combine(cache.codexScanCompletedFiles)

        for (path, usage) in scopedFiles.sorted(by: { $0.key < $1.key }) {
            progressHasher.combine(path)
            progressHasher.combine(usage.codexScanFileId)
            progressHasher.combine(usage.codexScanComplete)
            if usage.codexScanComplete == false {
                progressHasher.combine(usage.codexScanTargetSize)
                progressHasher.combine(usage.parsedBytes)
                progressHasher.combine(usage.size)
                progressHasher.combine(usage.codexJSONLResumeState?.offset)
            }
            let hasBufferedRetry = usage.hasBufferedCodexForkRetryLines
            progressHasher.combine(hasBufferedRetry)
            if hasBufferedRetry {
                progressHasher.combine(usage.forkedFromId)
                progressHasher.combine(usage.forkBaselineDependencyKey)
                progressHasher.combine(usage.hasBufferedCodexSubagentLines)
                progressHasher.combine(usage.hasBufferedCodexUnresolvedForkLines)
            }
        }

        if let discovery = cache.codexSessionDiscovery {
            progressHasher.combine(discovery.generation)
            progressHasher.combine(discovery.directoryPaths.count)
            progressHasher.combine(discovery.nextDirectoryIndex)
            progressHasher.combine(discovery.filePaths.count)
            progressHasher.combine(discovery.nextFileIndex)
            progressHasher.combine(discovery.headScan?.path)
            progressHasher.combine(discovery.headScan?.offset)
            progressHasher.combine(discovery.headScan?.resumeState?.offset)
            progressHasher.combine(discovery.filePathBySessionId.count)
            progressHasher.combine(discovery.missingSessionIds.sorted())
            progressHasher.combine(discovery.pendingSessionIds.sorted())
            progressHasher.combine(discovery.validationDirectoryIndex)
            progressHasher.combine(discovery.isComplete)
        } else {
            progressHasher.combine("no-discovery")
        }

        if let lookback = cache.codexActiveLookbackState {
            progressHasher.combine(lookback.scanSinceKey)
            progressHasher.combine(lookback.rootPaths.sorted())
            progressHasher.combine("next-day")
            for (root, dayKey) in lookback.nextDayKeyByRoot.sorted(by: { $0.key < $1.key }) {
                progressHasher.combine(root)
                progressHasher.combine(dayKey)
            }
            progressHasher.combine("next-directory-offset")
            progressHasher.combine(lookback.nextDirectoryOffsetByRoot == nil)
            for (root, offset) in (lookback.nextDirectoryOffsetByRoot ?? [:]).sorted(by: { $0.key < $1.key }) {
                progressHasher.combine(root)
                progressHasher.combine(offset)
            }
            progressHasher.combine(lookback.completedRootPaths.sorted())
            progressHasher.combine(lookback.pendingFilePaths.sorted())
            progressHasher.combine(lookback.legacyRecursivePendingRootPaths.sorted())
            progressHasher.combine("current-window-next-day")
            progressHasher.combine(lookback.currentWindowNextDayKeyByRoot == nil)
            for (root, dayKey) in (lookback.currentWindowNextDayKeyByRoot ?? [:]).sorted(by: { $0.key < $1.key }) {
                progressHasher.combine(root)
                progressHasher.combine(dayKey)
            }
            progressHasher.combine("current-window-directory-offset")
            progressHasher.combine(lookback.currentWindowDirectoryOffsetByRoot == nil)
            for (root, offset) in (lookback.currentWindowDirectoryOffsetByRoot ?? [:])
                .sorted(by: { $0.key < $1.key })
            {
                progressHasher.combine(root)
                progressHasher.combine(offset)
            }
            progressHasher.combine("completed-current-window-roots")
            progressHasher.combine(lookback.completedCurrentWindowRootPaths == nil)
            progressHasher.combine((lookback.completedCurrentWindowRootPaths ?? []).sorted())
            progressHasher.combine("current-window-flat-directory-offset")
            progressHasher.combine(lookback.currentWindowFlatDirectoryOffsetByRoot == nil)
            for (root, offset) in (lookback.currentWindowFlatDirectoryOffsetByRoot ?? [:])
                .sorted(by: { $0.key < $1.key })
            {
                progressHasher.combine(root)
                progressHasher.combine(offset)
            }
            progressHasher.combine("completed-current-window-flat-roots")
            progressHasher.combine(lookback.completedCurrentWindowFlatRootPaths == nil)
            progressHasher.combine((lookback.completedCurrentWindowFlatRootPaths ?? []).sorted())
            progressHasher.combine(lookback.cacheWideMigrationQueueActive)
        } else {
            progressHasher.combine("no-lookback")
        }

        if let inventoryPaths = cache.codexScanInventoryPaths {
            progressHasher.combine("inventory")
            progressHasher.combine(inventoryPaths.sorted())
        } else {
            progressHasher.combine("no-inventory")
        }

        return "v2:\(scopedFiles.count):\(progressHasher.finalize())"
    }
}
