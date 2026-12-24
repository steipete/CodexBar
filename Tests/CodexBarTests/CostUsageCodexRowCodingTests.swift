import Foundation
import Testing
@testable import CodexBarCore

extension CostUsageScanner.CodexUsageRow {
    /// Reads one stored row on its own.
    init(payload: Data) throws {
        self = try payload.withUnsafeBytes {
            var strings = Strings()
            return try Self(payload: $0, decoder: JSONDecoder(), strings: &strings)
        }
    }
}

struct CostUsageCodexRowCodingTests {
    private typealias Row = CostUsageScanner.CodexUsageRow

    private static let full = Row(
        day: "2026-08-01",
        model: "gpt-6.2-sol",
        rawModel: "openai/gpt-6.2-sol-with-a-long-suffix",
        turnID: "0198f0a4-5d1c-7c3a-9a51-2f3f8f1f7a11",
        eventIndex: 41,
        timestampUnixMs: 1_785_585_600_123,
        input: 1_234_567,
        cached: 1_200_000,
        output: 9876,
        reasoning: 1234,
        knownCostNanos: -5,
        unpricedTokens: 7,
        pricingModel: "gpt-6.2-sol",
        pricingMode: "priority",
        responseID: "abcdefghijklmno",
        requestMirrorKeys: ["ABCDEFGHIJKLMNO", "é\u{0}"])
    private static let sparse = Row(
        day: "", model: "m", turnID: nil, eventIndex: nil, input: 0, cached: -1, output: .max, requestMirrorKeys: [])

    @Test
    func `packed rows keep every field and are smaller than JSON`() throws {
        for row in [Self.full, Self.sparse] {
            let payload = row.packedPayload
            #expect(try Row(payload: payload) == row)
            #expect(try payload.count * 2 < JSONEncoder().encode(row).count)
        }
        #expect(Self.sparse.requestMirrorKeys?.isEmpty == true)
    }

    @Test
    func `rows read in a row keep their own strings`() throws {
        var next = Self.full
        next.turnID = "0198f0a4-5d1c-7c3a-9a51-2f3f8f1f7a12"
        next.pricingModel = nil
        var composed = Self.sparse
        composed.pricingModel = "\u{E9}-a-model-name-that-is-not-stored-inline"
        var decomposed = Self.sparse
        decomposed.pricingModel = "e\u{301}-a-model-name-that-is-not-stored-inline"
        var strings = Row.Strings()
        for row in [Self.full, Self.full, next, Self.sparse, Self.full, composed, decomposed, composed] {
            let read = try row.packedPayload.withUnsafeBytes {
                try Row(payload: $0, decoder: JSONDecoder(), strings: &strings)
            }
            #expect(read == row)
            #expect(read.pricingModel.map { Array($0.utf8) } == row.pricingModel.map { Array($0.utf8) })
        }
    }

    @Test
    func `a report leaves out the mirror keys only`() {
        var strings = Row.Strings(includesMirrorKeys: false)
        var expected = Self.full
        expected.requestMirrorKeys = nil
        let payload = Self.full.packedPayload
        for length in 0...payload.count {
            let row = payload.prefix(length).withUnsafeBytes {
                try? Row(payload: $0, decoder: JSONDecoder(), strings: &strings)
            }
            #expect(row == (length == payload.count ? expected : nil))
        }
    }

    @Test
    func `rows written as JSON stay readable with compact identities`() throws {
        var old = Self.full
        old.responseID = "resp_" + String(repeating: "a", count: 48)
        old.requestMirrorKeys = [String(repeating: "b", count: 64)]
        let row = try Row(payload: JSONEncoder().encode(old))
        #expect(row.responseID == CostUsageIdentity.compact(old.responseID ?? ""))
        #expect(row.requestMirrorKeys == old.requestMirrorKeys?.map(CostUsageIdentity.compact))
        #expect(row.turnID == old.turnID && row.input == old.input)
    }

    @Test
    func `damaged rows are rejected`() {
        let payload = Self.full.packedPayload
        for length in 0..<payload.count {
            #expect(throws: (any Error).self) { try Row(payload: payload.prefix(length)) }
        }
        #expect(throws: (any Error).self) { try Row(payload: payload + [0]) }
        #expect(throws: (any Error).self) { try Row(payload: Data([0])) }
    }

    @Test
    func `a save converts sessions from earlier versions once`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 3, rowsPerFile: 4)
        defer { fixture.remove() }
        let path = try #require(fixture.canonical.files.keys.min())
        let writer = try BaselineSQLiteConnection(url: fixture.store.databaseURL)
        // One session as 0.88.1 wrote it.
        for (index, row) in try #require(fixture.canonical.files[path]?.codexRows).enumerated() {
            let json = try JSONEncoder().encode(row).map { String(format: "%02X", $0) }.joined()
            try writer.execute("""
            UPDATE usage_rows SET payload = X'\(json)' WHERE row_index = \(index)
            AND file_id = (SELECT id FROM files WHERE path = '\(path)')
            """)
        }
        #expect(await fixture.store.outdatedPathsForTesting() == [path])
        let snapshots = await fixture.store.fetchTokenSnapshots(path: path)
        #expect(!snapshots.isEmpty)

        let loaded = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        #expect(try Self.rows(loaded.loadingRows()) == Self.rows(fixture.canonical))
        let saved = fixture.store.syncSaveCodexCache(
            loaded.cache,
            calendar: fixture.calendar,
            requestedScanWindow: (sinceKey: fixture.range.scanSinceKey, untilKey: fixture.range.scanUntilKey),
            unloadedTokenSnapshotPaths: loaded.unloadedTokenSnapshotPaths,
            skipIdenticalContent: true,
            receipt: loaded.receipt)
        #expect(!saved.catchUpRequired)
        #expect(await fixture.store.outdatedPathsForTesting() == [])
        #expect(await fixture.store.fetchTokenSnapshots(path: path) == snapshots)
        let payloads = await fixture.store.fetchUsageRows(path: path).map(\.payload)
        #expect(payloads == fixture.canonical.files[path]?.codexRows?.map(\.packedPayload))

        fixture.store.syncReleaseIdleCodexScan()
        let converted = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
        defer { converted.release() }
        #expect(try Self.rows(converted.loadingRows()) == Self.rows(fixture.canonical))
    }

    private static func rows(_ cache: CostUsageCache) -> [String: [CostUsageScanner.CodexUsageRow]?] {
        cache.files.mapValues(\.codexRows)
    }

    @Test
    func `request ledgers with full identities count as outdated`() {
        let full = "resp_" + String(repeating: "a", count: 48)
        let short = (0..<40).map { "id-\($0)" }
        let changes: [(inout CostUsageScanner.CodexRequestLedgerState) -> Void] = [
            { $0.responseIDs.insert(full) },
            { $0.legacyRowIndices[full] = 1 },
            { $0.mirroredResponses?[full] = "id-1" },
            { $0.mirroredResponses?["id-1"] = full },
            { $0.pendingLedgerMirrors = [full] },
            { $0.pendingLegacyMirrors = [full] },
            { $0.pendingLedgerResponseID = full },
            { $0.pendingLedgerPricingResponseID = full },
        ]
        for change in changes {
            var state = CostUsageScanner.CodexRequestLedgerState()
            state.responseIDs = Set(short)
            state.legacyRowIndices = Dictionary(uniqueKeysWithValues: short.map { ($0, 0) })
            state.mirroredResponses = Dictionary(uniqueKeysWithValues: short.map { ($0, $0) })
            #expect(!state.storesFullIdentities)
            // One long identity among many short ones is enough.
            change(&state)
            #expect(state.storesFullIdentities)
            #expect(!state.compactingIdentities().storesFullIdentities)
        }
    }
}

extension CostUsageStore {
    fileprivate func outdatedPathsForTesting() -> Set<String>? {
        self.readCodexBaseline()?.outdatedPaths
    }
}
