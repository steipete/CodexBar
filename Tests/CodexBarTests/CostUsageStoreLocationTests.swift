#if os(macOS)
import Foundation
import SQLite3
import XCTest
@testable import CodexBarCore

final class CostUsageStoreLocationTests: XCTestCase {
    private final class TemporaryHome: FileManager, @unchecked Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        override func urls(for directory: SearchPathDirectory, in domainMask: SearchPathDomainMask) -> [URL] {
            switch directory {
            case .cachesDirectory: [self.root.appendingPathComponent("Caches", isDirectory: true)]
            case .applicationSupportDirectory: [self.root.appendingPathComponent(
                    "Application Support",
                    isDirectory: true)]
            default: []
            }
        }
    }

    func test_importIncludesCommittedWALAndSurvivesCacheLoss() throws {
        let fm = TemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        let cache = location.cacheURL.deletingLastPathComponent()
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try self.withDatabase(location.cacheURL) { db in
            let sql = """
            PRAGMA journal_mode = WAL;
            PRAGMA wal_autocheckpoint = 0;
            CREATE TABLE daily(tokens INTEGER);
            INSERT INTO daily VALUES (42);
            BEGIN;
            INSERT INTO daily VALUES (123);
            """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            XCTAssertTrue(fm.fileExists(atPath: location.cacheURL.path + "-wal"))
            try location.importLegacyStoreIfNeeded()
            XCTAssertEqual(sqlite3_exec(db, "COMMIT", nil, nil, nil), SQLITE_OK)
        }

        // A second open must not overwrite the imported ledger with a later legacy write.
        try location.importLegacyStoreIfNeeded()
        try fm.removeItem(at: cache)
        XCTAssertTrue(fm.fileExists(atPath: location.databaseURL.path))
        try self.withDatabase(location.databaseURL) { db in
            var statement: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT sum(tokens) FROM daily", -1, &statement, nil), SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            XCTAssertEqual(sqlite3_column_int(statement, 0), 42)
        }
    }

    func test_closedWALStoreWithoutSidecarsCanBeImported() throws {
        let fm = TemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        try fm.createDirectory(at: location.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = fm.root.appendingPathComponent("checkpointed.sqlite")
        try self.withDatabase(original) { db in
            let sql = "PRAGMA journal_mode = WAL; CREATE TABLE daily(tokens INTEGER); INSERT INTO daily VALUES (1);"
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
        }
        // macOS can retain empty sidecars after close. Copy only the checkpointed database.
        try fm.copyItem(at: original, to: location.cacheURL)
        XCTAssertFalse(fm.fileExists(atPath: location.cacheURL.path + "-wal"))
        XCTAssertFalse(fm.fileExists(atPath: location.cacheURL.path + "-shm"))
        try location.importLegacyStoreIfNeeded()
        try self.withDatabase(location.databaseURL) { db in
            XCTAssertEqual(sqlite3_exec(db, "SELECT tokens FROM daily", nil, nil, nil), SQLITE_OK)
        }
    }

    func test_invalidLegacyFileDoesNotBlockANewStore() throws {
        let fm = TemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        try fm.createDirectory(at: location.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalid = Data("invalid sqlite file".utf8)
        try invalid.write(to: location.cacheURL)
        try location.importLegacyStoreIfNeeded()
        XCTAssertFalse(fm.fileExists(atPath: location.databaseURL.path))
        XCTAssertEqual(try Data(contentsOf: location.cacheURL), invalid)
    }

    func test_dashboardRootsAndExplicitCustomStorage() {
        let fm = TemporaryHome()
        let root = CostUsageStoreLocation.cacheDirectory(fileManager: fm).deletingLastPathComponent()
        let live = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        XCTAssertEqual(live.databaseURL, CostUsageStoreLocation(cacheRoot: root, fileManager: fm).databaseURL)
        let account = root.appendingPathComponent("cost-usage/accounts/one", isDirectory: true)
        let scoped = CostUsageStoreLocation(cacheRoot: account, fileManager: fm)
        let support = fm.root.appendingPathComponent("Application Support/CodexBar/cost-usage", isDirectory: true)
        XCTAssertEqual(live.databaseURL, support.appendingPathComponent("cost-usage.sqlite"))
        XCTAssertEqual(scoped.databaseURL, support.appendingPathComponent("accounts/one/cost-usage/cost-usage.sqlite"))
        let custom = fm.root.appendingPathComponent("custom", isDirectory: true)
        let location = CostUsageStoreLocation(cacheRoot: custom, fileManager: fm)
        XCTAssertEqual(location.databaseURL, custom.appendingPathComponent("cost-usage/cost-usage.sqlite"))
        XCTAssertEqual(location.cacheURL, location.databaseURL)
    }

    func test_clearRemovesBothStoresAndLeavesUnrelatedDataAlone() throws {
        let fm = TemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        for url in [location.cacheURL, location.databaseURL] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let sibling = location.databaseURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("keep")
        try Data().write(to: sibling)
        XCTAssertTrue(try CostUsageStoreLocation.clear(fileManager: fm))
        try location.importLegacyStoreIfNeeded()
        XCTAssertFalse(fm.fileExists(atPath: location.cacheURL.path))
        XCTAssertFalse(fm.fileExists(atPath: location.databaseURL.path))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
        XCTAssertFalse(try CostUsageStoreLocation.clear(fileManager: fm))
    }

    private func withDatabase(_ url: URL, body: (OpaquePointer) throws -> Void) throws {
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        try body(XCTUnwrap(db))
    }
}
#endif
