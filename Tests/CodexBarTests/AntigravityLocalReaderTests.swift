import Foundation
import Testing
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct AntigravityLocalReaderTests {
    private typealias Fixture = AntigravityLocalFixture

    @Test
    func `literal synthetic schema example has independently calculated counts and time`() async throws {
        // Handwritten bytes, not a round-trip through the fixture encoder.
        // Pinned upstream fields: model ID 11 (excluded), input 100, cache 50, reasoning 30, output 7 = 187.
        let bytes: [UInt8] = [
            0x0A, 0x1B, 0x22, 0x0A, 0x08, 0x0B, 0x10, 0x64, 0x28, 0x32, 0x48, 0x1E, 0x50, 0x07,
            0x4A, 0x0D, 0x22, 0x0B, 0x08, 0xC0, 0xCD, 0xC0, 0xD4, 0x06, 0x10, 0x80, 0xE5, 0x9A, 0x77,
        ]
        let fixture = try Fixture()
        try fixture.database(blobs: [bytes])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.data.first?.date == "2026-08-27")
        #expect(report.report.data.first?.inputTokens == 100)
        #expect(report.report.data.first?.outputTokens == 7)
        #expect(report.report.data.first?.reasoningTokens == 30)
        #expect(report.report.data.first?.modelBreakdowns?.first?.modelName == "unknown")
        #expect(try await fixture.snapshot().last30DaysTokens == 187)
    }

    @Test
    func `empty optional model metadata remains absent`() async throws {
        let fixture = try Fixture()
        let blob = Fixture.blob(model: "", label: "  ")
        let turn = try #require(try AntigravityProtoReader.parseTurn(blob))
        #expect(turn.model == nil)
        #expect(turn.label == nil)
        try fixture.database(blobs: [blob, Fixture.blob(model: "fixture-model-b", label: "")])
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.daily.first?.modelBreakdowns?.map(\.modelName) == ["unknown", "fixture-model-b"])
    }

    @Test
    func `malformed earlier embedded envelope cannot be hidden by a valid later envelope`() throws {
        let malformed = Fixture.message(1, [0x22, 0x80])
        #expect(try AntigravityProtoReader.parseTurn(malformed + Fixture.blob()) == nil)
    }

    @Test
    func `shared token mix overflow cannot revive on a third day`() throws {
        var mix = CostUsageTokenMix(inputTokens: Int.max - 1, outputTokens: 2)
        mix.merge(CostUsageTokenMix(inputTokens: 2, outputTokens: 3))
        mix.merge(CostUsageTokenMix(inputTokens: 7, outputTokens: 4))
        #expect(mix.inputTokens == nil)
        #expect(mix.outputTokens == 9)
        var receiver = CostUsageTokenMix(inputTokens: 4)
        receiver.merge(mix)
        #expect(receiver.inputTokens == nil)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mix)) as? [String: Any])
        #expect(object["overflowedClasses"] == nil)
        var absent = CostUsageTokenMix()
        absent.merge(CostUsageTokenMix(inputTokens: 8))
        absent.merge(CostUsageTokenMix())
        #expect(absent.inputTokens == 8)
    }

    @Test
    func `production discovery report and fetcher retain independent token counts without pricing`() async throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(response: "a"), Fixture.blob(response: "b")])
        try fixture.database("session-b", rootIndex: 1, blobs: [
            Fixture.blob(model: nil, response: "a"), Fixture.blob(response: "b"),
        ])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 748) // 4 × (100 + 30 + 50 + 7)
        #expect(report.report.data.first?.requestCount == 4)
        #expect(report.report.data.first?.modelBreakdowns?.first?.requestCount == 4)
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.last30DaysTokens == 748)
        #expect(snapshot.sessionTokens == 748)
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysCostUSD == nil)
        #expect(snapshot.sessionCostUSD == nil)
        #expect(snapshot.costProvenance == .unknown)
        #expect(snapshot.daily.allSatisfy { $0.costUSD == nil })
        #expect(snapshot.daily.flatMap { $0.modelBreakdowns ?? [] }.allSatisfy { $0.costUSD == nil })
        let window = snapshot.summary(forLastDays: 30, calendar: Fixture.calendar)
        #expect(window.coverage == CostUsageCoverageCounts(unpriced: 4))
        #expect(window.totalRequests == 4)
    }

    @Test
    func `known model gets list price estimate while unknown model stays unpriced`() async throws {
        let fixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-fixture-a": {
                        "id": "gemini-fixture-a",
                        "cost": {"input": 1, "output": 2, "cache_read": 0.2}
                    }
                }
            }
        }
        """#.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))
        try fixture.database(blobs: [
            Fixture.blob(model: "gemini-fixture-a"),
            Fixture.blob(model: "fixture-unpriced"),
        ])

        let snapshot = try await fixture.snapshot()
        let expected = 100e-6 + 50 * 0.2e-6 + 37 * 2e-6
        #expect(abs((snapshot.last30DaysCostUSD ?? .nan) - expected) < 1e-9)
        #expect(abs((snapshot.sessionCostUSD ?? .nan) - expected) < 1e-9)
        #expect(snapshot.costProvenance == .listPriceEstimate)
        #expect(abs((snapshot.daily.first?.modelBreakdowns?.first?.costUSD ?? .nan) - expected) < 1e-9)
        #expect(snapshot.daily.first?.modelBreakdowns?.last?.costUSD == nil)
        #expect(snapshot.summary(forLastDays: 30, calendar: Fixture.calendar).coverage
            == CostUsageCoverageCounts(unpriced: 1, estimated: 1))
    }

    @Test
    func `routing variants price from their base model without widening shared Claude pricing`()
        async throws
    {
        let fixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-fixture-a": {
                        "id": "gemini-fixture-a",
                        "cost": {"input": 1, "output": 2, "cache_read": 0.2}
                    }
                }
            }
        }
        """#.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))
        try fixture.database(blobs: [Fixture.blob(model: "gemini-fixture-a-tiered")])

        let snapshot = try await fixture.snapshot()
        let expected = 100e-6 + 50 * 0.2e-6 + 37 * 2e-6
        #expect(abs((snapshot.last30DaysCostUSD ?? .nan) - expected) < 1e-9)
        // The recorded variant keeps its own identity in the breakdown; only pricing falls back.
        #expect(snapshot.daily.first?.modelBreakdowns?.first?.modelName == "gemini-fixture-a-tiered")

        #expect(AntigravityLocalReader.pricingBaseModelID(for: "gemini-3.8-flash-tiered")
            == "gemini-3.8-flash")
        #expect(AntigravityLocalReader.pricingBaseModelID(for: "gemini-3.1-pro-low")
            == "gemini-3.1-pro-preview")
        #expect(AntigravityLocalReader.pricingBaseModelID(for: "claude-opus-4-6-thinking")
            == "claude-opus-4-6")
        #expect(AntigravityLocalReader.pricingBaseModelID(for: "gemini-3.8-flash") == nil)
        #expect(AntigravityLocalReader.pricingBaseModelID(for: "-low") == nil)

        // The shared Claude resolver must keep reporting an unknown variant as unpriced rather
        // than silently billing it at the base model's rate.
        let claudeTargets = CostUsagePricing.claudeModelsDevPricingTargets(for: "claude-fixture-9-thinking")
        #expect(claudeTargets.isEmpty == false)
        #expect(claudeTargets.contains { $0.modelID == "claude-fixture-9" } == false)
    }

    @Test(arguments: ["claude-sonnet-4-6", "claude-sonnet-4-6-thinking"])
    func `historical long context prices use event time for exact and routed models`(model: String) throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(
                model: model,
                modelID: 0,
                input: 250_000,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: 1_771_588_800),
            Fixture.blob(
                model: model,
                modelID: 0,
                input: 250_000,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: 1_773_446_400),
        ])
        let result = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: fixture.context,
            calendar: Fixture.calendar,
            estimateCost: true,
            pricingCacheRoot: fixture.root.appendingPathComponent("pricing"))
        let costs = result.report.data.sorted { $0.date < $1.date }.map(\.costUSD)
        #expect(costs == [1.5, 0.75])
    }

    @Test
    func `a partial scan keeps its rows and marks the snapshot as partially scanned`() async throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(), [0x08, 0xFF]])

        let result = try fixture.report()
        #expect(result.coverage == .partial)
        #expect(result.report.data.isEmpty == false)

        let snapshot = try await fixture.snapshot()
        #expect(snapshot.last30DaysTokens == 187)
        // Rows stay usable, but the scan may not claim days it never reached.
        #expect(snapshot.historyCoverageIsEstablished == false)
        #expect(snapshot.historyScanIsPartial)
        #expect(snapshot.historyIsFullyScanned == false)
    }

    @Test
    func `complete empty out of window absent and corrupt sources remain distinct`() async throws {
        let fixture = try Fixture()
        #expect(try fixture.report().coverage == .unavailable)
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
        let url = try fixture.database()
        #expect(try fixture.report().coverage == .complete)
        #expect(try await fixture.snapshot().last30DaysTokens == 0)
        let database = try Fixture.open(url)
        try Fixture.insert(database, row: 0, blob: Fixture.blob(seconds: 1_600_000_000))
        sqlite3_close(database)
        let outside = try await fixture.snapshot()
        #expect(outside.daily.isEmpty)
        #expect(outside.historyCoverageIsEstablished)
        #expect(outside.last30DaysTokens == 0)
        try Data("not a database".utf8).write(to: url)
        #expect(try fixture.report().coverage == .partial)
        let corrupt = try await fixture.snapshot()
        #expect(!corrupt.historyCoverageIsEstablished)
        #expect(corrupt.sessionTokens == nil)
        #expect(corrupt.last30DaysTokens == nil)
    }

    @Test
    func `SQLite authority never permits smaller stale JSONL replacement`() async throws {
        let fixture = try Fixture()
        try fixture.jsonl([Fixture.cacheUsage])
        #expect(try await fixture.snapshot().last30DaysTokens == 180)
        try fixture.database(blobs: [Fixture.blob(), Fixture.blob()])
        #expect(try await fixture.snapshot().last30DaysTokens == 374)
        let invalid = try fixture.database("broken")
        try Data("broken".utf8).write(to: invalid)
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        #expect(report.report.summary?.totalTokens == 374)
        let snapshot = try await fixture.snapshot()
        // Rows read before the broken database are kept as an explicitly partial lower bound
        // rather than discarded; coverage still may not be claimed.
        #expect(!snapshot.historyCoverageIsEstablished)
        #expect(snapshot.historyScanIsPartial)
        #expect(snapshot.daily.isEmpty == false)
        #expect(snapshot.last30DaysTokens == 374)
    }

    @Test
    func `one explicit environment preserves both recognized overrides`() async throws {
        let fixture = try Fixture()
        let relocated = fixture.root.appendingPathComponent("relocated-tokscale")
        try fixture.jsonl(
            [Fixture.cacheUsage], root: relocated.appendingPathComponent("antigravity-cache/sessions"))
        var environment = fixture.environment
        environment["TOKSCALE_CONFIG_DIR"] = relocated.path
        #expect(try await fixture.snapshot(environment: environment).last30DaysTokens == 180)
        let original = try fixture.database(blobs: [Fixture.blob()])
        let gemini = fixture.root.appendingPathComponent("relocated-gemini")
        let conversations = gemini.appendingPathComponent("antigravity-cli/conversations")
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: conversations.appendingPathComponent("session-a.db"))
        environment["GEMINI_CLI_HOME"] = gemini.path
        #expect(try await fixture.snapshot(environment: environment).last30DaysTokens == 187)
    }

    @Test
    func `discovery errors are partial and block fallback even alongside a healthy root`() async throws {
        let fixture = try Fixture()
        let root = fixture.context.databaseRoots[0]
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("directory replaced by file".utf8).write(to: root)
        try fixture.jsonl([Fixture.cacheUsage])
        #expect(try fixture.report().coverage == .partial)
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
        try fixture.database("healthy", rootIndex: 1, blobs: [Fixture.blob()])
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        #expect(report.report.summary?.totalTokens == 187)
    }

    @Test
    func `invalid first copy cannot reserve identity and conflicting copies are partial`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(response: "response", seconds: nil)])
        try fixture.database(rootIndex: 1, blobs: [Fixture.blob(response: "response")])
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        #expect(report.report.summary?.totalTokens == 187)
        try fixture.database(rootIndex: 2, blobs: [Fixture.blob(input: 200, response: "response")])
        #expect(try fixture.report().coverage == .partial)
    }

    @Test
    func `failed daily aggregation does not reserve a response needed by a later valid row`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(
                modelID: 0,
                input: UInt64(Int.max - 1),
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: 1_787_745_600),
            Fixture.blob(
                modelID: 0,
                input: 2,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                response: "retry",
                seconds: 1_787_745_600),
            Fixture.blob(modelID: 0, input: 7, output: 0, cacheRead: 0, reasoning: 0, response: "retry"),
        ])
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        #expect(report.report.data.count == 2)
        #expect(report.report.data.last?.inputTokens == 7)
        #expect(report.report.summary?.totalTokens == nil)
    }

    @Test
    func `label conflicts remain sticky and raw historical identities are not canonicalized`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(model: "fixture-historical-a"), Fixture.blob(model: "fixture-historical-b"),
            Fixture.blob(model: "fixture-historical-a"), Fixture.blob(model: nil),
        ])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        let breakdowns = try #require(report.report.data.first?.modelBreakdowns)
            .sorted { $0.modelName < $1.modelName }
        #expect(breakdowns.map(\.modelName) == ["fixture-historical-a", "fixture-historical-b", "unknown"])
        #expect(breakdowns.map(\.requestCount) == [2, 1, 1])
    }

    @Test
    func `raw model conflicts are detected before display whitespace normalization`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(model: "fixture-a"), Fixture.blob(model: " fixture-a "),
            Fixture.blob(model: nil),
        ])
        let breakdowns = try #require(try fixture.report().report.data.first?.modelBreakdowns)
        #expect(breakdowns.map(\.modelName) == ["fixture-a", "unknown"])
        #expect(breakdowns.map(\.requestCount) == [2, 1])
    }

    @Test
    func `unreadable recognized directory does not disappear from coverage`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob()])
        try fixture.database("healthy", rootIndex: 1, blobs: [Fixture.blob()])
        try fixture.jsonl([Fixture.cacheUsage])
        let root = fixture.context.databaseRoots[0]
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        #expect(report.report.summary?.totalTokens == 187)
    }

    @Test
    func `copied JSONL uses explicit session identity and preserves separate ID-less turns`() throws {
        let fixture = try Fixture()
        let source = try fixture.jsonl([Fixture.cacheUsage, Fixture.cacheUsage])
        try FileManager.default.copyItem(
            at: source,
            to: source.deletingLastPathComponent().appendingPathComponent("copy.jsonl"))
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 360)
        #expect(report.report.data.first?.requestCount == 2)
        let distinct = Fixture.cacheUsage.replacingOccurrences(of: "cache-session", with: "second-session")
        try fixture.jsonl([distinct], session: "second")
        #expect(try fixture.report().report.summary?.totalTokens == 540)
    }

    @Test
    func `repeated known messages merge scalar fields after validating every occurrence`() throws {
        let usage = Fixture.message(4, Fixture.varint(1, 1298) + Fixture.varint(2, 100))
            + Fixture.message(4, Fixture.varint(5, 50))
        let time = Fixture.message(9, Fixture.message(4, Fixture.varint(1, 1_787_832_000)))
            + Fixture.message(9, Fixture.message(4, Fixture.varint(2, 123_000_000)))
        let bytes = Fixture.message(1, usage) + Fixture.message(1, time)
        let turn = try #require(try AntigravityProtoReader.parseTurn(bytes))
        #expect(turn.usage?.modelID == 1298)
        #expect(turn.usage?.newInput == 100)
        #expect(turn.usage?.cacheRead == 50)
        #expect(turn.timestampMs == 1_787_832_000_123)
        let fixture = try Fixture()
        try fixture.database(blobs: [bytes])
        #expect(try fixture.report().report.summary?.totalTokens == 150)
    }

    @Test(arguments: malformedBlobs)
    func `malformed or unsupported event layouts cannot establish coverage`(blob: [UInt8]) async throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob(), blob])
        #expect(try fixture.report().coverage == .partial)
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
    }

    private static var malformedBlobs: [[UInt8]] {
        let valid = Fixture.blob()
        let timestamp = Fixture.message(9, Fixture.message(4, [0x10, 0x80]))
        return [
            Fixture.message(1, [0x22, 0x80]) + valid,
            Fixture.message(1, timestamp) + valid,
            Fixture.message(1, Fixture.message(9, Fixture.message(4, Fixture.varint(2, 1_000_000_000)))) + valid,
            Fixture.message(1, Fixture.message(19, [0xFF])) + valid,
            Fixture.message(1, Fixture.message(4, Fixture.varint(1, UInt64.max))) + valid,
            Fixture.message(1, Fixture.message(4, Fixture.varint(2, 4) + [0x5A, 0x80])),
            Fixture.message(1, Fixture.message(4, [0x08] + Array(repeating: 0xFF, count: 10))),
            Fixture.message(1, Fixture.varint(4, 1)) + valid,
            Fixture.message(1, [0]) + valid,
            Fixture.blob(seconds: nil),
            Fixture.blob(seconds: nil) + Fixture.message(
                1,
                Fixture.message(9, Fixture.message(10, [1, 2, 3, 4, 5, 6, 7, 8]))),
            Fixture.blob(input: UInt64(Int.max)),
        ]
    }

    @Test
    func `present invalid JSONL optional counter makes coverage incomplete`() async throws {
        for key in ["cacheRead", "cacheWrite", "reasoning"] {
            for invalid in [#""invalid""#, "null", "true", "-1", "1.5", "1e300"] {
                let fixture = try Fixture()
                let line = #"{"type":"usage","sessionId":"cache-session","input":10,"output":2,"#
                    + #""timestamp":1787832000250,"\#(key)":\#(invalid)}"#
                try fixture.jsonl([Fixture.cacheUsage, line])
                #expect(try fixture.report().coverage == .partial)
                #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
            }
        }
    }

    @Test(arguments: ["1e300", "1787832000250.5", "true", "null", "-1"])
    func `invalid JSONL timestamps cannot trap or round into event dates`(timestamp: String) async throws {
        let fixture = try Fixture()
        let line = #"{"type":"usage","sessionId":"cache-session","input":10,"output":2,"timestamp":\#(timestamp)}"#
        try fixture.jsonl([line])
        #expect(try fixture.report().coverage == .partial)
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
    }

    @Test
    func `JSONL producer metadata supplies session and model but never event time`() async throws {
        let fixture = try Fixture()
        try fixture.jsonl([
            #"{"type":"session_meta","sessionId":"cache-session","modelId":"fixture-cache","timestamp":1700000000000}"#,
            #"{"type":"usage","sessionId":"cache-session","input":10,"output":2,"#
                + #""timestamp":1787832000250,"modelId":""}"#,
        ])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 12)
        #expect(report.report.data.first?.modelBreakdowns?.first?.modelName == "fixture-cache")
        try fixture.jsonl([
            #"{"type":"session_meta","sessionId":"cache-session","timestamp":1787832000250}"#,
            Fixture.cacheUsage,
        ])
        let sameTimestamp = try fixture.report()
        #expect(sameTimestamp.coverage == .complete)
        #expect(sameTimestamp.report.summary?.totalTokens == 180)
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysTokens == 180)
        try fixture.jsonl([
            #"{"type":"session_meta","sessionId":"cache-session","timestamp":1787832000250}"#,
            #"{"type":"usage","sessionId":"cache-session","input":10,"output":2}"#,
        ])
        #expect(try fixture.report().coverage == .partial)
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
    }

    @Test
    func `declared linked roots overrides and session files retain normal path semantics`() async throws {
        let fixture = try Fixture()
        let original = try fixture.database(blobs: [Fixture.blob()])
        let external = fixture.root.appendingPathComponent("owned-source")
        try FileManager.default.moveItem(at: original.deletingLastPathComponent(), to: external)
        try FileManager.default.createSymbolicLink(
            at: original.deletingLastPathComponent(), withDestinationURL: external)
        #expect(try await fixture.snapshot().last30DaysTokens == 187)
        let linkedFile = fixture.root.appendingPathComponent("owned-session-data")
        try FileManager.default.moveItem(at: external.appendingPathComponent("session-a.db"), to: linkedFile)
        try FileManager.default.createSymbolicLink(
            at: external.appendingPathComponent("session-a.db"), withDestinationURL: linkedFile)
        #expect(try await fixture.snapshot().last30DaysTokens == 187)
        let linkedGemini = fixture.root.appendingPathComponent("linked-gemini")
        try FileManager.default.createSymbolicLink(
            at: linkedGemini, withDestinationURL: fixture.root.appendingPathComponent(".gemini"))
        var linkedEnvironment = fixture.environment
        linkedEnvironment["GEMINI_CLI_HOME"] = linkedGemini.path
        #expect(try await fixture.snapshot(environment: linkedEnvironment).last30DaysTokens == 187)

        let cache = try Fixture()
        let cacheFile = try cache.jsonl([Fixture.cacheUsage])
        let linkedConfig = cache.root.appendingPathComponent("linked-config")
        try FileManager.default.createSymbolicLink(
            at: linkedConfig, withDestinationURL: cache.root.appendingPathComponent(".config/tokscale"))
        let dataFile = cache.root.appendingPathComponent("owned-session-data")
        try FileManager.default.moveItem(at: cacheFile, to: dataFile)
        try FileManager.default.createSymbolicLink(at: cacheFile, withDestinationURL: dataFile)
        var environment = cache.environment
        environment["TOKSCALE_CONFIG_DIR"] = linkedConfig.path
        #expect(try await cache.snapshot(environment: environment).last30DaysTokens == 180)
    }

    @Test
    func `one-shot caller Cocoa and POSIX cancellation errors preserve their original cause`() throws {
        for domain in [NSCocoaErrorDomain, NSPOSIXErrorDomain] {
            let fixture = try Fixture()
            let path = try fixture.jsonl([Fixture.cacheUsage])
            let expected = NSError(domain: domain, code: 9876)
            var checks = 0
            let budget = AntigravityLocalReader.Budget(limits: .init(), cancellation: {
                checks += 1
                if checks == 2 {
                    throw expected
                }
            })
            do {
                _ = try AntigravityLocalReader.readJSONL([path], budget: budget)
                Issue.record("Caller cancellation was swallowed")
            } catch {
                #expect((error as NSError) === expected)
            }
            #expect(checks == 2)
        }
    }

    @Test
    func `empty JSONL requires recognized session metadata to establish empty history`() async throws {
        let fixture = try Fixture()
        try fixture.jsonl([])
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
        try fixture.jsonl([#"{"type":"session_meta","sessionId":"empty","modelId":null,"timestamp":null}"#])
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.daily.isEmpty)
        #expect(snapshot.last30DaysTokens == 0)
    }

    @Test
    func `JSONL output and thinking relationship is unsupported without independent schema evidence`() async throws {
        let fixture = try Fixture()
        // The pinned producer maps outputTokens=5 and thinkingOutputTokens=1 separately but does not prove overlap.
        // Do not manufacture either a 17-token or an 18-token exact total from these named fields.
        let usage = #"{"type":"usage","sessionId":"producer-example","input":10,"output":5,"#
            + #""cacheRead":2,"reasoning":1,"timestamp":1787832000250}"#
        try fixture.jsonl([usage])
        #expect(try fixture.report().coverage == .partial)
        let snapshot = try await fixture.snapshot()
        #expect(!snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysTokens == nil)
    }

    @Test
    func `field 2 root envelope with step table timestamps aggregates complete coverage`() async throws {
        let fixture = try Fixture()
        let stepUUID = "step-abc-123"
        let genBlob = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, model: "gemini-3.7-flash", seconds: nil)
        let stepBlob = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000, nanos: 250_000_000)
        try fixture.database(blobs: [genBlob], stepBlobs: [stepBlob])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.data.first?.date == "2026-08-27")
        #expect(report.report.data.first?.inputTokens == 100)
        #expect(report.report.data.first?.outputTokens == 30)
        #expect(report.report.data.first?.reasoningTokens == 7)
        #expect(report.report.data.first?.modelBreakdowns?.first?.modelName == "gemini-3.7-flash")
        #expect(try await fixture.snapshot().last30DaysTokens == 187)
    }

    @Test
    func `field 2 root envelope with reused step UUID follows stored idx order`() throws {
        let fixture = try Fixture()
        let stepUUID = "reused-step-uuid"
        let first = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let second = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, input: 200, seconds: nil)
        let beforeMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let afterMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        let url = try fixture.database(blobs: [first, second])
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "CREATE TABLE steps (idx INTEGER, metadata BLOB)")
        try Fixture.insertStep(database, row: 20, blob: afterMidnight)
        try Fixture.insertStep(database, row: 10, blob: beforeMidnight)

        let report = try fixture.report()

        #expect(report.coverage == .complete)
        #expect(report.report.data.map(\.date) == ["2026-08-27", "2026-08-28"])
        #expect(report.report.data.map(\.requestCount) == [1, 1])
        #expect(report.report.data.map(\.inputTokens) == [100, 200])
    }

    @Test
    func `step lookup selects the lowest idx even when it was inserted later`() throws {
        let fixture = try Fixture()
        let stepUUID = "extra-step-uuid"
        let turn = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let beforeMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let afterMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        let url = try fixture.database(blobs: [turn])
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "CREATE TABLE steps (idx INTEGER, metadata BLOB)")
        try Fixture.insertStep(database, row: 20, blob: afterMidnight)
        try Fixture.insertStep(database, row: 10, blob: beforeMidnight)

        let report = try fixture.report()

        #expect(report.coverage == .complete)
        #expect(report.report.data.map(\.date) == ["2026-08-27"])
    }

    @Test
    func `duplicate step indices fail closed instead of choosing scan order`() throws {
        let fixture = try Fixture()
        let stepUUID = "duplicate-step-uuid"
        let turn = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let first = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let second = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        let url = try fixture.database(blobs: [turn])
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "CREATE TABLE steps (idx INTEGER, metadata BLOB)")
        try Fixture.insertStep(database, row: 10, blob: first)
        try Fixture.insertStep(database, row: 10, blob: second)

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `missing timestamp at the lowest matching step idx fails closed`() throws {
        let fixture = try Fixture()
        let stepUUID = "missing-lowest-step-uuid"
        let turn = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let missingTimestamp = Fixture.message(12, Array(stepUUID.utf8))
        let laterTimestamp = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        let url = try fixture.database(blobs: [turn])
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "CREATE TABLE steps (idx INTEGER, metadata BLOB)")
        try Fixture.insertStep(database, row: 10, blob: missingTimestamp)
        try Fixture.insertStep(database, row: 20, blob: laterTimestamp)

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `malformed matching step cannot turn one timestamp into shared coverage`() throws {
        let fixture = try Fixture()
        let stepUUID = "malformed-shared-step-uuid"
        let turns = (0..<2).map { _ in Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil) }
        let valid = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let invalid = Fixture.stepMetadataBlob(
            stepUUID: stepUUID,
            seconds: 1_787_875_260,
            nanos: 1_000_000_000)
        try fixture.database(blobs: turns, stepBlobs: [valid, invalid])

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `NULL step occurrence cannot turn one timestamp into shared coverage`() throws {
        let fixture = try Fixture()
        let stepUUID = "null-shared-step-uuid"
        let turns = (0..<2).map { _ in Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil) }
        let valid = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        let url = try fixture.database(blobs: turns)
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "CREATE TABLE steps (idx INTEGER, metadata BLOB)")
        try Fixture.execute(database, "INSERT INTO steps (idx, metadata) VALUES (10, NULL)")
        try Fixture.insertStep(database, row: 20, blob: valid)

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test(arguments: [String?.none, ""])
    func `unidentified step occurrence cannot turn one timestamp into shared coverage`(
        unidentifiedStepUUID: String?) throws
    {
        let fixture = try Fixture()
        let stepUUID = "unidentified-shared-step-uuid"
        let turns = (0..<2).map { _ in Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil) }
        let unidentified = Fixture.stepMetadataBlob(
            stepUUID: unidentifiedStepUUID,
            seconds: 1_787_875_140)
        let valid = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        try fixture.database(blobs: turns, stepBlobs: [unidentified, valid])

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `unidentified timestamp-less step occurrence cannot turn one timestamp into shared coverage`() throws {
        let fixture = try Fixture()
        let stepUUID = "unidentified-timestamp-less-step-uuid"
        let turns = (0..<2).map { _ in Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil) }
        let unidentified = Fixture.varint(99, 1)
        let valid = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        try fixture.database(blobs: turns, stepBlobs: [unidentified, valid])

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `multiple timestamps cannot be guessed across more reused turns`() throws {
        let fixture = try Fixture()
        let stepUUID = "ambiguous-reused-step-uuid"
        let turns = (0..<3).map { _ in Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil) }
        let first = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let second = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        try fixture.database(blobs: turns, stepBlobs: [first, second])

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `embedded reused step occurrence keeps later pending timestamp aligned`() throws {
        let fixture = try Fixture()
        let stepUUID = "mixed-timestamp-step-uuid"
        let first = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: 1_787_875_140)
        let second = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, input: 200, seconds: nil)
        let beforeMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let afterMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        try fixture.database(blobs: [first, second], stepBlobs: [beforeMidnight, afterMidnight])

        let report = try fixture.report()

        #expect(report.coverage == .complete)
        #expect(report.report.data.map(\.date) == ["2026-08-27", "2026-08-28"])
        #expect(report.report.data.map(\.inputTokens) == [100, 200])
    }

    @Test
    func `recovered rows retain generation order beside embedded rows`() throws {
        let fixture = try Fixture()
        let response = "shared-order-response"
        let recovered = Fixture.blobWithRootEnvelope(
            stepUUID: "recovered-step",
            response: response,
            seconds: nil)
        let embedded = Fixture.blobWithRootEnvelope(
            stepUUID: "embedded-step",
            input: 200,
            response: response,
            seconds: 1_787_875_140)
        let step = Fixture.stepMetadataBlob(stepUUID: "recovered-step", seconds: 1_787_875_260, nanos: 0)
        let url = try fixture.database(blobs: [recovered, embedded], stepBlobs: [step])
        let budget = AntigravityLocalReader.Budget(limits: .init(), cancellation: {})

        let source = try AntigravityLocalReader.readDatabases([url], budget: budget)
        let report = try fixture.report()

        #expect(source.isComplete)
        #expect(source.events.map(\.row) == [0, 1])
        #expect(source.events.map(\.turn.timestampMs) == [1_787_875_260_000, 1_787_875_140_250])
        #expect(report.coverage == .partial)
        #expect(report.report.data.map(\.date) == ["2026-08-28"])
        #expect(report.report.data.map(\.inputTokens) == [100])
    }

    @Test
    func `unparseable generation occurrence cannot shift a later reused step timestamp`() throws {
        let fixture = try Fixture()
        let stepUUID = "unparseable-generation-step-uuid"
        let invalidChat = Fixture.message(4, Fixture.varint(2, UInt64.max))
        let malformed = Fixture.message(4, Array(stepUUID.utf8)) + Fixture.message(1, invalidChat)
        let validPending = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, input: 200, seconds: nil)
        let beforeMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_140)
        let afterMidnight = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        try fixture.database(
            blobs: [malformed, validPending],
            stepBlobs: [beforeMidnight, afterMidnight])

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `unparseable step occurrence cannot shift later timestamps`() throws {
        let fixture = try Fixture()
        let stepUUID = "unparseable-step-occurrence-uuid"
        let turns = (0..<2).map { _ in Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil) }
        let malformed = Fixture.message(12, Array(stepUUID.utf8)) + [0x0A, 0x80]
        let valid = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_875_260)
        try fixture.database(blobs: turns, stepBlobs: [malformed, valid])

        let report = try fixture.report()

        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
    }

    @Test
    func `field 2 root envelope with multi-turn steps sharing step timestamp aggregates complete coverage`() throws {
        let fixture = try Fixture()
        let stepUUID = "shared-step-uuid"
        let turn1 = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let turn2 = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let turn3 = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let stepBlob = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000)
        try fixture.database(blobs: [turn1, turn2, turn3], stepBlobs: [stepBlob])

        let report = try fixture.report()

        #expect(report.coverage == .complete)
        #expect(report.report.data.first?.requestCount == 3)
        #expect(report.report.data.first?.date == "2026-08-27")
    }

    @Test
    func `field 2 root envelope with embedded timestamp in field 9 aggregates complete coverage`() async throws {
        let fixture = try Fixture()
        let genBlob = Fixture.blobWithRootEnvelope(
            stepUUID: "step-embedded",
            model: "claude-opus-4-6-thinking",
            seconds: 1_787_832_000)
        try fixture.database(blobs: [genBlob])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.data.first?.date == "2026-08-27")
        #expect(report.report.data.first?.modelBreakdowns?.first?.modelName == "claude-opus-4-6-thinking")
        #expect(try await fixture.snapshot().last30DaysTokens == 187)
    }

    @Test
    func `field 2 root envelope without timestamp in either gen_metadata or steps fails closed with partial coverage`()
        async throws
    {
        let fixture = try Fixture()
        let genBlob = Fixture.blobWithRootEnvelope(stepUUID: "missing-step-uuid", seconds: nil)
        try fixture.database(blobs: [genBlob])
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        let snapshot = try await fixture.snapshot()
        #expect(!snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysTokens == nil)
    }
}

extension AntigravityLocalReaderTests {
    @Test
    func `recorded Claude effort variants fall back to base prices without changing model names`() async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(#"""
        {"anthropic":{"id":"anthropic","name":"Anthropic","models":{
            "claude-sonnet-5-5":{"id":"claude-sonnet-5-5","cost":{"input":2,"output":10,"cache_read":0.1}},
            "claude-opus-5-5":{"id":"claude-opus-5-5","cost":{"input":4,"output":20,"cache_read":0.2}}
        }}}
        """#, in: fixture)
        try fixture.database(blobs: [
            Fixture.blob(model: "claude-sonnet-5-5-medium"),
            Fixture.blob(model: "claude-sonnet-5-5-high"),
            Fixture.blob(model: "claude-opus-5-5-high"),
            Fixture.blob(model: "claude-opus-5-5-unknown"),
        ])

        let snapshot = try await fixture.snapshot()
        let rows = try #require(snapshot.daily.first?.modelBreakdowns)
        let sonnet = 100 * 2e-6 + 50 * 0.1e-6 + 37 * 10e-6
        for (model, expected) in [
            ("claude-sonnet-5-5-medium", sonnet),
            ("claude-sonnet-5-5-high", sonnet),
            ("claude-opus-5-5-high", 2 * sonnet),
        ] {
            let cost = rows.first { $0.modelName == model }?.costUSD
            #expect(abs((cost ?? .nan) - expected) < 1e-9)
        }
        #expect(rows.filter { $0.costUSD == nil }.map(\.modelName) == ["claude-opus-5-5-unknown"])
    }

    @Test
    func `exact Claude effort price wins over the base price`() async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(#"""
        {"anthropic":{"id":"anthropic","name":"Anthropic","models":{
            "claude-opus-5-5":{"id":"claude-opus-5-5","cost":{"input":4,"output":20}},
            "claude-opus-5-5-high":{"id":"claude-opus-5-5-high","cost":{"input":1,"output":2}}
        }}}
        """#, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: "claude-opus-5-5-high", cacheRead: 0)])
        let snapshot = try await fixture.snapshot()
        #expect(abs((snapshot.last30DaysCostUSD ?? .nan) - 174e-6) < 1e-9)
    }

    @Test(arguments: ["claude-opus-5-6-medium", "claude-opus-5-6-high", "Claude-Opus-5-6-Low"])
    func `every Claude effort level uses the base model price`(model: String) {
        #expect(AntigravityLocalReader.pricingBaseModelID(for: model)?.lowercased() == "claude-opus-5-6")
    }

    @Test(arguments: ["gemini-fixture-a-tiered-high", "gemini-fixture-a-high", "gpt-oss-120b-high", "-medium"])
    func `effort suffixes stay unpriced outside Claude`(model: String) {
        #expect(AntigravityLocalReader.pricingBaseModelID(for: model) == nil)
    }

    @Test
    func `gemini pro product aliases price from the catalogued preview model`() async throws {
        let fixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-3.1-pro-preview": {
                        "id": "gemini-3.1-pro-preview",
                        "cost": {"input": 1, "output": 2, "cache_read": 0.2}
                    }
                }
            }
        }
        """#.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))
        try fixture.database(blobs: [Fixture.blob(model: "gemini-pro-default")])

        let snapshot = try await fixture.snapshot()
        let expected = 100e-6 + 50 * 0.2e-6 + 37 * 2e-6
        #expect(abs((snapshot.last30DaysCostUSD ?? .nan) - expected) < 1e-9)
        // The recorded alias keeps its own identity in the breakdown; only pricing resolves.
        #expect(snapshot.daily.first?.modelBreakdowns?.first?.modelName == "gemini-pro-default")

        for alias in [
            "gemini-pro-default",
            "gemini-pro-agent",
            "gemini-3.1-pro",
            "gemini-3.1-pro-high",
            "gemini-3.1-pro-thinking",
        ] {
            #expect(AntigravityLocalReader.pricingBaseModelID(for: alias) == "gemini-3.1-pro-preview")
        }
        #expect(AntigravityLocalReader.pricingBaseModelID(for: "Gemini-Pro-Default") == "gemini-3.1-pro-preview")
    }

    @Test
    func `model enum ID in usage field 1 does not count as input tokens`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(modelID: 1318, input: 40, output: 0, cacheRead: 0, reasoning: 0),
        ])
        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.report.data.first?.inputTokens == 40)
        #expect(report.report.data.first?.totalTokens == 40)

        // A row whose usage carries nothing but the model enum ID still parses as one valid,
        // fully zero-token event instead of being treated as malformed or excluded.
        let zeroFixture = try Fixture()
        try zeroFixture.database(blobs: [
            Fixture.blob(modelID: 1318, input: 0, output: 0, cacheRead: 0, reasoning: 0),
        ])
        let zeroReport = try zeroFixture.report()
        #expect(zeroReport.coverage == .complete)
        #expect(zeroReport.report.data.first?.inputTokens == 0)
        #expect(zeroReport.report.data.first?.totalTokens == 0)
        #expect(zeroReport.report.data.first?.requestCount == 1)
    }

    @Test
    func `zero token request without a model counts but adds no unknown row`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(model: nil, label: nil, input: 0, output: 0, cacheRead: 0, reasoning: 0),
        ])
        let result = try fixture.report()
        let entry = try #require(result.report.data.first)
        #expect(result.coverage == .complete)
        #expect(entry.requestCount == 1)
        #expect(entry.totalTokens == 0)
        #expect(entry.modelBreakdowns?.isEmpty == true)
        #expect(entry.costUSD == nil)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 0)
    }

    @Test
    func `zero token request with a named unpriced model keeps its row`() async throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [
            Fixture.blob(model: "fixture-unpriced", label: nil, input: 0, output: 0, cacheRead: 0, reasoning: 0),
        ])
        let snapshot = try await fixture.snapshot()
        let entry = try #require(snapshot.daily.first)
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(entry.requestCount == 1)
        #expect(entry.totalTokens == 0)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["fixture-unpriced"])
        #expect(entry.costUSD == nil)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 0)
    }

    @Test(arguments: [false, true])
    func `zero token request without a model folds into a named day in either order`(zeroFirst: Bool) throws {
        let fixture = try Fixture()
        let named = Fixture.blob(model: "fixture-model-a", label: nil)
        let zero = Fixture.blob(model: nil, label: nil, input: 0, output: 0, cacheRead: 0, reasoning: 0)
        try fixture.database(blobs: zeroFirst ? [zero, named] : [named, zero])
        let result = try fixture.report()
        let entry = try #require(result.report.data.first)
        #expect(result.coverage == .complete)
        #expect(entry.requestCount == 2)
        #expect(entry.totalTokens == 187)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["fixture-model-a"])
        #expect(entry.modelBreakdowns?.first?.requestCount == 1)
        #expect(entry.modelBreakdowns?.first?.totalTokens == 187)
    }

    @Test
    func `zero token request without a model costs nothing when pricing is present`() async throws {
        let fixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-fixture-a": {
                        "id": "gemini-fixture-a",
                        "cost": {"input": 1, "output": 2, "cache_read": 0.2}
                    }
                }
            }
        }
        """#.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))
        try fixture.database(blobs: [
            Fixture.blob(model: "gemini-fixture-a", label: nil),
            Fixture.blob(model: nil, label: nil, input: 0, output: 0, cacheRead: 0, reasoning: 0),
            // The previous day holds only the zero token request, so its entry has no breakdown at all.
            Fixture.blob(
                model: nil,
                label: nil,
                input: 0,
                output: 0,
                cacheRead: 0,
                reasoning: 0,
                seconds: 1_787_745_600),
        ])

        let snapshot = try await fixture.snapshot()
        let expected = 100e-6 + 50 * 0.2e-6 + 37 * 2e-6
        let entry = try #require(snapshot.daily.first { $0.date == "2026-08-27" })
        #expect(entry.requestCount == 2)
        #expect(abs((entry.costUSD ?? .nan) - expected) < 1e-9)
        #expect(entry.unpricedRequestCount == 0)
        #expect(entry.estimatedRequestCount == 2)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["gemini-fixture-a"])
        let zeroDay = try #require(snapshot.daily.first { $0.date == "2026-08-26" })
        #expect(zeroDay.requestCount == 1)
        #expect(zeroDay.costUSD == 0)
        #expect(zeroDay.unpricedRequestCount == 0)
        #expect(zeroDay.estimatedRequestCount == 1)
        #expect(zeroDay.modelBreakdowns?.isEmpty == true)
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.summary(forLastDays: 30, calendar: Fixture.calendar).coverage
            == CostUsageCoverageCounts(estimated: 3))
    }

    @Test
    func `gpt oss medium prices at the Google Vertex list price`() async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(Self.vertexCatalog, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: "gpt-oss-120b-medium", label: nil)])

        let snapshot = try await fixture.snapshot()
        // Input 100 and cache read 50 both bill at the input rate because the entry has no cache read rate.
        let expected = 100 * 0.09e-6 + 50 * 0.09e-6 + 37 * 0.36e-6
        let entry = try #require(snapshot.daily.first)
        #expect(abs((entry.costUSD ?? .nan) - expected) < 1e-12)
        #expect(entry.unpricedRequestCount == 0)
        #expect(entry.estimatedRequestCount == 1)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["gpt-oss-120b-medium"])
        let breakdownCost = try #require(entry.modelBreakdowns?.first?.costUSD)
        #expect(abs(breakdownCost - expected) < 1e-12)
    }

    @Test
    func `gpt oss medium stays unpriced without the Google Vertex entry`() async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(Self.resellerCatalog, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: "gpt-oss-120b-medium", label: nil)])

        let snapshot = try await fixture.snapshot()
        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == nil)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 0)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["gpt-oss-120b-medium"])
    }

    @Test(arguments: ["gpt-oss-120b", "gpt-oss-120b-high", "gpt-oss-120b-medium-thinking"])
    func `other gpt oss names do not get the Google Vertex price`(model: String) async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(Self.vertexCatalog, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: model, label: nil)])

        let snapshot = try await fixture.snapshot()
        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == nil)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 0)
        #expect(entry.modelBreakdowns?.map(\.modelName) == [model])
    }

    private static let vertexCatalog = #"""
    {
        "google-vertex": {
            "id": "google-vertex",
            "name": "Vertex",
            "models": {
                "openai/gpt-oss-120b-maas": {
                    "id": "openai/gpt-oss-120b-maas",
                    "cost": {"input": 0.09, "output": 0.36}
                }
            }
        }
    }
    """#

    private static let resellerCatalog = #"""
    {
        "fixture-reseller": {
            "id": "fixture-reseller",
            "name": "Fixture Reseller",
            "models": {
                "gpt-oss-120b": {
                    "id": "gpt-oss-120b",
                    "cost": {"input": 5, "output": 6}
                }
            }
        }
    }
    """#

    private static func saveCatalog(_ json: String, in fixture: Fixture) throws {
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(json.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))
    }

    @Test
    func `usage field 9 is reasoning and field 10 is visible output`() throws {
        let usage = Fixture.varint(2, 10) + Fixture.varint(9, 5) + Fixture.varint(10, 3)
        let chat = Fixture.message(4, usage)
            + Fixture.message(9, Fixture.message(4, Fixture.varint(1, 1_787_832_000)))
        let bytes = Fixture.message(1, chat)
        let turn = try #require(try AntigravityProtoReader.parseTurn(bytes))
        #expect(turn.usage?.reasoning == 5)
        #expect(turn.usage?.output == 3)
    }

    @Test
    func `safety routed Gemini Flash turns price from the base Flash model`() async throws {
        let fixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-3.7-flash": {
                        "id": "gemini-3.7-flash",
                        "cost": {"input": 1, "output": 2, "cache_read": 0.2}
                    }
                }
            }
        }
        """#.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))
        try fixture.database(blobs: [Fixture.blob(model: "gemini-3.7-flash-safety-le")])

        let snapshot = try await fixture.snapshot()
        let expected = 100e-6 + 50 * 0.2e-6 + 37 * 2e-6
        #expect(abs((snapshot.last30DaysCostUSD ?? .nan) - expected) < 1e-9)
        // The recorded model name stays exactly as observed; only pricing resolves through the alias.
        #expect(snapshot.daily.first?.modelBreakdowns?.first?.modelName == "gemini-3.7-flash-safety-le")

        #expect(AntigravityLocalReader.pricingBaseModelID(for: "gemini-3.7-flash-safety-le")
            == "gemini-3.7-flash")
    }

    @Test
    func `gemini 4 helium prices at the Google gemini helium catalog entry`() async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(Self.heliumCatalog, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: "gemini-4-helium", label: nil)])

        let snapshot = try await fixture.snapshot()
        let expected = 100 * 1.5e-6 + 50 * 0.075e-6 + 37 * 7.5e-6
        let entry = try #require(snapshot.daily.first)
        #expect(abs((entry.costUSD ?? .nan) - expected) < 1e-12)
        #expect(entry.unpricedRequestCount == 0)
        #expect(entry.estimatedRequestCount == 1)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["gemini-4-helium"])
        let breakdownCost = try #require(entry.modelBreakdowns?.first?.costUSD)
        #expect(abs(breakdownCost - expected) < 1e-12)
        #expect(AntigravityLocalReader.pricingBaseModelID(for: "gemini-4-helium") == nil)
    }

    @Test
    func `gemini 4 helium stays unpriced with only a reseller entry`() async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(Self.heliumResellerCatalog, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: "gemini-4-helium", label: nil)])

        let snapshot = try await fixture.snapshot()
        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == nil)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 0)
        #expect(entry.modelBreakdowns?.map(\.modelName) == ["gemini-4-helium"])
    }

    @Test(arguments: ["gemini-4-helium-tiered", "gemini-4-helium-low", "gemini-helium-tiered-xhigh"])
    func `other gemini 4 helium names do not get the Google gemini helium price`(model: String) async throws {
        let fixture = try Fixture()
        try Self.saveCatalog(Self.heliumCatalog, in: fixture)
        try fixture.database(blobs: [Fixture.blob(model: model, label: nil)])

        let snapshot = try await fixture.snapshot()
        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == nil)
        #expect(entry.unpricedRequestCount == 1)
        #expect(entry.estimatedRequestCount == 0)
        #expect(entry.modelBreakdowns?.map(\.modelName) == [model])
    }

    private static let heliumCatalog = #"""
    {
        "google": {
            "id": "google",
            "name": "Google",
            "models": {
                "gemini-helium": {
                    "id": "gemini-helium",
                    "cost": {"input": 1.5, "output": 7.5, "cache_read": 0.075}
                }
            }
        }
    }
    """#

    private static let heliumResellerCatalog = #"""
    {
        "fixture-reseller": {
            "id": "fixture-reseller",
            "name": "Fixture Reseller",
            "models": {
                "google/gemini-4-helium": {
                    "id": "google/gemini-4-helium",
                    "cost": {"input": 5, "output": 6}
                }
            }
        }
    }
    """#
}
