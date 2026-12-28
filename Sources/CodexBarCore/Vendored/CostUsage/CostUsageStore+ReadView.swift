import Foundation

/// A read-only adapter for the existing report builders and progress semantics. Its scanner-shaped
/// storage is private: omitted parser state must never be handed back to scanner persistence.
struct CostUsageStoreReadView: Sendable {
    enum HistoryCoverage {
        case unavailable
        /// Everything readable was read, but the parent of a fork is missing or an archive cannot be decoded.
        case settledMissingParent
        case established
    }

    private let cache: CostUsageCache
    private let purpose: CostUsageStoreReadPurpose
    private let source: OpenCodeLocalHistoryAdapter.StoredSummary?
    /// The sums a report was loaded for.
    private let sessions: CostUsageScanner.CodexPreparedSessions?

    init(
        cache: CostUsageCache,
        purpose: CostUsageStoreReadPurpose,
        source: OpenCodeLocalHistoryAdapter.StoredSummary? = nil,
        sessions: CostUsageScanner.CodexPreparedSessions? = nil)
    {
        self.cache = cache
        self.purpose = purpose
        self.source = source
        self.sessions = sessions
    }

    var roots: [String: Int64]? {
        self.cache.roots
    }

    var timeZoneIdentifier: String? {
        self.cache.timeZoneIdentifier
    }

    var scanSinceKey: String? {
        self.cache.scanSinceKey
    }

    var scanUntilKey: String? {
        self.cache.scanUntilKey
    }

    var lastScanUnixMs: Int64 {
        self.cache.lastScanUnixMs
    }

    var projectMetadataVersion: Int? {
        self.cache.codexProjectMetadataVersion
    }

    var days: [String: [String: [Int]]] {
        self.cache.days
    }

    var hasPendingScan: Bool {
        self.source?.hasPendingWork == true || self.cache.codexScanCatchUpPending == true
            || self.cache.files.values.contains(where: \.hasPendingCodexScanWork)
    }

    var hasHistory: Bool {
        !self.cache.days.isEmpty || self.source?.hasRows == true
    }

    var scannedSources: CodexHistorySources? {
        self.cache.codexScannedSources
    }

    /// A lookup after a restart continues where the last scan stopped in Codex's log.
    func seedPriorityTurns(options: CostUsageScanner.Options) {
        CostUsageScanner.seedCodexPriorityTurnsMemoIfEmpty(
            self.cache.codexPriorityTurnsCursor,
            databaseURL: CostUsageScanner.resolvedCodexPriorityDatabaseURL(options.codexTraceDatabaseURL))
    }

    /// Whether the report charges each of these turns at the tier recorded for it.
    func hasPriced(_ turns: [String: CostUsageScanner.CodexPriorityTurnMetadata]) -> Bool {
        turns.allSatisfy { self.cache.codexResolvedPriorityTurns?[$0.key] == $0.value }
    }

    func scoped(to roots: [URL]) -> Self {
        let source = self.source?.scope.roots == roots.map(\.standardizedFileURL.path).sorted() ? self.source : nil
        return Self(
            cache: CostUsageScanner.codexCache(self.cache, scopedTo: roots),
            purpose: self.purpose,
            source: source,
            sessions: self.sessions)
    }

    func windowExpandsCache(_ range: CostUsageScanner.CostUsageDayRange) -> Bool {
        CostUsageScanner.requestedWindowExpandsCache(range: range, cache: self.cache)
    }

    func sourceHistoryCovers(_ range: CostUsageScanner.CostUsageDayRange) -> Bool {
        self.source?.covers(range) != false
    }

    func historyCoverageIsEstablished(
        range: CostUsageScanner.CostUsageDayRange,
        rootsFingerprint: [String: Int64]) -> Bool
    {
        self.historyCoverage(range: range, rootsFingerprint: rootsFingerprint) == .established
    }

    func historyCoverage(
        range: CostUsageScanner.CostUsageDayRange,
        rootsFingerprint: [String: Int64]) -> HistoryCoverage
    {
        guard self.sourceHistoryCovers(range),
              self.lastScanUnixMs > 0,
              self.timeZoneIdentifier == range.calendar.timeZone.identifier,
              self.roots == rootsFingerprint,
              !self.windowExpandsCache(range)
        else { return .unavailable }

        let roots = rootsFingerprint.keys.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let scoped = self.scoped(to: roots)
        var hasSettledMissingParent = false
        for usage in scoped.cache.files.values where CostUsageScanner.isUnresolvedMissingParentFork(usage) {
            guard usage.codexScanComplete == true, usage.hasCurrentCodexParser else { return .unavailable }
            guard usage.touchesCodexScanWindow(
                sinceKey: range.sinceKey, untilKey: range.untilKey, calendar: range.calendar)
            else { continue }
            guard usage.forkBaselineDependencyKey != nil else { return .unavailable }
            hasSettledMissingParent = true
        }
        hasSettledMissingParent = hasSettledMissingParent || scoped.cache.files.contains { path, usage in
            CostUsageScanner.CodexArchives.hidesUsage(path: path, usage: usage, range: range)
        }
        let hasPendingScan = scoped.hasPendingScan
        if !hasPendingScan, !hasSettledMissingParent { return .established }

        if let discovery = scoped.cache.codexSessionDiscovery,
           !discovery.isComplete, !discovery.pendingSessionIds.isEmpty || discovery.headScan != nil
        {
            return .unavailable
        }
        // Once discovery finishes and no other work can reach this window, the other reads support a lower bound.
        let provenCoverage: HistoryCoverage = hasSettledMissingParent ? .settledMissingParent : .established
        if !hasPendingScan { return provenCoverage }
        if let day = self.cache.codexArchivesPendingUntil, day >= range.sinceKey { return .unavailable }

        // Omitted day maps and unfinished or unowned work cannot prove absence from this window.
        guard scoped.purpose != .status,
              scoped.cache.files.values.allSatisfy({ usage in
                  usage.codexScanComplete == true && usage.codexCostCacheComplete == true
                      && usage.hasCurrentCodexParser && !usage.hasPendingCodexForkRetry
              }),
              let lookback = self.cache.codexActiveLookbackState,
              lookback.scanSinceKey <= range.scanSinceKey
        else { return .unavailable }
        let rootPaths = Set(roots.map(Self.resolvedCodexPath))
        guard Set(lookback.rootPaths) == rootPaths,
              Set(lookback.completedRootPaths) == rootPaths,
              lookback.legacyRecursivePendingRootPaths.isEmpty,
              Set(lookback.completedCurrentWindowRootPaths ?? []) == rootPaths,
              Set(lookback.completedCurrentWindowFlatRootPaths ?? []) == rootPaths
        else { return .unavailable }

        var filesByResolvedPath: [String: CostUsageFileUsage] = [:]
        for (path, usage) in scoped.cache.files {
            filesByResolvedPath[Self.resolvedCodexPath(URL(fileURLWithPath: path, isDirectory: false))] = usage
        }
        for path in lookback.pendingFilePaths {
            let resolvedPath = Self.resolvedCodexPath(URL(fileURLWithPath: path, isDirectory: false))
            guard let usage = filesByResolvedPath[resolvedPath] else { return .unavailable }
            // Discovery pads both ends by a day. Only billed days in the report can change its migrated total.
            if lookback.cacheWideMigrationQueueActive == true,
               usage.touchesCodexScanWindow(
                   sinceKey: range.sinceKey,
                   untilKey: range.untilKey,
                   calendar: range.calendar)
            {
                return .unavailable
            }
            let fileURL = URL(fileURLWithPath: resolvedPath, isDirectory: false)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
            if CostUsageScanner.codexLogicalTargetHasUnconsumedTail(metadata: metadata, cached: usage)
                || usage.size != metadata.size
                || usage.mtimeUnixMs != metadata.mtimeUnixMs
                || usage.codexScanFileId != metadata.fileId
            {
                return .unavailable
            }
        }

        return provenCoverage
    }

    func previousReport(
        range: CostUsageScanner.CostUsageDayRange,
        rootsFingerprint: [String: Int64]) -> CostUsageCodexPreviousReport?
    {
        guard self.historyCoverage(range: range, rootsFingerprint: rootsFingerprint) == .unavailable else {
            return nil
        }
        return CostUsageScanner.codexPreviousReport(
            cache: self.cache,
            range: range,
            rootsFingerprint: rootsFingerprint)
    }

    private static func resolvedCodexPath(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
    }

    func mergingSource(
        into report: CostUsageDailyReport,
        range: CostUsageScanner.CostUsageDayRange) -> CostUsageDailyReport
    {
        guard let source else { return report }
        return report.merged(with: source.report(range), calendar: range.calendar)
    }

    func reports(
        range: CostUsageScanner.CostUsageDayRange,
        cacheRoot: URL?,
        roots: [URL],
        includeBreakdowns: Bool = true,
        includeProjects: Bool = true,
        includeQuotaSlices: Bool = true)
        -> (daily: CostUsageDailyReport, projects: [CostUsageProjectBreakdown], sessions: [CostUsageSessionBreakdown])
    {
        assert(self.sessions.map { $0.range.sinceKey == range.sinceKey && $0.range.untilKey == range.untilKey } ?? true)
        let result = CostUsageScanner.buildCodexReportProjectionsFromCache(
            cache: self.cache,
            range: range,
            modelsDevCacheRoot: cacheRoot,
            sessionRoots: roots,
            includeBreakdowns: includeBreakdowns,
            includeProjects: includeProjects,
            includeQuotaSlices: includeQuotaSlices,
            prepared: self.sessions)
        return (self.mergingSource(into: result.daily, range: range), result.projects, result.sessions)
    }

    func projectSessionIDs(range: CostUsageScanner.CostUsageDayRange) -> [String: Set<String>] {
        // Session rows deduplicate to the latest file. Ownership must include older files too,
        // even after a thread moves directories. This conservative superset is refresh-only.
        var sessionIDsByPath: [String: Set<String>] = [:]
        for (filePath, usage) in self.cache.files {
            guard let path = usage.projectPath,
                  usage.touchesCodexScanWindow(
                      sinceKey: range.scanSinceKey,
                      untilKey: range.scanUntilKey,
                      calendar: range.calendar) else { continue }
            let id = usage.sessionId ?? URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
            sessionIDsByPath[path, default: []].insert(id)
        }
        return sessionIDsByPath
    }

    func catchUpStatus(
        roots: [URL],
        rootsFingerprint: [String: Int64],
        requiredRange: CostUsageScanner.CostUsageDayRange? = nil) -> CostUsageFetcher.CodexScanCatchUpStatus
    {
        guard self.roots == rootsFingerprint else {
            return .init(pending: false, progressKey: "scope-mismatch")
        }
        let scoped = self.scoped(to: roots)
        let pending = scoped.hasPendingScan
        return .init(
            pending: pending,
            progressKey: CostUsageFetcher.codexScanProgressKey(cache: self.cache, scopedFiles: scoped.cache.files)
                + (scoped.source.map { ":" + $0.progressKey } ?? ""),
            processedBytes: self.cache.codexScanProcessedBytes ?? 0,
            totalBytes: self.cache.codexScanTotalBytes ?? 0,
            completedFiles: self.cache.codexScanCompletedFiles ?? 0,
            totalFiles: self.cache.codexScanTotalFiles ?? 0,
            staleSnapshotUpdatedAt: pending ? self.cache.codexPreviousReport?.updatedAt : nil,
            // A settled missing parent finishes scheduling; publication marks its totals as lower bounds.
            completionIsConfirmed: !pending && requiredRange.map {
                self.historyCoverage(range: $0, rootsFingerprint: rootsFingerprint) != .unavailable
            } == true)
    }
}

extension CostUsageCodexPreviousReport {
    /// The ledger may already contain more rows than the retained report. Only the saved
    /// timestamps describe the original charges. Verify them before publishing any extra rows.
    mutating func reconcileLegacyCosts(
        aggregates: [CostUsageStoreDayAggregate] = [],
        pendingScanAt: Int64? = nil,
        pricingKey: String? = nil,
        readCharges: ([String: CostUsageScanner.RetainedBuckets], Calendar)
            -> [String: CostUsageScanner.CodexRetainedCharges] = { _, _ in
                [:]
            })
        -> Bool
    {
        guard let identifier = self.timeZoneIdentifier, let zone = TimeZone(identifier: identifier)
        else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var keys = CostUsageLocalDayKeyMemo(calendar: calendar)
        var totals: [String: RetainedDay] = [:]
        for slice in self.quotaSlices ?? [] {
            let day = keys.key(
                for: Date(timeIntervalSince1970: Double(slice.timestampUnixMs) / 1000),
                calendar: calendar)
            totals[day, default: RetainedDay()].add(slice)
        }

        // Only fall back outside the saved quota window. Missing or incomplete
        // recent slices are not evidence that a day used hourly retention.
        if let end = self.scanUntilKey.flatMap({ CostUsageScanner.parseDayKey($0, calendar: calendar) }) {
            let cutoff = CostUsageScanner.CostUsageDayRange(since: end, until: end, calendar: calendar)
                .quotaSlicesSinceKey
            for hour in self.hourly ?? [] {
                let entry = hour.hourlyValue
                let day = keys.key(for: entry.hour, calendar: calendar)
                guard day < cutoff, totals[day]?.hourly != false else { continue }
                let slice = CostUsageTimedEntry(
                    timestamp: entry.hour,
                    totalTokens: entry.totalTokens,
                    costUSD: entry.costUSD,
                    tokensAreComplete: entry.tokensAreComplete,
                    costIsComplete: entry.costIsComplete)
                var saved = QuotaSlice(slice)
                saved.costIsComplete = hour.costIsComplete
                totals[day, default: RetainedDay(hourly: true)].add(saved)
            }
        }

        let billed = aggregates.filter { OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: $0.model) }
        let byDay = Dictionary(grouping: billed, by: \.day)
        var targets: [String: CostUsageScanner.RetainedBuckets] = [:]
        var changed = false
        for index in self.data.indices {
            let entry = self.data[index]
            guard let total = totals[entry.date] else { continue }
            let rows = byDay[entry.date] ?? []
            let decision = total.repair(for: entry, aggregates: rows, pending: pendingScanAt != nil)
            switch decision {
            case .keep: continue
            case .correct:
                self.data[index].costUSD = total.cost.value
                changed = true
            case .verify, .verifyAppend:
                targets[entry.date] = total.buckets
                targets[entry.date]?.needsHourlyPrefix = total.hourly && decision == .verifyAppend
            }
        }

        let charges = targets.isEmpty ? [:] : readCharges(targets, calendar)
        var updates: [CostUsageDailyReport.Entry] = []
        var buckets = CostUsageScanner.TemporalBuckets()
        for index in self.data.indices {
            let entry = self.data[index]
            guard let evidence = charges[entry.date], let total = totals[entry.date],
                  let rows = byDay[entry.date], total.matches(evidence, entry: entry, aggregates: rows)
            else { continue }
            // Each saved millisecond already rounded its own subtotal. Once every group
            // matches, use the replayed requests to avoid summing those rounded values again.
            self.data[index].costUSD = evidence.total.value
            changed = true
            // Extra estimates have no retained price. Only extend them under the exact saved rates.
            guard pendingScanAt != nil, !evidence.hasUnpricedAppend, evidence.hasAppend,
                  !evidence.hasNewEstimate || pricingKey == CostUsageScanner.bundledCodexPricingKey,
                  let unmetered = evidence.unmetered,
                  let models = CostUsageStore.days(from: rows)[entry.date],
                  var day = CostUsageScanner.makeCodexBilledDayEntry(
                      day: entry.date,
                      models: models,
                      unmetered: unmetered,
                      sums: evidence.sums,
                      pricing: evidence.pricing),
                  (day.unpricedRequestCount ?? 0) == evidence.unpriced, day.totalTokens != nil, day.costUSD != nil
            else { continue }
            // Vendor-only appends add no list-price comparisons. A matching charge
            // does not tell us whether a saved request used a custom tariff.
            if !evidence.hasNewEstimate {
                day.cacheSavings = entry.cacheSavings
                day.cacheSavings?.isPartial = true
            }
            updates.append(day)
            let timeline = evidence.timeline(original: false)
            for timestamp in timeline.keys.sorted() {
                guard let amounts = timeline[timestamp] else { continue }
                let date = Date(timeIntervalSince1970: Double(timestamp) / 1000)
                let hour = CostUsageScanner.hourStart(for: date, calendar: calendar)
                buckets.hourly[hour, default: .init()].merge(amounts)
                if !total.hourly { buckets.quotaSlices.append((date, amounts)) }
            }
        }
        if changed, self.summary?.totalCostUSD != nil {
            self.summary?.totalCostUSD = Self.windowSummary(for: self.data.map(\.dailyReportValue))?.totalCostUSD
        }
        if let pendingScanAt, let first = updates.first, let last = updates.last,
           let since = CostUsageScanner.parseDayKey(first.date, calendar: calendar),
           let until = CostUsageScanner.parseDayKey(last.date, calendar: calendar)
        {
            let report = CostUsageDailyReport(
                data: updates,
                summary: nil,
                hourly: CostUsageScanner.sortedHourlyEntries(buckets.hourly),
                quotaSlices: CostUsageScanner.sortedQuotaSlices(buckets.quotaSlices))
            self = self.advancing(
                with: report,
                range: .init(since: since, until: until, calendar: calendar),
                updatedAt: max(self.updatedAtUnixMs, pendingScanAt))
        }
        return changed
    }

    private struct RetainedDay {
        var hourly = false

        var buckets: CostUsageScanner.RetainedBuckets {
            let timestamps = Set(self.slices.map(\.timestampUnixMs))
            var tokens: [Int64: Int]?
            if self.hourly {
                tokens = Dictionary(
                    self.slices.map { ($0.timestampUnixMs, $0.totalTokens ?? 0) },
                    uniquingKeysWith: { first, _ in first })
            }
            return .init(timestamps: timestamps, hourTokens: tokens)
        }

        var tokens = CostUsageDailyReport.OptionalCountAccumulator()
        var cost = CostUsageScanner.CodexRowCostBreakdown.CostSum()
        var slices: [QuotaSlice] = []
        var sliceRoundoff = 0.0
        var maxSliceULP = 0.0
        var valid = true
        var hasMissingPrice = false

        mutating func add(_ saved: QuotaSlice) {
            let slice = saved.timedValue
            guard slice.tokensAreComplete, let count = slice.totalTokens,
                  slice.costIsComplete || (saved.costIsComplete == false && count > 0),
                  count > 0 || slice.costUSD == 0
            else {
                self.valid = false
                return
            }
            self.tokens.add(count)
            if count > 0 { self.slices.append(saved) }
            if !slice.costIsComplete { self.hasMissingPrice = true }
            // An incomplete group may still carry the subtotal of its priced requests.
            guard let amount = slice.costUSD else { return }
            guard amount.isFinite, amount >= 0 else {
                self.valid = false
                return
            }
            self.cost.add(amount)
            // Requests at the same millisecond were already summed. Each billable request uses
            // at least one token, so a slice can hide at most count - 1 additions.
            self.sliceRoundoff += Double(max(0, count - 1)) * amount.ulp / 2
            self.maxSliceULP = max(self.maxSliceULP, amount.ulp)
        }

        enum Repair { case keep, correct, verify, verifyAppend }

        func repair(for entry: Entry, aggregates: [CostUsageStoreDayAggregate], pending: Bool) -> Repair {
            let unpriced = entry.unpricedRequestCount ?? 0
            guard self.valid, !self.slices.isEmpty, let tokens = self.tokens.value, tokens == entry.totalTokens,
                  unpriced >= 0, self.hasMissingPrice == (unpriced > 0),
                  let old = entry.costUSD, old > 0,
                  self.cost.value > 0 else { return .keep }
            let input = CheckedSum.integers(aggregates.map { Int($0.inputTokens) })
            let output = CheckedSum.integers(aggregates.map { Int($0.outputTokens) })
            let cached = CheckedSum.integers(aggregates.map { Int($0.cachedTokens) })
            let requests = CheckedSum.integers(aggregates.map { Int($0.requestCount) })
            let sameMix = !aggregates.isEmpty && input == entry.inputTokens && output == entry.outputTokens &&
                cached == (entry.cacheReadTokens ?? 0)
            let covered = sameMix && (requests ?? 0) >= self.slices.count
            let additions = covered ? min(tokens, requests ?? 0) : tokens
            // A long run of small charges can exceed the fast path's relative cap. Only
            // request replay can authorize a repair outside it, or recover a single group.
            guard self.plausibleRoundoff(from: old, to: self.cost.value, additions: additions) else { return .keep }

            // Even a well-conditioned day needs its original timestamps checked before we can
            // distinguish new usage from a replacement ledger.
            if pending, let input, let output, let combined = CheckedSum.integers([input, output]), combined > tokens {
                return .verifyAppend
            }
            // Only a request replay can prove which saved charges were unknown.
            if self.hasMissingPrice { return covered ? .verify : .keep }
            if self.cost.value == old {
                // A large rounded group can carry the same drift as the saved day.
                // Bound its hidden additions using the actual request count when available.
                let hidden = additions - self.slices.count
                guard covered, hidden > 0,
                      Double(hidden) * self.maxSliceULP / 2 + old.ulp >= 0.5 / CostUsageScanner.costScale
                else { return .keep }
                return .verify
            }
            if self.hourly || self.slices.count == 1 || abs(self.cost.value - old) > old * 1e-12 {
                return covered ? .verify : .keep
            }
            let uncertainty = self.sliceRoundoff + max(old.ulp, self.cost.value.ulp)
            if uncertainty < 0.5 / CostUsageScanner.costScale { return .correct }
            guard covered else { return .keep }
            let authoritative = aggregates.allSatisfy {
                $0.standardInputTokens == 0 && $0.standardCachedTokens == 0 && $0.standardOutputTokens == 0 &&
                    $0.priorityInputTokens == 0 && $0.priorityCachedTokens == 0 && $0.priorityOutputTokens == 0 &&
                    $0.ultrafastInputTokens == 0 && $0.ultrafastCachedTokens == 0 && $0.ultrafastOutputTokens == 0
            }
            guard authoritative else { return .verify }
            guard let nanos = CheckedSum.integers(aggregates.map { Int($0.authoritativeCostNanos) }),
                  nanos > 0 else { return .keep }
            // A rounded millisecond subtotal can differ from the integer ledger by
            // one ULP. Let the underlying requests prove or reject that difference.
            return Double(nanos) / CostUsageScanner.costScale == self.cost.value ? .correct : .verify
        }

        private func plausibleRoundoff(from old: Double, to actual: Double, additions: Int) -> Bool {
            guard old.isFinite, actual.isFinite, old >= 0, actual >= 0 else { return false }
            return abs(old - actual) <= Double(additions) * max(old.ulp, actual.ulp) / 2
        }

        private func matchesGroup(
            _ slice: QuotaSlice,
            amounts: CostUsageTemporalTotals?,
            charges: CostUsageScanner.CodexRetainedCharges) -> Bool
        {
            let stamp = slice.timestampUnixMs
            guard let replay = amounts, replay.tokensAreComplete, replay.totalTokens == slice.totalTokens,
                  replay.costIsComplete == slice.timedValue.costIsComplete,
                  let group = charges.originalGroups[stamp] else { return false }
            guard let actual = replay.costUSD, let saved = slice.costUSD else {
                return replay.costUSD == nil && slice.costUSD == nil && slice.costIsComplete == false
            }
            guard actual.isFinite, saved.isFinite else { return false }
            // A single source and model retains its request order. Across sources, two
            // orders round n-1 additions each. If that uncertainty can mask a changed
            // charge, even equal subtotals cannot certify the original prices.
            let terms = self.hourly ? 2 * group.count : group.count
            guard group.mayReorder, terms >= 3 else { return actual == saved }
            let bound = Double(terms - 1) * max(actual.ulp, saved.ulp)
            return bound < 0.5 / CostUsageScanner.costScale && abs(actual - saved) <= bound
        }

        func matches(
            _ charges: CostUsageScanner.CodexRetainedCharges,
            entry: Entry,
            aggregates: [CostUsageStoreDayAggregate]) -> Bool
        {
            guard let old = entry.costUSD,
                  self.plausibleRoundoff(from: old, to: charges.total.value, additions: charges.requests),
                  charges.saved.count == self.slices.count,
                  charges.unpriced == (entry.unpricedRequestCount ?? 0),
                  charges.unpriced == 0 || entry.pricedRequestCount == charges.requests - charges.unpriced,
                  charges.tokens.input == entry.inputTokens, charges.tokens.output == entry.outputTokens,
                  charges.tokens.cached == (entry.cacheReadTokens ?? 0),
                  charges.models.count == aggregates.count else { return false }
            if let count = entry.requestCount, count != charges.requests { return false }
            if let names = entry.modelsUsed, Set(names) != Set(charges.originalModels.keys) { return false }
            for breakdown in entry.modelBreakdowns ?? [] {
                guard let original = charges.originalModels[breakdown.modelName],
                      breakdown.inputTokens.map({ $0 == original.input }) != false,
                      breakdown.outputTokens.map({ $0 == original.output }) != false,
                      original.cached == (breakdown.cacheReadTokens ?? 0) else { return false }
                if let oldCost = breakdown.costUSD {
                    guard let sum = charges.originalCosts[breakdown.modelName],
                          let count = charges.originalModelCounts[breakdown.modelName],
                          self.plausibleRoundoff(from: oldCost, to: sum.value, additions: count)
                    else { return false }
                } else if self.hasMissingPrice, charges.originalCosts[breakdown.modelName] != nil {
                    // A zero-dollar request is priced. It cannot stand in for another model's unknown price.
                    return false
                }
            }
            for row in aggregates {
                guard let mix = charges.models[row.model], mix.input == row.inputTokens,
                      charges.vendorNanos[row.model] == row.authoritativeCostNanos,
                      mix.output == row.outputTokens, mix.cached == row.cachedTokens,
                      charges.counts[row.model] == Int(row.requestCount) else { return false }
            }
            let original = charges.timeline(original: true)
            return self.slices.allSatisfy {
                self.matchesGroup($0, amounts: original[$0.timestampUnixMs], charges: charges)
            }
        }
    }

    func advancing(
        with report: CostUsageDailyReport,
        range: CostUsageScanner.CostUsageDayRange,
        updatedAt: Int64) -> Self
    {
        let prior = Dictionary(self.data.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        let updates = report.data.filter { day in
            (day.totalTokens ?? 0) > (prior[day.date]?.totalTokens ?? 0) &&
                day.preservesCodexCost(prior[day.date]?.costUSD)
        }
        guard !updates.isEmpty else { return self }
        let replaced = Set(updates.map(\.date))
        var keys = CostUsageLocalDayKeyMemo(calendar: range.calendar)
        func replaces(_ ms: Int64) -> Bool {
            let date = Date(timeIntervalSince1970: Double(ms) / 1000)
            return replaced.contains(keys.key(for: date, calendar: range.calendar))
        }

        // Preserve untouched days even for a narrower caller. Replace whole days, never add
        // a cumulative total to an earlier sample of the same session.
        var next = self
        next.data.removeAll { replaced.contains($0.date) }
        next.data.append(contentsOf: updates.map(Entry.init))
        next.data.sort { $0.date < $1.date }
        next.summary = Self.windowSummary(for: next.data.map(\.dailyReportValue)).map(Summary.init)
        next.hourly = ((self.hourly ?? []).filter { !replaces($0.hourUnixMs) }
            + report.hourly.map(HourlyEntry.init).filter { replaces($0.hourUnixMs) })
            .sorted { $0.hourUnixMs < $1.hourUnixMs }
        next.quotaSlices = ((self.quotaSlices ?? []).filter { !replaces($0.timestampUnixMs) }
            + report.quotaSlices.map(QuotaSlice.init).filter { replaces($0.timestampUnixMs) })
            .sorted { $0.timestampUnixMs < $1.timestampUnixMs }
        next.scanSinceKey = min(self.scanSinceKey ?? range.sinceKey, range.sinceKey)
        next.scanUntilKey = max(self.scanUntilKey ?? range.untilKey, range.untilKey)
        next.updatedAtUnixMs = updatedAt
        next.isPartial = true
        return next
    }

    /// Project a validated wider report onto the requested window without changing the stored report.
    func report(in range: CostUsageScanner.CostUsageDayRange) -> CostUsageDailyReport {
        if self.scanSinceKey == range.sinceKey, self.scanUntilKey == range.untilKey {
            return self.report
        }

        func containsDay(_ day: String) -> Bool {
            CostUsageScanner.CostUsageDayRange.isInRange(dayKey: day, since: range.sinceKey, until: range.untilKey)
        }

        var dayKeys = CostUsageLocalDayKeyMemo(calendar: range.calendar)
        func containsTimestamp(_ unixMs: Int64) -> Bool {
            let date = Date(timeIntervalSince1970: Double(unixMs) / 1000)
            return containsDay(dayKeys.key(for: date, calendar: range.calendar))
        }

        let entries = self.data.compactMap { containsDay($0.date) ? $0.dailyReportValue : nil }
        let hourly = (self.hourly ?? []).compactMap { containsTimestamp($0.hourUnixMs) ? $0.hourlyValue : nil }
        let quotaSlices = (self.quotaSlices ?? []).compactMap {
            containsTimestamp($0.timestampUnixMs) ? $0.timedValue : nil
        }
        return CostUsageDailyReport(
            data: entries,
            summary: Self.windowSummary(for: entries),
            hourly: hourly,
            quotaSlices: quotaSlices)
    }

    private static func windowSummary(for entries: [CostUsageDailyReport.Entry]) -> CostUsageDailyReport.Summary? {
        guard !entries.isEmpty else { return nil }
        let summary = CostUsageDailyReport.summary(for: entries)
        // A billed Codex day supplies these counts unless they overflow. An unmetered-only
        // day has no model usage and can coexist with known subtotals from other days.
        let billedDays = entries.filter { $0.modelsUsed?.isEmpty == false }
        func completeCount(_ count: Int?, _ key: KeyPath<CostUsageDailyReport.Entry, Int?>) -> Int? {
            billedDays.allSatisfy { $0[keyPath: key] != nil } ? count : nil
        }

        return CostUsageDailyReport.Summary(
            totalInputTokens: completeCount(summary.totalInputTokens, \.inputTokens),
            totalOutputTokens: completeCount(summary.totalOutputTokens, \.outputTokens),
            cacheReadTokens: summary.cacheReadTokens,
            cacheCreationTokens: summary.cacheCreationTokens,
            reasoningTokens: summary.reasoningTokens,
            totalTokens: completeCount(summary.totalTokens, \.totalTokens),
            totalCostUSD: summary.totalCostUSD)
    }
}

enum CostUsageStoreReadPurpose: Sendable {
    case status
    /// Scoped token totals and coverage only; no per-event history for detailed reports.
    case activity
    case report

    func includes(_ requested: Self) -> Bool {
        self == requested || self == .report || (self == .activity && requested == .status)
    }
}

struct CodexReportViewRequest: Sendable {
    let calendar: Calendar
    let cacheRoot: URL?
    let roots: [URL]
    let range: CostUsageScanner.CostUsageDayRange
    let rootsFingerprint: [String: Int64]
    let sourceScope: OpenCodeLocalHistoryAdapter.ReadScope?
    let requireCompleteHistory: Bool
    let includesQuotaSlices: Bool
}

extension CostUsageStore {
    /// Reads everything but the requests. Only a report needs them.
    func loadCodexReadView(
        calendar: Calendar,
        purpose: CostUsageStoreReadPurpose,
        sourceScope: OpenCodeLocalHistoryAdapter.ReadScope? = nil,
        report: CodexReportViewRequest? = nil) -> CostUsageStoreReadView
    {
        assert((purpose == .report) == (report != nil))
        self.retainedCodexBaseline = nil
        _ = self.removeLegacyCodexArtifactIfPresent()
        let modelsDevCatalog = report.flatMap { CostUsagePricing.modelsDevCatalog(cacheRoot: $0.cacheRoot) }
        return self.withDatabase(default: CostUsageStoreReadView(
            cache: CostUsageCache(),
            purpose: purpose))
        { database in
            let recorder = self.scopedReadWorkRecorderForTesting
            guard let before = try self.databaseStamp(database) else {
                self.retainedCodexRead = nil
                self.requiresReadReopen = true
                return CostUsageStoreReadView(cache: CostUsageCache(), purpose: purpose)
            }
            if let retained = self.retainedCodexRead,
               retained.stamp == before,
               retained.purpose.includes(purpose),
               retained.source?.scope == sourceScope
            {
                guard retained.decoded.timeZoneIdentifier == nil
                    || retained.decoded.timeZoneIdentifier == calendar.timeZone.identifier
                else { return CostUsageStoreReadView(cache: CostUsageCache(), purpose: purpose) }
                recorder?.recordReadViewConversion(database: database)
                return CostUsageStoreReadView(
                    cache: Self.reconciledCodexCache(retained.decoded, persistence: retained.persistence),
                    purpose: retained.purpose,
                    source: retained.source)
            }
            let (snapshot, decoded, sessions, source) = try Self.inReadTransaction(database) {
                let files = try Self.readFiles(database, home: self.home, recorder: recorder)
                let snapshot = try CostUsageStoreSnapshot(
                    metadata: Self.readSingleton(
                        CostUsageStoreMetadata.self, database: database, table: "scan_metadata", home: self.home) ??
                        .empty,
                    files: files,
                    tokenSnapshots: [],
                    usageRows: [],
                    fileDayAggregates: purpose != .status
                        ? Self.readFileDayAggregates(database, path: nil, home: self.home, nativeOnly: true) : [],
                    dayAggregates: purpose != .status && !files.contains(where: \.belongsToOpenCodeLocalHistory)
                        ? Self.readDayAggregates(database, home: self.home, sinceDay: nil, untilDay: nil) : [],
                    forkLineage: Self.readForkLineage(database, path: nil, home: self.home),
                    bufferedLines: [],
                    discoveryState: Self.readSingleton(
                        CostUsageStoreDiscoveryState.self,
                        database: database,
                        table: "discovery_state",
                        home: self.home),
                    lookbackState: Self.readSingleton(
                        CostUsageStoreLookbackState.self, database: database, table: "lookback_state", home: self.home),
                    accumulators: [])
                let decoded = try Self.decodeCodexCache(
                    from: snapshot,
                    recorder: recorder,
                    retryPresence: Self.readRetryBufferPresence(database, home: self.home, recorder: recorder),
                    decodedUsageRows: [:])
                let sessions = try report.map {
                    var sessions = CostUsageScanner.CodexPreparedSessions(
                        range: $0.range,
                        priorityTurns: CostUsageScanner.validatedPriorityTurns(
                            cache: decoded, calendar: calendar),
                        modelsDevCatalog: modelsDevCatalog)
                    let pricing = sessions.pricing()
                    let detail: CostUsageScanner.CodexReportDetail = $0.includesQuotaSlices ? .timeline : .sums
                    // Adding up one session at a time keeps the requests of all others out of memory.
                    try Self.forEachCodexSession(
                        database, home: self.home, recorder: recorder, strings: .init(includesMirrorKeys: false))
                    { session, rows in
                        guard var usage = decoded.files[session.path], usage.codexRequests != nil, !rows.isEmpty
                        else { return }
                        usage.codexRequests = .loaded(rows)
                        sessions.add(usage, path: session.path, pricing: pricing, keeping: detail)
                    }
                    return sessions
                }
                #if DEBUG
                try self.runCodexReadCheckpointForTesting()
                #endif
                let source = try sourceScope.map {
                    try OpenCodeLocalHistoryAdapter.StoredSummary.read(database, scope: $0, purpose: purpose)
                }
                return (snapshot, decoded, sessions, source)
            }
            // A read transaction pins data_version. Cache only a snapshot that is still current
            // after COMMIT so an external writer can never make a stale warm view authoritative.
            let after = try self.databaseStamp(database)
            guard let after, before == after else {
                self.retainedCodexRead = nil
                // Re-enter open-time compatibility validation on the next access, after this handle's use ends.
                self.requiresReadReopen = after == nil
                return CostUsageStoreReadView(cache: CostUsageCache(), purpose: purpose)
            }
            guard snapshot.metadata.timeZoneIdentifier == nil
                || snapshot.metadata.timeZoneIdentifier == calendar.timeZone.identifier
            else { return CostUsageStoreReadView(cache: CostUsageCache(), purpose: purpose) }
            // Identity/anchor reconciliation touches the filesystem; do not pin a SQLite reader during it.
            let persistence = CodexPersistenceState(snapshot: snapshot)
            // Activity is a superset of status and becomes the one bounded warm read state.
            // Detailed reports keep their larger event history transient.
            if purpose != .report {
                self.retainedCodexRead = RetainedCodexRead(
                    decoded: decoded,
                    persistence: persistence,
                    stamp: after,
                    purpose: purpose,
                    source: source)
            }
            recorder?.recordReadViewConversion(database: database)
            return CostUsageStoreReadView(
                cache: Self.reconciledCodexCache(decoded, persistence: persistence),
                purpose: purpose,
                source: source,
                sessions: sessions)
        }
    }

    func loadCodexReportView(_ request: CodexReportViewRequest) -> CostUsageStoreReadView {
        self.retainedCodexBaseline = nil
        _ = self.removeLegacyCodexArtifactIfPresent()
        func read(_ purpose: CostUsageStoreReadPurpose) -> CostUsageStoreReadView {
            self.loadCodexReadView(
                calendar: request.calendar,
                purpose: purpose,
                sourceScope: request.sourceScope,
                report: purpose == .report ? request : nil)
                .scoped(to: request.roots)
        }
        if self.codexReportPrefersActivityPrecheck(request) {
            let activity = read(.activity)
            if activity.previousReport(range: request.range, rootsFingerprint: request.rootsFingerprint) != nil {
                return activity
            }
            if request.requireCompleteHistory,
               activity.historyCoverage(
                   range: request.range,
                   rootsFingerprint: request.rootsFingerprint) == .unavailable
            {
                return activity
            }
        }
        return read(.report)
    }

    private func codexReportPrefersActivityPrecheck(_ request: CodexReportViewRequest) -> Bool {
        self.withDatabase(default: false) { database in
            guard let stamp = try self.databaseStamp(database) else {
                self.retainedCodexRead = nil
                self.requiresReadReopen = true
                return false
            }
            if let retained = self.retainedCodexRead,
               retained.stamp == stamp,
               retained.purpose.includes(.activity),
               retained.source?.scope == request.sourceScope
            {
                guard retained.decoded.timeZoneIdentifier == nil
                    || retained.decoded.timeZoneIdentifier == request.calendar.timeZone.identifier
                else { return false }
                if let previous = retained.decoded.codexPreviousReport,
                   previous.matches(
                       scanSinceKey: request.range.sinceKey,
                       scanUntilKey: request.range.untilKey,
                       timeZoneIdentifier: request.range.calendar.timeZone.identifier,
                       roots: request.rootsFingerprint)
                {
                    return true
                }
                if request.requireCompleteHistory,
                   retained.persistence.metadata.catchUpPending
                   || retained.decoded.files.values.contains(where: \.hasPendingCodexScanWork)
                   || retained.source?.hasPendingWork == true
                {
                    return true
                }
                return false
            }
            guard let metadata = try Self.readSingleton(
                CostUsageStoreMetadata.self,
                database: database,
                table: "scan_metadata",
                home: self.home),
                metadata.timeZoneIdentifier == nil
                || metadata.timeZoneIdentifier == request.calendar.timeZone.identifier
            else { return false }
            if let payload = metadata.previousReportPayload,
               let previous = try? JSONDecoder().decode(CostUsageCodexPreviousReport.self, from: payload),
               previous.matches(
                   scanSinceKey: request.range.sinceKey,
                   scanUntilKey: request.range.untilKey,
                   timeZoneIdentifier: request.range.calendar.timeZone.identifier,
                   roots: request.rootsFingerprint)
            {
                return true
            }
            return request.requireCompleteHistory && metadata.catchUpPending
        }
    }
}
