import Foundation
#if canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

extension CostUsageScanner {
    /// Source qualification only. The collecting machine decides whether custom rates override it.
    static func codexAutoReviewIsIncludedInPlan(
        model: String, timestampUnixMs: Int64?, hasCreatorAccount: Bool) -> Bool
    {
        hasCreatorAccount
            && timestampUnixMs.map { $0 >= 1_791_270_000_000 } == true // 2026-10-06 00:00 PDT.
            && CostUsagePricing.normalizeCodexModel(model) == "codex-auto-review"
    }

    struct CodexRowCostBreakdown {
        var standardCostUSD: Double = 0
        var priorityCostUSD: Double = 0
        var ultrafastCostUSD: Double = 0
        var ultrafastTokens = 0
        var sawUltrafastCost = false
        var standardTokens: Int = 0
        var priorityTokens: Int = 0
        var sawStandardCost = false
        var sawPriorityCost = false
        var hasUnstableTokenRows = false
        var hasTokenOverflow = false
        var hasIncompletePricing = false
        /// Requests with tokens whose cost is known; marked or unresolvable requests are counted separately.
        var pricedRequestCount = 0
        var unpricedRequestCount = 0

        var optionalStandardCostUSD: Double? {
            self.sawStandardCost ? self.standardCostUSD : nil
        }

        var optionalPriorityCostUSD: Double? {
            self.sawPriorityCost ? self.priorityCostUSD : nil
        }

        var optionalStandardTokens: Int? {
            self.standardTokens > 0 ? self.standardTokens : nil
        }

        var optionalPriorityTokens: Int? {
            self.priorityTokens > 0 ? self.priorityTokens : nil
        }

        var totalCostUSD: Double? {
            guard self.sawStandardCost || self.sawPriorityCost || self.sawUltrafastCost else { return nil }
            return self.standardCostUSD + self.priorityCostUSD + self.ultrafastCostUSD
        }

        var hasModeSplit: Bool {
            self.sawPriorityCost || self.priorityTokens > 0
        }

        mutating func add(_ row: CodexUsageRow, cost: Double?, isPriority: Bool) {
            let (tokenCount, tokenOverflow) = max(0, row.input).addingReportingOverflow(max(0, row.output))
            let hasTokens = row.input > 0 || row.cached > 0 || row.output > 0
            self.hasTokenOverflow = self.hasTokenOverflow || tokenOverflow
            if hasTokens, row.eventIndex == nil {
                self.hasUnstableTokenRows = true
            }
            let isUltrafast = row.pricingMode == "ultrafast"
            if isUltrafast {
                Self.add(tokenCount, to: &self.ultrafastTokens, overflowed: &self.hasTokenOverflow)
            } else if isPriority {
                Self.add(tokenCount, to: &self.priorityTokens, overflowed: &self.hasTokenOverflow)
            } else {
                Self.add(tokenCount, to: &self.standardTokens, overflowed: &self.hasTokenOverflow)
            }
            // Retained history without proven pricing stays unknown; current list prices are not its price.
            let isMarkedUnpriced = (row.unpricedTokens ?? 0) > 0
            guard !isMarkedUnpriced, let cost else {
                self.hasIncompletePricing = self.hasIncompletePricing || isMarkedUnpriced || hasTokens
                if hasTokens { self.unpricedRequestCount += 1 }
                return
            }
            if hasTokens { self.pricedRequestCount += 1 }
            if isUltrafast {
                self.ultrafastCostUSD += cost
                self.sawUltrafastCost = true
            } else if isPriority {
                self.priorityCostUSD += cost
                self.sawPriorityCost = true
            } else {
                self.standardCostUSD += cost
                self.sawStandardCost = true
            }
        }

        mutating func merge(_ other: Self) {
            self.standardCostUSD += other.standardCostUSD
            self.priorityCostUSD += other.priorityCostUSD
            self.ultrafastCostUSD += other.ultrafastCostUSD
            self.sawStandardCost = self.sawStandardCost || other.sawStandardCost
            self.sawPriorityCost = self.sawPriorityCost || other.sawPriorityCost
            self.sawUltrafastCost = self.sawUltrafastCost || other.sawUltrafastCost
            self.hasUnstableTokenRows = self.hasUnstableTokenRows || other.hasUnstableTokenRows
            self.hasTokenOverflow = self.hasTokenOverflow || other.hasTokenOverflow
            self.hasIncompletePricing = self.hasIncompletePricing || other.hasIncompletePricing
            self.pricedRequestCount += other.pricedRequestCount
            self.unpricedRequestCount += other.unpricedRequestCount
            Self.add(other.standardTokens, to: &self.standardTokens, overflowed: &self.hasTokenOverflow)
            Self.add(other.priorityTokens, to: &self.priorityTokens, overflowed: &self.hasTokenOverflow)
            Self.add(other.ultrafastTokens, to: &self.ultrafastTokens, overflowed: &self.hasTokenOverflow)
        }

        private static func add(_ count: Int, to tokens: inout Int, overflowed: inout Bool) {
            let (total, overflow) = tokens.addingReportingOverflow(count)
            overflowed = overflowed || overflow
            if !overflow { tokens = total }
        }

        /// The rows account for exactly the group's billed tokens, so their per-request costs describe it.
        func coversGroup(canonicalTotalTokens: Int) -> Bool {
            !self.hasUnstableTokenRows && !self.hasTokenOverflow
                && CheckedSum.integers([self.standardTokens, self.priorityTokens, self.ultrafastTokens])
                == canonicalTotalTokens
        }
    }

    // MARK: - File cache construction

    static func needsCodexPricingMetadata(_ usage: CostUsageFileUsage, range: CostUsageDayRange) -> Bool {
        guard usage.storedAggregates == nil,
              usage.codexCostCacheComplete != true || self.needsCodexModeSplitCache(usage),
              let rows = usage.codexRequests?.requiredRows,
              !rows.isEmpty else { return false }
        return rows.contains {
            range.contains($0.day)
        }
    }

    static func needsCodexModeSplitCache(_ usage: CostUsageFileUsage) -> Bool {
        let hasStandardCost = !(usage.codexStandardCostNanos?.isEmpty ?? true)
        let hasPriorityCost = !(usage.codexPriorityCostNanos?.isEmpty ?? true)
        let hasStandardTokens = !(usage.codexStandardTokens?.isEmpty ?? true)
        let hasPriorityTokens = !(usage.codexPriorityTokens?.isEmpty ?? true)

        // Token maps are also the completion marker for models with no known pricing.
        guard hasStandardTokens || hasPriorityTokens
            || usage.codexRequests?.requiredRows.contains(where: { $0.pricingMode == "ultrafast" }) == true
        else { return true }
        return (hasStandardCost && !hasStandardTokens) || (hasPriorityCost && !hasPriorityTokens)
    }

    static func codexFileUsageWithPricingMetadata(
        _ usage: CostUsageFileUsage,
        context: CodexFileScanContext) -> CostUsageFileUsage
    {
        self.codexFileUsageWithPricingMetadata(
            usage,
            range: context.range,
            priorityTurns: context.resources.priorityTurns)
    }

    static func codexFileUsageWithPricingMetadata(
        _ usage: CostUsageFileUsage,
        range: CostUsageDayRange,
        priorityTurns: [String: CodexPriorityTurnMetadata]) -> CostUsageFileUsage
    {
        guard let rows = usage.codexRequests?.requiredRows, !rows.isEmpty else { return usage }
        let migratedRows = rows.filter { range.scans($0.day) }
        guard !migratedRows.isEmpty else { return usage }

        let modeTokens = Self.codexModeTokenMaps(
            rows: migratedRows,
            range: range,
            priorityTurns: priorityTurns)
        var updated = usage
        updated.codexCostNanos = Self.mergeMissingMaps(
            usage.codexCostNanos,
            Self.codexCostNanos(rows: migratedRows, range: range))
        updated.codexPrioritySurchargeNanos = nil
        updated.codexStandardCostNanos = nil
        updated.codexPriorityCostNanos = nil
        updated.codexStandardTokens = Self.mergeMissingMaps(
            usage.codexStandardTokens,
            modeTokens.standard)
        updated.codexPriorityTokens = Self.mergeMissingMaps(
            usage.codexPriorityTokens,
            modeTokens.priority)
        updated.codexCostCacheComplete = true
        updated.codexTurnIDs = Self.mergeCodexTurnIDs(usage.codexTurnIDs, rows: migratedRows)
        updated.codexRequests = .loaded(Self.codexRowsWithPricingMetadata(rows, priorityTurns: priorityTurns))
        return updated.refreshingCodexWorkspaceUsageFingerprint()
    }

    static func codexRowsWithPricingMetadata(
        _ rows: [CodexUsageRow],
        priorityTurns: [String: CodexPriorityTurnMetadata],
        preservingPricingFrom previousRow: (CodexUsageRow) -> CodexPricingEvidence? = { _ in nil }) -> [CodexUsageRow]
    {
        rows.map { row in
            var row = row
            if let previous = previousRow(row) {
                if previous.isUnpriced == true {
                    let (tokens, overflow) = row.input.addingReportingOverflow(row.output)
                    row.unpricedTokens = overflow ? Int.max : max(1, tokens)
                }
                row.pricingModel = row.pricingModel ?? previous.pricingModel
                row.pricingMode = row.pricingMode ?? previous.pricingMode
            }
            if row.pricingMode == "ultrafast" {
                row.pricingModel = row.pricingModel ?? row.model
                return row
            }
            let priorityMetadata = row.turnID.flatMap { priorityTurns[$0] }
            let isPriority = priorityMetadata != nil || row.pricingMode == "priority"
            row.pricingModel = priorityMetadata.map { Self.codexPriorityPricingModel(for: row, priorityMetadata: $0) }
                ?? row.pricingModel
                ?? row.model
            row.pricingMode = isPriority ? "priority" : "standard"
            return row
        }
    }

    static func codexCostNanos(
        rows: [CodexUsageRow],
        range: CostUsageDayRange) -> [String: [String: Int64]]?
    {
        var out: [String: [String: Int64]] = [:]
        for row in rows where range.contains(row.day) {
            guard let cost = row.knownCostNanos else { continue }
            out[row.day, default: [:]][row.model, default: 0] += cost
        }
        return out.isEmpty ? nil : out
    }

    static func codexModeTokenMaps(
        rows: [CodexUsageRow],
        range: CostUsageDayRange,
        priorityTurns: [String: CodexPriorityTurnMetadata]) -> (
        standard: [String: [String: Int]]?,
        priority: [String: [String: Int]]?)
    {
        var standardTokens: [String: [String: Int]] = [:]
        var priorityTokens: [String: [String: Int]] = [:]

        for row in rows {
            guard range.contains(row.day), row.pricingMode != "ultrafast" else { continue }
            guard let tokenCount = CheckedSum.integers([row.input, row.output]) else { return (nil, nil) }
            let priorityMetadata = row.turnID.flatMap { priorityTurns[$0] }
            let isPriority = priorityMetadata != nil || row.pricingMode == "priority"

            if isPriority {
                guard let total = CheckedSum.integers([priorityTokens[row.day]?[row.model] ?? 0, tokenCount])
                else { return (nil, nil) }
                priorityTokens[row.day, default: [:]][row.model] = total
            } else {
                guard let total = CheckedSum.integers([standardTokens[row.day]?[row.model] ?? 0, tokenCount])
                else { return (nil, nil) }
                standardTokens[row.day, default: [:]][row.model] = total
            }
        }

        return (
            standardTokens.isEmpty ? nil : standardTokens,
            priorityTokens.isEmpty ? nil : priorityTokens)
    }

    static func codexTurnIDs(rows: [CodexUsageRow]) -> [String]? {
        self.mergeCodexTurnIDs(nil, rows: rows)
    }

    static func mergeCodexTurnIDs(_ existing: [String]?, rows: [CodexUsageRow]) -> [String]? {
        var ids = Set(existing ?? [])
        ids.formUnion(rows.compactMap(\.turnID))
        return ids.sorted()
    }

    static func mergeCodexRows(
        _ existing: [CodexUsageRow]?,
        rows: [CodexUsageRow],
        sessionId: String?) -> [CodexUsageRow]?
    {
        var merged = (existing ?? []).filter { $0.eventIndex != nil }
        let existingKeys = Set(merged.map { Self.codexUsageRowKey(sessionId: sessionId, row: $0) })
        for row in rows where !existingKeys.contains(Self.codexUsageRowKey(sessionId: sessionId, row: row)) {
            merged.append(row)
        }
        return merged.isEmpty ? nil : merged
    }

    static func cachedCodexRowsNeedIdentityRescan(_ usage: CostUsageFileUsage) -> Bool {
        let rows = usage.codexRequests?.requiredRows ?? []
        return (!usage.days.isEmpty && rows.isEmpty) || rows.contains { $0.eventIndex == nil }
    }

    static func nextCodexUsageRowIndex(_ rows: [CodexUsageRow]?) -> Int {
        guard let rows, !rows.isEmpty else { return 0 }
        if let maxIndex = rows.lazy.compactMap(\.eventIndex).max() {
            return maxIndex + 1
        }
        return rows.count
    }

    /// A completed rowless fragment can retain inventory evidence without suppressing another file's usage.
    /// No accumulator or partial/buffered state may survive here: later growth must reparse from the start
    /// because even out-of-window bare usage can advance ordinals without leaving cached rows.
    static func isCompleteEmptyCodexFragment(_ usage: CostUsageFileUsage) -> Bool {
        usage.days.isEmpty
            && usage.codexRequests?.requiredRows.isEmpty == true
            && usage.codexTokenSnapshots?.isEmpty == true
            && usage.lastTotals == nil
            && usage.lastCountedTotals == nil
            && usage.lastRawTotalsBaseline == nil
            && usage.lastRawTotalsWatermark == nil
            && usage.seenRawTotals?.isEmpty != false
            && usage.codexScanComplete == true
            && usage.parsedBytes == usage.size
            && usage.codexScanTargetSize == usage.size
            && usage.codexJSONLResumeState == nil
            && usage.codexRequestLedger == nil
            && !usage.hasBufferedCodexSubagentLines
            && !usage.hasBufferedCodexUnresolvedForkLines
    }

    static func codexFileDays(rows: [CodexUsageRow]) -> [String: [String: [Int]]] {
        var days: [String: [String: [Int]]] = [:]
        for row in rows {
            let packed = days[row.day]?[row.model] ?? []
            days[row.day, default: [:]][row.model] = Self.addPacked(
                a: packed,
                b: [row.input, row.cached, row.output],
                sign: 1)
        }
        return days
    }

    static func codexFileUsageByFilteringRows(
        _ usage: CostUsageFileUsage,
        rows: [CodexUsageRow],
        context: CodexFileScanContext) -> CostUsageFileUsage
    {
        var days = Self.fileDaysOutsideScanWindow(usage.days, range: context.range)
        let rowsInScanWindow = rows.filter {
            context.range.scans($0.day)
        }
        Self.mergeFileDays(existing: &days, delta: Self.codexFileDays(rows: rowsInScanWindow))
        let modeTokens = Self.codexModeTokenMaps(
            rows: rows,
            range: context.range,
            priorityTurns: context.resources.priorityTurns)

        var updated = usage
        updated.days = days
        updated.codexCostCacheComplete = true
        // Deduplicated copies drop presentation metadata but retain the leaf's pricing eligibility.
        updated.codexSession = usage.codexSession?.hasCreatorAccount.map {
            CostUsageCodexSessionMetadata(hasCreatorAccount: $0)
        }
        updated.claudeRows = nil
        updated.codexReadRetryBufferPresence = nil
        updated.codexParserRevision = CostUsageFileUsage.currentCodexParserRevision
        updated.codexCostNanos = Self.mergeMaps(
            Self.mapOutsideScanWindow(usage.codexCostNanos, range: context.range),
            Self.codexCostNanos(rows: rows, range: context.range))
        updated.codexPrioritySurchargeNanos = nil
        updated.codexStandardCostNanos = nil
        updated.codexPriorityCostNanos = nil
        updated.codexStandardTokens = Self.mergeMaps(
            Self.mapOutsideScanWindow(usage.codexStandardTokens, range: context.range), modeTokens.standard)
        updated.codexPriorityTokens = Self.mergeMaps(
            Self.mapOutsideScanWindow(usage.codexPriorityTokens, range: context.range), modeTokens.priority)
        updated.codexTurnIDs = Self.codexTurnIDs(rows: rows)
        updated.codexRequests = .loaded(rows)
        return updated.refreshingCodexWorkspaceUsageFingerprint()
    }

    static func mergeMaps<Value: AdditiveArithmetic>(
        _ existing: [String: [String: Value]]?,
        _ delta: [String: [String: Value]]?) -> [String: [String: Value]]?
    {
        var out = existing ?? [:]
        for (day, models) in delta ?? [:] {
            for (model, value) in models {
                out[day, default: [:]][model, default: .zero] += value
            }
        }
        return out.isEmpty ? nil : out
    }

    static func mergeMissingMaps<Value>(
        _ existing: [String: [String: Value]]?,
        _ delta: [String: [String: Value]]?) -> [String: [String: Value]]?
    {
        var out = existing ?? [:]
        for (day, models) in delta ?? [:] {
            for (model, value) in models where out[day]?[model] == nil {
                out[day, default: [:]][model] = value
            }
        }
        return out.isEmpty ? nil : out
    }

    static func mapOutsideScanWindow<Value>(
        _ map: [String: [String: Value]]?,
        range: CostUsageDayRange) -> [String: [String: Value]]?
    {
        let filtered = (map ?? [:]).filter {
            !range.scans($0.key)
        }
        return filtered.isEmpty ? nil : filtered
    }

    // MARK: - File scan orchestration

    struct CodexFileMetadata: Equatable {
        let path: String
        let mtimeUnixMs: Int64
        let size: Int64
        let fileId: String?
    }

    /// File usage contains a large value-type parser checkpoint. Keep scan inputs
    /// on the heap so nested archive and fork recovery fit on a worker's stack.
    final class CodexFileScanInput {
        let fileURL: URL
        let metadata: CodexFileMetadata
        let cached: CostUsageFileUsage?

        init(fileURL: URL, metadata: CodexFileMetadata, cached: CostUsageFileUsage?) {
            self.fileURL = fileURL
            self.metadata = metadata
            self.cached = cached
        }
    }

    static func codexFileMetadata(fileURL: URL) -> CodexFileMetadata {
        let path = fileURL.path
        var info = stat()
        guard path.withCString({ fstatat(AT_FDCWD, $0, &info, 0) }) == 0 else {
            return CodexFileMetadata(path: path, mtimeUnixMs: 0, size: 0, fileId: nil)
        }
        #if os(Linux)
        let modifiedSeconds = Int64(info.st_mtim.tv_sec)
        let modifiedNanoseconds = Int64(info.st_mtim.tv_nsec)
        #else
        let modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        let modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
        #endif
        return CodexFileMetadata(
            path: path,
            mtimeUnixMs: modifiedSeconds * 1000 + modifiedNanoseconds / 1_000_000,
            size: Int64(info.st_size),
            fileId: "\(info.st_dev):\(info.st_ino)")
    }

    static func dropCachedCodexFile(
        path: String,
        cached: CostUsageFileUsage?,
        cache: inout CostUsageCache)
    {
        if let cached {
            self.applyFileDays(cache: &cache, fileDays: cached.days, sign: -1)
        }
        cache.files.removeValue(forKey: path)
    }

    static func rememberScannedCodexFile(
        input: CodexFileScanInput,
        usage: CostUsageFileUsage,
        rows: [CodexUsageRow],
        context: CodexFileScanContext,
        state: inout CodexScanState)
    {
        if let sessionId = usage.sessionId {
            if usage.codexArchived == true {
                context.resources.fileIndex.rememberArchive(path: input.metadata.path, sessionId: sessionId)
            } else {
                context.resources.fileIndex.remember(fileURL: input.fileURL, sessionId: sessionId)
            }
            if !usage.days.isEmpty {
                state.contributingSessionIds.insert(sessionId)
            }
        }
        Self.rememberCodexRows(
            rows,
            sessionId: usage.sessionId,
            fileIdentity: input.metadata.path,
            state: &state)
        if let fileId = input.metadata.fileId {
            state.seenFileIds.insert(fileId)
        }
    }

    static func keepCachedCodexFileIfFresh(
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState) throws -> Bool
    {
        guard var cached = input.cached, cached.hasCurrentCodexParser,
              !context.sourceRowRecoveryPathKeys.contains(Self.codexPathKey(input.fileURL)) else { return false }
        let parsedBytes = cached.parsedBytes ?? cached.size
        let targetSize = cached.codexScanTargetSize ?? cached.size
        guard cached.codexScanFileId == nil || cached.codexScanFileId == input.metadata.fileId,
              cached.mtimeUnixMs == input.metadata.mtimeUnixMs,
              cached.size == input.metadata.size,
              cached.codexScanComplete != false,
              cached.codexJSONLResumeState == nil,
              parsedBytes >= input.metadata.size,
              parsedBytes >= targetSize,
              cached.sessionId != nil,
              !context.forceFullScan,
              !Self.cachedCodexFileNeedsPriorityRescan(cached, context: context) else { return false }

        let sessionAlreadyContributed = cached.sessionId.map { state.contributingSessionIds.contains($0) } ?? false
        if let parentSessionId = cached.forkedFromId {
            guard let cachedDependencyKey = cached.forkBaselineDependencyKey else { return false }
            if cachedDependencyKey != Self.codexForkDependencyNotRequiredKey {
                guard let currentDependencyKey = try context.resources.inheritedResolver
                    .currentDependencyKey(for: parentSessionId),
                    cachedDependencyKey == currentDependencyKey else { return false }
            }
        }

        if sessionAlreadyContributed {
            try context.resources.scanHistoryHydrator.rememberCopies(
                for: cached.sessionId,
                cache: &cache,
                state: &state)
        } else if cached.storedAggregates != nil {
            state.deferredRowPaths.insert(input.metadata.path)
            Self.rememberScannedCodexFile(input: input, usage: cached, rows: [], context: context, state: &state)
            return true
        }
        cached = cache.files[input.metadata.path] ?? cached
        guard !Self.cachedCodexRowsNeedIdentityRescan(cached) else { return false }
        let cachedRows = cached.codexRequests?.requiredRows ?? []
        if sessionAlreadyContributed, !Self.isCompleteEmptyCodexFragment(cached) {
            guard !cachedRows.isEmpty else { return false }
            // Reconcile resolved forks together. A longer copy scanned first must
            // not evict the indexed owner before the archive handoff is checked.
            if cached.codexForkAccountingState != nil, !cached.days.isEmpty {
                Self.rememberScannedCodexFile(
                    input: input, usage: cached, rows: cachedRows, context: context, state: &state)
                return true
            }
            let uniqueRows = Self.uniqueCodexRows(
                rows: cachedRows,
                sessionId: cached.sessionId,
                fileIdentity: input.metadata.path,
                within: context.range,
                state: &state)
            guard !uniqueRows.isEmpty else {
                Self.dropCachedCodexFile(path: input.metadata.path, cached: cached, cache: &cache)
                return true
            }
            Self.applyFileDays(cache: &cache, fileDays: cached.days, sign: -1)
            let filtered = Self.codexFileUsageByFilteringRows(cached, rows: uniqueRows, context: context)
            cache.files[input.metadata.path] = filtered
            Self.applyFileDays(cache: &cache, fileDays: filtered.days, sign: 1)
            Self.rememberScannedCodexFile(
                input: input,
                usage: filtered,
                rows: uniqueRows,
                context: context,
                state: &state)
            return true
        }

        let current = if Self.needsCodexPricingMetadata(cached, range: context.range) {
            Self.codexFileUsageWithPricingMetadata(cached, context: context)
        } else {
            cached
        }
        cache.files[input.metadata.path] = current
        Self.rememberScannedCodexFile(
            input: input,
            usage: current,
            rows: cachedRows,
            context: context,
            state: &state)
        return true
    }

    static func cachedCodexFileNeedsPriorityRescan(
        _ cached: CostUsageFileUsage,
        context: CodexFileScanContext) -> Bool
    {
        guard let turnIDs = cached.codexTurnIDs else { return context.requiresTurnIDCache }
        guard !context.changedPriorityTurnIDs.isEmpty else { return false }
        return !context.changedPriorityTurnIDs.isDisjoint(with: turnIDs)
    }

    /// Replays any compact fork buffer without reading JSONL when the indexed file is unchanged.
    /// This remains safe for subagents because no appended lineage can change their classification.
    static func isValidatedSameSizeBufferedCodexForkRetry(
        metadata: CodexFileMetadata,
        cached: CostUsageFileUsage) -> Bool
    {
        let startOffset = cached.parsedBytes ?? cached.size
        guard cached.forkedFromId != nil,
              cached.forkBaselineDependencyKey == nil,
              cached.hasBufferedCodexForkRetryLines,
              cached.codexScanComplete != false,
              cached.codexJSONLResumeState == nil,
              cached.codexScanFileId == metadata.fileId,
              startOffset > 0,
              startOffset == metadata.size,
              let anchor = cached.codexTokenIndexAnchor, anchor.indexedBytes == startOffset
        else { return false }
        return Self.codexTokenIndexAnchorMatches(
            anchor, fileURL: URL(fileURLWithPath: metadata.path), metadata: metadata)
    }

    /// Reuses compact ordinary-fork events for a validated appended suffix.
    /// Subagent buffers use the separate frozen-target path, which requires the complete parsed prefix.
    static func isAppendSafeBufferedCodexForkResume(
        metadata: CodexFileMetadata,
        cached: CostUsageFileUsage) -> Bool
    {
        let startOffset = cached.parsedBytes ?? cached.size
        guard cached.codexScanComplete != false,
              cached.forkedFromId != nil,
              cached.codexBufferedSubagentLines?.isEmpty != false,
              cached.codexBufferedUnresolvedForkLines?.isEmpty == false,
              cached.codexJSONLResumeState == nil,
              cached.codexScanFileId != nil,
              cached.codexScanFileId == metadata.fileId,
              startOffset > 0,
              startOffset <= metadata.size,
              let anchor = cached.codexTokenIndexAnchor, anchor.indexedBytes == startOffset
        else { return false }
        return Self.codexTokenIndexAnchorMatches(
            anchor, fileURL: URL(fileURLWithPath: metadata.path), metadata: metadata)
    }

    private static func extendingCodexCheckpoints(
        _ cached: CostUsageFileUsage,
        prefix: [CostUsageCodexTokenSnapshot],
        appended: [CostUsageCodexTokenSnapshot],
        billingState: CostUsageCodexTokenAccumulatorState) -> [CostUsageCodexTokenCheckpoint]
    {
        let checkpoints = cached.codexTokenCheckpoints ?? []
        var state = billingState
        if cached.forkedFromId != nil {
            // Descendants inherit the raw counter. Billing has already subtracted this fork's origin.
            if !prefix.isEmpty, checkpoints.last?.eventIndex != prefix.count - 1 {
                return Self.codexTokenCheckpoints(for: prefix + appended)
            }
            state = checkpoints.last?.state ?? CodexSnapshotAccumulator().state
        }
        return Self.appendingCodexTokenCheckpoints(
            appended, to: checkpoints, startingEventIndex: prefix.count, initialState: state)
    }

    static func appendCodexFileIncrementIfPossible(
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState,
        maxBytesToRead: Int64? = nil) throws -> Bool
    {
        guard let increment = try parseCodexFileIncrement(
            input: input, context: context, maxBytesToRead: maxBytesToRead) else { return false }
        try Self.applyCodexFileIncrement(increment, input: input, context: context, cache: &cache, state: &state)
        return true
    }

    /// Resolving a parent can open a snapshot index deep in the parser. Keep the large checkpoint
    /// values needed to publish the result off that call stack, as for full-file rescans.
    private final class CodexFileIncrement {
        let cached: CostUsageFileUsage
        let delta: CodexParseResult
        let pricing: [CodexSourcePricingKey: CodexPricingEvidence]?
        let billingState: CostUsageCodexTokenAccumulatorState
        let resumesResolvedFork: Bool
        let bufferedResume: Bool
        let replayOnly: Bool

        init(
            cached: CostUsageFileUsage,
            delta: CodexParseResult,
            pricing: [CodexSourcePricingKey: CodexPricingEvidence]?,
            billingState: CostUsageCodexTokenAccumulatorState,
            resumesResolvedFork: Bool,
            bufferedResume: Bool,
            replayOnly: Bool)
        {
            self.cached = cached
            self.delta = delta
            self.pricing = pricing
            self.billingState = billingState
            self.resumesResolvedFork = resumesResolvedFork
            self.bufferedResume = bufferedResume
            self.replayOnly = replayOnly
        }
    }

    private static func parseCodexFileIncrement(
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        maxBytesToRead: Int64?) throws -> CodexFileIncrement?
    {
        try context.checkCancellation?()
        guard let cached = input.cached, cached.hasCurrentCodexParser,
              cached.codexScanFileId == nil || cached.codexScanFileId == input.metadata.fileId,
              cached.sessionId != nil, !context.forceFullScan,
              !context.sourceRowRecoveryPathKeys.contains(Self.codexPathKey(input.fileURL)),
              !Self.cachedCodexFileNeedsPriorityRescan(cached, context: context) else { return nil }
        let sourcePricingForResume = Self.codexSourcePricingForScan(
            cached: cached, metadata: input.metadata, range: context.range, recoveringSourceRows: false)
        if cached.codexPendingSourcePricing?.isEmpty == false, sourcePricingForResume?.isEmpty != false {
            return nil
        }
        if Self.cachedCodexRowsNeedIdentityRescan(cached) {
            return nil
        }
        // Subagent shape depends on the complete lineage prefix. Appended metadata can change an
        // independent counter into a copied-prefix rollout, so a tail-only parse is sound only
        // when the entire parsed prefix remains buffered.
        let startOffset = cached.parsedBytes ?? cached.size
        let resumableTargetSize = Self.codexResumableScanTargetSize(
            metadata: input.metadata,
            cached: cached)
        let isResumablePartial = resumableTargetSize != nil
        let isBufferedForkRetry = Self.isValidatedSameSizeBufferedCodexForkRetry(
            metadata: input.metadata,
            cached: cached)
        let isOrdinaryUnresolvedForkResume = !isBufferedForkRetry
            && Self.isAppendSafeBufferedCodexForkResume(
                metadata: input.metadata,
                cached: cached)
        let isFrozenTargetTail = Self.isValidatedCodexFrozenTargetTail(
            metadata: input.metadata,
            cached: cached)
        // A frozen subagent prefix remains wholly buffered until its observed physical tail is
        // consumed, so extending that buffer cannot publish rows under incomplete lineage.
        let isBufferedSubagentTargetResume = isFrozenTargetTail
            && cached.codexBufferedSubagentLines?.isEmpty == false
        let isBufferedForkResume = isBufferedForkRetry
            || isOrdinaryUnresolvedForkResume
            || isBufferedSubagentTargetResume
        if cached.codexScanComplete == false, !isResumablePartial, !isFrozenTargetTail {
            return nil
        }
        let extendsFork = isFrozenTargetTail && Self.canExtendCodexFork(cached)
        if extendsFork {
            guard try Self.matchesCodexForkPrefix(
                cached, fileURL: input.fileURL, checkCancellation: context.checkCancellation) else { return nil }
        } else if !isResumablePartial, !isBufferedForkResume, try Self.parseCodexSessionMetadata(
            fileURL: input.fileURL,
            checkCancellation: context.checkCancellation)?.isSubagentThread == true
        {
            return nil
        }
        let initialCountedTotals = cached.lastCountedTotals ?? cached.lastTotals
        let hasLedgerUsage = cached.codexRequestLedgerState?.responseIDs.isEmpty == false
        let initialRawTotalsBaseline = cached.lastRawTotalsBaseline ?? cached.lastTotals
        let initialHasDivergentTotals = cached.hasDivergentTotals ?? (cached.lastTotals == nil)
        let initialAccumulatorState = CostUsageCodexTokenAccumulatorState(
            countedTotals: initialCountedTotals,
            rawTotalsBaseline: initialRawTotalsBaseline,
            sawDivergentTotals: initialHasDivergentTotals,
            rawTotalsWatermark: cached.lastRawTotalsWatermark,
            seenRawTotals: cached.seenRawTotals ?? [],
            sawInterleavedTotals: cached.hasInterleavedTotals ?? false)
        // Correctness-critical interleave state is watermark + interleaved flag (+ counted/raw).
        // `seenRawTotals` is optional precision only and must not gate incremental resume (#2037).
        let hasIncompleteInterleaveState =
            (cached.hasInterleavedTotals == true && cached.lastRawTotalsWatermark == nil)
            || (cached.lastRawTotalsWatermark != nil && cached.hasInterleavedTotals == nil)
            || (initialHasDivergentTotals && cached.lastRawTotalsWatermark == nil)
        let canAppend = (isFrozenTargetTail || input.metadata.size > cached.size)
            && (cached.forkedFromId == nil || extendsFork)
            && (initialCountedTotals != nil || hasLedgerUsage)
            && !hasIncompleteInterleaveState
        guard startOffset > 0, startOffset <= input.metadata.size,
              isResumablePartial || isBufferedForkResume || canAppend,
              let nextUsageRowIndex = cached.codexNextUsageRowIndex else { return nil }
        let resumesResolvedFork = cached.forkedFromId != nil && !cached.hasBufferedCodexForkRetryLines
        if resumesResolvedFork {
            // Rebuild an older partial fork once, before a timestamp-less row can be skipped.
            guard isResumablePartial || extendsFork, cached.codexForkAccountingState?.appendContext != nil,
                  try Self.canResumeCodexForkAccounting(cached, context: context) else { return nil }
        }
        let delta = try Self.parseCodexFileCancellable(
            fileURL: input.fileURL,
            range: context.range,
            startOffset: startOffset,
            initialModel: cached.lastModel,
            initialSessionID: cached.sessionId,
            initialTotals: initialCountedTotals,
            initialRawTotalsBaseline: initialRawTotalsBaseline,
            initialRawTotalsWatermark: cached.lastRawTotalsWatermark,
            initialSeenRawTotals: cached.seenRawTotals ?? [],
            initialHasDivergentTotals: initialHasDivergentTotals,
            initialHasInterleavedTotals: cached.hasInterleavedTotals ?? false,
            initialCodexTurnID: cached.lastCodexTurnID,
            initialCodexUsageRowIndex: nextUsageRowIndex,
            initialBufferedSubagentLines: cached.codexBufferedSubagentLines,
            initialBufferedUnresolvedForkLines: cached.codexBufferedUnresolvedForkLines,
            initialJSONLResumeState: cached.codexJSONLResumeState,
            initialForkAccountingState: resumesResolvedFork ? cached.codexForkAccountingState : nil,
            initialRequestLedgerState: cached.codexRequestLedgerState,
            initialRequestLedgerRows: cached.codexRequests?.requiredRows ?? [],
            scanTargetSize: resumableTargetSize ?? input.metadata.size,
            maxBytesToRead: maxBytesToRead,
            shouldStopReading: context.scanBudget.map { budget in
                { bytesRead in budget.shouldYield(additionalBytes: bytesRead) }
            },
            inheritedResolver: context.resources.inheritedResolver,
            checkCancellation: context.checkCancellation)
        if resumesResolvedFork {
            guard let fork = delta.forkAccountingState,
                  fork.metadata.forkedFromId == cached.forkedFromId, fork.metadata.sessionId == cached.sessionId,
                  !extendsFork || fork.inheritedTotals == cached.codexForkAccountingState?.inheritedTotals
            else { return nil }
        } else if delta.forkedFromId != nil, !isResumablePartial, !isBufferedForkResume {
            return nil
        }
        return CodexFileIncrement(
            cached: cached,
            delta: delta,
            pricing: sourcePricingForResume,
            billingState: initialAccumulatorState,
            resumesResolvedFork: resumesResolvedFork,
            bufferedResume: isBufferedForkResume,
            replayOnly: isBufferedForkResume && startOffset == input.metadata.size)
    }

    private static func applyCodexFileIncrement(
        _ increment: CodexFileIncrement,
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState) throws
    {
        let cached = increment.cached
        let delta = increment.delta
        let migrated = Self.codexFileUsageWithPricingMetadata(cached, context: context)
        var fileUsage = Self.codexParsedFile(delta, input: input, context: context)
        fileUsage.forkedFromId = fileUsage.forkedFromId ?? migrated.forkedFromId
        let sessionId = fileUsage.sessionId
        // Buffered replay must preserve a newly unresolved dependency so post-parent retry runs.
        if increment.resumesResolvedFork || (!increment.bufferedResume && fileUsage.forkBaselineDependencyKey == nil) {
            fileUsage.forkBaselineDependencyKey = migrated.forkBaselineDependencyKey
        }
        let sessionAlreadyContributed = sessionId.map { state.contributingSessionIds.contains($0) } ?? false
        let cachedRows = (cached.codexRequests?.requiredRows ?? []).filter {
            !context.range.scans($0.day) || ($0.eventIndex.map { !delta.replacedLegacyRowIndices.contains($0) } ?? true)
        }
        try context.resources.scanHistoryHydrator.rememberCopies(for: sessionId, cache: &cache, state: &state)
        let retainedCachedRows: [CodexUsageRow]
        if sessionAlreadyContributed {
            retainedCachedRows = Self.uniqueCodexRows(
                rows: cachedRows,
                sessionId: sessionId,
                fileIdentity: input.metadata.path,
                within: context.range,
                state: &state)
        } else {
            Self.rememberCodexRows(
                cachedRows,
                sessionId: sessionId,
                fileIdentity: input.metadata.path,
                state: &state)
            retainedCachedRows = cachedRows
        }
        let uniqueRows = Self.uniqueCodexRows(
            rows: delta.rows,
            sessionId: sessionId,
            fileIdentity: input.metadata.path,
            state: &state)
        var pendingPricing = Self.codexPendingReplayPrices(
            cached: cached, metadata: input.metadata, sessionId: sessionId, validatedContinuation: true)
        var sourcePricing = increment.pricing
        if sourcePricing != nil, let observedSessionId = delta.sessionId, observedSessionId != cached.sessionId {
            sourcePricing = [:]
        }
        let classifiedUniqueRows = Self.codexRowsWithRetainedPricing(
            uniqueRows,
            source: (sourcePricing, delta, cached.codexPendingSourcePricingAnchor?.indexedBytes),
            pendingPricing: &pendingPricing,
            sessionId: sessionId,
            priorityTurns: context.resources.priorityTurns)
        context.workRecorder?.record(processed: uniqueRows.count, repriced: classifiedUniqueRows.count)
        let recoveredCachedRows = Self.codexRowsRecoveringLedgerPricing(
            retainedCachedRows,
            pricing: sourcePricing,
            ledgerLegacyKeys: delta.ledgerLegacyPricingKeys,
            priorityTurns: context.resources.priorityTurns)

        let migratedCached = sessionAlreadyContributed || !delta.replacedLegacyRowIndices.isEmpty
            || recoveredCachedRows != retainedCachedRows
            ? Self.codexFileUsageByFilteringRows(migrated, rows: recoveredCachedRows, context: context)
            : migrated
        if sessionAlreadyContributed, migratedCached.days.isEmpty, uniqueRows.isEmpty,
           fileUsage.codexForkAccountingState == nil, Self.canRetireCodexCopy(fileUsage)
        {
            Self.dropCachedCodexFile(path: input.metadata.path, cached: cached, cache: &cache)
            return
        }
        let uniqueDays = Self.codexFileDays(rows: uniqueRows)

        if sessionAlreadyContributed || !delta.replacedLegacyRowIndices.isEmpty {
            Self.applyFileDays(cache: &cache, fileDays: cached.days, sign: -1)
            Self.applyFileDays(cache: &cache, fileDays: migratedCached.days, sign: 1)
        }
        if !uniqueDays.isEmpty {
            Self.applyFileDays(cache: &cache, fileDays: uniqueDays, sign: 1)
        }

        var mergedDays = migratedCached.days
        Self.mergeFileDays(existing: &mergedDays, delta: uniqueDays)
        let modeTokens = Self.codexModeTokenMaps(
            rows: classifiedUniqueRows,
            range: context.range,
            priorityTurns: context.resources.priorityTurns)
        fileUsage.days = mergedDays
        fileUsage.codexCostNanos = Self.mergeMaps(
            migratedCached.codexCostNanos, Self.codexCostNanos(rows: uniqueRows, range: context.range))
        fileUsage.codexStandardTokens = Self.mergeMaps(migratedCached.codexStandardTokens, modeTokens.standard)
        fileUsage.codexPriorityTokens = Self.mergeMaps(migratedCached.codexPriorityTokens, modeTokens.priority)
        fileUsage.codexTurnIDs = Self.mergeCodexTurnIDs(migratedCached.codexTurnIDs, rows: uniqueRows)
        fileUsage.codexRequests = Self.mergeCodexRows(
            recoveredCachedRows, rows: classifiedUniqueRows, sessionId: sessionId)
            .map(CostUsageFileUsage.RequestRows.loaded)
        let replayOnly = increment.replayOnly
        let prefix = migratedCached.codexTokenSnapshots ?? []
        fileUsage.codexTokenSnapshots = replayOnly ? prefix : prefix + delta.tokenSnapshots
        fileUsage.codexTokenCheckpoints = replayOnly
            ? migratedCached.codexTokenCheckpoints
            : Self.extendingCodexCheckpoints(
                migratedCached, prefix: prefix, appended: delta.tokenSnapshots, billingState: increment.billingState)
        fileUsage.codexTokenTimestampsMonotonic = try Self.appendingCodexTokenTimestampsAreMonotonic(
            replayOnly ? [] : delta.tokenSnapshots,
            to: prefix,
            prefixIsMonotonic: migratedCached.codexTokenTimestampsMonotonic,
            checkCancellation: context.checkCancellation,
            workRecorder: context.workRecorder)
        fileUsage.codexTokenIndexAnchor = Self.codexTokenIndexAnchor(
            fileURL: input.fileURL, indexedBytes: delta.parsedBytes)
        fileUsage = fileUsage.refreshingCodexWorkspaceUsageFingerprint()
        fileUsage.codexNextUsageRowIndex = delta.nextUsageRowIndex
        Self.retainCodexSourcePricing(
            &fileUsage,
            pricing: sourcePricing,
            anchor: cached.codexPendingSourcePricingAnchor)
        fileUsage.codexPendingPricing = pendingPricing.isEmpty
            || (fileUsage.codexScanComplete == true && !fileUsage.hasBufferedCodexForkRetryLines) ? nil : pendingPricing
        cache.files[input.metadata.path] = fileUsage
        Self.rememberScannedCodexFile(
            input: input,
            usage: fileUsage,
            rows: uniqueRows,
            context: context,
            state: &state)
    }

    static func rescanCodexFile(
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState,
        archiveResult: CodexParseResult? = nil,
        retainedArchivePricing: [String: CodexPricingEvidence] = [:],
        maxBytesToRead: Int64? = nil) throws
    {
        try context.checkCancellation?()
        let recoveringSourceRows = context.sourceRowRecoveryPathKeys.contains(Self.codexPathKey(input.fileURL))
        var sourcePricing = Self.codexSourcePricingForScan(
            cached: input.cached,
            metadata: input.metadata,
            range: context.range,
            recoveringSourceRows: recoveringSourceRows)
        if context.dropDeferredCodexRows { sourcePricing = nil }
        let sourceAnchor = Self.codexSourcePricingAnchor(
            cached: input.cached, recoveringSourceRows: recoveringSourceRows)
        let parsed = try archiveResult ?? Self.parseCodexRescan(
            input: input,
            context: context,
            sourcePricingBoundary: sourcePricing?.isEmpty == false ? sourceAnchor?.indexedBytes : nil,
            maxBytesToRead: maxBytesToRead)
        // Codex can move or compress a file before it is opened. Keep what is known; the next scan finds it.
        if archiveResult == nil, sourcePricing == nil
            ? !FileManager.default.fileExists(atPath: input.metadata.path)
            : !FileManager.default.isReadableFile(atPath: input.metadata.path)
        {
            state.deferredCachePaths.insert(input.metadata.path)
            return
        }
        try Self.applyCodexRescan(
            .init(
                parsed: parsed,
                pricing: sourcePricing,
                anchor: sourceAnchor,
                archived: archiveResult != nil,
                retainedArchivePricing: retainedArchivePricing),
            input: input,
            context: context,
            cache: &cache,
            state: &state)
    }

    private final class CodexRescanSource {
        let parsed: CodexParseResult
        let pricing: [CodexSourcePricingKey: CodexPricingEvidence]?
        let anchor: CostUsageCodexTokenIndexAnchor?
        let archived: Bool
        let retainedArchivePricing: [String: CodexPricingEvidence]

        init(
            parsed: CodexParseResult,
            pricing: [CodexSourcePricingKey: CodexPricingEvidence]?,
            anchor: CostUsageCodexTokenIndexAnchor?,
            archived: Bool,
            retainedArchivePricing: [String: CodexPricingEvidence])
        {
            self.parsed = parsed
            self.pricing = pricing
            self.anchor = anchor
            self.archived = archived
            self.retainedArchivePricing = retainedArchivePricing
        }
    }

    /// Detach already billed requests outside this refresh's window when the
    /// physical path starts describing a different session. Never copy scan
    /// checkpoints or inherited counters: these requests are only ledger history.
    private static func retainDisplacedCodexHistory(
        _ usage: CostUsageFileUsage,
        path: String,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState) throws
    {
        // Recovery may read extra days to restore a surviving copy. A different session at
        // this path cannot replace those charges, even if they fall inside the recovery window.
        let range = context.requestedRange
        let days = Self.fileDaysOutsideScanWindow(usage.days, range: range)
        guard !days.isEmpty, let session = usage.sessionId else { return }
        let history = context.resources.scanHistoryHydrator
        try history.loadRows([path], cache: &cache)
        let hydrated = cache.files[path] ?? usage
        let rows = hydrated.codexRequests?.requiredRows.filter { !range.scans($0.day) } ?? []
        // The identity is unique for the displaced generation, and is persisted
        // in the same transaction as the replacement. It cannot be enumerated
        // as a real JSONL or compressed file.
        var retainedPath: String
        repeat {
            retainedPath = path + ".codexbar-retained-" + UUID().uuidString
        } while cache.files[retainedPath] != nil
        var retained = try CostUsageFileUsage(
            mtimeUnixMs: usage.mtimeUnixMs,
            size: 0,
            days: days,
            parsedBytes: 0,
            sessionId: session,
            projectPath: usage.projectPath,
            canonicalProjectPath: usage.canonicalProjectPath,
            codexCostCacheComplete: usage.codexCostCacheComplete,
            codexSession: usage.codexSession,
            codexCostNanos: Self.mapOutsideScanWindow(usage.codexCostNanos, range: range),
            codexPrioritySurchargeNanos: Self.mapOutsideScanWindow(
                usage.codexPrioritySurchargeNanos, range: range),
            codexStandardCostNanos: Self.mapOutsideScanWindow(usage.codexStandardCostNanos, range: range),
            codexPriorityCostNanos: Self.mapOutsideScanWindow(usage.codexPriorityCostNanos, range: range),
            codexStandardTokens: Self.mapOutsideScanWindow(usage.codexStandardTokens, range: range),
            codexPriorityTokens: Self.mapOutsideScanWindow(usage.codexPriorityTokens, range: range),
            codexTurnIDs: Self.codexTurnIDs(rows: rows),
            codexRequests: .loaded(rows),
            codexNextUsageRowIndex: Self.nextCodexUsageRowIndex(rows),
            codexScanFileId: CostUsageFileUsage.retainedCodexHistoryIdentity,
            codexScanTargetSize: 0,
            codexScanComplete: true,
            codexRequestLedger: Self.retainedCodexMirrorLedger(
                rows: rows, usage: hydrated, path: path, history: history),
            codexArchived: true)
        retained = retained.refreshingCodexWorkspaceUsageFingerprint()
        cache.files[retainedPath] = retained
        Self.applyFileDays(cache: &cache, fileDays: days, sign: 1)
        history.update(path: retainedPath, usage: retained)
        Self.rememberCodexRows(rows, sessionId: session, fileIdentity: retainedPath, state: &state)
    }

    // Resolve displaced-file ownership before constructing the replacement
    // usage. Separating this phase avoids keeping large temporary cache values
    // live during archive publication on a small cooperative worker stack.
    // swiftlint:disable:next function_parameter_count
    private static func prepareCodexRescanInput(
        _ input: CodexFileScanInput,
        source: CodexRescanSource,
        sourcePricing: inout [CodexSourcePricingKey: CodexPricingEvidence]?,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState) throws -> CodexFileScanInput
    {
        // A path can be reused by an unrelated session. Never merge its former
        // fork metadata, pricing, or out-of-window rows into the replacement.
        let parsedSessionID = source.parsed.sessionId
        let parsedHasRows = !source.parsed.rows.isEmpty
        let replaceCachedRows = context.dropDeferredCodexRows || input.cached?.hasCurrentCodexParser != true
        var current = input
        if let previousID = input.cached?.sessionId, let parsedID = parsedSessionID, previousID != parsedID {
            if let cached = input.cached, !replaceCachedRows {
                try Self.retainDisplacedCodexHistory(
                    cached, path: input.metadata.path, context: context, cache: &cache, state: &state)
            }
            if input.cached?.days.isEmpty == false {
                context.resources.scanHistoryHydrator.invalidateForkCopies(
                    of: previousID, replacing: input.metadata.path, cache: &cache)
            }
            current = CodexFileScanInput(fileURL: input.fileURL, metadata: input.metadata, cached: nil)
            // An empty recovery map marks unknown historical prices. New requests
            // belong to a different session and should use normal pricing.
            sourcePricing = nil
        } else if let cached = input.cached, let session = parsedSessionID, cached.sessionId == session,
                  cached.days.isEmpty == false,
                  input.metadata.size < cached.size || (cached.codexScanFileId != nil
                      && input.metadata.fileId != nil && cached.codexScanFileId != input.metadata.fileId)
                  || (input.metadata.mtimeUnixMs != cached.mtimeUnixMs
                      && context.resources.scanHistoryHydrator.lostForkRows(
                          cached,
                          session: session,
                          path: input.metadata.path,
                          parsed: source.parsed.rows,
                          range: context.range))
        {
            // The former owner can keep the same session ID while losing requests.
            context.resources.scanHistoryHydrator.invalidateForkCopies(
                of: session, replacing: input.metadata.path, cache: &cache)
        }
        if sourcePricing != nil,
           (parsedSessionID != nil && parsedSessionID != input.cached?.sessionId)
           || (parsedSessionID == nil && parsedHasRows)
        {
            sourcePricing = [:]
        }
        return current
    }

    /// Keep the cache update's large file values off the stack while parsing
    /// a fork, which can resolve its parent synchronously on the same worker.
    private static func applyCodexRescan(
        _ source: CodexRescanSource,
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState) throws
    {
        let parsed = source.parsed
        var sourcePricing = source.pricing
        let sourceAnchor = source.anchor
        // Legacy rows can combine events that the corrected parser splits; do not merge them back.
        let replaceCachedRows = context.dropDeferredCodexRows || input.cached?.hasCurrentCodexParser != true
        if let cached = input.cached {
            self.applyFileDays(cache: &cache, fileDays: cached.days, sign: -1)
        }
        let current = try Self.prepareCodexRescanInput(
            input,
            source: source,
            sourcePricing: &sourcePricing,
            context: context,
            cache: &cache,
            state: &state)
        let migratedCached = replaceCachedRows ? nil : current.cached.map {
            sourcePricing == nil ? Self.codexFileUsageWithPricingMetadata($0, context: context) : $0
        }
        var usageDays = Self.fileDaysOutsideScanWindow(migratedCached?.days ?? [:], range: context.range)

        var fileUsage = Self.codexParsedFile(parsed, input: current, context: context)
        let sessionId = fileUsage.sessionId
        var pendingPricing = source.archived ? source.retainedArchivePricing : Self.codexRescanPendingPricing(
            migratedCached: migratedCached,
            metadata: input.metadata,
            sessionId: sessionId,
            preserveCachedRows: sourcePricing == nil && !context.dropDeferredCodexRows)
        let history = context.resources.scanHistoryHydrator
        let parsedUniqueRows: [CodexUsageRow]
        if source.archived, fileUsage.codexForkAccountingState != nil {
            // An earlier archive in this batch may have seen our old tail. The
            // archive reader removed our own entry, so only surviving siblings count.
            var siblings = CodexScanState()
            try history.rememberCopies(for: sessionId, cache: &cache, state: &siblings, includePlain: true)
            parsedUniqueRows = Self.uniqueCodexRows(
                rows: parsed.rows, sessionId: sessionId, fileIdentity: input.metadata.path, state: &siblings)
        } else {
            try history.rememberCopies(for: sessionId, cache: &cache, state: &state)
            parsedUniqueRows = Self.uniqueCodexRows(
                rows: parsed.rows,
                sessionId: sessionId,
                fileIdentity: input.metadata.path,
                deferCrossFileCheck: fileUsage.codexForkAccountingState != nil
                    && history.shouldReconcileForkRows(path: input.metadata.path, session: sessionId),
                state: &state)
        }
        let uniqueRows = Self.codexRowsWithRetainedPricing(
            parsedUniqueRows,
            source: (sourcePricing, parsed, sourceAnchor?.indexedBytes),
            pendingPricing: &pendingPricing,
            sessionId: sessionId,
            priorityTurns: context.resources.priorityTurns)
        context.workRecorder?.record(processed: uniqueRows.count, repriced: uniqueRows.count)
        let duplicateWithoutUniqueUsage = sessionId.map { state.contributingSessionIds.contains($0) } == true
            && uniqueRows.isEmpty
            && usageDays.isEmpty
            && parsed.bufferedSubagentLines == nil
            && parsed.bufferedUnresolvedForkLines == nil
        let uniqueDays = Self.codexFileDays(rows: uniqueRows)
        Self.mergeFileDays(existing: &usageDays, delta: uniqueDays)
        let modeTokens = Self.codexModeTokenMaps(
            rows: uniqueRows,
            range: context.range,
            priorityTurns: context.resources.priorityTurns)

        fileUsage.days = usageDays
        fileUsage.codexCostNanos = Self.mergeMaps(
            Self.mapOutsideScanWindow(migratedCached?.codexCostNanos, range: context.range),
            Self.codexCostNanos(rows: uniqueRows, range: context.range))
        fileUsage.codexStandardTokens = Self.mergeMaps(
            Self.mapOutsideScanWindow(migratedCached?.codexStandardTokens, range: context.range), modeTokens.standard)
        fileUsage.codexPriorityTokens = Self.mergeMaps(
            Self.mapOutsideScanWindow(migratedCached?.codexPriorityTokens, range: context.range), modeTokens.priority)
        fileUsage.codexTurnIDs = Self.mergeCodexTurnIDs(migratedCached?.codexTurnIDs, rows: uniqueRows)
        fileUsage.codexRequests = .loaded(Self.mergeCodexRows(
            migratedCached?.codexRequests?.requiredRows.filter { !context.range.scans($0.day) },
            rows: uniqueRows,
            sessionId: sessionId) ?? [])
        fileUsage.codexTokenSnapshots = parsed.tokenSnapshots
        fileUsage.codexTokenCheckpoints = Self.codexTokenCheckpoints(for: parsed.tokenSnapshots)
        fileUsage.codexTokenTimestampsMonotonic = try Self.codexTokenTimestampsAreMonotonic(
            parsed.tokenSnapshots,
            checkCancellation: context.checkCancellation,
            workRecorder: context.workRecorder)
        if !source.archived {
            fileUsage.codexTokenIndexAnchor = Self.codexTokenIndexAnchor(
                fileURL: input.fileURL, indexedBytes: parsed.parsedBytes)
        } else {
            fileUsage.codexArchived = true
            if fileUsage.codexScanComplete == true, !fileUsage.hasBufferedCodexForkRetryLines {
                // A restored plain sibling has a different identity and reparses from byte zero.
                // Cross-file mirror ownership and turn timing still belong to the archive.
                fileUsage.seenRawTotals = nil
                if let ledger = fileUsage.codexRequestLedgerState {
                    fileUsage.codexRequestLedgerState = CodexRequestLedgerState(
                        mirroredResponses: ledger.mirroredResponses,
                        turnPerformance: ledger.turnPerformance)
                }
            }
        }
        fileUsage = fileUsage.refreshingCodexWorkspaceUsageFingerprint()
        fileUsage.codexNextUsageRowIndex = parsed.nextUsageRowIndex
        Self.retainCodexSourcePricing(&fileUsage, pricing: sourcePricing, anchor: sourceAnchor)
        fileUsage.codexPendingPricing = pendingPricing.isEmpty
            || (fileUsage.codexScanComplete == true && !fileUsage.hasBufferedCodexForkRetryLines) ? nil : pendingPricing
        if !source.archived, duplicateWithoutUniqueUsage, Self.canRetireCodexCopy(fileUsage),
           !parsed.rows.isEmpty || !Self.isCompleteEmptyCodexFragment(fileUsage)
        {
            cache.files.removeValue(forKey: input.metadata.path)
            return
        }
        cache.files[input.metadata.path] = fileUsage
        Self.applyFileDays(cache: &cache, fileDays: fileUsage.days, sign: 1)
        Self.rememberScannedCodexFile(
            input: input,
            usage: fileUsage,
            rows: uniqueRows,
            context: context,
            state: &state)
    }

    private static func codexParsedFile(
        _ parsed: CodexParseResult,
        input: CodexFileScanInput,
        context: CodexFileScanContext) -> CostUsageFileUsage
    {
        let forkBaselineDependencyKey = parsed.archiveForkDependencyKey ?? Self.codexForkBaselineDependencyKey(
            parentSessionId: parsed.forkedFromId,
            dependsOnParentTotals: parsed.dependsOnParentTotals,
            inheritedResolver: context.resources.inheritedResolver)
        let parsedCodexSession = Self.codexRescanSessionMetadata(
            cachedSession: input.cached?.codexSession,
            cachedSessionID: input.cached?.sessionId,
            cachedForkedFromID: input.cached?.forkedFromId,
            parsed: parsed.codexSession)
        let sessionId = parsedCodexSession.sessionId ?? parsed.sessionId ?? input.cached?.sessionId
        let projectPath = parsed.projectPath ?? input.cached?.projectPath
        let canonicalProjectPath = parsed.projectPath.map {
            context.resources.projectPathResolver.canonicalProjectPath(for: $0)
        } ?? input.cached?.canonicalProjectPath ?? context.resources.projectPathResolver
            .canonicalProjectPath(for: projectPath)
        var usage = CostUsageFileUsage(
            mtimeUnixMs: input.metadata.mtimeUnixMs,
            size: input.metadata.size,
            days: [:],
            parsedBytes: parsed.parsedBytes,
            lastModel: parsed.lastModel,
            lastTotals: parsed.lastTotals,
            lastCountedTotals: parsed.lastCountedTotals,
            lastRawTotalsBaseline: parsed.lastRawTotalsBaseline,
            lastRawTotalsWatermark: parsed.lastRawTotalsWatermark,
            seenRawTotals: parsed.seenRawTotals,
            hasDivergentTotals: parsed.hasDivergentTotals,
            hasInterleavedTotals: parsed.hasInterleavedTotals,
            lastCodexTurnID: parsed.lastCodexTurnID,
            sessionId: sessionId,
            forkedFromId: parsedCodexSession.forkedFromId ?? parsed.forkedFromId,
            forkBaselineDependencyKey: forkBaselineDependencyKey,
            projectPath: projectPath,
            canonicalProjectPath: canonicalProjectPath,
            codexCostCacheComplete: true,
            codexSession: parsedCodexSession.isEmpty ? nil : parsedCodexSession,
            codexScanFileId: input.metadata.fileId,
            codexScanTargetSize: parsed.scanTargetSize,
            codexScanComplete: parsed.parsedBytes >= parsed.scanTargetSize && parsed.jsonlResumeState == nil,
            codexJSONLResumeState: parsed.jsonlResumeState,
            codexForkAccountingState: parsed.forkAccountingState,
            codexBufferedSubagentLines: parsed.bufferedSubagentLines,
            codexBufferedUnresolvedForkLines: parsed.bufferedUnresolvedForkLines)
        usage.codexRequestLedgerState = parsed.requestLedgerState
        return usage
    }

    static func codexForkBaselineDependencyKey(
        parentSessionId: String?,
        dependsOnParentTotals: Bool,
        inheritedResolver: CodexInheritedTotalsResolver) -> String?
    {
        guard let parentSessionId else { return nil }
        guard dependsOnParentTotals else { return Self.codexForkDependencyNotRequiredKey }

        // A nil key means the parent changed while its snapshots were read (or no stable
        // snapshot was resolved). Preserve nil so the child cannot be reused on the next scan.
        return inheritedResolver.dependencyKeyUsed(for: parentSessionId)
    }

    static func mergeFileDays(
        existing: inout [String: [String: [Int]]],
        delta: [String: [String: [Int]]],
        sign: Int = 1)
    {
        for (day, models) in delta {
            var dayModels = existing[day] ?? [:]
            for (model, packed) in models {
                let existingPacked = dayModels[model] ?? []
                let merged = self.addPacked(a: existingPacked, b: packed, sign: sign)
                if merged.allSatisfy({ $0 == 0 }) {
                    dayModels.removeValue(forKey: model)
                } else {
                    dayModels[model] = merged
                }
            }

            if dayModels.isEmpty {
                existing.removeValue(forKey: day)
            } else {
                existing[day] = dayModels
            }
        }
    }

    static func fileDaysOutsideScanWindow(
        _ days: [String: [String: [Int]]],
        range: CostUsageDayRange) -> [String: [String: [Int]]]
    {
        days.filter {
            !range.scans($0.key)
        }
    }

    static func applyFileDays(cache: inout CostUsageCache, fileDays: [String: [String: [Int]]], sign: Int) {
        self.mergeFileDays(existing: &cache.days, delta: fileDays, sign: sign)
    }

    static func pruneDays(cache: inout CostUsageCache, sinceKey: String, untilKey: String) {
        for key in cache.days.keys where !CostUsageDayRange.isInRange(dayKey: key, since: sinceKey, until: untilKey) {
            cache.days.removeValue(forKey: key)
        }
    }

    static func pruneForceRescanFilesOutsideWindow(
        cache: inout CostUsageCache,
        range: CostUsageDayRange,
        isForceRescan: Bool)
    {
        guard isForceRescan else { return }
        for key in cache.files.keys {
            guard let old = cache.files[key], old.codexArchived != true, !old.touchesCodexScanWindow(
                sinceKey: range.scanSinceKey,
                untilKey: range.scanUntilKey,
                calendar: range.calendar)
            else { continue }
            Self.dropCachedCodexFile(path: key, cached: old, cache: &cache)
        }
    }

    static func requestedWindowExpandsCache(range: CostUsageDayRange, cache: CostUsageCache) -> Bool {
        guard let cachedSince = cache.scanSinceKey,
              let cachedUntil = cache.scanUntilKey
        else {
            return cache.lastScanUnixMs != 0 || !cache.files.isEmpty || !cache.days.isEmpty
        }
        return range.scanSinceKey < cachedSince || range.scanUntilKey > cachedUntil
    }

    static func addPacked(a: [Int], b: [Int], sign: Int) -> [Int] {
        let len = max(a.count, b.count)
        var out: [Int] = Array(repeating: 0, count: len)
        for idx in 0..<len {
            let next = (a[safe: idx] ?? 0) + sign * (b[safe: idx] ?? 0)
            out[idx] = max(0, next)
        }
        return out
    }

    static func buildCodexReportFromCache(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        modelsDevCacheRoot: URL? = nil,
        priorityTurns: [String: CodexPriorityTurnMetadata]? = nil,
        pricingResolver: CostUsagePricing.CodexResolver? = nil,
        customPricing: CostUsageCustomPricing? = nil,
        onPricedRow: ((CodexUsageRow, Double?, Bool) -> Void)? = nil,
        sessions: [String: CodexReportSums]? = nil,
        includeTemporal: Bool = true,
        includeQuotaSlices: Bool = true,
        modelsDevCatalogLoader: (URL?) -> ModelsDevCatalog? = {
            CostUsagePricing.modelsDevCatalog(cacheRoot: $0)
        }) -> CostUsageDailyReport
    {
        #if DEBUG
        CostUsageStoreTestHooks.current.readWorkRecorder?.recordReportBuild()
        #endif
        let priorityTurns = priorityTurns ?? cache.codexResolvedPriorityTurns ?? [:]
        let customPricing = customPricing ?? CostUsagePricing.customPricingOverlay()
        var entries: [CostUsageDailyReport.Entry] = []
        var temporalBuckets = TemporalBuckets(collectsQuotaSlices: includeQuotaSlices)
        var totalInput = CostUsageDailyReport.OptionalCountAccumulator(0)
        var totalCacheRead = CostUsageDailyReport.OptionalCountAccumulator(0)
        var totalOutput = CostUsageDailyReport.OptionalCountAccumulator(0)
        var totalReasoning = CostUsageDailyReport.OptionalCountAccumulator(0)
        var totalTokens = CostUsageDailyReport.OptionalCountAccumulator(0)
        var (totalCost, costSeen) = (0.0, false)

        let catalog = modelsDevCatalog
            ?? modelsDevCatalogLoader(modelsDevCacheRoot)
            ?? ModelsDevCatalog(providers: [:])
        let pricing = CodexReportPricing(
            priorityTurns: priorityTurns,
            modelsDevCatalog: catalog,
            modelsDevCacheRoot: modelsDevCacheRoot,
            customPricing: customPricing,
            pricingResolver: pricingResolver ?? CostUsagePricing.CodexResolver(catalog: catalog))
        var sums = CodexReportSums()
        let detail: CodexReportDetail = if onPricedRow != nil {
            .rows
        } else {
            includeTemporal && includeQuotaSlices ? .timeline : .sums
        }
        for (path, usage) in cache.files {
            sums.include(sessions?[path] ?? pricing.sums(usage, range: range, keeping: detail))
        }
        let unmeteredByDay = Self.unresolvedForkUnmeteredCounts(
            cache: cache, range: range, sessions: sessions)
        let dayKeys = Set(cache.days.keys).union(unmeteredByDay.keys).filter(range.contains).sorted()
        for day in dayKeys {
            let unmetered = unmeteredByDay[day] ?? 0
            guard let models = cache.days[day] else {
                if let entry = Self.unmeteredForkReportEntry(day: day, unmetered: unmetered) {
                    entries.append(entry)
                }
                continue
            }
            guard let entry = Self.makeCodexBilledDayEntry(
                day: day,
                models: models,
                unmetered: unmetered,
                sums: sums,
                pricing: pricing)
            else { continue }
            entries.append(entry)
            for breakdown in entry.modelBreakdowns ?? [] {
                let packed = models[breakdown.modelName] ?? []
                totalInput.add(packed[safe: 0])
                totalCacheRead.add(packed[safe: 1])
                totalOutput.add(packed[safe: 2])
                totalTokens.add(packed[safe: 0])
                totalTokens.add(packed[safe: 2])
                let group = CodexDayModelKey(day: day, model: breakdown.modelName)
                guard let requests = sums.groups[group] else { continue }
                totalReasoning.merge(requests.reasoning)
                guard includeTemporal else { continue }
                Self.addCodexTemporal(
                    requests,
                    ownerIsClear: !sums.modeOwnershipMismatchGroups.contains(group),
                    includesPlan: breakdown.costUSD != nil,
                    into: &temporalBuckets,
                    onPricedRow: onPricedRow)
            }
            if let entryCost = entry.costUSD {
                totalCost += entryCost
                costSeen = true
            }
        }

        let summary: CostUsageDailyReport.Summary? = entries.isEmpty
            ? nil
            : CostUsageDailyReport.Summary(
                totalInputTokens: totalInput.value,
                totalOutputTokens: totalOutput.value,
                cacheReadTokens: totalCacheRead.value.flatMap { $0 > 0 ? $0 : nil },
                reasoningTokens: totalReasoning.value.flatMap { $0 > 0 ? $0 : nil },
                totalTokens: totalTokens.value,
                totalCostUSD: costSeen && totalCost.isFinite ? totalCost : nil)

        return CostUsageDailyReport(
            data: entries,
            summary: summary,
            hourly: self.sortedHourlyEntries(temporalBuckets.hourly),
            quotaSlices: self.sortedQuotaSlices(temporalBuckets.quotaSlices))
    }

    static func sortedModelBreakdowns(_ breakdowns: [CostUsageDailyReport.ModelBreakdown])
        -> [CostUsageDailyReport.ModelBreakdown]
    {
        breakdowns.sorted { lhs, rhs in
            let lhsCost = lhs.costUSD ?? -1
            let rhsCost = rhs.costUSD ?? -1
            if lhsCost != rhsCost {
                return lhsCost > rhsCost
            }

            let lhsTokens = lhs.totalTokens ?? -1
            let rhsTokens = rhs.totalTokens ?? -1
            if lhsTokens != rhsTokens {
                return lhsTokens > rhsTokens
            }

            return lhs.modelName > rhs.modelName
        }
    }

    static func parseDayKey(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2])
        else { return nil }

        let calendar = CostUsageDayRange.localGregorianCalendar(matching: calendar)
        return DateComponents(
            calendar: calendar, timeZone: calendar.timeZone, year: year, month: month, day: day, hour: 12).date
    }
}

extension Data {
    func containsAscii(_ needle: String) -> Bool {
        guard let n = needle.data(using: .utf8) else { return false }
        guard !n.isEmpty else { return self.range(of: n) != nil }
        guard n.count <= self.count else { return false }
        return self.withUnsafeBytes { haystack in
            n.withUnsafeBytes { pattern in
                guard let base = haystack.baseAddress, let needleBase = pattern.baseAddress else { return false }
                let first = Int32(pattern[0])
                let limit = haystack.count - pattern.count + 1
                var offset = 0
                while offset < limit {
                    guard let candidate = memchr(base.advanced(by: offset), first, limit - offset) else { return false }
                    if memcmp(candidate, needleBase, pattern.count) == 0 { return true }
                    offset = base.distance(to: UnsafeRawPointer(candidate)) + 1
                }
                return false
            }
        }
    }
}

extension [Int] {
    subscript(safe index: Int) -> Int? {
        self.indices.contains(index) ? self[index] : nil
    }
}

extension [UInt8] {
    subscript(safe index: Int) -> UInt8? {
        self.indices.contains(index) ? self[index] : nil
    }
}
