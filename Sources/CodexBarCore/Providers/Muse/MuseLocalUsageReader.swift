import CoreFoundation
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Reads Muse token usage from the durable session logs the CLI writes locally.
///
/// The subscription quota response contains no historical token counts or billing amounts.
/// Muse Code records model turns
/// to `~/.local/share/muse/sessions/<YYYY>/<MM>/<DD>/<session>/session.jsonl`, which gives CodexBar the
/// same local token history it already derives for Claude and Codex — with no network call, no
/// credential, and no Keychain access.
///
/// Token semantics were verified against 1,431 recorded events: `reasoning_tokens` is a subset of
/// `output_tokens`, and `cached_tokens`/`cache_read_tokens` are subsets of `input_tokens` (and are
/// always equal to each other). A turn therefore totals `input_tokens + output_tokens`; adding the
/// cache or reasoning counters would double-count, in one sampled turn by 41,201 tokens against a
/// 41,231-token input. The `automated_review_completed` shape carries its own `total_tokens`, which
/// matched `input + output` in every observed event.
enum MuseLocalUsageReader {
    enum Coverage: Sendable {
        case complete
        case partial
        case unavailable
    }

    struct DailyReportResult: Sendable {
        let report: CostUsageDailyReport
        let coverage: Coverage

        var isAvailable: Bool {
            self.isComplete || !self.report.data.isEmpty
        }

        var isComplete: Bool {
            self.coverage == .complete
        }
    }

    struct Context: Sendable {
        let sessionsRoot: URL
        let defaultCacheRoot: URL

        init(environment: [String: String]) {
            let home = environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            let dataHome = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? home.appendingPathComponent(".local/share", isDirectory: true)
            let override = environment["MUSE_SESSIONS_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.sessionsRoot = override.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
                ?? dataHome.appendingPathComponent("muse/sessions", isDirectory: true)
            #if os(macOS)
            let defaultCache = home.appendingPathComponent("Library/Caches", isDirectory: true)
            #else
            let defaultCache = home.appendingPathComponent(".cache", isDirectory: true)
            #endif
            let cache = environment["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultCache
            self.defaultCacheRoot = cache.appendingPathComponent("CodexBar", isDirectory: true)
        }

        init(sessionsRoot: URL) {
            self.sessionsRoot = sessionsRoot
            self.defaultCacheRoot = sessionsRoot.appendingPathComponent(".codexbar-cache", isDirectory: true)
        }
    }

    struct Limits: Sendable {
        var files = 20000
        var lineBytes = 4 * 1024 * 1024
        var fileBytes = 256 * 1024 * 1024
        var totalBytes = 2 * 1024 * 1024 * 1024
        var retainedEventBytes = 16 * 1024 * 1024
        /// The bulk of a session log is `resource_usage_sampled` telemetry rather than model turns, so a
        /// busy tree reaches hundreds of megabytes. Files read to EOF are cached between scans, even
        /// when their coverage is partial; interrupted files restart on the next refresh rather than
        /// claiming within-file progress.
        var duration: TimeInterval = 30
    }

    enum ScanFailure: Error {
        case exhausted
    }

    private struct DayRange {
        let since: String?
        let until: String?

        func contains(_ day: String) -> Bool {
            (self.since.map { day >= $0 } ?? true) && (self.until.map { day <= $0 } ?? true)
        }
    }

    /// One budget per executor job, so a huge session tree degrades to partial coverage instead of
    /// blocking a refresh. The tree is routinely gigabytes across thousands of files.
    final class Budget {
        let limits: Limits
        private let cancellation: () throws -> Void
        private let started = ProcessInfo.processInfo.systemUptime
        private var files = 0
        private var bytes = 0
        private var retainedEventBytes = 0

        init(limits: Limits, cancellation: @escaping () throws -> Void) {
            self.limits = limits
            self.cancellation = cancellation
        }

        func check() throws {
            try self.cancellation()
            guard ProcessInfo.processInfo.systemUptime - self.started < self.limits.duration
            else { throw ScanFailure.exhausted }
        }

        func chargeFile(_ count: Int) throws {
            try self.check()
            self.files += 1
            guard self.files <= self.limits.files else { throw ScanFailure.exhausted }
            let (total, overflow) = self.bytes.addingReportingOverflow(count)
            self.bytes = overflow ? Int.max : total
            guard self.bytes <= self.limits.totalBytes else { throw ScanFailure.exhausted }
        }

        func chargeEvent(id: String, model: String) throws {
            try self.check()
            let strings = id.utf8.count.addingReportingOverflow(model.utf8.count)
            let escaped = strings.partialValue.multipliedReportingOverflow(by: 6)
            let event = escaped.partialValue.addingReportingOverflow(512)
            let retained = self.retainedEventBytes.addingReportingOverflow(event.partialValue)
            guard !strings.overflow, !escaped.overflow, !event.overflow, !retained.overflow,
                  retained.partialValue <= self.limits.retainedEventBytes
            else { throw ScanFailure.exhausted }
            self.retainedEventBytes = retained.partialValue
        }
    }

    /// Event kinds that carry a `usage` object. Only the two inference kinds are counted.
    ///
    /// `resource_usage_sampled` reuses the `usage` key for CPU and RSS telemetry, and
    /// `workflow_child_lifecycle` reports a child workflow's rollup whose turns are recorded on their
    /// own; counting either would corrupt the totals. Any other kind carrying token counts is unknown
    /// drift and downgrades coverage rather than being silently dropped.
    private static let countedKinds: Set<String> = ["model_completed", "automated_review_completed"]
    private static let ignoredKinds: Set<String> = [
        "resource_usage_sampled", "workflow_child_lifecycle", "goal_usage_attribution",
    ]

    /// Unknown event kinds with token fields indicate schema drift even when their usage shape changed.
    private static let tokenFieldPatterns = [
        "input_tokens", "output_tokens", "total_tokens", "cache_read_tokens", "cached_input_tokens", "cached_tokens",
        "cache_write_tokens", "reasoning_tokens",
    ].map { Data("\"\($0)\"".utf8) }

    /// Where the event starts and how a record ends when the CLI writes it. Any other spelling is decoded in full.
    private static let eventStart = Array(#""event":{"#.utf8)
    private static let recordEnd = Array("}}}".utf8)

    /// Every token field ends in `_tokens`. An escaped letter or underscore could hide a name, a lost line break a
    /// record.
    private static let fullDecodeMarkers = (["_tokens\"", "}{"] + Self.countedKinds.map { $0 + "\"" }
        + [#"\u005"#, #"\u006"#, #"\u007"#]).map { Array($0.utf8) }

    static func makeDailyReportWithStatus(
        context: Context,
        calendar: Calendar = .current,
        sinceDayKey: String? = nil,
        untilDayKey: String? = nil,
        cacheRoot: URL,
        customPricing: CostUsageCustomPricing = .empty,
        forceRescan: Bool = false,
        limits: Limits = Limits(),
        checkCancellation: @escaping () throws -> Void = {}) throws -> DailyReportResult
    {
        let budget = Budget(limits: limits, cancellation: checkCancellation)
        let range = DayRange(since: sinceDayKey, until: untilDayKey)
        var cache = MuseLocalUsageCacheIO.load(
            sessionsRoot: context.sessionsRoot,
            cacheRoot: cacheRoot,
            calendar: calendar)
        // A different line limit can change which records the parser sees, even at the same stamp.
        var cacheChanged = forceRescan || cache.lineByteLimit != limits.lineBytes
        if cacheChanged { cache.files = [:] }
        cache.lineByteLimit = limits.lineBytes
        var isComplete = true
        var scannedPaths = Set<String>()
        var seenEvents: [String: MuseLocalUsageCache.Event] = [:]
        var days: [String: MuseLocalUsageCache.DayTotals] = [:]

        do {
            let discoveryIsComplete = try self.discoverSessionLogs(root: context.sessionsRoot, budget: budget) { url in
                scannedPaths.insert(url.path)
                let entry = try self.fileEntry(
                    url: url,
                    cache: cache,
                    calendar: calendar,
                    budget: budget,
                    range: range)
                if cache.files[url.path] != entry {
                    cache.files[url.path] = entry
                    cacheChanged = true
                }
                if !entry.isComplete { isComplete = false }
                if !self.accumulate(
                    entry: entry,
                    range: range,
                    customPricing: customPricing,
                    into: &days,
                    seenEvents: &seenEvents)
                {
                    isComplete = false
                }
            }
            guard !scannedPaths.isEmpty || !discoveryIsComplete else {
                return DailyReportResult(report: .init(data: [], summary: nil), coverage: .unavailable)
            }
            // Unknown records affect coverage, but a finished directory walk still tells us which
            // files disappeared. A budget stop or discovery error must preserve unvisited paths.
            if discoveryIsComplete {
                for path in cache.files.keys where !scannedPaths.contains(path) {
                    cache.files.removeValue(forKey: path)
                    cacheChanged = true
                }
            } else {
                isComplete = false
            }
        } catch ScanFailure.exhausted {
            // Keep what was aggregated before the budget ran out; discarding it would report a busy
            // tree as "no usage" rather than as incomplete usage. The cache keeps the finished files so
            // the next refresh resumes instead of restarting.
            isComplete = false
        }

        // The artifact holds every retained event, so an unchanged tree must not encode and rewrite it.
        if cacheChanged {
            MuseLocalUsageCacheIO.save(
                cache: cache,
                sessionsRoot: context.sessionsRoot,
                cacheRoot: cacheRoot,
                calendar: calendar)
        }
        return self.result(days: days, isComplete: isComplete)
    }

    /// Reuses only files read to EOF whose identity and precise metadata still match, whose
    /// retained window covers the request, and whose cached events still validate. A reused
    /// entry keeps its own `isComplete`, so a partial file stays partial.
    private static func fileEntry(
        url: URL,
        cache: MuseLocalUsageCache,
        calendar: Calendar,
        budget: Budget,
        range: DayRange) throws -> MuseLocalUsageCache.FileEntry
    {
        guard let stamp = LocalUsageFileStamp.read(at: url) else { return .incomplete }
        if let cached = cache.files[url.path], cached.stamp == stamp,
           cached.covers(sinceDayKey: range.since, untilDayKey: range.until),
           cached.events.allSatisfy(\.isValid)
        {
            return cached
        }

        let parsed = try self.parseSessionLog(
            url: url,
            stamp: stamp,
            budget: budget,
            calendar: calendar,
            range: range)
        return LocalUsageFileStamp.read(at: url) == stamp ? parsed : .incomplete
    }

    /// Adds a file's turns, skipping only the individual ids another log already contributed.
    private static func accumulate(
        entry: MuseLocalUsageCache.FileEntry,
        range: DayRange,
        customPricing: CostUsageCustomPricing,
        into days: inout [String: MuseLocalUsageCache.DayTotals],
        seenEvents: inout [String: MuseLocalUsageCache.Event]) -> Bool
    {
        var complete = true
        for event in entry.events {
            guard range.contains(event.day) else { continue }
            // The record id is unique per durable event, so a turn copied into a second log is counted
            // once while that log's other turns still count.
            if let previous = seenEvents[event.id] {
                if previous != event { complete = false }
                continue
            }
            seenEvents[event.id] = event
            var totals = days[event.day] ?? MuseLocalUsageCache.DayTotals()
            var model = totals.models[event.model] ?? MuseLocalUsageCache.ModelTotals()
            // Validated events have nonnegative counters. Each subtotal is bounded by the day's total.
            guard let total = self.checkedAdd(totals.totalTokens, event.totalTokens) else {
                complete = false
                continue
            }
            totals.inputTokens += event.inputTokens
            totals.outputTokens += event.outputTokens
            totals.cacheReadTokens += event.cacheReadTokens
            totals.cacheWriteTokens += event.cacheWriteTokens
            totals.reasoningTokens += event.reasoningTokens
            totals.totalTokens = total
            totals.requestCount += 1
            model.totalTokens += event.totalTokens
            if let cost = MuseLocalPricing.estimate(event, customPricing: customPricing) {
                let subtotal = (model.costUSD ?? 0) + cost
                if subtotal.isFinite {
                    model.costUSD = subtotal
                    totals.pricedTokens += event.totalTokens
                    model.estimatedRequests += 1
                } else {
                    complete = false
                }
            }
            totals.models[event.model] = model
            days[event.day] = totals
        }
        return complete
    }

    private static func result(
        days: [String: MuseLocalUsageCache.DayTotals],
        isComplete: Bool) -> DailyReportResult
    {
        let daily = days.map { date, totals in
            let models = totals.models.sorted { $0.key < $1.key }
            let estimated = totals.models.values.reduce(0) { $0 + $1.estimatedRequests }
            var entry = CostUsageDailyReport.Entry(
                date: date,
                inputTokens: totals.inputTokens,
                outputTokens: totals.outputTokens,
                cacheReadTokens: totals.cacheReadTokens,
                cacheCreationTokens: totals.cacheWriteTokens,
                reasoningTokens: totals.reasoningTokens,
                totalTokens: totals.totalTokens,
                requestCount: totals.requestCount,
                costUSD: self.sumEstimatedCosts(models.compactMap(\.value.costUSD)),
                modelsUsed: nil,
                modelBreakdowns: models.map { name, model in
                    .init(modelName: name, costUSD: model.costUSD, totalTokens: model.totalTokens)
                },
                unpricedRequestCount: totals.requestCount - estimated,
                estimatedRequestCount: estimated)
            if isComplete { entry.pricedTokens = totals.pricedTokens }
            return entry
        }.sorted { $0.date < $1.date }
        let input = CheckedSum.integers(daily.compactMap(\.inputTokens))
        let output = CheckedSum.integers(daily.compactMap(\.outputTokens))
        let total = CheckedSum.integers(daily.compactMap(\.totalTokens))
        let complete = isComplete && input != nil && output != nil && total != nil
        return DailyReportResult(
            report: .init(
                data: daily,
                summary: daily.isEmpty ? nil : .init(
                    totalInputTokens: input,
                    totalOutputTokens: output,
                    totalTokens: total,
                    totalCostUSD: self.sumEstimatedCosts(daily.compactMap(\.costUSD)))),
            coverage: complete ? .complete : .partial)
    }

    /// Sums the priced rows while preserving a missing amount for an entirely unpriced period.
    private static func sumEstimatedCosts(_ amounts: [Double]) -> Double? {
        guard !amounts.isEmpty else { return nil }
        let sum = amounts.reduce(0, +)
        return sum.isFinite ? sum : nil
    }

    // MARK: - Discovery

    /// Enumerates `<root>/<YYYY>/<MM>/<DD>/<session>/session.jsonl` and returns whether the walk was complete.
    ///
    /// Only the date-partitioned tree is walked. Sibling stores such as `.msp-view-v1` hold snapshots
    /// and indexes, never a session log, so skipping dot directories cannot lose a turn.
    private static func discoverSessionLogs(
        root: URL,
        budget: Budget,
        visit: (URL) throws -> Void) throws -> Bool
    {
        var isComplete = true
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return true
        }

        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in isComplete = false; return true })
        else { return false }
        while let url = enumerator.nextObject() as? URL {
            try budget.check()
            let depth = enumerator.level
            if depth >= 5 { enumerator.skipDescendants() }
            guard depth == 5, url.lastPathComponent == "session.jsonl" else { continue }
            // Process immediately so a discovery timeout preserves completed work. Only parsing
            // uncached files consumes the file budget; a warm scan can reach later sessions.
            try visit(url)
        }
        return isComplete
    }

    // MARK: - Parsing

    private static func parseSessionLog(
        url: URL,
        stamp: LocalUsageFileStamp,
        budget: Budget,
        calendar: Calendar,
        range: DayRange) throws -> MuseLocalUsageCache.FileEntry
    {
        guard stamp.size <= budget.limits.fileBytes, let size = Int(exactly: stamp.size) else {
            return .incomplete
        }
        try budget.chargeFile(size)
        guard let handle = stamp.openForReading(url) else { return .incomplete }
        defer { try? handle.close() }
        var parsed = MuseLocalUsageCache.FileEntry(stamp: stamp, events: [], isComplete: true)
        var line = Data()
        var oversized = false
        var consumed = 0
        func consumeLine() throws {
            defer { line.removeAll(keepingCapacity: true); oversized = false }
            guard !oversized else { parsed.isComplete = false; return }
            guard !line.isEmpty else { return }
            switch self.parseLine(line, calendar: calendar) {
            case let .event(event):
                if let since = range.since, event.day < since { parsed.sinceDayKey = since; return }
                if let until = range.until, event.day > until { parsed.untilDayKey = until; return }
                try budget.chargeEvent(id: event.id, model: event.model)
                parsed.events.append(event)
            case .ignored: break
            case .unrecognized: parsed.isComplete = false
            }
        }
        func append(_ bytes: UnsafeRawBufferPointer) {
            if line.count + bytes.count <= budget.limits.lineBytes {
                line.append(contentsOf: bytes)
            } else {
                oversized = true
            }
        }
        while true {
            try budget.check()
            // Reading and decoding leave autoreleased copies; a large log would hold them all until it ends.
            let count: Int? = try autoreleasepool {
                guard let chunk = try? handle.read(upToCount: min(262_144, size - consumed + 1)) ?? Data()
                else { return nil }
                consumed += chunk.count
                guard consumed <= size else { return nil }
                try chunk.withUnsafeBytes { bytes in
                    var rest = bytes[...]
                    while let base = UnsafeRawBufferPointer(rebasing: rest).baseAddress,
                          let newline = memchr(base, 10, rest.count)
                    {
                        let end = rest.startIndex + base.distance(to: newline)
                        append(UnsafeRawBufferPointer(rebasing: rest[..<end]))
                        try consumeLine()
                        rest = rest[(end + 1)...]
                    }
                    append(UnsafeRawBufferPointer(rebasing: rest))
                }
                return chunk.count
            }
            guard let count else { return .incomplete }
            if count == 0 { break }
        }
        if !line.isEmpty || oversized { try consumeLine() }
        guard consumed == size else { return .incomplete }
        return parsed
    }

    /// Detects token fields on otherwise unknown event kinds.
    static func mayContainTokenCounts(_ data: Data) -> Bool {
        self.tokenFieldPatterns.contains { data.range(of: $0) != nil }
    }

    enum LineResult: Equatable {
        case event(MuseLocalUsageCache.Event)
        case ignored
        case unrecognized
    }

    /// Telemetry and tool output are most of a log. Without a token field, only what surrounds the event needs
    /// decoding.
    private static func hasNothingToCount(_ line: Data) -> Bool {
        let start: Int? = line.withUnsafeBytes { bytes in
            guard bytes.suffix(3).elementsEqual(self.recordEnd),
                  self.fullDecodeMarkers.allSatisfy({ self.offset(of: $0, in: bytes) == nil })
            else { return nil }
            return self.offset(of: self.eventStart, in: bytes)
        }
        guard let start else { return false }
        return self.decode(line.prefix(start + self.eventStart.count) + self.recordEnd) != nil
    }

    private static func offset(of marker: [UInt8], in bytes: UnsafeRawBufferPointer) -> Int? {
        guard let base = bytes.baseAddress else { return nil }
        var offset = 0
        while offset <= bytes.count - marker.count,
              let found = memchr(base + offset, Int32(marker[0]), bytes.count - marker.count + 1 - offset)
        {
            offset = base.distance(to: found)
            if memcmp(found, marker, marker.count) == 0 { return offset }
            offset += 1
        }
        return nil
    }

    /// Fails closed on a schema the shapes in `parseLine` were not verified against.
    private static func decode(_ data: Data) -> (record: [String: Any], event: [String: Any])? {
        guard let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              self.integer(record["schema_version"]) == 1,
              record["record_type"] as? String == "event",
              record["payload_type"] as? String == "runtime.session",
              self.integer(record["payload_schema_version"]) == 1,
              let payload = record["payload"] as? [String: Any],
              let event = payload["event"] as? [String: Any]
        else { return nil }
        return (record, event)
    }

    static func parseLine(_ data: Data, calendar: Calendar = .current) -> LineResult {
        if self.hasNothingToCount(data) { return .ignored }
        guard let (object, event) = self.decode(data) else { return .unrecognized }

        let kind = event["kind"] as? String ?? ""
        if self.ignoredKinds.contains(kind) { return .ignored }
        guard self.countedKinds.contains(kind) else {
            // An unknown kind with token counts is drift worth surfacing as partial coverage.
            return self.mayContainTokenCounts(data) ? .unrecognized : .ignored
        }
        guard let usage = event["usage"] as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty,
              let recordedAt = self.integer(object["recorded_at"]),
              recordedAt > 0, recordedAt <= 253_402_300_799_999_999,
              let input = self.integer(usage["input_tokens"]),
              let output = self.integer(usage["output_tokens"]),
              input >= 0, output >= 0,
              let total = self.checkedAdd(input, output)
        else {
            return .unrecognized
        }

        // `model` is a plain id for a model turn and a descriptor object for an automated review.
        let rawModel = event["model"] as? String ?? (event["model"] as? [String: Any])?["model_id"] as? String
        let model = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Recorded in microseconds since the epoch.
        let timestamp = Date(timeIntervalSince1970: Double(recordedAt) / 1_000_000)
        guard let cacheRead = self.counter(usage, keys: ["cache_read_tokens", "cached_input_tokens", "cached_tokens"]),
              let cacheWrite = self.counter(usage, keys: ["cache_write_tokens"]),
              let reasoning = self.counter(usage, keys: ["reasoning_tokens"]),
              cacheRead <= input, cacheWrite <= input, reasoning <= output,
              usage["total_tokens"] == nil || self.integer(usage["total_tokens"]) == total
        else { return .unrecognized }
        return .event(.init(
            id: id,
            day: CostUsageLocalDay.key(from: timestamp, calendar: calendar),
            model: model.isEmpty ? "unknown" : model,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheWriteTokens: cacheWrite,
            reasoningTokens: reasoning,
            totalTokens: total))
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(number.stringValue)
    }

    private static func counter(_ usage: [String: Any], keys: [String]) -> Int? {
        var value: Int?
        for key in keys {
            guard let raw = usage[key] else { continue }
            guard let parsed = self.integer(raw), parsed >= 0, value == nil || value == parsed else { return nil }
            value = parsed
        }
        return value ?? 0
    }

    // MARK: - Aggregation

    static func checkedAdd(_ lhs: Int, _ rhs: Int) -> Int? {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : result
    }
}
