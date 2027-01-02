import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct PiSessionUnfinishedCacheTests {
    @Test
    func `v10 upgrade with deleted retained session dir parses readable transcript once`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let deletedRoot = env.root.appendingPathComponent("deleted-session-dir", isDirectory: true)
        let readableURL = try Self.writeMessage(env: env, name: "2026-09-19T12-00-00-000Z_readable.jsonl", day: day)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: readableURL.path)

        let retainedFingerprint = [
            deletedRoot.standardizedFileURL.path, "required", "resolved", "live", "",
        ].joined(separator: "\u{1F}")
        let v10URL = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot, version: 10)
        try FileManager.default.createDirectory(
            at: v10URL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let v10Object: [String: Any] = [
            "version": 10,
            "timeZoneIdentifier": calendar.timeZone.identifier,
            "sessionRootsFingerprint": retainedFingerprint,
        ]
        try JSONSerialization.data(withJSONObject: v10Object).write(to: v10URL)

        let options = PiSessionCostScanner.Options(
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            refreshMinIntervalSeconds: 0,
            environment: [
                "HOME": env.root.path,
                "PI_CODING_AGENT_SESSION_DIR": env.piSessionsRoot.path,
            ])

        let first = try Self.countedScan(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        let second = try Self.countedScan(
            provider: .codex,
            since: day,
            until: day.addingTimeInterval(2),
            now: day.addingTimeInterval(2),
            options: options)

        #expect(!first.result.isComplete)
        #expect(!second.result.isComplete)
        #expect(first.result.report.data.isEmpty)
        #expect(second.result.report.data.isEmpty)
        #expect(first.parses == 1)
        #expect(second.parses == 0)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
        #expect(FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `pricing change with missing retained root keeps prior report and parses readable file once`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let extraRoot = env.root.appendingPathComponent("temp-session-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: extraRoot, withIntermediateDirectories: true)
        let readableURL = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day, input: 100_000)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: readableURL.path)

        let options = PiSessionCostScanner.Options(
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            refreshMinIntervalSeconds: 0,
            environment: [
                "HOME": env.root.path,
                "PI_CODING_AGENT_SESSION_DIR": env.piSessionsRoot.path,
            ],
            processContexts: [
                PiSessionProcessContext(
                    command: "omp --session-dir \(extraRoot.path)",
                    workingDirectory: env.root),
            ])
        let postExitOptions = PiSessionCostScanner.Options(
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            refreshMinIntervalSeconds: 0,
            environment: [
                "HOME": env.root.path,
                "PI_CODING_AGENT_SESSION_DIR": env.piSessionsRoot.path,
            ])

        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(inputCostPerMillion: 4), fetchedAt: day, cacheRoot: env.cacheRoot))
        let baseline = try Self.countedScan(
            provider: .codex, since: day, until: day, now: day, options: options)
        #expect(baseline.result.isComplete)
        let v11URL = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot)
        let v11Bytes = try Data(contentsOf: v11URL)

        // Delete the temporary --session-dir folder and change the pricing catalog.
        try FileManager.default.removeItem(at: extraRoot)
        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(inputCostPerMillion: 8),
            fetchedAt: day.addingTimeInterval(1),
            cacheRoot: env.cacheRoot))

        let first = try Self.countedScan(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(2), options: postExitOptions)
        let second = try Self.countedScan(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(3), options: postExitOptions)

        #expect(!first.result.isComplete)
        #expect(!second.result.isComplete)
        #expect(first.result.report.summary == baseline.result.report.summary)
        #expect(second.result.report.summary == baseline.result.report.summary)
        #expect(first.result.lastScanAt == baseline.result.lastScanAt)
        #expect(second.result.lastScanAt == baseline.result.lastScanAt)
        #expect(try Data(contentsOf: v11URL) == v11Bytes)
        #expect(first.parses == 1)
        #expect(second.parses == 0)
    }

    @Test
    func `damaged transcript reuses readable file and cleans auxiliary cache on recovery`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let readableURL = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day)
        let damagedURL = try env.writePiSessionFile(
            relativePath: "b-damaged.jsonl",
            contents: "{\"type\":\"message\",\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: readableURL.path)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: damagedURL.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)

        let first = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        let second = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)

        #expect(!first.result.isComplete)
        #expect(!second.result.isComplete)
        #expect(first.parses == 2)
        #expect(second.parses == 1)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))

        // Repair the damaged transcript: only it should be parsed, and the auxiliary file is removed.
        try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 20, output: 5)])
            .write(to: damagedURL, atomically: true, encoding: .utf8)
        let recovered = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.parses == 1)
        #expect(recovered.result.report.summary?.totalTokens == 40)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
    }

    @Test
    func `modified file and timezone or pricing change invalidate unfinished entry`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let utc = try Self.utcCalendar()
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let readableURL = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day, input: 100_000)
        _ = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")

        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(inputCostPerMillion: 4), fetchedAt: day, cacheRoot: env.cacheRoot))
        let utcOptions = try Self.fixedRootOptions(env: env, calendar: utc)
        let tokyoOptions = try Self.fixedRootOptions(env: env, calendar: tokyo)

        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day, options: utcOptions).parses == 2)
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: utcOptions).parses == 1)

        // Modify readable file: must re-parse both readable and damaged.
        try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 120_000, output: 5)])
            .write(to: readableURL, atomically: true, encoding: .utf8)
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: utcOptions).parses == 2)
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: utcOptions).parses == 1)

        // Timezone change: must re-parse both.
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(4), options: tokyoOptions).parses == 2)
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(5), options: tokyoOptions).parses == 1)

        // Pricing change: must re-parse both.
        #expect(try ModelsDevCache.save(
            catalog: Self.catalog(inputCostPerMillion: 8),
            fetchedAt: day.addingTimeInterval(6),
            cacheRoot: env.cacheRoot))
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(7), options: tokyoOptions).parses == 2)
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(8), options: tokyoOptions).parses == 1)
    }

    @Test
    func `window expansion reparses skipped days and forced rescan bypasses unfinished cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }

        let spanning = try env.writePiSessionFile(
            relativePath: "a-spanning.jsonl",
            contents: env.jsonl([
                Self.entry(env: env, day: offset(-20), id: "old", input: 10, output: 0),
                Self.entry(env: env, day: offset(-2), id: "recent", input: 10, output: 0),
            ]))
        try FileManager.default.setAttributes([.modificationDate: offset(-2)], ofItemAtPath: spanning.path)
        let damaged = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: offset(-1)], ofItemAtPath: damaged.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        // 7-day incomplete scan parses both and skips day -20 in spanning.jsonl.
        #expect(try Self.countedScan(
            provider: .pi, since: offset(-6), until: today, now: today, options: options).parses == 2)
        // Repeating 7-day scan reuses spanning.jsonl.
        #expect(try Self.countedScan(
            provider: .pi, since: offset(-6), until: today, now: today, options: options).parses == 1)
        // Expanding to 30 days reaches skipped day -20, so spanning.jsonl is re-parsed.
        #expect(try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today, options: options).parses == 2)
        // Shorter 7-day scan after 30-day scan reuses spanning.jsonl without re-parsing.
        #expect(try Self.countedScan(
            provider: .pi, since: offset(-6), until: today, now: today, options: options).parses == 1)
        // Forced rescan ignores the unfinished cache and re-parses spanning.jsonl too.
        var forced = options
        forced.forceRescan = true
        #expect(try Self.countedScan(
            provider: .pi, since: offset(-6), until: today, now: today, options: forced).parses == 2)
    }

    @Test
    func `shorter complete scan preserves uncovered longer window entries`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }

        let recentURL = try Self.writeMessage(env: env, name: "a-recent.jsonl", day: offset(-2))
        let oldURL = try Self.writeMessage(env: env, name: "b-old.jsonl", day: offset(-200))
        let damagedURL = try env.writePiSessionFile(relativePath: "c-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: offset(-2)], ofItemAtPath: recentURL.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-200)], ofItemAtPath: oldURL.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-190)], ofItemAtPath: damagedURL.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)

        // Unfinished 365-day scan reads all 3 files; saves recent and old to unfinished cache.
        let wide = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(!wide.result.isComplete)
        #expect(wide.parses == 3)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))

        // Shorter 30-day scan completes (damaged file is outside 30 days) and keeps old.jsonl in unfinished cache.
        let short = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today, options: options)
        #expect(short.result.isComplete)
        #expect(short.parses == 0)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))

        // Remove damaged file and run 365-day scan: old.jsonl is reused (0 parses!) and auxiliary file is removed.
        try FileManager.default.removeItem(at: damagedURL)
        let recovered = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.parses == 0)
        #expect(recovered.result.report.summary?.totalTokens == 30)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
    }

    @Test
    func `corrupt auxiliary cache recovers cleanly`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        try FileManager.default.createDirectory(
            at: unfinishedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not valid json".utf8).write(to: unfinishedURL)

        _ = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day)
        let damagedURL = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        // Incomplete scan replaces corrupt auxiliary file with valid JSON.
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day, options: options).parses == 2)
        #expect(try Self.countedScan(
            provider: .pi, since: day, until: day, now: day, options: options).parses == 1)

        // Complete scan removes empty auxiliary file.
        try FileManager.default.removeItem(at: damagedURL)
        let done = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day, options: options)
        #expect(done.result.isComplete)
        #expect(done.parses == 0)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
    }

    @Test
    func `concurrent unfinished updates preserve disjoint entries and wider windows`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let pricingKey = "concurrent-pricing-v1"
        let count = 16
        let urls = try (0..<count).map { index in
            try env.writePiSessionFile(relativePath: "session-\(index).jsonl", contents: "{}\n")
        }
        let paths = urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path }

        // Hammer concurrent read-merge-write cycles with disjoint entries.
        await withTaskGroup(of: Void.self) { group in
            for (index, path) in paths.enumerated() {
                let cacheRoot = env.cacheRoot
                let digest = (try? PiSessionCostCacheIO.fileContentSHA256(atPath: path)) ?? ""
                group.addTask {
                    let usage = PiSessionFileUsage(
                        mtimeUnixMs: Int64(1000 + index),
                        size: 3,
                        parsedBytes: 3,
                        fileIdentity: "1:\(index)")
                    try? PiSessionCostCacheIO.updateUnfinishedFiles(
                        newlyParsed: [path: .init(usage: usage, contentSHA256: digest)],
                        pricingKey: pricingKey,
                        cacheRoot: cacheRoot,
                        calendar: calendar)
                }
            }
        }

        let loaded = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(loaded.count == count)
        for (index, path) in paths.enumerated() {
            #expect(loaded[path]?.fileIdentity == "1:\(index)")
        }

        // Verify wider coverage is never downgraded by a narrower concurrent write.
        let targetPath = paths[0]
        let targetDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: targetPath))
        let wide = PiSessionFileUsage(
            mtimeUnixMs: 1000,
            size: 3,
            parsedBytes: 3,
            fileIdentity: "1:0",
            skippedDays: PiSkippedDays(lastBefore: nil, firstAfter: nil))
        let narrow = PiSessionFileUsage(
            mtimeUnixMs: 1000,
            size: 3,
            parsedBytes: 3,
            fileIdentity: "1:0",
            skippedDays: PiSkippedDays(lastBefore: "2026-08-01", firstAfter: nil))
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [targetPath: .init(usage: wide, contentSHA256: targetDigest)],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [targetPath: .init(usage: narrow, contentSHA256: targetDigest)],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        let afterNarrow = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(afterNarrow[targetPath]?.skippedDays == PiSkippedDays(lastBefore: nil, firstAfter: nil))

        // Shorter complete scan covering only path[0] with narrow skippedDays keeps wide unfinished entry.
        var narrowCache = PiSessionCostCache()
        narrowCache.pricingKey = pricingKey
        narrowCache.files = [targetPath: narrow]
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: narrowCache,
            reusedUnfinished: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar) == .saved)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[targetPath] != nil)

        // Complete scan covering all entries with equal/wider coverage removes the auxiliary file.
        var allCompleteCache = PiSessionCostCache()
        allCompleteCache.pricingKey = pricingKey
        allCompleteCache.files = Dictionary(uniqueKeysWithValues: paths.enumerated().map { index, path in
            (path, PiSessionFileUsage(
                mtimeUnixMs: Int64(1000 + index), size: 3, parsedBytes: 3, fileIdentity: "1:\(index)"))
        })
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: allCompleteCache,
            reusedUnfinished: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar) == .saved)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `deleted file is pruned from unfinished cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let pricingKey = "prune-deleted-v1"
        let url = try env.writePiSessionFile(relativePath: "ephemeral.jsonl", contents: "{}\n")
        let path = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let digest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: path))
        let usage = PiSessionFileUsage(mtimeUnixMs: 1000, size: 3, parsedBytes: 3, fileIdentity: "1:1")
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [path: .init(usage: usage, contentSHA256: digest)],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar).count == 1)

        try FileManager.default.removeItem(at: url)
        // Incomplete scan with nothing new or invalidated skips auxiliary work.
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar).count == 1)

        // Next update that runs (e.g. a sibling file parsed) prunes the deleted entry.
        let siblingURL = try env.writePiSessionFile(relativePath: "sibling.jsonl", contents: "{}\n")
        let siblingPath = siblingURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let siblingDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: siblingPath))
        let siblingUsage = PiSessionFileUsage(mtimeUnixMs: 1001, size: 3, parsedBytes: 3, fileIdentity: "1:2")
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [siblingPath: .init(usage: siblingUsage, contentSHA256: siblingDigest)],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        let afterPrune = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(afterPrune.keys.sorted() == [siblingPath])
    }

    @Test
    func `forced reread invalidates same-size same-mtime malformed transcript from unfinished cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalContent = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 5)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let paddingCount = originalContent.utf8.count - malformedPrefix.utf8.count - 1
        #expect(paddingCount > 0)
        let malformedContent = malformedPrefix + String(repeating: "x", count: paddingCount) + "\n"
        #expect(malformedContent.utf8.count == originalContent.utf8.count)

        let fileA = try env.writePiSessionFile(relativePath: "a-readable.jsonl", contents: originalContent)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let first = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!first.result.isComplete)
        #expect(first.parses == 2)
        let canonicalA = fileA.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(1), cacheRoot: env.cacheRoot)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA] != nil)

        // Rewrite A in place with identical byte size and mtime to malformed JSONL, and repair B.
        try malformedContent.write(to: fileA, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let repairedB = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 20, output: 5)])
        try repairedB.write(to: fileB, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)

        var forced = options
        forced.forceRescan = true
        let forcedScan = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: forced)
        #expect(!forcedScan.result.isComplete)
        #expect(forcedScan.parses == 2)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonicalA] == nil)

        // Next ordinary refresh must re-parse A, stay incomplete, and publish no stale totals.
        let ordinary = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(!ordinary.result.isComplete)
        #expect(ordinary.parses == 1)
        #expect(ordinary.result.report.data.isEmpty)
        #expect(ordinary.result.report.summary == nil)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `changed transcript from unfinished cache reparses from byte zero without append continuation`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let prefix1 = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 0)])
        let prefix2 = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 90, output: 0)])
        let tail = try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 20, output: 0)])
        #expect(prefix1.utf8.count == prefix2.utf8.count)

        let fileA = try env.writePiSessionFile(relativePath: "a-rewritten.jsonl", contents: prefix1)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        let inodeBefore = try FileManager.default.attributesOfItem(atPath: fileA.path)[.systemFileNumber] as? NSNumber
        let sizeBefore = try (FileManager.default.attributesOfItem(atPath: fileA.path)[.size] as? NSNumber)?.int64Value

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let first = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!first.result.isComplete)
        #expect(first.parses == 2)

        // Rewrite prefix in place and append a valid tail on the same inode so size grows.
        try (prefix2 + tail).write(to: fileA, atomically: false, encoding: .utf8)
        let inodeAfter = try FileManager.default.attributesOfItem(atPath: fileA.path)[.systemFileNumber] as? NSNumber
        let sizeAfter = try (FileManager.default.attributesOfItem(atPath: fileA.path)[.size] as? NSNumber)?.int64Value
        #expect(inodeAfter == inodeBefore)
        #expect(try #require(sizeAfter) > #require(sizeBefore))

        // Repair B so the next refresh completes and exposes the exact parsed total for A.
        try env.jsonl([Self.entry(env: env, day: day, id: "turn-b", input: 5, output: 0)])
            .write(to: fileB, atomically: true, encoding: .utf8)
        let recovered = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(recovered.result.isComplete)
        #expect(recovered.parses == 2)
        #expect(recovered.result.report.summary?.totalTokens == 115)
    }

    @Test
    func `overflowing old days in unfinished rows do not invalidate shorter window reports`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        let huge = Int.max / 2 + 100

        let fileA = try env.writePiSessionFile(
            relativePath: "a-huge.jsonl",
            contents: env.jsonl([
                Self.entry(env: env, day: offset(-200), id: "old-a", input: huge, output: 0),
                Self.entry(env: env, day: offset(-2), id: "new-a", input: 10, output: 0),
            ]))
        let fileB = try env.writePiSessionFile(
            relativePath: "b-huge.jsonl",
            contents: env.jsonl([
                Self.entry(env: env, day: offset(-200), id: "old-b", input: huge, output: 0),
                Self.entry(env: env, day: offset(-2), id: "new-b", input: 20, output: 0),
            ]))
        try FileManager.default.setAttributes([.modificationDate: offset(-2)], ofItemAtPath: fileA.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-2)], ofItemAtPath: fileB.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        // 365-day scan parses both files individually, overflows on day -200 aggregation, and retains unfinished rows.
        let wide = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(!wide.result.isComplete)
        #expect(wide.parses == 2)
        #expect(FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))

        // 30-day scan reuses both unfinished rows (0 re-parses) and succeeds with the exact 30-day total.
        let short = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today, options: options)
        #expect(short.result.isComplete)
        #expect(short.parses == 0)
        #expect(short.result.report.summary?.totalTokens == 30)

        // Subsequent 365-day scan still detects the overflow while preserving the 30-day report.
        let wideAgain = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(!wideAgain.result.isComplete)
        #expect(wideAgain.result.report.summary?.totalTokens == 30)
    }

    @Test
    func `failed complete cache save does not prune unfinished rows`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        _ = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day)
        let damagedURL = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        let cacheURL = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot)

        let first = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!first.result.isComplete)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))
        let unfinishedBefore = try Data(contentsOf: unfinishedURL)

        // Block complete-cache writes by placing a directory at pi-sessions-v11.json.
        try FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        #expect(!PiSessionCostCacheIO.save(cache: PiSessionCostCache(), cacheRoot: env.cacheRoot, calendar: calendar))

        try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 20, output: 5)])
            .write(to: damagedURL, atomically: true, encoding: .utf8)
        let recovered = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(recovered.result.isComplete)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(2), cacheRoot: env.cacheRoot)
        #expect(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar).count == 2)
        #expect(try unfinishedBefore.count <= Data(contentsOf: unfinishedURL).count)
    }

    @Test
    func `complete scan prune preserves newer current-disk unfinished row on race`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let pricingKey = "race-prune-v1"
        let url = try env.writePiSessionFile(relativePath: "session.jsonl", contents: "{\"a\":1}\n")
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let attrs1 = try FileManager.default.attributesOfItem(atPath: canonical)
        let snapshot1 = try PiSessionFileUsage(
            mtimeUnixMs: Int64(#require(attrs1[.modificationDate] as? Date).timeIntervalSince1970 * 1000),
            size: #require(attrs1[.size] as? NSNumber).int64Value,
            parsedBytes: #require(attrs1[.size] as? NSNumber).int64Value,
            fileIdentity: "\(#require(attrs1[.systemNumber] as? NSNumber)):"
                + "\(#require(attrs1[.systemFileNumber] as? NSNumber))")

        // Advance disk file to snapshot S2 and save S2 to unfinished cache.
        try "{\"a\":1,\"b\":2}\n".write(to: url, atomically: false, encoding: .utf8)
        let attrs2 = try FileManager.default.attributesOfItem(atPath: canonical)
        let snapshot2 = try PiSessionFileUsage(
            mtimeUnixMs: Int64(#require(attrs2[.modificationDate] as? Date).timeIntervalSince1970 * 1000),
            size: #require(attrs2[.size] as? NSNumber).int64Value,
            parsedBytes: #require(attrs2[.size] as? NSNumber).int64Value,
            fileIdentity: "\(#require(attrs2[.systemNumber] as? NSNumber)):"
                + "\(#require(attrs2[.systemFileNumber] as? NSNumber))")
        let diskMatcher: (String, PiSessionFileUsage) -> Bool = { path, entry in
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let device = attrs[.systemNumber] as? NSNumber,
                  let inode = attrs[.systemFileNumber] as? NSNumber,
                  let mtime = attrs[.modificationDate] as? Date,
                  let size = (attrs[.size] as? NSNumber)?.int64Value
            else { return false }
            return entry.fileIdentity == "\(device):\(inode)"
                && entry.mtimeUnixMs == Int64(mtime.timeIntervalSince1970 * 1000)
                && entry.size == size
                && entry.parsedBytes == size
        }

        let digest2 = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: canonical))
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [canonical: .init(usage: snapshot2, contentSHA256: digest2)],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: diskMatcher)

        // Older complete scan with snapshot S1 finishes after S2 was saved: S2 must survive.
        var cache1 = PiSessionCostCache()
        cache1.pricingKey = pricingKey
        cache1.files = [canonical: snapshot1]
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: cache1,
            reusedUnfinished: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: diskMatcher) == .saved)
        let afterOlderComplete = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(afterOlderComplete[canonical] == snapshot2)

        // Complete scan with matching snapshot S2 prunes the entry and removes the auxiliary file.
        var cache2 = PiSessionCostCache()
        cache2.pricingKey = pricingKey
        cache2.files = [canonical: snapshot2]
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: cache2,
            reusedUnfinished: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            fileMatchesCurrentDisk: diskMatcher) == .saved)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `healthy complete scan creates no unfinished cache and initializes coordination lock`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        _ = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day)
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)

        let result = try Self.countedScan(provider: .pi, since: day, until: day, now: day, options: options)
        #expect(result.result.isComplete)
        #expect(result.parses == 1)

        let cacheURL = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        let lockURL = unfinishedURL.appendingPathExtension("lock")
        #expect(FileManager.default.fileExists(atPath: cacheURL.path))
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test
    func `unchanged incomplete refresh does not rewrite unfinished cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let readableURL = try Self.writeMessage(env: env, name: "a-readable.jsonl", day: day)
        _ = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)

        let first = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!first.result.isComplete)
        let attrsBefore = try FileManager.default.attributesOfItem(atPath: unfinishedURL.path)
        let inodeBefore = attrsBefore[.systemFileNumber] as? NSNumber
        let mtimeBefore = attrsBefore[.modificationDate] as? Date

        Thread.sleep(forTimeInterval: 0.05)
        let second = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: options)
        #expect(!second.result.isComplete)
        #expect(second.parses == 1)
        let attrsAfter = try FileManager.default.attributesOfItem(atPath: unfinishedURL.path)
        #expect(attrsAfter[.systemFileNumber] as? NSNumber == inodeBefore)
        #expect(attrsAfter[.modificationDate] as? Date == mtimeBefore)

        // Also verify locked no-op path skips rewrite when identical entry is passed in.
        let pricingKey = Self.currentPricingKey(now: day.addingTimeInterval(2), cacheRoot: env.cacheRoot)
        let canonical = readableURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let existing = try #require(PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)[canonical])
        let existingDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: canonical))
        Thread.sleep(forTimeInterval: 0.05)
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [canonical: .init(usage: existing, contentSHA256: existingDigest)],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)
        let attrsAfterNoOp = try FileManager.default.attributesOfItem(atPath: unfinishedURL.path)
        #expect(attrsAfterNoOp[.systemFileNumber] as? NSNumber == inodeBefore)
        #expect(attrsAfterNoOp[.modificationDate] as? Date == mtimeBefore)
    }
}

extension PiSessionUnfinishedCacheTests {
    @Test
    func `forced narrower reread replaces stale wider unfinished row on same-size same-mtime rewrite`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        let stableMtime = Date(timeIntervalSince1970: floor(offset(-2).timeIntervalSince1970))

        let originalContent = try env.jsonl([
            Self.entry(env: env, day: offset(-200), id: "old-1", input: 10, output: 0),
            Self.entry(env: env, day: offset(-2), id: "new-1", input: 10, output: 0),
        ])
        let rewrittenContent = try env.jsonl([
            Self.entry(env: env, day: offset(-200), id: "old-1", input: 10, output: 0),
            Self.entry(env: env, day: offset(-2), id: "new-1", input: 90, output: 0),
        ])
        #expect(originalContent.utf8.count == rewrittenContent.utf8.count)

        let fileA = try env.writePiSessionFile(relativePath: "a-spanning.jsonl", contents: originalContent)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)
        let inodeBefore = try FileManager.default.attributesOfItem(atPath: fileA.path)[.systemFileNumber] as? NSNumber

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let wide = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(!wide.result.isComplete)
        #expect(wide.parses == 2)

        // Rewrite A in place from 10 to 90 recent tokens with identical inode, byte size, and mtime.
        try rewrittenContent.write(to: fileA, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        let inodeAfter = try FileManager.default.attributesOfItem(atPath: fileA.path)[.systemFileNumber] as? NSNumber
        #expect(inodeAfter == inodeBefore)

        // Forced 30-day reread parses 90 tokens (with narrower skippedDays) and must replace the stale 365-day row.
        var forced = options
        forced.forceRescan = true
        let forcedShort = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today.addingTimeInterval(1), options: forced)
        #expect(!forcedShort.result.isComplete)
        #expect(forcedShort.parses == 2)

        // Repair B and run an ordinary 30-day scan: must publish 90 + 5 = 95 tokens (not stale 10 + 5 = 15).
        try env.jsonl([Self.entry(env: env, day: offset(-2), id: "turn-b", input: 5, output: 0)])
            .write(to: fileB, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)

        let ordinary = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today.addingTimeInterval(2), options: options)
        #expect(ordinary.result.isComplete)
        #expect(ordinary.result.report.summary?.totalTokens == 95)
    }

    @Test
    func `in-flight ordinary scan cannot reinsert stale row after forced reread rejects in-place corruption`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalContent = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 0)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let paddingCount = originalContent.utf8.count - malformedPrefix.utf8.count - 1
        #expect(paddingCount > 0)
        let malformedContent = malformedPrefix + String(repeating: "x", count: paddingCount) + "\n"
        #expect(malformedContent.utf8.count == originalContent.utf8.count)

        let fileA = try env.writePiSessionFile(relativePath: "a-readable.jsonl", contents: originalContent)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let enteredSecondParse = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)
        let scan1Finished = DispatchSemaphore(value: 0)
        let counter = PiBreakdownParseCounter()

        // Start an ordinary scan that parses A (10 tokens) and pauses before finishing B.
        DispatchQueue.global().async {
            let observer: @Sendable () -> Void = {
                counter.increment()
                if counter.value == 2 {
                    enteredSecondParse.signal()
                    allowResume.wait()
                }
            }
            _ = try? PiSessionCostScanner.$sessionParseObserverForTesting.withValue(observer) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: day,
                    until: day,
                    now: day.addingTimeInterval(1),
                    options: options,
                    checkCancellation: nil)
            }
            scan1Finished.signal()
        }

        #expect(enteredSecondParse.wait(timeout: .now() + 10) == .success)

        // Rewrite A in place to malformed JSON with identical inode, size, and mtime, then run forced reread.
        try malformedContent.write(to: fileA, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        var forced = options
        forced.forceRescan = true
        let forcedScan = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(2), options: forced)
        #expect(!forcedScan.result.isComplete)

        // Resume the older in-flight ordinary scan; its stale 10-token row for A must be rejected at write time.
        allowResume.signal()
        #expect(scan1Finished.wait(timeout: .now() + 10) == .success)

        // Repair B and run an ordinary refresh: A must NOT have been reinserted, so coverage stays incomplete.
        try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 20, output: 0)])
            .write(to: fileB, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)
        let ordinary = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: options)
        #expect(!ordinary.result.isComplete)
        #expect(ordinary.result.report.data.isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `stale wide complete prune preserves unfinished rows not covered by current narrower complete cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let pricingKey = "overlap-prune-v1"
        let recentURL = try env.writePiSessionFile(relativePath: "a-recent.jsonl", contents: "{\"a\":1}\n")
        let oldURL = try env.writePiSessionFile(relativePath: "b-old.jsonl", contents: "{\"b\":2}\n")
        let recentPath = recentURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let oldPath = oldURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let recentUsage = PiSessionFileUsage(mtimeUnixMs: 1000, size: 8, parsedBytes: 8, fileIdentity: "1:1")
        let oldUsage = PiSessionFileUsage(mtimeUnixMs: 900, size: 8, parsedBytes: 8, fileIdentity: "1:2")

        let recentDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: recentPath))
        let oldDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: oldPath))

        // Seed unfinished cache with both recent and old rows.
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [
                recentPath: .init(usage: recentUsage, contentSHA256: recentDigest),
                oldPath: .init(usage: oldUsage, contentSHA256: oldDigest),
            ],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)

        // A 30-day complete refresh publishing only recentPath must keep oldPath in the unfinished cache.
        var narrowerComplete = PiSessionCostCache()
        narrowerComplete.pricingKey = pricingKey
        narrowerComplete.files = [recentPath: recentUsage]
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: narrowerComplete,
            reusedUnfinished: [:],
            pricingKey: pricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar) == .saved)
        let remaining = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: pricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(remaining[recentPath] == nil)
        #expect(remaining[oldPath] == oldUsage)
    }

    @Test
    func `complete prune with old pricing key preserves unfinished cache for newer pricing key`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let oldPricingKey = "pricing-p1"
        let newPricingKey = "pricing-p2"
        let url = try env.writePiSessionFile(relativePath: "session.jsonl", contents: "{\"a\":1}\n")
        let path = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let digest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: path))
        let usage = PiSessionFileUsage(mtimeUnixMs: 1000, size: 8, parsedBytes: 8, fileIdentity: "1:1")

        // Repriced incomplete scan (P2) persists unfinished cache.
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [path: .init(usage: usage, contentSHA256: digest)],
            pricingKey: newPricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)

        // Older complete scan (P1) saves complete cache for P1 and must leave P2's unfinished cache intact.
        var oldComplete = PiSessionCostCache()
        oldComplete.pricingKey = oldPricingKey
        oldComplete.files = [path: usage]
        #expect(PiSessionCostCacheIO.saveCompleteAndPruneUnfinished(
            cache: oldComplete,
            reusedUnfinished: [:],
            pricingKey: oldPricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar) == .saved)

        // P2's unfinished cache file must remain intact.
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))
        let loaded = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: newPricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(loaded[path] == usage)
    }

    @Test
    func `in-flight ordinary scan revalidates reused unfinished row before publishing complete cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let day = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        let stableMtime = Date(timeIntervalSince1970: floor(day.timeIntervalSince1970))
        let originalContent = try env.jsonl([Self.entry(env: env, day: day, id: "turn-1", input: 10, output: 0)])
        let malformedPrefix = "{\"type\":\"message\",\"broken\":\""
        let paddingCount = originalContent.utf8.count - malformedPrefix.utf8.count - 1
        #expect(paddingCount > 0)
        let malformedContent = malformedPrefix + String(repeating: "x", count: paddingCount) + "\n"
        #expect(malformedContent.utf8.count == originalContent.utf8.count)

        let fileA = try env.writePiSessionFile(relativePath: "a-readable.jsonl", contents: originalContent)
        let fileB = try env.writePiSessionFile(relativePath: "b-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let first = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(1), options: options)
        #expect(!first.result.isComplete)
        #expect(first.parses == 2)

        // Repair B so the next ordinary scan reuses A from unfinished cache and pauses while parsing B.
        try env.jsonl([Self.entry(env: env, day: day, id: "turn-2", input: 20, output: 0)])
            .write(to: fileB, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileB.path)

        let enteredBParse = DispatchSemaphore(value: 0)
        let allowResume = DispatchSemaphore(value: 0)
        let scan2Finished = DispatchSemaphore(value: 0)
        final class ScanResultBox: @unchecked Sendable {
            private let lock = NSLock()
            var value: PiSessionCostScanner.DailyReportResult?

            func set(_ newValue: PiSessionCostScanner.DailyReportResult?) {
                self.lock.lock()
                self.value = newValue
                self.lock.unlock()
            }

            func get() -> PiSessionCostScanner.DailyReportResult? {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.value
            }
        }
        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            func tryFire() -> Bool {
                self.lock.withLock {
                    if self.fired { return false }
                    self.fired = true
                    return true
                }
            }
        }
        let pausedOnce = OnceFlag()
        let resultBox = ScanResultBox()

        DispatchQueue.global().async {
            let observer: @Sendable () -> Void = {
                guard pausedOnce.tryFire() else { return }
                enteredBParse.signal()
                allowResume.wait()
            }
            let result = try? PiSessionCostScanner.$sessionParseObserverForTesting.withValue(observer) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: day,
                    until: day,
                    now: day.addingTimeInterval(2),
                    options: options,
                    checkCancellation: nil)
            }
            resultBox.set(result)
            scan2Finished.signal()
        }

        #expect(enteredBParse.wait(timeout: .now() + 10) == .success)

        // Rewrite A in place to same-inode/same-size/same-mtime malformed JSON and run forced reread.
        try malformedContent.write(to: fileA, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stableMtime], ofItemAtPath: fileA.path)
        var forced = options
        forced.forceRescan = true
        let forcedScan = try Self.countedScan(
            provider: .pi, since: day, until: day, now: day.addingTimeInterval(3), options: forced)
        #expect(!forcedScan.result.isComplete)

        allowResume.signal()
        #expect(scan2Finished.wait(timeout: .now() + 10) == .success)

        let finalResult = resultBox.get()
        #expect(finalResult?.isComplete == false)
        #expect(!FileManager.default.fileExists(
            atPath: PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot).path))
    }

    @Test
    func `complete cache save serializes with unfinished cache lock`() throws {
        final class ResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: PiSessionCostScanner.DailyReportResult?
            func set(_ value: PiSessionCostScanner.DailyReportResult?) { self.lock.withLock { self.value = value } }
            func get() -> PiSessionCostScanner.DailyReportResult? { self.lock.withLock { self.value } }
        }

        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
        let shortSince = offset(-29)
        let wideSince = offset(-364)

        let recentURL = try Self.writeMessage(env: env, name: "a-recent.jsonl", day: offset(-2), input: 10, output: 0)
        let oldURL = try Self.writeMessage(env: env, name: "b-old.jsonl", day: offset(-90), input: 20, output: 0)
        let recoveringURL = try env.writePiSessionFile(relativePath: "c-recovering.jsonl", contents: "{\"partial\":")
        let validRecovering = try env.jsonl([
            Self.entry(env: env, day: offset(-120), id: "turn-3", input: 30, output: 0),
        ])
        try FileManager.default.setAttributes([.modificationDate: offset(-2)], ofItemAtPath: recentURL.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-90)], ofItemAtPath: oldURL.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-120)], ofItemAtPath: recoveringURL.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        let completeURL = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot)
        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        let lockURL = unfinishedURL.appendingPathExtension("lock")

        // Start from a completely empty cache directory (no complete cache, no auxiliary cache, no lock file).
        #expect(!FileManager.default.fileExists(atPath: completeURL.path))
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))

        // Pause the 30-day production scanner right before lock acquisition (while cache dir is still empty).
        let shortPausedBeforeLock = DispatchSemaphore(value: 0)
        let allowShortToProceed = DispatchSemaphore(value: 0)
        let shortDone = DispatchSemaphore(value: 0)
        let shortResult = ResultBox()

        DispatchQueue.global().async {
            let beforeLockHook: @Sendable () -> Void = {
                shortPausedBeforeLock.signal()
                allowShortToProceed.wait()
            }
            let result = try? PiSessionCostCacheIO.$beforeCompleteSaveLockForTesting.withValue(beforeLockHook) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: shortSince,
                    until: today,
                    now: today.addingTimeInterval(1),
                    options: options,
                    checkCancellation: nil)
            }
            shortResult.set(result)
            shortDone.signal()
        }

        #expect(shortPausedBeforeLock.wait(timeout: .now() + 10) == .success)
        #expect(!FileManager.default.fileExists(atPath: completeURL.path))
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))

        // While 30-day is paused, an incomplete 365-day scan creates auxiliary state for the first time.
        let wideIncomplete = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today.addingTimeInterval(2), options: options)
        #expect(!wideIncomplete.result.isComplete)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))
        #expect(FileManager.default.fileExists(atPath: lockURL.path))

        // Now repair the damaged old file and start a 365-day production scanner paused after complete write,
        // before pruning unfinished.json.
        try validRecovering.write(to: recoveringURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: offset(-120)], ofItemAtPath: recoveringURL.path)

        let widePausedBeforePrune = DispatchSemaphore(value: 0)
        let allowWidePrune = DispatchSemaphore(value: 0)
        let wideDone = DispatchSemaphore(value: 0)
        let wideResult = ResultBox()

        DispatchQueue.global().async {
            let afterWriteHook: @Sendable () -> Void = {
                widePausedBeforePrune.signal()
                allowWidePrune.wait()
            }
            let result = try? PiSessionCostCacheIO.$afterCompleteSaveBeforePruneForTesting.withValue(afterWriteHook) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: wideSince,
                    until: today,
                    now: today.addingTimeInterval(3),
                    options: options,
                    checkCancellation: nil)
            }
            wideResult.set(result)
            wideDone.signal()
        }

        #expect(widePausedBeforePrune.wait(timeout: .now() + 10) == .success)

        // Release the 30-day production writer: it MUST block on the lock instead of bypassing it.
        allowShortToProceed.signal()
        #expect(shortDone.wait(timeout: .now() + 0.15) == .timedOut)
        #expect(PiSessionCostCacheIO.load(cacheRoot: env.cacheRoot).files.count == 3)

        // Once the 365-day writer finishes pruning and releases the lock, both writers settle cleanly.
        allowWidePrune.signal()
        #expect(wideDone.wait(timeout: .now() + 5) == .success)
        #expect(shortDone.wait(timeout: .now() + 5) == .success)
        #expect(wideResult.get()?.isComplete == true)
        #expect(wideResult.get()?.report.summary?.totalTokens == 60)
        #expect(shortResult.get()?.isComplete == true)
        #expect(shortResult.get()?.report.summary?.totalTokens == 10)
        #expect(!FileManager.default.fileExists(atPath: unfinishedURL.path))

        // Second scenario from an empty cache directory: a 30-day complete scan finishing while a 365-day
        // scan is still incomplete must retain reusable long-window rows for the next 365-day scan.
        let env2 = try CostUsageTestEnvironment()
        defer { env2.cleanup() }
        let recent2 = try Self.writeMessage(env: env2, name: "a-recent.jsonl", day: offset(-2), input: 10, output: 0)
        let old2 = try Self.writeMessage(env: env2, name: "b-old.jsonl", day: offset(-90), input: 20, output: 0)
        let damaged2 = try env2.writePiSessionFile(relativePath: "c-damaged.jsonl", contents: "{\"partial\":")
        try FileManager.default.setAttributes([.modificationDate: offset(-2)], ofItemAtPath: recent2.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-90)], ofItemAtPath: old2.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-120)], ofItemAtPath: damaged2.path)
        let options2 = try Self.fixedRootOptions(env: env2, calendar: calendar)

        let short2Paused = DispatchSemaphore(value: 0)
        let allowShort2 = DispatchSemaphore(value: 0)
        let short2Done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let beforeLockHook: @Sendable () -> Void = {
                short2Paused.signal()
                allowShort2.wait()
            }
            _ = try? PiSessionCostCacheIO.$beforeCompleteSaveLockForTesting.withValue(beforeLockHook) {
                try PiSessionCostScanner.loadDailyReportResultCancellable(
                    provider: .pi,
                    since: shortSince,
                    until: today,
                    now: today.addingTimeInterval(1),
                    options: options2,
                    checkCancellation: nil)
            }
            short2Done.signal()
        }
        #expect(short2Paused.wait(timeout: .now() + 10) == .success)

        let wide2First = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today.addingTimeInterval(2), options: options2)
        #expect(!wide2First.result.isComplete)
        #expect(wide2First.parses == 3)

        allowShort2.signal()
        #expect(short2Done.wait(timeout: .now() + 5) == .success)

        // The 30-day complete write pruned only recent2; b-old.jsonl stays reusable in unfinished cache.
        let wide2Next = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today.addingTimeInterval(3), options: options2)
        #expect(!wide2Next.result.isComplete)
        #expect(wide2Next.parses == 1)
    }

    @Test
    func `rejected incoming rows from old pricing key preserve newer pricing unfinished cache`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let oldPricingKey = "pricing-p1"
        let newPricingKey = "pricing-p2"
        let url = try env.writePiSessionFile(relativePath: "session.jsonl", contents: "{\"a\":1}\n")
        let path = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let staleDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: path))
        let staleUsage = PiSessionFileUsage(mtimeUnixMs: 1000, size: 8, parsedBytes: 8, fileIdentity: "1:1")

        // File changes on disk and newer pricing P2 persists a valid unfinished entry.
        try "{\"a\":2}\n".write(to: url, atomically: false, encoding: .utf8)
        let currentDigest = try #require(try PiSessionCostCacheIO.fileContentSHA256(atPath: path))
        let currentUsage = PiSessionFileUsage(mtimeUnixMs: 2000, size: 8, parsedBytes: 8, fileIdentity: "1:1")
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [path: .init(usage: currentUsage, contentSHA256: currentDigest)],
            pricingKey: newPricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)

        // Old pricing P1 submits a non-empty candidate that fails disk digest verification.
        try PiSessionCostCacheIO.updateUnfinishedFiles(
            newlyParsed: [path: .init(usage: staleUsage, contentSHA256: staleDigest)],
            pricingKey: oldPricingKey,
            cacheRoot: env.cacheRoot,
            calendar: calendar)

        let unfinishedURL = PiSessionCostCacheIO.unfinishedScanURL(cacheRoot: env.cacheRoot)
        #expect(FileManager.default.fileExists(atPath: unfinishedURL.path))
        let loaded = PiSessionCostCacheIO.loadUnfinishedFiles(
            pricingKey: newPricingKey, cacheRoot: env.cacheRoot, calendar: calendar)
        #expect(loaded[path] == currentUsage)
    }

    @Test
    func `narrow window preserves deduplicated totals for cross-day duplicate id`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let calendar = try Self.utcCalendar()
        let today = try #require(ISO8601DateFormatter().date(from: "2026-09-19T12:00:00Z"))
        func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }

        let dedupURL = try env.writePiSessionFile(
            relativePath: "a-dedup.jsonl",
            contents: env.jsonl([
                ["type": "session", "id": "session-cross-day-dup"],
                Self.entry(env: env, day: offset(-5), id: "dup-1", input: 10, output: 0),
                Self.entry(env: env, day: offset(-90), id: "dup-1", input: 50, output: 0),
            ]))
        let damagedURL = try env.writePiSessionFile(relativePath: "b-old-damaged.jsonl", contents: "{broken\n")
        try FileManager.default.setAttributes([.modificationDate: offset(-5)], ofItemAtPath: dedupURL.path)
        try FileManager.default.setAttributes([.modificationDate: offset(-90)], ofItemAtPath: damagedURL.path)

        let options = try Self.fixedRootOptions(env: env, calendar: calendar)
        // Incomplete 365-day scan saves a-dedup.jsonl with the 90-day record winning for dup-1.
        let wide = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(!wide.result.isComplete)
        #expect(wide.parses == 2)

        // 30-day scan must cold-parse a-dedup.jsonl and report 10 tokens (matching cold 30-day parse, not 0).
        let short = try Self.countedScan(
            provider: .pi, since: offset(-29), until: today, now: today, options: options)
        #expect(short.result.isComplete)
        #expect(short.parses == 1)
        #expect(short.result.report.summary?.totalTokens == 10)

        // Repeat 365-day scan still reuses the 365-day unfinished row for a-dedup.jsonl without reparsing it.
        let wideAgain = try Self.countedScan(
            provider: .pi, since: offset(-364), until: today, now: today, options: options)
        #expect(!wideAgain.result.isComplete)
        #expect(wideAgain.parses == 1)
    }

    static func utcCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        return calendar
    }

    static func fixedRootOptions(
        env: CostUsageTestEnvironment,
        calendar: Calendar) throws -> PiSessionCostScanner.Options
    {
        let omp = env.root.appendingPathComponent("empty-omp", isDirectory: true)
        try FileManager.default.createDirectory(at: omp, withIntermediateDirectories: true)
        return PiSessionCostScanner.Options(
            piSessionsRoot: env.piSessionsRoot,
            ompSessionsRoot: omp,
            cacheRoot: env.cacheRoot,
            calendar: calendar,
            refreshMinIntervalSeconds: 0,
            environment: ["HOME": env.root.path])
    }

    static func writeMessage(
        env: CostUsageTestEnvironment,
        name: String,
        day: Date,
        input: Int = 10,
        output: Int = 5) throws -> URL
    {
        try env.writePiSessionFile(
            relativePath: name,
            contents: env.jsonl([self.entry(env: env, day: day, id: "turn-1", input: input, output: output)]))
    }

    static func entry(
        env: CostUsageTestEnvironment,
        day: Date,
        id: String,
        input: Int,
        output: Int,
        model: String = "gpt-5.6-sol") -> [String: Any]
    {
        [
            "type": "message",
            "id": id,
            "timestamp": env.isoString(for: day),
            "message": [
                "role": "assistant",
                "provider": "openai-codex",
                "model": model,
                "usage": ["input": input, "output": output, "totalTokens": input + output],
            ],
        ]
    }

    static func catalog(inputCostPerMillion: Double) throws -> ModelsDevCatalog {
        let json = """
        {"openai":{"id":"openai","models":{"gpt-5.6-sol":{
          "id":"gpt-5.6-sol",
          "cost":{"input":\(inputCostPerMillion),"output":30,"cache_read":0.5,"cache_write":6.25}
        }}}}
        """
        return try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(json.utf8))
    }

    static func currentPricingKey(now: Date, cacheRoot: URL) -> String {
        let artifact = ModelsDevCache.load(now: now, cacheRoot: cacheRoot).artifact
        return CostUsagePricingKey.codex(
            modelsDevArtifact: artifact,
            formulaVersion: 5,
            parserHash: CodexParserHash.value,
            modelsDevProviderIDs: CostUsagePricing.codexModelsDevProviderIDs.union(
                Set(CostUsagePricing.claudeFirstPartyModelsDevProviderIDs + ["amazon-bedrock"])),
            customPricingFingerprint: CostUsageCustomPricing.load().fingerprint)
    }

    static func countedScan(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date,
        options: PiSessionCostScanner.Options) throws -> (result: PiSessionCostScanner.DailyReportResult, parses: Int)
    {
        let counter = PiBreakdownParseCounter()
        let observer: @Sendable () -> Void = { counter.increment() }
        let result = try PiSessionCostScanner.$sessionParseObserverForTesting.withValue(observer) {
            try PiSessionCostScanner.loadDailyReportResultCancellable(
                provider: provider, since: since, until: until, now: now, options: options, checkCancellation: nil)
        }
        return (result, counter.value)
    }
}
