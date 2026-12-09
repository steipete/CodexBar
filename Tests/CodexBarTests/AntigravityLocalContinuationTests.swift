import Foundation
import Testing
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct AntigravityLocalContinuationTests {
    private typealias Fixture = AntigravityLocalFixture

    @Test
    func `generation and step rows converge across bounded refreshes`() throws {
        let fixture = try Fixture()
        for name in ["a", "b", "c"] {
            try fixture.database(
                name,
                blobs: [Fixture.blobWithRootEnvelope()],
                stepBlobs: [Fixture.stepMetadataBlob()])
        }
        var limits = AntigravityLocalReader.Limits()
        limits.rows = 3
        for count in 1...3 {
            // A fresh fragment store forces each batch to recover its checkpoint from disk.
            let result = try CostUsageClaudeFragments.$shared.withValue(CostUsageClaudeFragments()) {
                try fixture.report(limits: limits, clock: { 0 })
            }
            #expect(result.report.summary?.totalTokens == count * 187)
            #expect(result.coverage == (count == 3 ? .complete : .partial))
            #expect(result.statistics.rows <= 4)
            #expect(result.statistics.sqliteHandlesOpened == result.statistics.sqliteHandlesClosed)
        }
        let reused = try fixture.report(limits: limits, clock: { 0 })
        #expect(reused.coverage == .complete)
        #expect(reused.report.summary?.totalTokens == 561)
        #expect(reused.statistics.rows == 0)
    }

    @Test(arguments: [true, false])
    func `file and byte budgets retain validated conversations`(fileBudget: Bool) throws {
        let fixture = try Fixture()
        let blob = Fixture.blob()
        try fixture.database("a", blobs: [blob])
        try fixture.database("b", blobs: [blob])
        var limits = AntigravityLocalReader.Limits()
        if fileBudget {
            limits.databases = 1
        } else {
            limits.bytes = blob.count
        }
        let first = try fixture.report(limits: limits, clock: { 0 })
        #expect(first.coverage == .partial)
        #expect(first.report.summary?.totalTokens == 187)
        let second = try fixture.report(limits: limits, clock: { 0 })
        #expect(second.coverage == .complete)
        #expect(second.report.summary?.totalTokens == 374)
    }

    @Test
    func `WAL changes replace cached usage without rereading unchanged conversations`() throws {
        let fixture = try Fixture()
        let url = try fixture.database("a", blobs: [Fixture.blob()])
        try fixture.database("b", blobs: [Fixture.blob()])
        let writer = try Fixture.open(url)
        defer { sqlite3_close(writer) }
        try Fixture.execute(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0")
        try Fixture.insert(writer, row: 1, blob: Fixture.blob())
        let first = try fixture.report(clock: { 0 })
        #expect(first.coverage == .complete)
        #expect(first.report.summary?.totalTokens == 561)
        let databaseStamp = CostUsageClaudeFileStamp.read(at: url)
        try Fixture.insert(writer, row: 2, blob: Fixture.blob())
        #expect(CostUsageClaudeFileStamp.read(at: url) == databaseStamp)
        let changed = try fixture.report(clock: { 0 })
        #expect(changed.coverage == .complete)
        #expect(changed.report.summary?.totalTokens == 748)
        #expect(changed.statistics.rows == 3)
    }

    @Test
    func `duration exhaustion retains a completed conversation for the next refresh`() throws {
        let fixture = try Fixture()
        for name in ["a", "b"] {
            try fixture.database(name, blobs: [Fixture.blob()])
        }
        var limits = AntigravityLocalReader.Limits()
        limits.duration = 1
        let paths = try AntigravityLocalReader.discover(
            roots: fixture.context.databaseRoots,
            extension: "db",
            budget: .init(limits: limits, clock: { 0 }, cancellation: {})).paths
        var budget: AntigravityLocalReader.Budget?
        defer { budget = nil }
        budget = AntigravityLocalReader.Budget(
            limits: limits,
            clock: { budget?.statistics.sqliteHandlesClosed == 1 ? 2 : 0 },
            cancellation: {})
        let first = try AntigravityLocalReader.readDatabasesIncrementally(
            paths, context: fixture.context, budget: #require(budget))
        #expect(!first.isComplete)
        #expect(first.events.count == 1)
        let second = try fixture.report(limits: limits, clock: { 0 })
        #expect(second.coverage == .complete)
        #expect(second.report.summary?.totalTokens == 374)
        #expect(second.statistics.files == 1)
    }

    @Test
    func `an interrupted manifest write leaves a coherent resumable checkpoint`() throws {
        let fixture = try Fixture()
        for name in ["a", "b", "c"] {
            try fixture.database(name, blobs: [Fixture.blob()])
        }
        var limits = AntigravityLocalReader.Limits()
        limits.rows = 1
        #expect(try fixture.report(limits: limits, clock: { 0 }).report.summary?.totalTokens == 187)
        let stamp = CostUsageClaudeFileStamp.read(at: fixture.context.scanCacheURL)
        let failWrite: @Sendable () throws -> Void = {
            throw CocoaError(.fileWriteUnknown)
        }
        let interrupted = try CostUsageClaudeFragments.$beforeManifestForTesting.withValue(failWrite) {
            try fixture.report(limits: limits, clock: { 0 })
        }
        #expect(interrupted.report.summary?.totalTokens == 374)
        #expect(CostUsageClaudeFileStamp.read(at: fixture.context.scanCacheURL) == stamp)
        CostUsageClaudeFragments.shared.evict(at: fixture.context.scanCacheURL)
        let recovered = try fixture.report(limits: limits, clock: { 0 })
        #expect(recovered.coverage == .partial)
        #expect(recovered.report.summary?.totalTokens == 374)
        let complete = try fixture.report(limits: limits, clock: { 0 })
        #expect(complete.coverage == .complete)
        #expect(complete.report.summary?.totalTokens == 561)
    }

    @Test
    func `cancellation during the next conversation preserves the previous checkpoint`() throws {
        let fixture = try Fixture()
        for name in ["a", "b"] {
            try fixture.database(name, blobs: [Fixture.blob()])
        }
        var limits = AntigravityLocalReader.Limits()
        limits.rows = 1
        let paths = try AntigravityLocalReader.discover(
            roots: fixture.context.databaseRoots,
            extension: "db",
            budget: .init(limits: .init(), clock: { 0 }, cancellation: {})).paths
        #expect(try fixture.report(limits: limits, clock: { 0 }).coverage == .partial)
        let stamp = CostUsageClaudeFileStamp.read(at: fixture.context.scanCacheURL)
        var budget: AntigravityLocalReader.Budget?
        defer { budget = nil }
        budget = AntigravityLocalReader.Budget(limits: limits, clock: { 0 }, cancellation: {
            if budget?.statistics.rows == 1 { throw CancellationError() }
        })
        #expect(throws: CancellationError.self) {
            try AntigravityLocalReader.readDatabasesIncrementally(
                paths, context: fixture.context, budget: #require(budget))
        }
        #expect(CostUsageClaudeFileStamp.read(at: fixture.context.scanCacheURL) == stamp)
        let resumed = try fixture.report(limits: limits, clock: { 0 })
        #expect(resumed.coverage == .complete)
        #expect(resumed.report.summary?.totalTokens == 374)
    }

    @Test
    func `a WAL change during decoding discards that conversation until revalidated`() throws {
        let fixture = try Fixture()
        let url = try fixture.database(blobs: [Fixture.blob()])
        let writer = try Fixture.open(url)
        defer { sqlite3_close(writer) }
        try Fixture.execute(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0")
        var mutated = false
        var budget: AntigravityLocalReader.Budget?
        defer { budget = nil }
        budget = AntigravityLocalReader.Budget(limits: .init(), clock: { 0 }, cancellation: {
            if budget?.statistics.rows == 1, !mutated {
                mutated = true
                try Fixture.insert(writer, row: 1, blob: Fixture.blob())
            }
        })
        let changing = try AntigravityLocalReader.readDatabasesIncrementally(
            [url], context: fixture.context, budget: #require(budget))
        #expect(mutated)
        #expect(!changing.isComplete)
        #expect(changing.events.isEmpty)
        let settled = try fixture.report(clock: { 0 })
        #expect(settled.coverage == .complete)
        #expect(settled.report.summary?.totalTokens == 374)
    }

    @Test(arguments: [true, false])
    func `replacement and truncation remove previously cached contributions`(replace: Bool) throws {
        let fixture = try Fixture()
        let url = try fixture.database(blobs: [Fixture.blob(), Fixture.blob()])
        #expect(try fixture.report(clock: { 0 }).report.summary?.totalTokens == 374)
        if replace {
            try FileManager.default.removeItem(at: url)
            try fixture.database(blobs: [Fixture.blob(input: 200)])
        } else {
            let writer = try Fixture.open(url)
            defer { sqlite3_close(writer) }
            try Fixture.execute(writer, "DELETE FROM gen_metadata")
        }
        let changed = try fixture.report(clock: { 0 })
        #expect(changed.coverage == .complete)
        #expect(changed.report.summary?.totalTokens == (replace ? 287 : nil))
        #expect(changed.statistics.files == 1)
    }

    @Test
    func `a conversation that cannot fit a batch does not starve later conversations`() throws {
        let fixture = try Fixture()
        try fixture.database("a", blobs: [Fixture.blob(), Fixture.blob()])
        try fixture.database("b", blobs: [Fixture.blob()])
        var limits = AntigravityLocalReader.Limits()
        limits.rows = 1
        let first = try fixture.report(limits: limits, clock: { 0 })
        #expect(first.coverage == .partial)
        #expect(first.report.data.isEmpty)
        for _ in 0..<2 {
            let continued = try fixture.report(limits: limits, clock: { 0 })
            #expect(continued.coverage == .partial)
            #expect(continued.report.summary?.totalTokens == 187)
            #expect(continued.statistics.rows <= 2)
        }
    }
}
