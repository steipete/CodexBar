import CryptoKit
import Foundation
import Testing
@testable import CodexBarCore

// swiftlint:disable file_length
// swiftlint:disable type_body_length
struct CostUsageScannerBreakdownTests {
    typealias Usage = (input: Int, cached: Int, output: Int)

    private func options(env: CostUsageTestEnvironment) -> CostUsageScanner.Options {
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0
        return options
    }

    private func dailyReport(day: Date, options: CostUsageScanner.Options) -> CostUsageDailyReport {
        CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
    }

    private func codexTurnContext(timestamp: String, model: String) -> [String: Any] {
        [
            "type": "turn_context",
            "timestamp": timestamp,
            "payload": [
                "model": model,
            ],
        ]
    }

    private func codexSessionMeta(
        timestamp: String? = nil,
        id: String,
        cwd: String? = nil,
        forkedFromID: String? = nil,
        forkTimestamp: String? = nil) -> [String: Any]
    {
        var payload: [String: Any] = ["id": id]
        payload["cwd"] = cwd
        payload["forked_from_id"] = forkedFromID
        payload["timestamp"] = forkTimestamp
        var event: [String: Any] = ["type": "session_meta", "payload": payload]
        event["timestamp"] = timestamp
        return event
    }

    private struct SessionEvents {
        let env: CostUsageTestEnvironment
        let day: Date
        let model: String

        func token(
            _ seconds: TimeInterval,
            total: Usage? = nil,
            last: Usage? = nil,
            totalReasoning: Int? = nil,
            lastReasoning: Int? = nil) -> [String: Any]
        {
            CostUsageScannerBreakdownTests.codexTokenCount(
                timestamp: self.env.isoString(for: self.day.addingTimeInterval(seconds)),
                model: self.model,
                total: total,
                last: last,
                totalReasoning: totalReasoning,
                lastReasoning: lastReasoning)
        }
    }

    private static func codexTokenCount(
        timestamp: String,
        model: String,
        total: Usage? = nil,
        last: Usage? = nil,
        totalReasoning: Int? = nil,
        lastReasoning: Int? = nil) -> [String: Any]
    {
        var info: [String: Any] = [
            "model": model,
        ]
        if let total {
            var usage: [String: Any] = [
                "input_tokens": total.input,
                "cached_input_tokens": total.cached,
                "output_tokens": total.output,
            ]
            usage["reasoning_output_tokens"] = totalReasoning
            info["total_token_usage"] = usage
        }
        if let last {
            var usage: [String: Any] = [
                "input_tokens": last.input,
                "cached_input_tokens": last.cached,
                "output_tokens": last.output,
            ]
            usage["reasoning_output_tokens"] = lastReasoning
            info["last_token_usage"] = usage
        }
        return [
            "type": "event_msg",
            "timestamp": timestamp,
            "payload": [
                "type": "token_count",
                "info": info,
            ],
        ]
    }

    private func codexTokenCountWithoutModel(timestamp: String, last: Usage) -> [String: Any] {
        [
            "type": "event_msg",
            "timestamp": timestamp,
            "payload": [
                "type": "token_count",
                "info": [
                    "last_token_usage": [
                        "input_tokens": last.input,
                        "cached_input_tokens": last.cached,
                        "output_tokens": last.output,
                    ],
                ],
            ],
        ]
    }

    private func oversizedCodexTurnContextLine(timestamp: String, model: String) -> String {
        let largeInstructions = String(repeating: "x", count: 300 * 1024)
        return #"{"type":"turn_context","timestamp":""#
            + timestamp
            + #"","payload":{"model":""#
            + model
            + #"","instructions":""#
            + largeInstructions
            + #""}}"#
    }

    @Test
    func `codex daily report parses token counts and caches`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)

        let model = "openai/gpt-5.2-codex"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let turnContext: [String: Any] = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTokenCount: [String: Any] = dayEvents.token(1, total: (100, 20, 10))

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([turnContext, firstTokenCount]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.count == 1)
        #expect(first.data[0].modelsUsed == ["gpt-5.2-codex"])
        #expect(first.data[0].modelBreakdowns == [
            CostUsageDailyReport.ModelBreakdown(
                modelName: "gpt-5.2-codex",
                costUSD: first.data[0].costUSD,
                totalTokens: 110,
                inputTokens: 100,
                outputTokens: 10,
                cacheReadTokens: 20),
        ])
        #expect(first.data[0].totalTokens == 110)
        #expect((first.data[0].costUSD ?? 0) > 0)
        let firstCache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(firstCache.codexPricingKey?.hasPrefix("builtin-") == true)

        let secondTokenCount: [String: Any] = dayEvents.token(2, total: (160, 40, 16))
        try env.jsonl([turnContext, firstTokenCount, secondTokenCount])
            .write(to: fileURL, atomically: true, encoding: .utf8)

        let second = self.dailyReport(day: day, options: options)
        #expect(second.data.count == 1)
        #expect(second.data[0].modelsUsed == ["gpt-5.2-codex"])
        #expect(second.data[0].totalTokens == 176)
        #expect((second.data[0].costUSD ?? 0) > (first.data[0].costUSD ?? 0))
    }

    @Test
    func `codex project breakdowns group by cwd and preserve daily totals`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 4, day: 2)
        let iso0 = env.isoString(for: day)
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let projectA = env.root.appendingPathComponent("client-a", isDirectory: true).path
        let projectB = env.root.appendingPathComponent("client-b", isDirectory: true).path
        let projectAWorktree = env.root
            .appendingPathComponent(".codex/worktrees/abcd/client-a", isDirectory: true)
            .path

        try await self.makeGitRepositoryWithWorktree(projectPath: projectA, worktreePath: projectAWorktree)

        func sessionMeta(id: String, cwd: String?) -> [String: Any] {
            var payload: [String: Any] = ["id": id]
            if let cwd {
                payload["cwd"] = cwd
            }
            return [
                "type": "session_meta",
                "timestamp": iso0,
                "payload": payload,
            ]
        }

        let firstA = try env.writeCodexSessionFile(
            day: day,
            filename: "client-a-1.jsonl",
            contents: env.jsonl([
                sessionMeta(id: "client-a-1", cwd: projectA),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (10, 0, 1)),
            ]))
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "client-a-2.jsonl",
            contents: env.jsonl([
                sessionMeta(id: "client-a-2", cwd: projectA + "/."),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (20, 0, 2)),
            ]))
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "client-a-worktree.jsonl",
            contents: env.jsonl([
                sessionMeta(id: "client-a-worktree", cwd: projectAWorktree),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (12, 0, 1)),
            ]))
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "client-b.jsonl",
            contents: env.jsonl([
                sessionMeta(id: "client-b", cwd: projectB),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (5, 0, 5)),
            ]))
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "unknown.jsonl",
            contents: env.jsonl([
                sessionMeta(id: "unknown", cwd: nil),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (7, 0, 3)),
            ]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let report = self.dailyReport(day: day, options: options)
        #expect(report.summary?.totalTokens == 66)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        var projects = CostUsageScanner.buildCodexProjectBreakdownsFromCache(
            cache: cache,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            modelsDevCacheRoot: env.cacheRoot)
        let projectABreakdown = projects.first { $0.path == projectA }
        #expect(projectABreakdown?.totalTokens == 46)
        #expect(projectABreakdown?.sources.count == 2)
        #expect(projectABreakdown?.sources.first(where: { $0.path == projectA })?.totalTokens == 33)
        #expect(projectABreakdown?.sources.first(where: { $0.path == projectAWorktree })?.totalTokens == 13)
        #expect(projects.first(where: { $0.path == projectB })?.totalTokens == 10)
        #expect(projects.first(where: { $0.path == nil })?.name == CostUsageProjectBreakdown.unknownProjectName)
        #expect(projects.first(where: { $0.path == nil })?.totalTokens == 10)
        #expect(cache.files.values.first(where: { $0.projectPath == projectAWorktree })?
            .canonicalProjectPath == projectA)
        #expect(cache.codexProjectMetadataVersion == 1)

        let appended = try "\n" + env.jsonl([
            dayEvents.token(2, total: (15, 0, 2)),
        ])
        let handle = try FileHandle(forWritingTo: firstA)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appended.utf8))
        try handle.close()

        _ = self.dailyReport(day: day, options: options)
        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        projects = CostUsageScanner.buildCodexProjectBreakdownsFromCache(
            cache: cache,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            modelsDevCacheRoot: env.cacheRoot)
        #expect(projects.first(where: { $0.path == projectA })?.totalTokens == 52)
    }

    @Test
    func `git fixtures drain output larger than pipe buffers`() async throws {
        try await self.runGit([
            "-c",
            "alias.codexbar-fixture-output=!printf '%131072s' x; printf '%131072s' x >&2",
            "codexbar-fixture-output",
        ])
    }

    private func makeGitRepositoryWithWorktree(projectPath: String, worktreePath: String) async throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: projectPath, isDirectory: true),
            withIntermediateDirectories: true)
        try await self.runGit(["init", projectPath])
        try await self.runGit(["-C", projectPath, "config", "user.email", "codexbar-test@example.com"])
        try await self.runGit(["-C", projectPath, "config", "user.name", "CodexBar Test"])
        try await self.runGit(["-C", projectPath, "config", "commit.gpgsign", "false"])
        try "test\n".write(
            to: URL(fileURLWithPath: projectPath).appendingPathComponent("README.md"),
            atomically: false,
            encoding: .utf8)
        try await self.runGit(["-C", projectPath, "add", "README.md"])
        try await self.runGit(["-C", projectPath, "commit", "-m", "init"])
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: worktreePath).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try await self.runGit(["-C", projectPath, "worktree", "add", "-b", "codex-test", worktreePath])
    }

    private func runGit(_ arguments: [String]) async throws {
        _ = try await SubprocessRunner.run(
            binary: "/usr/bin/env",
            arguments: ["git"] + arguments,
            environment: ProcessInfo.processInfo.environment,
            timeout: 15,
            maxOutputBytes: 1024 * 1024,
            label: "git fixture")
    }

    @Test
    func `codex incremental append falls back to rescan when fork metadata appears late`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let iso0 = env.isoString(for: day)
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "timestamp": iso0,
            "payload": ["id": "late-fork-child"],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTokenCount = dayEvents.token(1, total: (10, 0, 0), last: (10, 0, 0))
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "late-fork-child.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTokenCount]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.first?.totalTokens == 10)

        let lateForkMeta: [String: Any] = self.codexSessionMeta(
            timestamp: iso2,
            id: "late-fork-child",
            forkedFromID: "missing-parent",
            forkTimestamp: iso2)
        let replayedForkUsage = dayEvents.token(3, total: (1000, 900, 100), last: (1000, 900, 100))
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("\n" + env.jsonl([lateForkMeta, replayedForkUsage])).utf8))
        try handle.close()

        let second = self.dailyReport(day: day, options: options)
        #expect(second.data.first?.totalTokens == 10)
    }

    @Test
    func `codex daily report reprices cached sessions when models dev pricing changes`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let iso0 = env.isoString(for: day)
        let olderDay = try env.makeLocalNoon(year: 2026, month: 5, day: 5)
        let olderFileURL = try env.writeCodexSessionFile(
            day: olderDay,
            filename: "older-session.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: "custom-codex-model"),
                Self.codexTokenCount(
                    timestamp: env.isoString(for: olderDay.addingTimeInterval(1)),
                    model: "custom-codex-model",
                    last: (input: 100, cached: 20, output: 10)),
            ]))
        try FileManager.default.setAttributes(
            [.modificationDate: olderDay],
            ofItemAtPath: olderFileURL.path)

        let model = "custom-codex-model"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, last: (100, 20, 10)),
            ]))

        try ModelsDevCache.save(
            catalog: Self.modelsDevCatalog(model: model, input: 1, output: 2, cacheRead: 0.5),
            fetchedAt: Date(timeIntervalSince1970: 1),
            cacheRoot: env.cacheRoot)

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let first = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day,
            options: options)
        let oldDailyCost = (80.0 / 1_000_000.0) + (20.0 * 0.5 / 1_000_000.0)
            + (10.0 * 2.0 / 1_000_000.0)
        let costTolerance = 0.000000001
        #expect(abs((first.summary?.totalCostUSD ?? 0) - (oldDailyCost * 2)) < costTolerance)

        try ModelsDevCache.save(
            catalog: Self.modelsDevCatalog(model: model, input: 1, output: 2, cacheRead: 0.5),
            fetchedAt: Date(timeIntervalSince1970: 2),
            cacheRoot: env.cacheRoot)

        options.refreshMinIntervalSeconds = 60
        let samePricing = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        let samePricingCache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(abs((samePricing.summary?.totalCostUSD ?? 0) - oldDailyCost) < costTolerance)
        #expect(samePricingCache.scanSinceKey == "2026-05-04")

        try ModelsDevCache.save(
            catalog: Self.modelsDevCatalog(model: model, input: 10, output: 20, cacheRead: 5),
            fetchedAt: Date(timeIntervalSince1970: 2),
            cacheRoot: env.cacheRoot)

        options.refreshMinIntervalSeconds = 60
        let narrowRepriced = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        let newDailyCost = (80.0 * 10.0 / 1_000_000.0)
            + (20.0 * 5.0 / 1_000_000.0)
            + (10.0 * 20.0 / 1_000_000.0)
        #expect(abs((narrowRepriced.summary?.totalCostUSD ?? 0) - newDailyCost) < costTolerance)

        let wideRepriced = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day.addingTimeInterval(3),
            options: options)

        #expect(abs((wideRepriced.summary?.totalCostUSD ?? 0) - (newDailyCost * 2)) < costTolerance)
    }

    @Test
    func `codex daily report reprices cached costs when cost formula version changes`() throws {
        // Costs are persisted per file as precomputed nanos and only recomputed when the pricing
        // key changes. A formula-only fix (rates unchanged) must still invalidate caches written
        // by an older formula, otherwise stale (e.g. inflated) costs would be reused indefinitely.
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let iso0 = env.isoString(for: day)
        let model = "gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, last: (100, 20, 10)),
            ]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let first = self.dailyReport(day: day, options: options)
        // gpt-5.5 built-in: only the 80 non-cached input tokens bill at the input rate.
        let correctCost = (80.0 * 5e-6) + (20.0 * 5e-7) + (10.0 * 3e-5)
        let tolerance = 0.000000001
        #expect(abs((first.summary?.totalCostUSD ?? 0) - correctCost) < tolerance)

        // Simulate a cache written by the previous formula. Its key hashed only the rates, so
        // derive that exact legacy key and verify the formula version makes the current key differ.
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let legacyPricingKey = "builtin-\(Self.sha256Hex(CostUsagePricing.codexBuiltInPricingFingerprint()))"
        let currentPricingKey = try #require(cache.codexPricingKey)
        #expect(currentPricingKey != legacyPricingKey)
        cache.codexPricingKey = legacyPricingKey
        for (path, usage) in cache.files {
            guard let costNanos = usage.codexCostNanos else { continue }
            var inflated = costNanos
            for (dayKey, models) in costNanos {
                for (modelKey, value) in models {
                    inflated[dayKey]?[modelKey] = value * 10
                }
            }
            var updated = usage
            updated.codexCostNanos = inflated
            cache.files[path] = updated
        }
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        // A time-only refresh is suppressed (interval 60s), so repricing here is driven solely by
        // the pricing-key mismatch from the formula version bump.
        options.refreshMinIntervalSeconds = 60
        let repriced = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(abs((repriced.summary?.totalCostUSD ?? 0) - correctCost) < tolerance)
    }

    @Test
    func `codex incremental cache preserves divergent total baseline`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "timestamp": iso0,
            "payload": ["session_id": "divergent-session"],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTokenCount = dayEvents.token(1, total: (50, 0, 0), last: (100, 0, 0))
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTokenCount]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.first?.totalTokens == 100)

        let secondTokenCount = dayEvents.token(2, total: (80, 0, 0))
        try env.jsonl([sessionMeta, turnContext, firstTokenCount, secondTokenCount])
            .write(to: fileURL, atomically: true, encoding: .utf8)

        let second = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let usage = cache.files.first { URL(fileURLWithPath: $0.key).lastPathComponent == fileURL.lastPathComponent }?
            .value

        #expect(second.data.first?.totalTokens == 130)
        #expect(usage?.lastTotals == nil)
        #expect(usage?.lastCountedTotals?.input == 130)
        #expect(usage?.lastRawTotalsBaseline?.input == 80)
        #expect(usage?.hasDivergentTotals == true)
    }

    @Test
    func `codex incremental cache migrates legacy rows before appending delta tokens`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let olderDay = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let olderDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: olderDay)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let iso0 = env.isoString(for: day)
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let olderDayEvents = SessionEvents(env: env, day: olderDay, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "timestamp": iso0,
            "payload": ["session_id": "legacy-cost-session"],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let olderTokenCount = olderDayEvents.token(0, total: (20, 0, 0))
        let firstTokenCount = dayEvents.token(1, total: (30, 0, 0))
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, olderTokenCount, firstTokenCount]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        _ = self.dailyReport(day: day, options: options)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let path = try #require(cache.files.keys.first)
        var cachedUsage = try #require(cache.files[path])
        #expect(cachedUsage.sessionId == "legacy-cost-session")
        #expect(cachedUsage.lastCountedTotals?.input == 30)
        cachedUsage.codexCostNanos = nil
        cachedUsage.codexRows = [
            CostUsageScanner.CodexUsageRow(
                day: olderDayKey,
                model: CostUsagePricing.normalizeCodexModel(model),
                turnID: nil,
                eventIndex: 0,
                input: 20,
                cached: 0,
                output: 0),
            CostUsageScanner.CodexUsageRow(
                day: dayKey,
                model: CostUsagePricing.normalizeCodexModel(model),
                turnID: nil,
                eventIndex: 1,
                input: 10,
                cached: 0,
                output: 0),
        ]
        cache.files[path] = cachedUsage
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        let savedUsage = try #require(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            .files[path])
        #expect(savedUsage.codexRows?.map(\.day) == [olderDayKey, dayKey])

        let secondTokenCount = dayEvents.token(2, total: (35, 0, 0))
        let appended = try "\n" + env.jsonl([secondTokenCount])
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appended.utf8))
        try handle.close()

        let report = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        let expectedCost = 15.0 * 2.5e-6

        #expect(report.data.first?.totalTokens == 15)
        #expect(abs((report.summary?.totalCostUSD ?? 0) - expectedCost) < 0.000_000_001)

        var migratedCache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let migratedUsage = try #require(migratedCache.files[path])
        #expect(migratedUsage.codexRows?.map(\.day) == [olderDayKey, dayKey, dayKey])
        #expect(migratedUsage.codexRows?.map(\.eventIndex) == [0, 1, 2])
        #expect(migratedUsage.codexCostNanos == nil)

        let parsedBytes = migratedUsage.parsedBytes
        options.refreshMinIntervalSeconds = 60
        let repeated = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        migratedCache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(repeated.data.first?.totalTokens == 15)
        #expect(migratedCache.files[path]?.parsedBytes == parsedBytes)
    }

    @Test
    func `codex incremental cost migration retains row identities for archive dedupe`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let iso0 = env.isoString(for: day)
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "timestamp": iso0,
            "payload": ["session_id": "incremental-migration-overlap"],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTokenCount = dayEvents.token(1, total: (10, 0, 0))
        let secondTokenCount = dayEvents.token(2, total: (15, 0, 0))
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "incremental-migration-overlap.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTokenCount]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        _ = self.dailyReport(day: day, options: options)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let path = try #require(cache.files.keys.first)
        cache.files[path]?.codexCostNanos = nil
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        let appended = try "\n" + env.jsonl([secondTokenCount])
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appended.utf8))
        try handle.close()

        let appendedReport = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(appendedReport.summary?.totalTokens == 15)

        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let activeRows = try #require(cache.files[path]?.codexRows)
        #expect(activeRows.map(\.eventIndex) == [0, 1])

        _ = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-incremental-migration-overlap.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTokenCount, secondTokenCount]))

        let overlapReport = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        #expect(overlapReport.summary?.totalTokens == 15)
    }

    @Test
    func `codex pricing metadata migration does not persist derived cost maps`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let iso0 = env.isoString(for: day)
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let normalizedModel = CostUsagePricing.normalizeCodexModel(model)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([
                [
                    "type": "session_meta",
                    "timestamp": iso0,
                    "payload": ["session_id": "split-cache-session"],
                ],
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (10, 0, 0)),
            ]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        _ = self.dailyReport(day: day, options: options)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let path = try #require(cache.files.keys.first)
        var cachedUsage = try #require(cache.files[path])
        #expect(cachedUsage.codexCostNanos == nil)
        let addedModel = CostUsagePricing.normalizeCodexModel("gpt-5.5")
        cachedUsage.codexRows = [
            CostUsageScanner.CodexUsageRow(
                day: dayKey,
                model: normalizedModel,
                turnID: nil,
                eventIndex: 0,
                input: 10,
                cached: 0,
                output: 0),
            CostUsageScanner.CodexUsageRow(
                day: dayKey,
                model: addedModel,
                turnID: nil,
                eventIndex: 1,
                input: 10,
                cached: 0,
                output: 0),
        ]
        cachedUsage.codexStandardCostNanos = nil
        cachedUsage.codexPriorityCostNanos = nil
        cachedUsage.codexStandardTokens = nil
        cachedUsage.codexPriorityTokens = nil
        cache.files[path] = cachedUsage
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        options.refreshMinIntervalSeconds = 60
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)

        let expectedCost = 10.0 * 2.5e-6
        #expect(abs((report.summary?.totalCostUSD ?? 0) - expectedCost) < 0.000_000_001)
        let migratedUsage = try #require(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            .files[path])
        #expect(migratedUsage.codexRows?.map(\.eventIndex) == [0, 1])
        #expect(migratedUsage.codexCostNanos == nil)
        #expect(migratedUsage.codexStandardTokens?[dayKey]?[normalizedModel] == 10)
        #expect(migratedUsage.codexStandardTokens?[dayKey]?[addedModel] == 10)
    }

    @Test
    func `codex narrow full rescan replaces pricing rows and preserves outside days`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let olderDay = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let model = "gpt-5.6-sol"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let olderDayEvents = SessionEvents(env: env, day: olderDay, model: model)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "multi-day-session.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: model),
                olderDayEvents.token(1, last: (20, 0, 0)),
                dayEvents.token(1, last: (220_000, 0, 0)),
                dayEvents.token(2, last: (240_000, 0, 0)),
            ]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day,
            options: options)
        #expect(wide.summary?.totalTokens == 460_020)

        try env.jsonl([
            self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: model),
            olderDayEvents.token(1, last: (20, 0, 0)),
            dayEvents.token(1, last: (220_000, 0, 0)),
            dayEvents.token(2, last: (180_000, 0, 0)),
        ]).write(to: fileURL, atomically: true, encoding: .utf8)

        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(narrow.summary?.totalTokens == 400_000)
        let warmCost = try #require(narrow.summary?.totalCostUSD)
        let cachedRows = try #require(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            .files[fileURL.path]?.codexRows)
        #expect(cachedRows.map(\.input).sorted() == [20, 180_000, 220_000])

        var coldOptions = options
        coldOptions.cacheRoot = env.root.appendingPathComponent("cold-cache")
        let cold = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: coldOptions)
        #expect(cold.summary?.totalTokens == narrow.summary?.totalTokens)
        #expect(try abs(warmCost - #require(cold.summary?.totalCostUSD)) < 0.000_000_001)

        options.refreshMinIntervalSeconds = 60
        let repeatedWide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        #expect(repeatedWide.summary?.totalTokens == 400_020)
        #expect(try #require(repeatedWide.summary?.totalCostUSD) > warmCost)
    }

    @Test
    func `codex turn id cache migration narrows retained cache window`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let olderDay = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let olderDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: olderDay)
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let olderDayEvents = SessionEvents(env: env, day: olderDay, model: model)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "legacy-turn-ids.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: model),
                olderDayEvents.token(1, last: (20, 0, 0)),
                dayEvents.token(1, last: (10, 0, 0)),
            ]))
        let dbURL = env.root.appendingPathComponent("logs_2.sqlite")
        try CostUsageScannerCodexPriorityTests.createTestLogsDatabase(at: dbURL)

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: dbURL)
        options.refreshMinIntervalSeconds = 0

        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day,
            options: options)
        #expect(wide.summary?.totalTokens == 30)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let path = try #require(cache.files.keys.first)
        cache.files[path]?.codexTurnIDs = nil
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        try env.jsonl([
            self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: model),
            olderDayEvents.token(1, last: (20, 0, 0)),
            dayEvents.token(1, last: (12, 0, 0)),
        ]).write(to: fileURL, atomically: true, encoding: .utf8)

        options.refreshMinIntervalSeconds = 60
        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(narrow.summary?.totalTokens == 12)

        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.scanSinceKey == "2026-05-17")
        #expect(cache.scanUntilKey == "2026-05-19")
        #expect(cache.files[path]?.days[olderDayKey] == nil)

        let repeatedWide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        #expect(repeatedWide.summary?.totalTokens == 32)
    }

    @Test
    func `codex project metadata migration drops unscanned legacy files`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let olderDay = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let model = "gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let olderDayEvents = SessionEvents(env: env, day: olderDay, model: model)
        let olderProject = env.root.appendingPathComponent("older-project", isDirectory: true).path
        let currentProject = env.root.appendingPathComponent("current-project", isDirectory: true).path
        let olderFile = try env.writeCodexSessionFile(
            day: olderDay,
            filename: "older-project.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(timestamp: env.isoString(for: olderDay), id: "older", cwd: olderProject),
                self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: model),
                olderDayEvents.token(1, last: (20, 0, 0)),
            ]))
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "current-project.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(timestamp: env.isoString(for: day), id: "current", cwd: currentProject),
                self.codexTurnContext(timestamp: env.isoString(for: day), model: model),
                dayEvents.token(1, last: (10, 0, 0)),
            ]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day,
            options: options)
        #expect(wide.summary?.totalTokens == 30)
        try FileManager.default.setAttributes(
            [.modificationDate: olderDay],
            ofItemAtPath: olderFile.path)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        cache.codexProjectMetadataVersion = nil
        for key in cache.files.keys {
            cache.files[key]?.projectPath = nil
            cache.files[key]?.canonicalProjectPath = nil
        }
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        options.refreshMinIntervalSeconds = 60
        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(narrow.summary?.totalTokens == 10)

        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.codexProjectMetadataVersion == 1)
        #expect(cache.scanSinceKey == "2026-05-17")
        #expect(cache.scanUntilKey == "2026-05-19")
        #expect(cache.files[olderFile.path] == nil)
        let migratedProjects = CostUsageScanner.buildCodexProjectBreakdownsFromCache(
            cache: cache,
            range: CostUsageScanner.CostUsageDayRange(since: olderDay, until: day),
            modelsDevCacheRoot: env.cacheRoot)
        #expect(!migratedProjects.contains(where: { $0.path == olderProject }))
        #expect(migratedProjects.first(where: { $0.path == currentProject })?.totalTokens == 10)

        let repeatedWide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        #expect(repeatedWide.summary?.totalTokens == 30)
        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let rescannedProjects = CostUsageScanner.buildCodexProjectBreakdownsFromCache(
            cache: cache,
            range: CostUsageScanner.CostUsageDayRange(since: olderDay, until: day),
            modelsDevCacheRoot: env.cacheRoot)
        #expect(rescannedProjects.first(where: { $0.path == olderProject })?.totalTokens == 20)
        #expect(rescannedProjects.first(where: { $0.path == currentProject })?.totalTokens == 10)
    }

    struct ModelAttributionCase: Sendable {
        let name: String
        var contextBody: String?
        var previousModel: String?
        var foundationFallback = false
        var paddingBytes = 0
        var eventModel: String?
        var eventModelName: String?
        var usage: Usage = (50, 10, 5)
        var eventOffset: TimeInterval = 1
        let expectedModel: String
    }

    @Test(arguments: [
        ModelAttributionCase(
            name: "long turn context preserves model attribution",
            contextBody: #""payload":{"model":"openai/gpt-5.5","instructions":"<padding>"}"#,
            paddingBytes: 40 * 1024,
            usage: (100, 40, 10),
            expectedModel: "gpt-5.5"),
        ModelAttributionCase(
            name: "oversized turn context prefix preserves model attribution",
            contextBody: #""payload":{"model":"openai/gpt-5.5","instructions":"<padding>"}"#,
            paddingBytes: 300 * 1024,
            usage: (120, 30, 12),
            expectedModel: "gpt-5.5"),
        ModelAttributionCase(
            name: "oversized turn context prefix supports nested info model",
            contextBody: #""payload":{"empty":"","info":{"model":"openai/gpt-5.5"},"instructions":"<padding>"}"#,
            paddingBytes: 300 * 1024,
            usage: (120, 30, 12),
            expectedModel: "gpt-5.5"),
        ModelAttributionCase(
            name: "oversized turn context ignores prompt model examples",
            contextBody: #""payload":{"instructions":"example: "#
                + #"{\"type\":\"turn_context\",\"payload\":{\"model\":\"openai/gpt-5.5\"}}<padding>"}"#,
            previousModel: "openai/gpt-5.4",
            paddingBytes: 300 * 1024,
            usage: (120, 30, 12),
            eventOffset: 2,
            expectedModel: "gpt-5.4"),
        ModelAttributionCase(
            name: "token count model applies without turn context model",
            eventModel: "openai/gpt-5.5",
            expectedModel: "gpt-5.5"),
        ModelAttributionCase(
            name: "token count without model remains explicitly unknown",
            eventOffset: 0,
            expectedModel: CostUsagePricing.codexUnattributedModel),
        ModelAttributionCase(
            name: "turn context remains authoritative over conflicting token model",
            contextBody: #""payload":{"model":"openai/gpt-5.5"}"#,
            eventModel: "openai/gpt-5.6-sol",
            expectedModel: "gpt-5.5"),
        ModelAttributionCase(
            name: "turn context blank model falls through to model name",
            contextBody: #""payload":{"model":"   ","model_name":"codexbar-test-context-model-name"}"#,
            eventModel: "codexbar-test-event-model",
            expectedModel: "codexbar-test-context-model-name"),
        ModelAttributionCase(
            name: "turn context blank payload fields fall through to nested model name",
            contextBody: #""payload":{"model":" ","model_name":"   ""#
                + #","info":{"model":"","model_name":"codexbar-test-nested-context-model"}}"#,
            eventModel: "codexbar-test-event-model",
            expectedModel: "codexbar-test-nested-context-model"),
        ModelAttributionCase(
            name: "oversized turn context blank fields fall through to nested model name",
            contextBody: #""payload":{"model":"   ","model_name":"""#
                + #","info":{"model":" ","model_name":"codexbar-test-oversized-context-model"}"#
                + #","instructions":"<padding>"}"#,
            paddingBytes: 300 * 1024,
            eventModel: "codexbar-test-event-model",
            expectedModel: "codexbar-test-oversized-context-model"),
        ModelAttributionCase(
            name: "all blank turn context clears stale model for event evidence",
            contextBody: #""payload":{"model":"","model_name":" ","info":{"model":"   ","model_name":""}}"#,
            previousModel: "codexbar-test-stale-context-model",
            eventModel: "codexbar-test-event-model",
            eventOffset: 2,
            expectedModel: "codexbar-test-event-model"),
        ModelAttributionCase(
            name: "all blank turn context clears stale model to unattributed",
            contextBody: #""payload":{"model":"","model_name":" "}"#,
            previousModel: "codexbar-test-stale-context-model",
            eventOffset: 2,
            expectedModel: CostUsagePricing.codexUnattributedModel),
        ModelAttributionCase(
            name: "incomplete oversized blank context preserves stale model",
            contextBody: #""payload":{"model":"","model_name":" ""#
                + #","info":{"model":"   ","model_name":""},"instructions":"<padding>"}"#,
            previousModel: "codexbar-test-stale-context-model",
            paddingBytes: 300 * 1024,
            eventModel: "codexbar-test-event-model",
            eventOffset: 2,
            expectedModel: "codexbar-test-stale-context-model"),
        ModelAttributionCase(
            name: "oversized closed blank payload clears stale model",
            contextBody: #""payload":{"model":"","model_name":" ""#
                + #","info":{"model":"   ","model_name":""}},"instructions":"<padding>""#,
            previousModel: "codexbar-test-stale-context-model",
            paddingBytes: 300 * 1024,
            eventModel: "codexbar-test-event-model",
            eventOffset: 2,
            expectedModel: "codexbar-test-event-model"),
        ModelAttributionCase(
            name: "foundation fallback skips blank turn context candidates",
            contextBody: #""payload":{"model":" ","model_name":"""#
                + #","info":{"model":"   ","model_name":"codexbar-test-foundation-context-model"}}"#,
            foundationFallback: true,
            eventModel: "codexbar-test-event-model",
            expectedModel: "codexbar-test-foundation-context-model"),
        ModelAttributionCase(
            name: "foundation fallback all blank context clears stale model",
            contextBody: #""payload":{"model":"","model_name":" ","info":{"model":"   ","model_name":""}}"#,
            previousModel: "codexbar-test-stale-context-model",
            foundationFallback: true,
            eventModel: "codexbar-test-event-model",
            eventOffset: 2,
            expectedModel: "codexbar-test-event-model"),
        ModelAttributionCase(
            name: "blank token count model preserves turn context",
            contextBody: #""payload":{"model":"openai/gpt-5.5"}"#,
            eventModel: "   ",
            expectedModel: "gpt-5.5"),
        ModelAttributionCase(
            name: "blank model falls through to model name",
            eventModel: "",
            eventModelName: " openai/gpt-5.6-sol ",
            eventOffset: 0,
            expectedModel: "gpt-5.6-sol"),
    ])
    func `codex model attribution follows context and event evidence`(testCase: ModelAttributionCase) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        var contents = ""
        if let previous = testCase.previousModel {
            contents += try env.jsonl([self.codexTurnContext(timestamp: env.isoString(for: day), model: previous)])
        }
        if let body = testCase.contextBody {
            let offset: TimeInterval = testCase.previousModel == nil ? 0 : 1
            let timestamp = env.isoString(for: day.addingTimeInterval(offset))
            // Escape the root key but retain the nested marker to exercise Foundation's fallback.
            let type = testCase.foundationFallback
                ? #""\u0074ype":"turn_context","marker":{"type":"turn_context"}"#
                : #""type":"turn_context""#
            contents += "{" + type + #","timestamp":"\#(timestamp)","#
                + body.replacingOccurrences(of: "<padding>", with: String(repeating: "x", count: testCase.paddingBytes))
                + "}\n"
        }
        let timestamp = env.isoString(for: day.addingTimeInterval(testCase.eventOffset))
        var event = testCase.eventModel.map {
            Self.codexTokenCount(timestamp: timestamp, model: $0, last: testCase.usage)
        } ?? self.codexTokenCountWithoutModel(timestamp: timestamp, last: testCase.usage)
        if let modelName = testCase.eventModelName {
            var payload = try #require(event["payload"] as? [String: Any])
            var info = try #require(payload["info"] as? [String: Any])
            info["model_name"] = modelName
            payload["info"] = info
            event["payload"] = payload
        }
        contents += try env.jsonl([event])
        let fileURL = try env.writeCodexSessionFile(day: day, filename: "model-attribution.jsonl", contents: contents)
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day))
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        #expect(parsed.days[dayKey] == [testCase.expectedModel: [
            testCase.usage.input, testCase.usage.cached, testCase.usage.output,
        ]], "\(testCase.name)")
    }

    @Test
    func `codex foundation fallback preserves reasoning output tokens`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let timestamp = env.isoString(for: day)
        // Escaping the root type key bypasses the byte-fast parser. The literal nested marker
        // keeps the line eligible for the Foundation fallback prefilter.
        let line = #"{"\u0074ype":"event_msg","marker":{"type":"event_msg"},"timestamp":""#
            + timestamp
            + #"","payload":{"type":"token_count","info":{"model":"gpt-5.5","last_token_usage":{"#
            + #""input_tokens":10,"cached_input_tokens":2,"output_tokens":7,"reasoning_output_tokens":4}}}}"#
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "foundation-reasoning.jsonl",
            contents: line)

        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day))

        #expect(parsed.rows.count == 1)
        #expect(parsed.rows.first?.output == 7)
        #expect(parsed.rows.first?.reasoning == 4)
    }

    @Test
    func `codex daily report writes corrected cache artifact for oversized turn context`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let model = "openai/gpt-5.5"
        let turnContextLine = self.oversizedCodexTurnContextLine(timestamp: iso0, model: model)
        let tokenCountLine = try env.jsonl([
            self.codexTokenCountWithoutModel(timestamp: iso1, last: (input: 120, cached: 30, output: 12)),
        ])

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "cached-oversized-turn-context.jsonl",
            contents: turnContextLine + "\n" + tokenCountLine)

        let oldCacheDir = env.cacheRoot.appendingPathComponent("cost-usage", isDirectory: true)
        try FileManager.default.createDirectory(at: oldCacheDir, withIntermediateDirectories: true)
        let oldCacheURL = oldCacheDir.appendingPathComponent("codex-v7.json", isDirectory: false)
        let oldCache = #"{"version":1,"lastScanUnixMs":9999999999999,"files":{},"days":{"\#(dayKey)":"#
            + #"{"gpt-5":[999,0,0]}}}"#
        try oldCache.write(to: oldCacheURL, atomically: true, encoding: .utf8)

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 3600

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.count == 1)
        #expect(first.data[0].modelsUsed == ["gpt-5.5"])
        #expect(first.data[0].modelBreakdowns?.map(\.modelName) == ["gpt-5.5"])
        #expect(first.data[0].totalTokens == 132)

        let databaseURL = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome).databaseURL
        #expect(databaseURL.lastPathComponent == "cost-usage.sqlite")
        #expect(FileManager.default.fileExists(atPath: databaseURL.path))
        #expect(FileManager.default.fileExists(atPath: oldCacheURL.path))

        let second = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(60),
            options: options)
        #expect(second.data.count == 1)
        #expect(second.data[0].modelsUsed == ["gpt-5.5"])
        #expect(second.data[0].totalTokens == 132)
    }

    @Test
    func `codex daily report prefers last token usage over divergent totals`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 15)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([
                turnContext,
                dayEvents.token(1, total: (100, 20, 10), last: (100, 20, 10)),
                dayEvents.token(2, total: (160, 40, 16), last: (60, 20, 6)),
                dayEvents.token(3, total: (1000, 900, 100), last: (40, 30, 5)),
                dayEvents.token(4, total: (1050, 930, 110), last: (50, 30, 10)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: day, options: options)
        let expectedCost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 250,
            cachedInputTokens: 100,
            outputTokens: 31)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 250)
        #expect(report.data[0].outputTokens == 31)
        #expect(report.data[0].totalTokens == 281)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    struct CounterCase: Sendable {
        let name: String
        let month: Int
        let day: Int
        let snapshots: [(total: Usage?, last: Usage?)]
        let expected: [Int]
        var rowCount: Int?
        var interleaved = false
        var checkLastTotals = false
        var lastInput: Int?
        var inheritedInput: Int?
    }

    @Test(arguments: [
        CounterCase(
            name: "repeated total token snapshots do not recount last usage",
            month: 5,
            day: 20,
            snapshots: [
                ((100, 20, 10), (100, 20, 10)),
                ((100, 20, 10), (100, 20, 10)),
                ((130, 20, 12), (100, 20, 10)),
            ],
            expected: [130, 20, 12],
            rowCount: 2),
        CounterCase(
            name: "repeated divergent snapshots do not recount last usage",
            month: 5,
            day: 20,
            snapshots: [
                ((50, 0, 0), (100, 0, 0)),
                ((50, 0, 0), (100, 0, 0)),
                ((50, 0, 0), (100, 0, 0)),
            ],
            expected: [100, 0, 0],
            rowCount: 1),
        CounterCase(
            name: "total only after divergent totals uses raw delta when it continues",
            month: 5,
            day: 15,
            snapshots: [
                ((100, 0, 0), (100, 0, 0)),
                ((1000, 0, 0), (40, 0, 0)),
                ((1050, 0, 0), nil),
            ],
            expected: [190, 0, 0],
            checkLastTotals: true),
        CounterCase(
            name: "total only after divergent totals preserves zero raw dimensions",
            month: 5,
            day: 15,
            snapshots: [
                ((100, 0, 0), (100, 0, 0)),
                ((1000, 900, 0), (40, 0, 0)),
                ((1050, 900, 0), nil),
            ],
            expected: [190, 0, 0],
            checkLastTotals: true),
        CounterCase(
            name: "total only after divergent totals can resume from counted baseline",
            month: 5,
            day: 15,
            snapshots: [
                ((100, 0, 0), (100, 0, 0)),
                ((1000, 0, 0), (40, 0, 0)),
                ((180, 0, 0), nil),
            ],
            expected: [180, 0, 0],
            checkLastTotals: true,
            lastInput: 180),
        CounterCase(
            name: "total only after last only counts from last based baseline",
            month: 5,
            day: 15,
            snapshots: [
                (nil, (100, 0, 0)),
                ((150, 0, 0), nil),
            ],
            expected: [150, 0, 0],
            checkLastTotals: true,
            lastInput: 150),
        CounterCase(
            name: "interleaved cumulative lineages do not recount the gap",
            month: 6,
            day: 10,
            snapshots: [
                ((100_000, 0, 0), nil),
                ((5000, 0, 0), nil),
                ((101_000, 0, 0), nil),
                ((6000, 0, 0), nil),
                ((102_000, 0, 0), nil),
            ],
            expected: [102_000, 0, 0],
            rowCount: 3,
            interleaved: true),
        CounterCase(
            name: "alternating repeated snapshots count zero",
            month: 6,
            day: 10,
            snapshots: [
                ((1000, 0, 0), (1000, 0, 0)),
                ((50, 0, 0), (50, 0, 0)),
                ((1000, 0, 0), (1000, 0, 0)),
                ((50, 0, 0), (50, 0, 0)),
                ((1000, 0, 0), (1000, 0, 0)),
            ],
            expected: [1000, 0, 0],
            rowCount: 1,
            interleaved: true),
        CounterCase(
            name: "totals only growth below watermark is conservatively dropped",
            month: 6,
            day: 10,
            snapshots: [
                ((100_000, 0, 0), nil),
                ((5000, 0, 0), nil),
                ((7000, 0, 0), nil),
                ((100_500, 0, 0), nil),
            ],
            expected: [100_500, 0, 0],
            rowCount: 2),
        CounterCase(
            name: "single lineage counter reset undercounts but never inflates",
            month: 6,
            day: 10,
            snapshots: [
                ((1000, 0, 0), nil),
                ((1200, 0, 0), nil),
                ((300, 0, 0), nil),
                ((800, 0, 0), nil),
                ((1500, 0, 0), nil),
            ],
            expected: [1500, 0, 0],
            rowCount: 3),
        CounterCase(
            name: "interleaved fork child caps last by contained total delta",
            month: 6,
            day: 10,
            snapshots: [
                ((1010, 0, 0), (10, 0, 0)),
                ((505, 0, 0), (5, 0, 0)),
                ((1020, 0, 0), (10, 0, 0)),
            ],
            expected: [20, 0, 0],
            rowCount: 2,
            interleaved: true,
            inheritedInput: 1000),
        CounterCase(
            name: "root interleaved caps last much larger than watermark delta",
            month: 6,
            day: 10,
            snapshots: [
                ((100_000, 0, 0), (100_000, 0, 0)),
                ((5000, 0, 0), (5000, 0, 0)),
                ((101_000, 0, 0), (100_000, 0, 0)),
            ],
            expected: [101_000, 0, 0],
            rowCount: 2,
            interleaved: true),
        CounterCase(
            name: "fork interleaved caps last much larger than watermark delta",
            month: 6,
            day: 10,
            snapshots: [
                ((2000, 0, 0), (1000, 0, 0)),
                ((100, 0, 0), (100, 0, 0)),
                ((2100, 0, 0), (50000, 0, 0)),
            ],
            expected: [1100, 0, 0],
            interleaved: true,
            inheritedInput: 1000),
    ])
    func `codex cumulative snapshots preserve accounting baselines`(testCase: CounterCase) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: testCase.month, day: testCase.day)
        let timestamp = env.isoString(for: day)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        var events: [[String: Any]] = []
        if testCase.inheritedInput != nil {
            events.append(self.codexSessionMeta(
                timestamp: timestamp, id: "child-session", forkedFromID: "parent-session", forkTimestamp: timestamp))
        }
        events.append(self.codexTurnContext(timestamp: timestamp, model: model))
        events += testCase.snapshots.enumerated().map { index, snapshot in
            dayEvents.token(TimeInterval(index + 1), total: snapshot.total, last: snapshot.last)
        }
        let fileURL = try env.writeCodexSessionFile(
            day: day, filename: "rollout-\(timestamp)-counter.jsonl", contents: env.jsonl(events))
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            inheritedTotalsResolver: { parentSessionID, _ in
                #expect(parentSessionID == "parent-session")
                #expect(testCase.inheritedInput != nil)
                return .resolved(.init(input: testCase.inheritedInput ?? 0, cached: 0, output: 0))
            })
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        #expect(parsed.days[dayKey]?["gpt-5.5"] == testCase.expected, "\(testCase.name)")
        if let count = testCase.rowCount { #expect(parsed.rows.count == count) }
        if testCase.interleaved { #expect(parsed.hasInterleavedTotals) }
        if testCase.checkLastTotals {
            #expect(parsed.lastTotals?.input == testCase.lastInput)
            if testCase.lastInput == nil { #expect(parsed.lastTotals == nil) }
        }
    }

    @Test
    func `codex resolved fork subtracts inherited reasoning baseline`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 10)
        let timestamp = env.isoString(for: day)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "resolved-fork-reasoning.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    timestamp: timestamp,
                    id: "child-session",
                    forkedFromID: "parent-session",
                    forkTimestamp: timestamp),
                self.codexTurnContext(timestamp: timestamp, model: model),
                dayEvents.token(1, total: (110, 0, 60), totalReasoning: 24),
            ]))

        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            inheritedTotalsResolver: { parentSessionID, _ in
                #expect(parentSessionID == "parent-session")
                return .resolved(.init(input: 100, cached: 0, output: 50, reasoning: 20))
            })

        #expect(parsed.rows.count == 1)
        #expect(parsed.rows.first?.input == 10)
        #expect(parsed.rows.first?.output == 10)
        #expect(parsed.rows.first?.reasoning == 4)
    }

    @Test
    func `codex interleaved containment carries reasoning without adding it to output`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 10)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "interleaved-reasoning.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: day), model: model),
                dayEvents.token(1, total: (0, 0, 100), totalReasoning: 60),
                dayEvents.token(2, total: (0, 0, 50), totalReasoning: 30),
                dayEvents.token(3, total: (0, 0, 105), totalReasoning: 63),
                dayEvents.token(4, total: (0, 0, 55), totalReasoning: 33),
                dayEvents.token(5, total: (0, 0, 110), totalReasoning: 66),
            ]))

        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day))

        #expect(parsed.rows.map(\.output) == [100, 5, 5])
        #expect(parsed.rows.compactMap(\.reasoning) == [60, 3, 3])
        #expect(parsed.rows.reduce(0) { $0 + $1.output } == 110)
        #expect(parsed.rows.compactMap(\.reasoning).reduce(0, +) == 66)
        #expect(parsed.hasInterleavedTotals)
    }

    @Test
    func `codex interleaved replay after sixty five unique snapshots stays contained`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 10)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        var events: [[String: Any]] = [
            self.codexTurnContext(timestamp: env.isoString(for: day), model: model),
            dayEvents.token(1, total: (100_000, 0, 0), last: (100_000, 0, 0)),
            // Latch interleaved mode with a second lineage.
            dayEvents.token(2, total: (5000, 0, 0), last: (5000, 0, 0)),
        ]
        // 65 unique advances of lineage A — enough to FIFO-evict the B=5000 snapshot.
        for index in 0..<65 {
            let total = 100_001 + index
            events.append(dayEvents.token(TimeInterval(3 + index), total: (total, 0, 0), last: (1, 0, 0)))
        }
        // Re-emit the evicted B snapshot with a fat last; containment must keep it at zero.
        events.append(dayEvents.token(70, total: (5000, 0, 0), last: (5000, 0, 0)))

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "eviction-replay.jsonl",
            contents: env.jsonl(events))

        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day))
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = parsed.days[dayKey]?["gpt-5.5"] ?? []

        #expect(packed[safe: 0] == 100_065)
        #expect(parsed.hasInterleavedTotals)
    }

    @Test
    func `codex interleaved totals only sequences stay within containment bound`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 11)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        // Property-style: many interleaved totals-only sequences must never exceed the max
        // observed cumulative total (the Phase 1 never-inflates bound for totals-only streams).
        for seed in 0..<40 {
            var a = 10000 + seed * 17
            var b = 100 + seed * 3
            var maxObserved = 0
            var events: [[String: Any]] = [
                self.codexTurnContext(timestamp: env.isoString(for: day), model: model),
            ]
            for step in 0..<30 {
                let useA = (step + seed) % 3 != 0
                if useA {
                    a += 1 + (step % 5)
                    maxObserved = max(maxObserved, a)
                    events.append(dayEvents.token(TimeInterval(step + 1), total: (a, 0, 0)))
                } else {
                    b += 1 + (step % 3)
                    maxObserved = max(maxObserved, b)
                    events.append(dayEvents.token(TimeInterval(step + 1), total: (b, 0, 0)))
                }
            }

            let fileURL = try env.writeCodexSessionFile(
                day: day,
                filename: "property-\(seed).jsonl",
                contents: env.jsonl(events))
            let parsed = CostUsageScanner.parseCodexFile(
                fileURL: fileURL,
                range: CostUsageScanner.CostUsageDayRange(since: day, until: day))
            let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
            let counted = parsed.days[dayKey]?["gpt-5.5"]?[safe: 0] ?? 0
            #expect(counted <= maxObserved)
            #expect(counted >= 10000 + seed * 17)
        }
    }

    @Test
    func `codex incremental append preserves interleave containment across boundary`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 12)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "timestamp": iso0,
            "payload": ["session_id": "interleaved-incremental"],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let initialEvents: [[String: Any]] = [
            dayEvents.token(1, total: (100_000, 0, 0), last: (100_000, 0, 0)),
            dayEvents.token(2, total: (5000, 0, 0), last: (5000, 0, 0)),
        ]
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([sessionMeta, turnContext] + initialEvents))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.first?.totalTokens == 100_000)

        let appendedEvents: [[String: Any]] = [
            dayEvents.token(3, total: (100_000, 0, 0), last: (100_000, 0, 0)),
            dayEvents.token(4, total: (5000, 0, 0), last: (5000, 0, 0)),
            dayEvents.token(5, total: (101_000, 0, 0), last: (1000, 0, 0)),
        ]
        try env.jsonl([sessionMeta, turnContext] + initialEvents + appendedEvents)
            .write(to: fileURL, atomically: true, encoding: .utf8)

        let second = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(second.data.first?.totalTokens == 101_000)

        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let usage = cache.files.first { URL(fileURLWithPath: $0.key).lastPathComponent == fileURL.lastPathComponent }?
            .value
        #expect(usage?.hasInterleavedTotals == true)
        #expect(usage?.lastRawTotalsWatermark?.input == 101_000)
        #expect(usage?.lastCountedTotals?.input == 101_000)

        options.forceRescan = true
        let rescanned = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)
        #expect(rescanned.data.first?.totalTokens == 101_000)

        let rescannedCache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let rescannedUsage = rescannedCache.files
            .first { URL(fileURLWithPath: $0.key).lastPathComponent == fileURL.lastPathComponent }?
            .value
        #expect(rescannedUsage?.hasInterleavedTotals == usage?.hasInterleavedTotals)
        #expect(rescannedUsage?.lastRawTotalsWatermark == usage?.lastRawTotalsWatermark)
        #expect(rescannedUsage?.lastCountedTotals == usage?.lastCountedTotals)
        #expect(rescannedUsage?.hasDivergentTotals == usage?.hasDivergentTotals)
        #expect(rescannedUsage?.codexCostNanos == usage?.codexCostNanos)
        #expect(rescanned.data.first?.totalTokens == second.data.first?.totalTokens)
    }

    @Test(arguments: ["watermark", "interleaved flag", "seen-set", "legacy"])
    func `codex cache resumes safely with missing interleave metadata`(missing: String) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 12)
        let model = "openai/gpt-5.5"
        let events = SessionEvents(env: env, day: day, model: model)
        let sessionID = missing == "seen-set" ? "optional-seen-set"
            : missing == "legacy" ? "legacy-divergent" : "incomplete-interleave-critical"
        let sessionMeta: [String: Any] = [
            "type": "session_meta", "timestamp": env.isoString(for: day), "payload": ["session_id": sessionID],
        ]
        let initial = [
            sessionMeta,
            self.codexTurnContext(timestamp: env.isoString(for: day), model: model),
            events.token(1, total: (100_000, 0, 0), last: (100_000, 0, 0)),
            events.token(2, total: (5000, 0, 0), last: (5000, 0, 0)),
        ]
        let fileURL = try env.writeCodexSessionFile(
            day: day, filename: "session.jsonl", contents: env.jsonl(initial))
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0
        options.forceRescan = missing == "watermark" || missing == "interleaved flag"
        #expect(self.dailyReport(day: day, options: options).data.first?.totalTokens == 100_000)
        options.forceRescan = false
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let path = try #require(cache.files.keys
            .first { URL(fileURLWithPath: $0).lastPathComponent == "session.jsonl" })
        let before = try #require(cache.files[path])
        #expect(before.hasInterleavedTotals == true)
        #expect(before.lastRawTotalsWatermark != nil)
        for path in cache.files.keys {
            if missing == "watermark" || missing == "legacy" { cache.files[path]?.lastRawTotalsWatermark = nil }
            if missing == "interleaved flag" || missing == "legacy" { cache.files[path]?.hasInterleavedTotals = nil }
            if missing == "seen-set" || missing == "legacy" { cache.files[path]?.seenRawTotals = nil }
        }
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        var appended = [events.token(3, total: (100_000, 0, 0), last: (100_000, 0, 0))]
        if missing == "seen-set" { appended.append(events.token(4, total: (101_000, 0, 0), last: (1000, 0, 0))) }
        try env.jsonl(initial + appended).write(to: fileURL, atomically: true, encoding: .utf8)
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(report.data.first?.totalTokens == (missing == "seen-set" ? 101_000 : 100_000))
        let after = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let healed = try #require(after.files[path])
        #expect(healed.hasInterleavedTotals == true)
        #expect(healed.lastRawTotalsWatermark != nil)
        if missing == "seen-set" {
            #expect(healed.lastRawTotalsWatermark?.input == 101_000)
            #expect((healed.parsedBytes ?? healed.size) > (before.parsedBytes ?? before.size))
        }
    }

    @Test
    func `codex daily report includes archived sessions and dedupes`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 22)
        let iso0 = env.isoString(for: day)

        let model = "openai/gpt-5.2-codex"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": [
                "session_id": "sess-archived-1",
            ],
        ]
        let turnContext: [String: Any] = self.codexTurnContext(timestamp: iso0, model: model)
        let tokenCount: [String: Any] = dayEvents.token(1, total: (100, 20, 10))

        let comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
        let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
        let archivedName = "rollout-\(dayKey)T12-00-00-archived.jsonl"
        let contents = try env.jsonl([sessionMeta, turnContext, tokenCount])
        _ = try env.writeCodexArchivedSessionFile(filename: archivedName, contents: contents)

        let options = self.options(env: env)

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.count == 1)
        #expect(first.data[0].totalTokens == 110)

        _ = try env.writeCodexSessionFile(day: day, filename: "session.jsonl", contents: contents)
        let second = self.dailyReport(day: day, options: options)
        #expect(second.data.count == 1)
        #expect(second.data[0].totalTokens == 110)
    }

    @Test
    func `codex active session stub does not hide archived usage`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 25)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": [
                "session_id": "sess-shared-active-archive",
            ],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-stub.jsonl",
            contents: env.jsonl([sessionMeta, turnContext]))

        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        _ = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-shared.jsonl",
            contents: env.jsonl([
                sessionMeta,
                turnContext,
                dayEvents.token(1, last: (20, 500, 5)),
            ]))

        let options = self.options(env: env)

        let report = self.dailyReport(day: day, options: options)
        let expectedCost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 20,
            cachedInputTokens: 500,
            outputTokens: 5)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 20)
        #expect(report.data[0].outputTokens == 5)
        #expect(report.data[0].totalTokens == 25)
        #expect(report.data[0].modelBreakdowns?.first?.totalTokens == 25)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    @Test
    func `codex active session partial file keeps distinct archived rows`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 26)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": [
                "session_id": "sess-partial-active-archive",
            ],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso1,
            "payload": [
                "type": "task_started",
                "turn_id": "turn-a",
            ],
        ]
        let firstUsage = dayEvents.token(1, last: (20, 0, 5))
        let secondTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso2,
            "payload": [
                "type": "task_started",
                "turn_id": "turn-b",
            ],
        ]
        let secondUsage = dayEvents.token(2, last: (30, 500, 7))

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-partial.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTurn, firstUsage]))

        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        _ = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-partial.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTurn, firstUsage, secondTurn, secondUsage]))

        let options = self.options(env: env)

        let report = self.dailyReport(day: day, options: options)
        let expectedCost = (CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 20,
            cachedInputTokens: 0,
            outputTokens: 5) ?? 0)
            + (CostUsagePricing.codexCostUSD(
                model: model,
                inputTokens: 30,
                cachedInputTokens: 500,
                outputTokens: 7) ?? 0)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 50)
        #expect(report.data[0].cacheReadTokens == 500)
        #expect(report.data[0].outputTokens == 12)
        #expect(report.data[0].totalTokens == 62)
        #expect(report.data[0].modelBreakdowns?.first?.totalTokens == 62)
        #expect(abs((report.data[0].costUSD ?? 0) - expectedCost) < 0.000001)

        let repeated = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(repeated.data.count == 1)
        #expect(repeated.data[0].inputTokens == 50)
        #expect(repeated.data[0].cacheReadTokens == 500)
        #expect(repeated.data[0].outputTokens == 12)
        #expect(repeated.data[0].totalTokens == 62)
    }

    @Test
    func `codex active archive dedupe preserves identical same turn deltas`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 27)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": [
                "session_id": "sess-identical-delta-active-archive",
            ],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso1,
            "payload": [
                "type": "task_started",
                "turn_id": "turn-a",
            ],
        ]
        let firstUsage = dayEvents.token(1, last: (20, 0, 5))
        let repeatedUsage = dayEvents.token(2, last: (20, 0, 5))

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-identical-delta.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTurn, firstUsage]))

        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        _ = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-identical-delta.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, firstTurn, firstUsage, repeatedUsage]))

        let options = self.options(env: env)

        let report = self.dailyReport(day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 40)
        #expect(report.data[0].outputTokens == 10)
        #expect(report.data[0].totalTokens == 50)

        let repeated = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(repeated.data.count == 1)
        #expect(repeated.data[0].inputTokens == 40)
        #expect(repeated.data[0].outputTokens == 10)
        #expect(repeated.data[0].totalTokens == 50)
    }

    @Test
    func `codex files without session metadata do not dedupe each other`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 27)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let contents = try env.jsonl([
            self.codexTurnContext(timestamp: env.isoString(for: day), model: model),
            dayEvents.token(1, last: (10, 100, 1)),
        ])

        _ = try env.writeCodexSessionFile(day: day, filename: "legacy-a.jsonl", contents: contents)
        _ = try env.writeCodexSessionFile(day: day, filename: "legacy-b.jsonl", contents: contents)

        let options = self.options(env: env)

        let report = self.dailyReport(day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 20)
        #expect(report.data[0].cacheReadTokens == 200)
        #expect(report.data[0].outputTokens == 2)
        #expect(report.data[0].totalTokens == 22)
    }

    @Test
    func `codex warm cache rechecks active archive row overlap`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 28)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let iso3 = env.isoString(for: day.addingTimeInterval(3))
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": [
                "session_id": "sess-warm-cache-active-archive",
            ],
        ]
        let turnContext = self.codexTurnContext(timestamp: iso0, model: model)
        let firstTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso1,
            "payload": ["type": "task_started", "turn_id": "turn-a"],
        ]
        let firstUsage = dayEvents.token(1, last: (10, 100, 1))
        let secondTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso2,
            "payload": ["type": "task_started", "turn_id": "turn-b"],
        ]
        let secondUsage = dayEvents.token(2, last: (20, 500, 5))
        let thirdTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso3,
            "payload": ["type": "task_started", "turn_id": "turn-c"],
        ]
        let thirdUsage = dayEvents.token(3, last: (5, 50, 2))

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-warm-cache.jsonl",
            contents: env.jsonl([
                sessionMeta,
                turnContext,
                firstTurn,
                firstUsage,
            ]))

        let options = self.options(env: env)

        let first = self.dailyReport(day: day, options: options)
        #expect(first.data.first?.inputTokens == 10)
        #expect(first.data.first?.cacheReadTokens == 100)
        #expect(first.data.first?.outputTokens == 1)

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-warm-cache.jsonl",
            contents: env.jsonl([
                sessionMeta,
                turnContext,
                firstTurn,
                firstUsage,
                secondTurn,
                secondUsage,
            ]))

        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        _ = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-warm-cache.jsonl",
            contents: env.jsonl([
                sessionMeta,
                turnContext,
                firstTurn,
                firstUsage,
                secondTurn,
                secondUsage,
                thirdTurn,
                thirdUsage,
            ]))

        let second = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)

        #expect(second.data.count == 1)
        #expect(second.data[0].inputTokens == 35)
        #expect(second.data[0].cacheReadTokens == 650)
        #expect(second.data[0].outputTokens == 8)
        #expect(second.data[0].totalTokens == 43)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        for path in cache.files.keys where cache.files[path]?.sessionId == "sess-warm-cache-active-archive" {
            cache.files[path]?.codexRows = nil
        }
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        let rowlessWarm = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(2),
            options: options)

        #expect(rowlessWarm.data.count == 1)
        #expect(rowlessWarm.data[0].inputTokens == 35)
        #expect(rowlessWarm.data[0].cacheReadTokens == 650)
        #expect(rowlessWarm.data[0].outputTokens == 8)
        #expect(rowlessWarm.data[0].totalTokens == 43)
    }

    @Test
    func `codex narrow warm overlap does not duplicate cached days outside scan window`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let olderDay = try env.makeLocalNoon(year: 2026, month: 6, day: 10)
        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 28)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let olderDayEvents = SessionEvents(env: env, day: olderDay, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": ["session_id": "sess-narrow-warm-overlap"],
        ]
        let turnContext = self.codexTurnContext(timestamp: env.isoString(for: day), model: model)
        let sharedTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": env.isoString(for: day),
            "payload": ["type": "task_started", "turn_id": "turn-shared"],
        ]
        let sharedUsage = dayEvents.token(1, last: (10, 0, 1))
        let olderTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": env.isoString(for: olderDay),
            "payload": ["type": "task_started", "turn_id": "turn-older"],
        ]
        let olderUsage = olderDayEvents.token(1, last: (20, 0, 2))
        let currentTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": env.isoString(for: day.addingTimeInterval(2)),
            "payload": ["type": "task_started", "turn_id": "turn-current"],
        ]
        let currentUsage = dayEvents.token(3, last: (5, 0, 1))

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-narrow-warm-overlap.jsonl",
            contents: env.jsonl([sessionMeta, turnContext, sharedTurn, sharedUsage]))
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let archiveRows = [
            sessionMeta,
            turnContext,
            sharedTurn,
            sharedUsage,
            olderTurn,
            olderUsage,
            currentTurn,
            currentUsage,
        ]
        let archiveURL = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-narrow-warm-overlap.jsonl",
            contents: env.jsonl(archiveRows))

        let options = self.options(env: env)

        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day,
            options: options)
        #expect(wide.summary?.totalTokens == 39)

        let appendedTurnWithoutUsage: [String: Any] = [
            "type": "event_msg",
            "timestamp": env.isoString(for: day.addingTimeInterval(4)),
            "payload": ["type": "task_started", "turn_id": "turn-without-usage"],
        ]
        try env.jsonl(archiveRows + [appendedTurnWithoutUsage])
            .write(to: archiveURL, atomically: true, encoding: .utf8)

        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(narrow.summary?.totalTokens == 17)

        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let archiveEntry = cache.files.first {
            URL(fileURLWithPath: $0.key).lastPathComponent == archiveURL.lastPathComponent
        }
        let archiveUsage = try #require(
            archiveEntry?.value,
            "cache keys: \(cache.files.keys.sorted())")
        let olderDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: olderDay)
        let olderPacked = try #require(archiveUsage.days[olderDayKey]?.values.first)
        #expect(olderPacked == [20, 0, 2])
    }

    @Test
    func `codex narrow rowless rescan retains cached days outside scan window`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let olderDay = try env.makeLocalNoon(year: 2026, month: 6, day: 10)
        let day = try env.makeLocalNoon(year: 2026, month: 6, day: 28)
        let model = "openai/gpt-5.5"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let olderDayEvents = SessionEvents(env: env, day: olderDay, model: model)
        let sessionMeta: [String: Any] = [
            "type": "session_meta",
            "payload": ["session_id": "sess-narrow-rowless-rescan"],
        ]
        let currentContext = self.codexTurnContext(timestamp: env.isoString(for: day), model: model)
        let currentTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": env.isoString(for: day),
            "payload": ["type": "task_started", "turn_id": "turn-current"],
        ]
        let currentUsage = dayEvents.token(1, last: (10, 0, 1))
        let olderContext = self.codexTurnContext(timestamp: env.isoString(for: olderDay), model: model)
        let olderTurn: [String: Any] = [
            "type": "event_msg",
            "timestamp": env.isoString(for: olderDay),
            "payload": ["type": "task_started", "turn_id": "turn-older"],
        ]
        let olderUsage = olderDayEvents.token(1, last: (20, 0, 2))

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "active-narrow-rowless-rescan.jsonl",
            contents: env.jsonl([sessionMeta, currentContext, currentTurn, currentUsage]))
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let archiveURL = try env.writeCodexArchivedSessionFile(
            filename: "rollout-\(dayKey)T12-00-00-narrow-rowless-rescan.jsonl",
            contents: env.jsonl([
                sessionMeta,
                currentContext,
                currentTurn,
                currentUsage,
                olderContext,
                olderTurn,
                olderUsage,
            ]))

        let options = self.options(env: env)

        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: olderDay,
            until: day,
            now: day,
            options: options)
        #expect(wide.summary?.totalTokens == 33)

        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let archivePath = try #require(cache.files.keys.first {
            URL(fileURLWithPath: $0).lastPathComponent == archiveURL.lastPathComponent
        })
        cache.files[archivePath]?.codexRows = nil
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)

        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: day.addingTimeInterval(1),
            options: options)
        #expect(narrow.summary?.totalTokens == 11)

        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let archiveUsage = try #require(cache.files[archivePath])
        let olderDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: olderDay)
        let olderPacked = try #require(archiveUsage.days[olderDayKey]?.values.first)
        #expect(olderPacked == [20, 0, 2])
    }

    @Test
    func `codex daily report includes long lived sessions stored under older date partitions`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let fileDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let reportDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let reportDayEvents = SessionEvents(env: env, day: reportDay, model: model)

        _ = try env.writeCodexSessionFile(
            day: fileDay,
            filename: "rollout-2026-02-27T11-29-28-cross-day.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: "cross-day-session"),
                self.codexTurnContext(timestamp: env.isoString(for: reportDay), model: model),
                reportDayEvents.token(1, total: (100, 20, 10)),
            ]))

        let options = self.options(env: env)

        let report = self.dailyReport(day: reportDay, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 100)
        #expect(report.data[0].outputTokens == 10)
        #expect(report.data[0].totalTokens == 110)
    }

    @Test
    func `codex cold cache includes very old active date partition session`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let fileDay = try env.makeLocalNoon(year: 2026, month: 1, day: 1)
        let reportDay = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let model = "openai/gpt-5.2-codex"
        let reportDayEvents = SessionEvents(env: env, day: reportDay, model: model)

        let fileURL = try env.writeCodexSessionFile(
            day: fileDay,
            filename: "rollout-2026-01-01T11-29-28-active.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: fileDay), model: model),
                reportDayEvents.token(1, last: (70, 20, 7)),
            ]))
        try FileManager.default.setAttributes([.modificationDate: reportDay], ofItemAtPath: fileURL.path)

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let report = self.dailyReport(day: reportDay, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].totalTokens == 77)
    }

    @Test
    func `codex cold cache includes recent legacy file in mixed root`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let reportDay = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let model = "openai/gpt-5.2-codex"
        let reportDayEvents = SessionEvents(env: env, day: reportDay, model: model)
        _ = try env.writeCodexSessionFile(
            day: reportDay,
            filename: "partitioned.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: reportDay), model: model),
                reportDayEvents.token(1, last: (1, 0, 1)),
            ]))

        let legacyDir = env.codexSessionsRoot.appendingPathComponent("project/subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyURL = legacyDir.appendingPathComponent("legacy-active.jsonl")
        try env.jsonl([
            self.codexTurnContext(timestamp: env.isoString(for: reportDay), model: model),
            reportDayEvents.token(2, last: (30, 10, 3)),
        ]).write(to: legacyURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: reportDay], ofItemAtPath: legacyURL.path)

        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0

        let report = self.dailyReport(day: reportDay, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].totalTokens == 35)
    }

    @Test
    func `codex forked child subtracts parent totals at fork timestamp`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let parentTs0 = env.isoString(for: parentDay)
        let childForkTs = env.isoString(for: parentDay.addingTimeInterval(2.5))

        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent"
        let childSessionId = "sess-child"

        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-27T11-29-28-\(parentSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: parentSessionId),
                self.codexTurnContext(timestamp: parentTs0, model: model),
                parentDayEvents.token(1, total: (10, 2, 1)),
                parentDayEvents.token(2, total: (20, 5, 2)),
                parentDayEvents.token(3, total: (30, 8, 3)),
            ]))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: childForkTs),
                self.codexTurnContext(timestamp: childDay.ISO8601Format(), model: model),
                childDayEvents.token(1, total: (20, 5, 2)),
                childDayEvents.token(2, total: (27, 7, 4)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: childDay, options: options)

        let expectedCost = CostUsagePricing.codexCostUSD(
            model: "gpt-5.2-codex",
            inputTokens: 7,
            cachedInputTokens: 2,
            outputTokens: 2)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 7)
        #expect(report.data[0].outputTokens == 2)
        #expect(report.data[0].totalTokens == 9)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    @Test
    func `codex warm cache invalidates fork when parent baseline and child file change`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 1)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent-growing"
        let childSessionId = "sess-child-cached"
        let forkTimestamp = env.isoString(for: parentDay.addingTimeInterval(3))
        let parentMetadata: [String: Any] = [
            "type": "session_meta",
            "payload": ["id": parentSessionId],
        ]
        let firstParentUsage = parentDayEvents.token(1, total: (20, 5, 2))

        let parentURL = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-01T12-00-00-\(parentSessionId).jsonl",
            contents: env.jsonl([
                parentMetadata,
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                firstParentUsage,
            ]))
        try FileManager.default.setAttributes([.modificationDate: parentDay], ofItemAtPath: parentURL.path)

        let childURL = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T12-00-00-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: forkTimestamp),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (20, 5, 2)),
                childDayEvents.token(2, total: (30, 8, 3)),
                childDayEvents.token(3, total: (37, 10, 5)),
            ]))

        let options = self.options(env: env)

        let first = self.dailyReport(day: childDay, options: options)
        #expect(first.data.first?.inputTokens == 17)
        #expect(first.data.first?.cacheReadTokens == 5)
        #expect(first.data.first?.outputTokens == 3)

        try env.jsonl([
            parentMetadata,
            self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
            firstParentUsage,
            parentDayEvents.token(2, total: (30, 8, 3)),
        ]).write(to: parentURL, atomically: true, encoding: .utf8)
        let childHandle = try FileHandle(forWritingTo: childURL)
        try childHandle.seekToEnd()
        try childHandle.write(contentsOf: Data(env.jsonl([
            childDayEvents.token(4, total: (40, 12, 6)),
        ]).utf8))
        try childHandle.close()

        let second = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: childDay,
            until: childDay,
            now: childDay.addingTimeInterval(1),
            options: options)

        #expect(second.data.count == 1)
        #expect(second.data[0].inputTokens == 10)
        #expect(second.data[0].cacheReadTokens == 4)
        #expect(second.data[0].outputTokens == 3)
    }

    @Test
    func `codex warm cache invalidates fork when missing parent appears`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 1)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent-appears"
        let childSessionId = "sess-child-waiting"
        let forkTimestamp = env.isoString(for: parentDay.addingTimeInterval(2))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T12-00-00-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: forkTimestamp),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (20, 5, 2)),
                childDayEvents.token(2, total: (30, 8, 3)),
                childDayEvents.token(3, total: (37, 10, 5), last: (7, 2, 2)),
            ]))

        let options = self.options(env: env)

        let withoutParent = self.dailyReport(day: childDay, options: options)
        #expect(withoutParent.data.isEmpty)

        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-01T12-00-00-\(parentSessionId).jsonl",
            contents: env.jsonl([
                ["type": "session_meta", "payload": ["id": parentSessionId]],
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (20, 5, 2)),
            ]))

        let withParent = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: childDay,
            until: childDay,
            now: childDay.addingTimeInterval(1),
            options: options)
        #expect(withParent.data.first?.inputTokens == 17)
        #expect(withParent.data.first?.cacheReadTokens == 5)
        #expect(withParent.data.first?.outputTokens == 3)
    }

    @Test
    func `codex warm cache invalidates fork when parent file selection changes`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 1)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent-replaced"
        let childSessionId = "sess-child-rebased"
        let forkTimestamp = env.isoString(for: parentDay.addingTimeInterval(3))
        let parentMetadata: [String: Any] = [
            "type": "session_meta",
            "payload": ["id": parentSessionId],
        ]

        let firstParentURL = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-01T11-00-00-\(parentSessionId).jsonl",
            contents: env.jsonl([
                parentMetadata,
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (20, 5, 2)),
            ]))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T12-00-00-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: forkTimestamp),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (20, 5, 2)),
                childDayEvents.token(2, total: (30, 8, 3)),
                childDayEvents.token(3, total: (37, 10, 5)),
            ]))

        let options = self.options(env: env)

        let first = self.dailyReport(day: childDay, options: options)
        #expect(first.data.first?.inputTokens == 17)
        #expect(first.data.first?.cacheReadTokens == 5)
        #expect(first.data.first?.outputTokens == 3)

        try FileManager.default.removeItem(at: firstParentURL)
        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-01T12-00-00-\(parentSessionId).jsonl",
            contents: env.jsonl([
                parentMetadata,
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (30, 8, 3)),
            ]))

        let second = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: childDay,
            until: childDay,
            now: childDay.addingTimeInterval(1),
            options: options)
        #expect(second.data.first?.inputTokens == 7)
        #expect(second.data.first?.cacheReadTokens == 2)
        #expect(second.data.first?.outputTokens == 2)
    }

    @Test
    func `codex parent dependency key stays bound to parsed snapshots`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 1)
        let model = "openai/gpt-5.2-codex"
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent-key-binding"
        let metadata: [String: Any] = [
            "type": "session_meta",
            "payload": ["id": parentSessionId],
        ]
        let parentURL = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-01T12-00-00-\(parentSessionId).jsonl",
            contents: env.jsonl([
                metadata,
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (20, 5, 2)),
            ]))
        let fileIndex = CostUsageScanner.CodexSessionFileIndex(files: [parentURL], roots: [])
        let resolver = CostUsageScanner.CodexInheritedTotalsResolver(
            fileIndex: fileIndex,
            checkCancellation: nil)

        _ = try resolver.inheritedTotals(
            for: parentSessionId,
            atOrBefore: env.isoString(for: parentDay.addingTimeInterval(2)))
        let parsedDependencyKey = resolver.dependencyKeyUsed(for: parentSessionId)

        try env.jsonl([
            metadata,
            self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
            parentDayEvents.token(1, total: (30, 8, 3)),
        ]).write(to: parentURL, atomically: true, encoding: .utf8)

        #expect(parsedDependencyKey != nil)
        #expect(try resolver.currentDependencyKey(for: parentSessionId) != parsedDependencyKey)
        #expect(resolver.dependencyKeyUsed(for: parentSessionId) == parsedDependencyKey)
    }

    @Test
    func `codex unstable parent snapshot keeps fork dependency uncached`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 1)
        let parentSessionId = "sess-parent-unstable"
        let model = "openai/gpt-5.2-codex"
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let metadata: [String: Any] = [
            "type": "session_meta",
            "payload": ["id": parentSessionId],
        ]
        let firstContents = try env.jsonl([
            metadata,
            self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
            parentDayEvents.token(1, total: (20, 5, 2)),
        ])
        let secondContents = try env.jsonl([
            metadata,
            self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
            parentDayEvents.token(1, total: (21, 5, 2)),
        ])
        let parentURL = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-01T12-00-00-\(parentSessionId).jsonl",
            contents: firstContents)
        let fileIndex = CostUsageScanner.CodexSessionFileIndex(
            files: [parentURL],
            roots: [],
            cachedSessionFiles: [parentSessionId: parentURL])
        var mutationCount = 0
        let resolver = CostUsageScanner.CodexInheritedTotalsResolver(
            fileIndex: fileIndex,
            checkCancellation: {
                mutationCount += 1
                let contents = mutationCount.isMultiple(of: 2) ? firstContents : secondContents
                try contents.write(to: parentURL, atomically: true, encoding: .utf8)
            })

        let baseline = try resolver.inheritedTotals(
            for: parentSessionId,
            atOrBefore: env.isoString(for: parentDay.addingTimeInterval(2)))
        if case .resolved = baseline {
            Issue.record("Expected an unstable parent snapshot to stay unresolved")
        }
        #expect(resolver.dependencyKeyUsed(for: parentSessionId) == nil)
        #expect(CostUsageScanner.codexForkBaselineDependencyKey(
            parentSessionId: parentSessionId,
            dependsOnParentTotals: true,
            inheritedResolver: resolver) == nil)
    }

    @Test
    func `codex forked child skips cumulative totals when parent session is missing`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let missingParentSessionId = "sess-parent-deleted"
        let childSessionId = "sess-child-deleted-parent"
        let forkTs = env.isoString(for: parentDay.addingTimeInterval(2.5))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: missingParentSessionId,
                    forkTimestamp: forkTs),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (1_000_000, 100_000, 10000)),
                childDayEvents.token(2, total: (1_000_120, 100_010, 10020)),
                childDayEvents.token(3, total: (1_000_140, 100_012, 10023), last: (20, 2, 3)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: childDay, options: options)

        #expect(report.data.isEmpty)
    }

    @Test
    func `codex fork with total usage ignores replayed last snapshots`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(iso0)-child-session.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    timestamp: iso0,
                    id: "child-session",
                    forkedFromID: "parent-session",
                    forkTimestamp: iso0),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (1000, 900, 100), last: (1000, 900, 100)),
                dayEvents.token(2, total: (1100, 920, 110), last: (40, 20, 5)),
                dayEvents.token(3, total: (1100, 920, 110), last: (40, 20, 5)),
            ]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: range,
            inheritedTotalsResolver: { parentSessionId, forkedAt in
                #expect(parentSessionId == "parent-session")
                #expect(forkedAt == iso0)
                return .resolved(.init(input: 1000, cached: 900, output: 100))
            })

        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let normalized = CostUsagePricing.normalizeCodexModel(model)
        let packed = parsed.days[dayKey]?[normalized] ?? []
        #expect(packed.count >= 3)
        #expect(packed[0] == 100)
        #expect(packed[1] == 20)
        #expect(packed[2] == 10)
        #expect(parsed.rows.count == 1)
        #expect(parsed.rows.first?.input == 100)
        #expect(parsed.rows.first?.cached == 20)
        #expect(parsed.rows.first?.output == 10)
    }

    @Test(arguments: [false, true])
    func `codex explicit subagent metadata preserves restarted usage across lookahead`(lateMetadata: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 7, day: 14)
        let forkTimestamp = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let events = SessionEvents(env: env, day: day, model: model)
        var payload: [String: Any] = [
            "id": "child-session", "forked_from_id": "parent-session",
            "source": ["subagent": ["thread_spawn": ["parent_thread_id": "parent-session"]]],
        ]
        payload[lateMetadata ? "timestamp" : "parent_thread_id"] = lateMetadata ? forkTimestamp : "parent-session"
        let metadata: [String: Any] = ["type": "session_meta", "timestamp": forkTimestamp, "payload": payload]
        var lines = [
            self.codexTurnContext(timestamp: forkTimestamp, model: model),
            events.token(1, total: (14700, 12000, 700), last: lateMetadata ? nil : (14700, 12000, 700)),
            events.token(2, total: (62200, 51000, 3200), last: (47500, 39000, 2500)),
        ]
        lines.insert(metadata, at: lateMetadata ? 2 : 0)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(forkTimestamp)-\(lateMetadata ? "late-child-session" : "child-session").jsonl",
            contents: env.jsonl(lines))
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            inheritedTotalsResolver: { parentSessionID, forkedAt in
                #expect(parentSessionID == "parent-session")
                #expect(forkedAt == forkTimestamp)
                return .resolved(.init(input: 60_000_000, cached: 48_000_000, output: 3_000_000))
            })
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        #expect(parsed.days[dayKey]?[CostUsagePricing.normalizeCodexModel(model)] == [62200, 51000, 3200])
    }

    @Test(arguments: ["continued-child-session", "nested-source-child", "last-only-child"])
    func `codex parent provenance distinguishes forks from independent subagents`(scenario: String) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 7, day: 14)
        let forkTimestamp = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let events = SessionEvents(env: env, day: day, model: model)
        let fork = scenario == "continued-child-session"
        let missingParent = scenario == "nested-source-child"
        let parent = missingParent ? "missing-parent" : "parent-session"
        var payload: [String: Any] = [
            "id": "child-session", "forked_from_id": parent, "timestamp": forkTimestamp,
        ]
        if fork {
            payload["parent_thread_id"] = parent
        } else {
            payload["source"] = ["subagent": ["thread_spawn": ["parent_thread_id": parent]]]
        }
        let total: Usage? = fork ? (1001, 900, 101) : missingParent ? (1000, 900, 100) : nil
        let last: Usage = fork ? (1, 0, 1) : missingParent ? (1000, 900, 100) : (10, 2, 1)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(forkTimestamp)-\(scenario).jsonl",
            contents: env.jsonl([
                ["type": "session_meta", "timestamp": forkTimestamp, "payload": payload],
                self.codexTurnContext(timestamp: forkTimestamp, model: model),
                events.token(1, total: total, last: last),
            ]))
        var resolvedParent = false
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            inheritedTotalsResolver: { _, _ in
                resolvedParent = true
                return missingParent ? .unresolved : .resolved(.init(input: 1000, cached: 900, output: 100))
            })
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        #expect(parsed.days[dayKey]?[CostUsagePricing.normalizeCodexModel(model)] == [
            last.input,
            last.cached,
            last.output,
        ])
        #expect(resolvedParent == fork)
    }

    @Test
    func `codex subagent provenance matrix preserves explicit source and parser parity`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 7, day: 14)
        let forkTimestamp = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        typealias ProvenanceCase = (
            input: (name: String, source: Any, parentThreadId: String?, forceFallback: Bool),
            expected: (tokens: [Int], resolvesParent: Bool))
        let cases: [ProvenanceCase] = [
            (("explicit-cli", "cli", "parent-session", false), ([50, 10, 5], true)),
            (("bare-subagent", "subagent", nil, false), ([1050, 910, 105], false)),
            (("fast-unit-subagent", ["subagent": "review"], nil, false), ([1050, 910, 105], false)),
            (("fallback-unit-subagent", ["subagent": "review"], nil, true), ([1050, 910, 105], false)),
        ]

        for testCase in cases {
            var payload: [String: Any] = [
                "id": "child-\(testCase.input.name)",
                "forked_from_id": "parent-session",
                "timestamp": forkTimestamp,
                "source": testCase.input.source,
            ]
            if let parentThreadId = testCase.input.parentThreadId {
                payload["parent_thread_id"] = parentThreadId
            }
            var metadata = try env.jsonl([[
                "type": "session_meta",
                "timestamp": forkTimestamp,
                "payload": payload,
            ]])
            if testCase.input.forceFallback {
                metadata = metadata.replacingOccurrences(of: "\"type\"", with: "\"ty\\u0070e\"")
            }
            let events = try env.jsonl([
                self.codexTurnContext(timestamp: forkTimestamp, model: model),
                dayEvents.token(1, total: (1050, 910, 105), last: (50, 10, 5)),
            ])
            let fileURL = try env.writeCodexSessionFile(
                day: day,
                filename: "rollout-\(forkTimestamp)-\(testCase.input.name).jsonl",
                contents: metadata + "\n" + events)

            var resolvedParent = false
            let parsed = CostUsageScanner.parseCodexFile(
                fileURL: fileURL,
                range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
                inheritedTotalsResolver: { parentSessionId, _ in
                    resolvedParent = true
                    #expect(parentSessionId == "parent-session")
                    return .resolved(.init(input: 1000, cached: 900, output: 100))
                })

            let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
            let normalized = CostUsagePricing.normalizeCodexModel(model)
            #expect(parsed.days[dayKey]?[normalized] == testCase.expected.tokens)
            #expect(resolvedParent == testCase.expected.resolvesParent)
        }
    }

    @Test
    func `codex daily report sums parent and restarted subagent totals`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 7, day: 14)
        let parentTimestamp = env.isoString(for: day)
        let forkDate = day.addingTimeInterval(3)
        let forkTimestamp = env.isoString(for: forkDate)
        let model = "openai/gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let forkDateEvents = SessionEvents(env: env, day: forkDate, model: model)
        let projectPath = "/tmp/codexbar-2193-project"

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(parentTimestamp)-parent-session.jsonl",
            contents: env.jsonl([
                [
                    "type": "session_meta",
                    "id": "parent-session",
                    "timestamp": parentTimestamp,
                    "payload": [
                        "session_id": "shared-agent-tree",
                        "timestamp": parentTimestamp,
                        "cwd": projectPath,
                    ],
                ],
                self.codexTurnContext(timestamp: parentTimestamp, model: model),
                dayEvents.token(
                    1,
                    total: (60_000_000, 48_000_000, 3_000_000),
                    last: (60_000_000, 48_000_000, 3_000_000)),
            ]))
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(forkTimestamp)-child-session.jsonl",
            contents: env.jsonl([
                [
                    "type": "session_meta",
                    "id": "child-session",
                    "timestamp": forkTimestamp,
                    "payload": [
                        "session_id": "shared-agent-tree",
                        "forked_from_id": "parent-session",
                        "parent_thread_id": "parent-session",
                        "timestamp": forkTimestamp,
                        "cwd": projectPath,
                        "source": [
                            "subagent": [
                                "thread_spawn": ["parent_thread_id": "parent-session"],
                            ],
                        ],
                    ],
                ],
                self.codexTurnContext(timestamp: forkTimestamp, model: model),
                forkDateEvents.token(1, total: (14700, 12000, 700), last: (14700, 12000, 700)),
                forkDateEvents.token(2, total: (62200, 51000, 3200), last: (47500, 39000, 2500)),
            ]))

        var options = self.options(env: env)
        let coldReport = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: forkDate.addingTimeInterval(3),
            options: options)
        let warmReport = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: forkDate.addingTimeInterval(4),
            options: options)
        options.forceRescan = true
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: day,
            until: day,
            now: forkDate.addingTimeInterval(5),
            options: options)

        #expect(coldReport.data.first?.totalTokens == 63_065_400)
        #expect(warmReport.data.first?.totalTokens == 63_065_400)
        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 60_062_200)
        #expect(report.data[0].cacheReadTokens == 48_051_000)
        #expect(report.data[0].outputTokens == 3_003_200)
        #expect(report.data[0].totalTokens == 63_065_400)
        let parentCost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 60_000_000,
            cachedInputTokens: 48_000_000,
            outputTokens: 3_000_000) ?? 0
        let childCost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 62200,
            cachedInputTokens: 51000,
            outputTokens: 3200) ?? 0
        let expectedCost = parentCost + childCost
        #expect(abs((report.data[0].costUSD ?? 0) - expectedCost) < 0.000001)

        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let childUsage = try #require(cache.files.values.first(where: { $0.sessionId == "child-session" }))
        #expect(childUsage.forkBaselineDependencyKey == CostUsageScanner.codexForkDependencyNotRequiredKey)
        let projects = CostUsageScanner.buildCodexProjectBreakdownsFromCache(
            cache: cache,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            modelsDevCacheRoot: env.cacheRoot)
        let project = try #require(projects.first(where: { $0.path == projectPath }))
        #expect(project.totalTokens == 63_065_400)
        #expect(abs((project.totalCostUSD ?? 0) - expectedCost) < 0.000001)
    }

    @Test
    func `codex fork skips last usage when parent baseline is unresolved`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(iso0)-missing-parent.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    timestamp: iso0,
                    id: "child-session",
                    forkedFromID: "missing-parent",
                    forkTimestamp: iso0),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (1000, 900, 100), last: (1000, 900, 100)),
            ]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: range,
            inheritedTotalsResolver: { parentSessionId, _ in
                #expect(parentSessionId == "missing-parent")
                return .unresolved
            })

        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let normalized = CostUsagePricing.normalizeCodexModel(model)
        #expect(parsed.days[dayKey]?[normalized] == nil)
        #expect(parsed.rows.isEmpty)
    }

    @Test
    func `codex unresolved fork remains fail closed after later total and last rows`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let iso0 = env.isoString(for: day)
        let model = "openai/gpt-5.4"
        let dayEvents = SessionEvents(env: env, day: day, model: model)

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-\(iso0)-missing-parent-replay.jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    timestamp: iso0,
                    id: "child-session",
                    forkedFromID: "missing-parent",
                    forkTimestamp: iso0),
                self.codexTurnContext(timestamp: iso0, model: model),
                dayEvents.token(1, total: (1000, 900, 100)),
                dayEvents.token(2, total: (1020, 905, 105), last: (20, 5, 5)),
                dayEvents.token(3, total: (1020, 905, 105), last: (20, 5, 5)),
                dayEvents.token(4, total: (1030, 907, 108), last: (10, 2, 3)),
            ]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)
        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: range,
            inheritedTotalsResolver: { parentSessionId, _ in
                #expect(parentSessionId == "missing-parent")
                return .unresolved
            })

        #expect(parsed.days.isEmpty)
        #expect(parsed.rows.isEmpty)
    }

    @Test
    func `codex empty fork parent id still counts cumulative totals`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let dayEvents = SessionEvents(env: env, day: day, model: model)
        let sessionId = "sess-empty-fork-parent"

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-2026-03-11T11-30-27-\(sessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: sessionId,
                    forkedFromID: "",
                    forkTimestamp: env.isoString(for: day)),
                self.codexTurnContext(timestamp: env.isoString(for: day.addingTimeInterval(1)), model: model),
                dayEvents.token(2, total: (100, 10, 5)),
                dayEvents.token(3, total: (125, 12, 8)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 125)
        #expect(report.data[0].outputTokens == 8)
        #expect(report.data[0].totalTokens == 133)
    }

    @Test
    func `codex forked child inherits counted parent totals when totals diverge`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent-diverged"
        let childSessionId = "sess-child-diverged"
        let forkTs = env.isoString(for: parentDay.addingTimeInterval(2.5))

        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-27T11-29-28-\(parentSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: parentSessionId),
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (100, 0, 0), last: (100, 0, 0)),
                parentDayEvents.token(2, total: (1000, 0, 0), last: (40, 0, 0)),
            ]))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: forkTs),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (140, 0, 0)),
                childDayEvents.token(2, total: (170, 0, 0)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: childDay, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 30)
        #expect(report.data[0].totalTokens == 30)
    }

    struct ForkReplayCase: Sendable {
        let suffix: String
        let parent: [Usage]
        let child: [(total: Usage?, last: Usage?)]
        let metadataIndex: Int
        let forkSeconds: TimeInterval
        let expected: Usage
    }

    @Test(arguments: [
        ForkReplayCase(
            suffix: "last",
            parent: [(10, 2, 1), (20, 5, 2)],
            child: [(nil, (10, 2, 1)), (nil, (10, 3, 1)), (nil, (7, 2, 2))],
            metadataIndex: 0,
            forkSeconds: 2.5,
            expected: (7, 2, 2)),
        ForkReplayCase(
            suffix: "prefix",
            parent: [(10, 2, 1), (20, 5, 2), (30, 8, 3)],
            child: [
                ((10, 2, 1), nil),
                ((20, 5, 2), nil),
                ((30, 8, 3), nil),
                ((30, 8, 3), nil),
                ((35, 9, 4), nil),
                ((42, 11, 5), nil),
            ],
            metadataIndex: 0,
            forkSeconds: 5,
            expected: (12, 3, 2)),
        ForkReplayCase(
            suffix: "late-meta",
            parent: [(10, 2, 1), (20, 5, 2), (30, 8, 3)],
            child: [
                ((10, 2, 1), nil),
                ((20, 5, 2), nil),
                ((30, 8, 3), nil),
                ((35, 9, 4), nil),
                ((42, 11, 5), nil),
            ],
            metadataIndex: 4,
            forkSeconds: 5,
            expected: (12, 3, 2)),
    ])
    func `codex fork replay counts only new child usage`(testCase: ForkReplayCase) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let parentID = "sess-parent-" + testCase.suffix
        let childID = "sess-child-" + testCase.suffix
        let parent = SessionEvents(env: env, day: parentDay, model: model)
        let child = SessionEvents(env: env, day: childDay, model: model)
        let parentEvents = [
            self.codexSessionMeta(id: parentID),
            self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
        ] + testCase.parent.enumerated().map { parent.token(TimeInterval($0.offset + 1), total: $0.element) }
        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-27T11-29-28-\(parentID).jsonl",
            contents: env.jsonl(parentEvents))
        let contextTimestamp = testCase.suffix == "last" ? childDay.ISO8601Format() : env.isoString(for: childDay)
        var childEvents = [self.codexTurnContext(timestamp: contextTimestamp, model: model)]
            + testCase.child.enumerated().map { child.token(
                TimeInterval($0.offset + 1),
                total: $0.element.total,
                last: $0.element.last) }
        childEvents.insert(
            self.codexSessionMeta(
                id: childID,
                forkedFromID: parentID,
                forkTimestamp: env.isoString(for: parentDay.addingTimeInterval(testCase.forkSeconds))),
            at: testCase.metadataIndex)
        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childID).jsonl",
            contents: env.jsonl(childEvents))
        var options = self.options(env: env)
        options.forceRescan = true
        let report = self.dailyReport(day: childDay, options: options)
        let expectedCost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: testCase.expected.input,
            cachedInputTokens: testCase.expected.cached,
            outputTokens: testCase.expected.output)
        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == testCase.expected.input)
        #expect(report.data[0].outputTokens == testCase.expected.output)
        #expect(report.data[0].totalTokens == testCase.expected.input + testCase.expected.output)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    @Test
    func `codex forked child resolves parent when parent session file is a symlink`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let parentSessionId = "sess-parent-symlink"
        let childSessionId = "sess-child-symlink"
        let forkTs = env.isoString(for: parentDay.addingTimeInterval(3))

        let parentContents = try env.jsonl([
            self.codexSessionMeta(
                id: parentSessionId),
            self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
            parentDayEvents.token(1, total: (10, 2, 1)),
            parentDayEvents.token(2, total: (20, 5, 2)),
        ])

        let parentTarget = env.root.appendingPathComponent("parent-target.jsonl", isDirectory: false)
        try parentContents.write(to: parentTarget, atomically: true, encoding: .utf8)

        let comps = Calendar.current.dateComponents([.year, .month, .day], from: parentDay)
        let parentDir = env.codexSessionsRoot
            .appendingPathComponent(String(format: "%04d", comps.year ?? 1970), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", comps.month ?? 1), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", comps.day ?? 1), isDirectory: true)
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let parentLink = parentDir.appendingPathComponent(
            "rollout-2026-02-27T11-29-28-\(parentSessionId).jsonl",
            isDirectory: false)
        try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: parentTarget)

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: forkTs),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (20, 5, 2)),
                childDayEvents.token(2, total: (27, 7, 4)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: childDay, options: options)

        let expectedCost = CostUsagePricing.codexCostUSD(
            model: "gpt-5.2-codex",
            inputTokens: 7,
            cachedInputTokens: 2,
            outputTokens: 2)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 7)
        #expect(report.data[0].outputTokens == 2)
        #expect(report.data[0].totalTokens == 9)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    @Test
    func `codex forked child resolves parent by exact session meta id`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentDayEvents = SessionEvents(env: env, day: parentDay, model: model)
        let wantedParentSessionId = "sess-parent-exact"
        let wrongParentSessionId = "sess-parent-exact-extra"
        let childSessionId = "sess-child-exact"
        let forkTs = env.isoString(for: parentDay.addingTimeInterval(3))

        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-27T11-29-28-\(wrongParentSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: wrongParentSessionId),
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (1000, 100, 100)),
            ]))

        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-27T11-29-29-\(wantedParentSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: wantedParentSessionId),
                self.codexTurnContext(timestamp: env.isoString(for: parentDay), model: model),
                parentDayEvents.token(1, total: (20, 5, 2)),
                parentDayEvents.token(2, total: (30, 8, 3)),
            ]))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: wantedParentSessionId,
                    forkTimestamp: forkTs),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (35, 9, 4)),
                childDayEvents.token(2, total: (42, 11, 5)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: childDay, options: options)

        let expectedCost = CostUsagePricing.codexCostUSD(
            model: "gpt-5.2-codex",
            inputTokens: 12,
            cachedInputTokens: 3,
            outputTokens: 2)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 12)
        #expect(report.data[0].outputTokens == 2)
        #expect(report.data[0].totalTokens == 14)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    @Test
    func `codex forked child compares parent snapshots by parsed timestamp`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let parentDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let childDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let childDayEvents = SessionEvents(env: env, day: childDay, model: model)
        let parentSessionId = "sess-parent-timestamp"
        let childSessionId = "sess-child-timestamp"

        _ = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-02-27T11-29-28-\(parentSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: parentSessionId),
                self.codexTurnContext(timestamp: "2026-02-27T23:59:58Z", model: model),
                Self.codexTokenCount(
                    timestamp: "2026-02-27T23:59:59Z",
                    model: model,
                    total: (input: 20, cached: 5, output: 2)),
                Self.codexTokenCount(
                    timestamp: "2026-02-28T00:00:01Z",
                    model: model,
                    total: (input: 100, cached: 20, output: 10)),
            ]))

        _ = try env.writeCodexSessionFile(
            day: childDay,
            filename: "rollout-2026-03-11T11-30-27-\(childSessionId).jsonl",
            contents: env.jsonl([
                self.codexSessionMeta(
                    id: childSessionId,
                    forkedFromID: parentSessionId,
                    forkTimestamp: "2026-02-28T08:00:00+08:00"),
                self.codexTurnContext(timestamp: env.isoString(for: childDay), model: model),
                childDayEvents.token(1, total: (25, 7, 4)),
                childDayEvents.token(2, total: (30, 10, 6)),
            ]))

        var options = self.options(env: env)
        options.forceRescan = true

        let report = self.dailyReport(day: childDay, options: options)

        let expectedCost = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: 10,
            cachedInputTokens: 5,
            outputTokens: 4)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 10)
        #expect(report.data[0].outputTokens == 4)
        #expect(report.data[0].totalTokens == 14)
        #expect(abs((report.data[0].costUSD ?? 0) - (expectedCost ?? 0)) < 0.000001)
    }

    @Test
    func `codex first refresh keeps unrelated archived sessions out of cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let reportDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let archivedDay = try env.makeLocalNoon(year: 2025, month: 1, day: 1)
        let model = "openai/gpt-5.2-codex"
        let archivedDayEvents = SessionEvents(env: env, day: archivedDay, model: model)
        let reportDayEvents = SessionEvents(env: env, day: reportDay, model: model)

        _ = try env.writeCodexSessionFile(
            day: reportDay,
            filename: "rollout-2026-03-11T11-30-27-session-recent.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: reportDay), model: model),
                reportDayEvents.token(1, last: (7, 2, 2)),
            ]))

        let archivedURL = try env.writeCodexArchivedSessionFile(
            filename: "rollout-2025-01-01T12-00-00-session-archived.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: archivedDay), model: model),
                archivedDayEvents.token(1, last: (100, 10, 5)),
            ]))
        try FileManager.default.setAttributes(
            [.modificationDate: archivedDay],
            ofItemAtPath: archivedURL.path)

        let options = self.options(env: env)

        let report = self.dailyReport(day: reportDay, options: options)

        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)

        #expect(report.data.count == 1)
        #expect(cache.files.keys.contains { $0.hasSuffix("session-recent.jsonl") })
        #expect(!cache.files.keys.contains(archivedURL.path))
    }

    @Test
    func `codex root switch reloads long lived sessions from older partitions`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        func writeSessionFile(
            root: URL,
            day: Date,
            filename: String,
            contents: String) throws -> URL
        {
            let comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
            let dir = root
                .appendingPathComponent(String(format: "%04d", comps.year ?? 1970), isDirectory: true)
                .appendingPathComponent(String(format: "%02d", comps.month ?? 1), isDirectory: true)
                .appendingPathComponent(String(format: "%02d", comps.day ?? 1), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(filename, isDirectory: false)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        let fileDay = try env.makeLocalNoon(year: 2026, month: 2, day: 27)
        let reportDay = try env.makeLocalNoon(year: 2026, month: 3, day: 11)
        let model = "openai/gpt-5.2-codex"
        let reportDayEvents = SessionEvents(env: env, day: reportDay, model: model)
        let otherSessionsRoot = env.root
            .appendingPathComponent("other-codex-home", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: otherSessionsRoot, withIntermediateDirectories: true)

        let oldRootURL = try env.writeCodexSessionFile(
            day: reportDay,
            filename: "rollout-2026-03-11T11-30-27-session-old-root.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: reportDay), model: model),
                reportDayEvents.token(1, last: (7, 2, 2)),
            ]))

        _ = try writeSessionFile(
            root: otherSessionsRoot,
            day: fileDay,
            filename: "rollout-2026-02-27T11-30-27-session-new-root.jsonl",
            contents: env.jsonl([
                self.codexTurnContext(timestamp: env.isoString(for: reportDay), model: model),
                reportDayEvents.token(1, last: (10, 5, 4)),
            ]))

        var firstOptions = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot)
        firstOptions.refreshMinIntervalSeconds = 0

        _ = self.dailyReport(day: reportDay, options: firstOptions)

        var secondOptions = CostUsageScanner.Options(
            codexSessionsRoot: otherSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot)
        secondOptions.refreshMinIntervalSeconds = 0

        let secondReport = self.dailyReport(day: reportDay, options: secondOptions)

        let cache = CostUsageStoreAccess.read(
            cacheRoot: env.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: secondOptions))
        let retained = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)

        #expect(secondReport.data.count == 1)
        #expect(secondReport.data[0].inputTokens == 10)
        #expect(secondReport.data[0].outputTokens == 4)
        #expect(secondReport.data[0].totalTokens == 14)
        #expect(!cache.files.keys.contains(oldRootURL.path))
        #expect(retained.files.keys.contains(oldRootURL.path))
    }

    @Test
    func `claude daily report parses usage and caches`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)

        let assistant: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "message": [
                "model": "claude-sonnet-4-20250514",
                "usage": [
                    "input_tokens": 200,
                    "cache_creation_input_tokens": 50,
                    "cache_read_input_tokens": 25,
                    "output_tokens": 80,
                ],
            ],
        ]
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([assistant]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)
        #expect(report.data.count == 1)
        #expect(report.data[0].modelsUsed == ["claude-sonnet-4-20250514"])
        #expect(report.data[0].inputTokens == 200)
        #expect(report.data[0].cacheCreationTokens == 50)
        #expect(report.data[0].cacheReadTokens == 25)
        #expect(report.data[0].outputTokens == 80)
        #expect(report.data[0].totalTokens == 355)
        #expect(report.data[0].modelBreakdowns == [
            CostUsageDailyReport.ModelBreakdown(
                modelName: "claude-sonnet-4-20250514",
                costUSD: report.data[0].costUSD,
                totalTokens: 355),
        ])
        #expect((report.data[0].costUSD ?? 0) > 0)
    }

    @Test
    func `codex daily report preserves full sorted model breakdowns`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 23)
        let models: [(name: String, usage: Usage)] = [
            ("openai/gpt-5.2-pro", (100, 0, 10)),
            ("openai/gpt-5.3-codex", (30, 0, 10)),
            ("openai/gpt-5.2-codex", (20, 0, 10)),
            ("openai/gpt-5.3-codex-spark", (10, 0, 5)),
        ]
        let events = models.enumerated().flatMap { index, model in
            [
                self.codexTurnContext(
                    timestamp: env.isoString(for: day.addingTimeInterval(TimeInterval(index * 2))),
                    model: model.name),
                self.codexTokenCountWithoutModel(
                    timestamp: env.isoString(for: day.addingTimeInterval(TimeInterval(index * 2 + 1))),
                    last: model.usage),
            ]
        }

        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl(events))

        let options = self.options(env: env)

        let report = self.dailyReport(day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].modelBreakdowns?.map(\.modelName) == [
            "gpt-5.2-pro",
            "gpt-5.3-codex",
            "gpt-5.2-codex",
            "gpt-5.3-codex-spark",
        ])
        #expect(report.data[0].modelBreakdowns?.map(\.totalTokens) == [110, 40, 30, 15])
    }

    @Test
    func `codex force rescan finds stale nested legacy sessions`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let legacyRoot = env.root.appendingPathComponent("legacy-codex-sessions", isDirectory: true)
        let nestedDir = legacyRoot.appendingPathComponent("project/subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: legacyRoot
                .appendingPathComponent("2026", isDirectory: true)
                .appendingPathComponent("05", isDirectory: true)
                .appendingPathComponent("18", isDirectory: true),
            withIntermediateDirectories: true)

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 18)
        let fileURL = nestedDir.appendingPathComponent("session.jsonl", isDirectory: false)
        try env.jsonl([
            self.codexTurnContext(timestamp: env.isoString(for: day), model: "openai/gpt-5.5"),
            Self.codexTokenCount(
                timestamp: env.isoString(for: day.addingTimeInterval(1)),
                model: "openai/gpt-5.5",
                last: (input: 40, cached: 10, output: 4)),
        ]).write(to: fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: day.addingTimeInterval(-10 * 24 * 60 * 60)],
            ofItemAtPath: fileURL.path)

        var options = CostUsageScanner.Options(
            codexSessionsRoot: legacyRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot)
        options.forceRescan = true

        let report = self.dailyReport(day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].totalTokens == 44)
    }

    private static func modelsDevCatalog(
        model: String,
        input: Double,
        output: Double,
        cacheRead: Double) throws -> ModelsDevCatalog
    {
        let json = """
        {
          "openai": {
            "id": "openai",
            "name": "OpenAI",
            "models": {
              "\(model)": {
                "id": "\(model)",
                "cost": {
                  "input": \(input),
                  "output": \(output),
                  "cache_read": \(cacheRead)
                }
              }
            }
          }
        }
        """
        return try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(json.utf8))
    }

    private static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// swiftlint:enable type_body_length
