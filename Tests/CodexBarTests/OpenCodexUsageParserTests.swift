#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import Testing
@testable import CodexBarCore

struct OpenCodexUsageParserTests {
    private static func parse(_ text: String) throws -> [OpenCodexUsageEntry] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexUsageParserTests-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(text.utf8).write(to: url)
        return try OpenCodexUsageParser.parse(fileURL: url)
    }

    @Test
    func `large logs use bounded reads and preserve records across chunk boundaries`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexBoundedReads-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("usage.jsonl")
        let record = """
        {"requestId":"bounded","timestamp":1784179200,"provider":"openai","model":"gpt-5.4",\
        "note":"\(String(repeating: "x", count: 96 * 1024))"}
        """
        let contents = record + "\n" + record
        try contents.write(to: url, atomically: true, encoding: .utf8)
        let largestRead = LockIsolated(0)
        let observer: @Sendable (Int) -> Void = { count in
            largestRead.setValue(max(largestRead.value, count))
        }
        let parsed = try OpenCodexUsageParser.$readSizeObserverForTesting.withValue(observer) {
            try OpenCodexUsageParser.parseLog(fileURL: url, from: 0, fileManager: .default)
        }
        #expect(largestRead.value <= 64 * 1024)
        #expect(parsed.entries.count == 2)
        #expect(parsed.bytesRead == contents.utf8.count)
        #expect(parsed.nextOffset == record.utf8.count + 1)
        #expect(parsed.newlineTerminatedEntryCount == 1)
        #expect(parsed.completeLineCount == 2)
    }

    @Test(arguments: ["9.223372036854776e18", "1e40", "-1"])
    func `out of range token counts retain valid usage fields`(literal: String) throws {
        let line = """
        {"requestId":"bounds","timestamp":1784179200,"provider":"openai","model":"gpt-5.4",\
        "usageStatus":"reported","usage":{"inputTokens":\(literal),"outputTokens":7},"totalTokens":\(literal)}
        """
        let entry = try #require(OpenCodexUsageParser.parseLine(line))
        #expect(entry.usage?.inputTokens == nil)
        #expect(entry.usage?.outputTokens == 7)
        #expect(entry.totalTokens == nil)
    }

    @Test(arguments: [("12.9", 12), ("-0.5", 0), (String(Int.max), Int.max)])
    func `token counts retain truncation and exact integer values`(literal: String, expected: Int) throws {
        let line = """
        {"requestId":"valid","timestamp":1784179200,"provider":"openai","model":"gpt-5.4",\
        "usageStatus":"reported","usage":{"inputTokens":\(literal)}}
        """
        let entry = try #require(OpenCodexUsageParser.parseLine(line))
        #expect(entry.usage?.inputTokens == expected)
    }

    @Test
    func `parses persisted usage rows without reading the developer home`() throws {
        let line = """
        {"requestId":"req-1","timestamp":1784179200000,"provider":"openai","model":"gpt-5.4",\
        "usageStatus":"reported","accountLogLabel":"p2","surface":"claude",\
        "usage":{"inputTokens":100,"outputTokens":20,"cacheReadInputTokens":10,\
        "reasoningOutputTokens":5,"totalTokens":135},"totalTokens":135}
        """
        let entry = try #require(OpenCodexUsageParser.parseLine(line))
        #expect(entry.requestID == "req-1")
        #expect(entry.provider == "openai")
        #expect(entry.model == "gpt-5.4")
        #expect(entry.usageStatus == .reported)
        #expect(entry.accountLogLabel == "p2")
        #expect(entry.surface == "claude")
        #expect(entry.usage?.inputTokens == 100)
        #expect(entry.usage?.reasoningOutputTokens == 5)
        #expect(entry.resolvedTotalTokens == 135)
        #expect(entry.timestamp == Date(timeIntervalSince1970: 1_784_179_200))
    }

    @Test
    func `skips malformed lines and keeps nil usage classes unset`() throws {
        let text = """
        not-json
        {"requestId":"req-2","timestamp":1784179200,"provider":"anthropic",\
        "model":"claude-sonnet-4","usageStatus":"unreported"}
        """
        let entries = try Self.parse(text)
        #expect(entries.count == 1)
        #expect(entries[0].usage == nil)
        #expect(entries[0].usageStatus == .unreported)
        #expect(entries[0].accountLogLabel == nil)
    }

    @Test
    func `only LF separates records so CR and form feed do not`() throws {
        func record(_ id: String) -> String {
            """
            {"requestId":"\(id)","timestamp":1784179200000,"provider":"openai","model":"gpt-5.4",\
            "usageStatus":"unreported"}
            """
        }

        let crOnly = [record("a"), record("b"), record("c")].joined(separator: "\r")
        #expect(try Self.parse(crOnly).isEmpty)

        let formFeed = [record("f"), record("g")].joined(separator: "\u{000C}")
        #expect(try Self.parse(formFeed).isEmpty)

        let withLineSeparator = record("x") + "\n" + """
        {"requestId":"y","timestamp":1784179200000,"provider":"openai","model":"gpt-5.4",\
        "usageStatus":"unreported","note":"keep\u{2028}together"}
        """
        #expect(try Self.parse(withLineSeparator).map(\.requestID) == ["x", "y"])

        let withNextLine = record("x") + "\n" + """
        {"requestId":"y","timestamp":1784179200000,"provider":"openai","model":"gpt-5.4",\
        "usageStatus":"unreported","note":"keep\u{0085}together"}
        """
        #expect(try Self.parse(withNextLine).map(\.requestID) == ["x", "y"])
    }

    @Test
    func `does not resolve a default home while tests are running`() {
        #expect(OpenCodexUsageLog.usageLogURL(environment: ["TESTING_LIBRARY_VERSION": "1"]) == nil)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexUsageParserTests-\(UUID().uuidString)", isDirectory: true)
        let url = OpenCodexUsageLog.usageLogURL(environment: ["OPENCODEX_HOME": home.path])
        #expect(url == home.appendingPathComponent("usage.jsonl"))
    }

    @Test
    func `cache path stays outside the OpenCodex usage root`() throws {
        let openCodexRoot = URL(fileURLWithPath: "/tmp/test-home/.opencodex", isDirectory: true)
        let codexBarRoot = URL(
            fileURLWithPath: "/tmp/test-home/Library/Caches/CodexBar",
            isDirectory: true)
        let logURL = try #require(OpenCodexUsageLog.usageLogURL(
            environment: ["OPENCODEX_HOME": openCodexRoot.path]))
        let cacheRoot = OpenCodexUsageLog.cacheRoot(codexBarCachesDirectory: codexBarRoot)
        let databaseURL = cacheRoot.appendingPathComponent(OpenCodexUsageStore.databaseFilename)

        #expect(logURL.deletingLastPathComponent() == openCodexRoot)
        #expect(cacheRoot.path == codexBarRoot.appendingPathComponent("opencodex-usage").path)
        #expect(!databaseURL.path.hasPrefix(openCodexRoot.path + "/"))
    }

    @Test
    func `aggregates a fixture log into an independent snapshot`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexUsageAggregatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("usage.jsonl")
        let now = Date(timeIntervalSince1970: 1_784_179_200)
        let millis = Int(now.timeIntervalSince1970 * 1000)
        try """
        {"requestId":"a","timestamp":\(millis),"provider":"openai","model":"gpt-5.4","usageStatus":"reported",\
        "accountLogLabel":"main","conversationId":"chat-1",\
        "usage":{"inputTokens":10,"outputTokens":2,"totalTokens":12},"totalTokens":12}
        {"requestId":"b","timestamp":\(millis),"provider":"openai","model":"gpt-5.4","usageStatus":"estimated",\
        "accountLogLabel":"p1","conversationId":"chat-1",\
        "usage":{"inputTokens":5,"outputTokens":1,"reasoningOutputTokens":3,"totalTokens":9},"totalTokens":9}
        """.write(to: log, atomically: true, encoding: .utf8)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let snapshot = try OpenCodexUsageStore(cacheRoot: root).loadSnapshot(
            logURL: log,
            now: now,
            historyDays: 7,
            calendar: calendar)
        #expect(snapshot.historyLabel == "OpenCodex usage.jsonl")
        #expect(snapshot.daily.count == 1)
        #expect(snapshot.daily[0].inputTokens == 15)
        #expect(snapshot.daily[0].reasoningTokens == 3)
        #expect(snapshot.daily[0].estimatedRequestCount == 1)
        #expect(snapshot.sessions.count == 1)
        #expect(snapshot.sessions[0].sessionID == "chat-1")
        #expect(snapshot.sessions[0].reasoningTokens == 3)
        #expect(snapshot.costProvenance == .listPriceEstimate)
        #expect(OpenCodexUsageStore.databaseFilename == "opencodex-usage-v2.sqlite")
        #expect(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("opencodex-usage-v2.sqlite").path))
    }

    @Test
    func `missing usage log parses as empty`() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexUsageParserMissing-\(UUID().uuidString).jsonl")
        #expect(try OpenCodexUsageParser.parse(fileURL: url).isEmpty)
    }

    @Test(.enabled(if: geteuid() != 0))
    func `unreadable usage log throws instead of returning empty`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexUsageParserUnreadable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("usage.jsonl")
        try Data("{\"requestId\":\"x\"}\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(throws: (any Error).self) {
            _ = try OpenCodexUsageParser.parse(fileURL: url)
        }
    }

    @Test
    func `unreported rows without usage stay unpriced instead of zero spend`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 1_784_179_200)
        let snapshot = OpenCodexUsageAggregator.snapshot(
            entries: [
                OpenCodexUsageEntry(
                    requestID: "empty",
                    timestamp: now,
                    provider: "openai",
                    model: "gpt-5.4",
                    usageStatus: .unreported),
            ],
            now: now,
            historyDays: 7,
            calendar: calendar)
        #expect(snapshot.daily.count == 1)
        #expect(snapshot.daily[0].costUSD == nil)
        #expect(snapshot.daily[0].unpricedRequestCount == 1)
        #expect(snapshot.daily[0].requestCount == 1)
        #expect(snapshot.costProvenance == .listPriceEstimate)
    }

    @Test
    func `session totals use the current day instead of the latest historical day`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 1_784_179_200)
        let yesterday = now.addingTimeInterval(-86400)
        let snapshot = OpenCodexUsageAggregator.snapshot(
            entries: [
                OpenCodexUsageEntry(
                    requestID: "old",
                    timestamp: yesterday,
                    provider: "openai",
                    model: "gpt-5.4",
                    usageStatus: .reported,
                    usage: OpenCodexTokenUsage(inputTokens: 10, outputTokens: 2, totalTokens: 12),
                    totalTokens: 12),
            ],
            now: now,
            historyDays: 7,
            calendar: calendar)
        #expect(snapshot.daily.count == 1)
        #expect(snapshot.sessionTokens == 0)
        #expect(snapshot.sessionCostUSD == 0)
        #expect(snapshot.last30DaysTokens == 12)
    }

    @Test
    func `unpriced estimated requests count once`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 1_784_179_200)
        let snapshot = OpenCodexUsageAggregator.snapshot(
            entries: [
                OpenCodexUsageEntry(
                    requestID: "est",
                    timestamp: now,
                    provider: "openai",
                    model: "not-a-priced-model-xyz",
                    usageStatus: .estimated,
                    usage: OpenCodexTokenUsage(inputTokens: 10, outputTokens: 2, totalTokens: 12),
                    totalTokens: 12),
            ],
            now: now,
            historyDays: 7,
            calendar: calendar)
        #expect(snapshot.daily[0].requestCount == 1)
        #expect(snapshot.daily[0].estimatedRequestCount == 0)
        #expect(snapshot.daily[0].unpricedRequestCount == 1)
        #expect(snapshot.daily[0].costUSD == nil)
    }

    @Test
    func `duplicate request ids replace instead of aborting the cache write`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodexUsageStoreDedupe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("usage.jsonl")
        let now = Date(timeIntervalSince1970: 1_784_179_200)
        let millis = Int(now.timeIntervalSince1970 * 1000)
        try """
        {"requestId":"dup","timestamp":\(millis),"provider":"openai","model":"gpt-5.4","usageStatus":"reported",\
        "usage":{"inputTokens":1,"outputTokens":1,"totalTokens":2},"totalTokens":2}
        {"requestId":"dup","timestamp":\(millis),"provider":"openai","model":"gpt-5.4","usageStatus":"reported",\
        "usage":{"inputTokens":9,"outputTokens":1,"totalTokens":10},"totalTokens":10}
        """.write(to: log, atomically: true, encoding: .utf8)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let snapshot = try OpenCodexUsageStore(cacheRoot: root).loadSnapshot(
            logURL: log,
            now: now,
            historyDays: 7,
            calendar: calendar)
        #expect(snapshot.daily[0].inputTokens == 9)
        #expect(snapshot.daily[0].requestCount == 1)
    }

    @Test
    func `OpenCodex aggregator uses historical GPT-5_6 rates before July 2026 cutoff`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let beforeCutoff = Date(timeIntervalSince1970: 1_785_369_599)
        let afterCutoff = Date(timeIntervalSince1970: 1_785_369_601)
        let usage = OpenCodexTokenUsage(
            inputTokens: 100,
            outputTokens: 5,
            cacheReadInputTokens: 10,
            totalTokens: 105)
        let snapshot = OpenCodexUsageAggregator.snapshot(
            entries: [
                OpenCodexUsageEntry(
                    requestID: "before",
                    timestamp: beforeCutoff,
                    provider: "openai",
                    model: "gpt-5.6-terra",
                    usageStatus: .reported,
                    usage: usage,
                    totalTokens: 105),
                OpenCodexUsageEntry(
                    requestID: "after",
                    timestamp: afterCutoff,
                    provider: "openai",
                    model: "gpt-5.6-terra",
                    usageStatus: .reported,
                    usage: usage,
                    totalTokens: 105),
            ],
            now: afterCutoff,
            historyDays: 7,
            calendar: calendar)

        let beforeDay = try #require(snapshot.daily.first(where: { $0.date == "2026-07-29" }))
        let afterDay = try #require(snapshot.daily.first(where: { $0.date == "2026-07-30" }))
        let beforeExpected = try #require(CostUsagePricing.codexCostUSD(
            model: "gpt-5.6-terra",
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 5,
            pricingDate: beforeCutoff))
        let afterExpected = try #require(CostUsagePricing.codexCostUSD(
            model: "gpt-5.6-terra",
            inputTokens: 100,
            cachedInputTokens: 10,
            outputTokens: 5,
            pricingDate: afterCutoff))
        let beforeCost = try #require(beforeDay.costUSD)
        let afterCost = try #require(afterDay.costUSD)
        #expect(abs(beforeCost - beforeExpected) < 1e-7)
        #expect(abs(afterCost - afterExpected) < 1e-7)
        #expect(beforeCost > afterCost)
    }

    @Test
    func `buckets per-request timestamps into hour entries`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let first = Date(timeIntervalSince1970: 1_784_179_200)
        let second = first.addingTimeInterval(3600)
        let snapshot = OpenCodexUsageAggregator.snapshot(
            entries: [
                OpenCodexUsageEntry(
                    requestID: "h1",
                    timestamp: first,
                    provider: "openai",
                    model: "gpt-5.4",
                    usageStatus: .reported,
                    conversationID: "chat-1",
                    usage: OpenCodexTokenUsage(inputTokens: 10, outputTokens: 2, totalTokens: 12),
                    totalTokens: 12),
                OpenCodexUsageEntry(
                    requestID: "h2",
                    timestamp: second,
                    provider: "openai",
                    model: "gpt-5.4",
                    usageStatus: .reported,
                    conversationID: "chat-1",
                    usage: OpenCodexTokenUsage(inputTokens: 4, outputTokens: 1, totalTokens: 5),
                    totalTokens: 5),
            ],
            now: second,
            historyDays: 7,
            calendar: calendar)
        #expect(snapshot.hourly.count == 2)
        #expect(snapshot.hourly[0].hour == calendar.dateInterval(of: .hour, for: first)?.start)
        #expect(snapshot.hourly[0].totalTokens == 12)
        #expect(snapshot.hourly[1].hour == calendar.dateInterval(of: .hour, for: second)?.start)
        #expect(snapshot.hourly[1].totalTokens == 5)
        #expect(snapshot.sessions.count == 1)
    }

    @Test
    func `hour buckets follow the pinned timezone instead of the current zone`() throws {
        let timestamp = Date(timeIntervalSince1970: 1_784_179_200)
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var shanghai = Calendar(identifier: .gregorian)
        shanghai.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let entry = OpenCodexUsageEntry(
            requestID: "tz",
            timestamp: timestamp,
            provider: "openai",
            model: "gpt-5.4",
            usageStatus: .reported,
            usage: OpenCodexTokenUsage(inputTokens: 10, outputTokens: 2, totalTokens: 12),
            totalTokens: 12)
        let west = OpenCodexUsageAggregator.snapshot(
            entries: [entry],
            now: timestamp,
            historyDays: 7,
            calendar: losAngeles)
        let east = OpenCodexUsageAggregator.snapshot(
            entries: [entry],
            now: timestamp,
            historyDays: 7,
            calendar: shanghai)
        #expect(west.hourly.count == 1)
        #expect(east.hourly.count == 1)
        #expect(losAngeles.startOfDay(for: west.hourly[0].hour)
            != shanghai.startOfDay(for: east.hourly[0].hour))
        #expect(losAngeles.component(.hour, from: west.hourly[0].hour) == 22)
        #expect(shanghai.component(.hour, from: east.hourly[0].hour) == 13)
        #expect(losAngeles.component(.hour, from: west.hourly[0].hour)
            == losAngeles.component(.hour, from: timestamp))
        #expect(shanghai.component(.hour, from: east.hourly[0].hour)
            == shanghai.component(.hour, from: timestamp))
    }
}
