import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#endif

/// An update reads the ledger only when something it depends on has changed.
/// Serialized because dozens of scans at once starve suites with short time limits.
@Suite(.serialized)
struct CodexHistoryReuseTests {
    fileprivate struct Fixture {
        let env: CostUsageTestEnvironment
        let day: Date
        let trace: URL
        let work = CostUsageScanner.CodexScanWorkRecorder()
        /// Other suites share the process, and only a few stores stay open.
        var store: CostUsageStore
        /// The command line scans without one, the app with one.
        var hasTimeLimit = true
        let pause = CostUsageScanner.CodexArchives.Pause()

        init() throws {
            self.env = try CostUsageTestEnvironment()
            // The tier lookup keeps its place in the log only for windows that reach today.
            self.day = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 60 * 60)
            self.trace = self.env.codexHomeRoot.appendingPathComponent("logs_2.sqlite")
            self.store = CostUsageStore(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
        }

        var options: CostUsageScanner.Options {
            var options = CostUsageScanner.Options(
                codexSessionsRoot: self.env.codexSessionsRoot,
                claudeProjectsRoots: [],
                cacheRoot: self.env.cacheRoot,
                codexTraceDatabaseURL: self.trace)
            options.codexScanWorkRecorderForTesting = self.work
            if !self.hasTimeLimit { options.maxCodexScanDurationPerRefresh = 0 }
            options.readCodexArchives = true
            options.codexArchivePause = self.pause
            return options
        }

        func usage(_ input: Int, turn: String = "turn") -> String {
            """
            {"type":"event_msg","timestamp":"\(self.env.isoString(for: self.day))","payload":{"type":"task_started",\
            "turn_id":"\(turn)"}}
            {"type":"event_msg","timestamp":"\(self.env.isoString(for: self.day))","payload":{"type":"token_count",\
            "info":{"model":"gpt-5.5","total_token_usage":{"input_tokens":\(input),"output_tokens":10}}}}

            """
        }

        func session(_ id: String, input: Int = 100) -> String {
            """
            {"type":"session_meta","timestamp":"\(self.env.isoString(for: self.day))",\
            "payload":{"session_id":"\(id)","cwd":"/work/\(id)"}}
            {"type":"turn_context","timestamp":"\(self.env.isoString(for: self.day))","payload":{"model":"gpt-5.5"}}

            """ + self.usage(input, turn: "turn-\(id)")
        }

        @discardableResult
        func write(_ id: String, input: Int = 100) throws -> URL {
            try self.env.writeCodexSessionFile(
                day: self.day, filename: "rollout-\(id).jsonl", contents: self.session(id, input: input))
        }

        func append(_ text: String, to url: URL) throws {
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        }

        /// Returns the history and whether it took a scan.
        func update(
            at now: Date,
            bypassDebounce: Bool = true,
            historyDays: Int = 30,
            for context: CostUsageReportContext = .regular) async throws -> (CostUsageTokenSnapshot, scanned: Bool)
        {
            let before = self.work.snapshot()
            var hooks = CostUsageStoreTestHooks.current
            hooks.scanStoreOverride = self.store
            let result = try await CostUsageStoreTestHooks.$current.withValue(hooks) {
                try await CostUsageFetcher.loadTokenResult(
                    provider: .codex,
                    environment: [:],
                    now: now,
                    historyDays: historyDays,
                    allowPricingRefresh: false,
                    includePiSessions: false,
                    bypassScannerDebounce: bypassDebounce,
                    scannerOptions: self.options,
                    reportContext: context)
            }
            return (result.snapshot, self.work.snapshot() != before)
        }

        /// Returns the history that the app shows before its first update.
        func preview(at now: Date, includeQuotaSlices: Bool = true) async throws -> CostUsageTokenSnapshot {
            var hooks = CostUsageStoreTestHooks.current
            hooks.scanStoreOverride = self.store
            return try #require(await CostUsageStoreTestHooks.$current.withValue(hooks) {
                await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
                    now: now,
                    includePiSessions: false,
                    includeQuotaSlices: includeQuotaSlices,
                    scannerOptions: self.options,
                    environment: [:])
            }).snapshot
        }

        mutating func restart() {
            self.store = CostUsageStore(cacheRoot: self.env.cacheRoot, home: self.env.codexStoreHome)
            CostUsageScanner.dropCodexPriorityTurnsMemo(databaseURL: self.trace)
        }

        /// A first scan can leave work for the next one, and only a finished history is kept.
        func settle(from start: Date? = nil) async throws {
            let start = start ?? self.day.addingTimeInterval(-60)
            for offset in 0..<8 where try await !self.update(at: start.addingTimeInterval(Double(offset))).scanned {
                return
            }
            Issue.record("The history never settled.")
        }

        func setPrices(codex: Double, elsewhere: Double) throws {
            func provider(_ id: String, _ price: Double) -> String {
                #""\#(id)":{"id":"\#(id)","name":"\#(id)","models":{"gpt-5.5":{"id":"gpt-5.5","name":"GPT","#
                    + #""cost":{"input":\#(price),"output":\#(price)}}}}"#
            }
            let catalog = try JSONDecoder().decode(
                ModelsDevCatalog.self,
                from: Data("{\(provider("openai", codex)),\(provider("elsewhere", elsewhere))}".utf8))
            #expect(ModelsDevCache.save(catalog: catalog, cacheRoot: self.env.cacheRoot))
        }

        func removeLedger() {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(
                    atPath: CostUsageStore.databaseURL(cacheRoot: self.env.cacheRoot).path + suffix)
            }
        }

        func forget() async {
            self.store.syncForgetKeptCodexHistories()
            var metadata = await self.store.fetchMetadata()
            metadata.scannedSources = nil
            await self.store.setMetadata(metadata)
        }
    }

    enum Change: String, CaseIterable {
        case appendedUsage, newSession, removedSession, replacedSession, archivedSession, removedArchive
        case grownLinkedSession, movedToArchivedSessions, removedLedger, changedPrices
        #if canImport(SQLite3)
        case lateServiceTier, removedServiceTier, foreignLedgerWrite
        #endif

        /// A ledger that still holds everything in the sessions is only read again.
        func needsScan(afterRestart: Bool) -> Bool {
            #if canImport(SQLite3)
            return self != .foreignLedgerWrite && !(self == .removedServiceTier && afterRestart)
            #else
            return true
            #endif
        }
    }

    @Test
    func `an empty session does not keep the history unfinished`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        let empty = try fixture.env.writeCodexSessionFile(
            day: fixture.day, filename: "rollout-empty.jsonl", contents: "")
        try await fixture.settle()
        let (first, scanned) = try await fixture.update(at: fixture.day)
        #expect(!scanned)
        #expect(first.historyCoverageIsEstablished)
        #expect(first.sessionTokens == 110)

        try fixture.append(fixture.session("b", input: 200), to: empty)
        try await fixture.settle(from: fixture.day.addingTimeInterval(900))
        let (second, _) = try await fixture.update(at: fixture.day.addingTimeInterval(1000))
        #expect(second.historyCoverageIsEstablished)
        #expect(second.sessionTokens == 320)
    }

    @Test
    func `an update without changes keeps the history and does not scan`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        try await fixture.settle()
        let (first, _) = try await fixture.update(at: fixture.day)
        #expect(first.historyCoverageIsEstablished)
        #expect(first.sessionTokens == 110)

        let later = fixture.day.addingTimeInterval(900)
        let (second, scanned) = try await fixture.update(at: later)
        #expect(!scanned)
        #expect(second.updatedAt == later)
        await fixture.forget()
        let (fresh, scannedAgain) = try await fixture.update(at: later)
        #expect(scannedAgain)
        #expect(second == fresh)
    }

    /// The app loads the menu's days and then the spend overview's much longer history.
    @Test
    func `the menu and the spend overview keep a history each`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let session = try fixture.write("a")
        let old = fixture.day.addingTimeInterval(-90 * 24 * 60 * 60)
        let day = fixture.env.isoString(for: fixture.day)
        _ = try fixture.env.writeCodexSessionFile(
            day: old,
            filename: "rollout-old.jsonl",
            contents: fixture.session("old", input: 200)
                .replacingOccurrences(of: day, with: fixture.env.isoString(for: old)))
        func overview(at now: Date) async throws -> (CostUsageTokenSnapshot, scanned: Bool) {
            try await fixture.update(at: now, bypassDebounce: false, historyDays: 3650, for: .spendDashboard)
        }
        // A ledger that only holds the menu's days is not enough for the overview, which has to scan the rest.
        try await fixture.settle()
        #expect(fixture.store.syncKeptCodexHistories().count == 1)
        let (first, widened) = try await overview(at: fixture.day.addingTimeInterval(-30))
        #expect(widened)
        #expect(first.daily.compactMap(\.totalTokens).reduce(0, +) == 320)
        try await fixture.settle(from: fixture.day.addingTimeInterval(-20))

        var clock = fixture.day
        for round in 0..<3 {
            clock.addTimeInterval(900)
            let (menu, menuScanned) = try await fixture.update(at: clock)
            let (all, allScanned) = try await overview(at: clock.addingTimeInterval(1))
            #expect(!menuScanned && !allScanned, "round \(round)")
            #expect(menu.last30DaysTokens == 110)
            #expect(menu.quotaSlices.map(\.totalTokens) == [110])
            #expect(all.quotaSlices.isEmpty && all.hourly.count == 2)
            #expect(all.daily.compactMap(\.totalTokens).reduce(0, +) == 320)
            #expect(fixture.store.syncKeptCodexHistories().count == 2)
        }

        // Growth noticed by either of them reaches the other.
        try fixture.append(fixture.usage(500), to: session)
        clock.addTimeInterval(900)
        let (grown, scanned) = try await overview(at: clock)
        #expect(scanned)
        #expect(grown.daily.compactMap(\.totalTokens).reduce(0, +) == 720)
        try await fixture.settle(from: clock.addingTimeInterval(1))
        clock.addTimeInterval(60)
        let (menu, _) = try await fixture.update(at: clock)
        #expect(menu.last30DaysTokens == 510)
        await fixture.forget()
        #expect(try await fixture.update(at: clock).0 == menu)
    }

    @Test
    func `the menu never gets a history without its quota events`() async throws {
        var fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("a")
        try await fixture.settle()
        await fixture.forget()
        let overview = try await fixture.update(at: fixture.day, for: .spendDashboard).0
        #expect(overview.quotaSlices.isEmpty)
        let (menu, scanned) = try await fixture.update(at: fixture.day)
        #expect(menu.quotaSlices.map(\.totalTokens) == [110])
        let kept = try #require(fixture.store.syncKeptCodexHistories().last).report.daily.quotaSlices
        #expect(menu.quotaSlices.withUnsafeBufferPointer(\.baseAddress) == kept
            .withUnsafeBufferPointer(\.baseAddress))
        let shown = try await fixture.preview(at: fixture.day).quotaSlices
        let keptAgain = try #require(fixture.store.syncKeptCodexHistories().last).report.daily.quotaSlices
        #expect(shown.withUnsafeBufferPointer(\.baseAddress) == keptAgain.withUnsafeBufferPointer(\.baseAddress))
        // The same days with the events also answer the overview, so one history is enough.
        #expect(fixture.store.syncKeptCodexHistories().map(\.report.includesQuotaSlices) == [true])
        let (again, scannedAgain) = try await fixture.update(at: fixture.day, for: .spendDashboard)
        #expect(!scanned && !scannedAgain)
        #expect(again.droppingQuotaSlices() == overview)

        // The overview's first look at the ledger leaves the events out as well.
        fixture.restart()
        let preview = try await fixture.preview(at: fixture.day, includeQuotaSlices: false)
        #expect(preview.quotaSlices.isEmpty && preview.sessionTokens == 110)
        #expect(fixture.store.syncKeptCodexHistories().map(\.report.includesQuotaSlices) == [false])
    }

    @Test
    func `only the command line leaves the request times out`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("a")
        try await fixture.settle()
        #expect(CostUsageScanner.Options().includeQuotaSlices)
        func snapshot(includeQuotaSlices: Bool) async throws -> CostUsageTokenSnapshot {
            await fixture.forget()
            var options = fixture.options
            options.includeQuotaSlices = includeQuotaSlices
            var hooks = CostUsageStoreTestHooks.current
            hooks.scanStoreOverride = fixture.store
            return try await CostUsageStoreTestHooks.$current.withValue(hooks) {
                try await CostUsageFetcher(scannerOptions: options).loadTokenSnapshot(
                    provider: .codex,
                    environment: [:],
                    now: fixture.day,
                    allowPricingRefresh: false,
                    includePiSessions: false)
            }
        }
        let library = try await snapshot(includeQuotaSlices: true)
        let commandLine = try await snapshot(includeQuotaSlices: false)
        #expect(library.quotaSlices.map(\.totalTokens) == [110])
        #expect(commandLine.quotaSlices.isEmpty)
        #expect(commandLine == library.droppingQuotaSlices())
    }

    @Test
    func `the overview asks for its history without the quota events`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("a")
        // Fresh prices, so that nothing is downloaded.
        let prices = #"{"openai":{"models":{"gpt-5.5":{"id":"gpt-5.5","cost":{"input":1,"output":1}}}}}"#
        #expect(try ModelsDevCache.save(
            catalog: JSONDecoder().decode(ModelsDevCatalog.self, from: Data(prices.utf8)),
            fetchedAt: fixture.day,
            cacheRoot: fixture.env.cacheRoot))
        let home = fixture.env.codexHomeRoot.path
        let context = CodexSpendSnapshotLoadContext(
            account: CodexSpendScanRequest(
                id: "a",
                displayName: "Codex",
                source: .profileHome(path: home),
                homePath: home,
                authFingerprint: nil,
                authFileWasReadable: false,
                cacheIdentity: "a"),
            cacheRoot: fixture.env.cacheRoot,
            now: fixture.day,
            force: false,
            historyDays: 3650,
            calendar: .current)
        var hooks = CostUsageStoreTestHooks.current
        hooks.scanStoreOverride = fixture.store
        try await CostUsageStoreTestHooks.$current.withValue(hooks) {
            let snapshot = try await SpendDashboardSource.loadCodexSnapshot(context)
            #expect(snapshot.sessionTokens == 110 && snapshot.quotaSlices.isEmpty)
        }
        #expect(fixture.store.syncKeptCodexHistories().map(\.report.includesQuotaSlices) == [false])
    }

    @Test
    func `a restart alone does not scan again`() async throws {
        var fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let session = try fixture.write("a")
        try await fixture.settle()
        fixture.restart()
        let (first, scanned) = try await fixture.update(at: fixture.day)
        #expect(!scanned)
        #expect(first.historyCoverageIsEstablished)
        #expect(first.sessionTokens == 110)

        // The history shown first is already the one that the first update would read.
        fixture.restart()
        #expect(try await fixture.preview(at: fixture.day).sessionTokens == 110)
        let kept = try #require(fixture.store.syncKeptCodexHistories().first)
        let (second, scannedAgain) = try await fixture.update(at: fixture.day)
        #expect(!scannedAgain)
        #expect(second == first)
        #expect(fixture.store.syncKeptCodexHistories().first?.ledgerStamp == kept.ledgerStamp)

        fixture.restart()
        try fixture.append(fixture.usage(500), to: session)
        #expect(try await fixture.preview(at: fixture.day).sessionTokens == 110)
        let (grown, scannedGrowth) = try await fixture.update(at: fixture.day)
        #expect(scannedGrowth)
        #expect(grown.sessionTokens == 510)
    }

    enum ShortUpdate: CaseIterable {
        case commandLine, sameDay, nextDay, nextDayBeforeRestart

        var isNextDay: Bool {
            self == .nextDay || self == .nextDayBeforeRestart
        }
    }

    /// A backup brings sessions back with their old dates, and an update of fewer days does not look at those.
    @Test(arguments: ShortUpdate.allCases, [false, true])
    func `an update of fewer days does not vouch for a longer history`(
        _ update: ShortUpdate, isCompressed: Bool) async throws
    {
        var fixture = try Fixture()
        defer { fixture.env.cleanup() }
        fixture.hasTimeLimit = update != .commandLine
        try fixture.write("a")
        func all(at now: Date) async throws -> (CostUsageTokenSnapshot, scanned: Bool) {
            try await fixture.update(at: now, historyDays: 90)
        }
        // With a time limit, scans keep looking at the longer window until the next day.
        let before = fixture.day.addingTimeInterval(update.isNextDay ? -24 * 60 * 60 : -60)
        for offset in 0..<4 {
            _ = try await all(at: before.addingTimeInterval(Double(offset)))
        }
        #expect(try await !all(at: before.addingTimeInterval(10)).scanned)

        let old = fixture.day.addingTimeInterval(-75 * 24 * 60 * 60)
        let restored = try fixture.env.writeCodexSessionFile(
            day: old,
            filename: "rollout-restored.jsonl",
            contents: fixture.session("restored", input: 200).replacingOccurrences(
                of: fixture.env.isoString(for: fixture.day), with: fixture.env.isoString(for: old)))
        if isCompressed {
            let archive = restored.appendingPathExtension("zst")
            try CostUsageArchivedRolloutTests.frame(String(contentsOf: restored, encoding: .utf8)).write(to: archive)
            try FileManager.default.removeItem(at: restored)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: archive.path)
        } else {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: restored.path)
        }

        try await fixture.settle(from: fixture.day.addingTimeInterval(-40))
        if update != .nextDay { fixture.restart() }
        for offset in 0..<4 {
            _ = try await all(at: fixture.day.addingTimeInterval(Double(offset)))
        }
        let (long, _) = try await all(at: fixture.day.addingTimeInterval(10))
        #expect(long.historyCoverageIsEstablished)
        #expect(long.daily.compactMap(\.totalTokens).reduce(0, +) == 320)
    }

    @Test
    func `another version scans after a restart`() async throws {
        var fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        try await fixture.settle()
        var metadata = await fixture.store.fetchMetadata()
        #expect(metadata.scannedSources?.parser == CodexParserHash.value)
        metadata.scannedSources?.parser = "earlier"
        await fixture.store.setMetadata(metadata)
        fixture.restart()
        #expect(try await fixture.update(at: fixture.day).scanned)
    }

    @Test(arguments: Change.allCases, [false, true])
    func `every kind of change is noticed`(_ change: Change, afterRestart: Bool) async throws {
        var fixture = try Fixture()
        defer { fixture.env.cleanup() }
        // A token costs a power of two, so the sum does not depend on the order of the sessions.
        let price = 1_000_000 / Double(1 << 20)
        try fixture.setPrices(codex: price, elsewhere: 1)
        let files = FileManager.default
        let first = try fixture.write("a")
        let second = try fixture.write("b", input: 200)
        let outside = fixture.env.root.appendingPathComponent("outside", isDirectory: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        let linked = outside.appendingPathComponent("rollout-linked.jsonl")
        try fixture.session("linked", input: 300).write(to: linked, atomically: true, encoding: .utf8)
        try files.createSymbolicLink(
            at: first.deletingLastPathComponent().appendingPathComponent("rollout-linked.jsonl"),
            withDestinationURL: linked)
        #if canImport(SQLite3)
        try CostUsageScannerCodexPriorityTests.createTestLogsDatabase(at: fixture.trace)
        try fixture.recordTier(turn: "turn-b")
        #endif
        if change == .removedArchive {
            try await fixture.settle()
            try files.moveItem(at: second, to: second.appendingPathExtension("zst"))
        }

        try await fixture.settle()
        var clock = fixture.day.addingTimeInterval(1)
        let (before, scannedBefore) = try await fixture.update(at: clock)
        try #require(!scannedBefore)

        switch change {
        case .appendedUsage: try fixture.append(fixture.usage(500), to: first)
        case .newSession: try fixture.write("c")
        case .removedSession: try files.removeItem(at: second)
        case .replacedSession: try fixture.write("b", input: 900)
        case .archivedSession: try files.moveItem(at: second, to: second.appendingPathExtension("zst"))
        case .removedArchive: try files.removeItem(at: second.appendingPathExtension("zst"))
        case .grownLinkedSession: try fixture.append(fixture.usage(700), to: linked)
        case .movedToArchivedSessions:
            try files.moveItem(
                at: second,
                to: fixture.env.codexArchivedSessionsRoot.appendingPathComponent(second.lastPathComponent))
        case .removedLedger: fixture.removeLedger()
        case .changedPrices:
            try fixture.setPrices(codex: price * 2, elsewhere: 1)
        #if canImport(SQLite3)
        case .lateServiceTier: try fixture.recordTier(turn: "turn-a")
        case .removedServiceTier:
            try CostUsageScannerCodexPriorityCursorTests.deleteTestLog(dbURL: fixture.trace, rowID: 1)
        case .foreignLedgerWrite: try fixture.writeToLedger()
        #endif
        }

        if afterRestart { fixture.restart() }
        clock.addTimeInterval(1)
        #expect(try await fixture.update(at: clock).scanned == change.needsScan(afterRestart: afterRestart))
        try await fixture.settle(from: clock.addingTimeInterval(1))
        clock.addTimeInterval(60)
        let (after, scanned) = try await fixture.update(at: clock)
        #expect(!scanned)
        await fixture.forget()
        let (fresh, _) = try await fixture.update(at: clock)
        #expect(after == fresh)
        switch change {
        case .archivedSession, .movedToArchivedSessions, .removedLedger: break
        case .changedPrices: #expect(after.sessionCostUSD != before.sessionCostUSD)
        #if canImport(SQLite3)
        // A recorded tier outlives its log entry.
        case .foreignLedgerWrite, .removedServiceTier: break
        case .lateServiceTier: #expect(after.sessionCostUSD != before.sessionCostUSD)
        #endif
        default: #expect(after.sessionTokens != before.sessionTokens)
        }
    }

    @Test
    func `new prices of other providers do not matter`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        try fixture.setPrices(codex: 7, elsewhere: 1)
        try await fixture.settle()
        try fixture.setPrices(codex: 7, elsewhere: 2)
        #expect(try await !fixture.update(at: fixture.day).scanned)
        try fixture.setPrices(codex: 8, elsewhere: 2)
        #expect(try await fixture.update(at: fixture.day.addingTimeInterval(1)).scanned)
    }

    @Test
    func `a new day and another time zone are new windows`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        let scan = CostUsageScanner.CostUsageDayRange(since: fixture.day, until: fixture.day)
        let next = CostUsageScanner.CostUsageDayRange(
            since: fixture.day, until: fixture.day.addingTimeInterval(24 * 60 * 60))
        var elsewhere = Calendar.current
        elsewhere.timeZone = try #require(TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT() == 0 ? 3600 : 0))
        let zoned = CostUsageScanner.CostUsageDayRange(since: fixture.day, until: fixture.day, calendar: elsewhere)
        func sources(_ range: CostUsageScanner.CostUsageDayRange) throws -> CodexHistorySources? {
            try CodexHistorySources.read(options: fixture.options, range: range, checkCancellation: nil)
        }
        let first = try #require(try sources(scan))
        #expect(try sources(scan) == first)
        #expect(try sources(next) != first)
        #expect(try sources(zoned) != first)
    }

    @Test
    func `a skipped scan does not count as a look at the newest sessions`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let session = try fixture.write("a")
        try await fixture.settle()
        try fixture.append(fixture.usage(500), to: session)
        let (_, scanned) = try await fixture.update(at: fixture.day)
        #expect(scanned)
        try fixture.append(fixture.usage(900), to: session)
        // Same instant: too soon for a caller that waits between scans.
        let (early, _) = try await fixture.update(at: fixture.day, bypassDebounce: false)
        #expect(early.sessionTokens == 510)
        let (full, _) = try await fixture.update(at: fixture.day)
        #expect(full.sessionTokens == 910)
    }

    @Test
    func `new names show up without a scan`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        try await fixture.settle()
        try Data(#"{"id":"a","thread_name":"Fix the icon","updated_at":"2026-04-08T12:00:00Z"}"#.utf8 + [10]).write(
            to: fixture.env.codexHomeRoot.appendingPathComponent("session_index.jsonl"))
        let (snapshot, scanned) = try await fixture.update(at: fixture.day.addingTimeInterval(60))
        #expect(!scanned)
        #expect(snapshot.sessions.map(\.title) == ["Fix the icon"])
    }

    @Test
    func `an unfinished history is not kept`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try fixture.write("a")
        // The tier lookup cannot be trusted while the log cannot be read, and the scan postpones itself.
        try Data("not a database".utf8).write(to: fixture.trace)
        for offset in 3..<6 {
            _ = try await fixture.update(at: fixture.day.addingTimeInterval(TimeInterval(offset)))
        }
        #expect(fixture.store.syncKeptCodexHistories().isEmpty)
    }

    @Test
    func `linked folders are left to the scanner`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        try FileManager.default.createSymbolicLink(
            at: fixture.env.codexSessionsRoot.appendingPathComponent("2020"),
            withDestinationURL: fixture.env.codexSessionsRoot)
        #expect(try CodexHistorySources.read(
            options: fixture.options, range: .init(since: fixture.day, until: fixture.day), checkCancellation: nil)
            == nil)
    }
}

#if canImport(SQLite3)
extension CodexHistoryReuseTests.Fixture {
    fileprivate func recordTier(turn: String) throws {
        try CostUsageScannerCodexPriorityTests.insertTestLog(
            dbURL: self.trace,
            epochSeconds: Int64(self.day.timeIntervalSince1970),
            body: CostUsageScannerCodexPriorityCursorTests.priorityRequestBody(threadID: "thread", turnID: turn))
    }

    fileprivate func writeToLedger() throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        let path = CostUsageStore.databaseURL(cacheRoot: self.env.cacheRoot).path
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        try #require(sqlite3_exec(database, "UPDATE files SET path = path", nil, nil, nil) == SQLITE_OK)
    }
}
#endif
