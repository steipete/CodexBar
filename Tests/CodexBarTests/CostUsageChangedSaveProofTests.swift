import Foundation
import Testing
@testable import CodexBarCore
#if canImport(Darwin)
import Darwin
#endif

@Suite(.serialized)
struct CostUsageChangedSaveProofTests {
    @Test
    func `idle heap relief preserves active receipts and reloads released rows`() throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        let loaded = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        var cache = try loaded.loadingRows()
        let path = try #require(cache.files.keys.min())
        cache.files[path]?.codexRows?[0].knownCostNanos? += 1
        fixture.store.syncReleaseIdleCodexScan()
        #expect(!fixture.save(cache, load: loaded).catchUpRequired)
        loaded.release()
        fixture.store.syncReleaseIdleCodexScan()
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder
        let reloaded = CostUsageStoreTestHooks.$current.withValue(hooks) {
            fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        }
        defer { reloaded.release() }
        #expect(recorder.snapshot().usageRowDecodeAttempts == 0)
        #expect(try reloaded.loadingRows().files[path]?.codexRows == cache.files[path]?.codexRows)
        let cold = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
            .syncLoadCodexScan(calendar: fixture.calendar)
        defer { cold.release() }
        #expect(reloaded.cache == cold.cache)
    }

    @Test
    func `changed saves reuse rows and match a cold read`() async throws {
        let large = ProcessInfo.processInfo.environment["CODEXBAR_CATCHUP_LARGE_PROOF"] == "1"
        let fixture = try ReadWorkFixture(fileCount: large ? 4096 : 32, rowsPerFile: large ? 160 : 64)
        defer { fixture.remove() }
        var decodes: [Int] = []
        var heapBytes: [UInt64] = []
        for pass in 1...3 {
            let loaded = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
            var cache = try loaded.loadingRows()
            let path = try #require(cache.files.keys.min())
            cache.files[path]?.codexRows?[0].knownCostNanos? += Int64(pass)
            #expect(!fixture.save(cache, load: loaded).catchUpRequired)
            loaded.release()
            let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
            var hooks = CostUsageStoreTestHooks.current
            hooks.readWorkRecorder = recorder
            let warm = CostUsageStoreTestHooks.$current.withValue(hooks) {
                fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
            }
            decodes.append(recorder.snapshot().usageRowDecodeAttempts)
            #expect(try warm.loadingRows().files.values.reduce(0) { $0 + ($1.codexRows?.count ?? 0) } == fixture
                .rowCount)
            let cold = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
                .syncLoadCodexScan(calendar: fixture.calendar)
            let matchesCold = warm.cache == cold.cache
            #expect(matchesCold)
            #expect(warm.cache.days[ReadWorkFixture.day]?[ReadWorkFixture.model] == [
                fixture.rowCount * 10, fixture.rowCount * 2, fixture.rowCount * 3,
            ])
            warm.release()
            cold.release()
            await cold.store.closeConnectionForTesting()
            heapBytes.append(Self.allocatedBytes())
        }
        let released = await fixture.store.releaseScanForChangedSaveProof()
        print("[changed-save] files=\(fixture.fileCount) rows=\(fixture.rowCount) next_load_decodes=\(decodes)")
        print(
            "[changed-save] heap_bytes=\(heapBytes) release_before=\(released.before) release_after=\(released.after)")
        #expect(decodes == [0, 0, 0])
    }

    fileprivate static func allocatedBytes() -> UInt64 {
        #if canImport(Darwin)
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return UInt64(statistics.size_in_use)
        #else
        return 0
        #endif
    }

    @Test
    func `changed saves honor triggered rows and preserve discovery checkpoints`() throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        var seeded = fixture.canonical
        let root = fixture.env.codexSessionsRoot.path
        seeded.codexScanCatchUpPending = true
        seeded.codexSessionDiscovery = .init(
            roots: [root],
            generation: "synthetic-checkpoint",
            directoryStamps: [:],
            directoryPaths: [],
            nextDirectoryIndex: 0,
            filePaths: [],
            nextFileIndex: 0,
            fileStamps: [:],
            headScan: nil,
            filePathBySessionId: [:],
            missingSessionIds: [],
            pendingSessionIds: ["pending"],
            validationDirectoryIndex: 0,
            isComplete: false)
        seeded.codexActiveLookbackState = .init(
            scanSinceKey: ReadWorkFixture.day, rootPaths: [root], pendingFilePaths: [root + "/pending.jsonl"])
        #expect(!fixture.save(seeded).catchUpRequired)
        let writer = try BaselineSQLiteConnection(url: fixture.store.databaseURL)
        try writer.execute("""
        CREATE TRIGGER change_content AFTER UPDATE ON scan_metadata
        BEGIN
            DELETE FROM usage_rows WHERE rowid = (SELECT MIN(rowid) FROM usage_rows);
            DELETE FROM discovery_state;
            DELETE FROM lookback_state;
        END
        """)
        let loaded = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        defer { loaded.release() }
        var cache = try loaded.loadingRows()
        let path = try #require(cache.files.keys.min())
        cache.files[path]?.lastModel = "synthetic-changed-model"
        cache.lastScanUnixMs += 1000
        #expect(!fixture.save(cache, load: loaded).catchUpRequired)
        let warm = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        defer { warm.release() }
        #expect(try warm.loadingRows().files.values.reduce(0) { $0 + ($1.codexRows?.count ?? 0) } == 7)
        let cold = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
            .syncLoadCodexScan(calendar: fixture.calendar)
        defer { cold.release() }
        #expect(warm.cache == cold.cache)
        #expect(warm.cache.codexSessionDiscovery == loaded.cache.codexSessionDiscovery)
        #expect(warm.cache.codexActiveLookbackState == loaded.cache.codexActiveLookbackState)
    }
}

extension CostUsageStore {
    fileprivate func releaseScanForChangedSaveProof() -> (before: UInt64, after: UInt64) {
        let before = CostUsageChangedSaveProofTests.allocatedBytes()
        self.retainedCodexBaseline = nil
        self.retainedCodexScan = nil
        return (before, CostUsageChangedSaveProofTests.allocatedBytes())
    }
}
