import Foundation

extension CostUsageScanner {
    static func codexUsageRowKey(
        sessionId: String?,
        fileIdentity: String? = nil,
        row: CodexUsageRow) -> String
    {
        if let responseID = row.responseID {
            return self.codexResponseKey(scope: sessionId ?? fileIdentity ?? "", responseID: responseID)
        }
        return [
            sessionId.map { "session:\($0)" } ?? "file:\(fileIdentity ?? "")",
            row.turnID ?? "",
            row.eventIndex.map(String.init) ?? "",
            row.day,
            row.model,
            String(row.input),
            String(row.cached),
            String(row.output),
        ].joined(separator: "\u{1F}")
    }

    static func uniqueCodexRows(
        rows: [CodexUsageRow],
        sessionId: String?,
        fileIdentity: String,
        within range: CostUsageDayRange? = nil,
        deferCrossFileCheck: Bool = false,
        state: inout CodexScanState) -> [CodexUsageRow]
    {
        var unique: [CodexUsageRow] = []
        var acceptedKeys = Set<String>()
        for row in rows {
            // Cached days outside this scan keep their packed totals and pricing maps.
            // Their request evidence must survive with them until that window is refreshed.
            let key = Self.codexCrossFileRowKey(sessionId: sessionId, fileIdentity: fileIdentity, row: row)
            let retained = range?.scans(row.day) == false
            if retained || ((deferCrossFileCheck || !state.seenCodexUsageRowKeys.contains(key))
                && (row.responseID == nil || !acceptedKeys.contains(key)))
            {
                unique.append(row)
                acceptedKeys.insert(key)
            }
        }
        state.seenCodexUsageRowKeys.formUnion(acceptedKeys)
        return unique
    }

    static func rememberCodexRows(
        _ rows: [CodexUsageRow],
        sessionId: String?,
        fileIdentity: String,
        state: inout CodexScanState)
    {
        for row in rows {
            state.seenCodexUsageRowKeys.insert(self.codexCrossFileRowKey(
                sessionId: sessionId,
                fileIdentity: fileIdentity,
                row: row))
        }
    }

    static func codexMirrorKey(
        turnID: String?,
        usage: CostUsageCodexTotals?,
        total: CostUsageCodexTotals?,
        timestamp: String?) -> String
    {
        var components: [String] = [
            turnID ?? "",
            usage.map { String($0.input) } ?? "",
            usage.map { String($0.cached) } ?? "",
            usage.map { String($0.output) } ?? "",
            usage.map { String($0.reasoning ?? 0) } ?? "",
        ]
        components.append(total.map { String($0.input) } ?? "")
        components.append(total.map { String($0.cached) } ?? "")
        components.append(total.map { String($0.output) } ?? "")
        components.append(timestamp ?? "")
        return CostUsageIdentity.compact(components.joined(separator: "\u{1F}"))
    }

    /// A later token_count may have matched a response after its row was written.
    /// Preserve those aliases with their owner, without carrying live parser state.
    static func retainedCodexMirrorLedger(
        rows: [CodexUsageRow],
        usage: CostUsageFileUsage,
        path: String,
        history: CodexScanHistoryHydrator) throws -> CostUsageFileUsage.RequestLedger?
    {
        guard usage.codexRequestLedger != nil else { return nil }
        let owners = Set(rows.compactMap(\.responseID))
        guard !owners.isEmpty else { return nil }
        guard let ledger = history.requestLedgers(of: [path: usage])?[path] else {
            throw CostUsageStore.StoreError.invalidData
        }
        guard let mirrors = ledger.mirroredResponses?.filter({ owners.contains($0.value) }),
              !mirrors.isEmpty else { return nil }
        return .loaded(.init(mirroredResponses: mirrors))
    }

    /// Reconcile both scan orders against responses that actually contributed a row.
    static func reconcileCodexRequestMirrors(cache: inout CostUsageCache, context: CodexFileScanContext) throws {
        // Even a bounded pass reconciles before saving. Cancellation never publishes a partial
        // reconciliation. Include every sibling of a loaded file, even outside this pass's queue.
        let scopes = Set(cache.files.compactMap { path, file in
            file.storedAggregates == nil && file.hasCurrentCodexParser ? file.sessionId ?? path : nil
        })
        let paths = Set(cache.files.compactMap { path, file in scopes.contains(file.sessionId ?? path) ? path : nil })
        let history = context.resources.scanHistoryHydrator
        try history.loadRows(paths, cache: &cache)
        // Copies belong to the same session as their response, so other sessions need no lookup at all.
        var respondingScopes: Set<String> = []
        for (path, file) in cache.files where file.hasCurrentCodexParser && paths.contains(path)
            && file.codexRequests?.requiredRows.contains(where: { $0.responseID != nil }) == true
        {
            respondingScopes.insert(file.sessionId ?? path)
        }
        var copiesByScope: [String: [(path: String, indices: [Int])]] = [:]
        for (path, file) in cache.files where file.hasCurrentCodexParser {
            let scope = file.sessionId ?? path
            guard respondingScopes.contains(scope), let rows = file.codexRequests?.requiredRows else { continue }
            // A recovered copy can restore earlier days during a narrow refresh.
            // Match and remove mirrors over the same days that were replayed.
            let range = history.recoveryContext(for: file.sessionId, context: context, cache: cache).range
            let indices = rows.indices.filter { index in
                rows[index].responseID == nil
                    && rows[index].requestMirrorKeys?.first?.hasPrefix(Self.bareUsagePricingPrefix) == false
                    && range.scans(rows[index].day)
            }
            if !indices.isEmpty { copiesByScope[scope, default: []].append((path, indices)) }
        }
        guard !copiesByScope.isEmpty else { return }
        // Another process changed the store: this scan cannot be saved, and the next one gets here again.
        guard let ledgers = history.requestLedgers(
            of: cache.files.filter { path, file in
                file.hasCurrentCodexParser && copiesByScope[file.sessionId ?? path] != nil
            })
        else { return }
        let pathsByMirroredScope = Self.codexMirrorSources(paths: paths, ledgers: ledgers, cache: cache)
        var replacements: [String: [CodexUsageRow]] = [:]
        var removals: [String: Set<Int>] = [:]
        for (scope, copies) in copiesByScope {
            var responses: [String: String] = [:]
            var oldResponses: [CodexUsageRow] = []
            var owned: [String: (path: String, index: Int)] = [:]
            for path in pathsByMirroredScope[scope] ?? [] {
                guard let file = cache.files[path] else { continue }
                responses.merge(ledgers[path]?.mirroredResponses ?? [:]) { _, latest in latest }
                let rows = file.codexRequests?.requiredRows ?? []
                if file.codexRequestLedger == nil {
                    oldResponses += rows.filter { $0.responseID != nil }
                }
                for index in rows.indices {
                    if let responseID = rows[index].responseID { owned[responseID] = (path, index) }
                }
            }
            let recovered = Self.recoverRetainedMirrors(
                owners: oldResponses, copies: copies, history: history, cache: &cache)
            responses.merge(recovered) { saved, _ in saved }
            for copy in copies {
                guard let rows = cache.files[copy.path]?.codexRequests?.requiredRows else { continue }
                for index in copy.indices {
                    let row = rows[index]
                    guard let match = (row.requestMirrorKeys ?? []).lazy
                        .compactMap({ responses[$0].flatMap { owned[$0] } }).first
                    else { continue }
                    removals[copy.path, default: []].insert(index)
                    // A returning copy cannot reprice a request from a displaced session.
                    guard cache.files[match.path]?.isRetainedCodexHistory != true else { continue }
                    var targets = replacements[match.path] ?? cache.files[match.path]?.codexRequests?.requiredRows ?? []
                    let target = targets[match.index]
                    if target.model == row.model, target.knownCostNanos == nil, target.unpricedTokens == nil,
                       row.knownCostNanos != nil || row.unpricedTokens != nil
                       || row.pricingMode == "priority" || row.pricingMode == "ultrafast"
                       || (row.pricingModel != nil && row.pricingModel != row.model)
                    {
                        targets[match.index].knownCostNanos = row.knownCostNanos
                        targets[match.index].unpricedTokens = row.unpricedTokens
                        targets[match.index].pricingModel = row.pricingModel
                        targets[match.index].pricingMode = row.pricingMode
                        replacements[match.path] = targets
                    }
                }
            }
        }
        for path in Set(replacements.keys).union(removals.keys) {
            guard let old = cache.files[path] else { continue }
            let rows = (replacements[path] ?? old.codexRequests?.requiredRows ?? []).enumerated()
                .compactMap { index, row in
                    removals[path]?.contains(index) == true ? nil : row
                }
            let recovery = history.recoveryContext(for: old.sessionId, context: context, cache: cache)
            let updated = Self.codexFileUsageByFilteringRows(old, rows: rows, context: recovery)
            Self.applyFileDays(cache: &cache, fileDays: old.days, sign: -1)
            cache.files[path] = updated
            Self.applyFileDays(cache: &cache, fileDays: updated.days, sign: 1)
        }
    }

    private static func codexMirrorSources(
        paths: Set<String>,
        ledgers: [String: CodexRequestLedgerState],
        cache: CostUsageCache) -> [String: [String]]
    {
        var sources: [String: [String]] = [:]
        for path in paths {
            guard let file = cache.files[path],
                  ledgers[path]?.mirroredResponses?.isEmpty == false
                  || (file.isRetainedCodexHistory && file.codexRequestLedger == nil) else { continue }
            sources[file.sessionId ?? path, default: []].append(path)
        }
        return sources
    }

    /// Early development builds detached billed rows without the request ledger.
    /// The old response still carries its timestamped thread counter key. Wait for
    /// an actual copy to supply the raw counter rather than guessing from amounts.
    private static func recoverRetainedMirrors(
        owners: [CodexUsageRow],
        copies: [(path: String, indices: [Int])],
        history: CodexScanHistoryHydrator,
        cache: inout CostUsageCache) -> [String: String]
    {
        guard !owners.isEmpty else { return [:] }
        let stored = copies.compactMap { copy in
            history.unloadedTokenPaths.contains(copy.path) ? URL(fileURLWithPath: copy.path) : nil
        }
        if !stored.isEmpty { history.hydrate(for: stored, cache: &cache) }

        // A legacy observation recorded first is already attached to its
        // response. An exact key remains valid in either timestamp order.
        var exact: [String: Set<String>] = [:]
        for row in owners {
            guard let response = row.responseID else { continue }
            for key in row.requestMirrorKeys ?? [] {
                exact[key, default: []].insert(response)
            }
        }
        var recovered = exact.compactMapValues { $0.count == 1 ? $0.first : nil }
        let candidates = Dictionary(grouping: owners, by: RetainedRequest.init)
        var delayed: [String: Set<String>] = [:]
        for copy in copies {
            guard let file = cache.files[copy.path], let rows = file.codexRequests?.requiredRows else { continue }
            let snapshots = Dictionary(grouping: file.codexTokenSnapshots ?? []) { snapshot in
                Self.dateFromTimestamp(snapshot.timestamp).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
            }
            for index in copy.indices {
                let row = rows[index]
                guard let key = row.requestMirrorKeys?.first, exact[key] == nil,
                      let group = candidates[RetainedRequest(row)],
                      let time = row.timestampUnixMs, let observations = snapshots[time],
                      observations.count == 1, let snapshot = observations.first,
                      let response = Self.delayedMirrorOwner(of: row, key: key, snapshot: snapshot, candidates: group)
                else { continue }
                delayed[response, default: []].insert(key)
            }
        }
        for (response, keys) in delayed where keys.count == 1 {
            if let key = keys.first { recovered[key] = response }
        }
        return recovered
    }

    /// Reuse the parser's cumulative-counter identity across a delayed token_count,
    /// but require a full, independent match at both times and a unique owner.
    private static func delayedMirrorOwner(
        of row: CodexUsageRow,
        key: String,
        snapshot: CostUsageCodexTokenSnapshot,
        candidates: [CodexUsageRow]) -> String?
    {
        guard let turn = row.turnID, !turn.isEmpty, let time = row.timestampUnixMs,
              let last = snapshot.last, let total = snapshot.total,
              codexMirrorKey(turnID: turn, usage: last, total: total, timestamp: snapshot.timestamp) == key
        else { return nil }
        var match: String?
        for owner in candidates {
            guard let original = owner.timestampUnixMs, original <= time,
                  let typedKey = owner.requestMirrorKeys?.first, let response = owner.responseID else { continue }
            let timestamps = Self.originalCodexTimestamps(original)
            guard timestamps.contains(where: {
                Self.codexMirrorKey(turnID: turn, usage: last, total: total, timestamp: $0) == typedKey
            }) else { continue }
            if let match, match != response { return nil }
            match = response
        }
        return match
    }

    private static func originalCodexTimestamps(_ milliseconds: Int64) -> [String] {
        // Format the fractional part from integers so converting through
        // binary floating point cannot move a saved timestamp by a millisecond.
        let (seconds, remainder) = milliseconds.quotientAndRemainder(dividingBy: 1000)
        let whole = seconds - (remainder < 0 ? 1 : 0)
        let fraction = String(1000 + (remainder < 0 ? 1000 + remainder : remainder)).suffix(3)
        let stamp = Date(timeIntervalSince1970: Double(whole)).ISO8601Format()
        let precise = "\(stamp.dropLast()).\(fraction)Z"
        return remainder == 0 ? [stamp, precise] : [precise]
    }

    /// Unreleased stores could detach typed responses without their aliases.
    /// The counter-independent key proves whether the saved milliseconds can
    /// represent the exact spelling used by the original response.
    static func canRestoreDetachedCodexIdentity(_ row: CodexUsageRow) -> Bool {
        guard row.responseID != nil else { return true }
        guard let time = row.timestampUnixMs, let keys = row.requestMirrorKeys, keys.count >= 2 else { return false }
        let usage = CostUsageCodexTotals(
            input: row.input, cached: row.cached, output: row.output, reasoning: row.reasoning)
        return Self.originalCodexTimestamps(time).contains {
            keys[1] == Self.codexMirrorKey(turnID: row.turnID, usage: usage, total: nil, timestamp: $0)
        }
    }

    private struct RetainedRequest: Hashable {
        let turn: String?
        let model: String
        let input: Int
        let cached: Int
        let output: Int

        init(_ row: CodexUsageRow) {
            self.turn = row.turnID
            self.model = row.model
            self.input = row.input
            self.cached = row.cached
            self.output = row.output
        }
    }

    private static func codexResponseKey(scope: String, responseID: String) -> String {
        [scope, "response", responseID].joined(separator: "\u{1F}")
    }

    static func codexCrossFileRowKey(
        sessionId: String?,
        fileIdentity: String = "",
        row: CodexUsageRow) -> String
    {
        // Page-local event indices restart; timestamps distinguish new requests from archived copies.
        let key = self.codexUsageRowKey(sessionId: sessionId, fileIdentity: fileIdentity, row: row)
        return row.responseID == nil ? key + "\u{1F}" + (row.timestampUnixMs.map(String.init) ?? "") : key
    }
}
