#if os(macOS)

import Foundation
import SQLite3
import Testing
@testable import CodexBarCore

struct OpenCodeGoLocalUsageReaderTests {
    @Test
    func `idle refreshes reuse daily entries without reading auth`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        for _ in 0..<32 {
            try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(now) - 1000, cost: 0.25)
        }
        // On macOS opening /dev/fd duplicates the descriptor, sharing its read offset.
        try Self.writeAuth(to: env.authURL)
        let auth = try FileHandle(forReadingFrom: env.authURL)
        defer { try? auth.close() }
        let reader = OpenCodeGoLocalUsageReader(
            authURL: URL(fileURLWithPath: "/dev/fd/\(auth.fileDescriptor)"), databaseURL: env.databaseURL)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let entries = LockIsolated(0)
        let observe: @Sendable () -> Void = { entries.setValue(entries.value + 1) }
        try OpenCodeGoLocalUsageReader.$dailyEntryObserverForTesting.withValue(observe) {
            for offset in [0, 60, 18001] {
                let date = now.addingTimeInterval(TimeInterval(offset))
                let snapshot = try reader.fetch(now: date, calendar: calendar)
                #expect(snapshot.daily.first?.requestCount == 32)
                #expect(snapshot.rollingUsagePercent == (offset < 18000 ? 66.7 : 0))
            }
        }
        #expect(entries.value == 32)
        #expect(try auth.offset() == 0)
    }

    @Test
    func `message fallback visits ignored parts only once`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let messageID = try Self.insertMessage(
            databaseURL: env.databaseURL, createdMs: 1_772_798_399_000, cost: 1)
        var db: OpaquePointer?
        guard sqlite3_open(env.databaseURL.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        defer { sqlite3_close(db) }
        try Self.exec(db: db, sql: """
        WITH RECURSIVE fixtures(n) AS (VALUES(0) UNION ALL SELECT n + 1 FROM fixtures WHERE n < 999)
        INSERT INTO part (id, message_id, session_id, data, time_created)
        SELECT 'part-' || n, '\(messageID)', 'synthetic',
          CASE WHEN n = 0 THEN '{' ELSE '{"type":"tool","cost":100}' END, 1772798399000
        FROM fixtures
        """)
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(
            db, OpenCodeGoLocalUsageReader.messageAndPartUsageSQL, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        try #require(prepared == SQLITE_OK)
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        #expect(sqlite3_column_double(statement, 1) == 1)
        #expect(sqlite3_step(statement) == SQLITE_DONE)
        let visits = sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_FULLSCAN_STEP, 0)
            + sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_AUTOINDEX, 0)
        #expect(visits <= 1000)
    }

    @Test
    func `daily history accumulates each request only once`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        for _ in 0..<32 {
            try Self.insertMessage(
                databaseURL: env.databaseURL,
                createdMs: Self.ms(now) - 1000,
                cost: 0.25,
                model: "synthetic-model",
                tokens: ["total": 100, "input": 80, "output": 20])
        }
        let work = LockIsolated((created: 0, consumed: 0, peak: 0))
        let created: @Sendable () -> Void = {
            var value = work.value
            value.created += 1
            value.peak = max(value.peak, value.created - value.consumed)
            work.setValue(value)
        }
        let consumed: @Sendable () -> Void = {
            var value = work.value
            value.consumed += 1
            work.setValue(value)
        }
        let snapshot = try OpenCodeGoLocalUsageReader.$dailyEntryObserverForTesting.withValue(created) {
            try CostUsageDailyReport.$entryAccumulationObserverForTesting.withValue(consumed) {
                try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL).fetch(now: now)
            }
        }
        #expect(snapshot.daily.count == 1)
        #expect(snapshot.daily.first?.costUSD == 8)
        #expect(snapshot.daily.first?.totalTokens == 3200)
        #expect(snapshot.daily.first?.requestCount == 32)
        #expect(work.value.created == 32)
        #expect(work.value.consumed == 32)
        #expect(work.value.peak == 1)
    }

    @Test
    func `cost fetcher exposes existing local daily history`() async throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(now) - 1000, cost: 1)
        let snapshot = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .opencodego,
            environment: ["HOME": env.root.path],
            now: now,
            allowPricingRefresh: false)
        #expect(snapshot.last30DaysCostUSD == 1)
        #expect(snapshot.daily.count == 1)
        #expect(snapshot.daily.first?.modelBreakdowns?.first?.costUSD == 1)
        #expect(OpenCodeGoProviderDescriptor.descriptor.cli.supportsCostCommand)
    }

    @Test
    func `cost fetcher returns empty history when OpenCode is not installed`() async throws {
        // `codexbar serve` hosts often track OpenCode Go quota through the API without a local
        // OpenCode install; their `/cost` row must be empty, not an error.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodeGoLocalUsageReaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .opencodego,
            environment: ["HOME": root.path],
            now: Date(timeIntervalSince1970: 1_772_798_400),
            allowPricingRefresh: false)
        #expect(snapshot.daily.isEmpty)
        #expect(!snapshot.historyCoverageIsEstablished)
        #expect(snapshot.sessionCostUSD == nil)
        #expect(snapshot.sessionTokens == nil)
        #expect(snapshot.last30DaysCostUSD == nil)
        #expect(snapshot.last30DaysTokens == nil)
    }

    @Test
    func `cost fetcher still reports missing history when OpenCode Go is logged in`() async throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.writeAuth(to: env.authURL)
        await #expect(throws: OpenCodeGoLocalUsageError.historyUnavailable("database not found")) {
            _ = try await CostUsageFetcher.loadTokenSnapshot(
                provider: .opencodego,
                environment: ["HOME": env.root.path],
                now: Date(timeIntervalSince1970: 1_772_798_400),
                allowPricingRefresh: false)
        }
    }

    @Test
    func `cost fetcher preserves all history beyond one year`() async throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(now) - 1000, cost: 1)
        try Self.insertMessage(
            databaseURL: env.databaseURL, createdMs: Self.ms("2025-02-01T12:00:00.000Z"), cost: 2)
        let snapshot = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .opencodego,
            environment: ["HOME": env.root.path],
            now: now,
            historyDays: CostReportingPeriod.allTime.days(now: now),
            allowPricingRefresh: false)
        #expect(snapshot.last30DaysCostUSD == 3)
        #expect(snapshot.daily.count == 2)
    }

    @Test
    func `cost fetcher honors the selected bucket calendar`() async throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        let rowDate = now.addingTimeInterval(-30 * 60)
        var calendar = Calendar(identifier: .gregorian)
        let offset = TimeZone.current.secondsFromGMT(for: now) >= 0 ? -12 * 3600 : 14 * 3600
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: offset))
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(rowDate), cost: 1)
        let snapshot = try await CostUsageFetcher(calendar: calendar).loadTokenSnapshot(
            provider: .opencodego,
            environment: ["HOME": env.root.path],
            now: now,
            historyDays: 2,
            allowPricingRefresh: false)
        #expect(snapshot.daily.map(\.date) == [CostUsageScanner.CostUsageDayRange.dayKey(
            from: rowDate, calendar: calendar)])
        #expect(snapshot.sessionCostUSD == (calendar.isDate(rowDate, inSameDayAs: now) ? 1 : 0))
    }

    @Test
    func `database writes and WAL checkpoints invalidate the cached scan`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let link = env.root.appendingPathComponent("database-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: env.databaseURL)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: link)
        let scans = LockIsolated(0)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        let observer: @Sendable () -> Void = { scans.setValue(scans.value + 1) }
        try OpenCodeGoLocalUsageReader.$scanObserverForTesting.withValue(observer) { () throws in
            try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(now) - 1000, cost: 1)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 8.3)
            try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(now) - 1000, cost: 2)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 25)
            #expect(scans.value == 2)

            var db: OpaquePointer?
            guard sqlite3_open(env.databaseURL.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
            defer { sqlite3_close(db) }
            try Self.exec(db: db, sql: "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
            _ = try reader.fetch(now: now)
            let beforeWAL = scans.value
            try Self.exec(db: db, sql: "UPDATE message SET data = json_set(data, '$.cost', 3)")
            #expect(try reader.fetch(now: now).rollingUsagePercent == 50)
            #expect(scans.value == beforeWAL + 1)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 50)
            #expect(scans.value == beforeWAL + 1)

            let walURL = URL(fileURLWithPath: env.databaseURL.path + "-wal")
            #expect(try (FileManager.default.attributesOfItem(atPath: walURL.path)[.size] as? Int ?? 0) > 0)
            try Self.exec(db: db, sql: "PRAGMA wal_checkpoint(TRUNCATE);")
            #expect(try FileManager.default.attributesOfItem(atPath: walURL.path)[.size] as? Int == 0)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 50)
            #expect(scans.value == beforeWAL + 2)
            #expect(sqlite3_close(db) == SQLITE_OK)
            db = nil
            let mainModified = try FileManager.default.attributesOfItem(atPath: env.databaseURL.path)[.modificationDate]
                as? Date
            // SQLite may retain empty sidecars after a clean checkpoint and close.
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: env.databaseURL.path + suffix)
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    try FileManager.default.removeItem(at: sidecar)
                }
            }
            #expect(try FileManager.default.attributesOfItem(atPath: env.databaseURL.path)[.modificationDate]
                as? Date == mainModified)
            #expect(!FileManager.default.fileExists(atPath: walURL.path))
            #expect(try reader.fetch(now: now).rollingUsagePercent == 50)
            #expect(scans.value == beforeWAL + 3)
        }
    }

    @Test
    func `a database changed during scanning is not cached`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms("2026-03-06T11:00:00.000Z"), cost: 1)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        let observer: @Sendable () -> Void = {
            scans.setValue(scans.value + 1)
            _ = try? Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms(now) - 1000, cost: 1)
        }
        try OpenCodeGoLocalUsageReader.$scanObserverForTesting.withValue(observer) { () throws in
            #expect(try reader.fetch(now: now).rollingUsagePercent == 16.7)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 25)
            #expect(scans.value == 2)
        }
    }

    @Test
    func `oversized row payloads are read without being retained`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 3,
            model: String(repeating: "x", count: 4 * 1024 * 1024))
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        let observer: @Sendable () -> Void = { scans.setValue(scans.value + 1) }
        try OpenCodeGoLocalUsageReader.$scanObserverForTesting.withValue(observer) { () throws in
            let now = Date(timeIntervalSince1970: 1_772_798_400)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 25)
            #expect(try reader.fetch(now: now).rollingUsagePercent == 25)
            #expect(scans.value == 2)
        }
    }

    @Test
    func `concurrent copies of one reader share one complete database scan`() async throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms("2026-03-06T11:00:00.000Z"), cost: 3)
        // Other fixtures can replace the process-wide single-entry cache. Keep this cache fixture-owned.
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        let observer: @Sendable () -> Void = { scans.setValue(scans.value + 1) }
        try await OpenCodeGoLocalUsageReader.$scanObserverForTesting.withValue(observer) {
            try await withThrowingTaskGroup(of: Double.self) { group in
                for _ in 0..<4 {
                    group
                        .addTask {
                            try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400)).rollingUsagePercent
                        }
                }
                for try await percent in group {
                    #expect(percent == 25)
                }
            }
            #expect(try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400)).rollingUsagePercent == 25)
        }
        #expect(scans.value == 1)
    }

    @Test
    func `unchanged database skips scanning while usage windows advance`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: Self.ms("2026-03-06T11:00:00.000Z"), cost: 3)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        let observer: @Sendable () -> Void = { scans.setValue(scans.value + 1) }
        try OpenCodeGoLocalUsageReader.$scanObserverForTesting.withValue(observer) { () throws in
            let now = Date(timeIntervalSince1970: 1_772_798_400)
            let first = try reader.fetch(now: now)
            let second = try reader.fetch(now: now.addingTimeInterval(60))
            #expect(first.rollingUsagePercent == 25)
            #expect(second.rollingResetInSec == first.rollingResetInSec.map { $0 - 60 })
            let expired = try reader.fetch(now: now.addingTimeInterval(5 * 3600), historyDays: 1)
            #expect(expired.rollingUsagePercent == 0)
            #expect(scans.value == 1)
        }
    }
}

extension OpenCodeGoLocalUsageReaderTests {
    @Test
    func `reads local OpenCode Go history into usage windows`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 3.0)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-05T12:00:00.000Z"),
            cost: 6.0)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-02-25T07:53:16.000Z"),
            cost: 2.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        #expect(snapshot.rollingUsagePercent == 25)
        #expect(snapshot.weeklyUsagePercent == 30)
        #expect(snapshot.monthlyUsagePercent == 18.3)
        #expect(snapshot.rollingResetInSec == 14400)
        #expect(snapshot.weeklyResetInSec == 216_000)
        #expect(snapshot.monthlyResetInSec == 1_626_796)
    }

    @Test
    func `reads idle WAL database without creating sidecars`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 3.0)
        try Self.configureIdleWAL(at: env.databaseURL)

        let walURL = URL(fileURLWithPath: env.databaseURL.path + "-wal")
        let sharedMemoryURL = URL(fileURLWithPath: env.databaseURL.path + "-shm")
        #expect(!FileManager.default.fileExists(atPath: walURL.path))
        #expect(!FileManager.default.fileExists(atPath: sharedMemoryURL.path))

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        #expect(snapshot.rollingUsagePercent == 25)
        #expect(!FileManager.default.fileExists(atPath: walURL.path))
        #expect(!FileManager.default.fileExists(atPath: sharedMemoryURL.path))
    }

    @Test
    func `builds daily cost history buckets within the requested window`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        // Fixed UTC hours can straddle local midnight, for example in Sydney.
        let reference = Date(timeIntervalSince1970: TimeInterval(Self.ms("2026-03-06T15:00:00.000Z")) / 1000)
        let currentDay = Calendar.current.startOfDay(for: reference)
        let previousDay = try #require(Calendar.current.date(byAdding: .day, value: -1, to: currentDay))
        let now = currentDay.addingTimeInterval(12 * 3600)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(currentDay.addingTimeInterval(3600)),
            cost: 3.0)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(currentDay.addingTimeInterval(2 * 3600)),
            cost: 1.5)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(previousDay.addingTimeInterval(3600)),
            cost: 6.0)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-01-01T12:00:00.000Z"),
            cost: 100.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        let previousDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: previousDay)
        let currentDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: currentDay)
        #expect(snapshot.daily.map(\.date) == [previousDayKey, currentDayKey])
        #expect(snapshot.daily.first?.costUSD == 6.0)
        #expect(snapshot.daily.first?.requestCount == 1)
        #expect(snapshot.daily.last?.costUSD == 4.5)
        #expect(snapshot.daily.last?.requestCount == 2)
    }

    @Test
    func `auth without history falls through to web strategy`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)

        #expect(throws: OpenCodeGoLocalUsageError.historyUnavailable("database not found")) {
            _ = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))
        }
    }

    @Test
    func `auth with unreadable history falls through to web strategy`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        var db: OpaquePointer?
        guard sqlite3_open(env.databaseURL.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        sqlite3_close(db)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)

        #expect(throws: OpenCodeGoLocalUsageError.self) {
            _ = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))
        }
    }

    @Test
    func `monthly window keeps original anchor after shorter month clamp`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-01-31T00:00:00.000Z"),
            cost: 1.0)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-29T10:00:00.000Z"),
            cost: 6.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let now = Date(timeIntervalSince1970: TimeInterval(Self.ms("2026-03-29T12:00:00.000Z")) / 1000)
        let snapshot = try reader.fetch(now: now)

        #expect(snapshot.monthlyUsagePercent == 10)
        #expect(snapshot.monthlyResetInSec == 129_600)
    }

    @Test
    func `reads step finish parts when message only stores metadata`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        let messageID = try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: nil)
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 3.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        #expect(snapshot.rollingUsagePercent == 25)
        #expect(snapshot.weeklyUsagePercent == 10)
        #expect(snapshot.monthlyUsagePercent == 5)
    }

    @Test
    func `uses message cost while counting step finish requests`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        let messageID = try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 3.0)
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 1.0)
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms("2026-03-06T11:05:00.000Z"),
            cost: 2.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        #expect(snapshot.rollingUsagePercent == 25)
        #expect(snapshot.weeklyUsagePercent == 10)
        #expect(snapshot.monthlyUsagePercent == 5)
        #expect(snapshot.daily.first?.costUSD == 3.0)
        #expect(snapshot.daily.first?.requestCount == 2)
    }

    @Test
    func `daily request count buckets step finish parts by their timestamps`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        let anchor = Date(timeIntervalSince1970: TimeInterval(Self.ms("2026-03-06T15:00:00.000Z")) / 1000)
        let dayStart = Calendar.current.startOfDay(for: anchor)
        let now = dayStart.addingTimeInterval(6 * 60 * 60)
        let beforeMidnight = dayStart.addingTimeInterval(-60)
        let afterMidnight = dayStart.addingTimeInterval(60)
        // One assistant turn can make provider requests on opposite sides of local midnight.
        let messageID = try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(beforeMidnight),
            cost: nil)
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms(beforeMidnight),
            cost: 1.0)
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms(afterMidnight),
            cost: 2.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        #expect(snapshot.daily.count == 2)
        #expect(snapshot.daily.first?.costUSD == 1.0)
        #expect(snapshot.daily.first?.requestCount == 1)
        #expect(snapshot.daily.last?.costUSD == 2.0)
        #expect(snapshot.daily.last?.requestCount == 1)
    }

    @Test
    func `daily entries group cost by model within a day`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        let reference = Date(timeIntervalSince1970: TimeInterval(Self.ms("2026-03-06T15:00:00.000Z")) / 1000)
        let day = Calendar.current.startOfDay(for: reference)
        let now = day.addingTimeInterval(12 * 3600)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(day.addingTimeInterval(3600)),
            cost: 3.0,
            model: "claude-sonnet-4-5")
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(day.addingTimeInterval(2 * 3600)),
            cost: 2.0,
            model: "gpt-5.1-codex")
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(day.addingTimeInterval(3 * 3600)),
            cost: 1.0,
            model: "claude-sonnet-4-5")

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        #expect(snapshot.daily.count == 1)
        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == 6.0)
        #expect(entry.requestCount == 3)
        #expect(entry.modelsUsed == ["claude-sonnet-4-5", "gpt-5.1-codex"])

        let breakdowns = try #require(entry.modelBreakdowns)
        #expect(breakdowns.count == 2)
        #expect(breakdowns.first?.modelName == "claude-sonnet-4-5")
        #expect(breakdowns.first?.costUSD == 4.0)
        #expect(breakdowns.first?.requestCount == 2)
        #expect(breakdowns.last?.modelName == "gpt-5.1-codex")
        #expect(breakdowns.last?.costUSD == 2.0)
        #expect(breakdowns.last?.requestCount == 1)
    }

    @Test
    func `v2 session messages add new turns without double counting migrated ones`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL, includeSessionMessages: true)
        let reference = Date(timeIntervalSince1970: TimeInterval(Self.ms("2026-03-06T15:00:00.000Z")) / 1000)
        let day = Calendar.current.startOfDay(for: reference)
        let now = day.addingTimeInterval(12 * 3600)
        let migratedID = try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(day.addingTimeInterval(3600)),
            cost: 3.0,
            model: "claude-sonnet-4-5")
        try Self.insertSessionMessage(
            databaseURL: env.databaseURL,
            id: migratedID,
            createdMs: Self.ms(day.addingTimeInterval(3600)),
            cost: 3.0,
            model: "claude-sonnet-4-5")
        try Self.insertSessionMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(day.addingTimeInterval(2 * 3600)),
            cost: 2.0,
            model: "gpt-5.1-codex",
            tokens: ["input": 10, "output": 5, "reasoning": 1, "cache": ["read": 4, "write": 0]])
        try Self.insertSessionMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(day.addingTimeInterval(3 * 3600)),
            cost: 7.0,
            model: "gpt-5.1-codex",
            providerID: "openrouter")

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        let entry = try #require(snapshot.daily.first)
        #expect(snapshot.daily.count == 1)
        #expect(entry.costUSD == 5.0)
        #expect(entry.requestCount == 2)
        #expect(entry.modelsUsed == ["claude-sonnet-4-5", "gpt-5.1-codex"])
        let breakdowns = try #require(entry.modelBreakdowns)
        #expect(breakdowns.last?.modelName == "gpt-5.1-codex")
        #expect(breakdowns.last?.costUSD == 2.0)
        #expect(breakdowns.last?.totalTokens == 20)
    }

    @Test
    func `step finish parts inherit their model from the parent message`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        let messageID = try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: nil,
            model: "grok-code-fast-1")
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 3.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        let entry = try #require(snapshot.daily.first)
        #expect(entry.modelsUsed == ["grok-code-fast-1"])
        #expect(entry.modelBreakdowns?.first?.modelName == "grok-code-fast-1")
        #expect(entry.modelBreakdowns?.first?.costUSD == 3.0)
    }

    @Test
    func `messages without a model fall back to the unknown model bucket`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 4.0)

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == 4.0)
        #expect(entry.modelsUsed == ["unknown"])
        #expect(entry.modelBreakdowns?.first?.modelName == "unknown")
        #expect(entry.modelBreakdowns?.first?.costUSD == 4.0)
    }

    @Test
    func `whitespace only model ids fall back to the unknown model bucket`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms("2026-03-06T11:00:00.000Z"),
            cost: 5.0,
            model: "   ")

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))

        let entry = try #require(snapshot.daily.first)
        #expect(entry.modelsUsed == ["unknown"])
        #expect(entry.modelBreakdowns?.first?.modelName == "unknown")
        #expect(entry.modelBreakdowns?.first?.costUSD == 5.0)
    }

    @Test
    func `model ids with incidental whitespace merge with the trimmed model bucket`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let reference = Date(timeIntervalSince1970: 1_772_798_400)
        let now = Calendar.current.startOfDay(for: reference).addingTimeInterval(12 * 3600)

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-3600)),
            cost: 2.0,
            model: "claude-sonnet-4-5")
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-1800)),
            cost: 3.0,
            model: "  claude-sonnet-4-5  ")

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        let entry = try #require(snapshot.daily.first)
        #expect(entry.modelsUsed == ["claude-sonnet-4-5"])
        let breakdowns = try #require(entry.modelBreakdowns)
        #expect(breakdowns.count == 1)
        #expect(breakdowns.first?.modelName == "claude-sonnet-4-5")
        #expect(breakdowns.first?.costUSD == 5.0)
        #expect(breakdowns.first?.requestCount == 2)
    }

    @Test(arguments: [false, true])
    func `daily entries carry message token counts per day and model`(includeParts: Bool) throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let reference = Date(timeIntervalSince1970: 1_772_798_400)
        let now = Calendar.current.startOfDay(for: reference).addingTimeInterval(12 * 3600)

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL, includeParts: includeParts)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-3600)),
            cost: 3.0,
            model: "claude-sonnet-4-5",
            tokens: [
                "total": 1600,
                "input": 100,
                "output": 20,
                "reasoning": 30,
                "cache": ["read": 1400, "write": 50],
            ])
        // Older OpenCode rows omit `total`; it is the sum of every component.
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-1800)),
            cost: 2.0,
            model: "gpt-5.1-codex",
            tokens: ["input": 10, "output": 5, "reasoning": 1, "cache": ["read": 4, "write": 0]])

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        let entry = try #require(snapshot.daily.first)
        #expect(entry.totalTokens == 1620)
        #expect(entry.inputTokens == 110)
        #expect(entry.outputTokens == 25)
        #expect(entry.reasoningTokens == 31)
        #expect(entry.cacheReadTokens == 1404)
        #expect(entry.cacheCreationTokens == 50)
        let breakdowns = try #require(entry.modelBreakdowns)
        #expect(breakdowns.first { $0.modelName == "claude-sonnet-4-5" }?.totalTokens == 1600)
        #expect(breakdowns.first { $0.modelName == "gpt-5.1-codex" }?.totalTokens == 20)

        let tokenSnapshot = snapshot.toCostUsageTokenSnapshot(historyDays: 30)
        #expect(tokenSnapshot.last30DaysTokens == 1620)
    }

    @Test
    func `step finish tokens replace message tokens when parts exist`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let reference = Date(timeIntervalSince1970: 1_772_798_400)
        let now = Calendar.current.startOfDay(for: reference).addingTimeInterval(12 * 3600)

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        let messageID = try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-3600)),
            cost: 3.0,
            tokens: ["total": 999, "input": 999])
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms(now.addingTimeInterval(-3600)),
            cost: 1.0,
            tokens: ["total": 40, "input": 30, "output": 10])
        try Self.insertStepFinishPart(
            databaseURL: env.databaseURL,
            messageID: messageID,
            createdMs: Self.ms(now.addingTimeInterval(-3300)),
            cost: 2.0,
            tokens: ["total": 60, "input": 50, "output": 10])

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now)

        let entry = try #require(snapshot.daily.first)
        #expect(entry.totalTokens == 100)
        #expect(entry.inputTokens == 80)
        #expect(entry.outputTokens == 20)
    }

    @Test
    func `a day with a tokenless row keeps its token total unknown`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let reference = Date(timeIntervalSince1970: 1_772_798_400)
        let now = Calendar.current.startOfDay(for: reference).addingTimeInterval(12 * 3600)

        try Self.writeAuth(to: env.authURL)
        try Self.createDatabase(at: env.databaseURL)
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-3600)),
            cost: 3.0,
            model: "claude-sonnet-4-5",
            tokens: ["total": 50, "input": 50])
        try Self.insertMessage(
            databaseURL: env.databaseURL,
            createdMs: Self.ms(now.addingTimeInterval(-1800)),
            cost: 1.0,
            model: "claude-sonnet-4-5")

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let snapshot = try reader.fetch(now: now, historyDays: 30)

        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == 4.0)
        #expect(entry.totalTokens == nil)
        #expect(entry.modelBreakdowns?.first?.totalTokens == nil)
        #expect(snapshot.toCostUsageTokenSnapshot(historyDays: 30).last30DaysTokens == nil)
    }

    @Test(arguments: [
        #"{}"#,
        #"[]"#,
        #"12"#,
        #"true"#,
        #""{\"total\": 10}""#,
        #"{"input": 10, "output": 5}"#,
        #"{"total": 10, "input": "10"}"#,
        #"{"total": 10, "input": true}"#,
        #"{"total": 10, "input": 1.5}"#,
        #"{"total": 10, "input": -1}"#,
        #"{"total": -1}"#,
        #"{"total": 9223372036854775808}"#,
        #"{"input": 9223372036854775807, "output": 1, "reasoning": 0, "cache": {"read": 0, "write": 0}}"#,
    ])
    func `invalid or incomplete token records preserve cost without inventing totals`(json: String) throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let tokens = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.insertMessage(
            databaseURL: env.databaseURL, createdMs: Self.ms(now), cost: 2, tokens: tokens)

        let snapshot = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            .fetch(now: now)
        let entry = try #require(snapshot.daily.first)
        #expect(entry.costUSD == 2)
        #expect(entry.requestCount == 1)
        #expect(entry.totalTokens == nil)
        #expect(entry.inputTokens == nil)
        #expect(entry.modelBreakdowns?.first?.totalTokens == nil)
        #expect(snapshot.toCostUsageTokenSnapshot().last30DaysTokens == nil)
    }

    @Test
    func `explicit zero total does not invent missing component counts or dollars`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.insertMessage(
            databaseURL: env.databaseURL, createdMs: Self.ms(now), cost: 0, tokens: ["total": 0])

        let snapshot = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            .fetch(now: now)
        let entry = try #require(snapshot.daily.first)
        #expect(entry.totalTokens == 0)
        #expect(entry.inputTokens == nil)
        #expect(entry.outputTokens == nil)
        #expect(entry.reasoningTokens == nil)
        #expect(entry.cacheReadTokens == nil)
        #expect(entry.cacheCreationTokens == nil)
        #expect(entry.costUSD == 0)
        #expect(snapshot.toCostUsageTokenSnapshot().last30DaysTokens == 0)
    }

    @Test(arguments: [false, true])
    func `overflowing day totals stay unknown across later rows`(differentModels: Bool) throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        try Self.createDatabase(at: env.databaseURL)
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        for (index, count) in [Int.max, 1, 10].enumerated() {
            try Self.insertMessage(
                databaseURL: env.databaseURL,
                createdMs: Self.ms(now),
                cost: 1,
                model: differentModels ? "test-model-\(index)" : "test-model",
                tokens: ["total": count])
        }

        let snapshot = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            .fetch(now: now)
        let entry = try #require(snapshot.daily.first)
        #expect(entry.totalTokens == nil)
        #expect(entry.requestCount == 3)
        #expect(entry.costUSD == 3)
        if !differentModels {
            #expect(entry.modelBreakdowns?.first?.totalTokens == nil)
        }
        #expect(snapshot.toCostUsageTokenSnapshot().last30DaysTokens == nil)
    }

    @Test
    func `missing auth and history is not detected`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }

        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)

        #expect(throws: OpenCodeGoLocalUsageError.notDetected) {
            _ = try reader.fetch(now: Date(timeIntervalSince1970: 1_772_798_400))
        }
    }

    private static func makeEnvironment() throws -> (root: URL, authURL: URL, databaseURL: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenCodeGoLocalUsageReaderTests-\(UUID().uuidString)", isDirectory: true)
        let directory = root
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (
            root,
            directory.appendingPathComponent("auth.json", isDirectory: false),
            directory.appendingPathComponent("opencode.db", isDirectory: false))
    }

    private static func writeAuth(to url: URL) throws {
        let data = Data(#"{"opencode-go":{"type":"api-key","key":"go-key"}}"#.utf8)
        try data.write(to: url)
    }

    private static func createDatabase(
        at url: URL,
        includeParts: Bool = true,
        includeSessionMessages: Bool = false) throws
    {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        defer { sqlite3_close(db) }
        try Self.exec(
            db: db,
            sql: """
                CREATE TABLE message (
                  id TEXT PRIMARY KEY,
                  session_id TEXT NOT NULL,
                  data TEXT NOT NULL,
                  time_created INTEGER,
                  time_updated INTEGER
                );
                CREATE TABLE part (
                  id TEXT PRIMARY KEY,
                  message_id TEXT NOT NULL,
                  session_id TEXT NOT NULL,
                  data TEXT NOT NULL,
                  time_created INTEGER,
                  time_updated INTEGER
                );
            """)
        if !includeParts {
            try Self.exec(db: db, sql: "DROP TABLE part")
        }
        if includeSessionMessages {
            try Self.exec(
                db: db,
                sql: """
                    CREATE TABLE session_message (
                      id TEXT PRIMARY KEY,
                      session_id TEXT NOT NULL,
                      type TEXT NOT NULL,
                      seq INTEGER NOT NULL,
                      time_created INTEGER NOT NULL,
                      time_updated INTEGER NOT NULL,
                      data TEXT NOT NULL
                    );
                """)
        }
    }

    private static func configureIdleWAL(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        do {
            try Self.exec(db: db, sql: "PRAGMA journal_mode = WAL; PRAGMA wal_checkpoint(TRUNCATE);")
        } catch {
            sqlite3_close(db)
            throw error
        }
        guard sqlite3_close(db) == SQLITE_OK else { throw SQLiteTestError.close }

        for suffix in ["-wal", "-shm"] {
            let sidecarURL = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: sidecarURL.path) {
                try FileManager.default.removeItem(at: sidecarURL)
            }
        }
    }

    @discardableResult
    private static func insertMessage(
        databaseURL: URL,
        createdMs: Int64,
        cost: Double?,
        model: String? = nil,
        tokens: Any? = nil) throws -> String
    {
        var db: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        defer { sqlite3_close(db) }

        let messageID = UUID().uuidString
        var payload: [String: Any] = [
            "providerID": "opencode-go",
            "role": "assistant",
            "time": ["created": createdMs],
        ]
        if let cost {
            payload["cost"] = cost
        }
        if let model {
            payload["modelID"] = model
        }
        if let tokens {
            payload["tokens"] = tokens
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT INTO message (id, session_id, data, time_created, time_updated) VALUES (?, ?, ?, ?, ?)",
            -1,
            &stmt,
            nil) == SQLITE_OK
        else { throw SQLiteTestError.prepare }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, messageID, -1, transient)
        sqlite3_bind_text(stmt, 2, "session-1", -1, transient)
        sqlite3_bind_text(stmt, 3, json, -1, transient)
        sqlite3_bind_int64(stmt, 4, createdMs)
        sqlite3_bind_int64(stmt, 5, createdMs)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SQLiteTestError.step }
        return messageID
    }

    private static func insertSessionMessage(
        databaseURL: URL,
        id: String = UUID().uuidString,
        createdMs: Int64,
        cost: Double,
        model: String,
        providerID: String = "opencode-go",
        tokens: [String: Any]? = nil) throws
    {
        var db: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        defer { sqlite3_close(db) }

        var payload: [String: Any] = [
            "model": ["providerID": providerID, "id": model],
            "cost": cost,
            "time": ["created": createdMs],
        ]
        if let tokens {
            payload["tokens"] = tokens
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            """
            INSERT INTO session_message (id, session_id, type, seq, time_created, time_updated, data)
            VALUES (?, ?, 'assistant', 0, ?, ?, ?)
            """,
            -1,
            &stmt,
            nil) == SQLITE_OK
        else { throw SQLiteTestError.prepare }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, id, -1, transient)
        sqlite3_bind_text(stmt, 2, "session-1", -1, transient)
        sqlite3_bind_int64(stmt, 3, createdMs)
        sqlite3_bind_int64(stmt, 4, createdMs)
        sqlite3_bind_text(stmt, 5, json, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SQLiteTestError.step }
    }

    private static func insertStepFinishPart(
        databaseURL: URL,
        messageID: String,
        createdMs: Int64,
        cost: Double,
        tokens: [String: Any] = ["input": 1, "output": 1, "total": 2]) throws
    {
        var db: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &db) == SQLITE_OK else { throw SQLiteTestError.open }
        defer { sqlite3_close(db) }

        let payload: [String: Any] = [
            "type": "step-finish",
            "cost": cost,
            "tokens": tokens,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let json = String(data: data, encoding: .utf8) ?? "{}"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT INTO part (id, message_id, session_id, data, time_created, time_updated) VALUES (?, ?, ?, ?, ?, ?)",
            -1,
            &stmt,
            nil) == SQLITE_OK
        else { throw SQLiteTestError.prepare }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, UUID().uuidString, -1, transient)
        sqlite3_bind_text(stmt, 2, messageID, -1, transient)
        sqlite3_bind_text(stmt, 3, "session-1", -1, transient)
        sqlite3_bind_text(stmt, 4, json, -1, transient)
        sqlite3_bind_int64(stmt, 5, createdMs)
        sqlite3_bind_int64(stmt, 6, createdMs)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SQLiteTestError.step }
    }

    private static func exec(db: OpaquePointer?, sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            sqlite3_free(message)
            throw SQLiteTestError.exec
        }
    }

    private static func ms(_ iso: String) -> Int64 {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return Int64((formatter.date(from: iso)?.timeIntervalSince1970 ?? 0) * 1000)
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    private enum SQLiteTestError: Error {
        case close
        case open
        case prepare
        case step
        case exec
    }
}

extension OpenCodeGoLocalUsageReaderTests {
    @Test
    func `oversized history reuses totals while rolling requests expire`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.createOversizedAggregateFixture(at: env.databaseURL, now: now)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let scans = LockIsolated(0)
        for offset in [0.0, 0.0005, 0.001, 1200, 18001] {
            let date = now.addingTimeInterval(offset)
            let actual = try Self.countLocalScans(scans) {
                try reader.fetch(now: date, historyDays: 30, calendar: calendar)
            }
            let expected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
                .fetch(now: date, historyDays: 30, calendar: calendar)
            Self.expectSameLocalSnapshot(actual, expected)
        }
        #expect(scans.value == 1)
        let emptyRolling = try reader.fetch(now: now.addingTimeInterval(18001), calendar: calendar)
        #expect(emptyRolling.rollingUsagePercent == 0)
        #expect(emptyRolling.rollingResetInSec == 18000)
    }

    @Test
    func `oversized totals reuse narrower history and invalidate at semantic boundaries`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.createOversizedAggregateFixture(at: env.databaseURL, now: now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        for days in [1, 30, 1, 60, 30] {
            let actual = try Self.countLocalScans(scans) {
                try reader.fetch(now: now, historyDays: days, calendar: calendar)
            }
            let expected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
                .fetch(now: now, historyDays: days, calendar: calendar)
            Self.expectSameLocalSnapshot(actual, expected)
        }
        #expect(scans.value == 3)

        let boundaries: [(before: String, at: String, zone: String)] = [
            // An initially future row joins the daily report exactly at noon.
            ("2026-03-06T11:59:59.000Z", "2026-03-06T12:00:00.000Z", "UTC"),
            // Local midnight; the following day contains the spring daylight transition.
            ("2026-03-08T04:59:59.000Z", "2026-03-08T05:00:00.000Z", "America/New_York"),
            // UTC week changes inside the local calendar day.
            ("2026-03-08T23:59:59.000Z", "2026-03-09T00:00:00.000Z", "Pacific/Kiritimati"),
            // The earliest fixture row anchors the month at 12:00 UTC on the twentieth.
            ("2026-03-20T11:59:59.000Z", "2026-03-20T12:00:00.000Z", "Pacific/Kiritimati"),
        ]
        for boundary in boundaries {
            var selected = calendar
            selected.timeZone = try #require(TimeZone(identifier: boundary.zone))
            let before = Date(timeIntervalSince1970: Double(Self.ms(boundary.before)) / 1000)
            let at = Date(timeIntervalSince1970: Double(Self.ms(boundary.at)) / 1000)
            let scopedReader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            let scopedScans = LockIsolated(0)
            for date in [before, before.addingTimeInterval(0.5), at] {
                let actual = try Self.countLocalScans(scopedScans) {
                    try scopedReader.fetch(now: date, historyDays: 90, calendar: selected)
                }
                let expected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
                    .fetch(now: date, historyDays: 90, calendar: selected)
                Self.expectSameLocalSnapshot(actual, expected)
            }
            #expect(scopedScans.value == 2)
        }
    }

    @Test
    func `oversized totals invalidate for calendar clock and WAL changes`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.createOversizedAggregateFixture(at: env.databaseURL, now: now)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let scans = LockIsolated(0)
        _ = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 7200))
        _ = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        let backwards = now.addingTimeInterval(-1)
        let backwardsActual = try Self.countLocalScans(scans) {
            try reader.fetch(now: backwards, calendar: calendar)
        }
        let backwardsExpected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            .fetch(now: backwards, calendar: calendar)
        Self.expectSameLocalSnapshot(backwardsActual, backwardsExpected)
        #expect(scans.value == 3)

        var db: OpaquePointer?
        try #require(sqlite3_open(env.databaseURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try Self.exec(db: db, sql: "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
        _ = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        let beforeWrite = scans.value
        try Self.exec(db: db, sql: "UPDATE message SET data = json_set(data, '$.cost', 0.2)")
        let changed = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        let expected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            .fetch(now: now, calendar: calendar)
        Self.expectSameLocalSnapshot(changed, expected)
        #expect(scans.value == beforeWrite + 1)
        _ = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        #expect(scans.value == beforeWrite + 1)
    }

    @Test
    func `oversized totals invalidate when a rounded millisecond row joins daily history`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let initial = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.createOversizedAggregateFixture(at: env.databaseURL, now: initial)
        let createdMs = Self.ms(initial) + 28
        let boundary = Date(timeIntervalSince1970: TimeInterval(createdMs) / 1000)
        let before = Date(timeIntervalSince1970: boundary.timeIntervalSince1970.nextDown)
        try #require(before < boundary)
        try #require(Self.ms(before) == createdMs)
        try Self.insertMessage(databaseURL: env.databaseURL, createdMs: createdMs, cost: 0.1, model: "future-model")
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        for date in [before, before, boundary] {
            let actual = try Self.countLocalScans(scans) { try reader.fetch(now: date, calendar: calendar) }
            let expected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
                .fetch(now: date, calendar: calendar)
            Self.expectSameLocalSnapshot(actual, expected)
        }
        #expect(scans.value == 2)
    }

    @Test
    func `oversized totals rescan a replaced database with unchanged size and timestamp`() throws {
        let env = try Self.makeEnvironment()
        defer { try? FileManager.default.removeItem(at: env.root) }
        let now = Date(timeIntervalSince1970: 1_772_798_400)
        try Self.createOversizedAggregateFixture(at: env.databaseURL, now: now)
        do {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open(env.databaseURL.path, &db) == SQLITE_OK)
            try Self.exec(db: db, sql: "VACUUM")
        }
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: env.databaseURL.path)
        let reader = OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
        let scans = LockIsolated(0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let original = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        let originalAttributes = try FileManager.default.attributesOfItem(atPath: env.databaseURL.path)
        let originalSize = try #require(originalAttributes[.size] as? UInt64)
        let originalDate = try #require(originalAttributes[.modificationDate] as? Date)
        let originalNumber = try #require(originalAttributes[.systemFileNumber] as? UInt64)
        let replacement = env.root.appendingPathComponent("replacement.db")
        try FileManager.default.copyItem(at: env.databaseURL, to: replacement)
        do {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open(replacement.path, &db) == SQLITE_OK)
            try Self.exec(db: db, sql: """
            UPDATE message SET data = json_set(data, '$.cost', 0.2)
            WHERE id = (SELECT id FROM message WHERE json_extract(data, '$.cost') = 0.1
              AND time_created >= \(Self.ms(now) - 18_000_000) LIMIT 1)
            """)
            #expect(sqlite3_changes(db) == 1)
            try Self.exec(db: db, sql: "VACUUM")
        }
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: replacement.path)
        try FileManager.default.removeItem(at: env.databaseURL)
        try FileManager.default.moveItem(at: replacement, to: env.databaseURL)
        let replacedAttributes = try FileManager.default.attributesOfItem(atPath: env.databaseURL.path)
        try #require(replacedAttributes[.size] as? UInt64 == originalSize)
        try #require(replacedAttributes[.modificationDate] as? Date == originalDate)
        let replacedNumber = try #require(replacedAttributes[.systemFileNumber] as? UInt64)
        try #require(replacedNumber != originalNumber)
        let actual = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        let expected = try OpenCodeGoLocalUsageReader(authURL: env.authURL, databaseURL: env.databaseURL)
            .fetch(now: now, calendar: calendar)
        Self.expectSameLocalSnapshot(actual, expected)
        let originalCost = original.daily.reduce(0) { $0 + ($1.costUSD ?? 0) }
        let changedCost = actual.daily.reduce(0) { $0 + ($1.costUSD ?? 0) }
        #expect(changedCost != originalCost)
        #expect(scans.value == 2)
        _ = try Self.countLocalScans(scans) { try reader.fetch(now: now, calendar: calendar) }
        #expect(scans.value == 2)
    }

    private static func createOversizedAggregateFixture(at url: URL, now: Date) throws {
        try self.createDatabase(at: url)
        let model = String(repeating: "synthetic-", count: 15000)
        let nowMs = Self.ms(now)
        let fiveHoursMs: Int64 = 18_000_000
        for index in 0..<33 {
            try Self.insertMessage(
                databaseURL: url,
                createdMs: nowMs - fiveHoursMs + Int64(index) * fiveHoursMs / 32,
                cost: index == 0 ? 0 : 0.1,
                model: model,
                tokens: ["total": 100, "input": 80, "output": 20])
        }
        for date in ["2026-01-20T12:00:00.000Z", "2026-03-04T12:00:00.000Z"] {
            try Self.insertMessage(databaseURL: url, createdMs: Self.ms(date), cost: 0.1, model: model)
        }
    }

    private static func countLocalScans<T>(_ scans: LockIsolated<Int>, _ body: () throws -> T) rethrows -> T {
        let observer: @Sendable () -> Void = { scans.setValue(scans.value + 1) }
        return try OpenCodeGoLocalUsageReader.$scanObserverForTesting.withValue(observer) { try body() }
    }

    private static func expectSameLocalSnapshot(
        _ actual: OpenCodeGoUsageSnapshot,
        _ expected: OpenCodeGoUsageSnapshot)
    {
        #expect(actual.rollingUsagePercent == expected.rollingUsagePercent)
        #expect(actual.weeklyUsagePercent == expected.weeklyUsagePercent)
        #expect(actual.monthlyUsagePercent == expected.monthlyUsagePercent)
        #expect(actual.rollingResetInSec == expected.rollingResetInSec)
        #expect(actual.weeklyResetInSec == expected.weeklyResetInSec)
        #expect(actual.monthlyResetInSec == expected.monthlyResetInSec)
        #expect(actual.updatedAt == expected.updatedAt)
        let sameDailyEntries = actual.daily == expected.daily
        #expect(sameDailyEntries)
    }
}

extension OpenCodeGoLocalUsageReaderTests {
    @Test
    func `literal nonbillable root types skip JSON parsing and other shapes retain accounting`() throws {
        var db: OpaquePointer?
        try #require(sqlite3_open(":memory:", &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try Self.exec(db: db, sql: """
        CREATE TABLE message(id TEXT PRIMARY KEY, data TEXT, time_created INTEGER);
        CREATE TABLE part(id TEXT PRIMARY KEY, message_id TEXT, data TEXT, time_created INTEGER);
        """)
        let fixtures: [(json: String, expected: Double, skipsJSON: Bool)] = [
            (#"{"type":"tool","state":{"output":"synthetic"}}"#, 1, true),
            (#"{"type":"text","text":"synthetic","cost":9}"#, 1, true),
            (#"{"type":"tool","type":"step-finish","cost":9}"#, 1, true),
            (#"{"type":"tool","\u0074ype":"step-finish","cost":9}"#, 1, true),
            (#"{"type":"tool","state":{"type":"step-finish","cost":9}}"#, 1, true),
            (#"{"type":"tool","state":"#, 1, true),
            (#"{"type":"step-finish","type":"tool","cost":4}"#, 4, false),
            (#"{"\u0074ype":"step-finish","cost":5}"#, 5, false),
            (#"{"cost":6,"type":"step-finish"}"#, 6, false),
            (#"{ "type" : "step-finish", "cost" : 7 }"#, 7, false),
            (#"{"type":"step-\u0066inish","cost":8}"#, 8, false),
            (#"{"type":"step-finish","cost":0}"#, 0, false),
            (#"{"type":"step-finish","cost":"#, 1, false),
        ]
        var insertion: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO part VALUES(?, ?, ?, 1772798399000)",
            -1,
            &insertion,
            nil) == SQLITE_OK)
        defer { sqlite3_finalize(insertion) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, fixture) in fixtures.enumerated() {
            try Self.exec(db: db, sql: """
            INSERT INTO message VALUES('\(index)',
            '{"role":"assistant","providerID":"opencode-go","cost":1}',1772798399000)
            """)
            sqlite3_reset(insertion)
            sqlite3_bind_text(insertion, 1, String(index), -1, transient)
            sqlite3_bind_text(insertion, 2, String(index), -1, transient)
            sqlite3_bind_text(insertion, 3, fixture.json, -1, transient)
            try #require(sqlite3_step(insertion) == SQLITE_DONE)
        }
        let probe = try JSONValidityProbe()
        try #require(sqlite3_create_function_v2(
            db,
            "json_valid",
            1,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            Unmanaged.passUnretained(probe).toOpaque(),
            { context, _, arguments in
                guard let context, let pointer = sqlite3_user_data(context), let value = arguments?[0] else { return }
                let probe = Unmanaged<JSONValidityProbe>.fromOpaque(pointer).takeUnretainedValue()
                if let text = sqlite3_value_text(value) {
                    probe.calls[String(cString: text), default: 0] += 1
                }
                sqlite3_reset(probe.statement)
                sqlite3_bind_value(probe.statement, 1, value)
                guard sqlite3_step(probe.statement) == SQLITE_ROW else {
                    sqlite3_result_error(context, "JSON validity probe failed", -1)
                    return
                }
                sqlite3_result_int(context, sqlite3_column_int(probe.statement, 0))
            },
            nil,
            nil,
            nil) == SQLITE_OK)
        defer {
            _ = withExtendedLifetime(probe) {
                sqlite3_create_function_v2(db, "json_valid", 1, SQLITE_UTF8, nil, nil, nil, nil, nil)
            }
        }
        var statement: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            OpenCodeGoLocalUsageReader.messageAndPartUsageSQL,
            -1,
            &statement,
            nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var costs: [String: Double] = [:]
        var rowCount = 0
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            rowCount += 1
            let id = try #require(sqlite3_column_text(statement, 4))
            costs[String(cString: id)] = sqlite3_column_double(statement, 1)
            step = sqlite3_step(statement)
        }
        #expect(step == SQLITE_DONE)
        #expect(costs.count == fixtures.count)
        #expect(rowCount == fixtures.count)
        for (index, fixture) in fixtures.enumerated() {
            #expect(costs[String(index)] == fixture.expected)
            if fixture.skipsJSON {
                #expect(probe.calls[fixture.json, default: 0] == 0)
            } else {
                #expect(probe.calls[fixture.json, default: 0] > 0)
            }
        }
    }

    private final class JSONValidityProbe {
        private var database: OpaquePointer?
        var statement: OpaquePointer?
        var calls: [String: Int] = [:]

        init() throws {
            guard sqlite3_open(":memory:", &self.database) == SQLITE_OK else {
                sqlite3_close(self.database)
                self.database = nil
                throw SQLiteTestError.open
            }
            guard sqlite3_prepare_v2(self.database, "SELECT json_valid(?)", -1, &self.statement, nil) == SQLITE_OK
            else {
                sqlite3_finalize(self.statement)
                self.statement = nil
                sqlite3_close(self.database)
                self.database = nil
                throw SQLiteTestError.prepare
            }
        }

        deinit {
            sqlite3_finalize(self.statement)
            sqlite3_close(self.database)
        }
    }
}

#endif
