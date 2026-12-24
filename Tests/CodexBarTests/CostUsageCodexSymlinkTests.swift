import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageCodexSymlinkTests {
    @Test(arguments: [false, true])
    func `untimed root change retains legacy history in unchanged roots`(sourceAvailable: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 22)
        let earlierDay = try env.makeLocalNoon(year: 2026, month: 8, day: 15)
        let file = try env.writeCodexSessionFile(day: earlierDay, filename: "retained.jsonl", contents: env.jsonl([
            ["type": "session_meta", "payload": ["id": "unchanged-missing"]],
            [
                "timestamp": env.isoString(for: earlierDay), "model": "gpt-5.2-codex",
                "usage": ["input_tokens": 20, "output_tokens": 4],
            ],
            [
                "timestamp": env.isoString(for: day), "model": "gpt-5.2-codex",
                "usage": ["input_tokens": 10, "output_tokens": 4],
            ],
        ]))
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        let warm = CostUsageScanner.loadDailyReport(
            provider: .codex, since: earlierDay, until: day, now: day, options: options)
        #expect(warm.summary?.totalTokens == 38)
        let home = CodexHomeCostStoreScope.key(options: options)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: home)
        let path = try #require(cache.files.keys.first)
        cache.files[path]?.codexParserRevision = 15
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: home, cache: cache)
        if !sourceAvailable { try FileManager.default.removeItem(at: file) }
        let newArchive = env.root.appendingPathComponent("new-archive")
        try FileManager.default.createDirectory(at: newArchive, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: env.codexArchivedSessionsRoot)
        try FileManager.default.createSymbolicLink(at: env.codexArchivedSessionsRoot, withDestinationURL: newArchive)
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(report.summary?.totalTokens == 14)
        let refreshed = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: home)
        #expect(refreshed.files[path]?.codexParserRevision == (sourceAvailable ? 16 : 15))
        let wider = CostUsageScanner.loadDailyReport(
            provider: .codex, since: earlierDay, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(wider.summary?.totalTokens == 38)
    }

    @Test(arguments: [false, true], [false, true])
    func `timed parser upgrade drops history from replaced roots`(
        oldRootReadable: Bool,
        knownResumed: Bool) throws
    {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fm = FileManager.default
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 22)
        func write(root: URL, id: String, input: Int) throws -> URL {
            let file = root.appendingPathComponent("2026/08/22/rollout.jsonl")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try env.jsonl([
                ["type": "session_meta", "timestamp": env.isoString(for: day), "payload": ["id": id]],
                [
                    "timestamp": env.isoString(for: day),
                    "model": "gpt-5.2-codex",
                    "usage": ["input_tokens": input, "output_tokens": 4],
                ],
            ]).write(to: file, atomically: true, encoding: .utf8)
            return file
        }
        let oldRoot = env.root.appendingPathComponent("old-archive")
        let newRoot = env.root.appendingPathComponent("new-archive")
        let oldFile = try write(root: oldRoot, id: "old", input: 10)
        _ = try write(root: newRoot, id: "new", input: 20)
        try fm.removeItem(at: env.codexArchivedSessionsRoot)
        try fm.createSymbolicLink(at: env.codexArchivedSessionsRoot, withDestinationURL: oldRoot)
        let resumedDay = try env.makeLocalNoon(year: 2026, month: 7, day: 1)
        let priorUntil = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        func writeResumed() throws {
            _ = try env.writeCodexSessionFile(
                day: resumedDay, filename: "resumed.jsonl", contents: env.jsonl([
                    [
                        "type": "session_meta",
                        "timestamp": env.isoString(for: resumedDay),
                        "payload": ["id": "unchanged-resumed"],
                    ],
                    [
                        "timestamp": env.isoString(for: day),
                        "model": "gpt-5.2-codex",
                        "usage": ["input_tokens": 5, "output_tokens": 4],
                    ],
                ]))
        }
        if knownResumed { try writeResumed() }
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        options.preferNewestCodexSessionsFirst = true
        let warm = CostUsageScanner.loadDailyReport(
            provider: .codex, since: resumedDay, until: priorUntil, now: priorUntil, options: options)
        #expect(warm.summary?.totalTokens == (knownResumed ? 23 : 14))
        let home = CodexHomeCostStoreScope.key(options: options)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: home)
        let oldPath = try #require(cache.files.first { $0.value.sessionId == "old" }?.key)
        cache.files[oldPath]?.codexParserRevision = 15
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: home, cache: cache)
        if !knownResumed {
            try writeResumed()
            let pendingDirectory = env.codexSessionsRoot.appendingPathComponent("2026/08/30")
            try fm.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
            for index in 0...CostUsageScanner.codexCatchUpScanCandidateLimit {
                try env.jsonl([
                    ["type": "session_meta", "payload": ["id": "filler-\(index)"]],
                ]).write(
                    to: pendingDirectory.appendingPathComponent("empty-\(index).jsonl"),
                    atomically: true,
                    encoding: .utf8)
            }
        }
        if !oldRootReadable { try fm.removeItem(at: oldFile) }
        try fm.removeItem(at: env.codexArchivedSessionsRoot)
        try fm.createSymbolicLink(at: env.codexArchivedSessionsRoot, withDestinationURL: newRoot)
        options.maxCodexScanDurationPerRefresh = 60
        let origin = ContinuousClock.now
        let clock = LockIsolated(origin)
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        options.codexScanWorkRecorderForTesting = recorder
        options.codexScanBudgetForTesting = CostUsageScanner.CodexScanBudget(
            maxFileBytes: 0, maxBytesPerRefresh: 0, maxDuration: 1, now: { clock.value })
        clock.setValue(origin.advanced(by: .seconds(2)))
        let limited = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: priorUntil.addingTimeInterval(1), options: options)
        #expect(recorder.snapshot().codexFileScanAttempts == 0)
        #expect((limited.summary?.totalTokens ?? 0) == (knownResumed ? 9 : 0))
        options.codexScanBudgetForTesting = nil
        var report = warm
        var settled = false
        for elapsed in 2...10 {
            report = CostUsageScanner.loadDailyReport(
                provider: .codex,
                since: day,
                until: day,
                now: priorUntil.addingTimeInterval(Double(elapsed)),
                options: options)
            let progress = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: home)
            #expect(!progress.files.values.contains { $0.sessionId == "old" })
            if progress.codexScanCatchUpPending == false {
                #expect(report.summary?.totalTokens == 33)
                settled = true
                break
            }
        }
        let refreshed = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: home)
        let progressNote = "files=\(refreshed.files.count), completed=\(refreshed.codexScanCompletedFiles ?? -1), "
            + "queued=\(refreshed.codexActiveLookbackState?.pendingFilePaths.count ?? -1)"
        #expect(settled, Comment(rawValue: progressNote))
        #expect(report.summary?.totalTokens == 33)
        #expect(!refreshed.files.values.contains { $0.sessionId == "old" })
    }

    @Test
    func `session directory links preserve inventory and accounting without following nested links`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fm = FileManager.default
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 1)
        let relatives = ["2026/09/01/dated.jsonl", "flat.jsonl", "legacy/nested.jsonl"]
        let contents = try env.jsonl([
            ["type": "turn_context", "timestamp": env.isoString(for: day), "payload": ["model": "gpt-5.4"]],
            [
                "type": "event_msg", "timestamp": env.isoString(for: day),
                "payload": ["type": "token_count", "info": [
                    "model": "gpt-5.4",
                    "last_token_usage": ["input_tokens": 101, "cached_input_tokens": 0, "output_tokens": 10],
                ]],
            ],
        ])
        for root in [env.codexSessionsRoot, env.codexArchivedSessionsRoot] {
            for relative in relatives {
                let file = root.appendingPathComponent(relative)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: file, atomically: true, encoding: .utf8)
            }
        }
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        func scan() -> CostUsageDailyReport {
            CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
        }
        let oracle = scan()
        #expect(oracle.data.first?.inputTokens == 606)
        #expect(oracle.data.first?.outputTokens == 60)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let oracleBytes = try encoder.encode(oracle)

        // Different target parents/names catch deriving the archive sibling after resolving sessions.
        let live = env.root.appendingPathComponent("disk-a/live-history")
        let archive = env.root.appendingPathComponent("disk-b/archive-history")
        for (source, target) in [(env.codexSessionsRoot, live), (env.codexArchivedSessionsRoot, archive)] {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: source, to: target)
            try fm.createSymbolicLink(at: source, withDestinationURL: target)
        }
        let outside = env.root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try contents.write(to: outside.appendingPathComponent("sentinel.jsonl"), atomically: true, encoding: .utf8)
        for root in [live, archive] {
            try fm.createSymbolicLink(at: root.appendingPathComponent("nested-link"), withDestinationURL: outside)
        }
        let expected = Set([live, archive].flatMap { root in
            relatives.map { root.appendingPathComponent($0).resolvingSymlinksInPath().path }
        })
        let roots = CostUsageScanner.codexSessionsRoots(options: options)
        let listed = roots.flatMap {
            CostUsageScanner.listCodexSessionFiles(
                root: $0, scanSinceKey: "2026-09-01", scanUntilKey: "2026-09-01", includeRecursive: true)
        }
        #expect(Set(listed.map { $0.resolvingSymlinksInPath().path }) == expected)
        #expect(listed.count == 6)
        options.cacheRoot = env.root.appendingPathComponent("linked-cache")
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        options.codexScanWorkRecorderForTesting = recorder
        let cold = scan()
        #expect(cold.data.first?.inputTokens == 606)
        #expect(cold.data.first?.outputTokens == 60)
        #expect(recorder.snapshot().codexFileScanAttempts == 6)
        #expect(try encoder.encode(cold) == oracleBytes)
        #expect(try encoder.encode(scan()) == oracleBytes)
        options.forceRescan = true
        #expect(try encoder.encode(scan()) == oracleBytes)

        // Model an old complete inventory that only knew the two dated files.
        options.forceRescan = false
        options.cacheRoot = env.root.appendingPathComponent("upgrade-cache")
        var parked: [(URL, URL)] = []
        for (index, root) in [live, archive].enumerated() {
            for relative in relatives.dropFirst() {
                let source = root.appendingPathComponent(relative)
                let target = outside.appendingPathComponent("parked-\(index)-\(source.lastPathComponent)")
                try fm.moveItem(at: source, to: target)
                parked.append((source, target))
            }
        }
        #expect(scan().data.first?.inputTokens == 202)
        let home = CodexHomeCostStoreScope.key(options: options)
        var oldInventory = CostUsageStoreAccess.read(cacheRoot: options.cacheRoot, home: home)
        oldInventory.roots = Dictionary(uniqueKeysWithValues: roots.map { ($0.standardizedFileURL.path, 0) })
        CostUsageStoreAccess.replace(cacheRoot: options.cacheRoot, home: home, cache: oldInventory)
        for (source, target) in parked {
            try fm.moveItem(at: target, to: source)
        }
        #expect(try encoder.encode(scan()) == oracleBytes)

        // Two selected roots pointing to the same directory must count each physical file once.
        options.forceRescan = true
        try fm.removeItem(at: env.codexArchivedSessionsRoot)
        try fm.createSymbolicLink(at: env.codexArchivedSessionsRoot, withDestinationURL: live)
        let deduplicated = scan()
        #expect(deduplicated.data.first?.inputTokens == 303)
        #expect(deduplicated.data.first?.outputTokens == 30)
    }

    @Test(arguments: [false, true], [false, true])
    func `individually linked sessions count like ordinary files in every round`(archived: Bool, linked: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fm = FileManager.default
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 22)
        let external = env.root.appendingPathComponent("external-disk")
        let folder = archived
            ? env.codexArchivedSessionsRoot : env.codexSessionsRoot.appendingPathComponent("2026/08/22")
        for directory in [external, folder] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for id in ["a", "b", "c"] {
            let target = (linked ? external : folder).appendingPathComponent("rollout-2026-08-22T12-00-00-\(id).jsonl")
            try env.jsonl([
                ["type": "session_meta", "timestamp": env.isoString(for: day), "payload": ["id": id]],
                [
                    "timestamp": env.isoString(for: day), "model": "gpt-5.2-codex",
                    "usage": ["input_tokens": 10, "output_tokens": 4],
                ],
            ]).write(to: target, atomically: true, encoding: .utf8)
            guard linked else { continue }
            try fm.createSymbolicLink(
                at: folder.appendingPathComponent(target.lastPathComponent), withDestinationURL: target)
        }
        // A second name for a session that is already listed must not count twice.
        try fm.createSymbolicLink(
            at: env.codexArchivedSessionsRoot.appendingPathComponent("rollout-2026-08-22T12-00-00-alias.jsonl"),
            withDestinationURL: folder.appendingPathComponent("rollout-2026-08-22T12-00-00-c.jsonl"))
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        options.maxCodexScanDurationPerRefresh = 60
        // Paged rounds and the exact inventory that follows them must agree on the name of a linked file.
        for round in 0..<8 {
            let report = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day.addingTimeInterval(Double(round)), options: options)
            #expect(report.summary?.totalTokens == 42)
        }
        let home = CodexHomeCostStoreScope.key(options: options)
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: home)
        #expect(cache.codexScanCatchUpPending != true)
        let files = cache.files
        #expect(files.keys.allSatisfy { !$0.contains("external-disk") })
        #expect(files.count == 3)
    }
}
