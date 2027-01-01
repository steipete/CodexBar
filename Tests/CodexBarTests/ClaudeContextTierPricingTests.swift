import Foundation
import Testing
@testable import CodexBarCore

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

/// Claude Haiku 5.5 costs five times as much above 100K tokens. models.dev lists that price only as a context tier.
@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct ClaudeContextTierPricingTests {
    private static let model = "claude-haiku-5-5"
    private static let tier = #"{"input":0.5,"output":2.5,"cache_read":0.05,"cache_write":0.625,"#
        + #""tier":{"type":"context","size":100000}}"#
    /// 150,000 input and 1,000 output tokens at the higher rates, and at the base rates.
    private static let longCost = 0.0775
    private static let baseCost = 0.0155

    // MARK: The rule

    @Test(arguments: [(99999, 0), (100_000, 0), (100_001, 0), (2000, 98000), (2000, 98001)])
    func `the higher rates start above the tier size`(input: Int, cacheRead: Int) throws {
        let catalog = try Self.catalog().withClaudeContextTiers()
        let pricing = try #require(catalog.pricing(providerID: "anthropic", modelID: Self.model)?.pricing)
        #expect(pricing.thresholdTokens == 100_000)
        let cost = try #require(CostUsagePricing.claudeCostUSD(
            model: Self.model,
            inputTokens: input,
            cacheReadInputTokens: cacheRead,
            cacheCreationInputTokens: 0,
            outputTokens: 1000,
            modelsDevCatalog: catalog))
        let base = Double(input) * 0.1e-6 + Double(cacheRead) * 0.01e-6 + 1000 * 0.5e-6
        #expect(abs(cost - (input + cacheRead > 100_000 ? base * 5 : base)) < 1e-12)
    }

    @Test
    func `cache writes of both durations use the higher rates`() throws {
        let cost = try #require(CostUsagePricing.claudeCostUSD(
            model: Self.model,
            inputTokens: 2000,
            cacheReadInputTokens: 90000,
            cacheCreationInputTokens: 10000,
            cacheCreationInputTokens1h: 4000,
            outputTokens: 1000,
            modelsDevCatalog: Self.catalog().withClaudeContextTiers()))
        let expected = 2000 * 0.5e-6 + 90000 * 0.05e-6 + 6000 * 0.625e-6 + 4000 * 1e-6 + 1000 * 2.5e-6
        #expect(abs(cost - expected) < 1e-12)
    }

    @Test(arguments: [
        [],
        [Self.tier, Self.tier.replacingOccurrences(of: "100000", with: "256000")],
        [Self.tier.replacingOccurrences(of: "context", with: "fixture")],
        [Self.tier.replacingOccurrences(of: "100000", with: "0")],
    ])
    func `other tier lists stay as they are`(tiers: [String]) throws {
        let catalog = try Self.catalog(tiers: tiers)
        #expect(catalog.withClaudeContextTiers() == catalog)
    }

    @Test
    func `other models and an existing long context price stay as they are`() throws {
        let other = try Self.catalog(model: "glm-5")
        #expect(other.withClaudeContextTiers() == other)
        let listed = try Self.catalog(extra: #","context_over_200k":{"input":7,"output":11}"#)
        #expect(listed.withClaudeContextTiers() == listed)
    }

    // MARK: Every place that prices Claude usage

    @Test(arguments: [UsageProvider.claude, .vertexai])
    func `Claude logs use the higher rates and replace a report saved without them`(provider: UsageProvider) throws {
        let (env, day) = try Self.environment()
        defer { env.cleanup() }
        _ = try env.writeClaudeProjectFile(relativePath: "project/session.jsonl", contents: env.jsonl([[
            "type": "assistant", "timestamp": env.isoString(for: day), "requestId": "request", "sessionId": "session",
            "message": [
                "id": provider == .vertexai ? "msg_vrtx_1" : "msg_1", "model": Self.model,
                "usage": ["input_tokens": 150_000, "output_tokens": 1000],
            ],
        ]]))
        var options = CostUsageScanner.Options(
            claudeProjectsRoots: [env.claudeProjectsRoot], cacheRoot: env.cacheRoot)
        options.claudeLogProviderFilter = provider == .vertexai ? .vertexAIOnly : .excludeVertexAI
        options.refreshMinIntervalSeconds = 0
        func scan() -> CostUsageDailyReport {
            CostUsageScanner.loadDailyReport(provider: provider, since: day, until: day, now: day, options: options)
        }
        try Self.expectLongCost(scan())

        // 0.88.3 saved its report as version 14, with the base rates.
        let memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(
            cacheFileURL: CostUsageClaudeCacheIO.cacheFileURL(provider: provider, cacheRoot: env.cacheRoot))
        var memo = try claudeMemoObjectForTesting(at: memoURL)
        memo["reportSemanticsVersion"] = 14
        memo["report"] = [
            "type": "codexbar-claude-report-memo", "data": [], "summary": ["totalCostUSD": Self.baseCost],
        ]
        try JSONSerialization.data(withJSONObject: memo).write(to: memoURL)
        CostUsageScanner.evictClaudeReportMemoForTesting(provider: provider, cacheRoot: env.cacheRoot)
        let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
        try Self.expectLongCost(CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) { scan() })
        #expect(recorder.snapshot().transcriptParses == 0)
    }

    @Test
    func `Codex workspaces use the higher rates for routed Claude sessions and refresh saved snapshots`() throws {
        let (env, day) = try Self.environment(provider: "opencode")
        defer { env.cleanup() }
        try Self.writeRoutedSession(env: env, day: day)
        let options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot, cacheRoot: env.cacheRoot, forceRescan: true)
        func workspaceCost() throws -> Double {
            try #require(CodexLocalProjectUsageIndexer.loadSnapshot(
                now: day, historyDays: 1, forceRefresh: false, options: .init(scannerOptions: options))
                .projects.first?.estimatedCostUSD)
        }
        #expect(try abs(workspaceCost() - Self.longCost) < 1e-9)
        #expect(try abs(#require(CodexLocalProjectUsageIndexer.buildSnapshotFromCostCache(
            now: day, historyDays: 1, since: day, until: day, options: options)
            .projects.first?.estimatedCostUSD) - Self.longCost) < 1e-9)

        // Without request rows only day totals are left, which say nothing about the size of one request.
        var cache = CostUsageStoreAccess.readWithoutTokenSnapshots(
            cacheRoot: env.cacheRoot, home: env.codexStoreHome, calendar: options.calendar)
        for path in cache.files.keys {
            cache.files[path]?.codexRequests = nil
            cache.files[path]?.codexCostNanos = nil
        }
        let sidecar = CodexWorkspaceUsageSidecar(cacheRoot: env.cacheRoot.appendingPathComponent("day-totals"))
        try sidecar.synchronizeSources(cache: cache, catalog: .empty)
        cache = try sidecar.usageCache(roots: cache.roots ?? [:])
        #expect(try abs(#require(CodexLocalProjectUsageIndexer.buildSnapshotFromCostCache(
            now: day, historyDays: 1, since: day, until: day, options: options, cacheOverride: cache)
            .projects.first?.estimatedCostUSD) - Self.baseCost) < 1e-9)

        let dearer = try Self.catalog(
            provider: "opencode", tiers: [Self.tier.replacingOccurrences(of: "2.5", with: "3.5")])
        #expect(ModelsDevCache.save(catalog: dearer, fetchedAt: day, cacheRoot: env.cacheRoot))
        #expect(try abs(workspaceCost() - (Self.longCost + 0.001)) < 1e-9)
    }

    @Test
    func `a workspace view saved at base rates reprices without importing its sessions again`() async throws {
        let (env, day) = try Self.environment(provider: "opencode")
        defer { env.cleanup() }
        try Self.writeRoutedSession(env: env, day: day)
        let options = CodexLocalProjectUsageIndexer.Options(scannerOptions: .init(
            codexSessionsRoot: env.codexSessionsRoot, cacheRoot: env.cacheRoot))
        func cached(_ historyDays: Int) throws -> CodexLocalProjectUsageSnapshot {
            try #require(CodexLocalProjectUsageIndexer.cachedSnapshot(
                now: day, historyDays: historyDays, options: options))
        }
        func load(_ historyDays: Int) throws -> CodexLocalProjectUsageSnapshot {
            try CodexLocalProjectUsageIndexer.loadSnapshot(now: day, historyDays: historyDays, options: options)
        }
        func expectCost(_ snapshot: CodexLocalProjectUsageSnapshot, _ expected: Double) throws {
            #expect(try abs(#require(snapshot.projects.first?.estimatedCostUSD) - expected) < 1e-9)
        }

        // Before this rule, neither the costs nor the key knew the tier, like a price list without one.
        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(provider: "opencode", tiers: []), fetchedAt: day, cacheRoot: env.cacheRoot))
        for historyDays in [1, 7] {
            try expectCost(load(historyDays), Self.baseCost)
            #expect(try !cached(historyDays).isOutdated)
        }
        var connection: OpaquePointer?
        let url = env.cacheRoot.appendingPathComponent("local-usage/codex-workspaces-v1.sqlite")
        try #require(sqlite3_open(url.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        let database = try #require(connection)
        #expect(try CostUsageStore.scalarInt(database, "SELECT COUNT(*) FROM usage_events") == 1)
        try CostUsageStore.execute(database, """
        CREATE TABLE imports (path TEXT);
        CREATE TRIGGER inserted AFTER INSERT ON usage_events BEGIN INSERT INTO imports VALUES (NEW.rollout_path); END;
        CREATE TRIGGER deleted AFTER DELETE ON usage_events BEGIN INSERT INTO imports VALUES (OLD.rollout_path); END;
        """)

        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(provider: "opencode"), fetchedAt: day, cacheRoot: env.cacheRoot))
        // Repricing one history range must not make the other one look current.
        for historyDays in [1, 7] {
            let outdated = try cached(historyDays)
            #expect(outdated.isOutdated)
            try expectCost(outdated, Self.baseCost)
            try expectCost(load(historyDays), Self.longCost)
            let current = try cached(historyDays)
            #expect(!current.isOutdated)
            try expectCost(current, Self.longCost)
        }
        #expect(try CostUsageStore.scalarInt(database, "SELECT COUNT(*) FROM imports") == 0)
        // Hiding personal information empties the roots, which are part of the revision.
        let hidden = try #require(await CostUsageFetcher.loadCachedCodexLocalProjectUsageSnapshot(
            now: day, historyDays: 1, hidePersonalInfo: true, scannerOptions: options.scannerOptions))
        #expect(hidden.rootsFingerprint.isEmpty && !hidden.isOutdated)

        // A missing price list is no reason to replace known costs.
        try FileManager.default.removeItem(at: ModelsDevCache.cacheFileURL(cacheRoot: env.cacheRoot))
        #expect(try !cached(1).isOutdated)
    }

    @Test
    func `Pi sessions use the higher rates and reprice when the tier changes`() throws {
        let (env, day) = try Self.environment()
        defer { env.cleanup() }
        _ = try env.writePiSessionFile(relativePath: "session.jsonl", contents: env.jsonl([[
            "type": "message", "timestamp": env.isoString(for: day),
            "message": [
                "role": "assistant", "provider": "anthropic", "model": Self.model,
                "usage": ["input": 150_000, "output": 1000, "totalTokens": 151_000],
            ],
        ]]))
        func scan() throws -> CostUsageDailyReport {
            try PiSessionCostScanner.loadDailyReportResultCancellable(
                provider: .pi,
                since: day,
                until: day,
                now: day,
                options: .init(
                    piSessionsRoot: env.piSessionsRoot, cacheRoot: env.cacheRoot, refreshMinIntervalSeconds: 3600),
                checkCancellation: nil).report
        }
        try Self.expectLongCost(scan())

        let dearer = try Self.catalog(tiers: [Self.tier.replacingOccurrences(of: "2.5", with: "3.5")])
        #expect(ModelsDevCache.save(catalog: dearer, fetchedAt: day, cacheRoot: env.cacheRoot))
        #expect(try abs(#require(scan().summary?.totalCostUSD) - (Self.longCost + 0.001)) < 1e-9)
    }

    @Test
    func `Antigravity history uses the higher rates and loads no prices without history`() throws {
        let fixture = try AntigravityLocalFixture()
        let pricingRoot = fixture.root.appendingPathComponent("pricing")
        #expect(try ModelsDevCache.save(catalog: Self.catalog(), cacheRoot: pricingRoot))
        let reads = ModelsDevCache.MetadataReadRecorder()
        _ = try ModelsDevCache.withMetadataReadRecorderForTesting(reads) {
            try AntigravityLocalReader.makeDailyReportWithStatus(
                context: fixture.context, estimateCost: true, pricingCacheRoot: pricingRoot)
        }
        #expect(reads.snapshot() == 0)
        try fixture.database("session", blobs: [
            AntigravityLocalFixture.blob(model: Self.model, input: 150_000, output: 1000, cacheRead: 0, reasoning: 0),
        ])
        try Self.expectLongCost(AntigravityLocalReader.makeDailyReportWithStatus(
            context: fixture.context, estimateCost: true, pricingCacheRoot: pricingRoot).report)
    }

    @Test
    func `OpenCodex entries use the higher rates`() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let snapshot = try OpenCodexUsageAggregator.snapshot(
            entries: [OpenCodexUsageEntry(
                requestID: "request",
                timestamp: now,
                provider: "anthropic",
                model: Self.model,
                usageStatus: .reported,
                usage: OpenCodexTokenUsage(inputTokens: 150_000, outputTokens: 1000, totalTokens: 151_000),
                totalTokens: 151_000)],
            now: now,
            historyDays: 1,
            calendar: .current,
            modelsDevCatalog: Self.catalog(),
            customPricingOverlay: .empty)
        #expect(try abs(#require(snapshot.last30DaysCostUSD) - Self.longCost) < 1e-9)
    }

    #if os(macOS)
    @Test(arguments: [(nil, Self.longCost), (2.0, 0.02)] as [(Double?, Double)])
    func `Cursor estimates use the higher rates and keep recorded prices`(cents: Double?, expected: Double) throws {
        let (env, _) = try Self.environment()
        defer { env.cleanup() }
        let recorded = cents.map { #","totalCents":\#($0)"# } ?? ""
        let event = try JSONDecoder().decode(CursorUsageEvent.self, from: Data("""
        {"timestamp":"1787011200000","model":"\(Self.model)",
         "tokenUsage":{"inputTokens":150000,"outputTokens":1000\(recorded)}}
        """.utf8))
        let report = CursorUsageEventsFetcher.makeDailyReport(from: [event], cacheRoot: env.cacheRoot)
        #expect(try abs(#require(report.data.first?.costUSD) - expected) < 1e-9)
    }
    #endif

    // MARK: Fixtures

    private static func environment(
        provider: String = "anthropic") throws -> (CostUsageTestEnvironment, Date)
    {
        let env = try CostUsageTestEnvironment()
        let day = try env.makeLocalNoon(year: 2026, month: 12, day: 20)
        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(provider: provider),
            fetchedAt: day,
            cacheRoot: env.cacheRoot))
        return (env, day)
    }

    private static func writeRoutedSession(env: CostUsageTestEnvironment, day: Date) throws {
        let timestamp = env.isoString(for: day)
        _ = try env.writeCodexSessionFile(day: day, filename: "session.jsonl", contents: env.jsonl([
            ["type": "session_meta", "timestamp": timestamp, "payload": ["id": "session", "cwd": "/fixture"]],
            ["type": "turn_context", "timestamp": timestamp, "payload": ["model": "opencode/\(Self.model)"]],
            ["type": "event_msg", "timestamp": timestamp, "payload": [
                "type": "token_count",
                "info": ["last_token_usage": ["input_tokens": 150_000, "output_tokens": 1000]],
            ]],
        ]))
    }

    private static func expectLongCost(_ report: CostUsageDailyReport) throws {
        let cost = try #require(report.summary?.totalCostUSD)
        #expect(abs(cost - Self.longCost) < 1e-9)
        #expect(abs(cost - Self.baseCost) > 0.05)
    }

    private static func catalog(
        provider: String = "anthropic",
        model: String = Self.model,
        tiers: [String] = [Self.tier],
        extra: String = "") throws -> ModelsDevCatalog
    {
        try JSONDecoder().decode(ModelsDevCatalog.self, from: Data("""
        {"\(provider)":{"id":"\(provider)","models":{"\(model)":{"id":"\(model)","cost":{
          "input":0.1,"output":0.5,"cache_read":0.01,"cache_write":0.125\(extra),
          "tiers":[\(tiers.joined(separator: ","))]
        }}}}}
        """.utf8))
    }
}
