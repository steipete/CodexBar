import Foundation

extension CostUsageScanner {
    /// Every session of a report, added up one at a time, and the prices they were added up with.
    struct CodexPreparedSessions {
        let range: CostUsageDayRange
        private let priorityTurns: [String: CodexPriorityTurnMetadata]
        private let modelsDevCatalog: ModelsDevCatalog
        private let customPricing: CostUsageCustomPricing
        private(set) var files: [String: CodexReportSums] = [:]

        init(
            range: CostUsageDayRange,
            priorityTurns: [String: CodexPriorityTurnMetadata],
            modelsDevCatalog: ModelsDevCatalog?)
        {
            self.range = range
            self.priorityTurns = priorityTurns
            self.modelsDevCatalog = modelsDevCatalog ?? ModelsDevCatalog(providers: [:])
            self.customPricing = CostUsagePricing.customPricingOverlay()
        }

        func pricing() -> CodexReportPricing {
            CodexReportPricing(
                priorityTurns: self.priorityTurns,
                modelsDevCatalog: self.modelsDevCatalog,
                modelsDevCacheRoot: nil,
                customPricing: self.customPricing,
                pricingResolver: CostUsagePricing.CodexResolver(catalog: self.modelsDevCatalog))
        }

        mutating func add(
            _ usage: CostUsageFileUsage,
            path: String,
            pricing: CodexReportPricing,
            keeping detail: CodexReportDetail)
        {
            var sums = pricing.sums(usage, range: self.range, keeping: detail)
            sums.turnPerformance = CostUsageScanner.codexTurnPerformanceSamples(usage: usage, range: self.range)
            self.files[path] = sums
        }
    }

    static func codexCache(_ cache: CostUsageCache, scopedTo roots: [URL]) -> CostUsageCache {
        var scoped = cache
        var folders = CodexSessionFolders(roots: roots)
        scoped.files = cache.files.filter { filePath, _ in folders.contain(session: filePath) }
        scoped.days = [:]
        for usage in scoped.files.values {
            Self.applyFileDays(cache: &scoped, fileDays: usage.days, sign: 1)
        }
        return scoped
    }

    static func buildCodexReportProjectionsFromCache(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        modelsDevCacheRoot: URL? = nil,
        sessionRoots: [URL]? = nil,
        includeBreakdowns: Bool = true,
        includeProjects: Bool = true,
        includeQuotaSlices: Bool = true,
        priorityTurns: [String: CodexPriorityTurnMetadata]? = nil,
        prepared: CodexPreparedSessions? = nil,
        modelsDevCatalogLoader: (URL?) -> ModelsDevCatalog? = {
            CostUsagePricing.modelsDevCatalog(cacheRoot: $0)
        })
        -> (
            daily: CostUsageDailyReport,
            projects: [CostUsageProjectBreakdown],
            sessions: [CostUsageSessionBreakdown])
    {
        // One refresh owns the pricing context; file reports feed both session and project projections.
        var prepared = prepared ?? CodexPreparedSessions(
            range: range,
            priorityTurns: priorityTurns ?? cache.codexResolvedPriorityTurns ?? [:],
            modelsDevCatalog: modelsDevCatalog ?? modelsDevCatalogLoader(modelsDevCacheRoot))
        let pricing = prepared.pricing()
        for (path, usage) in cache.files where prepared.files[path] == nil {
            prepared.add(usage, path: path, pricing: pricing, keeping: includeQuotaSlices ? .timeline : .sums)
        }
        let sums = prepared.files
        func report(_ scope: CostUsageCache, includeTemporal: Bool = false) -> CostUsageDailyReport {
            Self.buildCodexReportFromCache(
                cache: scope,
                range: range,
                modelsDevCatalog: pricing.modelsDevCatalog,
                priorityTurns: pricing.priorityTurns,
                pricingResolver: pricing.pricingResolver,
                customPricing: pricing.customPricing,
                sessions: sums,
                includeTemporal: includeTemporal,
                includeQuotaSlices: includeQuotaSlices)
        }
        let daily = report(cache, includeTemporal: true)
        guard includeBreakdowns else { return (daily, [], []) }
        var latestSessions: [String: (usage: CostUsageFileUsage, report: CostUsageDailyReport, path: String)] = [:]
        let projectPathResolver = CodexCanonicalProjectPathResolver()
        var accumulatorsByProjectPath: [String: CodexProjectBreakdownAccumulator] = [:]
        var sessionFolders = sessionRoots.map { CodexSessionFolders(roots: $0) }
        for (filePath, usage) in cache.files {
            guard usage.touchesCodexScanWindow(
                sinceKey: range.scanSinceKey,
                untilKey: range.scanUntilKey,
                calendar: range.calendar)
                || sums[filePath]?.turnPerformance.isEmpty == false
            else {
                continue
            }
            var fileCache = CostUsageCache()
            fileCache.files[filePath] = usage
            fileCache.days = usage.days
            let report = report(fileCache)
            let includeSession = sessionFolders?.contain(session: filePath) ?? true
            if includeSession {
                let id = usage.sessionId ?? URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
                if !id.isEmpty, latestSessions[id].map({ $0.usage.mtimeUnixMs < usage.mtimeUnixMs }) ?? true {
                    latestSessions[id] = (usage, report, filePath)
                }
            }
            guard includeProjects, !report.data.isEmpty else { continue }
            let projectKey = usage.canonicalProjectPath
                ?? projectPathResolver.canonicalProjectPath(for: usage.projectPath)
                ?? ""
            let sourceKey = usage.projectPath ?? ""
            #if DEBUG
            let previousStorage: UInt? = if CostUsageStoreTestHooks.current.projectSourceReportStorageChanged != nil {
                accumulatorsByProjectPath[projectKey]?.reportsBySourcePath[sourceKey]?.withUnsafeBufferPointer {
                    UInt(bitPattern: $0.baseAddress)
                }
            } else {
                nil
            }
            #endif
            accumulatorsByProjectPath[projectKey, default: .init()].files[filePath] = usage
            accumulatorsByProjectPath[projectKey, default: .init()]
                .reportsBySourcePath[sourceKey, default: []].append(report)
            #if DEBUG
            if let previousStorage,
               let observer = CostUsageStoreTestHooks.current.projectSourceReportStorageChanged,
               let currentStorage = accumulatorsByProjectPath[projectKey]?
                   .reportsBySourcePath[sourceKey]?.withUnsafeBufferPointer({ UInt(bitPattern: $0.baseAddress) }),
                   previousStorage != currentStorage
            {
                observer()
            }
            #endif
        }

        let projects = accumulatorsByProjectPath.map { projectPath, accumulator in
            var projectCache = CostUsageCache()
            projectCache.files = accumulator.files
            for usage in accumulator.files.values {
                Self.applyFileDays(cache: &projectCache, fileDays: usage.days, sign: 1)
            }
            let report = report(projectCache)
            let resolvedPath = projectPath.isEmpty ? nil : projectPath
            return CostUsageProjectBreakdown(
                name: Self.codexProjectName(path: resolvedPath),
                path: resolvedPath,
                totalTokens: report.summary?.totalTokens,
                totalCostUSD: report.summary?.totalCostUSD,
                daily: report.data,
                modelBreakdowns: Self.codexProjectModelBreakdowns(from: report.data),
                sources: Self.codexProjectSourceBreakdowns(from: accumulator.reportsBySourcePath))
        }
        .sorted { lhs, rhs in
            let lhsRank = (lhs.totalCostUSD ?? -1, lhs.totalTokens ?? -1)
            let rhsRank = (rhs.totalCostUSD ?? -1, rhs.totalTokens ?? -1)
            if lhsRank != rhsRank {
                return lhsRank > rhsRank
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let location = CostUsageStoreLocation(cacheRoot: modelsDevCacheRoot)
        let sessions = latestSessions.compactMap { id, file -> CostUsageSessionBreakdown? in
            let performanceSamples = sums[file.path]?.turnPerformance ?? []
            // A turn can complete after midnight with all billed requests on the previous day.
            guard !file.report.data.isEmpty || !performanceSamples.isEmpty else { return nil }
            return Self.codexSessionBreakdown(
                detailSource: CostUsageSessionDetailSource(
                    databaseURL: location.databaseURL,
                    sessionSource: SessionToolActivitySource(fileURL: URL(fileURLWithPath: file.path), sessionID: id),
                    parsedBytes: file.usage.parsedBytes,
                    modelsDevCacheRoot: location.cacheRoot),
                usage: file.usage,
                report: file.report,
                projectPathResolver: projectPathResolver,
                performanceSamples: performanceSamples)
        }
        .sorted { lhs, rhs in
            if lhs.lastActivity != rhs.lastActivity {
                return lhs.lastActivity > rhs.lastActivity
            }
            return lhs.sessionID > rhs.sessionID
        }
        return (daily, projects, sessions)
    }

    private static func codexSessionBreakdown(
        detailSource: CostUsageSessionDetailSource,
        usage: CostUsageFileUsage,
        report: CostUsageDailyReport,
        projectPathResolver: CodexCanonicalProjectPathResolver,
        performanceSamples: [CostUsageTurnPerformanceSample]) -> CostUsageSessionBreakdown
    {
        let source = detailSource.sessionSource
        let summary = report.summary
        let requestCounts = report.data.compactMap(\.requestCount)
        let resolvedProjectPath = usage.canonicalProjectPath
            ?? projectPathResolver.canonicalProjectPath(for: usage.projectPath)
        let projectPath = resolvedProjectPath?.isEmpty == false ? resolvedProjectPath : nil
        var session = CostUsageSessionBreakdown(
            sessionID: source.sessionID,
            lastActivity: Date(timeIntervalSince1970: TimeInterval(usage.mtimeUnixMs) / 1000),
            inputTokens: summary?.totalInputTokens,
            cachedInputTokens: summary?.cacheReadTokens,
            outputTokens: summary?.totalOutputTokens,
            reasoningTokens: summary?.reasoningTokens,
            totalTokens: summary?.totalTokens,
            requestCount: requestCounts.isEmpty ? nil : requestCounts.reduce(0, +),
            costUSD: summary?.totalCostUSD,
            modelBreakdowns: Self.codexProjectModelBreakdowns(from: report.data) ?? [],
            projectPath: projectPath,
            projectName: projectPath.map { Self.codexProjectName(path: $0) },
            title: usage.codexSession?.title,
            turnPerformanceSamples: performanceSamples,
            toolActivitySource: source,
            requestDetailSource: detailSource)
        session.workingDirectory = usage.projectPath
        return session
    }

    private static func codexProjectName(path: String?) -> String {
        guard let path, !path.isEmpty else { return CostUsageProjectBreakdown.unknownProjectName }
        let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        return name.isEmpty ? path : name
    }

    private struct CodexProjectBreakdownAccumulator {
        var files: [String: CostUsageFileUsage] = [:]
        var reportsBySourcePath: [String: [CostUsageDailyReport]] = [:]
    }

    private static func codexProjectSourceBreakdowns(
        from reportsBySourcePath: [String: [CostUsageDailyReport]]) -> [CostUsageProjectSourceBreakdown]
    {
        reportsBySourcePath.map { sourcePath, reports in
            let merged = CostUsageDailyReport.merged(reports)
            let resolvedPath = sourcePath.isEmpty ? nil : sourcePath
            return CostUsageProjectSourceBreakdown(
                name: Self.codexProjectName(path: resolvedPath),
                path: resolvedPath,
                totalTokens: merged.summary?.totalTokens,
                totalCostUSD: merged.summary?.totalCostUSD,
                daily: merged.data,
                modelBreakdowns: Self.codexProjectModelBreakdowns(from: merged.data))
        }
        .sorted { lhs, rhs in
            let lhsRank = (lhs.totalCostUSD ?? -1, lhs.totalTokens ?? -1)
            let rhsRank = (rhs.totalCostUSD ?? -1, rhs.totalTokens ?? -1)
            if lhsRank != rhsRank {
                return lhsRank > rhsRank
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func codexProjectModelBreakdowns(
        from entries: [CostUsageDailyReport.Entry]) -> [CostUsageDailyReport.ModelBreakdown]?
    {
        let summaries = CostUsageDailyReport.modelCostSummaries(from: entries)
        return summaries.isEmpty ? nil : Self.sortedModelBreakdowns(summaries)
    }
}
