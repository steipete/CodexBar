#if os(macOS)
import Foundation
import SQLite3
import Testing
@testable import CodexBarCore

final class CostUsageTemporaryHome: FileManager, @unchecked Sendable {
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

struct CostUsageStoreLocationTests {
    @Test
    func `a directory blocking first import survives and the same store retries`() async throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        let legacy = CostUsageStore(cacheRoot: location.cacheRoot, home: "fixture")
        var metadata = CostUsageStoreMetadata.empty
        metadata.lastScanUnixMs = 123
        try #require(await legacy.setMetadata(metadata))
        try fm.createDirectory(at: location.databaseURL, withIntermediateDirectories: true)
        let marker = location.databaseURL.appendingPathComponent("keep")
        try Data().write(to: marker)

        let store = CostUsageStore(location: location, home: "fixture")
        #expect(await store.fetchMetadata() == .empty)
        #expect(await store.rebuildCount == 0)
        try #require(fm.fileExists(atPath: marker.path))
        try fm.removeItem(at: location.databaseURL)
        #expect(await store.fetchMetadata() == metadata)
    }

    @Test
    func `import includes committed WAL writes and survives cache loss`() throws {
        let fm = CostUsageTemporaryHome()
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
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
            #expect(fm.fileExists(atPath: location.cacheURL.path + "-wal"))
            try location.importLegacyStoreIfNeeded()
            for suffix in ["", "-wal", "-shm"] {
                #expect(!fm.fileExists(atPath: location.cacheURL.path + suffix))
            }
        }

        // An older version can recreate the cache after migration. A second open must leave both stores alone.
        try self.withDatabase(location.cacheURL) { db in
            let sql = "CREATE TABLE daily(tokens INTEGER); INSERT INTO daily VALUES (123);"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        try location.importLegacyStoreIfNeeded()
        #expect(fm.fileExists(atPath: location.cacheURL.path))
        try fm.removeItem(at: cache)
        #expect(fm.fileExists(atPath: location.databaseURL.path))
        try self.withDatabase(location.databaseURL) { db in
            var statement: OpaquePointer?
            try #require(sqlite3_prepare_v2(db, "SELECT sum(tokens) FROM daily", -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            try #require(sqlite3_step(statement) == SQLITE_ROW)
            try #require(sqlite3_column_int(statement, 0) == 42)
        }
    }

    @Test(arguments: [false, true])
    func `checkpointed WAL stores import without sidecars`(linked: Bool) throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        try fm.createDirectory(at: location.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = fm.root.appendingPathComponent("checkpointed.sqlite")
        try self.withDatabase(original) { db in
            let sql = "PRAGMA journal_mode = WAL; CREATE TABLE daily(tokens INTEGER); INSERT INTO daily VALUES (1);"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
            try #require(sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK)
        }
        // macOS can retain empty sidecars after close. Copy only the checkpointed database.
        let checkpoint = linked ? fm.root.appendingPathComponent("linked.sqlite") : location.cacheURL
        if linked {
            try fm.createSymbolicLink(at: location.cacheURL, withDestinationURL: checkpoint)
            #expect(throws: CocoaError.self) { try location.importLegacyStoreIfNeeded() }
            #expect(!fm.fileExists(atPath: location.databaseURL.path))
        }
        try fm.copyItem(at: original, to: checkpoint)
        #expect(!fm.fileExists(atPath: location.cacheURL.path + "-wal"))
        #expect(!fm.fileExists(atPath: location.cacheURL.path + "-shm"))
        try location.importLegacyStoreIfNeeded()
        try #require(fm.fileExists(atPath: location.databaseURL.path))
        #expect(try CostUsageStoreLocation.fileType(at: location.cacheURL) == nil)
        if linked {
            #expect(try Data(contentsOf: checkpoint) == Data(contentsOf: original))
        }
        try self.withDatabase(location.databaseURL) { db in
            try #require(sqlite3_exec(db, "SELECT tokens FROM daily", nil, nil, nil) == SQLITE_OK)
        }
        if linked {
            #expect(try CostUsageStoreLocation.clear(fileManager: fm))
            #expect(!fm.fileExists(atPath: location.cacheURL.path))
            #expect(fm.fileExists(atPath: checkpoint.path))
        }
    }

    @Test(arguments: [false, true])
    func `a concurrent first open permits cleanup only for a regular destination`(linked: Bool) throws {
        final class ConcurrentPublisher: FileManager, @unchecked Sendable {
            let linked: Bool

            init(linked: Bool) {
                self.linked = linked
            }

            override func linkItem(at srcURL: URL, to dstURL: URL) throws {
                if self.linked {
                    try self.createSymbolicLink(at: dstURL, withDestinationURL: srcURL)
                } else {
                    try self.copyItem(at: srcURL, to: dstURL)
                }
                try super.linkItem(at: srcURL, to: dstURL)
            }
        }
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let account = CostUsageStoreLocation.cacheDirectory(fileManager: fm).appendingPathComponent("accounts/one")
        let location = CostUsageStoreLocation(cacheRoot: account, fileManager: fm)
        try fm.createDirectory(at: location.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.withDatabase(location.cacheURL) { db in
            try #require(sqlite3_exec(db, "CREATE TABLE daily(tokens INTEGER)", nil, nil, nil) == SQLITE_OK)
        }
        // An unexpected directory must survive a failed sidecar unlink without failing the import.
        let sidecar = URL(fileURLWithPath: location.cacheURL.path + "-shm")
        try fm.createDirectory(at: sidecar, withIntermediateDirectories: false)
        try location.importLegacyStoreIfNeeded(fileManager: ConcurrentPublisher(linked: linked))
        #expect(fm.fileExists(atPath: location.cacheURL.path) == linked)
        #expect(try CostUsageStoreLocation.fileType(at: sidecar) == .typeDirectory)
        #expect(try CostUsageStoreLocation
            .fileType(at: location.databaseURL) == (linked ? .typeSymbolicLink : .typeRegular))
    }

    @Test
    func `an import that does not fit on the disk leaves the legacy store for a later open`() throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        let support = location.databaseURL.deletingLastPathComponent()
        try fm.createDirectory(at: location.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try self.withDatabase(location.cacheURL) { db in
            let sql = "CREATE TABLE daily(tokens INTEGER); INSERT INTO daily VALUES (42);"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let size = try #require(try fm.attributesOfItem(atPath: location.cacheURL.path)[.size] as? Int64)
        let tooSmall = size + CostUsageStoreLocation.importHeadroomBytes - 1

        #expect(throws: CocoaError.self) {
            try location.importLegacyStoreIfNeeded(fileManager: fm, availableCapacity: { _ in tooSmall })
        }
        #expect(!fm.fileExists(atPath: location.databaseURL.path))
        #expect(fm.fileExists(atPath: location.cacheURL.path))
        #expect(try fm.contentsOfDirectory(atPath: support.path).isEmpty)

        try location.importLegacyStoreIfNeeded(fileManager: fm, availableCapacity: { _ in tooSmall + 1 })
        #expect(fm.fileExists(atPath: location.databaseURL.path))
        #expect(!fm.fileExists(atPath: location.cacheURL.path))
    }

    @Test
    func `staging folders of an import that died are removed on a later open`() throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        let support = location.databaseURL.deletingLastPathComponent()
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try Data().write(to: location.databaseURL)
        func staging(_ name: String, age: TimeInterval) throws -> URL {
            let folder = support.appendingPathComponent(CostUsageStoreLocation.importPrefix + name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let snapshot = folder.appendingPathComponent("cost-usage.sqlite")
            try Data(count: 16).write(to: snapshot)
            let date = Date(timeIntervalSinceNow: -age)
            for url in [snapshot, folder] {
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            }
            return folder
        }
        let abandoned = try staging("abandoned", age: CostUsageStoreLocation.abandonedImportAge + 60)
        // Another process can still be writing this one.
        let running = try staging("running", age: 1)
        let unrelated = support.appendingPathComponent(".import-note")
        try Data().write(to: unrelated)
        try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: unrelated.path)

        try location.importLegacyStoreIfNeeded(fileManager: fm)
        #expect(!fm.fileExists(atPath: abandoned.path))
        #expect(fm.fileExists(atPath: running.path))
        #expect(fm.fileExists(atPath: unrelated.path))
        #expect(fm.fileExists(atPath: location.databaseURL.path))
    }

    @Test
    func `invalid legacy files do not block a new store`() throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        try fm.createDirectory(at: location.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalid = Data("invalid sqlite file".utf8)
        try invalid.write(to: location.cacheURL)
        try location.importLegacyStoreIfNeeded()
        #expect(!fm.fileExists(atPath: location.databaseURL.path))
        #expect(try Data(contentsOf: location.cacheURL) == invalid)
    }

    @Test
    func `a legacy directory is neither imported nor removed`() throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        try fm.createDirectory(at: location.cacheURL, withIntermediateDirectories: true)
        let sibling = location.cacheURL.appendingPathComponent("keep")
        try Data().write(to: sibling)
        try location.importLegacyStoreIfNeeded()
        #expect(!fm.fileExists(atPath: location.databaseURL.path))
        #expect(fm.fileExists(atPath: sibling.path))
    }

    @Test
    func `dashboard and custom roots keep distinct pricing and ledger paths`() {
        let fm = CostUsageTemporaryHome()
        let root = CostUsageStoreLocation.cacheDirectory(fileManager: fm).deletingLastPathComponent()
        let live = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        #expect(live.databaseURL == CostUsageStoreLocation(cacheRoot: root, fileManager: fm).databaseURL)
        let account = root.appendingPathComponent("cost-usage/accounts/one", isDirectory: true)
        let scoped = CostUsageStoreLocation(cacheRoot: account, fileManager: fm)
        let support = fm.root.appendingPathComponent("Application Support/CodexBar/cost-usage", isDirectory: true)
        #expect(live.cacheRoot == root)
        #expect(scoped.cacheRoot == account)
        #expect(live.databaseURL == support.appendingPathComponent("cost-usage.sqlite"))
        #expect(scoped.databaseURL == support.appendingPathComponent("accounts/one/cost-usage/cost-usage.sqlite"))
        let custom = fm.root.appendingPathComponent("custom", isDirectory: true)
        let location = CostUsageStoreLocation(cacheRoot: custom, fileManager: fm)
        #expect(location.databaseURL == custom.appendingPathComponent("cost-usage/cost-usage.sqlite"))
        #expect(location.cacheURL == location.databaseURL)
    }

    @Test
    func `clearing removes both stores and leaves unrelated files alone`() throws {
        let fm = CostUsageTemporaryHome()
        defer { try? fm.removeItem(at: fm.root) }
        let location = CostUsageStoreLocation(cacheRoot: nil, fileManager: fm)
        for url in [location.cacheURL, location.databaseURL] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let sibling = location.databaseURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("keep")
        try Data().write(to: sibling)
        #expect(try CostUsageStoreLocation.clear(fileManager: fm))
        try location.importLegacyStoreIfNeeded()
        #expect(!fm.fileExists(atPath: location.cacheURL.path))
        #expect(!fm.fileExists(atPath: location.databaseURL.path))
        #expect(fm.fileExists(atPath: sibling.path))
        #expect(try !CostUsageStoreLocation.clear(fileManager: fm))
    }

    private func withDatabase(_ url: URL, body: (OpaquePointer) throws -> Void) throws {
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        try body(#require(db))
    }
}
#endif
