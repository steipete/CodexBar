import Foundation
import Testing
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct AntigravityLocalScanTests {
    private typealias Fixture = AntigravityLocalFixture

    @Test(arguments: [499, 500, 501])
    func `database cap distinguishes below exactly and above limit`(count: Int) throws {
        let fixture = try Fixture()
        let seed = try fixture.database("session-0")
        // The cap counts distinct files; copy the closed empty database instead of committing 500 schemas.
        for index in 1..<count {
            try FileManager.default.copyItem(
                at: seed,
                to: seed.deletingLastPathComponent().appendingPathComponent("session-\(index).db"))
        }
        var limits = AntigravityLocalReader.Limits()
        limits.duration = 60
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == (count <= 500 ? .complete : .partial))
        #expect(report.statistics.files == min(count, 500))
        #expect(report.statistics.rows == 0)
        #expect(report.statistics.sqliteHandlesOpened == report.statistics.files)
        #expect(report.statistics.sqliteHandlesClosed == report.statistics.sqliteHandlesOpened)
    }

    @Test
    func `cached history leaves the database allowance available for new conversations`() throws {
        let fixture = try Fixture()
        try fixture.database("first", blobs: [Fixture.blob()])
        var limits = AntigravityLocalReader.Limits()
        limits.databases = 1
        let exact = try fixture.report(limits: limits)
        #expect(exact.coverage == .complete)
        #expect(exact.report.summary?.totalTokens == 187)

        try fixture.database("second", blobs: [Fixture.blob()])
        let exceeded = try fixture.report(limits: limits)
        #expect(exceeded.coverage == .complete)
        #expect(exceeded.report.summary?.totalTokens == 374)
        #expect(exceeded.statistics.files == 1)
        #expect(exceeded.statistics.sqliteHandlesOpened == 1)
    }

    @Test
    func `history beyond the former row cap produces a complete report`() async throws {
        let fixture = try Fixture()
        let blob = Fixture.blob().map { String(format: "%02x", $0) }.joined()
        for file in 0..<6 {
            let database = try Fixture.open(fixture.database("session-\(file)"))
            defer { sqlite3_close(database) }
            try Fixture.execute(database, """
            WITH RECURSIVE rows(idx) AS (
                SELECT 1
                UNION ALL SELECT idx + 1 FROM rows WHERE idx < 10000
            )
            INSERT INTO gen_metadata (idx, data)
            SELECT idx, X'\(blob)' FROM rows
            """)
        }

        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.statistics.rows == 60000)
        #expect(report.report.summary?.totalTokens == 60000 * 187)
        #expect(report.statistics.sqliteHandlesOpened == report.statistics.sqliteHandlesClosed)
        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.last30DaysTokens == 60000 * 187)
    }

    @Test
    func `expanded payload and time allowances still stop at their boundaries`() throws {
        var elapsed = 0.0
        let limits = AntigravityLocalReader.Limits()
        let budget = AntigravityLocalReader.Budget(limits: limits, clock: { elapsed }, cancellation: {})
        try budget.chargeBytes(256 * 1024 * 1024)
        elapsed = 10
        try budget.check()
        try budget.chargeBytes(limits.bytes - budget.statistics.attemptedBytes)
        #expect(throws: AntigravityLocalReader.ScanFailure.self) { try budget.chargeBytes(1) }
        elapsed = limits.duration
        #expect(throws: AntigravityLocalReader.ScanFailure.self) { try budget.check() }
    }

    @Test
    func `the schema byte allowance applies to each database rather than the whole history`() throws {
        let fixture = try Fixture()
        try fixture.database("session-1", blobs: [Fixture.blob()])
        let initial = try fixture.report(clock: { 0 })
        #expect(initial.coverage == .complete)
        #expect(initial.report.summary?.totalTokens == 187)

        // Many small schemas together exceed one database's allowance without truncating the scan.
        try fixture.database("session-2", blobs: [Fixture.blob()])
        try fixture.database("session-3", blobs: [Fixture.blob()])
        var limits = AntigravityLocalReader.Limits()
        limits.schemaBytes = initial.statistics.schemaBytes
        let report = try fixture.report(limits: limits, clock: { 0 })
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 561)
        #expect(report.statistics.files == 3)
        #expect(report.statistics.schemaBytes > limits.schemaBytes)
    }

    @Test(arguments: ["session-0", "session-2", "session-4"])
    func `an oversized schema withholds only its own database and keeps the other rows as partial history`(
        oversizedSession: String) throws
    {
        let fixture = try Fixture()
        try fixture.database("session-1", blobs: [Fixture.blob()])
        let initial = try fixture.report(clock: { 0 })
        #expect(initial.coverage == .complete)

        // Catalogue entries before gen_metadata are inspected, so this schema is larger than session-1's.
        let url = try fixture.database(oversizedSession)
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, """
        DROP TABLE gen_metadata;
        CREATE TABLE an_unrelated_table_with_a_long_name (value);
        CREATE TABLE gen_metadata (idx INTEGER, data BLOB);
        """)
        try Fixture.insert(database, row: 0, blob: Fixture.blob())
        try fixture.database("session-3", blobs: [Fixture.blob()])
        var limits = AntigravityLocalReader.Limits()
        limits.schemaBytes = initial.statistics.schemaBytes
        let partial = try fixture.report(limits: limits, clock: { 0 })
        #expect(partial.coverage == .partial)
        #expect(partial.report.summary?.totalTokens == 374)
        #expect(partial.statistics.files == 3)
        #expect(partial.statistics.rows == 2)
        #expect(partial.statistics.sqliteHandlesOpened == partial.statistics.sqliteHandlesClosed)
    }

    @Test
    func `generation and step table inspection share one database schema allowance`() throws {
        let fixture = try Fixture()
        let stepUUID = "schema-budget-step"
        try fixture.database(
            blobs: [Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)],
            stepBlobs: [Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000)])
        let complete = try fixture.report(clock: { 0 })
        #expect(complete.coverage == .complete)
        #expect(complete.report.summary?.totalTokens == 187)

        var limits = AntigravityLocalReader.Limits()
        limits.schemaBytes = complete.statistics.schemaBytes - 1
        let partial = try fixture.report(limits: limits, clock: { 0 })
        #expect(partial.coverage == .partial)
        #expect(partial.report.data.isEmpty)
        #expect(partial.statistics.rows == 1)
        #expect(partial.statistics.schemaBytes > limits.schemaBytes)
        #expect(partial.statistics.sqliteHandlesOpened == partial.statistics.sqliteHandlesClosed)
    }

    @Test
    func `hard row exhaustion across databases retains completed conversations`() throws {
        let fixture = try Fixture()
        try fixture.database("first", blobs: [Fixture.blob()])
        try fixture.database("second", blobs: [Fixture.blob()])
        var limits = AntigravityLocalReader.Limits()
        limits.rows = 1
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.report.summary?.totalTokens == 187)
        #expect(report.statistics.files == 2)
    }

    @Test
    func `hard byte exhaustion across databases retains completed conversations`() throws {
        let fixture = try Fixture()
        let blob = Fixture.blob()
        try fixture.database("first", blobs: [blob])
        try fixture.database("second", blobs: [blob])
        var limits = AntigravityLocalReader.Limits()
        limits.bytes = blob.count
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.report.summary?.totalTokens == 187)
        #expect(report.statistics.files == 2)
    }

    @Test
    func `discovery stops before collecting every irrelevant filename`() throws {
        let fixture = try Fixture()
        let root = fixture.context.databaseRoots[0]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for index in 0..<20 {
            try Data().write(to: root.appendingPathComponent("ignored-\(index).txt"))
        }
        var limits = AntigravityLocalReader.Limits()
        limits.directoryEntries = 3
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.statistics.directoryEntries == 4)
        #expect(report.statistics.files == 0)
    }

    @Test
    func `NULL and empty SQL rows count toward truncation and cumulative row limits`() throws {
        let fixture = try Fixture()
        let url = try fixture.database()
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "INSERT INTO gen_metadata VALUES (0, NULL), (1, x''), (2, NULL), (3, NULL)")
        var limits = AntigravityLocalReader.Limits()
        limits.rowsPerDatabase = 2
        let perDatabase = try fixture.report(limits: limits)
        #expect(perDatabase.coverage == .partial)
        #expect(perDatabase.statistics.rows == 3)
        limits.rowsPerDatabase = 100
        limits.rows = 1
        let cumulative = try fixture.report(limits: limits)
        #expect(cumulative.coverage == .partial)
        #expect(cumulative.statistics.rows == 2)
    }

    @Test
    func `rejected oversized SQL rows exhaust attempted bytes before another row`() throws {
        let fixture = try Fixture()
        let url = try fixture.database()
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, """
        INSERT INTO gen_metadata VALUES (0, zeroblob(40)), (1, zeroblob(40)),
            (2, zeroblob(40)), (3, zeroblob(40))
        """)
        var limits = AntigravityLocalReader.Limits()
        limits.blobBytes = 10
        limits.bytes = 70
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.statistics.rows == 2)
        #expect(report.statistics.attemptedBytes == 80)
        #expect(report.statistics.materializedPayloadBytes == 0)
        limits.bytes = 1000
        limits.databaseBytes = 70
        let perDatabase = try fixture.report(limits: limits)
        #expect(perDatabase.statistics.rows == 2)
        #expect(perDatabase.coverage == .partial)
        #expect(perDatabase.statistics.materializedPayloadBytes == 0)
        limits.blobBytes = 100
        let projected = try fixture.report(limits: limits)
        #expect(projected.statistics.attemptedBytes == 80)
        #expect(projected.statistics.materializedPayloadBytes == 40)
    }

    @Test
    func `byte budget is cumulative across separate databases`() throws {
        let fixture = try Fixture()
        let blob = Fixture.blob()
        try fixture.database("a", blobs: [blob])
        try fixture.database("b", blobs: [blob])
        var limits = AntigravityLocalReader.Limits()
        limits.bytes = blob.count
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.statistics.files == 2)
        #expect(report.statistics.rows == 2)
        #expect(report.statistics.attemptedBytes == blob.count * 2)
        #expect(report.statistics.materializedPayloadBytes == blob.count)
    }

    @Test
    func `expression view is rejected before evaluating its intermediate value`() throws {
        let fixture = try Fixture()
        let url = try fixture.database()
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, """
        DROP TABLE gen_metadata;
        CREATE VIEW gen_metadata AS SELECT 0 AS idx, zeroblob(2048) AS data;
        """)
        var limits = AntigravityLocalReader.Limits()
        limits.blobBytes = 10
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.statistics.rows == 0)
        #expect(report.statistics.materializedPayloadBytes == 0)
        #expect(report.statistics.sqliteHandlesOpened == report.statistics.sqliteHandlesClosed)
    }

    @Test
    func `row truncation sentinel does not materialize a rejected payload`() throws {
        let fixture = try Fixture()
        let blob = Fixture.blob()
        try fixture.database(blobs: [blob, blob])
        var limits = AntigravityLocalReader.Limits()
        limits.rowsPerDatabase = 1
        let perDatabase = try fixture.report(limits: limits)
        #expect(perDatabase.coverage == .partial)
        #expect(perDatabase.statistics.rows == 2)
        #expect(perDatabase.statistics.materializedPayloadBytes == blob.count)
        limits.rowsPerDatabase = 10
        limits.rows = 1
        let cumulative = try fixture.report(limits: limits)
        #expect(cumulative.coverage == .partial)
        #expect(cumulative.statistics.rows == 2)
        #expect(cumulative.statistics.materializedPayloadBytes == blob.count)
    }

    @Test
    func `optional steps scan does not exhaust embedded timestamp usage rows`() throws {
        let fixture = try Fixture()
        let blob = Fixture.blobWithRootEnvelope(seconds: 1_787_832_000)
        let url = try fixture.database(blobs: [blob], stepBlobs: [])
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "INSERT INTO steps VALUES (0, zeroblob(40)), (1, zeroblob(40))")
        var limits = AntigravityLocalReader.Limits()
        limits.rowsPerDatabase = 1

        let report = try fixture.report(limits: limits)

        #expect(report.coverage == .complete)
        #expect(report.statistics.rows == 1)
        #expect(report.statistics.attemptedBytes == blob.count)
    }

    @Test
    func `optional steps scan charges its rows and bytes against the shared job budget`() throws {
        let fixture = try Fixture()
        let stepUUID = "budgeted-step-uuid"
        let genBlob = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let stepBlob = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000)
        try fixture.database(blobs: [genBlob], stepBlobs: [stepBlob])

        #expect(try fixture.report().coverage == .complete)

        var limits = AntigravityLocalReader.Limits()
        limits.rows = 1
        let rowBound = try fixture.report(limits: limits)
        #expect(rowBound.coverage == .partial)
        #expect(rowBound.statistics.rows == 2)

        limits = AntigravityLocalReader.Limits()
        limits.bytes = genBlob.count
        let byteBound = try fixture.report(limits: limits)
        #expect(byteBound.coverage == .partial)
        #expect(byteBound.statistics.attemptedBytes == genBlob.count + stepBlob.count)

        limits = AntigravityLocalReader.Limits()
        limits.databaseBytes = genBlob.count + stepBlob.count - 1
        let databaseByteBound = try fixture.report(limits: limits)
        #expect(databaseByteBound.coverage == .partial)
        #expect(databaseByteBound.statistics.attemptedBytes == genBlob.count + stepBlob.count)
    }

    @Test
    func `step scan truncation cannot publish already recovered timestamps as complete`() throws {
        let fixture = try Fixture()
        let stepUUID = "bounded-step-uuid"
        let genBlob = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let matchingStep = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000)
        let trailingStep = Fixture.stepMetadataBlob(stepUUID: "unrelated-step", seconds: 1_787_832_000)
        try fixture.database(blobs: [genBlob], stepBlobs: [matchingStep, trailingStep])
        var limits = AntigravityLocalReader.Limits()
        limits.databaseBytes = genBlob.count + matchingStep.count

        let report = try fixture.report(limits: limits)

        #expect(report.coverage == .partial)
        #expect(report.statistics.rows == 3)
        #expect(report.statistics.attemptedBytes == genBlob.count + matchingStep.count + trailingStep.count)
    }

    @Test
    func `secondary byte exhaustion cannot publish primary rows as partial history`() throws {
        let fixture = try Fixture()
        let stepUUID = "bounded-secondary-history"
        let primary = Fixture.blob()
        let pending = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let step = Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000)
        try fixture.database(blobs: [primary, pending], stepBlobs: [step])
        #expect(try fixture.report().coverage == .complete)

        var limits = AntigravityLocalReader.Limits()
        limits.databaseBytes = primary.count + pending.count
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .partial)
        #expect(report.report.data.isEmpty)
        #expect(report.report.summary == nil)
        #expect(report.statistics.sqliteHandlesOpened == report.statistics.sqliteHandlesClosed)
    }

    @Test
    func `step lookup reaches beyond the primary row cap within the shared budget`() throws {
        let fixture = try Fixture()
        let stepUUID = "sparse-step-uuid"
        let genBlob = Fixture.blobWithRootEnvelope(stepUUID: stepUUID, seconds: nil)
        let url = try fixture.database(blobs: [genBlob], stepBlobs: [])
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        let unrelatedCount = 10001
        let unrelated = Fixture.stepMetadataBlob(stepUUID: "unrelated-step", seconds: 1_787_832_000)
        try Fixture.execute(database, "BEGIN")
        do {
            for index in 0..<unrelatedCount {
                try Fixture.insertStep(database, row: Int64(index), blob: unrelated)
            }
            try Fixture.insertStep(
                database,
                row: Int64(unrelatedCount),
                blob: Fixture.stepMetadataBlob(stepUUID: stepUUID, seconds: 1_787_832_000))
            try Fixture.insertStep(database, row: Int64(unrelatedCount + 1), blob: unrelated)
            try Fixture.execute(database, "COMMIT")
        } catch {
            try? Fixture.execute(database, "ROLLBACK")
            throw error
        }
        var limits = AntigravityLocalReader.Limits()
        limits.duration = 30

        let report = try fixture.report(limits: limits)

        #expect(report.coverage == .complete)
        #expect(report.report.data.first?.date == "2026-08-27")
        #expect(report.statistics.rows == unrelatedCount + 3)
    }

    @Test
    func `recursive aggregate view is rejected without executing its payload query`() throws {
        let fixture = try Fixture()
        let url = try fixture.database()
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, """
        DROP TABLE gen_metadata;
        CREATE VIEW gen_metadata AS
        WITH RECURSIVE rows(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM rows WHERE x<4999)
        SELECT sum(x) AS idx, NULL AS data FROM rows;
        """)
        let result = try fixture.report()
        #expect(result.coverage == .partial)
        #expect(result.statistics.rows == 0)
        #expect(result.statistics.materializedPayloadBytes == 0)
        try Fixture.execute(database, "BEGIN EXCLUSIVE; ROLLBACK")
    }

    @Test
    func `JSONL byte and line limits apply before whole file allocation`() async throws {
        let fixture = try Fixture()
        let url = try fixture.jsonl([Fixture.cacheUsage])
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 129 * 1024 * 1024)
        try file.close()
        let report = try fixture.report()
        #expect(report.coverage == .partial)
        #expect(report.statistics.rows == 0)
        #expect(report.statistics.attemptedBytes == 129 * 1024 * 1024)
        #expect(try await !fixture.snapshot().historyCoverageIsEstablished)
        try Fixture.cacheUsage.write(to: url, atomically: true, encoding: .utf8)
        var limits = AntigravityLocalReader.Limits()
        limits.blobBytes = 10
        #expect(try fixture.report(limits: limits).coverage == .partial)
        try fixture.jsonl([Fixture.cacheUsage, Fixture.cacheUsage])
        limits.blobBytes = 1000
        limits.rows = 1
        #expect(try fixture.report(limits: limits).statistics.rows == 2)
    }

    @Test
    func `pinned monotonic clock bounds the whole discovery and parsing job`() throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob()])
        var tick: TimeInterval = 0
        var limits = AntigravityLocalReader.Limits()
        limits.duration = 3
        let report = try fixture.report(limits: limits, clock: {
            defer { tick += 1 }
            return tick
        })
        #expect(report.coverage == .partial)
        #expect(tick == 4)
        var budget: AntigravityLocalReader.Budget?
        defer { budget = nil }
        // Expire after parsing work starts, independently of the number of discovery checks.
        budget = AntigravityLocalReader.Budget(
            limits: limits,
            clock: { budget?.statistics.rows == 1 ? limits.duration : 0 },
            cancellation: {})
        let parsingBudget = try #require(budget)
        let databases = try AntigravityLocalReader.discover(
            roots: fixture.context.databaseRoots, extension: "db", budget: parsingBudget)
        let parsing = try AntigravityLocalReader.readDatabasesIncrementally(
            databases.paths, context: fixture.context, budget: parsingBudget)
        #expect(!parsing.isComplete)
        #expect(parsingBudget.statistics.rows == 1)
        #expect(parsingBudget.statistics.sqliteHandlesOpened == parsingBudget.statistics.sqliteHandlesClosed)
    }

    @Test
    func `cancellation reaches discovery SQL protobuf and JSONL loops`() throws {
        let fixture = try Fixture()
        let url = try fixture.database(blobs: [Fixture.blob(), Fixture.blob()])
        #expect(throws: CancellationError.self) {
            try fixture.report(checkCancellation: { throw CancellationError() })
        }
        var calls = 0
        var budget: AntigravityLocalReader.Budget?
        defer { budget = nil }
        budget = AntigravityLocalReader.Budget(limits: .init(), cancellation: {
            if budget?.statistics.rows == 1 {
                calls += 1
                if calls == 2 { throw CancellationError() }
            }
        })
        #expect(throws: CancellationError.self) {
            try AntigravityLocalReader.readDatabases([url], budget: #require(budget))
        }
        #expect(budget?.statistics.rows == 1)
        #expect(calls == 2)
        var fields = 0
        #expect(throws: CancellationError.self) {
            try AntigravityProtoReader.parseTurn(Fixture.blob()) {
                fields += 1
                if fields == 6 { throw CancellationError() }
            }
        }
        let cache = try fixture.jsonl([Fixture.cacheUsage])
        var jsonCalls = 0
        let jsonBudget = AntigravityLocalReader.Budget(limits: .init(), cancellation: {
            jsonCalls += 1
            if jsonCalls == 6 { throw CancellationError() }
        })
        #expect(throws: CancellationError.self) {
            try AntigravityLocalReader.readJSONL([cache], budget: jsonBudget)
        }
    }

    @Test
    func `executor cancellation drains a running single database reader`() async throws {
        let fixture = try Fixture()
        let url = try fixture.database(blobs: [Fixture.blob()])
        let gate = ScanCancellationGate()
        let task = Task {
            try await CostUsageScanExecutor.run { check in
                var budget: AntigravityLocalReader.Budget?
                defer { budget = nil }
                budget = AntigravityLocalReader.Budget(limits: .init(), cancellation: {
                    if budget?.statistics.rows == 1 { gate.enter() }
                    try check()
                })
                return try AntigravityLocalReader.readDatabases([url], budget: #require(budget)).isComplete
            }
        }
        await gate.waitUntilInside()
        task.cancel()
        gate.release()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {}
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(database, "BEGIN EXCLUSIVE; ROLLBACK")
        #expect(try await fixture.snapshot().historyCoverageIsEstablished)
    }

    @Test
    func `real fetcher cancellation is bridged to the scan executor`() async throws {
        let fixture = try Fixture()
        try fixture.database(blobs: [Fixture.blob()])
        let gate = ScanCancellationGate()
        let blocker = Task {
            try await CostUsageScanExecutor.run { _ in gate.enter() }
        }
        await gate.waitUntilInside()
        let fetch = Task { try await fixture.snapshot() }
        fetch.cancel()
        gate.release()
        try await blocker.value
        do {
            _ = try await fetch.value
            Issue.record("Expected cancelled production fetch")
        } catch is CancellationError {}
    }
}

private final class ScanCancellationGate: @unchecked Sendable {
    private let lock = NSLock()
    private let releaseSignal = DispatchSemaphore(value: 0)
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?

    func enter() {
        self.lock.lock()
        let first = !self.entered
        self.entered = true
        let waiter = self.waiter
        self.waiter = nil
        self.lock.unlock()
        waiter?.resume()
        if first { _ = self.releaseSignal.wait(timeout: .now() + 5) }
    }

    func waitUntilInside() async {
        await withCheckedContinuation { continuation in
            self.lock.lock()
            let entered = self.entered
            if !entered { self.waiter = continuation }
            self.lock.unlock()
            if entered { continuation.resume() }
        }
    }

    func release() {
        self.releaseSignal.signal()
    }
}
