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
        if forceRescan || cache.lineByteLimit != limits.lineBytes { cache.files = [:] }
        cache.lineByteLimit = limits.lineBytes
        var isComplete = true
        var scannedPaths = Set<String>()
        var seenEvents: [String: MuseLocalUsageCache.Event] = [:]
        var days: [String: MuseLocalUsageCache.DayTotals] = [:]

        do {
            let discovery = try self.discoverSessionLogs(root: context.sessionsRoot, budget: budget) { url in
                scannedPaths.insert(url.path)
                let entry = try self.fileEntry(
                    url: url,
                    cache: cache,
                    calendar: calendar,
                    budget: budget,
                    range: range)
                cache.files[url.path] = entry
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
            guard discovery.fileCount > 0 || !discovery.isComplete else {
                return DailyReportResult(report: .init(data: [], summary: nil), coverage: .unavailable)
            }
            // Unknown records affect coverage, but a finished directory walk still tells us which
            // files disappeared. A budget stop or discovery error must preserve unvisited paths.
            if discovery.isComplete {
                for path in cache.files.keys where !scannedPaths.contains(path) {
                    cache.files.removeValue(forKey: path)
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

        MuseLocalUsageCacheIO.save(
            cache: cache,
            sessionsRoot: context.sessionsRoot,
            cacheRoot: cacheRoot,
            calendar: calendar)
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
        guard let stamp = MuseLocalUsageCache.FileStamp.read(at: url) else {
            return .init(stamp: nil, events: [], isComplete: false)
        }
        if let cached = cache.files[url.path], cached.stamp == stamp, cached.isReusable,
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
        guard MuseLocalUsageCache.FileStamp.read(at: url) == stamp else {
            return .init(stamp: nil, events: [], isComplete: false)
        }
        return parsed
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
            return CostUsageDailyReport.Entry(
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
        }.sorted { $0.date < $1.date }
        let input = self.checkedSum(daily.compactMap(\.inputTokens))
        let output = self.checkedSum(daily.compactMap(\.outputTokens))
        let total = self.checkedSum(daily.compactMap(\.totalTokens))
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

    private struct Discovery {
        var fileCount = 0
        var isComplete = true
    }

    /// Enumerates `<root>/<YYYY>/<MM>/<DD>/<session>/session.jsonl`.
    ///
    /// Only the date-partitioned tree is walked. Sibling stores such as `.msp-view-v1` hold snapshots
    /// and indexes, never a session log, so skipping dot directories cannot lose a turn.
    private static func discoverSessionLogs(
        root: URL,
        budget: Budget,
        visit: (URL) throws -> Void) throws -> Discovery
    {
        var discovery = Discovery()
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return discovery
        }

        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in discovery.isComplete = false; return true })
        else { return Discovery(isComplete: false) }
        while let url = enumerator.nextObject() as? URL {
            try budget.check()
            let depth = enumerator.level
            if depth >= 5 { enumerator.skipDescendants() }
            guard depth == 5, url.lastPathComponent == "session.jsonl" else { continue }
            discovery.fileCount += 1
            // Process immediately so a discovery timeout preserves completed work. Only parsing
            // uncached files consumes the file budget; a warm scan can reach later sessions.
            try visit(url)
        }
        return discovery
    }

    // MARK: - Parsing

    private static func parseSessionLog(
        url: URL,
        stamp: MuseLocalUsageCache.FileStamp,
        budget: Budget,
        calendar: Calendar,
        range: DayRange) throws -> MuseLocalUsageCache.FileEntry
    {
        let incomplete = MuseLocalUsageCache.FileEntry(stamp: stamp, events: [], isComplete: false)
        guard stamp.size <= budget.limits.fileBytes, let size = Int(exactly: stamp.size) else {
            return incomplete
        }
        try budget.chargeFile(size)
        let descriptor = url.path.withCString { open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW) }
        guard descriptor >= 0 else { return incomplete }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        guard MuseLocalUsageCache.FileStamp.read(descriptor: descriptor) == stamp else {
            return incomplete
        }
        var parsed = MuseLocalUsageCache.FileEntry(stamp: stamp, events: [], isComplete: true)
        var line = Data()
        var oversized = false
        var consumed = 0
        var droppedEarlier = false
        var droppedLater = false
        func consumeLine() throws {
            defer { line.removeAll(keepingCapacity: true); oversized = false }
            guard !oversized else { parsed.isComplete = false; return }
            guard !line.isEmpty else { return }
            switch self.parseLine(line, calendar: calendar) {
            case let .event(event):
                if let since = range.since, event.day < since { droppedEarlier = true; return }
                if let until = range.until, event.day > until { droppedLater = true; return }
                try budget.chargeEvent(id: event.id, model: event.model)
                parsed.events.append(event)
            case .ignored: break
            case .unrecognized: parsed.isComplete = false
            }
        }
        while true {
            try budget.check()
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: min(65536, size - consumed + 1)) ?? Data()
            } catch {
                return incomplete
            }
            if chunk.isEmpty { break }
            consumed += chunk.count
            guard consumed <= size else { return incomplete }
            for byte in chunk {
                if byte == 10 {
                    try consumeLine()
                } else if line.count < budget.limits.lineBytes {
                    line.append(byte)
                } else {
                    oversized = true
                }
            }
        }
        if !line.isEmpty || oversized { try consumeLine() }
        guard consumed == size else { return incomplete }
        // The whole file was read against the stamp checked above, and the caller rechecks the
        // stamp before keeping this entry, so the result — complete or partial — is reusable
        // for exactly the window retained here.
        parsed.isReusable = true
        parsed.sinceDayKey = droppedEarlier ? range.since : nil
        parsed.untilDayKey = droppedLater ? range.until : nil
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

    static func parseLine(_ data: Data, calendar: Calendar = .current) -> LineResult {
        // Fail closed on a schema the shapes below were not verified against.
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              self.integer(object["schema_version"]) == 1,
              object["record_type"] as? String == "event",
              object["payload_type"] as? String == "runtime.session",
              self.integer(object["payload_schema_version"]) == 1,
              let payload = object["payload"] as? [String: Any],
              let event = payload["event"] as? [String: Any]
        else {
            return .unrecognized
        }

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

    static func checkedSum(_ values: [Int]) -> Int? {
        var total = 0
        for value in values {
            guard let next = self.checkedAdd(total, value) else { return nil }
            total = next
        }
        return total
    }
}
