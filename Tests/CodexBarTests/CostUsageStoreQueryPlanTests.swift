import Foundation
import Testing
@testable import CodexBarCore

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

@Suite(.serialized)
struct CostUsageStoreQueryPlanTests {
    @Test(arguments: [false, true])
    func `home scoped read queries avoid temp btree sorters`(analyzed: Bool) async throws {
        let fixture = try ReadWorkFixture(fileCount: 4, rowsPerFile: 4, incomplete: true)
        defer { fixture.remove() }
        let databaseURL = fixture.store.databaseURL
        let home = fixture.env.codexStoreHome

        // Check both fresh and analyzed stores because statistics can change join order.
        let writer = try BaselineSQLiteConnection(url: databaseURL)
        let firstPath = try #require(fixture.canonical.files.keys.min())
        let extra = (0..<16).map { index in
            CostUsageStoreBufferedLine(
                path: firstPath,
                kind: .sourcePricingEvidence,
                lineIndex: index,
                payload: Data("{}".utf8))
        }
        #expect(await fixture.store.replaceBufferedLines(path: firstPath, kind: .sourcePricingEvidence, lines: extra))
        if analyzed { try writer.execute("ANALYZE") }

        let isUnique = try Self.indexIsUnique(at: databaseURL, table: "files", indexName: "files_home_path_idx")
        #expect(isUnique)

        let queries: [(name: String, sql: String, binds: [String])] = [
            (
                "forEachUsageRow",
                CostUsageStore.usageRowQuerySQL(path: nil, home: home, nativeOnly: false),
                [home]),
            (
                "forEachUsageRow(nativeOnly)",
                CostUsageStore.usageRowQuerySQL(path: nil, home: home, nativeOnly: true),
                [home]),
            (
                "readTokenSnapshots",
                CostUsageStore.tokenSnapshotQuerySQL(path: nil, home: home),
                [home]),
            (
                "readFileDayAggregates",
                CostUsageStore.fileDayAggregateQuerySQL(path: nil, home: home, nativeOnly: true),
                [home]),
            (
                "readBufferedLines",
                CostUsageStore.bufferedLineQuerySQL(path: nil, home: home, kind: nil),
                [home]),
            (
                "readBufferedLines(kind)",
                CostUsageStore.bufferedLineQuerySQL(path: nil, home: home, kind: .unresolvedFork),
                [home, CostUsageStoreBufferedLineKind.unresolvedFork.rawValue]),
            (
                "readRetryBufferPresence",
                CostUsageStore.retryBufferPresenceQuerySQL,
                [home, home]),
        ]

        for query in queries {
            let plan = try Self.explainQueryPlan(at: databaseURL, sql: query.sql, binds: query.binds)
            #expect(
                !plan.contains { $0.contains("TEMP B-TREE") },
                "Unexpected TEMP B-TREE for \(query.name): \(plan.joined(separator: " | "))")
        }
    }

    @Test(arguments: [CodexParserHash.value, "ec1741e7e7d7a118"])
    func `base schema 5 stores upgrade files home path index to unique in place`(storedHash: String) async throws {
        let fixture = try ReadWorkFixture(fileCount: 3, rowsPerFile: 4, incomplete: true)
        defer { fixture.remove() }
        var seeded = fixture.canonical
        var previousCache = seeded
        previousCache.lastScanUnixMs -= 60000
        seeded.codexPreviousReport = CostUsageCodexPreviousReport(
            report: fixture.fullReport(seeded),
            cache: previousCache,
            reportSinceKey: fixture.range.sinceKey,
            reportUntilKey: fixture.range.untilKey)
        #expect(!fixture.save(seeded).catchUpRequired)

        let before = await fixture.store.readSnapshot()
        let inode = try FileManager.default
            .attributesOfItem(atPath: fixture.store.databaseURL.path)[.systemFileNumber] as? NSNumber

        // Downgrade to base schema 5 with a non-unique files_home_path_idx.
        let writer = try BaselineSQLiteConnection(url: fixture.store.databaseURL)
        try writer.execute("DROP INDEX files_home_path_idx")
        try writer.execute("CREATE INDEX files_home_path_idx ON files(home, path)")
        let base5Version = CostUsageStore.combinedSchemaVersion(base: 5, parserHash: storedHash)
        try writer.execute(
            "UPDATE meta SET value = '\(storedHash)' WHERE key = 'parser_hash'; "
                + "PRAGMA user_version = \(base5Version)")
        await fixture.store.closeConnectionForTesting()

        let reopened = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
        let after = await reopened.readSnapshot()
        #expect(await reopened.rebuildCount == 0)
        #expect(CostUsageStore.baseSchemaVersion == 5)
        #expect(await reopened.configuration()?.userVersion == Int(CostUsageStore.schemaVersion))
        let newInode = try FileManager.default
            .attributesOfItem(atPath: reopened.databaseURL.path)[.systemFileNumber] as? NSNumber
        #expect(newInode == inode)
        #expect(try Self.indexIsUnique(at: reopened.databaseURL, table: "files", indexName: "files_home_path_idx"))
        #expect(after.files == before.files)
        #expect(after.usageRows == before.usageRows)
        #expect(after.tokenSnapshots == before.tokenSnapshots)
        #expect(after.fileDayAggregates == before.fileDayAggregates)
        #expect(after.dayAggregates == before.dayAggregates)
        #expect(after.bufferedLines == before.bufferedLines)
        #expect(after.accumulators == before.accumulators)
        #expect(after.discoveryState == before.discoveryState)
        #expect(after.lookbackState == before.lookbackState)
        if storedHash == CodexParserHash.value {
            #expect(after.metadata.previousReportPayload == before.metadata.previousReportPayload)
        } else {
            #expect(after.metadata.previousReportPayload == nil)
        }
    }

    @Test
    func `retry buffer presence avoids temp btree and isolates kinds and homes`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 3, rowsPerFile: 2)
        defer { fixture.remove() }
        let paths = fixture.canonical.files.keys.sorted()
        try #require(paths.count == 3)
        let bothPath = paths[0]
        let forkOnlyPath = paths[1]
        let pricingOnlyPath = paths[2]

        #expect(await fixture.store.replaceBufferedLines(
            path: bothPath,
            kind: .subagent,
            lines: (0..<3).map {
                CostUsageStoreBufferedLine(
                    path: bothPath, kind: .subagent, lineIndex: $0, payload: Data("{}".utf8))
            }))
        #expect(await fixture.store.replaceBufferedLines(
            path: bothPath,
            kind: .unresolvedFork,
            lines: (0..<2).map {
                CostUsageStoreBufferedLine(
                    path: bothPath, kind: .unresolvedFork, lineIndex: $0, payload: Data("{}".utf8))
            }))
        #expect(await fixture.store.replaceBufferedLines(
            path: forkOnlyPath,
            kind: .unresolvedFork,
            lines: (0..<4).map {
                CostUsageStoreBufferedLine(
                    path: forkOnlyPath, kind: .unresolvedFork, lineIndex: $0, payload: Data("{}".utf8))
            }))
        #expect(await fixture.store.replaceBufferedLines(
            path: pricingOnlyPath,
            kind: .sourcePricingEvidence,
            lines: (0..<10).map {
                CostUsageStoreBufferedLine(
                    path: pricingOnlyPath, kind: .sourcePricingEvidence, lineIndex: $0, payload: Data("{}".utf8))
            }))

        // Seed a second home in the same SQLite database to confirm home isolation.
        let otherHome = fixture.env.root.appendingPathComponent("other-home/sessions").path
        let otherStore = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: otherHome)
        let otherPath = otherHome + "/other.jsonl"
        var otherFile = try #require(await fixture.store.readSnapshot().files.first)
        otherFile.path = otherPath
        otherFile.sessionID = "other-home-session"
        #expect(await otherStore.upsertFile(otherFile))
        #expect(await otherStore.replaceBufferedLines(
            path: otherPath,
            kind: .subagent,
            lines: [CostUsageStoreBufferedLine(
                path: otherPath, kind: .subagent, lineIndex: 0, payload: Data("{}".utf8))]))

        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var recordingHooks = CostUsageStoreTestHooks.current
        recordingHooks.readWorkRecorder = recorder
        try await CostUsageStoreTestHooks.$current.withValue(recordingHooks) {
            let view = fixture.store.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            let retained = try #require(await fixture.store.retainedCodexRead)
            #expect(view.hasPendingScan)
            #expect(retained.decoded.files[bothPath]?.codexReadRetryBufferPresence
                == CostUsageCodexRetryBufferPresence(subagent: true, unresolvedFork: true))
            #expect(retained.decoded.files[forkOnlyPath]?.codexReadRetryBufferPresence
                == CostUsageCodexRetryBufferPresence(subagent: false, unresolvedFork: true))
            #expect(retained.decoded.files[pricingOnlyPath]?.codexReadRetryBufferPresence
                == CostUsageCodexRetryBufferPresence(subagent: false, unresolvedFork: false))
            #expect(retained.decoded.files[otherPath] == nil)
            #expect(recorder.snapshot().retryPresenceRows == 3)
        }
    }

    private static func openReadOnly(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw CostUsageStore.StoreError.sqlite(rc)
        }
        return handle
    }

    private static func indexIsUnique(at url: URL, table: String, indexName: String) throws -> Bool {
        let database = try Self.openReadOnly(at: url)
        defer { sqlite3_close_v2(database) }
        let sql = "SELECT \"unique\" FROM pragma_index_list('\(table)') WHERE name = ?"
        let statement = try CostUsageStore.prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(indexName, to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        return sqlite3_column_int(statement, 0) == 1
    }

    private static func explainQueryPlan(at url: URL, sql: String, binds: [String]) throws -> [String] {
        let database = try Self.openReadOnly(at: url)
        defer { sqlite3_close_v2(database) }
        let statement = try CostUsageStore.prepare(database, "EXPLAIN QUERY PLAN " + sql)
        defer { sqlite3_finalize(statement) }
        for (index, value) in binds.enumerated() {
            CostUsageStore.bind(value, to: statement, at: Int32(index + 1))
        }
        var details: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = CostUsageStore.columnText(statement, at: 3) {
                details.append(text)
            }
        }
        return details
    }
}
