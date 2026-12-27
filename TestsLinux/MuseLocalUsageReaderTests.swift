import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Muse records every model turn to `~/.local/share/muse/sessions/<Y>/<M>/<D>/<session>/session.jsonl`.
/// These fixtures mirror the record shapes observed in real logs, including the two `usage` payloads
/// that must never be counted.
struct MuseLocalUsageReaderTests {
    // MARK: - Fixtures

    private static func record(
        id: String,
        recordedAt: Int = Self.baseMicros,
        kind: String = "model_completed",
        usage: String = Self.modelTurnUsage,
        model: String? = "\"muse-example-model\"") -> String
    {
        let modelField = model.map { "\"model\":\($0)," } ?? ""
        return """
        {"schema_version":1,"id":"\(id)","stream":{"kind":"session","id":"s1"},"sequence":1,\
        "recorded_at":\(recordedAt),"record_type":"event","durability":"durable",\
        "payload_type":"runtime.session","payload_schema_version":1,\
        "payload":{"kind":"run","run_id":"r1","event":{"kind":"\(kind)",\(modelField)"usage":\(usage)}}}
        """
    }

    private static let modelTurnUsage = """
    {"input_tokens":34893,"output_tokens":229,"cached_tokens":0,"cache_write_tokens":0,\
    "cache_read_tokens":0,"reasoning_tokens":52}
    """

    /// A real turn where the cache counters nearly equal the input; summing them would double-count.
    private static let cachedTurnUsage = """
    {"input_tokens":41231,"output_tokens":100,"cached_tokens":41201,"cache_write_tokens":0,\
    "cache_read_tokens":41201,"reasoning_tokens":44}
    """

    private static let resourceSampleUsage = """
    {"cpu_children_ms":12,"cpu_self_ms":8,"fds_open":30,"procs_live":2,\
    "rss_self_bytes":123456,"rss_tree_bytes":234567,"unified_exec_live_sessions":1}
    """

    /// 2026-08-31 12:00:00 UTC in microseconds.
    private static let baseMicros = 1_788_177_600_000_000

    private static func makeTree(
        _ logs: [(day: String, session: String, lines: [String])]) throws -> URL
    {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("muse-reader-tests-\(UUID().uuidString)", isDirectory: true)
        for log in logs {
            let parts = log.day.split(separator: "-").map(String.init)
            let dir = root
                .appendingPathComponent(parts[0], isDirectory: true)
                .appendingPathComponent(parts[1], isDirectory: true)
                .appendingPathComponent(parts[2], isDirectory: true)
                .appendingPathComponent(log.session, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try log.lines.joined(separator: "\n").write(
                to: dir.appendingPathComponent("session.jsonl"),
                atomically: true,
                encoding: .utf8)
        }
        return root
    }

    private static func makeTree(
        _ lines: [String], day: String = "2026-08-31", session: String = "sess-1") throws -> URL
    {
        try self.makeTree([(day: day, session: session, lines: lines)])
    }

    private static func read(
        root: URL,
        sinceDayKey: String? = nil,
        cacheRoot: URL? = nil,
        customPricing: CostUsageCustomPricing = .empty,
        untilDayKey: String? = nil,
        forceRescan: Bool = false,
        limits: MuseLocalUsageReader.Limits = MuseLocalUsageReader.Limits()) throws
        -> MuseLocalUsageReader.DailyReportResult
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root),
            calendar: calendar,
            sinceDayKey: sinceDayKey,
            untilDayKey: untilDayKey,
            cacheRoot: cacheRoot ?? URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("muse-cache-\(UUID().uuidString)", isDirectory: true),
            customPricing: customPricing,
            forceRescan: forceRescan,
            limits: limits)
    }

    /// Cached files do not consume the file budget while parsing does, so a zero file budget can
    /// only produce totals when the scan was served from cache. That makes reuse observable
    /// without depending on timing.
    private static var noParseLimits: MuseLocalUsageReader.Limits {
        var limits = MuseLocalUsageReader.Limits()
        limits.files = 0
        return limits
    }

    // MARK: - Token semantics

    @Test
    func `Muse spend uses cached rates and preserves unpriced requests`() throws {
        let root = try Self.makeTree([
            Self.record(id: "wonder", usage: Self.cachedTurnUsage, model: "\"muse-wonder-1.0\""),
            Self.record(id: "full", usage: Self.cachedTurnUsage, model: "\"muse-custom-model\""),
            Self.record(id: "unknown"),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        let withoutOverride = try #require(Self.read(root: root, cacheRoot: cache).report.data.first)
        #expect(withoutOverride.unpricedRequestCount == 2)
        #expect(withoutOverride.pricedTokens == 41331)
        #expect(abs((withoutOverride.costUSD ?? -1) - 0.0103602) < 0.0000001)

        let customPricing = CostUsageCustomPricing.parse(Data("""
        {"muse/muse-custom-model":{"input":8,"cacheRead":0.20,"output":40}}
        """.utf8))
        let report = try Self.read(root: root, cacheRoot: cache, customPricing: customPricing).report
        let entry = try #require(report.data.first)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 2)
        #expect(entry.pricedTokens == 82662)
        #expect(abs((report.summary?.totalCostUSD ?? -1) - 0.0228404) < 0.0000001)
        let full = try #require(entry.modelBreakdowns?.first { $0.modelName == "muse-custom-model" })
        #expect(abs((full.costUSD ?? -1) - 0.0124802) < 0.0000001)
        let snapshot = CostUsageFetcher.tokenSnapshot(
            from: report, now: Date(timeIntervalSince1970: Double(Self.baseMicros) / 1_000_000),
            costProvenance: .listPriceEstimate)
        let text = CodexBarCLI.renderCostText(provider: .muse, snapshot: snapshot, useColor: false)
        #expect(text.contains("The estimate covers 82,662 of 117,784 tokens."))
    }

    @Test
    func `narrowing a partial Muse scan keeps dated spend without claiming token coverage`() async throws {
        let dayMicros = 86_400_000_000
        let model = #""muse-wonder-1.0""#
        let older = Self.record(id: "older", recordedAt: Self.baseMicros - 10 * dayMicros, model: model)
        let priced = Self.record(id: "priced", recordedAt: Self.baseMicros - dayMicros, model: model)
        let root = try Self.makeTree([
            ("2026-08-21", "older", [older]),
            ("2026-08-30", "a", [priced]),
            ("2026-08-31", "b", [Self.record(id: "unpriced"), "not JSON"]),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let now = Date(timeIntervalSince1970: Double(Self.baseMicros) / 1_000_000)
        let source = try await CostUsageFetcher.loadMuseLocalSnapshot(
            environment: ["HOME": root.path, "MUSE_SESSIONS_DIR": root.path],
            now: now,
            historyDays: 30,
            options: .init(cacheRoot: root.appendingPathComponent("cache"), calendar: calendar))
        let week = source.selecting(.rolling(days: 7), now: now, calendar: calendar)
        #expect(week.historyScanIsPartial)
        let amount = try #require(source.daily.first { $0.date == "2026-08-30" }?.costUSD)
        #expect(week.last30DaysCostUSD == amount)
        #expect(week.last30DaysTokens == 70244)
        #expect(week.daily.allSatisfy { $0.pricedTokens == nil })
        let text = CodexBarCLI.renderCostText(provider: .muse, snapshot: week, useColor: false)
        #expect(text.contains("1 recorded request had no price"))
        #expect(!text.contains("The estimate covers"))
        #expect(source.selecting(.rolling(days: 1), now: now, calendar: calendar).last30DaysCostUSD == nil)
    }

    @Test
    func `Muse overrides price cache writes once at the explicit rate`() throws {
        let event = MuseLocalUsageCache.Event(
            id: "written-cache",
            day: "2026-08-31",
            model: "muse-custom-model",
            inputTokens: 1000,
            outputTokens: 100,
            cacheReadTokens: 200,
            cacheWriteTokens: 300,
            reasoningTokens: 0,
            totalTokens: 1100)
        let pricing = CostUsageCustomPricing.parse(Data("""
        {"muse/muse-custom-model":{"input":1,"output":10,"cacheRead":0.1,"cacheWrite":2}}
        """.utf8))
        let actual = try #require(MuseLocalPricing.estimate(event, customPricing: pricing))
        #expect(abs(actual - 0.00212) < 0.0000001)
        let ordinary = CostUsageCustomPricing.parse(Data("""
        {"muse/muse-custom-model":{"input":1,"output":10,"cacheRead":0.1}}
        """.utf8))
        let inputRateCost = try #require(MuseLocalPricing.estimate(event, customPricing: ordinary))
        #expect(abs(inputRateCost - 0.00182) < 0.0000001)
        var overlapping = event
        overlapping.cacheWriteTokens = 900
        #expect(MuseLocalPricing.estimate(overlapping, customPricing: pricing) == nil)
    }

    @Test(arguments: [
        ("muse-wonder-1.0", 24.20),
        ("muse-spark-1.1", 5.65),
        ("muse-spark-1.2", 5.65),
        ("muse-spark-1.3", 5.65),
        ("muse-spark-1.2-contributor", 0.302),
        ("muse-spark-1.3-contributor", 0.302),
        ("muse-ember-1.0", 1.812),
        ("muse-ember-1.1", 0.422),
    ])
    func `published Muse rates charge each token once`(modelAndPrice: (String, Double)) throws {
        let (model, expected) = modelAndPrice
        let event = MuseLocalUsageCache.Event(
            id: "rate",
            day: "2026-08-31",
            model: model,
            inputTokens: 2_000_000,
            outputTokens: 1_000_000,
            cacheReadTokens: 1_000_000,
            cacheWriteTokens: 0,
            reasoningTokens: 100,
            totalTokens: 3_000_000)
        let actual = try #require(MuseLocalPricing.estimate(event, customPricing: .empty))
        #expect(abs(actual - expected) < 0.0000001)
    }

    @Test(arguments: [
        (200_000, 0.00085),
        (200_001, 0.0025503),
    ])
    func `Muse Ember switches the entire request to long-context rates above 200k input tokens`(
        inputAndCost: (Int, Double)) throws
    {
        let (input, expectedCost) = inputAndCost
        let event = MuseLocalUsageCache.Event(
            id: "ember",
            day: "2026-08-31",
            model: "muse-ember-1.0",
            inputTokens: input,
            outputTokens: 100,
            cacheReadTokens: 200_000,
            cacheWriteTokens: 0,
            reasoningTokens: 0,
            totalTokens: input + 100)
        let actual = try #require(MuseLocalPricing.estimate(event, customPricing: .empty))
        #expect(abs(actual - expectedCost) < 0.0000001)
    }

    /// Verified across 1,431 recorded events: reasoning is a subset of output and the cache counters
    /// are subsets of input, so a turn totals input + output.
    @Test
    func `a turn totals input plus output without double-counting cache or reasoning`() throws {
        let root = try Self.makeTree([Self.record(
            id: "e1",
            usage: Self.cachedTurnUsage)])
        let result = try Self.read(root: root)

        #expect(result.coverage == .complete)
        let entry = try #require(result.report.data.first)
        #expect(entry.date == "2026-08-31")
        #expect(entry.inputTokens == 41231)
        #expect(entry.outputTokens == 100)
        // 41,231 + 100 — not 41,231 + 100 + 41,201 + 44.
        #expect(entry.totalTokens == 41331)
        // The cache and reasoning counters are still reported, just never added to the total.
        #expect(entry.cacheReadTokens == 41201)
        #expect(entry.reasoningTokens == 44)
        #expect(entry.requestCount == 1)
        #expect(entry.costUSD == nil)
    }

    /// `resource_usage_sampled` reuses the `usage` key for CPU and RSS telemetry.
    @Test
    func `resource telemetry is never counted as tokens`() throws {
        let root = try Self.makeTree([
            Self.record(
                id: "e1"),
            Self.record(
                id: "e2",
                kind: "resource_usage_sampled",
                usage: Self.resourceSampleUsage,
                model: nil),
        ])
        let result = try Self.read(root: root)

        #expect(result.coverage == .complete)
        let entry = try #require(result.report.data.first)
        #expect(entry.requestCount == 1)
        #expect(entry.totalTokens == 35122)
    }

    /// The nested copy of the header must not stand in for the one of the record.
    @Test(arguments: [
        "\"schema_version\":",
        "\"payload_schema_version\":",
        "\"record_type\":\"",
        "\"payload_type\":\"",
        "\"event\":{\"",
    ], ["\"event\":{", "\"stream\":{", "\"payload\":{"])
    func `telemetry with an unknown header still reports incomplete history`(field: String, object: String) throws {
        let copy = #""schema_version":1,"record_type":"event","payload_type":"runtime.session","payload_schema_version":1,"#
        let sample = Self
            .record(id: "e2", kind: "resource_usage_sampled", usage: Self.resourceSampleUsage, model: nil)
            .replacingOccurrences(of: field, with: field == #""event":{""# ? #""details":{""# : field + "9")
            .replacingOccurrences(of: object, with: object + copy)
        let result = try Self.read(root: Self.makeTree([Self.record(id: "e1"), sample]))
        #expect(result.coverage == .partial)
        #expect(result.report.summary?.totalTokens == 35122)
    }

    @Test
    func `a lost line break after telemetry reports incomplete history`() throws {
        let sample = Self.record(id: "e2", kind: "resource_usage_sampled", usage: Self.resourceSampleUsage, model: nil)
        let result = try Self.read(root: Self.makeTree([Self.record(id: "e1"), sample + sample]))
        #expect(result.coverage == .partial)
        #expect(result.report.summary?.totalTokens == 35122)
    }

    @Test
    func `a turn with escaped names is counted`() throws {
        let escaped = Self.record(id: "e1").replacingOccurrences(of: "model_completed", with: #"model\u005fcompleted"#)
            .replacingOccurrences(of: "_tokens", with: #"\u005Ftokens"#)
        let result = try Self.read(root: Self.makeTree([escaped]))
        #expect(result.coverage == .complete)
        #expect(result.report.summary?.totalTokens == 35122)
    }

    /// Token names inside a tool's output are text, and a line can be longer than one read.
    @Test
    func `turns around long tool output are counted`() throws {
        let output = #"{\"kind\":\"model_completed\",\"input_tokens\":7}\n"#
        let text = "\"" + String(repeating: output, count: 12000) + "\""
        let long = Self.record(id: "tool", kind: "tool_completed", usage: "{}", model: text)
        #expect(long.utf8.count > 600_000)
        let root = try Self.makeTree([Self.record(id: "e1"), long, Self.record(id: "e2"), "", Self.record(id: "e3")])
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try Self.read(root: root)
        #expect(result.coverage == .complete)
        #expect(result.report.summary?.totalTokens == 3 * 35122)

        var limits = MuseLocalUsageReader.Limits()
        limits.lineBytes = 300_000
        let limited = try Self.read(root: root, limits: limits)
        #expect(limited.coverage == .partial)
        #expect(limited.report.summary?.totalTokens == 3 * 35122)
    }

    /// A child workflow's rollup repeats turns that are recorded on their own.
    @Test
    func `child workflow rollups are not counted twice`() throws {
        let root = try Self.makeTree([
            Self.record(
                id: "e1"),
            Self.record(
                id: "e2",
                kind: "workflow_child_lifecycle",
                model: nil),
        ])
        let result = try Self.read(root: root)
        #expect(result.report.data.first?.requestCount == 1)
    }

    @Test
    func `automated review turns are counted and use their descriptor model id`() throws {
        let usage = """
        {"input_tokens":900,"output_tokens":100,"cached_input_tokens":300,\
        "non_cached_input_tokens":600,"reasoning_tokens":40,"total_tokens":1000}
        """
        let model = """
        {"provider_id":"meta","model_id":"muse-example-model","reasoning_effort":"low"}
        """
        let root = try Self.makeTree([Self.record(
            id: "e1",
            kind: "automated_review_completed",
            usage: usage,
            model: model)])
        let result = try Self.read(root: root)

        let entry = try #require(result.report.data.first)
        #expect(entry.totalTokens == 1000)
        #expect(entry.cacheReadTokens == 300)
        #expect(entry.modelBreakdowns?.first?.modelName == "muse-example-model")
    }

    // MARK: - Identity and drift

    @Test
    func `a turn copied into a second log is counted once`() throws {
        let line = Self.record(
            id: "shared-event")
        let root = try Self.makeTree([
            (day: "2026-08-31", session: "sess-1", lines: [line]),
            (day: "2026-08-31", session: "sess-2", lines: [line]),
        ])
        let result = try Self.read(root: root)
        #expect(result.report.data.first?.requestCount == 1)
    }

    /// A second log may hold one already-counted turn alongside unique ones. Dropping the whole file
    /// on that overlap would silently under-report; only the repeated id may be skipped.
    @Test
    func `a partially overlapping log keeps its unique turns`() throws {
        let shared = Self.record(
            id: "shared-event")
        let unique = Self.record(
            id: "unique-event",
            usage: Self.cachedTurnUsage)
        let root = try Self.makeTree([
            (day: "2026-08-31", session: "sess-1", lines: [shared]),
            (day: "2026-08-31", session: "sess-2", lines: [shared, unique]),
        ])
        let result = try Self.read(root: root)

        let entry = try #require(result.report.data.first)
        // The shared turn counts once; the second log's unique turn is still counted.
        #expect(entry.requestCount == 2)
        #expect(entry.totalTokens == 76453)
    }

    @Test
    func `an unknown token bearing schema reports incomplete history`() throws {
        let line = Self.record(
            id: "e1")
            .replacingOccurrences(of: "\"schema_version\":1", with: "\"schema_version\":2")
        let root = try Self.makeTree([line])
        let result = try Self.read(root: root)
        #expect(result.report.data.isEmpty)
        #expect(result.coverage == .partial)
        #expect(!result.isAvailable)
    }

    /// An unrecognized kind carrying token counts is drift, and must downgrade coverage instead of
    /// silently vanishing from the totals.
    @Test
    func `an unknown token-bearing kind downgrades coverage`() throws {
        let root = try Self.makeTree([
            Self.record(
                id: "e1"),
            Self.record(
                id: "e2",
                kind: "future_inference_kind"),
        ])
        let result = try Self.read(root: root)
        #expect(result.coverage == .partial)
        #expect(result.report.data.first?.requestCount == 1)
    }

    @Test
    func `an absent sessions tree reports unavailable rather than zero usage`() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("muse-missing-\(UUID().uuidString)", isDirectory: true)
        let result = try Self.read(root: root)
        #expect(result.coverage == .unavailable)
        #expect(!result.isAvailable)
    }

    // MARK: - Windowing and cache

    @Test
    func `days outside the requested window are skipped`() throws {
        let root = try Self.makeTree([
            (day: "2026-08-20", session: "old", lines: [Self.record(
                id: "old-1",
                recordedAt: Self.baseMicros - 950_400_000_000)]),
            (day: "2026-08-31", session: "new", lines: [Self.record(
                id: "new-1")]),
        ])
        let result = try Self.read(root: root, sinceDayKey: "2026-08-25")
        #expect(result.report.data.map(\.date) == ["2026-08-31"])
    }

    @Test
    func `a continuing session in an old directory contributes its current event date`() throws {
        let root = try Self.makeTree(
            [Self.record(
                id: "current")],
            day: "2025-01-01",
            session: "long-lived")
        let result = try Self.read(root: root, sinceDayKey: "2026-08-25")
        #expect(result.coverage == .complete)
        #expect(result.report.data.map(\.date) == ["2026-08-31"])
        #expect(result.report.summary?.totalTokens == 35122)
    }

    @Test
    func `boolean fractional and contradictory counters are rejected`() {
        for usage in [
            #"{"input_tokens":true,"output_tokens":2}"#,
            #"{"input_tokens":1.5,"output_tokens":2}"#,
            #"{"input_tokens":10,"output_tokens":2,"cached_tokens":true}"#,
            #"{"input_tokens":10,"output_tokens":2,"cached_tokens":3,"cache_read_tokens":4}"#,
            #"{"input_tokens":10,"output_tokens":2,"reasoning_tokens":3}"#,
            #"{"input_tokens":10,"output_tokens":2,"total_tokens":20}"#,
        ] {
            let line = Self.record(
                id: "invalid",
                usage: usage)
            #expect(MuseLocalUsageReader.parseLine(Data(line.utf8)) == .unrecognized)
        }
    }

    @Test
    func `overflow preserves a known subtotal with partial coverage`() throws {
        let usage = "{\"input_tokens\":\(Int.max),\"output_tokens\":0}"
        let root = try Self.makeTree([
            Self.record(
                id: "first",
                usage: usage),
            Self.record(
                id: "second",
                usage: usage),
        ], session: "huge")
        let result = try Self.read(root: root)
        #expect(result.coverage == .partial)
        #expect(result.report.data.first?.totalTokens == Int.max)
        #expect(result.report.data.first?.costUSD == nil)
        #expect(result.report.summary?.totalCostUSD == nil)
    }

    @Test
    func `same size and modification time rotation invalidates the file cache`() throws {
        let line = Self.record(
            id: "first",
            usage: #"{"input_tokens":10,"output_tokens":20}"#)
        let root = try Self.makeTree([line], session: "rotate")
        let cache = root.appendingPathComponent("cache")
        let url = root.appendingPathComponent("2026/08/31/rotate/session.jsonl")
        let before = try Self.read(root: root, cacheRoot: cache)
        let modified = try #require(try url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate)
        let replacement = line.replacingOccurrences(of: "\"input_tokens\":10", with: "\"input_tokens\":50")
        #expect(replacement.utf8.count == line.utf8.count)
        try replacement.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        let after = try Self.read(root: root, cacheRoot: cache)
        #expect(before.report.summary?.totalTokens == 30)
        #expect(after.report.summary?.totalTokens == 70)
    }

    @Test
    func `cache scope follows the selected session root`() throws {
        let first = try Self.makeTree([Self.record(
            id: "same-id")], session: "a")
        let second = try Self.makeTree([Self.record(
            id: "same-id",
            usage: Self.cachedTurnUsage)], session: "a")
        let cache = first.appendingPathComponent("cache")
        #expect(try Self.read(root: first, cacheRoot: cache).report.summary?.totalTokens == 35122)
        #expect(try Self.read(root: second, cacheRoot: cache).report.summary?.totalTokens == 41331)
        #expect(try Self.read(root: first, cacheRoot: cache).report.summary?.totalTokens == 35122)
    }

    /// A second scan must reuse the cache and still report the same totals.
    @Test
    func `a warm scan reproduces the cold scan totals`() throws {
        let root = try Self.makeTree([
            Self.record(
                id: "e1"),
            Self.record(
                id: "e2",
                usage: Self.cachedTurnUsage),
        ])
        let cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("muse-cache-\(UUID().uuidString)", isDirectory: true)

        let cold = try Self.read(root: root, cacheRoot: cacheRoot)
        let warm = try Self.read(root: root, cacheRoot: cacheRoot)

        #expect(cold.coverage == .complete)
        #expect(warm.coverage == .complete)
        #expect(cold.report.data.first?.totalTokens == 76453)
        #expect(warm.report.data.first?.totalTokens == cold.report.data.first?.totalTokens)
        #expect(warm.report.data.first?.requestCount == 2)
    }

    /// Appending to a log changes its size and mtime, so the cached entry must be replaced.
    @Test
    func `an appended log is rescanned rather than served from cache`() throws {
        let root = try Self.makeTree([Self.record(
            id: "e1")])
        let cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("muse-cache-\(UUID().uuidString)", isDirectory: true)
        let cold = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(cold.report.data.first?.requestCount == 1)

        let log = root.appendingPathComponent("2026/08/31/sess-1/session.jsonl")
        let appended = try String(contentsOf: log, encoding: .utf8) + "\n" + Self.record(
            id: "e2",
            usage: Self.cachedTurnUsage)
        try appended.write(to: log, atomically: true, encoding: .utf8)

        let warm = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(warm.report.data.first?.requestCount == 2)
        #expect(warm.report.data.first?.totalTokens == 76453)
    }

    /// An unrecognized line makes a fully read file partial, not unread. Re-reading it on every
    /// refresh replays the same result at full scan cost, so the unchanged file must be served
    /// from cache while coverage stays partial.
    @Test(arguments: ["schema", "kind"])
    func `an unchanged file with unrecognized events is reused and stays partial`(variant: String) throws {
        let future = variant == "schema"
            ? Self.record(id: "future")
            .replacingOccurrences(of: "\"schema_version\":1", with: "\"schema_version\":2")
            : Self.record(id: "future", kind: "future_inference_kind")
        let root = try Self.makeTree([Self.record(id: "e1"), future])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")

        let cold = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(cold.coverage == .partial)
        #expect(cold.report.summary?.totalTokens == 35122)

        let warm = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(warm.coverage == .partial)
        #expect(warm.report.data.first?.requestCount == 1)
        #expect(warm.report.summary?.totalTokens == 35122)
    }

    @Test
    func `a changed log is rescanned after a partial scan was cached`() throws {
        let root = try Self.makeTree([
            Self.record(id: "e1"),
            Self.record(id: "future", kind: "future_inference_kind"),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        #expect(try Self.read(root: root, cacheRoot: cacheRoot).report.data.first?.requestCount == 1)

        let log = root.appendingPathComponent("2026/08/31/sess-1/session.jsonl")
        let appended = try String(contentsOf: log, encoding: .utf8) + "\n" + Self.record(
            id: "e2",
            usage: Self.cachedTurnUsage)
        try appended.write(to: log, atomically: true, encoding: .utf8)

        let warm = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(warm.coverage == .partial)
        #expect(warm.report.data.first?.requestCount == 2)
        #expect(warm.report.data.first?.totalTokens == 76453)
    }

    @Test
    func `force rescan bypasses a reusable partial scan`() throws {
        let root = try Self.makeTree([
            Self.record(id: "e1"),
            Self.record(id: "future", kind: "future_inference_kind"),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        #expect(try Self.read(root: root, cacheRoot: cacheRoot).report.summary?.totalTokens == 35122)

        let forced = try Self.read(
            root: root, cacheRoot: cacheRoot, forceRescan: true, limits: Self.noParseLimits)
        #expect(forced.report.summary?.totalTokens == nil)
        #expect(try Self.read(root: root, cacheRoot: cacheRoot).report.summary?.totalTokens == 35122)
    }

    /// A file the scan could not read through (here: over the per-file byte limit) must not be
    /// cached as an empty result; the next scan has to read it for real.
    @Test
    func `a file that was not read to completion is not served from cache`() throws {
        let root = try Self.makeTree([Self.record(id: "e1")])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        var limits = MuseLocalUsageReader.Limits()
        limits.fileBytes = 10

        let blocked = try Self.read(root: root, cacheRoot: cacheRoot, limits: limits)
        #expect(blocked.coverage == .partial)
        #expect(blocked.report.data.isEmpty)

        let full = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(full.coverage == .complete)
        #expect(full.report.summary?.totalTokens == 35122)
    }

    @Test
    func `a larger line limit can recover a skipped turn`() throws {
        let root = try Self.makeTree([Self.record(id: "e1")])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        var limits = MuseLocalUsageReader.Limits()
        limits.lineBytes = 32
        let skipped = try Self.read(root: root, cacheRoot: cacheRoot, limits: limits)
        #expect(skipped.coverage == .partial)
        #expect(skipped.report.data.isEmpty)

        let recovered = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(recovered.coverage == .complete)
        #expect(recovered.report.summary?.totalTokens == 35122)
    }

    @Test
    func `complete discovery prunes deleted files even when coverage stays partial`() throws {
        let root = try Self.makeTree([
            (day: "2026-08-31", session: "keep", lines: [Self.record(id: "e1"), "unknown"]),
            (day: "2026-08-31", session: "drop", lines: [Self.record(id: "e2")]),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        #expect(try Self.read(root: root, cacheRoot: cacheRoot).report.summary?.totalTokens == 70244)
        try FileManager.default.removeItem(at: root.appendingPathComponent("2026/08/31/drop"))
        let warm = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(warm.coverage == .partial)
        #expect(warm.report.summary?.totalTokens == 35122)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let cache = MuseLocalUsageCacheIO.load(sessionsRoot: root, cacheRoot: cacheRoot, calendar: calendar)
        #expect(cache.files.count == 1)
    }

    @Test
    func `an unchanged tree does not rewrite the cache artifact`() throws {
        let root = try Self.makeTree([
            (day: "2026-08-31", session: "a", lines: [Self.record(id: "e1")]),
            (day: "2026-08-31", session: "b", lines: [Self.record(id: "e2")]),
            (day: "2026-08-31", session: "oversized", lines: [Self.record(id: "e3"), Self.record(id: "e4")]),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = MuseLocalUsageReader.Limits()
        limits.fileBytes = Self.record(id: "e1").utf8.count
        let cacheRoot = root.appendingPathComponent("cache")
        let artifact = MuseLocalUsageCacheIO.cacheFileURL(cacheRoot: cacheRoot)
        // Every save replaces the file atomically, so its stamp counts the writes.
        _ = try Self.read(root: root, cacheRoot: cacheRoot, limits: limits)
        let written = try #require(LocalUsageFileStamp.read(at: artifact))
        for _ in 0..<5 {
            #expect(try Self.read(root: root, cacheRoot: cacheRoot, limits: limits).report.summary?
                .totalTokens == 70244)
        }
        #expect(LocalUsageFileStamp.read(at: artifact) == written)

        try FileManager.default.removeItem(at: root.appendingPathComponent("2026/08/31/b"))
        #expect(try Self.read(root: root, cacheRoot: cacheRoot, limits: limits).report.summary?.totalTokens == 35122)
        #expect(LocalUsageFileStamp.read(at: artifact) != written)
    }

    @Test
    func `a budget interrupted file is not served from cache`() throws {
        let root = try Self.makeTree([Self.record(id: "e1"), Self.record(id: "e2")])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        var limits = MuseLocalUsageReader.Limits()
        limits.retainedEventBytes = 800

        let interrupted = try Self.read(root: root, cacheRoot: cacheRoot, limits: limits)
        #expect(interrupted.coverage == .partial)
        #expect(interrupted.report.summary?.totalTokens == nil)

        let uncached = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(uncached.report.summary?.totalTokens == nil)

        let full = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(full.coverage == .complete)
        #expect(full.report.summary?.totalTokens == 70244)
    }

    @Test
    func `alternating history windows reuse the widest completed scan`() throws {
        let old = Self.record(id: "old", recordedAt: Self.baseMicros - 35 * 86400 * 1_000_000)
        let current = Self.record(id: "current")
        let later = Self.record(id: "later", recordedAt: Self.baseMicros + 86400 * 1_000_000)
        let root = try Self.makeTree([old, current, later], day: "2026-07-27", session: "long-lived")
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")

        let narrow = try Self.read(
            root: root, sinceDayKey: "2026-08-31", cacheRoot: cacheRoot, untilDayKey: "2026-08-31")
        #expect(narrow.coverage == .complete)
        #expect(narrow.report.summary?.totalTokens == 35122)

        // Expanding either boundary needs events that were dropped from the narrow scan.
        let blockedLater = try Self.read(
            root: root, sinceDayKey: "2026-08-31", cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(blockedLater.report.summary?.totalTokens == nil)
        let blockedWide = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(blockedWide.report.summary?.totalTokens == nil)

        let wide = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(wide.coverage == .complete)
        #expect(wide.report.summary?.totalTokens == 105_366)

        // The widened entry now answers both windows, including a rolled-over narrow window,
        // without parsing again.
        let cachedNarrow = try Self.read(
            root: root, sinceDayKey: "2026-08-31", cacheRoot: cacheRoot,
            untilDayKey: "2026-08-31", limits: Self.noParseLimits)
        #expect(cachedNarrow.coverage == .complete)
        #expect(cachedNarrow.report.summary?.totalTokens == 35122)
        let cachedWide = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(cachedWide.coverage == .complete)
        #expect(cachedWide.report.summary?.totalTokens == 105_366)
        let rolled = try Self.read(
            root: root, sinceDayKey: "2026-08-30", cacheRoot: cacheRoot,
            untilDayKey: "2026-09-01", limits: Self.noParseLimits)
        #expect(rolled.coverage == .complete)
        #expect(rolled.report.summary?.totalTokens == 70244)
    }

    @Test
    func `a tampered cached event is not reused`() throws {
        let root = try Self.makeTree([
            Self.record(id: "e1"),
            Self.record(id: "future", kind: "future_inference_kind"),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        #expect(try Self.read(root: root, cacheRoot: cacheRoot).report.summary?.totalTokens == 35122)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        var cache = MuseLocalUsageCacheIO.load(sessionsRoot: root, cacheRoot: cacheRoot, calendar: calendar)
        let path = try #require(cache.files.keys.first)
        cache.files[path]?.events[0].totalTokens += 1
        MuseLocalUsageCacheIO.save(cache: cache, sessionsRoot: root, cacheRoot: cacheRoot, calendar: calendar)

        let rejected = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(rejected.report.summary?.totalTokens == nil)
        let repaired = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(repaired.coverage == .partial)
        #expect(repaired.report.summary?.totalTokens == 35122)
    }

    @Test
    func `a corrupt cache file is ignored and rebuilt`() throws {
        let root = try Self.makeTree([
            Self.record(id: "e1"),
            Self.record(id: "future", kind: "future_inference_kind"),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        let url = MuseLocalUsageCacheIO.cacheFileURL(cacheRoot: cacheRoot)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a cache".utf8).write(to: url)

        let cold = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(cold.coverage == .partial)
        #expect(cold.report.summary?.totalTokens == 35122)
        let warm = try Self.read(root: root, cacheRoot: cacheRoot, limits: Self.noParseLimits)
        #expect(warm.coverage == .partial)
        #expect(warm.report.summary?.totalTokens == 35122)
    }

    @Test
    func `unknown token bearing kinds can be recognized as drift`() {
        #expect(MuseLocalUsageReader.mayContainTokenCounts(Data(#"{"usage":{"input_tokens":1}}"#.utf8)))
        #expect(MuseLocalUsageReader.mayContainTokenCounts(
            Data(#"{"kind":"future_kind","usage":{"input_tokens":1}}"#.utf8)))
        #expect(!MuseLocalUsageReader.mayContainTokenCounts(
            Data(#"{"usage":{"cpu_self_ms":8,"rss_self_bytes":1}}"#.utf8)))
    }

    @Test(arguments: ["text", "null", "string", "array", "missing", "moved", "payload", "event"])
    func `corrupt or changed usage stays unavailable and preserves valid subtotals`(shape: String) async throws {
        let valid = Self.record(
            id: "valid")
        var object = try #require(JSONSerialization.jsonObject(with: Data(valid.utf8)) as? [String: Any])
        var payload = try #require(object["payload"] as? [String: Any])
        var event = try #require(payload["event"] as? [String: Any])
        switch shape {
        case "null": event["usage"] = NSNull()
        case "string": event["usage"] = "changed"
        case "array": event["usage"] = try [#require(event["usage"])]
        case "missing": event.removeValue(forKey: "usage")
        case "moved": event["metrics"] = event.removeValue(forKey: "usage")
        default: break
        }
        payload["event"] = shape == "event" ? [event] : event
        object["payload"] = shape == "payload" ? [payload] : payload
        let malformed = try shape == "text" ? "not JSON" : #require(String(
            bytes: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
        for knownUsage in [false, true] {
            let root = try Self.makeTree((knownUsage ? [valid] : []) + [malformed], session: "fixture")
            defer { try? FileManager.default.removeItem(at: root) }
            let cache = root.appendingPathComponent("cache")
            let report = try Self.read(root: root, cacheRoot: cache)
            #expect(report.coverage == .partial)
            #expect(report.isAvailable == knownUsage)
            #expect(report.report.summary?.totalTokens == (knownUsage ? 35122 : nil))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let snapshot = try await CostUsageFetcher.loadTokenSnapshot(
                provider: .muse,
                environment: ["HOME": root.path, "MUSE_SESSIONS_DIR": root.path],
                now: Date(timeIntervalSince1970: Double(Self.baseMicros) / 1_000_000),
                historyDays: 1,
                scannerOptions: .init(cacheRoot: cache, calendar: calendar),
                modelsDevClient: ModelsDevClient(transport: RejectMusePricingTransport()))
            #expect(snapshot.sessionTokens == (knownUsage ? 35122 : nil))
            #expect(snapshot.sessionCostUSD == nil)
            #expect(snapshot.last30DaysCostUSD == nil)
            #expect(snapshot.meteredCostUSD == nil)
        }
    }

    @Test
    func `completed files do not consume later refresh file budgets`() throws {
        let root = try Self.makeTree(["a", "b", "c"].map { name in
            (day: "2026-08-31", session: name, lines: [Self.record(
                id: name)])
        })
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        var limits = MuseLocalUsageReader.Limits()
        limits.files = 2
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let first = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache, limits: limits)
        let second = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache, limits: limits)
        #expect(first.coverage == .partial)
        #expect(first.report.summary?.totalTokens == 70244)
        #expect(second.coverage == .complete)
        #expect(second.report.summary?.totalTokens == 105_366)
    }

    @Test
    func `timezone changes rebucket cached turns and truncation removes old totals`() throws {
        let timestamp = Self.baseMicros - 9 * 60 * 60 * 1_000_000
        let first = Self.record(
            id: "first",
            recordedAt: timestamp)
        let second = Self.record(
            id: "second",
            recordedAt: timestamp)
        let root = try Self.makeTree([first, second], session: "session")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let utc = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache)
        #expect(utc.report.data.first?.date == "2026-08-31")
        #expect(utc.report.summary?.totalTokens == 70244)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let local = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache)
        #expect(local.report.data.first?.date == "2026-08-30")
        try first.write(
            to: root.appendingPathComponent("2026/08/31/session/session.jsonl"), atomically: false, encoding: .utf8)
        let truncated = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache)
        #expect(truncated.coverage == .complete)
        #expect(truncated.report.summary?.totalTokens == 35122)
        #expect(truncated.report.data.first?.date == "2026-08-30")
    }

    @Test
    func `validated events without token usage establish an empty history`() throws {
        let root = try Self.makeTree([
            Self.record(
                id: "start",
                kind: "session_started",
                usage: "{}"),
            Self.record(
                id: "sample",
                kind: "resource_usage_sampled",
                usage: "{}"),
        ], session: "session")
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try Self.read(root: root)
        #expect(result.coverage == .complete)
        #expect(result.isAvailable)
        #expect(result.report.data.isEmpty)
    }

    @Test
    func `dense event retention stops before allocating an unbounded scan cache`() throws {
        let root = try Self.makeTree(["a", "b"].map { name in
            (day: "2026-08-31", session: name, lines: [Self.record(
                id: name)])
        })
        defer { try? FileManager.default.removeItem(at: root) }
        var limits = MuseLocalUsageReader.Limits()
        limits.retainedEventBytes = 800
        let cacheRoot = root.appendingPathComponent("cache")
        let result = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), cacheRoot: cacheRoot, limits: limits)
        #expect(result.coverage == .partial)
        #expect(result.report.summary?.totalTokens == 35122)
        let resumed = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), cacheRoot: cacheRoot, limits: limits)
        #expect(resumed.coverage == .complete)
        #expect(resumed.report.summary?.totalTokens == 70244)
    }

    @Test
    func `out of range history does not exhaust retention and a wider view rescans`() throws {
        let old = (0..<25).map { index in
            Self.record(
                id: "old-\(index)",
                recordedAt: Self.baseMicros - 35 * 86400 * 1_000_000)
        }
        let current = Self.record(
            id: "current")
        let root = try Self.makeTree(old + [current], day: "2026-07-27", session: "long-lived")
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var limits = MuseLocalUsageReader.Limits()
        limits.retainedEventBytes = 800
        let scoped = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root),
            calendar: calendar,
            sinceDayKey: "2026-08-31",
            untilDayKey: "2026-08-31",
            cacheRoot: cacheRoot,
            limits: limits)
        #expect(scoped.coverage == .complete)
        #expect(scoped.report.summary?.totalTokens == 35122)
        let expanded = try Self.read(root: root, cacheRoot: cacheRoot)
        #expect(expanded.coverage == .complete)
        #expect(expanded.report.summary?.totalTokens == 26 * 35122)
    }

    @Test
    func `oversized cache preflight preserves the previous atomic cache file`() throws {
        let root = try Self.makeTree([Self.record(
            id: "first")], session: "session")
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        _ = try Self.read(root: root, cacheRoot: cacheRoot)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let cache = MuseLocalUsageCacheIO.load(sessionsRoot: root, cacheRoot: cacheRoot, calendar: calendar)
        let url = MuseLocalUsageCacheIO.cacheFileURL(cacheRoot: cacheRoot)
        let original = try Data(contentsOf: url)
        #expect(MuseLocalUsageCacheIO.fitsEncodingBudget(cache))
        #expect(!MuseLocalUsageCacheIO.fitsEncodingBudget(cache, maximumBytes: 1024))
        MuseLocalUsageCacheIO.save(
            cache: cache, sessionsRoot: root, cacheRoot: cacheRoot, calendar: calendar, maximumBytes: 1024)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test(arguments: ["priced", "unpriced", "empty", "missing"])
    func `local fetch and CLI render estimates only when rates are available`(
        source: String) async throws
    {
        let priced = source == "priced"
        let hasUsage = priced || source == "unpriced"
        let root = try Self.makeTree(hasUsage ? [Self.record(
            id: "usage", model: priced ? #""muse-wonder-1.0""# : #""muse-example-model""#)] : [], session: "fixture")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = source == "missing" ? root.appendingPathComponent("absent") : root
        let cache = root.appendingPathComponent("cache")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let snapshot = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .muse,
            environment: ["HOME": root.path, "MUSE_SESSIONS_DIR": sessions.path],
            now: Date(timeIntervalSince1970: Double(Self.baseMicros) / 1_000_000),
            historyDays: 1,
            scannerOptions: .init(cacheRoot: cache, calendar: calendar),
            modelsDevClient: ModelsDevClient(transport: RejectMusePricingTransport()))
        let expected: Int? = hasUsage ? 35122 : source == "empty" ? 0 : nil
        #expect(snapshot.sessionTokens == expected)
        #expect(snapshot.last30DaysTokens == expected)
        if priced {
            #expect(abs((snapshot.sessionCostUSD ?? -1) - 0.144152) < 0.0000001)
            #expect(snapshot.costProvenance == .listPriceEstimate)
        } else {
            #expect(snapshot.sessionCostUSD == nil)
        }
        #expect(snapshot.last30DaysCostUSD == snapshot.sessionCostUSD)
        #expect(snapshot.meteredCostUSD == nil)
        #expect(snapshot.historyCoverageIsEstablished == (source != "missing"))
        let payload = CodexBarCLI.makeCostPayload(provider: .muse, snapshot: snapshot, error: nil, calendar: calendar)
        #expect(payload.provider == "muse")
        #expect(payload.source == "local")
        #expect(payload.last30DaysTokens == expected)
        #expect(payload.last30DaysCostUSD == snapshot.last30DaysCostUSD)
        let text = CodexBarCLI.renderCostText(provider: .muse, snapshot: snapshot, useColor: false)
        #expect(text.contains("Muse Code Token History") == !priced)
        #expect(text.contains("$") == priced)
        #expect(text.contains("API-rate estimate") == priced)
        #expect(CodexBarCLI.costProviders(from: .single(.muse)) == [.muse])
    }

    @Test
    func `completed file caching advances a byte limited scan`() throws {
        let line = Self.record(
            id: "first")
        let root = try Self.makeTree([
            (day: "2026-08-31", session: "a", lines: [line]),
            (day: "2026-08-31", session: "b", lines: [line.replacingOccurrences(of: "first", with: "other")]),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        var limits = MuseLocalUsageReader.Limits()
        limits.totalBytes = line.utf8.count + 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let first = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache, limits: limits)
        let second = try MuseLocalUsageReader.makeDailyReportWithStatus(
            context: .init(sessionsRoot: root), calendar: calendar, cacheRoot: cache, limits: limits)
        #expect(first.coverage == .partial)
        #expect(first.report.summary?.totalTokens == 35122)
        #expect(second.coverage == .complete)
        #expect(second.report.summary?.totalTokens == 70244)
    }
}

private struct RejectMusePricingTransport: ModelsDevHTTPTransport {
    func data(for _: URLRequest) async throws -> (Data, URLResponse) {
        Issue.record("Muse history must not fetch pricing or call a provider service")
        throw URLError(.unsupportedURL)
    }
}
