import Foundation

enum CodexLocalProjectUsageIndexer {
    enum IndexError: Error, Equatable {
        case cacheScopeMismatch
    }

    struct Options: Sendable {
        var scannerOptions = CostUsageScanner.Options()
    }

    static func cachedSnapshot(
        now: Date = Date(),
        historyDays: Int = 30,
        options: Options = Options()) -> CodexLocalProjectUsageSnapshot?
    {
        let clampedHistoryDays = max(1, min(365, historyDays))
        let stableScopeSignature = self.stableScopeSignature(options: options.scannerOptions)
        let sidecar = CodexWorkspaceUsageSidecar(cacheRoot: options.scannerOptions.cacheRoot)
        let catalogResult = CodexThreadCatalogReader.loadResult(options: options.scannerOptions)
        let sourceStatus = CodexLocalProjectUsageSourceStatus(catalog: catalogResult.completeness)
        if var snapshot = sidecar.loadLatestSnapshot(
            scopeSignature: stableScopeSignature,
            historyDays: clampedHistoryDays,
            catalog: catalogResult.isComplete ? catalogResult.catalog : nil)
        {
            let artifact = ModelsDevCache.load(now: now, cacheRoot: options.scannerOptions.cacheRoot).artifact
            snapshot.sourceStatus = sourceStatus
            // Without a price list a new load could turn known costs into unknown ones.
            snapshot.isOutdated = artifact != nil
                && !self.isCurrent(snapshot, pricingKey: self.snapshotPricingKey(artifact))
            return snapshot
        }
        return nil
    }

    /// Sessions routed through OpenCode can run Claude models. Their context tiers change what a snapshot shows, not
    /// the imported rows, so the scanner's own key stays the identity of a rollout.
    private static func snapshotPricingKey(_ artifact: ModelsDevCacheArtifact?) -> String {
        CostUsageScanner.codexPricingKey(modelsDevArtifact: artifact?.withClaudeContextTiers())
    }

    /// Every saved snapshot carries the revision it was built from. The index state is shared by all history ranges.
    private static func isCurrent(_ snapshot: CodexLocalProjectUsageSnapshot, pricingKey: String) -> Bool {
        snapshot.modelsAnalytics?.allWorkspaces.indexRevision == self.indexRevision(
            scopeSignature: snapshot.scopeSignature,
            pricingKey: pricingKey,
            rootsFingerprint: snapshot.rootsFingerprint)
    }

    private static func indexRevision(
        scopeSignature: String,
        pricingKey: String?,
        rootsFingerprint: [String: Int64]) -> String
    {
        let roots = rootsFingerprint.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return ([scopeSignature, CostUsageStore.cacheGeneration, pricingKey ?? ""] + roots).joined(separator: "|")
    }

    static func loadSnapshot(
        now: Date = Date(),
        historyDays: Int = 30,
        forceRefresh: Bool = false,
        options: Options = Options(),
        progress: (@Sendable (CodexLocalProjectUsageIndexProgress) -> Void)? = nil,
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) throws -> CodexLocalProjectUsageSnapshot
    {
        let refreshSignpost = CodexModelsTelemetry.begin("IndexRefresh")
        defer { CodexModelsTelemetry.end("IndexRefresh", id: refreshSignpost) }
        let clampedHistoryDays = max(1, min(365, historyDays))
        let until = now
        var scannerOptions = options.scannerOptions
        if forceRefresh {
            scannerOptions.refreshMinIntervalSeconds = 0
        }
        let since = scannerOptions.calendar.date(
            byAdding: .day,
            value: -(clampedHistoryDays - 1),
            to: now) ?? now
        let comparisonSince = self.modelsAnalyticsScanStart(
            since: since,
            until: until,
            calendar: scannerOptions.calendar)

        progress?(CodexLocalProjectUsageIndexProgress(phase: .scanningLogs))
        _ = try CostUsageScanner.loadDailyReportCancellable(
            provider: .codex,
            since: comparisonSince,
            until: until,
            now: now,
            options: scannerOptions,
            buildCodexReport: false,
            checkCancellation: checkCancellation)
        try checkCancellation?()

        var cache = CostUsageStoreAccess.readWithoutTokenSnapshots(
            cacheRoot: scannerOptions.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: scannerOptions),
            calendar: scannerOptions.calendar)
        let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: scannerOptions)
        // Sidecar rehydration stamps the requested roots, so validate the scanner cache before importing it.
        guard cache.roots == rootsFingerprint else {
            throw IndexError.cacheScopeMismatch
        }
        let modelsDevLoad = ModelsDevCache.load(now: now, cacheRoot: scannerOptions.cacheRoot)
        cache.codexPricingKey = CostUsageScanner.codexPricingKey(modelsDevArtifact: modelsDevLoad.artifact)
        let snapshotPricingKey = self.snapshotPricingKey(modelsDevLoad.artifact)
        let catalogResult = CodexThreadCatalogReader.loadResult(options: scannerOptions)
        let catalog = catalogResult.catalog
        let sourceStatus = CodexLocalProjectUsageSourceStatus(catalog: catalogResult.completeness)
        let sidecar = CodexWorkspaceUsageSidecar(cacheRoot: scannerOptions.cacheRoot)
        if !forceRefresh {
            if var snapshot = sidecar.loadLatestSnapshot(
                scopeSignature: self.stableScopeSignature(options: scannerOptions),
                historyDays: clampedHistoryDays,
                rootsFingerprint: rootsFingerprint,
                cache: cache,
                catalog: catalogResult.isComplete ? catalog : nil),
                self.isCurrent(snapshot, pricingKey: snapshotPricingKey)
            {
                CodexModelsTelemetry.cacheHit(historyDays: clampedHistoryDays)
                snapshot.sourceStatus = sourceStatus
                return snapshot
            }
        }

        // Import only scanner-derived deltas, then aggregate from the
        // sidecar's normalized rows. The raw cache remains the cursor and
        // cumulative-token authority; it is no longer the aggregation source.
        try sidecar.synchronizeSources(
            cache: cache,
            catalog: catalog,
            catalogIsComplete: catalogResult.isComplete)
        var sidecarCache = try sidecar.usageCache(roots: rootsFingerprint)
        sidecarCache.codexPricingKey = snapshotPricingKey
        let snapshot = try self.buildSnapshotFromCostCache(
            now: now,
            historyDays: clampedHistoryDays,
            since: since,
            until: until,
            options: scannerOptions,
            cacheOverride: sidecarCache,
            modelsDevCatalogOverride: modelsDevLoad.artifact?.catalog,
            catalogOverride: catalog,
            sourceStatus: sourceStatus,
            progress: progress,
            checkCancellation: checkCancellation)
        progress?(CodexLocalProjectUsageIndexProgress(phase: .saving))
        try sidecar.saveSnapshot(snapshot, cache: cache, catalog: catalog)
        return snapshot
    }

    static func buildSnapshotFromCostCache(
        now: Date = Date(),
        historyDays: Int = 30,
        since: Date,
        until: Date,
        options: CostUsageScanner.Options = CostUsageScanner.Options(),
        cacheOverride: CostUsageCache? = nil,
        modelsDevCatalogOverride: ModelsDevCatalog? = nil,
        catalogOverride: CodexThreadCatalog? = nil,
        sourceStatus: CodexLocalProjectUsageSourceStatus = .complete,
        progress: (@Sendable (CodexLocalProjectUsageIndexProgress) -> Void)? = nil,
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) throws -> CodexLocalProjectUsageSnapshot
    {
        let clampedHistoryDays = max(1, min(365, historyDays))
        let range = CostUsageScanner.CostUsageDayRange(
            since: since,
            until: until,
            calendar: options.calendar)
        let cache = cacheOverride ?? CostUsageStoreAccess.readWithoutTokenSnapshots(
            cacheRoot: options.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: options),
            calendar: options.calendar)
        let catalog = catalogOverride ?? CodexThreadCatalogReader.load(options: options)
        let modelsDevCatalog = modelsDevCatalogOverride
            ?? CostUsagePricing.modelsDevCatalog(now: now, cacheRoot: options.cacheRoot)
        let pricing = PricingContext(
            modelsDevCatalog: modelsDevCatalog?.withClaudeContextTiers(),
            dayTotalsCatalog: modelsDevCatalog,
            cacheRoot: options.cacheRoot)
        let rootsFingerprint = CostUsageScanner.codexRootsFingerprint(options: options)
        let scopeSignature = self.stableScopeSignature(options: options)

        guard cache.roots == rootsFingerprint else {
            // The cost cache belongs to a different Codex home. Publishing an
            // empty replacement would erase a still-valid last-complete view.
            throw IndexError.cacheScopeMismatch
        }

        let indexed = try self.sessionBuckets(
            from: cache,
            range: range,
            context: SessionBucketContext(catalog: catalog, pricing: pricing),
            progress: progress,
            checkCancellation: checkCancellation)
        let sessionBuckets = indexed.sessionBuckets
        let sessions = sessionBuckets.values.map { bucket in
            let topModel = self.topModel(from: bucket.summary.models)
            return CodexLocalSessionUsage(
                id: bucket.id,
                projectId: bucket.project.id,
                displayTitle: self.sessionTitle(
                    explicitTitle: bucket.title,
                    startedAt: bucket.startedAt,
                    latestActivity: bucket.latestActivity,
                    model: topModel),
                cwd: bucket.cwd,
                startedAt: bucket.startedAt,
                latestActivity: bucket.latestActivity,
                totals: bucket.summary.total.tokens,
                costEstimate: bucket.summary.total.costEstimate,
                topModel: bucket.catalogModel ?? topModel,
                daily: self.dailyPoints(from: bucket.summary.days))
        }.sorted(by: self.sortSessions)

        var topSessions: [String: [CodexLocalSessionUsage]] = [:]
        for session in sessions where (topSessions[session.projectId]?.count ?? 0) < 5 {
            topSessions[session.projectId, default: []].append(session)
        }
        var global = Summary()
        let projectBuckets = Dictionary(grouping: sessionBuckets.values, by: \.project.id)
        let projects = projectBuckets.values.map { buckets in
            var summary = Summary()
            var latestActivity: Date?
            for bucket in buckets {
                summary.merge(bucket.summary)
                latestActivity = self.later(latestActivity, bucket.latestActivity)
            }
            global.merge(summary)
            let project = buckets[0].project
            let breakdowns = self.modelBreakdowns(from: summary.models)
            return CodexLocalProjectUsage(
                id: project.id,
                displayName: project.displayName,
                path: project.path,
                totals: summary.total.tokens,
                costEstimate: summary.total.costEstimate,
                sessionCount: buckets.count,
                latestActivity: latestActivity,
                topModel: breakdowns.first?.model,
                topSessions: topSessions[project.id] ?? [],
                modelBreakdowns: breakdowns,
                daily: self.dailyPoints(from: summary.days))
        }.sorted(by: self.sortProjects)

        return try CodexLocalProjectUsageSnapshot(
            updatedAt: now,
            historyDays: clampedHistoryDays,
            scopeSignature: scopeSignature,
            rootsFingerprint: rootsFingerprint,
            indexedFileCount: indexed.indexedFiles,
            skippedFileCount: indexed.skippedFiles,
            total: global.total.tokens,
            projects: projects,
            sessions: sessions,
            modelBreakdowns: self.modelBreakdowns(from: global.models),
            daily: self.dailyPoints(from: global.days),
            sourceStatus: sourceStatus,
            modelsAnalytics: self.modelsAnalyticsPayload(
                context: ModelsAnalyticsContext(
                    currentBuckets: sessionBuckets,
                    cache: cache,
                    catalog: catalog,
                    projects: projects,
                    sourceStatus: sourceStatus,
                    pricing: pricing),
                window: ModelsAnalyticsWindow(
                    since: since,
                    until: until,
                    generatedAt: now,
                    calendar: options.calendar),
                identity: ModelsAnalyticsIdentity(
                    scopeSignature: scopeSignature,
                    rootsFingerprint: rootsFingerprint),
                checkCancellation: checkCancellation))
    }
}

extension CodexLocalProjectUsageIndexer {
    fileprivate struct PricingContext {
        let modelsDevCatalog: ModelsDevCatalog?
        /// For sessions without request rows: several small requests must not add up to a Claude long-context price.
        let dayTotalsCatalog: ModelsDevCatalog?
        let cacheRoot: URL?
    }

    fileprivate struct SessionBucketContext {
        let catalog: CodexThreadCatalog
        let pricing: PricingContext
    }

    fileprivate struct ModelsAnalyticsContext {
        let currentBuckets: [String: SessionBucket]
        let cache: CostUsageCache
        let catalog: CodexThreadCatalog
        let projects: [CodexLocalProjectUsage]
        let sourceStatus: CodexLocalProjectUsageSourceStatus
        let pricing: PricingContext
    }

    fileprivate struct ModelsAnalyticsWindow {
        let since: Date
        let until: Date
        let generatedAt: Date
        let calendar: Calendar
    }

    fileprivate struct ModelsAnalyticsIdentity {
        let scopeSignature: String
        let rootsFingerprint: [String: Int64]
    }

    fileprivate struct Usage {
        var inputTokens = 0
        var cachedInputTokens = 0
        var outputTokens = 0
        var costNanos: Int64?
        var unknownCostTokens = 0

        var totalTokens: Int {
            self.inputTokens + self.outputTokens
        }

        var tokens: CodexLocalUsageTotals {
            CodexLocalUsageTotals(
                inputTokens: self.inputTokens,
                cachedInputTokens: self.cachedInputTokens,
                outputTokens: self.outputTokens,
                totalTokens: self.totalTokens)
        }

        var costEstimate: CodexLocalCostEstimate {
            CodexLocalCostEstimate(
                knownUSD: CodexLocalProjectUsageIndexer.usd(fromNanos: self.costNanos) ?? 0,
                unknownTokens: self.unknownCostTokens)
        }

        mutating func merge(_ other: Usage) {
            self.inputTokens += other.inputTokens
            self.cachedInputTokens += other.cachedInputTokens
            self.outputTokens += other.outputTokens
            self.costNanos = CodexLocalProjectUsageIndexer.addCost(self.costNanos, other.costNanos)
            self.unknownCostTokens += other.unknownCostTokens
        }
    }

    fileprivate struct Summary {
        var total = Usage()
        var models: [String: Usage] = [:]
        var days: [String: Usage] = [:]

        mutating func merge(_ other: Summary) {
            self.total.merge(other.total)
            for (model, usage) in other.models {
                self.models[model, default: Usage()].merge(usage)
            }
            for (day, usage) in other.days {
                self.days[day, default: Usage()].merge(usage)
            }
        }
    }

    fileprivate struct ReadTimePricingTotals {
        var costNanos: Int64?
        var coveredTokens = 0
        var unknownCostTokens = 0
        var hasAuthoritativeCost = false
    }

    fileprivate struct SessionBucket {
        let id: String
        var project: CodexLocalProjectRootResolver.ProjectIdentity
        var cwd: String?
        var title: String?
        var startedAt: Date?
        var latestActivity: Date?
        var catalogModel: String?
        var summary = Summary()
        var modelDailyTotals: [String: [String: Usage]] = [:]
        var usageRows: [CostUsageScanner.CodexUsageRow] = []
        var hasCompleteEventRows = true

        mutating func merge(
            _ usage: CostUsageFileUsage,
            rows: [DailyRow],
            catalog: CodexThreadCatalogEntry?,
            project: CodexLocalProjectRootResolver.ProjectIdentity,
            range: CostUsageScanner.CostUsageDayRange)
        {
            let session = usage.codexSession
            let latest = CodexLocalProjectUsageIndexer
                .date(fromUnixMilliseconds: catalog?.updatedAtUnixMs ?? session?.latestActivityUnixMs)
                ?? usage.days.keys.compactMap(CostUsageDateParser.parse).max()
            let started = CodexLocalProjectUsageIndexer
                .date(fromUnixMilliseconds: catalog?.createdAtUnixMs ?? session?.startedAtUnixMs)
                ?? usage.days.keys.compactMap(CostUsageDateParser.parse).min()
            if CodexLocalProjectUsageIndexer.shouldUseProjectIdentity(project, over: self, latestActivity: latest) {
                self.project = project
            }
            self.cwd = self.cwd ?? catalog?.cwd ?? session?.cwd
            self.title = catalog?.title ?? catalog?.preview ?? session?.title ?? self.title
            self.catalogModel = catalog?.model ?? self.catalogModel
            self.startedAt = CodexLocalProjectUsageIndexer.earlier(self.startedAt, started)
            self.latestActivity = CodexLocalProjectUsageIndexer.later(self.latestActivity, latest)
            for row in rows {
                self.summary.total.merge(row.usage)
                self.summary.models[row.model, default: Usage()].merge(row.usage)
                self.summary.days[row.day, default: Usage()].merge(row.usage)
                self.modelDailyTotals[row.day, default: [:]][row.model, default: Usage()].merge(row.usage)
            }
            if let model = catalog?.model ?? usage.lastModel, !model.isEmpty, self.summary.models[model] == nil {
                self.summary.models[model] = Usage()
            }

            // One aggregate-only file forces the entire session onto the daily fallback.
            if self.hasCompleteEventRows, CodexWorkspaceUsageSidecar.hasCompleteEventDetail(usage) {
                for row in usage.codexRequests?.requiredRows ?? [] where CostUsageScanner.CostUsageDayRange.isInRange(
                    dayKey: row.day, since: range.sinceKey, until: range.untilKey)
                {
                    self.usageRows.append(row)
                }
            } else {
                self.hasCompleteEventRows = false
                self.usageRows.removeAll()
            }
        }
    }

    fileprivate static func sessionBuckets(
        from cache: CostUsageCache,
        range: CostUsageScanner.CostUsageDayRange,
        context: SessionBucketContext,
        progress: (@Sendable (CodexLocalProjectUsageIndexProgress) -> Void)?,
        checkCancellation: CostUsageScanner.CancellationCheck?)
        throws -> (sessionBuckets: [String: SessionBucket], indexedFiles: Int, skippedFiles: Int)
    {
        var indexedFiles = 0
        var skippedFiles = 0
        var sessionBuckets: [String: SessionBucket] = [:]
        let files = cache.files.lazy.filter {
            $0.value.touchesCodexScanWindow(
                sinceKey: range.sinceKey,
                untilKey: range.untilKey,
                calendar: range.calendar)
        }.sorted { $0.key < $1.key }
        progress?(CodexLocalProjectUsageIndexProgress(
            phase: .indexingProjects,
            processedFileCount: 0,
            totalFileCount: files.count))

        for (offset, entry) in files.enumerated() {
            try checkCancellation?()
            let usage = entry.value
            let rows = self.dailyRows(from: usage, range: range, pricing: context.pricing)
            if rows.isEmpty {
                skippedFiles += 1
            } else {
                indexedFiles += 1
                let sessionID = usage.codexSession?.sessionId ?? usage.sessionId
                let catalog = context.catalog.entry(sessionId: sessionID, rolloutPath: entry.key)
                let id = catalog?.id ?? sessionID ?? URL(fileURLWithPath: entry.key).deletingPathExtension()
                    .lastPathComponent
                let cwd = catalog?.cwd ?? usage.codexSession?.cwd
                let project = CodexLocalProjectRootResolver.projectIdentity(for: cwd)
                sessionBuckets[id, default: SessionBucket(id: id, project: project)].merge(
                    usage,
                    rows: rows,
                    catalog: catalog,
                    project: project,
                    range: range)
            }
            let processed = offset + 1
            if processed == 1 || processed == files.count || processed.isMultiple(of: 25) {
                progress?(CodexLocalProjectUsageIndexProgress(
                    phase: .indexingProjects,
                    processedFileCount: processed,
                    totalFileCount: files.count,
                    indexedFileCount: indexedFiles,
                    skippedFileCount: skippedFiles))
            }
        }
        return (sessionBuckets, indexedFiles, skippedFiles)
    }

    fileprivate static func shouldUseProjectIdentity(
        _ identity: CodexLocalProjectRootResolver.ProjectIdentity,
        over bucket: SessionBucket,
        latestActivity: Date?) -> Bool
    {
        guard identity.id != CodexLocalProjectRootResolver.chatsProjectId else {
            return bucket.project.id == CodexLocalProjectRootResolver.chatsProjectId
        }
        guard bucket.project.id != CodexLocalProjectRootResolver.chatsProjectId else {
            return true
        }
        let currentLatest = bucket.latestActivity ?? .distantPast
        let incomingLatest = latestActivity ?? .distantPast
        return incomingLatest >= currentLatest
    }

    fileprivate typealias DailyRow = (day: String, model: String, usage: Usage)

    fileprivate static func dailyRows(
        from usage: CostUsageFileUsage,
        range: CostUsageScanner.CostUsageDayRange,
        pricing: PricingContext) -> [DailyRow]
    {
        var rows: [DailyRow] = []
        let pricingTotals = self.readTimePricingTotals(from: usage, range: range, pricing: pricing)

        for (day, models) in usage.days where CostUsageScanner.CostUsageDayRange
            .isInRange(dayKey: day, since: range.sinceKey, until: range.untilKey)
        {
            for (model, values) in models {
                let modelInput = max(0, values[safe: 0] ?? 0)
                let modelCached = max(0, values[safe: 1] ?? 0)
                let modelOutput = max(0, values[safe: 2] ?? 0)
                let modelTotal = modelInput + modelOutput
                guard modelTotal > 0 else { continue }
                let resolved = pricingTotals[day]?[model]
                let modelCostNanos = resolved?.costNanos
                let uncoveredTokens = max(0, modelTotal - min(modelTotal, resolved?.coveredTokens ?? 0))
                let modelUnknownCostTokens = (resolved?.unknownCostTokens ?? 0)
                    + (resolved?.hasAuthoritativeCost == true ? 0 : uncoveredTokens)
                rows.append((day, model, Usage(
                    inputTokens: modelInput,
                    cachedInputTokens: min(modelCached, modelInput),
                    outputTokens: modelOutput,
                    costNanos: modelCostNanos,
                    unknownCostTokens: modelUnknownCostTokens)))
            }
        }
        return rows
    }

    fileprivate static func readTimePricingTotals(
        from usage: CostUsageFileUsage,
        range: CostUsageScanner.CostUsageDayRange,
        pricing: PricingContext) -> [String: [String: ReadTimePricingTotals]]
    {
        var totals: [String: [String: ReadTimePricingTotals]] = [:]
        let hasRequestRows = usage.codexRequests?.requiredRows.isEmpty == false
        for row in CostUsageScanner.codexRowsForReadTimePricing(usage) where CostUsageScanner.CostUsageDayRange
            .isInRange(dayKey: row.day, since: range.sinceKey, until: range.untilKey)
        {
            let tokenCount = max(0, row.input) + max(0, row.output)
            var value = totals[row.day]?[row.model] ?? ReadTimePricingTotals()
            value.coveredTokens += tokenCount
            value.hasAuthoritativeCost = value.hasAuthoritativeCost || row.knownCostNanos != nil
            let resolvedCost = CostUsageScanner.codexResolvedCostNanos(
                for: row,
                modelsDevCatalog: hasRequestRows ? pricing.modelsDevCatalog : pricing.dayTotalsCatalog,
                modelsDevCacheRoot: pricing.cacheRoot)
            if let resolvedCost {
                value.costNanos = self.addCost(value.costNanos, resolvedCost)
            } else {
                value.unknownCostTokens += tokenCount
            }
            totals[row.day, default: [:]][row.model] = value
        }
        return totals
    }

    static func modelsAnalyticsPeriods(
        since: Date,
        until: Date,
        calendar: Calendar = .current) -> CodexModelsAnalyticsPeriods
    {
        let currentStart = calendar.startOfDay(for: since)
        let currentEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: until)) ?? until
        let current = DateInterval(start: currentStart, end: currentEnd)
        let previousEnd = current.start
        let previousStart = previousEnd.addingTimeInterval(-current.duration)
        return CodexModelsAnalyticsPeriods(
            current: current,
            previous: DateInterval(start: previousStart, end: previousEnd))
    }

    static func modelsAnalyticsScanStart(
        since: Date,
        until: Date,
        calendar: Calendar = .current) -> Date
    {
        let periods = self.modelsAnalyticsPeriods(since: since, until: until, calendar: calendar)
        return calendar.startOfDay(for: periods.previous.start)
    }

    fileprivate static func modelsAnalyticsPayload(
        context: ModelsAnalyticsContext,
        window: ModelsAnalyticsWindow,
        identity: ModelsAnalyticsIdentity,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> CodexModelsAnalyticsPayload
    {
        let aggregationSignpost = CodexModelsTelemetry.begin("SnapshotAggregation")
        defer { CodexModelsTelemetry.end("SnapshotAggregation", id: aggregationSignpost) }
        let periods = self.modelsAnalyticsPeriods(
            since: window.since,
            until: window.until,
            calendar: window.calendar)
        let previousInterval = periods.previous
        let previousRange = CostUsageScanner.CostUsageDayRange(
            since: previousInterval.start,
            until: previousInterval.end.addingTimeInterval(-1),
            calendar: window.calendar)
        let previousBuckets = try self.sessionBuckets(
            from: context.cache,
            range: previousRange,
            context: SessionBucketContext(catalog: context.catalog, pricing: context.pricing),
            progress: nil,
            checkCancellation: checkCancellation).sessionBuckets
        let currentFragments = self.analyticsFragments(
            from: context.currentBuckets.values,
            calendar: window.calendar,
            pricing: context.pricing)
        let previousFragments = self.analyticsFragments(
            from: previousBuckets.values,
            calendar: window.calendar,
            pricing: context.pricing)
        let currentBucketsByProject = Dictionary(grouping: context.currentBuckets.values, by: \.project.id)
        let previousBucketsByProject = Dictionary(grouping: previousBuckets.values, by: \.project.id)
        let currentFragmentsByProject = Dictionary(grouping: currentFragments, by: \.workspaceID)
        let previousFragmentsByProject = Dictionary(grouping: previousFragments, by: \.workspaceID)
        let indexRevision = self.indexRevision(
            scopeSignature: identity.scopeSignature,
            pricingKey: context.cache.codexPricingKey,
            rootsFingerprint: identity.rootsFingerprint)
        let builder = CodexModelsAnalyticsBuilder()
        let source = CodexModelsAnalyticsSource(current: currentFragments, previous: previousFragments)
        let revision = CodexModelsAnalyticsRevision(generatedAt: window.generatedAt, indexRevision: indexRevision)
        // Catalog failures can make workspace attribution incomplete, while aggregate-only
        // cache rows cannot prove exact timestamp-boundary coverage. Treat either condition
        // conservatively so an observed partial period is never presented as a full comparison.
        let metadataIsComplete = context.sourceStatus == .complete
        let currentIsComplete = metadataIsComplete
            && context.currentBuckets.values.allSatisfy(\.hasCompleteEventRows)
        let previousIsComplete = metadataIsComplete
            && previousBuckets.values.allSatisfy(\.hasCompleteEventRows)
        let all = builder.build(CodexModelsAnalyticsRequest(
            source: source,
            scopeID: nil,
            periods: periods,
            revision: revision,
            legacy: self.legacyBaseline(
                current: Array(context.currentBuckets.values),
                previous: Array(previousBuckets.values)),
            currentIsComplete: currentIsComplete,
            previousIsComplete: previousIsComplete))

        let workspaces = Dictionary(uniqueKeysWithValues: context.projects.map { project in
            let projectBuckets = currentBucketsByProject[project.id] ?? []
            let previousProjectBuckets = previousBucketsByProject[project.id] ?? []
            let currentProjectIsComplete = metadataIsComplete
                && projectBuckets.allSatisfy(\.hasCompleteEventRows)
            let previousProjectIsComplete = metadataIsComplete
                && previousProjectBuckets.allSatisfy(\.hasCompleteEventRows)
            return (
                project.id,
                builder.build(CodexModelsAnalyticsRequest(
                    source: CodexModelsAnalyticsSource(
                        current: currentFragmentsByProject[project.id] ?? [],
                        previous: previousFragmentsByProject[project.id] ?? []),
                    scopeID: project.id,
                    periods: periods,
                    revision: revision,
                    legacy: self.legacyBaseline(
                        current: projectBuckets,
                        previous: previousProjectBuckets),
                    currentIsComplete: currentProjectIsComplete,
                    previousIsComplete: previousProjectIsComplete)))
        })
        CodexModelsTelemetry.parity(
            dimensions: all.diagnostics.mismatchDimensions ?? [],
            rowCount: all.rows.count)
        return CodexModelsAnalyticsPayload(allWorkspaces: all, workspaces: workspaces)
    }

    fileprivate static func legacyBaseline(
        current: [SessionBucket],
        previous: [SessionBucket]) -> CodexModelsLegacyBaseline
    {
        struct LegacyModelAggregates {
            var tokens: Int64 = 0
            var costNanos: Int64?
            var unpricedTokens: Int64 = 0
            var sessionIDs: Set<String> = []

            mutating func add(_ usage: Usage, sessionID: String) {
                self.tokens += Int64(usage.totalTokens)
                self.costNanos = CodexLocalProjectUsageIndexer.addCost(self.costNanos, usage.costNanos)
                self.unpricedTokens += Int64(usage.unknownCostTokens)
                self.sessionIDs.insert(sessionID)
            }
        }

        struct LegacyAggregates {
            let tokens: Int64
            let cost: Decimal
            let pricedTokens: Int64
            let unpricedTokens: Int64
            let modelIDs: [String]
            let topModelID: String?
            let sessionReferences: Int
            let models: [CodexModelsLegacyModelBaseline]
        }

        let builder = CodexModelsAnalyticsBuilder()
        func aggregates(_ buckets: [SessionBucket]) -> LegacyAggregates {
            let tokens = Int64(buckets.reduce(0) { $0 + $1.summary.total.totalTokens })
            let costNanos = buckets.reduce(Int64.zero) { $0 + ($1.summary.total.costNanos ?? 0) }
            let unpricedTokens = Int64(buckets.reduce(0) { $0 + $1.summary.total.unknownCostTokens })
            var models: [String: LegacyModelAggregates] = [:]
            for bucket in buckets {
                for (model, totals) in bucket.summary.models {
                    guard totals.totalTokens > 0 else { continue }
                    let canonical = builder.canonicalID(model)
                    models[canonical, default: LegacyModelAggregates()].add(totals, sessionID: bucket.id)
                }
            }
            let topModelID = models.max {
                if $0.value.tokens != $1.value.tokens {
                    return $0.value.tokens < $1.value.tokens
                }
                return $0.key > $1.key
            }?.key
            let modelBaselines = models.sorted { $0.key < $1.key }.map { modelID, values in
                CodexModelsLegacyModelBaseline(
                    modelID: modelID,
                    totalTokens: values.tokens,
                    knownCost: values.costNanos.map { Decimal($0) / 1_000_000_000 },
                    pricedTokens: max(0, values.tokens - values.unpricedTokens),
                    unpricedTokens: values.unpricedTokens,
                    sessionReferences: values.sessionIDs.count)
            }
            return LegacyAggregates(
                tokens: tokens,
                cost: Decimal(costNanos) / 1_000_000_000,
                pricedTokens: max(0, tokens - unpricedTokens),
                unpricedTokens: unpricedTokens,
                modelIDs: modelBaselines.map(\.modelID),
                topModelID: topModelID,
                sessionReferences: models.values.reduce(0) { $0 + $1.sessionIDs.count },
                models: modelBaselines)
        }

        let currentValues = aggregates(current)
        let previousValues = aggregates(previous)
        return CodexModelsLegacyBaseline(
            totalTokens: currentValues.tokens,
            modelIDs: currentValues.modelIDs,
            knownCost: currentValues.cost,
            pricedTokens: currentValues.pricedTokens,
            unpricedTokens: currentValues.unpricedTokens,
            activeModelCount: currentValues.modelIDs.count,
            topModelID: currentValues.topModelID,
            sessionReferenceTotal: currentValues.sessionReferences,
            previousTotalTokens: previousValues.tokens,
            previousKnownCost: previousValues.cost,
            previousUnpricedTokens: previousValues.unpricedTokens,
            previousSessionReferenceTotal: previousValues.sessionReferences,
            currentModels: currentValues.models,
            previousModels: previousValues.models)
    }

    fileprivate static func analyticsFragments(
        from buckets: Dictionary<String, SessionBucket>.Values,
        calendar: Calendar,
        pricing: PricingContext) -> [CodexModelsUsageFragment]
    {
        let calendar = CostUsageScanner.CostUsageDayRange.localGregorianCalendar(matching: calendar)
        return buckets.flatMap { bucket in
            if bucket.hasCompleteEventRows, !bucket.usageRows.isEmpty {
                return bucket.usageRows.compactMap { row -> CodexModelsUsageFragment? in
                    guard let timestampUnixMs = row.timestampUnixMs else { return nil }
                    let timestamp = Date(timeIntervalSince1970: Double(timestampUnixMs) / 1000)
                    let day = calendar.startOfDay(for: timestamp)
                    let inputTokens = max(0, row.input)
                    let outputTokens = max(0, row.output)
                    let totalTokens = Int64(inputTokens + outputTokens)
                    let costNanos = CostUsageScanner.codexResolvedCostNanos(
                        for: row,
                        modelsDevCatalog: pricing.modelsDevCatalog,
                        modelsDevCacheRoot: pricing.cacheRoot)
                    return CodexModelsUsageFragment(
                        workspaceID: bucket.project.id,
                        sessionID: bucket.id,
                        day: day,
                        timestamp: timestamp,
                        rawModelID: row.rawModel ?? row.model,
                        inputTokens: Int64(inputTokens),
                        cachedInputTokens: Int64(max(0, row.cached)),
                        outputTokens: Int64(outputTokens),
                        reasoningTokens: row.reasoning.map(Int64.init),
                        costNanos: costNanos,
                        unpricedTokens: costNanos == nil ? totalTokens : 0)
                }
            }
            return bucket.modelDailyTotals.flatMap { day, models -> [CodexModelsUsageFragment] in
                guard let parsedDate = CostUsageScanner.parseDayKey(day, calendar: calendar) else { return [] }
                let date = calendar.startOfDay(for: parsedDate)
                return models.map { model, totals in
                    CodexModelsUsageFragment(
                        workspaceID: bucket.project.id,
                        sessionID: bucket.id,
                        day: date,
                        rawModelID: model,
                        inputTokens: Int64(totals.inputTokens),
                        cachedInputTokens: Int64(totals.cachedInputTokens),
                        outputTokens: Int64(totals.outputTokens),
                        reasoningTokens: nil,
                        costNanos: totals.costNanos,
                        unpricedTokens: Int64(totals.unknownCostTokens))
                }
            }
        }
    }

    fileprivate static func date(fromUnixMilliseconds unixMs: Int64?) -> Date? {
        guard let unixMs else { return nil }
        return Date(timeIntervalSince1970: Double(unixMs) / 1000)
    }

    fileprivate static func stableScopeSignature(options: CostUsageScanner.Options) -> String {
        "\(CodexLocalDataScope.resolve(options: options).identifier)|timeZone=\(options.calendar.timeZone.identifier)"
    }

    fileprivate static func dailyPoints(from totals: [String: Usage]) -> [CodexLocalUsageDailyPoint] {
        totals.sorted { $0.key < $1.key }.map {
            CodexLocalUsageDailyPoint(
                day: $0.key,
                totalTokens: $0.value.totalTokens,
                cachedInputTokens: $0.value.cachedInputTokens,
                estimatedCostUSD: self.usd(fromNanos: $0.value.costNanos))
        }
    }

    fileprivate static func modelBreakdowns(from modelTotals: [String: Usage])
    -> [CodexLocalUsageModelBreakdown] {
        modelTotals.sorted {
            if $0.value.totalTokens != $1.value.totalTokens {
                return $0.value.totalTokens > $1.value.totalTokens
            }
            return $0.key < $1.key
        }.map {
            CodexLocalUsageModelBreakdown(
                model: $0.key,
                totals: CodexLocalUsageTotals(
                    inputTokens: nil,
                    cachedInputTokens: nil,
                    outputTokens: nil,
                    reasoningOutputTokens: nil,
                    totalTokens: $0.value.totalTokens),
                costEstimate: $0.value.costEstimate)
        }
    }

    fileprivate static func topModel(from modelTotals: [String: Usage]) -> String? {
        modelTotals.max {
            if $0.value.totalTokens != $1.value.totalTokens {
                return $0.value.totalTokens < $1.value.totalTokens
            }
            return $0.key > $1.key
        }?.key
    }

    fileprivate static func sortProjects(_ lhs: CodexLocalProjectUsage, _ rhs: CodexLocalProjectUsage) -> Bool {
        let lTokens = lhs.totals.totalTokens ?? -1
        let rTokens = rhs.totals.totalTokens ?? -1
        if lTokens != rTokens {
            return lTokens > rTokens
        }
        let lCost = lhs.estimatedCostUSD ?? -1
        let rCost = rhs.estimatedCostUSD ?? -1
        if lCost != rCost {
            return lCost > rCost
        }
        if lhs.sessionCount != rhs.sessionCount {
            return lhs.sessionCount > rhs.sessionCount
        }
        if lhs.latestActivity != rhs.latestActivity {
            return (lhs.latestActivity ?? .distantPast) > (rhs.latestActivity ?? .distantPast)
        }
        return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
    }

    fileprivate static func sortSessions(_ lhs: CodexLocalSessionUsage, _ rhs: CodexLocalSessionUsage) -> Bool {
        let lTokens = lhs.totals.totalTokens ?? -1
        let rTokens = rhs.totals.totalTokens ?? -1
        if lTokens != rTokens {
            return lTokens > rTokens
        }
        let lCost = lhs.estimatedCostUSD ?? -1
        let rCost = rhs.estimatedCostUSD ?? -1
        if lCost != rCost {
            return lCost > rCost
        }
        let lDate = lhs.latestActivity ?? .distantPast
        let rDate = rhs.latestActivity ?? .distantPast
        if lDate != rDate {
            return lDate > rDate
        }
        return lhs.id < rhs.id
    }

    fileprivate static func sessionTitle(
        explicitTitle: String?,
        startedAt: Date?,
        latestActivity: Date?,
        model: String?) -> String
    {
        if let explicitTitle = explicitTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitTitle.isEmpty
        {
            return explicitTitle
        }
        let date = latestActivity ?? startedAt
        var parts: [String] = []
        if let date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            parts.append(formatter.string(from: date))
        }
        if let model, !model.isEmpty {
            parts.append(model)
        }
        // Core stores a semantic fallback title, never a UI localization key.
        return parts.isEmpty ? CodexLocalSessionUsage.localChatFallbackTitle : parts.joined(separator: " · ")
    }

    fileprivate static func addCost(_ lhs: Int64?, _ rhs: Int64?) -> Int64? {
        guard let rhs else { return lhs }
        guard let lhs else { return rhs }
        return lhs + rhs
    }

    fileprivate static func earlier(_ lhs: Date?, _ rhs: Date?) -> Date? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return min(lhs, rhs)
    }

    fileprivate static func later(_ lhs: Date?, _ rhs: Date?) -> Date? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return max(lhs, rhs)
    }

    fileprivate static func usd(fromNanos nanos: Int64?) -> Double? {
        guard let nanos else { return nil }
        return Double(nanos) / 1_000_000_000
    }
}
