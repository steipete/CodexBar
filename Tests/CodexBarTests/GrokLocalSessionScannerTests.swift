import Foundation
import Testing
@testable import CodexBarCore

struct GrokLocalSessionScannerTests {
    @Test
    func `agent host model rows include distinct legacy history and ignore migrated copies`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-host-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let modern = home.appendingPathComponent("agent-host/sessions/example")
        let old = home.appendingPathComponent("sessions/project/example")
        try FileManager.default.createDirectory(at: modern, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let now = Date()
        let timestamp = ISO8601DateFormatter().string(from: now)
        let usage = """
        {"turns":[{"endedAt":"\(timestamp)","totalTokens":5,"primaryModelId":"grok-4.7"},
          {"endedAt":"\(timestamp)","modelUsage":{
            "grok-4.7":{"inputTokens":125000,"cachedReadTokens":0,"outputTokens":0}}}]}
        """
        try Data(usage.utf8).write(to: modern.appendingPathComponent("usage.json"))
        let legacy = """
        {"turns":[{"endedAt":"\(timestamp)","totalTokens":5,"primaryModelId":"grok-4.7",
          "inputTokens":5,"outputTokens":0,"cachedReadTokens":0},{"endedAt":"\(timestamp)","totalTokens":10}]}
        """
        try Data(legacy.utf8).write(to: old.appendingPathComponent("usage.json"))
        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], now: now)
        #expect(summary.totalTokens == 125_015)
        let cost = try #require(summary.daily.first?.costUSD)
        #expect(abs(cost - 0.25001) < 1e-9)
        #expect(!summary.isPartial)
    }

    @Test
    func `linked subagent work already folded into a parent is counted once`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-child-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let parent = home.appendingPathComponent("sessions/project/parent")
        let child = home.appendingPathComponent("sessions/project/child")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = Date(timeIntervalSince1970: 1_787_097_600) // Midnight UTC.
        let link = #"{"session_kind":"subagent_fork","parent_session_id":"parent"}"#
        try Data(link.utf8).write(to: child.appendingPathComponent("summary.json"))
        try self.writeUsage(in: parent, turns: [(now, 400, "grok-4.7")], modified: now)
        let usage = """
        {"turns":[
          {"endedAt":"2026-08-18T23:59:50Z","totalTokens":100,"primaryModelId":"grok-4.7",
           "inputTokens":100,"cachedReadTokens":0,"outputTokens":0},
          {"endedAt":"2026-08-19T00:00:10Z","totalTokens":20,"primaryModelId":"grok-4.7"}
        ]}
        """
        try Data(usage.utf8).write(to: child.appendingPathComponent("usage.json"))
        let env = ["GROK_HOME": home.path]
        let summary = GrokLocalSessionScanner.summarize(env: env, now: now, calendar: calendar)
        #expect(summary.totalTokens == 420)
        #expect(summary.isPartial)
        let childCost = try #require(summary.daily.first?.costUSD)
        #expect(abs(childCost - 0.0002) < 1e-9)
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 30))
        let day = try #require(snapshot.daily.first)
        #expect(day.pricedTokens == nil)
        let today = GrokLocalSessionScanner.summarize(env: env, lookbackDays: 1, now: now, calendar: calendar)
        #expect(today.daily == summary.daily)
        let tomorrow = now.addingTimeInterval(86400)
        try self.writeUsage(in: parent, turns: [(tomorrow, 400, "grok-4.7")], modified: tomorrow)
        let resumed = GrokLocalSessionScanner.summarize(env: env, now: tomorrow, calendar: calendar)
        #expect(resumed.daily.map(\.totalTokens) == [100, 20, 400])
        try self.writeUsage(in: parent, turns: [(now, 20, "grok-4.7")], modified: now)
        let separate = GrokLocalSessionScanner.summarize(env: env, now: now)
        #expect(separate.totalTokens == 140)
        #expect(!separate.isPartial)
        try self.writeUsage(
            in: parent,
            turns: [(now, 20, "grok-4.7"), (now.addingTimeInterval(2), 400, "grok-4.7")],
            modified: now)
        #expect(GrokLocalSessionScanner.summarize(env: env, now: now).isPartial)
        let later = now.addingTimeInterval(30)
        try self.writeUsage(in: parent, turns: [(later, 100, "grok-4.5")], modified: later)
        #expect(!GrokLocalSessionScanner.summarize(env: env, now: now).isPartial)
        try self.writeUsage(in: parent, turns: [(later, 100, "grok-4.7")], modified: later)
        #expect(GrokLocalSessionScanner.summarize(env: env, now: now).totalTokens == 120)
        try FileManager.default.removeItem(at: parent.appendingPathComponent("usage.json"))
        try self.writeSignals(
            at: parent.appendingPathComponent("signals.json"),
            tokens: 50,
            model: "grok-4.7",
            date: now.addingTimeInterval(30))
        #expect(GrokLocalSessionScanner.summarize(env: env, now: now).totalTokens == 170)
        try FileManager.default.removeItem(at: parent)
        #expect(GrokLocalSessionScanner.summarize(env: env, now: now).totalTokens == 120)
    }

    @Test
    func `a priced ancestor already covers the cost of a nested subagent`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-nested-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        for (id, parent, tokens) in [("root", "", 100_000), ("middle", "root", 50000), ("leaf", "middle", 10000)] {
            let directory = home.appendingPathComponent("sessions/project/\(id)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !parent.isEmpty {
                let link = #"{"session_kind":"subagent_fork","parent_session_id":"\#(parent)"}"#
                try Data(link.utf8).write(to: directory.appendingPathComponent("summary.json"))
            }
            if id == "middle" {
                try self.writeUsage(in: directory, turns: [(now, tokens, "grok-4.7")], modified: now)
                continue
            }
            let end = ISO8601DateFormatter().string(from: now.addingTimeInterval(id == "root" ? 10 : -10))
            let usage = """
            {"turns":[{"endedAt":"\(end)","primaryModelId":"grok-4.7","totalTokens":\(tokens),
              "inputTokens":\(tokens),"cachedReadTokens":0,"outputTokens":0}]}
            """
            try Data(usage.utf8).write(to: directory.appendingPathComponent("usage.json"))
        }
        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], now: now)
        #expect(summary.totalTokens == 100_000)
        #expect(summary.daily.first?.estimatedCount == 1)
        let cost = try #require(summary.daily.first?.costUSD)
        #expect(abs(cost - 0.20) < 1e-9)

        // With no priced ancestor, the leaf still contributes its known cost.
        let root = home.appendingPathComponent("sessions/project/root")
        try self.writeUsage(in: root, turns: [(now.addingTimeInterval(10), 100_000, "grok-4.7")], modified: now)
        let fallback = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], now: now)
        #expect(fallback.totalTokens == 100_000)
        let partialCost = try #require(fallback.daily.first?.costUSD)
        #expect(abs(partialCost - 0.02) < 1e-9)
    }

    @Test
    func `unchanged turns reuse the scan budget and pricing changes invalidate cached costs`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-cache-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let env = ["GROK_HOME": home.path]
        let url = session.appendingPathComponent("usage.json")
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let turn = """
        {"endedAt":"\(timestamp)","primaryModelId":"grok-4.7-build","totalTokens":1000000,
         "inputTokens":1000000,"cachedReadTokens":400000,"outputTokens":0,"modelCalls":1}
        """
        try Data("{\"turns\":[\(turn)]}".utf8).write(to: url)
        let standard = GrokLocalSessionScanner.summarize(env: env)
        #expect(standard.daily.first?.costUSD == 2.8)
        let cached = GrokLocalSessionScanner.scan(env: env, budget: .init(pricing: .empty, remainingBytes: 0))
        #expect(cached.daily == standard.daily)
        let prices = CostUsageCustomPricing.parse(Data(#"{"xai/grok-4.7":{"input":2,"cacheRead":0.5}}"#.utf8))
        let repriced = GrokLocalSessionScanner.scan(env: env, budget: .init(pricing: prices))
        #expect(repriced.daily.first?.costUSD == 1.4)
        try Data("{\"turns\":[\(turn),\(turn)]}".utf8).write(to: url, options: .atomic)
        try self.writeSignals(
            at: session.appendingPathComponent("signals.json"), tokens: 800, model: "grok-4.7", date: Date())
        let changed = GrokLocalSessionScanner.scan(env: env, budget: .init(pricing: prices, remainingBytes: 150))
        #expect(changed.isPartial)
        #expect(changed.daily.isEmpty)
        let skipped = try #require(changed.toCostUsageTokenSnapshot(historyDays: 30))
        #expect(skipped.historyScanIsPartial)
        #expect(skipped.last30DaysTokens == nil)
        #expect(skipped.last30DaysCostUSD == nil)
        #expect(GrokLocalSessionScanner.summarize(env: env).totalTokens == 2_000_000)
    }

    @Test
    func `incomplete CLI usage marks priced totals as a lower bound`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-partial-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let usage = """
        {"turns":[{"endedAt":"\(timestamp)","usageIsIncomplete":true,"primaryModelId":"grok-4.7",
          "totalTokens":125000,"inputTokens":125000,"cachedReadTokens":0,"outputTokens":0}]}
        """
        try Data(usage.utf8).write(to: session.appendingPathComponent("usage.json"))
        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path])
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 30))
        #expect(snapshot.historyScanIsPartial)
        #expect(!snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysCostUSD == 0.25)
    }

    @Test(arguments: [1, 7, 30])
    func `scan totals cover only the advertised local calendar days`(days: Int) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-window-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_787_079_600))
        let now = today.addingTimeInterval(12 * 3600)
        let outside = try #require(calendar.date(byAdding: .day, value: -days, to: today))
        let first = try #require(calendar.date(byAdding: .day, value: -(days - 1), to: today))
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let dates = [
            outside.addingTimeInterval(18 * 3600),
            first.addingTimeInterval(3600),
            today.addingTimeInterval(2 * 3600),
            tomorrow.addingTimeInterval(3600),
        ]
        for (index, date) in dates.enumerated() {
            let session = home.appendingPathComponent("sessions/project/session-\(index)")
            try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
            try self.writeSignals(
                at: session.appendingPathComponent("signals.json"), tokens: 100, model: "example-model", date: date)
        }

        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], lookbackDays: days, now: now)
        #expect(summary.totalTokens == 200)
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: days))
        #expect(snapshot.summary(forLastDays: days, calendar: calendar).totalTokens == snapshot.last30DaysTokens)
    }

    @Test
    func `daily buckets stay local and never invent dollars`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-session-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cwd = root.appendingPathComponent("sessions/%2Ftmp%2Fdemo", isDirectory: true)
        let first = cwd.appendingPathComponent("session-a", isDirectory: true)
        let second = cwd.appendingPathComponent("session-b", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        let calendar = Calendar.current
        let newer = Date(timeIntervalSince1970: 1_787_079_600)
        let older = try #require(calendar.date(byAdding: .day, value: -1, to: newer))
        try self.writeSignals(
            at: first.appendingPathComponent("signals.json"),
            tokens: 100,
            model: "grok-4.6",
            date: older)
        try self.writeSignals(
            at: second.appendingPathComponent("signals.json"),
            tokens: 250,
            model: "grok-4.6",
            date: newer)

        let summary = GrokLocalSessionScanner.summarize(
            env: ["GROK_HOME": root.path],
            lookbackDays: 7,
            now: newer)
        #expect(summary.totalTokens == 350)
        #expect(summary.daily.map(\.totalTokens) == [100, 250])
        #expect(summary.daily.map(\.sessionCount) == [1, 1])
        #expect(Set(summary.daily.map(\.date)).count == 2)

        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 7))
        #expect(snapshot.last30DaysTokens == 350)
        #expect(snapshot.last30DaysCostUSD == nil)
        #expect(snapshot.daily.allSatisfy { $0.costUSD == nil })
        #expect(snapshot.costProvenance == .unknown)
        #expect(snapshot.sessionTokens == 250)
    }

    @Test
    func `usage file turns count tokens the signals file has compacted away`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-usage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session-a")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        try self.writeSignals(
            at: session.appendingPathComponent("signals.json"),
            tokens: 100,
            model: "grok-fixture-primary",
            date: now)
        try self.writeUsage(
            in: session,
            turns: [(now, 4000, "grok-fixture-primary"), (now, 1000, "grok-fixture-secondary")],
            modified: now)

        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], lookbackDays: 7, now: now)

        #expect(summary.totalTokens == 5000)
        #expect(summary.daily.map(\.sessionCount) == [1])
        #expect(summary.daily.first?.costUSD == nil)
        #expect(Set(summary.daily.flatMap(\.models)) == ["grok-fixture-primary", "grok-fixture-secondary"])
    }

    @Test
    func `usage file turns land on the day they ended and respect the window`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-days-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session-a")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let calendar = Calendar.current
        let now = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_787_079_600)).addingTimeInterval(12 * 3600)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        let outside = try #require(calendar.date(byAdding: .day, value: -7, to: now))
        try self.writeUsage(
            in: session,
            turns: [
                (outside, 9000, "grok-fixture-secondary"),
                (yesterday, 300, "grok-fixture-primary"),
                (now, 200, "grok-fixture-primary"),
            ],
            modified: now)

        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], lookbackDays: 7, now: now)

        #expect(summary.totalTokens == 500)
        #expect(summary.daily.map(\.totalTokens) == [300, 200])
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 7))
        #expect(snapshot.last30DaysCostUSD == nil)
        #expect(snapshot.sessionCostUSD == nil)
        #expect(summary.daily.map(\.sessionCount) == [1, 1])
        #expect(!summary.daily.flatMap(\.models).contains("grok-fixture-secondary"))
    }

    @Test
    func `completed turns outside the window do not count a fresh signals snapshot again`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-window-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session-a")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        let outside = try #require(Calendar.current.date(byAdding: .day, value: -7, to: now))
        try self.writeSignals(
            at: session.appendingPathComponent("signals.json"), tokens: 100, model: "grok-test", date: now)
        try self.writeUsage(in: session, turns: [(outside, 5000, "grok-test")], modified: now)

        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], lookbackDays: 7, now: now)

        #expect(summary.totalTokens == 0)
        #expect(summary.daily.isEmpty)
    }

    @Test
    func `public prices account for cache and reasoning without reusing discounted ticks`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-cost-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session-a")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let timestamp = ISO8601DateFormatter().string(from: now)
        let prior = ISO8601DateFormatter().string(from: yesterday)
        let usage = """
        {"session":{"costUsdTicks":1250000000},"turns":[
          {"endedAt":"\(prior)","primaryModelId":"grok-4.7","totalTokens":0,
           "inputTokens":0,"cachedReadTokens":0,"outputTokens":0},
          {"endedAt":"\(timestamp)","totalTokens":1050000,"costUsdTicks":3400000000,
           "inputTokens":1000000,"cachedReadTokens":900000,"outputTokens":50000,
           "reasoningTokens":40000,"modelCalls":1,"modelUsage":{"grok-4.7-build":{"costUsdTicks":3400000000}}},
          {"endedAt":"\(timestamp)","totalTokens":10,"primaryModelId":"grok-4.7",
           "inputTokens":10,"cachedReadTokens":11,"outputTokens":0},
          {"endedAt":"\(timestamp)","totalTokens":10,"primaryModelId":"grok-4.7",
           "inputTokens":10,"cachedReadTokens":true,"outputTokens":0},
          {"endedAt":"\(timestamp)","totalTokens":10,"primaryModelId":"grok-fixture",
           "inputTokens":10,"cachedReadTokens":0,"outputTokens":0,"costUsdTicks":10000000000},
          {"endedAt":"\(timestamp)","totalTokens":10,"primaryModelId":"grok-4.7","costUsdTicks":0}
        ]}
        """
        try Data(usage.utf8).write(to: session.appendingPathComponent("usage.json"))
        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], lookbackDays: 7, now: now)
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 7))

        #expect(snapshot.last30DaysTokens == 1_050_040)
        // Long context: 100k fresh input ($0.40), 900k cached ($0.90), 50k output ($0.60).
        let cost = try #require(snapshot.sessionCostUSD)
        #expect(abs(cost - 1.90) < 1e-9)
        #expect(snapshot.last30DaysCostUSD == snapshot.sessionCostUSD)
        #expect(snapshot.daily.first?.costUSD == 0)
        #expect(snapshot.costProvenance == .listPriceEstimate)
        #expect(snapshot.meteredCostUSD == nil)
        #expect(snapshot.summary(forLastDays: 7).coverage == CostUsageCoverageCounts(unpriced: 4, estimated: 2))
    }

    @Test
    func `mixed models apply long context only to single calls and skip incomplete splits`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-models-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let now = Date()
        let timestamp = ISO8601DateFormatter().string(from: now)
        let usage = """
        {"turns":[
          {"endedAt":"\(timestamp)","totalTokens":400000,"modelUsage":{
            "grok-4.7-build":{"inputTokens":200000,"cachedReadTokens":0,"outputTokens":0,
              "modelCalls":1,"totalTokens":200000},
            "grok-4.5":{"inputTokens":200000,"cachedReadTokens":200000,"outputTokens":0,
              "modelCalls":1,"totalTokens":200000}}},
          {"endedAt":"\(timestamp)","totalTokens":200000,"inputTokens":200000,"outputTokens":0,
           "cachedReadTokens":0,"modelUsage":{"grok-4.7":{"inputTokens":200000,"cachedReadTokens":0,
             "outputTokens":0,"modelCalls":1}}},
          {"endedAt":"\(timestamp)","modelCalls":1,"modelUsage":{
            "grok-4.7":{"inputTokens":200000,"cachedReadTokens":0,"outputTokens":0}}},
          {"endedAt":"\(timestamp)","totalTokens":200000,"primaryModelId":"grok-4.7",
           "inputTokens":200000,"cachedReadTokens":0,"outputTokens":0,"modelCalls":2},
          {"endedAt":"\(timestamp)","totalTokens":10,"modelUsage":{"grok-4.7":{},"grok-4.5":{}}}
        ]}
        """
        try Data(usage.utf8).write(to: session.appendingPathComponent("usage.json"))
        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], now: now)
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 30))
        let cost = try #require(snapshot.sessionCostUSD)
        #expect(abs(cost - 2.52) < 1e-9)
        #expect(snapshot.sessionTokens == 1_000_010)
        #expect(snapshot.daily.first?.pricedTokens == 800_000)
        #expect(snapshot.daily.first?.unpricedRequestCount == 2)
    }

    @Test(arguments: ["not json", #"{"session":{}}"#, #"{"turns":[]}"#, #"{"turns":[{"totalTokens":5}]}"#])
    func `unusable usage file falls back to the signals file`(contents: String) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-fallback-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session-a")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        try self.writeSignals(
            at: session.appendingPathComponent("signals.json"),
            tokens: 100,
            model: "grok-fixture-primary",
            date: now)
        try contents.write(to: session.appendingPathComponent("usage.json"), atomically: true, encoding: .utf8)

        let summary = GrokLocalSessionScanner.summarize(env: ["GROK_HOME": home.path], lookbackDays: 7, now: now)

        #expect(summary.totalTokens == 100)
        #expect(summary.isPartial == (contents != #"{"turns":[]}"#))
    }

    /// Mirrors a real grok CLI `usage.json`, including its microsecond `endedAt` format.
    private func writeUsage(in session: URL, turns: [(Date, Int, String)], modified: Date) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'176+00:00'"
        let records: [[String: Any]] = turns.enumerated().map { index, turn in
            [
                "turnNumber": index + 1,
                "endedAt": formatter.string(from: turn.0),
                "totalTokens": turn.1,
                "costUsdTicks": 10_000_000_000,
                "primaryModelId": turn.2,
                "modelUsage": [turn.2: ["totalTokens": turn.1, "costUsdTicks": 10_000_000_000]],
            ]
        }
        let url = session.appendingPathComponent("usage.json")
        let data = try JSONSerialization.data(withJSONObject: ["sessionId": "session-a", "turns": records])
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    @Test
    func `idle days do not reuse yesterday as today`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-session-idle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = root.appendingPathComponent("sessions/%2Ftmp%2Fdemo/session-a", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let calendar = Calendar.current
        let yesterday = Date(timeIntervalSince1970: 1_787_079_600)
        let today = try #require(calendar.date(byAdding: .day, value: 1, to: yesterday))
        try self.writeSignals(
            at: session.appendingPathComponent("signals.json"),
            tokens: 100,
            model: "grok-4.6",
            date: yesterday)
        let summary = GrokLocalSessionScanner.summarize(
            env: ["GROK_HOME": root.path],
            lookbackDays: 7,
            now: today)
        let snapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 7))
        #expect(snapshot.last30DaysTokens == 100)
        #expect(snapshot.sessionTokens == nil)
    }

    @Test
    func `only session root signals contribute to local usage`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("grok-layout-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        let session = home.appendingPathComponent("sessions/project/session")
        let nested = session.appendingPathComponent("artifacts/nested-session")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        try self.writeSignals(
            at: session.appendingPathComponent("signals.json"),
            tokens: 100,
            model: "example-model",
            date: now)
        try self.writeSignals(
            at: nested.appendingPathComponent("signals.json"),
            tokens: 900,
            model: "artifact-model",
            date: now)
        try Data("unrelated".utf8).write(to: home.appendingPathComponent("sessions/project/unrelated.txt"))

        let fileManager = GrokScanRecordingFileManager()
        let summary = GrokLocalSessionScanner.summarize(
            env: ["GROK_HOME": home.path], fileManager: fileManager, now: now)
        #expect(summary.totalTokens == 100)
        #expect(summary.daily.flatMap(\.models) == ["example-model"])
        #expect(summary.scannedAt == now)
        let day = try #require(GrokLocalSessionScanner.dayKey(for: now, calendar: .current))
        #expect(summary.daily == [GrokLocalDailyBucket(
            date: day, totalTokens: 100, sessionCount: 1, models: ["example-model"])])
        #expect(Set(fileManager.visitedNames) == ["project", "session", "unrelated.txt"])
    }

    @Test(arguments: ["missing", "empty", "unavailable"])
    func `empty homes do not publish a spend snapshot`(state: String) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-session-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        if state != "missing" {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        }
        let fileManager = GrokScanRecordingFileManager()
        fileManager.refusesEnumeration = state == "unavailable"
        let now = Date(timeIntervalSince1970: 1_787_079_600)
        let summary = GrokLocalSessionScanner.summarize(
            env: ["GROK_HOME": root.path],
            fileManager: fileManager,
            lookbackDays: 7,
            now: now)
        #expect(summary.totalTokens == 0)
        #expect(summary.daily.flatMap(\.models).isEmpty)
        #expect(summary.daily.isEmpty)
        #expect(summary.scannedAt == now)
        #expect(summary.toCostUsageTokenSnapshot(historyDays: 7) == nil)
    }

    @Test
    func `a daily subtotal alone cannot establish the number of priced tokens`() throws {
        let day = GrokLocalDailyBucket(
            date: "2026-08-19",
            totalTokens: 250,
            sessionCount: 2,
            models: [],
            costUSD: 0,
            estimatedCount: 1,
            unpricedCount: 1)
        let summary = GrokLocalSessionSummary(totalTokens: 250, daily: [day])
        let entry = try #require(summary.toCostUsageTokenSnapshot(historyDays: 1)?.daily.first)
        #expect(entry.pricedTokens == nil)
    }

    @Test
    func `local scan clock wins over a stale remote snapshot`() throws {
        let calendar = Calendar.current
        let staleRemoteTime = Date(timeIntervalSince1970: 1_787_079_600)
        let localScanTime = try #require(calendar.date(byAdding: .day, value: 1, to: staleRemoteTime))
        let localDay = try #require(GrokLocalSessionScanner.dayKey(for: localScanTime, calendar: calendar))
        let summary = GrokLocalSessionSummary(
            totalTokens: 250,
            daily: [GrokLocalDailyBucket(
                date: localDay,
                totalTokens: 250,
                sessionCount: 1,
                models: ["grok-4.6"])],
            scannedAt: localScanTime)
        let remote = GrokUsageSnapshot(
            billing: nil,
            credentials: nil,
            localSummary: summary,
            updatedAt: staleRemoteTime)

        let snapshot = try #require(remote.toUsageSnapshot().costUsage)
        #expect(snapshot.sessionTokens == 250)
        #expect(snapshot.updatedAt == localScanTime)
    }

    private func writeSignals(at url: URL, tokens: Int, model: String, date: Date) throws {
        let payload: [String: Any] = [
            "contextTokensUsed": tokens,
            "totalTokensBeforeCompaction": 0,
            "primaryModelId": model,
            "modelsUsed": [model],
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}

private final class GrokScanRecordingFileManager: FileManager, @unchecked Sendable {
    var visitedNames: [String] = []
    var refusesEnumeration = false

    /// The public Swift overlay delegates to this overridable Foundation entry point.
    override func __enumerator(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = [],
        errorHandler handler: ((URL, Error) -> Bool)? = nil) -> FileManager.DirectoryEnumerator?
    {
        guard !self.refusesEnumeration, let enumerator = super.__enumerator(
            at: url, includingPropertiesForKeys: keys, options: mask, errorHandler: handler)
        else { return nil }
        return GrokScanRecordingEnumerator(base: enumerator) { self.visitedNames.append($0.lastPathComponent) }
    }
}

private final class GrokScanRecordingEnumerator: FileManager.DirectoryEnumerator {
    let base: FileManager.DirectoryEnumerator
    let record: (URL) -> Void

    init(base: FileManager.DirectoryEnumerator, record: @escaping (URL) -> Void) {
        self.base = base
        self.record = record
    }

    override var level: Int {
        self.base.level
    }

    override func nextObject() -> Any? {
        let object = self.base.nextObject()
        if let url = object as? URL { self.record(url) }
        return object
    }

    override func skipDescendants() {
        self.base.skipDescendants()
    }
}
