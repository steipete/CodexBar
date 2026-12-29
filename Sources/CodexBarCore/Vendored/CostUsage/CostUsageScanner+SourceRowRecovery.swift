import Foundation

extension CostUsageScanner {
    static func codexRowsWithRetainedPricing(
        _ rows: [CodexUsageRow],
        source: (pricing: [CodexSourcePricingKey: CodexPricingEvidence]?, parsed: CodexParseResult, target: Int64?),
        pendingPricing: inout [String: CodexPricingEvidence],
        sessionId: String?,
        priorityTurns: [String: CodexPriorityTurnMetadata]) -> [CodexUsageRow]
    {
        if let sourcePricing = source.pricing {
            return self.codexRowsWithSourceRecoveryPricing(
                rows,
                pricing: sourcePricing,
                priorityTurns: priorityTurns,
                sourceBoundary: (source.parsed.rowSourceEndOffsets, sourcePricing.isEmpty ? nil : source.target),
                ledgerLegacyKeys: source.parsed.ledgerLegacyPricingKeys)
        }
        return Self.codexRowsWithPricingMetadata(
            rows,
            priorityTurns: priorityTurns,
            preservingPricingFrom: { row in
                if let key = Self.codexReplayPricingKey(sessionId: sessionId, row: row),
                   let current = pendingPricing.removeValue(forKey: key) { return current }
                return pendingPricing.removeValue(forKey: Self.codexUsageRowKey(sessionId: sessionId, row: row))
            })
    }

    static func retainCodexSourcePricing(
        _ usage: inout CostUsageFileUsage,
        pricing: [CodexSourcePricingKey: CodexPricingEvidence]?,
        anchor: CostUsageCodexTokenIndexAnchor?)
    {
        usage.codexPendingSourcePricing = usage.codexScanComplete == true
            && !usage.hasBufferedCodexForkRetryLines ? nil : pricing
        usage.codexPendingSourcePricingAnchor = usage.codexPendingSourcePricing == nil ? nil : anchor
    }

    static func codexSourcePricingForScan(
        cached: CostUsageFileUsage?,
        metadata: CodexFileMetadata,
        range: CostUsageDayRange,
        recoveringSourceRows: Bool) -> [CodexSourcePricingKey: CodexPricingEvidence]?
    {
        guard let cached else { return nil }
        let startsRecovery = cached.codexPendingSourcePricing == nil
            && (recoveringSourceRows || !cached.hasCurrentCodexParser)
        let pricing = cached.codexPendingSourcePricing ?? (recoveringSourceRows
            ? Self.codexSourceRowRecoveryPricing(cached, range: range) ?? [:]
            : Self.codexParserRevisionMigrationPricing(cached, range: range))
        guard let pricing else { return nil }
        if pricing.isEmpty { return [:] }
        // A same-session replacement can contain identical requests with different historical pricing.
        // Keep an empty recovery map so an invalidated source stays unpriced through subsequent slices.
        let sourceAnchor = Self.codexSourcePricingAnchor(cached: cached, recoveringSourceRows: recoveringSourceRows)
        guard cached.codexScanFileId != nil, cached.codexScanFileId == metadata.fileId,
              metadata.size >= cached.size,
              let sourceAnchor,
              sourceAnchor.indexedBytes <= (cached.codexScanTargetSize ?? cached.size),
              !startsRecovery || sourceAnchor.indexedBytes == (recoveringSourceRows
                  ? cached.size : cached.parsedBytes),
              Self.codexTokenIndexAnchorMatches(
                  sourceAnchor, fileURL: URL(fileURLWithPath: metadata.path), metadata: metadata)
        else { return [:] }
        // Larger append-only logs use bounded anchors. A same-size rewrite outside those windows
        // cannot be distinguished from a touch, so retain no historical pricing in that case.
        if metadata.size == cached.size, metadata.mtimeUnixMs != cached.mtimeUnixMs,
           sourceAnchor.windowStart > 0 { return [:] }
        let parsedBytes = cached.parsedBytes ?? 0
        if startsRecovery || parsedBytes == 0 { return pricing }
        guard let anchor = cached.codexTokenIndexAnchor, anchor.indexedBytes == parsedBytes,
              Self.codexTokenIndexAnchorMatches(
                  anchor,
                  fileURL: URL(fileURLWithPath: metadata.path),
                  metadata: metadata)
        else { return [:] }
        return pricing
    }

    static func codexSourcePricingAnchor(
        cached: CostUsageFileUsage?,
        recoveringSourceRows: Bool) -> CostUsageCodexTokenIndexAnchor?
    {
        guard let cached else { return nil }
        // Pending evidence owns its original boundary, including an empty invalidation map.
        if cached.codexPendingSourcePricing != nil { return cached.codexPendingSourcePricingAnchor }
        return recoveringSourceRows || !cached.hasCurrentCodexParser ? cached.codexTokenIndexAnchor : nil
    }

    static func parseCodexRescan(
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        sourcePricingBoundary: Int64?,
        maxBytesToRead: Int64?) throws -> CodexParseResult
    {
        try parseCodexFileCancellable(
            fileURL: input.fileURL,
            range: context.range,
            scanTargetSize: min(sourcePricingBoundary ?? input.metadata.size, input.metadata.size),
            maxBytesToRead: maxBytesToRead,
            shouldStopReading: context.scanBudget.map { budget in
                { bytesRead in budget.shouldYield(additionalBytes: bytesRead) }
            },
            inheritedResolver: context.resources.inheritedResolver,
            checkCancellation: context.checkCancellation)
    }

    static func codexRescanSessionMetadata(
        cachedSession: CostUsageCodexSessionMetadata?,
        cachedSessionID: String?,
        cachedForkedFromID: String?,
        parsed: CostUsageCodexSessionMetadata) -> CostUsageCodexSessionMetadata
    {
        let metadata = cachedSession ?? CostUsageCodexSessionMetadata(
            sessionId: cachedSessionID,
            forkedFromId: cachedForkedFromID,
            cwd: nil,
            title: nil,
            startedAtUnixMs: nil,
            latestActivityUnixMs: nil)
        return metadata.merging(parsed)
    }

    static func codexArchivePendingPricing(
        cached: CostUsageFileUsage?,
        metadata: CodexFileMetadata,
        sessionId: String?,
        preserveCachedRows: Bool) -> [String: CodexPricingEvidence]
    {
        guard let sessionId, cached?.sessionId == sessionId else { return [:] }
        return Self.codexRescanPendingPricing(
            migratedCached: cached,
            metadata: metadata,
            sessionId: sessionId,
            preserveCachedRows: preserveCachedRows)
    }

    private static let replayPricingPrefix = "replay:"

    /// Old pending prices identify the turn, ordinal, day, model and usage, but have
    /// no timestamp. The incremental reader has verified the file ID, frozen target
    /// and resume anchor. A touch does not invalidate that evidence. A restart does.
    static func codexPendingReplayPrices(
        cached: CostUsageFileUsage?,
        metadata: CodexFileMetadata,
        sessionId: String?,
        validatedContinuation: Bool) -> [String: CodexPricingEvidence]
    {
        guard let cached, let pending = cached.codexPendingPricing, cached.sessionId == sessionId,
              cached.codexScanFileId != nil, cached.codexScanFileId == metadata.fileId else { return [:] }
        if validatedContinuation, cached.codexScanComplete == false || cached.hasBufferedCodexForkRetryLines,
           cached.size <= metadata.size, let offset = cached.parsedBytes, offset > 0,
           cached.codexTokenIndexAnchor?.indexedBytes == offset
        {
            return pending
        }
        return pending.filter { $0.key.hasPrefix(Self.replayPricingPrefix) }
    }

    /// A rewrite can keep the same turn, ordinal and amounts. A legacy
    /// observation's mirror key also covers sub-millisecond timestamps.
    private static func codexReplayPricingKey(sessionId: String?, row: CodexUsageRow) -> String? {
        let key = Self.replayPricingPrefix + Self.codexCrossFileRowKey(sessionId: sessionId, row: row)
        if row.responseID != nil { return key }
        // Old bare rows have only rounded milliseconds. They cannot prove a match after a rewrite.
        guard let observation = row.requestMirrorKeys?.first else { return nil }
        return key + "\u{1F}" + observation
    }

    /// Earlier bare rows have no exact key. A matching tail requires an unchanged
    /// file stamp. After a touch or append, verify the entire original prefix.
    private static func verifiedBareSource(
        _ cached: CostUsageFileUsage?, metadata: CodexFileMetadata, sessionId: String?) -> Bool
    {
        guard let cached, let sessionId, cached.sessionId == sessionId,
              cached.codexArchived != true, cached.codexScanComplete == true,
              let fileID = metadata.fileId, cached.codexScanFileId == fileID,
              cached.size <= metadata.size, let anchor = cached.codexTokenIndexAnchor,
              anchor.indexedBytes == cached.size else { return false }
        if anchor.windowStart > 0, cached.size != metadata.size || cached.mtimeUnixMs != metadata.mtimeUnixMs {
            return false
        }
        return Self.codexTokenIndexAnchorMatches(
            anchor, fileURL: URL(fileURLWithPath: metadata.path), metadata: metadata)
    }

    static func codexRescanPendingPricing(
        migratedCached: CostUsageFileUsage?,
        metadata: CodexFileMetadata,
        sessionId: String?,
        preserveCachedRows: Bool) -> [String: CodexPricingEvidence]
    {
        // Trace pruning must not erase observed pricing for an unchanged request.
        var pendingPricing = Self.codexPendingReplayPrices(
            cached: migratedCached, metadata: metadata, sessionId: sessionId, validatedContinuation: false)
        var verifiedSource: Bool?
        for row in preserveCachedRows ? migratedCached?.codexRequests?.requiredRows ?? [] : [] {
            let key: String
            if let exact = Self.codexReplayPricingKey(sessionId: migratedCached?.sessionId, row: row) {
                key = exact
            } else {
                if verifiedSource == nil {
                    verifiedSource = Self.verifiedBareSource(migratedCached, metadata: metadata, sessionId: sessionId)
                }
                guard verifiedSource == true, row.eventIndex != nil else { continue }
                key = Self.codexUsageRowKey(sessionId: sessionId, row: row)
            }
            pendingPricing[key] = CodexPricingEvidence(
                pricingModel: row.pricingModel,
                pricingMode: row.pricingMode,
                isUnpriced: (row.unpricedTokens ?? 0) > 0 ? true : nil)
        }
        return pendingPricing
    }

    static func codexSourceRowRecoveryPathKeys(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        roots: [URL]) -> Set<String>
    {
        Set(cache.files.compactMap { path, usage in
            guard usage.storedAggregates == nil, usage.codexArchived != true else { return nil }
            let url = URL(fileURLWithPath: path)
            guard Self.codexSourceRowRecoveryPricing(usage, range: range) != nil,
                  Self.isWithinCodexRoots(fileURL: url, roots: roots),
                  FileManager.default.isReadableFile(atPath: path)
            else { return nil }
            let metadata = Self.codexFileMetadata(fileURL: url)
            guard let identity = metadata.fileId, identity == usage.codexScanFileId,
                  metadata.size == usage.size, metadata.mtimeUnixMs == usage.mtimeUnixMs
            else { return nil }
            return Self.codexPathKey(url)
        })
    }

    /// Matches pricing only after the source parser has established the request sequence.
    /// Repeated source requests may share this key; it never determines their multiplicity.
    struct CodexSourcePricingKey: Codable, Hashable {
        let day: String
        let model: String
        let rawModel: String?
        let turnID: String
        let timestampUnixMs: Int64
        let input: Int
        let cached: Int
        let output: Int

        init?(_ row: CodexUsageRow) {
            guard let turnID = row.turnID, !turnID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let timestampUnixMs = row.timestampUnixMs,
                  row.input >= 0, row.cached >= 0, row.output >= 0
            else { return nil }
            self.day = row.day
            self.model = row.model
            self.rawModel = row.rawModel
            self.turnID = turnID
            self.timestampUnixMs = timestampUnixMs
            self.input = row.input
            self.cached = row.cached
            self.output = row.output
        }
    }

    static func codexSourceRowRecoveryPricing(
        _ usage: CostUsageFileUsage,
        range: CostUsageDayRange) -> [CodexSourcePricingKey: CodexPricingEvidence]?
    {
        guard usage.hasCurrentCodexParser,
              usage.codexScanComplete == true,
              usage.parsedBytes == usage.size,
              usage.codexTokenIndexAnchor?.indexedBytes == usage.size,
              usage.codexJSONLResumeState == nil,
              !usage.hasBufferedCodexForkRetryLines,
              usage.sessionId != nil,
              let rows = usage.codexRequests?.requiredRows, !rows.isEmpty,
              self.codexExcessPricingRowGroups(usage).contains(where: {
                  CostUsageDayRange.isInRange(dayKey: $0.day, since: range.scanSinceKey, until: range.scanUntilKey)
              })
        else { return nil }

        var pricing: [CodexSourcePricingKey: CodexPricingEvidence] = [:]
        for row in rows where CostUsageDayRange.isInRange(
            dayKey: row.day, since: range.scanSinceKey, until: range.scanUntilKey)
        {
            // Native JSONL cannot assign saved monetary amounts to repeated identical requests.
            // Keep the original evidence when replay would erase money or an existing unpriced marker.
            guard row.knownCostNanos == nil, row.unpricedTokens == nil,
                  let key = CodexSourcePricingKey(row),
                  let model = row.pricingModel, !model.isEmpty,
                  row.pricingMode == "standard" || row.pricingMode == "priority" || row.pricingMode == "ultrafast"
            else { return nil }
            let evidence = CodexPricingEvidence(pricingModel: model, pricingMode: row.pricingMode)
            if let previous = pricing[key], previous != evidence { return nil }
            pricing[key] = evidence
        }
        return pricing.isEmpty ? nil : pricing
    }

    /// Historical pricing for a validated source prefix whose parser revision is stale.
    /// Token identity must still match; split/combined events stay unpriced rather than
    /// inheriting a previous row's dollars.
    static func codexParserRevisionMigrationPricing(
        _ usage: CostUsageFileUsage,
        range: CostUsageDayRange) -> [CodexSourcePricingKey: CodexPricingEvidence]?
    {
        guard !usage.hasCurrentCodexParser,
              let parsedBytes = usage.parsedBytes, parsedBytes > 0, parsedBytes <= usage.size,
              usage.codexTokenIndexAnchor?.indexedBytes == parsedBytes,
              !usage.hasBufferedCodexForkRetryLines,
              usage.sessionId != nil,
              let rows = usage.codexRequests?.requiredRows, !rows.isEmpty
        else { return nil }

        var pricing: [CodexSourcePricingKey: CodexPricingEvidence] = [:]
        var hasReusablePricing = false
        var hasUnpricedRow = false
        for row in rows where CostUsageDayRange.isInRange(
            dayKey: row.day, since: range.scanSinceKey, until: range.scanUntilKey)
        {
            hasUnpricedRow = hasUnpricedRow || row.unpricedTokens != nil
            if row.unpricedTokens != nil, let key = CodexSourcePricingKey(row) {
                if let previous = pricing[key], previous.isUnpriced != true { return [:] }
                pricing[key] = .init(pricingModel: nil, pricingMode: nil, isUnpriced: true)
                continue
            }
            guard row.knownCostNanos == nil, row.unpricedTokens == nil,
                  let key = CodexSourcePricingKey(row),
                  let model = row.pricingModel, !model.isEmpty,
                  row.pricingMode == "standard" || row.pricingMode == "priority" || row.pricingMode == "ultrafast"
            else { continue }
            let evidence = CodexPricingEvidence(pricingModel: model, pricingMode: row.pricingMode)
            if let previous = pricing[key], previous != evidence {
                return [:]
            }
            pricing[key] = evidence
            hasReusablePricing = true
        }
        // Keep the invalidation sentinel when no saved price is reusable, including unkeyed unknown rows.
        return hasReusablePricing ? pricing : (hasUnpricedRow ? [:] : nil)
    }

    /// A bounded slice can save a ledger row before the next slice reaches its token_count mirror. Once that
    /// mirror identifies the replaced legacy row, restore the legacy row's saved pricing to the retained row.
    static func codexRowsRecoveringLedgerPricing(
        _ rows: [CodexUsageRow],
        pricing: [CodexSourcePricingKey: CodexPricingEvidence]?,
        ledgerLegacyKeys: [Int: CodexSourcePricingKey],
        priorityTurns: [String: CodexPriorityTurnMetadata]) -> [CodexUsageRow]
    {
        guard let pricing, !pricing.isEmpty, !ledgerLegacyKeys.isEmpty else { return rows }
        return rows.map { row in
            guard row.knownCostNanos == nil, let unpriced = row.unpricedTokens,
                  let key = CodexSourcePricingKey(row), pricing[key]?.isUnpriced != true,
                  let evidence = row.eventIndex.flatMap({ ledgerLegacyKeys[$0] }).flatMap({ pricing[$0] }),
                  evidence.isUnpriced != true
            else { return row }
            let (tokens, overflow) = row.input.addingReportingOverflow(row.output)
            guard unpriced == (overflow ? Int.max : max(1, tokens)) else { return row }
            var recovered = row
            recovered.unpricedTokens = nil
            recovered.pricingModel = evidence.pricingModel
            recovered.pricingMode = evidence.pricingMode
            return Self.codexRowsWithPricingMetadata([recovered], priorityTurns: priorityTurns).first ?? row
        }
    }

    static func codexRowsWithSourceRecoveryPricing(
        _ rows: [CodexUsageRow],
        pricing: [CodexSourcePricingKey: CodexPricingEvidence],
        priorityTurns: [String: CodexPriorityTurnMetadata],
        sourceBoundary: (offsets: [Int: Int64], target: Int64?),
        ledgerLegacyKeys: [Int: CodexSourcePricingKey] = [:]) -> [CodexUsageRow]
    {
        func isAppended(_ row: CodexUsageRow) -> Bool {
            guard let target = sourceBoundary.target, let index = row.eventIndex,
                  let offset = sourceBoundary.offsets[index] else { return false }
            return offset > target
        }
        func retainedPricing(_ row: CodexUsageRow) -> CodexPricingEvidence? {
            if let target = sourceBoundary.target {
                guard let index = row.eventIndex, let offset = sourceBoundary.offsets[index],
                      offset <= target else { return nil }
            }
            guard let key = CodexSourcePricingKey(row), pricing[key]?.isUnpriced != true else { return nil }
            // A request-ledger row has its own timestamp; the replaced legacy row saved the pricing.
            let evidence = pricing[key] ?? row.eventIndex.flatMap { ledgerLegacyKeys[$0] }.flatMap { pricing[$0] }
            return evidence?.isUnpriced == true ? nil : evidence
        }
        let classified = rows.map { row in
            guard !isAppended(row), retainedPricing(row) == nil else { return row }
            let (tokens, overflow) = row.input.addingReportingOverflow(row.output)
            // Source proves the request, but absent historical pricing must not silently become standard.
            var row = row
            row.unpricedTokens = overflow ? Int.max : max(1, tokens)
            return row
        }
        return Self.codexRowsWithPricingMetadata(
            classified,
            priorityTurns: priorityTurns,
            preservingPricingFrom: retainedPricing)
    }
}
