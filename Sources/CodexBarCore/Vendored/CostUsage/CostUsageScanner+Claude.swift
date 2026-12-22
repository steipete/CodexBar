import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension CostUsageScanner {
    /// Native Claude daily report plus per-project and per-session projections of the same reconciled rows.
    static func loadClaudeReportProjectionsCancellable(
        since: Date,
        until: Date,
        now: Date = Date(),
        options: Options = Options(),
        reportContext: CostUsageReportContext?,
        checkCancellation: CancellationCheck?) throws -> ClaudeReportProjections
    {
        try checkCancellation?()
        let provider: UsageProvider = .claude
        let range = CostUsageDayRange(since: since, until: until, calendar: options.calendar)
        // Once the dashboard has established an all-history baseline, update it once for both app views.
        // Leave the released regular cache alone for standalone/older clients and menu-only installations.
        let history = reportContext == .regular && !options.forceRescan
            ? Self.claudeHistoryRange(provider: provider, since: since, until: until, options: options) : nil
        return try self.loadClaudeReport(
            provider: provider,
            range: history ?? range,
            now: now,
            options: options,
            reportContext: history == nil ? reportContext : .spendDashboard,
            menuRange: history.flatMap { $0.sinceKey == range.sinceKey ? nil : range },
            includeBreakdowns: true,
            checkCancellation: checkCancellation)
    }

    private static func claudeHistoryRange(
        provider: UsageProvider,
        since: Date,
        until: Date,
        options: Options) -> CostUsageDayRange?
    {
        let url = CostUsageClaudeCacheIO.cacheFileURL(
            provider: provider, cacheRoot: options.cacheRoot, reportContext: .spendDashboard)
        let days = CostReportingPeriod.allTime.days(now: until, calendar: options.calendar)
        guard let start = options.calendar.date(byAdding: .day, value: 1 - days, to: until),
              start <= since, let stamp = CostUsageClaudeFileStamp.read(at: url),
              let prior = CostUsageClaudeReportMemo.shared.entry(
                  provider: provider, canonicalCachePath: url.standardizedFileURL.resolvingSymlinksInPath().path),
              prior.hasWindowScopedRows, prior.reportKey.cacheArtifactStamp == stamp else { return nil }
        let full = CostUsageDayRange(since: start, until: until, calendar: options.calendar)
        let key = Self.claudeReportMemoKey(
            provider: provider,
            providerFilter: options.claudeLogProviderFilter,
            range: full,
            roots: Self.defaultClaudeProjectsRoots(options: options),
            artifactStamps: (stamp, nil))
        guard key.scanConfiguration == prior.reportKey.scanConfiguration,
              key.scanSinceKey == prior.reportKey.scanSinceKey else { return nil }
        return full
    }

    // MARK: - Claude

    struct ClaudeDayModelKey: Hashable {
        let day: String
        let model: String
    }

    enum ClaudeRowKey: Hashable, Comparable {
        case request(messageId: String, requestId: String, providerScope: Int)
        case session(sessionId: String, messageId: String, isVertexAI: Bool)

        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.request(lhsMessage, lhsRequest, lhsScope), .request(rhsMessage, rhsRequest, rhsScope)):
                (lhsMessage, lhsRequest, lhsScope) < (rhsMessage, rhsRequest, rhsScope)
            case let (.session(lhsSession, lhsMessage, lhsVertex), .session(rhsSession, rhsMessage, rhsVertex)):
                (lhsSession, lhsMessage, lhsVertex ? 1 : 0) < (rhsSession, rhsMessage, rhsVertex ? 1 : 0)
            case (.request, .session):
                true
            case (.session, .request):
                false
            }
        }
    }

    private struct ClaudeReportAggregate {
        var cacheSavings = CostUsageCacheSavings()
        var total: Double = 0
        var sampleCount: Int = 0
        var unresolved = false
        var incompleteRequestCount = 0
        var input = CostUsageDailyReport.OptionalCountAccumulator(0)
        var output = CostUsageDailyReport.OptionalCountAccumulator(0)
        var cacheRead = CostUsageDailyReport.OptionalCountAccumulator(0)
        var cacheCreate = CostUsageDailyReport.OptionalCountAccumulator(0)

        mutating func mergeTokens(_ counts: Self) {
            self.input.merge(counts.input)
            self.cacheRead.merge(counts.cacheRead)
            self.cacheCreate.merge(counts.cacheCreate)
            self.output.merge(counts.output)
        }

        var totalTokens: Int? {
            var total = self.input
            total.merge(self.output)
            total.merge(self.cacheRead)
            total.merge(self.cacheCreate)
            return total.value
        }

        init() {}

        init(packed: [Int]) {
            self.input.add(packed[safe: 0])
            self.cacheRead.add(packed[safe: 1])
            self.cacheCreate.add(packed[safe: 2])
            self.output.add(packed[safe: 3])
            self.sampleCount = max(0, packed[safe: 5] ?? 0)
        }
    }

    static func defaultClaudeProjectsRoots(
        options: Options,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        workingDirectory: URL? = nil) -> [URL]
    {
        options.claudeProjectsRoots ?? ClaudeConfigPaths.costProjectsRoots(
            environment: environment,
            homeDirectory: homeDirectory,
            fileManager: fileManager,
            workingDirectory: workingDirectory)
    }

    static func parseClaudeFileCancellable(
        fileURL: URL,
        range: CostUsageDayRange,
        providerFilter: ClaudeLogProviderFilter,
        existingRows: [ClaudeUsageRow] = [],
        startOffset: Int64 = 0,
        pricingResolver: CostUsagePricing.ClaudeResolver,
        recordDay: ((String) -> Void)? = nil,
        projectPaths: ClaudeSessionProjectPaths? = nil,
        checkCancellation: CancellationCheck? = nil) throws -> ClaudeParseResult
    {
        func toInt(_ v: Any?) -> Int {
            (v as? NSNumber)?.intValue ?? 0
        }

        func toBool(_ value: Any?) -> Bool {
            (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
        }

        let rowStrings = CostUsageRowStringPool()
        let pathRole: ClaudePathRole = fileURL.path.contains("/subagents/") ? .subagent : .parent
        var keyedRows: [ClaudeRowKey: ClaudeUsageRow] = [:]
        var unkeyedRows: [ClaudeUsageRow] = []
        // Seed the retained winners before parsing an append, so both parts share one index and sort.
        for row in existingRows {
            if let key = Self.claudeCanonicalRowKey(row) {
                keyedRows[key] = row
            } else {
                unkeyedRows.append(row)
            }
        }
        let fallbackSessionKey = Self.claudeFallbackSessionKey(filePath: fileURL.path)

        // Large tool inputs share an assistant line with usage; do not drop their counters at 512 KB.
        let maxLineBytes = 16 * 1024 * 1024
        // Keep the full line so usage at the tail isn't dropped on large tool outputs.

        let parsedBytes: Int64
        do {
            parsedBytes = try CostUsageJsonl.scan(
                fileURL: fileURL,
                offset: startOffset,
                maxLineBytes: maxLineBytes,
                prefixBytes: maxLineBytes,
                checkCancellation: checkCancellation,
                onLine: { line in
                    guard !line.bytes.isEmpty, !line.wasTruncated, line.bytes.containsAscii(#""type":"assistant""#),
                          line.bytes.containsAscii(#""usage""#) else { return }
                    let couldContainMetadata = Self.couldContainVertexAIMetadata(line.bytes)

                    autoreleasepool {
                        #if DEBUG
                        recordClaudeScanWork(.claudeLineDecode)
                        #endif
                        guard
                            let obj = try? ClaudeJSONObject.decode(line.bytes),
                            let type = obj["type"] as? String,
                            type == "assistant"
                        else { return }
                        let message = obj.dictionary("message")
                        let isVertex = Self.isVertexAIUsageEntry(
                            obj: obj, message: message, scanMetadata: couldContainMetadata)
                        let sessionId = obj["sessionId"] as? String
                            ?? obj["session_id"] as? String
                            ?? obj.dictionary("metadata")?["sessionId"] as? String
                            ?? message?.dictionary("metadata")?["sessionId"] as? String
                        // Known sessions keep their first cwd, so their later lines skip the cwd lookup.
                        if let projectPaths,
                           case let sessionKey = Self.claudeTrimmedNonEmpty(sessionId) ?? fallbackSessionKey,
                           projectPaths.bySession[sessionKey] == nil,
                           let cwd = Self.claudeTrimmedNonEmpty(obj["cwd"] as? String)
                        {
                            projectPaths.bySession[sessionKey] = cwd
                        }

                        guard let tsText = obj["timestamp"] as? String,
                              let parsedTimestamp = Self.claudeTimestampAndDayKey(tsText, calendar: range.calendar)
                        else { return }
                        let timestamp = parsedTimestamp.date
                        let dayKey = parsedTimestamp.dayKey
                        recordDay?(dayKey)
                        guard range.scans(dayKey), let message, let model = message["model"] as? String,
                              let usage = message.dictionary("usage") else { return }

                        let input = max(0, toInt(usage["input_tokens"]))
                        let cacheCreate = max(0, toInt(usage["cache_creation_input_tokens"]))
                        let cacheRead = max(0, toInt(usage["cache_read_input_tokens"]))
                        let output = max(0, toInt(usage["output_tokens"]))
                        if input == 0, cacheCreate == 0, cacheRead == 0, output == 0 {
                            return
                        }
                        let cacheDuration = Self.claudeCacheCreationDuration(
                            usage: usage,
                            total: cacheCreate)

                        // Proxies may put a local, cache-unaware estimate in message_start.
                        // Missing stop_reason alone is not evidence of incomplete legacy usage.
                        let isIncomplete = message["stop_reason"] is NSNull && input > 0 && output == 0
                            && usage["cache_read_input_tokens"] == nil
                            && usage["cache_creation_input_tokens"] == nil
                        #if DEBUG
                        if !isIncomplete { recordClaudeScanWork(.claudeCostCalculation) }
                        #endif
                        let cost = isIncomplete ? nil : pricingResolver.costUSD(
                            model: model,
                            inputTokens: input,
                            cacheReadInputTokens: cacheRead,
                            cacheCreationInputTokens: cacheCreate,
                            cacheCreationInputTokens1h: cacheDuration.oneHour ?? 0,
                            outputTokens: output,
                            pricingDate: timestamp)
                        let costNanos = cost.flatMap { Int(exactly: ($0 * Self.costScale).rounded()) }

                        let messageId = message["id"] as? String
                        let requestId = obj["requestId"] as? String ?? obj["request_id"] as? String
                        let normalizedModel = pricingResolver.normalize(model)
                        let row = ClaudeUsageRow(
                            dayKey: dayKey,
                            model: rowStrings.intern(normalizedModel),
                            sessionId: sessionId.map(rowStrings.intern),
                            messageId: messageId,
                            requestId: requestId,
                            timestampUnixMs: Int64((timestamp.timeIntervalSince1970 * 1000).rounded()),
                            isSidechain: toBool(obj["isSidechain"]),
                            pathRole: pathRole,
                            input: input,
                            cacheRead: cacheRead,
                            cacheCreate: cacheCreate,
                            cacheCreate1h: cacheDuration.oneHour,
                            output: output,
                            costNanos: costNanos ?? 0,
                            costPriced: costNanos != nil,
                            isIncomplete: isIncomplete ? true : nil,
                            cacheCreateUnknown: cacheDuration.unknown > 0 ? cacheDuration.unknown : nil,
                            isVertexAI: isVertex ? true : nil)

                        // Keep the final cumulative chunk for each response.
                        if let key = Self.claudeCanonicalRowKey(row) {
                            if Self.shouldReplaceClaudeRow(keyedRows[key], with: row) {
                                keyedRows[key] = row
                            }
                        } else {
                            unkeyedRows.append(row)
                        }
                    }
                })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            parsedBytes = startOffset
        }

        var rows = Self.orderedClaudeRows(keyed: keyedRows, unkeyed: unkeyedRows)
        if providerFilter != .all {
            rows = rows.filter { Self.matchesClaudeProviderFilter($0, providerFilter: providerFilter) }
        }
        return ClaudeParseResult(rows: rows, parsedBytes: parsedBytes)
    }

    private static func matchesClaudeProviderFilter(
        _ row: ClaudeUsageRow,
        providerFilter: ClaudeLogProviderFilter) -> Bool
    {
        switch providerFilter {
        case .all: true
        case .vertexAIOnly: row.isVertexAI == true
        case .excludeVertexAI: row.isVertexAI != true
        }
    }

    private static func claudeCacheCreationDuration(
        usage: ClaudeJSONObject, total: Int) -> (oneHour: Int?, unknown: Int)
    {
        guard total > 0 else { return (0, 0) }
        guard let creation = usage.dictionary("cache_creation") else { return (nil, total) }
        let oneHour = (creation["ephemeral_1h_input_tokens"] as? NSNumber)?.intValue
        let fiveMinute = (creation["ephemeral_5m_input_tokens"] as? NSNumber)?.intValue
        guard [oneHour, fiveMinute].compactMap(\.self).allSatisfy({ $0 >= 0 && $0 <= total }),
              let known = CheckedSum.integers([oneHour ?? 0, fiveMinute ?? 0]), known <= total
        else { return (min(total, max(0, oneHour ?? 0)), total) }
        return (oneHour ?? (known == total ? 0 : nil), total - known)
    }

    private static func claudeIdentifierHasContent(_ value: String) -> Bool {
        if let first = value.utf8.first, first > 0x20, first < 0x7F { return true }
        #if DEBUG
        Self.recordClaudeScanWork(.identifierTrim)
        #endif
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func claudeCanonicalRowKey(_ row: ClaudeUsageRow) -> ClaudeRowKey? {
        guard let messageId = row.messageId else { return nil }
        // Non-nil request ids stay request keys (including blank/whitespace for proxy identity).
        // Cross-provider join only when both message and request ids are non-blank; otherwise
        // scope the key to the provider so Claude and Vertex do not rejoin on a blank id.
        if let requestId = row.requestId {
            let hasBothIDs = Self.claudeIdentifierHasContent(messageId) &&
                Self.claudeIdentifierHasContent(requestId)
            let providerScope = hasBothIDs ? 0 : (row.isVertexAI == true ? 2 : 1)
            return .request(messageId: messageId, requestId: requestId, providerScope: providerScope)
        }
        // Proxy responses can omit requestId while repeating usage for the same message.
        guard Self.claudeIdentifierHasContent(messageId),
              let sessionId = row.sessionId,
              Self.claudeIdentifierHasContent(sessionId)
        else { return nil }
        return .session(sessionId: sessionId, messageId: messageId, isVertexAI: row.isVertexAI == true)
    }

    private static func shouldReplaceClaudeRow(_ existing: ClaudeUsageRow?, with row: ClaudeUsageRow) -> Bool {
        row.isIncomplete != true || existing == nil || existing?.isIncomplete == true
    }

    private static func orderedClaudeRows(
        keyed: [ClaudeRowKey: ClaudeUsageRow],
        unkeyed: [ClaudeUsageRow]) -> [ClaudeUsageRow]
    {
        var rows: [ClaudeUsageRow] = []
        rows.reserveCapacity(keyed.count + unkeyed.count)
        for key in keyed.keys.sorted() {
            if let row = keyed[key] { rows.append(row) }
        }
        rows.append(contentsOf: unkeyed)
        return rows
    }

    private static func claudeRowWins(
        lhs: (path: String, row: ClaudeUsageRow),
        rhs: (path: String, row: ClaudeUsageRow)) -> Bool
    {
        if (lhs.row.isIncomplete == true) != (rhs.row.isIncomplete == true) {
            return lhs.row.isIncomplete != true
        }
        if lhs.row.isSidechain != rhs.row.isSidechain {
            return rhs.row.isSidechain
        }
        if lhs.row.pathRole != rhs.row.pathRole {
            return rhs.row.pathRole == .subagent
        }
        return lhs.path < rhs.path
    }

    typealias ClaudeRowReference = (file: Int, row: Int)

    /// Project winners directly from the transcript buffers that the cache still needs to save.
    struct ReconciledClaudeRows: RandomAccessCollection {
        typealias File = (path: String, rows: [ClaudeUsageRow], owner: String?)

        let files: [File]
        var references: [ClaudeRowReference] = []
        var indexesByAccount: [String: [Int32]]
        var crossDayCopies = false
        var prices: [Double?] = []

        /// Grouping uses the same immutable pricing snapshot, including unresolved prices.
        mutating func preparePrices(_ resolver: CostUsagePricing.ClaudeResolver, breakdowns: Bool) {
            guard !self.isEmpty, breakdowns || !self.indexesByAccount.isEmpty else { return }
            resolver.prepareCatalog()
            self.prices = self.map { CostUsageScanner.claudePrice($0, resolver: resolver) }
        }

        func selecting(_ range: CostUsageDayRange) -> Self {
            var selected = Self(files: self.files, indexesByAccount: [:])
            var offsets = [Int32]()
            if !self.indexesByAccount.isEmpty { offsets.reserveCapacity(self.count) }
            for (index, reference) in self.references.enumerated() {
                let included = range.scans(self.files[reference.file].rows[reference.row].dayKey)
                if !self.indexesByAccount.isEmpty { offsets.append(included ? Int32(selected.count) : -1) }
                if included {
                    selected.references.append(reference)
                    if !self.prices.isEmpty { selected.prices.append(self.prices[index]) }
                }
            }
            selected.indexesByAccount = self.indexesByAccount.mapValues { indexes in
                indexes.compactMap { offsets[Int($0)] < 0 ? nil : offsets[Int($0)] }
            }
            return selected
        }

        var startIndex: Int {
            self.references.startIndex
        }

        var endIndex: Int {
            self.references.endIndex
        }

        subscript(index: Int) -> ClaudeUsageRow {
            let reference = self.references[index]
            return self.files[reference.file].rows[reference.row]
        }
    }

    static func reconciledClaudeRows(
        cache: CostUsageCache,
        providerFilter: ClaudeLogProviderFilter = .all,
        declarations: [ClaudeCostDeclaration] = [],
        scannedRoots: [URL] = []) -> ReconciledClaudeRows
    {
        #if DEBUG
        recordClaudeScanWork(.reconcile)
        #endif
        let accounts = ClaudeAccountRoots(cache: cache, declarations: declarations, scannedRoots: scannedRoots)
        let files: [ReconciledClaudeRows.File] = cache.files.keys.sorted().compactMap { path in
            guard let rows = cache.files[path]?.claudeRows else { return nil }
            return (path, rows, accounts?.owner(of: path))
        }
        var result = ReconciledClaudeRows(files: files, indexesByAccount: accounts?.emptyGroups ?? [:])
        func append(_ reference: ClaudeRowReference, owner: String?) {
            let row = files[reference.file].rows[reference.row]
            guard Self.matchesClaudeProviderFilter(row, providerFilter: providerFilter) else { return }
            if accounts != nil {
                let bucket = Self.claudeTrimmedNonEmpty(row.messageId) == nil ? nil : owner
                result.indexesByAccount[bucket ?? ClaudeCostDeclaration.unassigned, default: []]
                    .append(Int32(result.count))
            }
            result.references.append(reference)
        }

        var keyed: [(key: ClaudeRowKey, reference: ClaudeRowReference)] = []
        keyed.reserveCapacity(files.reduce(0) { $0 + $1.rows.count })
        for (fileIndex, file) in files.enumerated() {
            for (rowIndex, row) in file.rows.enumerated() {
                let reference = (fileIndex, rowIndex)
                if let key = Self.claudeCanonicalRowKey(row) {
                    keyed.append((key, reference))
                } else {
                    append(reference, owner: nil)
                }
            }
        }

        // Stable sort preserves path and row order for exact ties. Unkeyed rows stay first.
        keyed.sort { $0.key < $1.key }
        result.references.reserveCapacity(result.count + keyed.count)
        var index = 0
        while index < keyed.count {
            let (key, first) = keyed[index]
            var winner = first
            var owner = files[first.file].owner
            index += 1
            while index < keyed.count, keyed[index].key == key {
                let candidate = keyed[index].reference
                if files[first.file].rows[first.row].dayKey != files[candidate.file].rows[candidate.row].dayKey {
                    result.crossDayCopies = true
                }
                // Losing copies still contribute to ownership, even across providers.
                if owner != files[candidate.file].owner { owner = ClaudeCostDeclaration.shared }
                if Self.claudeRowWins(
                    lhs: (files[candidate.file].path, files[candidate.file].rows[candidate.row]),
                    rhs: (files[winner.file].path, files[winner.file].rows[winner.row]))
                {
                    winner = candidate
                }
                index += 1
            }
            append(winner, owner: owner)
        }
        return result
    }

    static func rebuildClaudeDays(cache: inout CostUsageCache, rows: ReconciledClaudeRows) {
        var days: [String: [String: [Int]]] = [:]
        var overflowed: Set<ClaudeDayModelKey> = []

        for row in rows {
            let key = ClaudeDayModelKey(day: row.dayKey, model: row.model)
            guard !overflowed.contains(key) else { continue }
            if !Self.addClaudeRow(
                row,
                to: &days[row.dayKey, default: [:]][row.model, default: [0, 0, 0, 0, 0, 0, 0, 0]])
            {
                // Raw rows retain every metric; the legacy packed format cannot represent an unavailable total.
                overflowed.insert(key)
                days[row.dayKey]?.removeValue(forKey: row.model)
            }
        }

        cache.days = days
    }

    private static func addClaudeRow(_ row: ClaudeUsageRow, to packed: inout [Int]) -> Bool {
        // Retain incomplete day/models without treating their missing usage as zero activity.
        guard row.isIncomplete != true else { return true }
        let delta = [
            row.input,
            row.cacheRead,
            row.cacheCreate,
            row.output,
            row.costNanos,
            1,
            (row.costPriced ?? (row.costNanos > 0)) ? 1 : 0,
            row.cacheCreate1h ?? 0,
        ]
        for (index, incoming) in delta.enumerated() {
            let sum = packed[index].addingReportingOverflow(incoming)
            guard !sum.overflow else { return false }
            packed[index] = sum.partialValue
        }
        return true
    }

    private static let vertexProviderKeys: Set<String> = [
        "provider",
        "platform",
        "backend",
        "api_provider",
        "apiprovider",
        "api_type",
        "apitype",
        "source",
        "vendor",
        "client",
    ]

    private static let vertexMetadataRawMarkers: [StaticString] = [
        "vertex", "Vertex", "gcp", "Gcp", #"\u004"#, #"\u005"#, #"\u006"#, #"\u007"#,
    ]

    private static func couldContainVertexAIMetadata(_ line: Data) -> Bool {
        line.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return false }
            // Foundation's lowercase/canonical substring matching cannot create these ASCII markers
            // from non-ASCII. Combining scalars can prevent matches; the decoded classifier decides positives.
            // Escape prefixes cover ASCII letters, @, and underscores regardless of the final hex digit's case.
            return self.vertexMetadataRawMarkers.contains { marker in
                marker.withUTF8Buffer { needle in
                    var offset = 0
                    while offset <= bytes.count - needle.count {
                        // Skip payload bytes in libc; inspect only candidate starts in Swift.
                        guard let found = memchr(base + offset, Int32(needle[0]), bytes.count - offset)
                        else { return false }
                        offset = base.distance(to: found)
                        if needle.count <= bytes.count - offset,
                           needle.indices.allSatisfy({ bytes[offset + $0] | 0x20 == needle[$0] | 0x20 })
                        { return true }
                        offset += 1
                    }
                    return false
                }
            }
        }
    }

    static func isVertexAIUsageEntry(obj: Any) -> Bool {
        guard let obj = ClaudeJSONObject(obj) else { return false }
        return self.isVertexAIUsageEntry(obj: obj)
    }

    static func isVertexAIUsageEntry(obj: ClaudeJSONObject) -> Bool {
        self.isVertexAIUsageEntry(obj: obj, message: obj.dictionary("message"))
    }

    private static func isVertexAIUsageEntry(
        obj: ClaudeJSONObject,
        message: ClaudeJSONObject?,
        scanMetadata: Bool = true) -> Bool
    {
        // Primary detection: Vertex AI message IDs and request IDs have "vrtx" prefix
        // e.g., "msg_vrtx_0154LUXjFVzQGUca3yK2RUeo", "req_vrtx_011CWjK86SWeFuXqZKUtgB1H"
        if (message?["id"] as? String)?.contains("_vrtx_") == true
            || (obj["requestId"] as? String)?.contains("_vrtx_") == true
        {
            return true
        }

        // Secondary detection: model name with @ version separator (Vertex AI format)
        // e.g., "claude-opus-4-5@20251101" vs "claude-opus-4-5-20251101"
        if let model = message?["model"] as? String,
           model.hasPrefix("claude-"), model.contains("@")
        {
            return true
        }

        // The recursive walk already includes root and message metadata, requests, context, and client.
        return scanMetadata && Self.containsVertexAIMetadata(in: obj)
    }

    private static func containsVertexAIMetadata(in dict: ClaudeJSONObject) -> Bool {
        #if DEBUG
        recordClaudeScanWork(.vertexMetadataWalk)
        #endif
        return dict.contains { key, value in
            if self.containsClaudeVertexMarker(key, includeGCP: true) {
                return true
            }
            if self.vertexProviderKeys.contains(key.lowercased()),
               let text = value.string,
               self.containsClaudeVertexMarker(text)
            {
                return true
            }
            if let nested = value.dictionary {
                return self.containsVertexAIMetadata(in: nested)
            }
            // Array elements descend into dictionaries only, never into another array.
            return value.arrayContainsDictionary { self.containsVertexAIMetadata(in: $0) }
        }
    }

    private static func containsClaudeVertexMarker(_ value: String, includeGCP: Bool = false) -> Bool {
        let asciiMatch = value.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
            // Validate the entire decoded string before matching: a later combining scalar can
            // change Foundation's substring semantics even when the marker itself is ASCII.
            guard bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
            for index in bytes.indices {
                let first = bytes[index] | 0x20
                if first == 0x76, index + 5 < bytes.count, // vertex
                   bytes[index + 1] | 0x20 == 0x65,
                   bytes[index + 2] | 0x20 == 0x72,
                   bytes[index + 3] | 0x20 == 0x74,
                   bytes[index + 4] | 0x20 == 0x65,
                   bytes[index + 5] | 0x20 == 0x78
                {
                    return true
                }
                if includeGCP, first == 0x67, index + 2 < bytes.count, // gcp
                   bytes[index + 1] | 0x20 == 0x63,
                   bytes[index + 2] | 0x20 == 0x70
                {
                    return true
                }
            }
            return false
        }.flatMap(\.self)
        if let asciiMatch {
            return asciiMatch
        }

        let lower = value.lowercased()
        return lower.contains("vertex") || (includeGCP && lower.contains("gcp"))
    }

    private static func claudeRootExists(atPath path: String) throws -> Bool {
        var info = stat()
        guard path.withCString({ fstatat(AT_FDCWD, $0, &info, 0) }) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return false }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
        }
        return true
    }

    private static func claudeRootCandidates(for rootPath: String) -> [String] {
        if rootPath.hasPrefix("/var/") {
            return ["/private" + rootPath, rootPath]
        }
        if rootPath.hasPrefix("/private/var/") {
            let trimmed = String(rootPath.dropFirst("/private".count))
            return [rootPath, trimmed]
        }
        return [rootPath]
    }

    private struct ClaudeScanState {
        var cache: CostUsageCache
        var sourceFileIDs: [String: String]
        var sourceDayBounds: [String: CostUsageClaudeDayBounds]
        var sourceProjectPaths: [String: [String: String]]
        let previousWindow: (since: String, until: String)?
        let range: CostUsageDayRange
        let forceFullScan: Bool
        let changedPaths: Set<String>
        let pricingResolver: CostUsagePricing.ClaudeResolver
        let checkCancellation: CancellationCheck?
    }

    private static func processClaudeFile(
        path: String,
        stamp: CostUsageClaudeFileStamp,
        state: inout ClaudeScanState) throws
    {
        try state.checkCancellation?()
        let cached = state.cache.files[path]
        let sameFile = state.sourceFileIDs[path] == stamp.fileID

        if let cached, sameFile,
           cached.mtimeUnixMs == stamp.mtimeUnixMs,
           cached.size == stamp.size,
           !state.changedPaths.contains(path)
        {
            if !state.forceFullScan { return }
            if let previous = state.previousWindow, let bounds = state.sourceDayBounds[path] {
                if bounds.isOutside(since: state.range.scanSinceKey, until: state.range.scanUntilKey) {
                    state.cache.files[path]?.claudeRows = []
                    return
                }
                // A narrower window can uncover discarded duplicates unless both windows selected the whole file.
                if bounds.isInside(since: previous.since, until: previous.until),
                   bounds.isInside(since: state.range.scanSinceKey, until: state.range.scanUntilKey)
                {
                    return
                }
            }
        }

        let startOffset: Int64 = if let cached, sameFile, !state.forceFullScan,
                                    stamp.size > cached.size,
                                    cached.claudeRows != nil,
                                    let parsedBytes = cached.parsedBytes, parsedBytes > 0, parsedBytes <= stamp.size
        {
            parsedBytes
        } else {
            0
        }

        state.pricingResolver.prepareCatalog()
        #if DEBUG
        Self.recordClaudeScanWork(.transcriptParse(startOffset: startOffset))
        #endif
        var dayBounds = startOffset > 0 ? state.sourceDayBounds[path] : CostUsageClaudeDayBounds()
        // An append keeps each session's first cwd; a full parse recomputes them.
        let projectPaths = ClaudeSessionProjectPaths(startOffset > 0 ? state.sourceProjectPaths[path] ?? [:] : [:])
        let parsed = try Self.parseClaudeFileCancellable(
            fileURL: URL(fileURLWithPath: path),
            range: state.range,
            // Cross-file reconciliation selects the winner before filtering by provider.
            providerFilter: .all,
            existingRows: startOffset > 0 ? cached?.claudeRows ?? [] : [],
            startOffset: startOffset,
            pricingResolver: state.pricingResolver,
            recordDay: { dayBounds?.include($0) },
            projectPaths: projectPaths,
            checkCancellation: state.checkCancellation)
        let usage = CostUsageFileUsage(
            mtimeUnixMs: stamp.mtimeUnixMs,
            size: stamp.size,
            days: [:],
            parsedBytes: parsed.parsedBytes,
            codexCostCacheComplete: true,
            claudeRows: parsed.rows)
        state.cache.files[path] = usage
        state.sourceFileIDs[path] = stamp.fileID
        // Only a complete source scan can certify that no filtered timestamp lies beyond these bounds.
        let sourceKey = state.sourceFileIDs.index(forKey: path).map { state.sourceFileIDs[$0].key } ?? path
        state.sourceDayBounds[sourceKey] = parsed.parsedBytes == stamp.size ? dayBounds : nil
        state.sourceProjectPaths[sourceKey] = projectPaths.bySession.isEmpty ? nil : projectPaths.bySession
    }

    private static func inventoryClaudeRoots(
        _ roots: [URL],
        checkCancellation: CancellationCheck?) throws -> [String: CostUsageClaudeFileStamp]
    {
        var inventory: [String: CostUsageClaudeFileStamp] = [:]

        for root in roots {
            try checkCancellation?()
            let rootPath = root.path
            let rootCandidates = Self.claudeRootCandidates(for: rootPath)
            // A root that exists but cannot be inspected must fail the scan, not silently drop its sources.
            guard let existingRootPath = try rootCandidates.first(where: { try Self.claudeRootExists(atPath: $0) })
            else { continue }
            let existingRoot = existingRootPath == rootPath ? root : URL(fileURLWithPath: existingRootPath)
            if existingRoot.pathExtension == "jsonl",
               let stamp = try CostUsageClaudeFileStamp.readIfPresent(at: existingRoot)
            {
                inventory[existingRoot.path] = stamp
                continue
            }
            // Match FileManager's physical enumeration paths, including /private/var. The spelling
            // participates in cache identity and breaks ties between a transcript and a Cowork audit.
            guard let physical = realpath(existingRootPath, nil) else {
                if errno == ENOENT || errno == ENOTDIR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { free(physical) }
            var directories = [URL(fileURLWithPath: String(cString: physical), isDirectory: true)]
            while let directory = directories.popLast() {
                try checkCancellation?()
                do {
                    try autoreleasepool {
                        try Self.listClaudeDirectory(
                            directory,
                            directories: &directories,
                            inventory: &inventory,
                            checkCancellation: checkCancellation)
                    }
                } catch {
                    if !CostUsageClaudeFileStamp.isMissingFileError(error) { throw error }
                }
            }
        }
        return inventory
    }

    /// Most entries are workspace artifacts. Filter by directory-entry type and name before creating file URLs.
    private static func listClaudeDirectory(
        _ directory: URL,
        directories: inout [URL],
        inventory: inout [String: CostUsageClaudeFileStamp],
        checkCancellation: CancellationCheck?) throws
    {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return
            }
            try checkCancellation?()
            let type = Int(entry.pointee.d_type)
            let directoryEntry = type == Int(DT_DIR)
            let unknown = type == Int(DT_UNKNOWN)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes -> String? in
                let name = bytes.baseAddress!.assumingMemoryBound(to: CChar.self)
                let dot = CChar(UInt8(ascii: "."))
                guard name.pointee != dot else { return nil }
                if !directoryEntry, !unknown {
                    guard let suffix = strrchr(name, Int32(dot)),
                          strcasecmp(suffix, ".jsonl") == 0 else { return nil }
                }
                return String(validatingCString: name)
            }
            guard let name else { continue }
            #if DEBUG
            Self.recordClaudeScanWork(.inventoryURL)
            #endif
            let url = directory.appendingPathComponent(name, isDirectory: directoryEntry)
            do {
                // Ask Foundation about packages only for possible directories. Files still honor Finder visibility.
                let keys: Set<URLResourceKey> = if unknown {
                    [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .isPackageKey, .isVolumeKey]
                } else {
                    directoryEntry ? [.isHiddenKey, .isPackageKey, .isVolumeKey] : [.isHiddenKey]
                }
                let values = try url.resourceValues(forKeys: keys)
                guard values.isHidden != true else { continue }
                if directoryEntry || (values.isDirectory == true && values.isSymbolicLink != true) {
                    if values.isPackage != true, values.isVolume != true { directories.append(url) }
                } else if url.pathExtension.lowercased() == "jsonl",
                          let stamp = try CostUsageClaudeFileStamp.readIfPresent(at: url), stamp.size > 0
                {
                    inventory[url.path] = stamp
                }
            } catch {
                // A disappearing child must not hide its siblings or turn an unreadable directory into a partial scan.
                if !CostUsageClaudeFileStamp.isMissingFileError(error) { throw error }
            }
        }
    }

    // swiftlint:disable:next function_body_length
    static func loadClaudeReport(
        provider: UsageProvider,
        range: CostUsageDayRange,
        now: Date,
        options: Options,
        reportContext: CostUsageReportContext? = nil,
        menuRange: CostUsageDayRange? = nil,
        includeBreakdowns: Bool = false,
        checkCancellation: CancellationCheck?) throws -> ClaudeReportProjections
    {
        // Provider-specific by design: only native Claude transcripts carry project and session attribution.
        let buildsBreakdowns = includeBreakdowns && provider == .claude
        let roots = self.defaultClaudeProjectsRoots(options: options)
        let sourceInventory = try Self.inventoryClaudeRoots(roots, checkCancellation: checkCancellation)
        try checkCancellation?()

        let cacheContext = reportContext ?? .regular
        let cacheURL = CostUsageClaudeCacheIO.cacheFileURL(
            provider: provider,
            cacheRoot: options.cacheRoot,
            reportContext: cacheContext)
        let canonicalCachePath = cacheURL.standardizedFileURL.resolvingSymlinksInPath().path
        let cacheArtifactStamp = CostUsageClaudeFileStamp.read(at: cacheURL)
        let pricingURL = ModelsDevCache.cacheFileURL(cacheRoot: options.cacheRoot)
        let pricingArtifactStamp = CostUsageClaudeFileStamp.read(at: pricingURL)
        var reportKey = Self.claudeReportMemoKey(
            provider: provider,
            providerFilter: options.claudeLogProviderFilter,
            range: range,
            roots: roots,
            artifactStamps: (cache: cacheArtifactStamp, pricing: pricingArtifactStamp))
        // Provider-specific by design: Claude directory ownership invalidates the partition, not transcript rows.
        if provider == .claude, !options.claudeCostDeclarations.isEmpty {
            var declarations: [String: [String]] = [:]
            for declaration in options.claudeCostDeclarations {
                declarations[declaration.accountKey, default: []]
                    .append(contentsOf: declaration.projectsRoots.map(\.path))
            }
            reportKey.accountDeclarations = declarations.mapValues { $0.sorted() }
        }
        let memo = CostUsageClaudeReportMemo.shared
        let priorMemo = memo.entry(provider: provider, canonicalCachePath: canonicalCachePath)

        let menuPath = URL(fileURLWithPath: canonicalCachePath).deletingPathExtension()
            .appendingPathExtension("menu.json").path
        var menuKey = menuRange.map {
            Self.claudeReportMemoKey(
                provider: provider,
                providerFilter: options.claudeLogProviderFilter,
                range: $0,
                roots: roots,
                artifactStamps: (cacheArtifactStamp, pricingArtifactStamp))
        }
        menuKey?.accountDeclarations = reportKey.accountDeclarations
        let reusable = !options.forceRescan && (reportContext == nil || priorMemo?.hasWindowScopedRows == true)
            && priorMemo?.sourceInventory == sourceInventory && priorMemo?.reportKey == reportKey
            && (!buildsBreakdowns || priorMemo?.breakdowns != nil)
        if reusable, let priorMemo {
            try checkCancellation?()
            guard let menuKey else {
                return ClaudeReportProjections(
                    daily: priorMemo.report, breakdowns: buildsBreakdowns ? priorMemo.breakdowns : nil)
            }
            if let menu = memo.menuProjection(
                path: menuPath, key: menuKey, inventory: sourceInventory, cacheRoot: options.cacheRoot)
            {
                return menu
            }
        }

        var artifact = CostUsageClaudeCacheIO.load(
            provider: provider,
            cacheRoot: options.cacheRoot,
            reportContext: cacheContext,
            calendar: range.calendar)
        var cache = artifact.usage
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let refreshMs = Int64(max(0, options.refreshMinIntervalSeconds) * 1000)
        let windowExpanded = Self.requestedWindowExpandsCache(range: range, cache: cache)
        // Matching bounds alone cannot prove that legacy partial scans retained each file's narrow-window winner.
        let hasWindowScopedBaseline = priorMemo?.certifiesWindow(reportKey: reportKey, cache: cache) == true
        let needsWindowScopedRebuild = reportContext != nil && !hasWindowScopedBaseline
        let sourceInventoryChanged = priorMemo.map { $0.sourceInventory != sourceInventory } ?? false
        let cacheArtifactChanged = priorMemo.map {
            $0.reportKey.cacheArtifactStamp != cacheArtifactStamp
        } ?? false
        let scanConfigurationChanged = priorMemo.map {
            $0.reportKey.scanConfiguration != reportKey.scanConfiguration
        } ?? false
        let sourceIdentitiesChanged = artifact.sourceFileIDs != sourceInventory.mapValues(\.fileID)
        let forceFullScan = options
            .forceRescan || windowExpanded || scanConfigurationChanged || needsWindowScopedRebuild
        let shouldMutateCache = forceFullScan || sourceIdentitiesChanged || sourceInventoryChanged ||
            cacheArtifactChanged
            || (priorMemo == nil && (
                refreshMs == 0 || cache.lastScanUnixMs == 0 || nowMs - cache.lastScanUnixMs > refreshMs))
        let pricingResolver = CostUsagePricing.ClaudeResolver(now: now, cacheRoot: options.cacheRoot)

        if shouldMutateCache {
            try checkCancellation?()
            if options.forceRescan {
                cache = CostUsageCache(
                    version: cache.version,
                    lastScanUnixMs: cache.lastScanUnixMs,
                    timeZoneIdentifier: cache.timeZoneIdentifier)
                artifact.sourceFileIDs = [:]
                artifact.sourceDayBounds = [:]
                artifact.sourceProjectPaths = [:]
            }
            let changedPaths: Set<String> = if let priorMemo {
                Set(sourceInventory.keys.filter { path in
                    priorMemo.sourceInventory[path] != sourceInventory[path]
                })
            } else {
                []
            }
            let previousWindow: (since: String, until: String)? = if reportContext != nil, !options.forceRescan,
                                                                     let priorMemo,
                                                                     priorMemo.certifiesStoredWindow(
                                                                         reportKey: reportKey,
                                                                         cache: cache)
            {
                (since: priorMemo.reportKey.scanSinceKey, until: priorMemo.reportKey.scanUntilKey)
            } else {
                nil
            }
            var scanState = ClaudeScanState(
                cache: cache,
                sourceFileIDs: artifact.sourceFileIDs,
                sourceDayBounds: artifact.sourceDayBounds,
                sourceProjectPaths: artifact.sourceProjectPaths,
                previousWindow: previousWindow,
                range: range,
                forceFullScan: forceFullScan,
                changedPaths: changedPaths,
                pricingResolver: pricingResolver,
                checkCancellation: checkCancellation)

            for path in sourceInventory.keys.sorted() {
                guard let stamp = sourceInventory[path] else { continue }
                try Self.processClaudeFile(path: path, stamp: stamp, state: &scanState)
            }
            try checkCancellation?()

            cache = scanState.cache
            artifact.sourceFileIDs = scanState.sourceFileIDs.filter { sourceInventory[$0.key] != nil }
            artifact.sourceDayBounds = scanState.sourceDayBounds.filter { sourceInventory[$0.key] != nil }
            artifact.sourceProjectPaths = scanState.sourceProjectPaths.filter { sourceInventory[$0.key] != nil }
            cache.roots = nil

            for key in cache.files.keys where sourceInventory[key] == nil {
                cache.files.removeValue(forKey: key)
            }
        }

        func project(_ rows: ReconciledClaudeRows, in range: CostUsageDayRange) throws
            -> (CostUsageDailyReport, ClaudeReportBreakdowns?)
        {
            let daily = Self.buildClaudeReportFromCache(
                cache: cache, rows: rows, range: range, pricingResolver: pricingResolver)
            try checkCancellation?()
            let report = Self.claudeAccountReport(
                cache: cache, rows: rows, daily: daily, range: range, pricingResolver: pricingResolver)
            let breakdowns = buildsBreakdowns ? Self.buildClaudeReportBreakdowns(
                artifact: artifact, rows: rows, daily: report, range: range, pricingResolver: pricingResolver) : nil
            try checkCancellation?()
            return (report, breakdowns)
        }
        let reuseHistory = reusable && !shouldMutateCache
        var historyRows: ReconciledClaudeRows?
        var report: CostUsageDailyReport
        var breakdowns: ClaudeReportBreakdowns?
        if reuseHistory, let priorMemo {
            // The dashboard already refreshed first. Reconcile only the menu window below.
            CostUsageClaudeFragments.shared.evict(at: URL(fileURLWithPath: canonicalCachePath))
            report = priorMemo.report
            breakdowns = priorMemo.breakdowns
        } else {
            // Keep the same winner and summation order for both projections of this cache snapshot.
            var rows = Self.reconciledClaudeRows(
                cache: cache,
                providerFilter: options.claudeLogProviderFilter,
                // Provider-specific by design: only native Claude rows carry the account-directory partition.
                declarations: provider == .claude ? options.claudeCostDeclarations : [],
                scannedRoots: roots)
            if shouldMutateCache {
                Self.rebuildClaudeDays(cache: &cache, rows: rows)
                Self.pruneDays(cache: &cache, sinceKey: range.scanSinceKey, untilKey: range.scanUntilKey)
                cache.scanSinceKey = range.scanSinceKey
                cache.scanUntilKey = range.scanUntilKey
                // A scan timestamp alone must not replace the complete cache and invalidate its report memo.
                if cache != artifact.usage {
                    cache.lastScanUnixMs = nowMs
                }
            }

            rows.preparePrices(pricingResolver, breakdowns: buildsBreakdowns)
            artifact.usage = cache
            historyRows = rows
            (report, breakdowns) = try project(rows, in: range)
        }
        let committedCacheStamp: CostUsageClaudeFileStamp? = if shouldMutateCache {
            try CostUsageClaudeCacheIO.save(
                provider: provider,
                cache: artifact,
                cacheRoot: options.cacheRoot,
                reportContext: cacheContext,
                calendar: range.calendar,
                checkCancellation: checkCancellation)
        } else {
            nil
        }

        let finalCacheArtifactStamp = CostUsageClaudeFileStamp.read(at: cacheURL)
        let cacheArtifactIsCurrent = if shouldMutateCache {
            committedCacheStamp != nil && finalCacheArtifactStamp == committedCacheStamp
        } else {
            finalCacheArtifactStamp == cacheArtifactStamp
        }
        if cacheArtifactIsCurrent, !reuseHistory {
            // Keep the window certificate even if pricing was replaced during this pass.
            // The earlier pricing stamp makes report reuse miss and reprice cached rows.
            reportKey.cacheArtifactStamp = finalCacheArtifactStamp
            let stored = memo.store(
                provider: provider,
                canonicalCachePath: canonicalCachePath,
                sourceInventory: sourceInventory,
                reportKey: reportKey,
                report: report,
                breakdowns: breakdowns,
                hasWindowScopedRows: hasWindowScopedBaseline || (shouldMutateCache && forceFullScan))
            report = stored.report
        }
        if let menuRange, var menuKey {
            // Filtering winners alone loses earlier chunks in boundary files and losing copies in other roots.
            // Reuse the same certified-window transition as a rollover, without writing another transcript cache.
            let state = ClaudeScanState(
                cache: artifact.usage,
                sourceFileIDs: artifact.sourceFileIDs,
                sourceDayBounds: artifact.sourceDayBounds,
                sourceProjectPaths: artifact.sourceProjectPaths,
                previousWindow: (range.scanSinceKey, range.scanUntilKey),
                range: menuRange,
                forceFullScan: true,
                changedPaths: [],
                pricingResolver: pricingResolver,
                checkCancellation: checkCancellation)
            let (selected, boundaryWinners) = try Self.claudeMenuRows(
                historyRows,
                state: state,
                source: (roots, sourceInventory),
                options: options,
                prior: memo.entry(provider: provider, canonicalCachePath: menuPath))
            (report, breakdowns) = try project(selected, in: menuRange)
            if cacheArtifactIsCurrent {
                menuKey.cacheArtifactStamp = finalCacheArtifactStamp
                report = memo.store(
                    provider: provider,
                    canonicalCachePath: menuPath,
                    sourceInventory: sourceInventory,
                    reportKey: menuKey,
                    report: report,
                    breakdowns: breakdowns,
                    boundaryWinners: boundaryWinners).report
            }
        }
        return ClaudeReportProjections(daily: report, breakdowns: breakdowns)
    }

    private static func claudeMenuRows(
        _ rows: ReconciledClaudeRows?,
        state: ClaudeScanState,
        source: (roots: [URL], inventory: [String: CostUsageClaudeFileStamp]),
        options: Options,
        prior: @autoclosure () -> CostUsageClaudeReportMemo.Entry?) throws
        -> (ReconciledClaudeRows, CostUsageClaudeReportMemo.BoundaryWinners?)
    {
        let (roots, inventory) = source
        let menuRange = state.range
        if let rows, !rows.crossDayCopies, inventory.keys.allSatisfy({ path in
            guard let bounds = state.sourceDayBounds[path] else { return false }
            return bounds.isOutside(since: menuRange.scanSinceKey, until: menuRange.scanUntilKey)
                || bounds.isInside(since: menuRange.scanSinceKey, until: menuRange.scanUntilKey)
        }) {
            return (rows.selecting(menuRange), nil)
        }
        var menu = state
        lazy var previous = prior()
        var hidden: CostUsageClaudeReportMemo.BoundaryWinners = [:]
        for (path, stamp) in inventory {
            guard let bounds = state.sourceDayBounds[path],
                  !bounds.isOutside(since: menuRange.scanSinceKey, until: menuRange.scanUntilKey),
                  !bounds.isInside(since: menuRange.scanSinceKey, until: menuRange.scanUntilKey),
                  let full = state.cache.files[path]?.claudeRows
            else {
                try Self.processClaudeFile(path: path, stamp: stamp, state: &menu)
                continue
            }
            try state.checkCancellation?()
            // Within one file a winner still inside the menu always wins there too. Only keep
            // additional keyed chunks displaced by a copy outside the window, including an empty proof.
            let visible = full.filter { menuRange.scans($0.dayKey) }
            if let previous, previous.sourceInventory[path] == stamp,
               previous.reportKey.scanSinceKey == menuRange.scanSinceKey,
               previous.reportKey.scanUntilKey == menuRange.scanUntilKey,
               previous.reportKey.timeZoneIdentifier == menuRange.calendar.timeZone.identifier,
               let extra = previous.boundaryWinners?[path]
            {
                menu.cache.files[path]?.claudeRows = visible + extra
                hidden[path] = extra
            } else {
                try Self.processClaudeFile(path: path, stamp: stamp, state: &menu)
                guard menu.sourceDayBounds[path] != nil else { continue }
                let keys = Set(visible.compactMap(Self.claudeCanonicalRowKey))
                hidden[path] = menu.cache.files[path]?.claudeRows?.filter { row in
                    guard let key = Self.claudeCanonicalRowKey(row) else { return false }
                    return !keys.contains(key)
                }
            }
        }
        var selected = Self.reconciledClaudeRows(
            cache: menu.cache,
            providerFilter: options.claudeLogProviderFilter,
            declarations: options.claudeCostDeclarations,
            scannedRoots: roots)
        selected.preparePrices(state.pricingResolver, breakdowns: true)
        return (selected, hidden.isEmpty ? nil : hidden)
    }

    private static func claudeReportMemoKey(
        provider: UsageProvider,
        providerFilter: ClaudeLogProviderFilter,
        range: CostUsageDayRange,
        roots: [URL],
        artifactStamps: (cache: CostUsageClaudeFileStamp?, pricing: CostUsageClaudeFileStamp?))
        -> CostUsageClaudeReportMemoKey
    {
        let providerFilterKey = switch providerFilter {
        case .all: "all"
        case .vertexAIOnly: "vertex-ai-only"
        case .excludeVertexAI: "exclude-vertex-ai"
        }
        return CostUsageClaudeReportMemoKey(
            provider: provider,
            providerFilter: providerFilterKey,
            sinceKey: range.sinceKey,
            untilKey: range.untilKey,
            scanSinceKey: range.scanSinceKey,
            scanUntilKey: range.scanUntilKey,
            timeZoneIdentifier: range.calendar.timeZone.identifier,
            roots: roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }.sorted(),
            cacheArtifactStamp: artifactStamps.cache,
            pricingArtifactStamp: artifactStamps.pricing)
    }

    static func buildClaudeReportFromCache(
        cache: CostUsageCache,
        rows: ReconciledClaudeRows,
        indexes: [Int32]? = nil,
        range: CostUsageDayRange,
        pricingResolver: CostUsagePricing.ClaudeResolver,
        hasCompleteRows knownHasCompleteRows: Bool? = nil,
        includesTemporal: Bool = true,
        countsRequests: Bool = false,
        unresolvedDayModels: Set<ClaudeDayModelKey> = []) -> CostUsageDailyReport
    {
        var entries: [CostUsageDailyReport.Entry] = []
        var temporalBuckets = TemporalBuckets()
        var totals = ClaudeReportAggregate()
        var totalTokens = CostUsageDailyReport.OptionalCountAccumulator(0)
        var totalCost: Double = 0
        var costSeen = false
        var hasTokens = false
        let repricedCosts = self.claudeTemporalPricing(
            rows: rows,
            indexes: indexes,
            range: range,
            pricingResolver: pricingResolver,
            includesTemporal: includesTemporal,
            temporalBuckets: &temporalBuckets)

        let hasCompleteRows = knownHasCompleteRows
            ?? (!cache.files.isEmpty && cache.files.values.allSatisfy { $0.claudeRows != nil })
        let modelsByDay = hasCompleteRows
            ? Dictionary(grouping: repricedCosts.keys, by: \.day).mapValues { $0.map(\.model).sorted() }
            : cache.days.mapValues { $0.keys.sorted() }
        let dayKeys = modelsByDay.keys.sorted().filter {
            range.contains($0)
        }

        for day in dayKeys {
            let modelNames = modelsByDay[day] ?? []

            var daily = ClaudeReportAggregate()
            var daySampleCount = CostUsageDailyReport.OptionalCountAccumulator(0)
            var dayHasTokens = false
            var dayIncompleteCount = 0
            var dayPricedCount = CostUsageDailyReport.OptionalCountAccumulator(0)
            var dayCacheSavings = CostUsageCacheSavings()

            var breakdown: [CostUsageDailyReport.ModelBreakdown] = []
            var dayCost: Double = 0
            var dayCostSeen = false

            for model in modelNames {
                let key = ClaudeDayModelKey(day: day, model: model)
                let repricedCost = repricedCosts[key]
                let counts = hasCompleteRows
                    ? repricedCost ?? ClaudeReportAggregate()
                    : ClaudeReportAggregate(packed: cache.days[day]?[model] ?? [])
                dayCacheSavings.merge(counts.cacheSavings)
                let sampleCount = counts.sampleCount
                daySampleCount.add(sampleCount)
                dayHasTokens = dayHasTokens || sampleCount > 0

                // Cache tokens are tracked separately; totalTokens includes input + cache.
                daily.mergeTokens(counts)
                let incompleteCount = repricedCost?.incompleteRequestCount ?? 0
                dayIncompleteCount += incompleteCount
                let cost: Double? = if let repricedCost,
                                       sampleCount > 0,
                                       repricedCost.sampleCount == sampleCount,
                                       !repricedCost.unresolved,
                                       !unresolvedDayModels.contains(key),
                                       repricedCost.total.isFinite
                {
                    repricedCost.total
                } else {
                    nil
                }
                breakdown.append(
                    CostUsageDailyReport.ModelBreakdown(
                        modelName: model,
                        costUSD: cost,
                        totalTokens: sampleCount > 0 ? counts.totalTokens : nil,
                        incompleteRequestCount: incompleteCount > 0 ? incompleteCount : nil))
                if let cost {
                    dayPricedCount.add(sampleCount)
                    dayCost += cost
                    dayCostSeen = true
                }
            }

            var dayTokens = daily.input
            dayTokens.merge(daily.cacheRead)
            dayTokens.merge(daily.cacheCreate)
            dayTokens.merge(daily.output)
            let entryCost = dayCostSeen && dayCost.isFinite ? dayCost : nil
            let unpricedCount = daySampleCount.value.flatMap { samples in
                dayPricedCount.value.map { samples - $0 }
            }
            // With request rows, completed requests for models without a price are known unpriced coverage,
            // not missing history. Row-less legacy caches cannot prove that, so they keep the old shape.
            let hasCoverageGap = dayIncompleteCount > 0 || (hasCompleteRows && (unpricedCount ?? 0) > 0)
            entries.append(CostUsageDailyReport.Entry(
                date: day,
                inputTokens: dayHasTokens ? daily.input.value : nil,
                outputTokens: dayHasTokens ? daily.output.value : nil,
                cacheReadTokens: dayHasTokens ? daily.cacheRead.value : nil,
                cacheCreationTokens: dayHasTokens ? daily.cacheCreate.value : nil,
                totalTokens: dayHasTokens ? dayTokens.value : nil,
                requestCount: countsRequests ? daySampleCount.value : nil,
                costUSD: entryCost,
                modelsUsed: modelNames,
                modelBreakdowns: Self.sortedModelBreakdowns(breakdown),
                unpricedRequestCount: hasCoverageGap ? unpricedCount : nil,
                unmeteredRequestCount: dayIncompleteCount > 0 ? dayIncompleteCount : nil,
                estimatedRequestCount: hasCoverageGap ? dayPricedCount.value : nil))

            if hasCompleteRows, includesTemporal {
                entries[entries.count - 1].cacheSavings = dayCacheSavings
            }
            hasTokens = hasTokens || dayHasTokens
            totals.mergeTokens(daily)
            totalTokens.merge(dayTokens)
            if let entryCost {
                totalCost += entryCost
                costSeen = true
            }
        }

        let summary: CostUsageDailyReport.Summary? = entries.isEmpty
            ? nil
            : CostUsageDailyReport.Summary(
                totalInputTokens: hasTokens ? totals.input.value : nil,
                totalOutputTokens: hasTokens ? totals.output.value : nil,
                cacheReadTokens: hasTokens ? totals.cacheRead.value : nil,
                cacheCreationTokens: hasTokens ? totals.cacheCreate.value : nil,
                totalTokens: hasTokens ? totalTokens.value : nil,
                totalCostUSD: costSeen && totalCost.isFinite ? totalCost : nil)

        return CostUsageDailyReport(
            data: entries,
            summary: summary,
            hourly: self.sortedHourlyEntries(temporalBuckets.hourly),
            quotaSlices: self.sortedQuotaSlices(temporalBuckets.quotaSlices))
    }

    private static func claudePrice(_ row: ClaudeUsageRow, resolver: CostUsagePricing.ClaudeResolver) -> Double? {
        guard row.isIncomplete != true else { return nil }
        #if DEBUG
        recordClaudeScanWork(.reprice)
        #endif
        return resolver.costUSD(
            model: row.model,
            inputTokens: row.input,
            cacheReadInputTokens: row.cacheRead,
            cacheCreationInputTokens: row.cacheCreate,
            cacheCreationInputTokens1h: row.cacheCreate1h ?? 0,
            outputTokens: row.output,
            pricingDate: row.timestampUnixMs.map {
                Date(timeIntervalSince1970: Double($0) / 1000)
            })
    }

    private static func claudeTemporalPricing(
        rows: ReconciledClaudeRows,
        indexes: [Int32]? = nil,
        range: CostUsageDayRange,
        pricingResolver: CostUsagePricing.ClaudeResolver,
        includesTemporal: Bool,
        temporalBuckets: inout TemporalBuckets) -> [ClaudeDayModelKey: ClaudeReportAggregate]
    {
        var repricedCosts: [ClaudeDayModelKey: ClaudeReportAggregate] = [:]
        if !rows.isEmpty {
            pricingResolver.prepareCatalog()
        }

        for offset in 0..<(indexes?.count ?? rows.count) {
            let index = indexes.map { Int($0[offset]) } ?? offset
            let row = rows[index]
            let key = ClaudeDayModelKey(day: row.dayKey, model: row.model)
            var aggregate = repricedCosts[key] ?? ClaudeReportAggregate()
            if row.isIncomplete == true {
                aggregate.cacheSavings.isPartial = true
                aggregate.incompleteRequestCount += 1
                repricedCosts[key] = aggregate
                continue
            }
            aggregate.sampleCount += 1
            aggregate.input.add(row.input)
            aggregate.output.add(row.output)
            aggregate.cacheRead.add(row.cacheRead)
            aggregate.cacheCreate.add(row.cacheCreate)
            let isPriced = row.costPriced ?? (row.costNanos > 0)
            let currentPricingCost = rows.prices.isEmpty
                ? Self.claudePrice(row, resolver: pricingResolver) : rows.prices[index]
            if includesTemporal {
                aggregate.cacheSavings.merge(Self.claudeCacheSavings(
                    row: row,
                    pricedCost: currentPricingCost,
                    pricingResolver: pricingResolver))
            }
            let cost: Double? = if isPriced, row.costNanos == 0 {
                0
            } else if let currentPricingCost {
                currentPricingCost
            } else if isPriced {
                Double(row.costNanos) / Self.costScale
            } else {
                nil
            }
            if let cost {
                aggregate.total += cost
            } else {
                aggregate.unresolved = true
            }
            repricedCosts[key] = aggregate

            if includesTemporal {
                self.addClaudeTemporal(row: row, costUSD: cost, range: range, into: &temporalBuckets)
            }
        }

        return repricedCosts
    }
}
