import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct CostUsageTurnPerformanceTests {
    @Test
    func `completed turns use deduplicated output and survive reopening the cache`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(objects: fixture.objects + Array(fixture.objects.suffix(3)))
        let first = fixture.samples()
        let sample = try #require(first.first)
        #expect(first.count == 1)
        #expect(sample.outputTokens == 20)
        #expect(sample.durationMilliseconds == 10000)
        #expect(sample.firstTokenMilliseconds == 200)
        let summary = try #require(CostUsageTurnPerformanceSummary(samples: first))
        #expect(summary.outputTokensPerSecond == 2)
        for _ in 0..<25 {
            let recorder = CostUsageScanner.CodexScanWorkRecorder()
            #expect(fixture.samples(recorder: recorder) == first)
            #expect(recorder.snapshot().usageRowsProcessed == 0)
        }
    }

    @Test
    func `legacy mirrors do not inflate timed output`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        var mirrored: [[String: Any]] = []
        for object in fixture.objects {
            mirrored.append(object)
            if object["type"] as? String == "token_usage_record",
               let payload = object["payload"] as? [String: Any]
            {
                try mirrored.append([
                    "type": "event_msg", "timestamp": #require(object["timestamp"]),
                    "payload": ["type": "token_count", "turn_id": "turn-0", "info": [
                        "last_token_usage": #require(payload["usage"]),
                        "total_token_usage": #require(payload["thread_token_usage"]),
                    ]],
                ])
            }
        }
        _ = try fixture.write(objects: mirrored)
        #expect(fixture.samples().first?.outputTokens == 20)
    }

    @Test(arguments: ["0", "-1", "true", "0.5", "\"10000\"", "9223372036854775807"])
    func `invalid durations do not create a sample`(_ json: String) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            var payload = try #require(changed.last?["payload"] as? [String: Any])
            payload["duration_ms"] = try JSONSerialization.jsonObject(
                with: Data(json.utf8),
                options: [.fragmentsAllowed])
            changed[changed.count - 1]["payload"] = payload
            _ = try fixture.write(objects: changed)
            #expect(fixture.samples().isEmpty)
        }
    }

    @Test
    func `failed or unfinished turns retain usage without reporting speed`() throws {
        try Self.withFixture { fixture in
            let url = try fixture.write(objects: Array(fixture.objects.dropLast()))
            #expect(fixture.samples().isEmpty)
            var failure = try #require(fixture.objects.last)
            var payload = try #require(failure["payload"] as? [String: Any])
            payload["error"] = ["message": "synthetic failure"]
            failure["payload"] = payload
            try fixture.append([failure], to: url)
            #expect(fixture.samples().isEmpty)
            try fixture.append([#require(fixture.objects.last)], to: url)
            #expect(fixture.samples().count == 1)
            try fixture.append([failure], to: url)
            #expect(fixture.samples().isEmpty)
        }
    }

    @Test(arguments: ["true", "-1", "0.5", "\"invalid-start\"", "9223372036854776"])
    func `malformed supplied start times do not create a timing sample`(_ json: String) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            var payload = try #require(changed.last?["payload"] as? [String: Any])
            payload["started_at"] = try JSONSerialization.jsonObject(
                with: Data(json.utf8), options: [.fragmentsAllowed])
            changed[changed.count - 1]["payload"] = payload
            _ = try fixture.write(objects: changed)
            #expect(fixture.samples().isEmpty)
            let cache = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
                .syncLoadCodexCache(calendar: .current)
            let rows = cache.files.values.flatMap { $0.codexRows ?? [] }
            #expect(rows.reduce(0) { $0 + $1.input + $1.output } == 220)
        }
    }

    @Test(arguments: [false, true])
    func `missing start times leave valid completion timing available`(_ explicitNull: Bool) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            var payload = try #require(changed.last?["payload"] as? [String: Any])
            payload["started_at"] = explicitNull ? NSNull() : nil
            changed[changed.count - 1]["payload"] = payload
            _ = try fixture.write(objects: changed)
            #expect(fixture.samples().count == 1)
        }
    }

    @Test
    func `completion appended after a scan uses persisted request totals`() throws {
        try Self.withFixture { fixture in
            let url = try fixture.write(objects: Array(fixture.objects.dropLast()))
            #expect(fixture.samples().isEmpty)
            try fixture.append([#require(fixture.objects.last)], to: url)
            #expect(fixture.samples().first?.outputTokens == 20)
        }
    }

    @Test(arguments: ["true", "-1", "10001", "0.5", "\"200\"", "null"])
    func `invalid first token timing leaves whole turn speed available`(_ json: String) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            var payload = try #require(changed.last?["payload"] as? [String: Any])
            payload["time_to_first_token_ms"] = try JSONSerialization.jsonObject(
                with: Data(json.utf8),
                options: [.fragmentsAllowed])
            changed[changed.count - 1]["payload"] = payload
            _ = try fixture.write(objects: changed)
            let sample = try #require(fixture.samples().first)
            #expect(sample.firstTokenMilliseconds == nil)
            #expect(sample.outputTokens == 20)
        }
    }

    @Test
    func `a time budget eventually discovers completion appended after a cached refresh`() throws {
        try Self.withFixture { fixture in
            let url = try fixture.write(objects: Array(fixture.objects.dropLast()))
            #expect(fixture.samples(durationLimit: 2).isEmpty)
            try fixture.append([#require(fixture.objects.last)], to: url)
            var observed: [CostUsageTurnPerformanceSample] = []
            for _ in 0..<4 {
                observed = fixture.samples(durationLimit: 2)
                if !observed.isEmpty { break }
            }
            #expect(observed.first?.outputTokens == 20)
        }
    }

    @Test
    func `copied foreign requests and incomplete turn totals cannot produce speed`() throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            for index in changed.indices where changed[index]["type"] as? String == "token_usage_record" {
                var payload = try #require(changed[index]["payload"] as? [String: Any])
                payload["thread_id"] = "foreign-parent"
                changed[index]["payload"] = payload
            }
            let url = try fixture.write(objects: changed)
            #expect(fixture.samples().isEmpty)
            changed = fixture.objects
            var payload = try #require(changed[changed.count - 2]["payload"] as? [String: Any])
            var total = try #require(payload["turn_token_usage"] as? [String: Any])
            total["output_tokens"] = 30
            payload["turn_token_usage"] = total
            changed[changed.count - 2]["payload"] = payload
            try fixture.env.jsonl(changed).write(
                to: url,
                atomically: true,
                encoding: .utf8)
            #expect(fixture.samples().isEmpty)
        }
    }

    @Test
    func `malformed owned usage invalidates a turn instead of using an earlier partial total`() throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            var record = try #require(changed[changed.count - 2]["payload"] as? [String: Any])
            var usage = try #require(record["usage"] as? [String: Any])
            usage["reasoning_output_tokens"] = 100
            record["usage"] = usage
            changed[changed.count - 2]["payload"] = record
            _ = try fixture.write(objects: changed)
            #expect(fixture.samples().isEmpty)
        }
    }

    @Test
    func `malformed foreign records cannot invalidate an owned timing sample`() throws {
        try Self.withFixture { fixture in
            var foreign = try #require(fixture.objects.first { $0["type"] as? String == "token_usage_record" })
            var payload = try #require(foreign["payload"] as? [String: Any])
            payload["thread_id"] = "foreign-parent"
            payload["usage"] = ["input_tokens": true, "output_tokens": -1]
            foreign["payload"] = payload
            _ = try fixture.write(objects: fixture.objects + [foreign])
            #expect(fixture.samples().first?.outputTokens == 20)
        }
    }

    @Test(arguments: ["\"invalid-timestamp\"", "null", "1234"])
    func `owned requests with invalid timestamps cannot leave a partial timing sample`(_ json: String) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            changed[changed.count - 2]["timestamp"] = try JSONSerialization.jsonObject(
                with: Data(json.utf8),
                options: [.fragmentsAllowed])
            _ = try fixture.write(objects: changed)
            #expect(fixture.samples().isEmpty)
        }
    }

    @Test
    func `a terminal event with invalid timing invalidates a previously completed sample`() throws {
        try Self.withFixture { fixture in
            let url = try fixture.write(objects: fixture.objects)
            #expect(fixture.samples().count == 1)
            var invalid = try #require(fixture.objects.last)
            invalid["timestamp"] = "invalid-timestamp"
            try fixture.append([invalid], to: url)
            #expect(fixture.samples().isEmpty)
        }
    }

    @Test(arguments: [8, 9, 10, 11])
    func `older caches backfill timing under a byte budget without changing ledger rows`(_ revision: Int) throws {
        try Self.withFixture { fixture in
            var contextual = fixture.objects
            contextual.insert([
                "type": "turn_context", "timestamp": fixture.env.isoString(for: fixture.day),
                "payload": ["turn_id": "turn-0", "effort": "high"],
            ], at: 2)
            let url = try fixture.write(objects: contextual)
            let expected = fixture.samples()
            #expect(expected.count == 1)
            #expect(expected.first?.reasoningEffort == "high")
            var old = CostUsageStoreAccess.read(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
            var usage = try #require(old.files[url.path])
            let rows = usage.codexRows
            usage.codexParserRevision = revision
            usage.codexRequestLedgerState?.turnPerformance = nil
            old.files[url.path] = usage
            #expect(!CostUsageStoreAccess.replace(
                cacheRoot: fixture.env.cacheRoot,
                home: fixture.env.codexStoreHome,
                cache: old)
                .catchUpRequired)
            var observed: [CostUsageTurnPerformanceSample] = []
            for _ in 0..<40 {
                observed = fixture.samples(byteLimit: 128)
                if !observed.isEmpty { break }
            }
            #expect(observed == expected)
            let reopened = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
                .syncLoadCodexCache(calendar: .current)
            #expect(reopened.files[url.path]?.codexRows == rows)
            #expect(reopened.files[url.path]?.hasCurrentCodexParser == true)
        }
    }

    @Test
    func `bounded scans expose a sample only after its completion has been read`() throws {
        try Self.withFixture { fixture in
            _ = try fixture.write(objects: fixture.objects)
            #expect(fixture.samples(byteLimit: 128).isEmpty)
            var samples: [CostUsageTurnPerformanceSample] = []
            for _ in 0..<40 {
                samples = fixture.samples(byteLimit: 128)
                if !samples.isEmpty { break }
            }
            #expect(samples.first?.outputTokens == 20)
        }
    }

    @Test
    func `summaries weight elapsed time and calculate a median without overflow`() throws {
        let date = Date(timeIntervalSince1970: 1000)
        let one = try #require(CostUsageTurnPerformanceSample(
            completedAt: date,
            outputTokens: 100,
            durationMilliseconds: 1000,
            firstTokenMilliseconds: 200))
        let two = try #require(CostUsageTurnPerformanceSample(
            completedAt: date,
            outputTokens: 100,
            durationMilliseconds: 9000,
            firstTokenMilliseconds: 800))
        let summary = try #require(CostUsageTurnPerformanceSummary(samples: [one, two]))
        #expect(summary.outputTokensPerSecond == 20)
        #expect(summary.medianFirstTokenMilliseconds == 500)
        #expect(summary.medianDurationMilliseconds == 5000)
        #expect(summary.firstTokenSampleCount == 2)
        #expect(CostUsageTurnPerformanceSummary(samples: []) == nil)
        let huge = try #require(CostUsageTurnPerformanceSample(
            completedAt: date,
            outputTokens: Int.max,
            durationMilliseconds: Int.max))
        #expect(CostUsageTurnPerformanceSummary(samples: [huge, huge]) == nil)
    }

    @Test
    func `turn duration is the median rather than the mean or an individual turn`() throws {
        let samples = try [9000, 1000, 2000].map { duration in
            try #require(CostUsageTurnPerformanceSample(
                completedAt: Date(timeIntervalSince1970: 1000),
                outputTokens: 100,
                durationMilliseconds: duration))
        }
        let summary = try #require(CostUsageTurnPerformanceSummary(samples: samples))
        #expect(summary.medianDurationMilliseconds == 2000)
        #expect(summary.outputTokensPerSecond == 25)
        #expect(summary.medianFirstTokenMilliseconds == nil)
        let huge = try #require(CostUsageTurnPerformanceSample(
            completedAt: Date(timeIntervalSince1970: 1000),
            outputTokens: 0,
            durationMilliseconds: Int.max))
        #expect(CostUsageTurnPerformanceSummary(samples: [huge])?.medianDurationMilliseconds == Double(Int.max))
    }

    @Test(arguments: ["plain", "escapedKey", "escapedValue", "fallback"])
    func `turn context effort is joined to owned requests and persists in cache`(_ encoding: String) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            let context: [String: Any] = [
                "type": "turn_context", "timestamp": fixture.env.isoString(for: fixture.day),
                "payload": ["turn_id": "turn-0", "model": "gpt-5.4", "effort": "high"],
            ]
            changed.insert(context, at: 2)
            let url = try fixture.write(objects: changed)
            if encoding != "plain" {
                let text = try String(contentsOf: url, encoding: .utf8)
                let (original, escaped) = switch encoding {
                case "escapedKey": ("\"effort\"", "\"\\u0065ffort\"")
                case "escapedValue": ("\"high\"", "\"h\\u0069gh\"")
                default: ("\"type\"", "\"\\u0074ype\"")
                }
                try text.replacingOccurrences(of: original, with: escaped)
                    .write(to: url, atomically: true, encoding: .utf8)
            }
            let samples = fixture.samples()
            let sample = try #require(samples.first)
            #expect(sample.model == "gpt-5.4")
            #expect(sample.reasoningEffort == "high")
            #expect(sample.inputTokens == 200)
            #expect(sample.cachedInputTokens == 0)
            #expect(fixture.samples() == samples)
        }
    }

    @Test
    func `other turn effort is not inherited and mixed response models are unattributed`() throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            changed.insert([
                "type": "turn_context", "timestamp": fixture.env.isoString(for: fixture.day),
                "payload": ["turn_id": "other-turn", "model": "gpt-5.4", "effort": "high"],
            ], at: 1)
            let lastRequest = try #require(changed.lastIndex { $0["type"] as? String == "token_usage_record" })
            var payload = try #require(changed[lastRequest]["payload"] as? [String: Any])
            payload["model"] = "gpt-5"
            changed[lastRequest]["payload"] = payload
            _ = try fixture.write(objects: changed)
            let sample = try #require(fixture.samples().first)
            #expect(sample.model == nil)
            #expect(sample.reasoningEffort == nil)
        }
    }

    @Test(arguments: ["low", ""])
    func `conflicting effort within a turn is not assigned to either group`(_ changedEffort: String) throws {
        try Self.withFixture { fixture in
            var changed = fixture.objects
            for effort in [changedEffort, "high"] {
                changed.insert([
                    "type": "turn_context", "timestamp": fixture.env.isoString(for: fixture.day),
                    "payload": ["turn_id": "turn-0", "effort": effort],
                ], at: 2)
            }
            _ = try fixture.write(objects: changed)
            #expect(fixture.samples().first?.reasoningEffort == nil)
        }
    }

    private static func withFixture(_ body: (Fixture) throws -> Void) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try body(fixture)
    }

    private struct Fixture {
        let env: CostUsageTestEnvironment
        let day: Date
        let objects: [[String: Any]]

        init() throws {
            self.env = try CostUsageTestEnvironment()
            self.day = try self.env.makeLocalNoon(year: 2026, month: 5, day: 10)
            self.objects = try Self.objects(env: self.env, day: self.day)
        }

        private static func objects(
            env: CostUsageTestEnvironment,
            day: Date) throws -> [[String: Any]]
        {
            let prefix: [String: Any] = [
                "type": "session_meta", "timestamp": env.isoString(for: day), "payload": ["id": "synthetic-speed-0"],
            ]
            let turn = try CostUsageTurnPerformanceFixture.turn(
                env: env,
                day: day,
                session: "synthetic-speed-0",
                turn: 0,
                requests: 2)
            return try [prefix] + (turn.split(separator: "\n").map {
                try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            })
        }

        func write(
            objects: [[String: Any]]) throws -> URL
        {
            let url = try self.env.writeCodexSessionFile(
                day: self.day,
                filename: "synthetic-speed.jsonl",
                contents: self.env.jsonl(objects))
            try FileManager.default.setAttributes([.modificationDate: self.day], ofItemAtPath: url.path)
            return url
        }

        func append(_ objects: [[String: Any]], to url: URL) throws {
            let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(self.env.jsonl(objects).utf8))
            try FileManager.default.setAttributes(
                [.modificationDate: (modified ?? Date()).addingTimeInterval(2)], ofItemAtPath: url.path)
        }

        func samples(
            recorder: CostUsageScanner.CodexScanWorkRecorder? = nil,
            byteLimit: Int64 = 0,
            durationLimit: TimeInterval? = nil)
            -> [CostUsageTurnPerformanceSample]
        {
            var options = CostUsageScanner.Options(
                codexSessionsRoot: self.env.codexSessionsRoot,
                cacheRoot: self.env.cacheRoot,
                codexTraceDatabaseURL: self.env.root.appendingPathComponent("missing.sqlite"),
                maxCodexSessionFileBytes: byteLimit,
                maxCodexScanBytesPerRefresh: 0,
                maxCodexScanDurationPerRefresh: durationLimit,
                codexScanWorkRecorderForTesting: recorder)
            options.refreshMinIntervalSeconds = 0
            let files = FileManager.default.enumerator(at: self.env.codexSessionsRoot, includingPropertiesForKeys: nil)
            let modified = files?.allObjects.compactMap { value -> Date? in
                guard let url = value as? URL, url.pathExtension == "jsonl" else { return nil }
                return (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            }.max() ?? self.day
            let report = CostUsageScanner.loadDailyReport(
                provider: .codex,
                since: self.day,
                until: self.day,
                now: modified.addingTimeInterval(1),
                options: options)
            #expect((report.summary?.totalTokens ?? 0) <= 220)
            let cache = CostUsageStore(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
                .syncLoadCodexCache(calendar: options.calendar)
            return CostUsageScanner.buildCodexSessionBreakdownsFromCache(
                cache: cache,
                range: .init(
                    since: self.day,
                    until: self.day),
                modelsDevCatalog: ModelsDevCatalog(providers: [:]))
                .flatMap(\.turnPerformanceSamples)
        }
    }
}
