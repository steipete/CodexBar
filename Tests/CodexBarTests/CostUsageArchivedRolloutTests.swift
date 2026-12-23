import Foundation
import Testing
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

@Suite(.serialized)
struct CostUsageArchivedRolloutTests {
    #if os(macOS)
    @Test(arguments: [false, true])
    func `first open migrates the ledger and preserves archived costs after cache loss`(account: Bool) async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let directory = CostUsageStoreLocation.cacheDirectory(fileManager: fm)
        let root = account ? directory.appendingPathComponent("accounts/test", isDirectory: true) : nil
        let location = CostUsageStoreLocation(cacheRoot: root, fileManager: fm)
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let old = try env.writeCodexSessionFile(
            day: day, filename: "old.jsonl", contents: Self.rollout(env, day, tokens: 102))
        var options = Self.options(env)
        options.cacheRoot = location.cacheRoot
        func scan(_ options: CostUsageScanner.Options) -> CostUsageDailyReport {
            CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
        }
        let before = scan(options)
        #expect(before.summary?.totalTokens == 102)
        let oldCost = try #require(before.summary?.totalCostUSD)
        try Self.archive(old)
        let store = CostUsageStore(location: location, home: env.codexStoreHome)
        #expect(store.databaseURL == location.databaseURL)
        #expect(await store.readSnapshot().usageRows.count == 1)
        #expect(await store.rebuildCount == 0)

        try fm.removeItem(at: directory)
        _ = try env.writeCodexSessionFile(
            day: day, filename: "new.jsonl", contents: Self.rollout(env, day, tokens: 12))
        options.cacheRoot = location.databaseURL.deletingLastPathComponent().deletingLastPathComponent()
        let newCost = try #require(CostUsagePricing.codexCostUSD(
            model: "gpt-5.4", inputTokens: 12, cachedInputTokens: 0, outputTokens: 0))
        for force in [false, true, false] {
            options.forceRescan = force
            let after = scan(options)
            #expect(after.summary?.totalTokens == 114)
            let cost = try #require(after.summary?.totalCostUSD)
            #expect(abs(cost - oldCost - newCost) < 1e-9)
            #expect(await store.readSnapshot().usageRows.count == 2)
        }
    }

    @Test(arguments: [false, true])
    func `transient filesystem failures retry the original import on the same store`(blockSource: Bool) async throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        let legacy = CostUsageStore(cacheRoot: location.cacheRoot, home: "fixture")
        var metadata = CostUsageStoreMetadata.empty
        metadata.lastScanUnixMs = 123
        #expect(await legacy.setMetadata(metadata))
        let blocked = try #require(fm.urls(
            for: blockSource ? .cachesDirectory : .applicationSupportDirectory,
            in: .userDomainMask).first)
        let saved = fm.root.appendingPathComponent("saved")
        if blockSource {
            // A symlink loop makes stat fail even when tests run with elevated privileges.
            try fm.moveItem(at: blocked, to: saved)
            try fm.createSymbolicLink(at: blocked, withDestinationURL: blocked)
        } else {
            try Data().write(to: blocked)
        }
        let store = CostUsageStore(location: location, home: "fixture")
        #expect(await store.fetchMetadata() == .empty)
        #expect(await store.rebuildCount == 0)
        #expect(!fm.fileExists(atPath: location.databaseURL.path))
        try fm.removeItem(at: blocked)
        if blockSource { try fm.moveItem(at: saved, to: blocked) }
        #expect(await store.fetchMetadata() == metadata)
        #expect(await store.rebuildCount == 0)
    }
    #endif

    @Test
    func `a newly created session can reuse the old inode of a compressed rollout`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let old = try env.writeCodexSessionFile(
            day: day, filename: "old.jsonl", contents: Self.rollout(env, day, tokens: 102))
        #expect(try await Self.establish(env, day).sessionTokens == 102)
        try Self.archive(old)
        let new = try env.writeCodexSessionFile(
            day: day, filename: "new.jsonl", contents: Self.rollout(env, day, tokens: 12))
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let newID = try #require(CostUsageScanner.codexFileMetadata(fileURL: new).fileId)
        cache.files[old.path]?.codexScanFileId = newID
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        #expect(try await Self.establish(env, day).sessionTokens == 114)
        let restored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(restored.files[old.path]?.codexArchived == true)
        #expect(restored.files[new.path] != nil)
    }

    @Test
    func `a copied plain file with unchanged timestamps adopts its new inode`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let contents = Self.forkParentRollout(env: env, id: "copied", at: day)
        let plain = try env.writeCodexSessionFile(day: day, filename: "copied.jsonl", contents: contents)
        #expect(try await Self.establish(env, day).sessionTokens == 1000)
        let currentID = try #require(CostUsageScanner.codexFileMetadata(fileURL: plain).fileId)
        let device = try #require(currentID.split(separator: ":").first)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        cache.files[plain.path]?.codexScanFileId = "\(device):0"
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        let after = try await Self.establish(env, day)
        #expect(after.sessionTokens == 1000)
        #expect(after.historyCoverageIsEstablished)
        let restored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(restored.files[plain.path]?.codexScanFileId == currentID)
        #expect(restored.codexScanCatchUpPending != true)
    }

    @Test
    func `archiving parsed rollouts retains totals and coverage in both roots`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let first = try env.writeCodexSessionFile(day: day, filename: "first.jsonl", contents: Self.rollout(env, day))
        let second = env.codexArchivedSessionsRoot.appendingPathComponent("second.jsonl")
        try Self.rollout(env, day, tokens: 70).write(to: second, atomically: true, encoding: .utf8)
        let before = try await Self.establish(env, day)
        #expect(before.sessionTokens == 400)
        #expect((before.sessionCostUSD ?? 0) > 0)
        try Self.archive(first)
        try Self.archive(second)
        let after = try await Self.establish(env, day)
        #expect(after.sessionTokens == before.sessionTokens)
        #expect(after.sessionCostUSD == before.sessionCostUSD)
        #expect(after.historyCoverageIsEstablished)
        try FileManager.default.removeItem(at: first.appendingPathExtension("zst"))
        #expect(try await Self.establish(env, day).sessionTokens == 70)
    }

    @Test
    func `an archived rollout survives a parser hash change and another home scan`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let plain = try env.writeCodexSessionFile(day: day, filename: "first.jsonl", contents: Self.rollout(env, day))
        #expect(try await Self.establish(env, day).sessionTokens == 330)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        var usage = try #require(cache.files[plain.path])
        usage.codexParserRevision = 0
        cache.files[plain.path] = usage
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        try Self.archive(plain)
        let databaseURL = CostUsageStore(cacheRoot: env.cacheRoot).databaseURL
        var database: OpaquePointer?
        try #require(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
        let oldHash = "archive-test-predecessor"
        let version = CostUsageStore.combinedSchemaVersion(base: CostUsageStore.baseSchemaVersion, parserHash: oldHash)
        try #require(sqlite3_exec(
            database,
            "UPDATE meta SET value = '\(oldHash)' WHERE key = 'parser_hash'; PRAGMA user_version = \(version)",
            nil,
            nil,
            nil) == SQLITE_OK)
        sqlite3_close(database)
        let other = env.root.appendingPathComponent("other/sessions")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        var options = Self.options(env)
        options.codexSessionsRoot = other
        _ = CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
        let retained = try #require(await CostUsageFetcher.loadCachedCodexTokenSnapshot(
            now: day,
            codexHomePath: env.codexHomeRoot.path,
            historyDays: 1,
            allowScopedCodexHome: true,
            includePiSessions: false,
            scannerOptions: Self.options(env)))
        #expect(retained.sessionTokens == 330)
        #expect(retained.historyCoverageIsEstablished)
        #expect(try await Self.establish(env, day).sessionTokens == 330)
    }

    @Test
    func `both rollout forms count once during paged scans`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let plain = try env.writeCodexSessionFile(day: day, filename: "both.jsonl", contents: Self.rollout(env, day))
        try Data("unread archive".utf8).write(to: plain.appendingPathExtension("zst"))
        #expect(try await Self.establish(env, day).sessionTokens == 330)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        cache.codexScanCatchUpPending = true
        cache.codexScanTotalFiles = 600
        cache.codexScanInventoryPaths = (0..<600).map {
            env.codexSessionsRoot.appendingPathComponent("pending-\($0).jsonl").path
        }
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        try Self.archive(plain)
        var options = Self.options(env)
        options.maxCodexScanDurationPerRefresh = 60
        for _ in 0..<3 {
            let report = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: options)
            #expect(report.summary?.totalTokens == 330)
        }
    }

    @Test
    func `a restored plain sibling preserves the debounced report then replaces archived usage`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let plain = try env.writeCodexSessionFile(
            day: day,
            filename: "restored.jsonl",
            contents: Self.rollout(env, day))
        #expect(try await Self.establish(env, day).sessionTokens == 330)
        try Self.archive(plain)
        #expect(try await Self.establish(env, day).sessionTokens == 330)

        try Self.rollout(env, day, tokens: 660).write(to: plain, atomically: true, encoding: .utf8)
        var options = Self.options(env)
        options.refreshMinIntervalSeconds = 3600
        let debounced = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: options)
        #expect(debounced.summary?.totalTokens == 330)
        #expect(try await Self.establish(env, day).sessionTokens == 660)
    }

    @Test
    func `forced and changed lookback windows retain archived accounting`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let olderDay = day.addingTimeInterval(-3 * 86400)
        let plain = try env.writeCodexSessionFile(
            day: day, filename: "retained.jsonl", contents: Self.rollout(env, day))
        let older = try env.writeCodexSessionFile(
            day: olderDay, filename: "older.jsonl", contents: Self.rollout(env, olderDay, tokens: 70))
        var options = Self.options(env)
        let initial = CostUsageScanner.loadDailyReport(
            provider: .codex, since: olderDay, until: day, now: day, options: options)
        #expect(initial.summary?.totalTokens == 400)
        try Self.archive(plain)
        try Self.archive(older)
        options.forceRescan = true
        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: options)
        #expect(narrow.summary?.totalTokens == 330)
        options.forceRescan = false
        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex, since: olderDay, until: day, now: day, options: options)
        #expect(wide.summary?.totalTokens == 400)
        #expect(try await Self.establish(env, day).historyCoverageIsEstablished)
    }

    @Test
    func `storage budgets preserve archived rows outside a narrowed report window`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let olderDay = day.addingTimeInterval(-3 * 86400)
        let older = try env.writeCodexSessionFile(
            day: olderDay, filename: "older.jsonl", contents: Self.rollout(env, olderDay, tokens: 70))
        let options = Self.options(env)
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex, since: olderDay, until: day, now: day, options: options)
        try Self.archive(older)
        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        _ = await store.enforceBudgets(
            maxRows: 0,
            maxFileBytes: 0,
            requestedSinceDay: "2026-08-30",
            requestedUntilDay: "2026-08-30")
        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex, since: olderDay, until: day, now: day, options: options)
        #expect(wide.summary?.totalTokens == 70)
        _ = await store.retainDayWindow(sinceDay: "2026-08-30", untilDay: "2026-08-30")
        #expect(await store.readSnapshot().files.isEmpty)
    }

    @Test
    func `unrelated zstd files are ignored`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        try Data("not a zstd frame".utf8)
            .write(to: env.codexArchivedSessionsRoot.appendingPathComponent("unseen.jsonl.zst"))
        let report = try await Self.establish(env, day)
        #expect((report.sessionTokens ?? 0) == 0)
    }

    @Test
    func `a fork resolves a parent archived after its plain rollout was cached`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let parentDay = try env.makeLocalNoon(year: 2026, month: 8, day: 1)
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 17)
        let parentId = "0199f0a0-0000-7000-8000-000000000020"
        let childId = "0199f0a0-0000-7000-8000-000000000021"
        let parentName = "rollout-2026-08-01T12-00-00-\(parentId).jsonl"
        let parentContents = Self.forkParentRollout(env: env, id: parentId, at: parentDay)
        let parentURL = try env.writeCodexSessionFile(day: parentDay, filename: parentName, contents: parentContents)
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        func refresh(on date: Date) -> Int? {
            CostUsageScanner.loadDailyReport(provider: .codex, since: date, until: date, now: date, options: options)
                .summary?.totalTokens
        }
        for _ in 0..<3 {
            _ = refresh(on: parentDay)
        }
        #expect(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome).files.values
            .contains { $0.sessionId == parentId })

        // Codex archives the parent; a fork of it is scanned later, with the parent outside the window.
        try Self.archive(parentURL)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-2026-09-17T12-00-00-\(childId).jsonl",
            contents: Self.forkChildRollout(env: env, id: childId, parent: parentId, at: day))
        var total: Int?
        for _ in 0..<4 {
            total = refresh(on: day)
        }

        #expect(total == 20)
        let child = try #require(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome).files
            .values.first {
                $0.sessionId == childId
            })
        #expect(!CostUsageScanner.isUnresolvedMissingParentFork(child))
    }

    @Test
    func `an archived fork keeps its inherited baseline after its ancestor is archived`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let firstDay = try env.makeLocalNoon(year: 2026, month: 8, day: 1)
        let parentDay = try env.makeLocalNoon(year: 2026, month: 8, day: 2)
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 3)
        let firstID = "0199f0a0-0000-7000-8000-000000000030"
        let parentID = "0199f0a0-0000-7000-8000-000000000031"
        let childID = "0199f0a0-0000-7000-8000-000000000032"
        let first = try env.writeCodexSessionFile(
            day: firstDay,
            filename: "rollout-2026-08-01T12-00-00-\(firstID).jsonl",
            contents: Self.forkParentRollout(env: env, id: firstID, at: firstDay))
        var options = Self.options(env)
        func refresh(_ date: Date) -> Int? {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: date, until: date, now: date, options: options).summary?.totalTokens
        }
        for _ in 0..<3 {
            #expect(refresh(firstDay) == 1000)
        }
        let parent = try env.writeCodexSessionFile(
            day: parentDay,
            filename: "rollout-2026-08-02T12-00-00-\(parentID).jsonl",
            contents: Self.forkChildRollout(env: env, id: parentID, parent: firstID, at: parentDay))
        for _ in 0..<3 {
            #expect(refresh(parentDay) == 20)
        }
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        cache.codexScanCatchUpPending = true
        cache.codexScanTotalFiles = 600
        cache.codexScanInventoryPaths = (0..<600).map {
            env.codexSessionsRoot.appendingPathComponent("pending-\($0).jsonl").path
        }
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        options.maxCodexScanDurationPerRefresh = 60
        try Self.archive(first)
        try Self.archive(parent)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-2026-08-03T12-00-00-\(childID).jsonl",
            contents: Self.forkChildRollout(
                env: env, id: childID, parent: parentID, at: day, inherited: 1020, added: 30))
        var total: Int?
        for _ in 0..<4 {
            total = refresh(day)
        }
        #expect(total == 30)
    }

    private static func forkMetadata(
        env: CostUsageTestEnvironment,
        id: String,
        parent: String?,
        at date: Date) -> String
    {
        let fork = parent.map { #","forked_from_id":"\#($0)""# } ?? ""
        return #"{"type":"session_meta","payload":{"id":"\#(id)","source":"vscode","#
            + #""thread_source":"user","timestamp":"\#(env.isoString(for: date))"\#(fork)}}"#
    }

    private static func forkTokens(env: CostUsageTestEnvironment, _ input: Int, last: Int, at date: Date) -> String {
        #"{"type":"event_msg","timestamp":"\#(env.isoString(for: date))","payload":{"type":"token_count","#
            + #""info":{"model":"gpt-5.4","total_token_usage":{"input_tokens":\#(input),"output_tokens":0},"#
            + #""last_token_usage":{"input_tokens":\#(last),"output_tokens":0}}}}"#
    }

    /// A parent session that used 1,000 tokens.
    private static func forkParentRollout(env: CostUsageTestEnvironment, id: String, at date: Date) -> String {
        [
            self.forkMetadata(env: env, id: id, parent: nil, at: date),
            self.forkTokens(env: env, 1000, last: 1000, at: date),
        ].joined(separator: "\n") + "\n"
    }

    /// A fork with known inherited counters and its own suffix.
    private static func forkChildRollout(
        env: CostUsageTestEnvironment,
        id: String,
        parent: String,
        at date: Date,
        inherited: Int = 1000,
        added: Int = 20)
        -> String
    {
        [
            self.forkMetadata(env: env, id: id, parent: parent, at: date),
            self.forkTokens(env: env, inherited, last: inherited, at: date.addingTimeInterval(1)),
            self.forkTokens(env: env, inherited + added, last: added, at: date.addingTimeInterval(2)),
        ].joined(separator: "\n") + "\n"
    }

    private static func options(_ env: CostUsageTestEnvironment) -> CostUsageScanner.Options {
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        return options
    }

    private static func establish(_ env: CostUsageTestEnvironment, _ day: Date) async throws -> CostUsageTokenSnapshot {
        var result: CostUsageTokenSnapshot?
        for _ in 0..<3 {
            result = try await CostUsageFetcher.loadTokenSnapshot(
                provider: .codex,
                environment: [:],
                now: day,
                codexHomePath: env.codexHomeRoot.path,
                historyDays: 1,
                allowPricingRefresh: false,
                includePiSessions: false,
                bypassScannerDebounce: true,
                scannerOptions: Self.options(env))
        }
        return try #require(result)
    }

    private static func archive(_ plain: URL) throws {
        try Data("archive is never read".utf8).write(to: plain.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at: plain)
    }

    private static func rollout(_ env: CostUsageTestEnvironment, _ day: Date, tokens: Int = 330) -> String {
        let context = #"{"type":"turn_context","timestamp":"\#(env.isoString(for: day))","#
            + #""payload":{"model":"gpt-5.4"}}"#
        let timestamp = env.isoString(for: day.addingTimeInterval(1))
        let usage = #"{"type":"event_msg","timestamp":"\#(timestamp)","#
            + #""payload":{"type":"token_count","info":{"model":"gpt-5.4","#
            + #""last_token_usage":{"input_tokens":\#(tokens),"output_tokens":0}}}}"#
        return "\(context)\n\(usage)\n"
    }
}

extension CostUsageArchivedRolloutTests {
    /// A standards-compliant frame with raw blocks, so fixtures don't need a compressor.
    private static func frame(_ text: String, window: UInt8 = 0x58) -> Data {
        let bytes = Data(text.utf8)
        var data = Data([0x28, 0xB5, 0x2F, 0xFD, 0, window])
        for start in stride(from: 0, to: bytes.count, by: 65536) {
            let end = min(start + 65536, bytes.count)
            let header = (end - start) << 3 | (end == bytes.count ? 1 : 0)
            for shift in [0, 8, 16] {
                data.append(UInt8(truncatingIfNeeded: header >> shift))
            }
            data.append(bytes[start..<end])
        }
        return data
    }

    @Test
    func `archive backfill repairs zero byte rows and plain siblings win`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let empty = try env.writeCodexSessionFile(day: day, filename: "rollout-empty.jsonl", contents: "")
        let plain = try env.writeCodexSessionFile(
            day: day, filename: "rollout-live.jsonl", contents: Self.rollout(env, day, tokens: 12))
        try Self.frame(Self.rollout(env, day)).write(to: plain.appendingPathExtension("zst"))
        #expect(try await Self.establish(env, day).sessionTokens == 12)
        let initial = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(initial.files[empty.path]?.size == 0)
        try FileManager.default.removeItem(at: empty)
        try Self.frame(Self.rollout(env, day, tokens: 102)).write(to: empty.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at: plain)
        let result = try await Self.establish(env, day)
        #expect(result.sessionTokens == 114)
        #expect(result.historyCoverageIsEstablished)
    }

    @Test(arguments: ["2026-08-30", "2026-07-01"])
    func `unseen compressed parent resolves a fork in a single refresh`(partition: String) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let parent = "0199f0a0-0000-7000-8000-000000000091"
        let parentDay = try #require(CostUsageScanner.parseDayKey(partition))
        let file = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-\(partition)-\(parent).jsonl.zst")
        try Self.frame(Self.forkParentRollout(env: env, id: parent, at: parentDay)).write(to: file)
        _ = try env.writeCodexSessionFile(
            day: day,
            filename: "rollout-child.jsonl",
            contents: Self.forkChildRollout(env: env, id: "child", parent: parent, at: day))
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: Self.options(env))
        #expect(report.summary?.totalTokens == (partition == "2026-08-30" ? 1020 : 20))
    }

    @Test
    func `invalid frames discard every row and only a new stamp permits retry`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let contents = Self.rollout(env, day) + String(repeating: "{}\n", count: 100_000)
        let valid = Self.frame(contents)
        let damaged = [valid.dropLast(), valid + Data([0xFF]), Self.frame(contents, window: 0x90)]
        for (index, bytes) in damaged.enumerated() {
            try bytes.write(to: env.codexArchivedSessionsRoot.appendingPathComponent("rollout-\(index).jsonl.zst"))
        }
        func scan() -> Int {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: Self.options(env)).summary?
                .totalTokens ?? 0
        }
        #expect(scan() == 0)
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.files.count == 3)
        #expect(cache.files.values.allSatisfy { $0.codexScanFileId == "zstd:unreadable" && $0.days.isEmpty })
        #expect(scan() == 0)
        try valid.write(to: env.codexArchivedSessionsRoot.appendingPathComponent("rollout-0.jsonl.zst"))
        #expect(scan() == 330)
    }

    @Test
    func `access denied does not keep the archive queue pending and permission repair restores usage`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let file = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-denied.jsonl.zst")
        try Self.frame(Self.rollout(env, day)).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        guard !FileManager.default.isReadableFile(atPath: file.path) else { return }
        func scan() -> Int {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: Self.options(env)).summary?
                .totalTokens ?? 0
        }
        #expect(scan() == 0)
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.codexScanCatchUpPending != true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(scan() == 330)
    }

    @Test
    func `archive catch up saves recent progress and skips out of window archives`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        for (date, count) in [("2026-08-30", 102), ("2026-08-29", 12), ("2026-07-01", 400)] {
            try Self.frame(Self.rollout(env, day, tokens: count)).write(
                to: env.codexArchivedSessionsRoot.appendingPathComponent("rollout-\(date).jsonl.zst"))
        }
        let live = Self.rollout(env, day, tokens: 17)
        let plain = try env.writeCodexSessionFile(day: day, filename: "rollout-live.jsonl", contents: live)
        var options = Self.options(env)
        options.maxCodexScanBytesPerRefresh = Int64(live.utf8.count + 400)
        func scan() -> CostUsageCache {
            _ = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day.addingTimeInterval(-86400), until: day, now: day, options: options)
            return CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        }
        let partial = scan()
        #expect(partial.codexScanCatchUpPending == true)
        #expect(partial.files[plain.path]?.codexScanComplete == true)
        let root = env.codexArchivedSessionsRoot
        let newest = root.appendingPathComponent("rollout-2026-08-30.jsonl").path
        let older = root.appendingPathComponent("rollout-2026-08-29.jsonl").path
        #expect(partial.files[newest]?.codexScanComplete == true)
        #expect(partial.files[older]?.codexScanComplete == false)
        CostUsageScanner.resetCodexDirectoryCursorsForTesting(under: env.root)
        options = Self.options(env)
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: options)
        let narrowed = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(narrowed.codexScanCatchUpPending != true)
        #expect(narrowed.files[older]?.codexRows?.isEmpty != false)
        let finished = scan()
        #expect(finished.codexScanCatchUpPending != true)
        #expect(finished.files.count == 3)
        #expect(finished.files.values.flatMap { $0.codexRows ?? [] }.reduce(0) { $0 + $1.input } == 131)
    }

    @Test
    func `cancelling during archive decoding never publishes a prefix`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let file = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-big.jsonl.zst")
        let text = Self.rollout(env, day) + String(repeating: String(repeating: " ", count: 4096) + "\n", count: 1024)
        try Self.frame(text).write(to: file)
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        var options = Self.options(env)
        options.codexScanWorkRecorderForTesting = recorder
        var checks = 0
        #expect(throws: CancellationError.self) {
            _ = try CostUsageScanner.loadDailyReportCancellable(
                provider: .codex, since: day, until: day, now: day, options: options)
            {
                guard !recorder.attemptedCodexFilePaths().isEmpty else { return }
                checks += 1
                if checks == 8 { throw CancellationError() }
            }
        }
        #expect(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome).files.isEmpty)
    }
}

extension CostUsageArchivedRolloutTests {
    @Test
    func `the gap between unlink and compression retains the last completed rollout`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let file = try env.writeCodexSessionFile(
            day: day, filename: "rollout-2026-08-30.jsonl", contents: Self.rollout(env, day))
        func scan() -> Int? {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: Self.options(env)).summary?.totalTokens
        }
        #expect(scan() == 330)
        try FileManager.default.removeItem(at: file)
        #expect(scan() == 330)
        try Data("already indexed".utf8).write(to: file.appendingPathExtension("zst"))
        #expect(scan() == 330)
    }

    @Test
    func `an unreadable frame preserves the indexed plain prefix until repair`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let prefix = Self.forkParentRollout(env: env, id: "partial", at: day)
        let text = prefix + Self.forkTokens(env: env, 1020, last: 20, at: day.addingTimeInterval(1)) + "\n"
        let file = try env.writeCodexSessionFile(day: day, filename: "rollout-prefix.jsonl", contents: text)
        var options = Self.options(env)
        options.maxCodexSessionFileBytes = Int64(prefix.utf8.count)
        func scan() -> Int? {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: options).summary?.totalTokens
        }
        #expect(scan() == 1000)
        options = Self.options(env)
        let archive = file.appendingPathExtension("zst")
        try FileManager.default.removeItem(at: file)
        try Self.frame(text).dropLast().write(to: archive)
        #expect(scan() == 1000)
        #expect(scan() == 1000)
        try Self.frame(text).write(to: archive)
        #expect(scan() == 1020)
    }

    @Test(arguments: [false, true])
    func `compression retains the longer same day history`(stale: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let prefix = Self.forkParentRollout(env: env, id: "changed", at: day)
        let text = prefix + Self.forkTokens(env: env, 1020, last: 20, at: day.addingTimeInterval(2)) + "\n"
        let file = try env.writeCodexSessionFile(
            day: day, filename: "rollout-changed.jsonl", contents: stale ? text : prefix)
        func scan() -> Int? {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: Self.options(env)).summary?.totalTokens
        }
        #expect(scan() == (stale ? 1020 : 1000))
        try Self.frame(stale ? prefix : text).write(to: file.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at: file)
        #expect(scan() == 1020)
        #expect(scan() == 1020)
    }

    @Test(arguments: [false, true])
    func `a request recorded during compression supersedes its plain token count`(reordered: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let lines = try CostUsageRequestLedgerMigrationTests.offsetLedgerLines(
            day: day, env: env, scenario: (ledgerFirst: false, offsetMs: reordered ? 0 : 400), inputs: [100, 200])
            .split(separator: "\n")
        // The first request can be confirmed after a second provisional count.
        let prefix = (reordered ? [0, 1, 2, 4] : [0, 1, 2]).map { lines[$0] }.joined(separator: "\n") + "\n"
        let text = prefix + lines[3] + "\n"
        let file = try env.writeCodexSessionFile(day: day, filename: "rollout-mirror.jsonl", contents: prefix)
        func scan() -> [CostUsageScanner.CodexUsageRow] {
            _ = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: Self.options(env))
            return CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
                .files[file.path]?.codexRows ?? []
        }
        let initial = scan()
        #expect(initial.count == (reordered ? 2 : 1))
        #expect(initial.first?.responseID == nil)
        try Self.frame(text).write(to: file.appendingPathExtension("zst"))
        try FileManager.default.removeItem(at: file)
        let replaced = scan()
        #expect(replaced.count == initial.count)
        #expect(replaced.compactMap(\.responseID).count == 1)
    }

    enum FirstRead: CaseIterable { case archive, plainStart, plainEnd }

    @Test(arguments: FirstRead.allCases)
    func `an immutable archive keeps requests across a wider window without append state`(first: FirstRead) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let older = day.addingTimeInterval(-7 * 86400)
        let url = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-spanning.jsonl")
        let text = Self.forkMetadata(env: env, id: "spanning", parent: nil, at: older) + "\n"
            + Self.forkTokens(env: env, 100, last: 100, at: older) + "\n"
            + Self.forkTokens(env: env, 120, last: 20, at: day) + "\n"
        try Self.frame(text).write(to: url.appendingPathExtension("zst"))
        func scan(from start: Date, until end: Date) -> Int? {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: start, until: end, now: day, options: Self.options(env)).summary?.totalTokens
        }
        if first != .archive { try text.write(to: url, atomically: true, encoding: .utf8) }
        if first == .plainStart {
            #expect(scan(from: older, until: older) == 100)
        } else {
            #expect(scan(from: day, until: day) == 20)
        }
        if first != .archive { try FileManager.default.removeItem(at: url) }
        #expect(scan(from: older, until: day) == 120)
        let cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let usage = try #require(cache.files[url.path])
        #expect(usage.codexRows?.count == 2)
        #expect(usage.codexRequestLedgerState?.legacyRowIndices.isEmpty != false)
        #expect(usage.seenRawTotals == nil)
        try (text + Self.forkTokens(env: env, 130, last: 10, at: day.addingTimeInterval(1)) + "\n")
            .write(to: url, atomically: true, encoding: .utf8)
        #expect(scan(from: older, until: day) == 130)
    }

    @Test
    func `two roots resolving to one directory publish its archive once`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let fm = FileManager.default
        try fm.removeItem(at: env.codexArchivedSessionsRoot)
        try fm.createSymbolicLink(at: env.codexArchivedSessionsRoot, withDestinationURL: env.codexSessionsRoot)
        let url = env.codexSessionsRoot.appendingPathComponent("rollout-shared.jsonl.zst")
        try Self.frame(Self.forkParentRollout(env: env, id: "shared", at: day)).write(to: url)
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        var options = Self.options(env)
        options.codexScanWorkRecorderForTesting = recorder
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: options)
        #expect(report.summary?.totalTokens == 1000)
        #expect(recorder.snapshot().codexFileScanAttempts == 1)
    }

    @Test
    func `a restarted byte limited reader finishes an oversized archive while timed slices stay bounded`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let file = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-big.jsonl.zst")
        let text = Self.rollout(env, day) + String(repeating: " ", count: 8192) + "\n"
        try Self.frame(text).write(to: file)
        var options = Self.options(env)
        options.maxCodexSessionFileBytes = 2048
        options.maxCodexScanBytesPerRefresh = 4096
        func restartedScan() -> Int {
            CostUsageScanner.resetCodexDirectoryCursorsForTesting(under: env.root)
            return CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: options).summary?.totalTokens ?? 0
        }
        #expect(restartedScan() == 0)
        options.maxCodexScanDurationPerRefresh = 60
        #expect(restartedScan() == 0)
        options.maxCodexScanDurationPerRefresh = nil
        #expect(restartedScan() == 330)
    }

    @Test
    func `sliced archives keep partial usage private and do not reopen after settling`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let url = try env.writeCodexSessionFile(day: day, filename: "rollout-2026-08-30.jsonl", contents: "")
        try FileManager.default.removeItem(at: url)
        let text = Self.rollout(env, day) + String(repeating: " ", count: 8192) + "\n"
        try Self.frame(text).write(to: url.appendingPathExtension("zst"))
        var options = Self.options(env)
        options.maxCodexSessionFileBytes = 2048
        func scan() -> Int {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: options).summary?.totalTokens ?? 0
        }
        for _ in 0..<4 {
            #expect(scan() == 0)
            let partial = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
            #expect(partial.codexScanCatchUpPending == true)
            #expect(partial.files[url.path]?.codexRows?.isEmpty != false)
        }
        #expect(scan() == 330)
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        options.codexScanWorkRecorderForTesting = recorder
        #expect(scan() == 330)
        #expect(recorder.attemptedCodexFilePaths().isEmpty)
    }

    @Test
    func `a compressed fork replays when its missing parent arrives`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let child = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-child.jsonl.zst")
        let parent = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-parent.jsonl.zst")
        try Self.frame(Self.forkChildRollout(env: env, id: "child", parent: "parent", at: day)).write(to: child)
        func scan() -> Int {
            CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: Self.options(env)).summary?
                .totalTokens ?? 0
        }
        #expect(scan() == 0)
        try Self.frame(Self.forkParentRollout(env: env, id: "parent", at: day)).write(to: parent)
        #expect(scan() == 1020)
        #expect(scan() == 1020)
    }
}

extension CostUsageArchivedRolloutTests {
    @Test
    func `archive discovery follows the configured root but skips nested links`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fm = FileManager.default
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let root = env.root.appendingPathComponent("linked")
        let outside = env.root.appendingPathComponent("outside")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.removeItem(at: env.codexArchivedSessionsRoot)
        try fm.createSymbolicLink(at: env.codexArchivedSessionsRoot, withDestinationURL: root)
        let partition = env.codexSessionsRoot.appendingPathComponent("2026/08/30")
        try fm.createDirectory(at: partition.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: partition, withDestinationURL: outside)
        try Self.frame(Self.rollout(env, day, tokens: 12)).write(to: root.appendingPathComponent("rollout-a.jsonl.zst"))
        try Self.frame(Self.rollout(env, day)).write(to: outside.appendingPathComponent("rollout-b.jsonl.zst"))
        let report = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: Self.options(env))
        #expect(report.summary?.totalTokens == 12)
    }

    @Test
    func `an archive linked from another disk counts once`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let fm = FileManager.default
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 30)
        let target = env.root.appendingPathComponent("external/rollout-a.jsonl.zst")
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.frame(Self.rollout(env, day, tokens: 12)).write(to: target)
        try fm.createSymbolicLink(
            at: env.codexArchivedSessionsRoot.appendingPathComponent(target.lastPathComponent),
            withDestinationURL: target)
        let plain = env.codexArchivedSessionsRoot.appendingPathComponent("rollout-a.jsonl")
        try fm.createSymbolicLink(at: plain, withDestinationURL: target.deletingPathExtension())
        var options = Self.options(env)
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        options.codexScanWorkRecorderForTesting = recorder
        for _ in 0..<3 {
            let report = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day, options: options)
            #expect(report.summary?.totalTokens == 12)
        }
        // The listing also attempts the dangling plain path. Only a decoded frame processes a row.
        #expect(recorder.snapshot().usageRowsProcessed == 1)
    }
}
