import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct CostUsageClaudeReportWireTests {
    /// The former whole-array envelope is the byte/schema oracle.
    private struct LegacyEnvelope: Codable {
        var version = CostUsageClaudeReportMemo.persistedVersion
        var reportSemanticsVersion = CostUsageClaudeReportMemo.reportSemanticsVersion
        var sourceInventory: [String: CostUsageClaudeFileStamp] = [:]
        var reportKey: CostUsageClaudeReportMemoKey
        var report: CostUsageDailyReport
        var hourly: [CostUsageCodexPreviousReport.HourlyEntry]?
        var quotaSlices: [CostUsageCodexPreviousReport.QuotaSlice]?
        var hasWindowScopedRows: Bool? = true
    }

    @Test(arguments: [0, 1, 4096])
    func `small memo bytes and decoded values match the whole-array envelope`(count: Int) throws {
        let fixture = try Fixture(count: count)
        defer { fixture.cleanup() }
        let expected = try fixture.encoded()
        let work = CostUsageScanner.ClaudeScanWorkRecorder()
        CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
            fixture.store()
        }
        #expect(work.snapshot().largestQuotaEncodingBatch == min(count, 4096))
        let manifest = try #require(JSONSerialization
            .jsonObject(with: Data(contentsOf: fixture.memoURL)) as? [String: Any])
        let encoded = try #require(manifest["header"] as? String)
        #expect(Data(base64Encoded: encoded) == expected)
        let loaded = try #require(fixture.load())
        #expect(loaded.reportKey == fixture.envelope.reportKey)
        #expect(loaded.sourceInventory == fixture.envelope.sourceInventory)
        #expect(loaded.hasWindowScopedRows)
        #expect(loaded.report.data == fixture.envelope.report.data)
        #expect(loaded.report.summary == fixture.envelope.report.summary)
        #expect(loaded.report.hourly == fixture.envelope.hourly?.map(\.hourlyValue))
        #expect(loaded.report.quotaSlices == fixture.envelope.quotaSlices?.map(\.timedValue))
        let stamp = CostUsageClaudeFileStamp.read(at: fixture.memoURL)
        fixture.store(report: loaded.report)
        #expect(CostUsageClaudeFileStamp.read(at: fixture.memoURL) == stamp)
    }

    @Test(arguments: ["missing", "null", "empty", "legacy-flags", "extreme-values"])
    func `legacy optional arrays and flags preserve defaults`(variant: String) throws {
        let fixture = try Fixture(count: 8)
        defer { fixture.cleanup() }
        var object = try #require(JSONSerialization.jsonObject(with: fixture.encoded()) as? [String: Any])
        switch variant {
        case "missing":
            object.removeValue(forKey: "quotaSlices")
            object.removeValue(forKey: "hourly")
            object.removeValue(forKey: "hasWindowScopedRows")
        case "null":
            object["quotaSlices"] = NSNull()
            object["hourly"] = NSNull()
            object["hasWindowScopedRows"] = NSNull()
        case "empty": object["quotaSlices"] = []
        case "legacy-flags":
            object["quotaSlices"] = [
                ["timestampUnixMs": 0, "totalTokens": 7, "costUSD": 0.25],
                ["timestampUnixMs": 1],
                ["timestampUnixMs": 2, "totalTokens": -1, "costUSD": -1],
                ["timestampUnixMs": 3, "tokensAreComplete": true, "costIsComplete": true],
            ]
        default:
            object["quotaSlices"] = [
                ["timestampUnixMs": Int64.max, "totalTokens": Int.max, "costUSD": Double.greatestFiniteMagnitude],
                ["timestampUnixMs": Int64.min, "totalTokens": Int.min, "costUSD": -0.0],
            ]
        }
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let oracle = try JSONDecoder().decode(LegacyEnvelope.self, from: bytes)
        try bytes.write(to: fixture.memoURL, options: .atomic)
        let loaded = try #require(fixture.load())
        #expect(loaded.report.quotaSlices == (oracle.quotaSlices ?? []).map(\.timedValue))
        #expect(loaded.report.hourly == (oracle.hourly ?? []).map(\.hourlyValue))
        #expect(loaded.hasWindowScopedRows == (oracle.hasWindowScopedRows == true))
    }

    @Test(arguments: ["null-entry", "missing-time", "overflow-time", "overflow-tokens", "bad-flag", "not-array"])
    func `malformed timed entries reject the entire envelope`(variant: String) throws {
        let fixture = try Fixture(count: 1)
        defer { fixture.cleanup() }
        var object = try #require(JSONSerialization.jsonObject(with: fixture.encoded()) as? [String: Any])
        switch variant {
        case "null-entry": object["quotaSlices"] = [NSNull()]
        case "missing-time": object["quotaSlices"] = [["totalTokens": 1]]
        case "overflow-time": object["quotaSlices"] = [["timestampUnixMs": UInt64.max]]
        case "overflow-tokens": object["quotaSlices"] = [["timestampUnixMs": 0, "totalTokens": UInt64.max]]
        case "bad-flag": object["quotaSlices"] = [["timestampUnixMs": 0, "tokensAreComplete": "true"]]
        default: object["quotaSlices"] = ["timestampUnixMs": 0]
        }
        let bytes = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(LegacyEnvelope.self, from: bytes) }
        try bytes.write(to: fixture.memoURL, options: .atomic)
        #expect(fixture.load() == nil)
    }

    @Test
    func `retained report survives migration and atomic replacement`() throws {
        let fixture = try Fixture(count: 4096)
        defer { fixture.cleanup() }
        try fixture.encoded().write(to: fixture.memoURL, options: .atomic)
        let memo = CostUsageClaudeReportMemo()
        let loaded = try #require(memo.entry(provider: .claude, canonicalCachePath: fixture.cacheURL.path))
        let stamp = CostUsageClaudeFileStamp.read(at: fixture.memoURL)
        fixture.store(report: loaded.report)
        #expect(CostUsageClaudeFileStamp.read(at: fixture.memoURL) != stamp)
        let migrated = CostUsageClaudeFileStamp.read(at: fixture.memoURL)
        fixture.store(report: loaded.report)
        #expect(CostUsageClaudeFileStamp.read(at: fixture.memoURL) == migrated)
        try Data("invalid".utf8).write(to: fixture.memoURL, options: .atomic)
        #expect(loaded.report.quotaSlices == fixture.envelope.quotaSlices?.map(\.timedValue))
        #expect(memo.entry(provider: .claude, canonicalCachePath: fixture.cacheURL.path)?.report.quotaSlices
            == loaded.report.quotaSlices)
        #expect(fixture.load() == nil)
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func `unencodable timed entries leave the existing memo untouched`(cost: Double) throws {
        let fixture = try Fixture(count: 1)
        defer { fixture.cleanup() }
        fixture.store()
        let bytes = try Data(contentsOf: fixture.memoURL)
        let stamp = CostUsageClaudeFileStamp.read(at: fixture.memoURL)
        let slice = CostUsageTimedEntry(timestamp: Date(timeIntervalSince1970: 0), totalTokens: 1, costUSD: cost)
        var oracle = fixture.envelope
        oracle.report = CostUsageDailyReport(data: [], summary: nil, quotaSlices: [slice])
        oracle.quotaSlices = [CostUsageCodexPreviousReport.QuotaSlice(slice)]
        #expect(throws: EncodingError.self) { try JSONEncoder().encode(oracle) }
        fixture.store(report: oracle.report)
        #expect(try Data(contentsOf: fixture.memoURL) == bytes)
        #expect(CostUsageClaudeFileStamp.read(at: fixture.memoURL) == stamp)
    }

    @Test
    func `large persisted reports reopen without decoding one JSON object per quota event`() throws {
        let fixture = try Fixture(count: 12000)
        defer { fixture.cleanup() }
        try fixture.encoded().write(to: fixture.memoURL, options: .atomic)
        let legacy = try #require(fixture.load())
        fixture.store(report: legacy.report)
        CostUsageClaudeFragments.shared.evict(at: fixture.memoURL)
        let counter = WireCounter()
        let observer: @Sendable (Int) -> Void = { counter.record($0) }
        let reopened = try CostUsageClaudeReportMemo.$observeWireEntriesForTesting.withValue(observer) {
            try #require(fixture.load())
        }
        #expect(reopened.report.quotaSlices == legacy.report.quotaSlices)
        let snapshot = CostUsageFetcher.tokenSnapshot(from: reopened.report, now: Date())
        guard case let .packed(block) = snapshot.quotaEvents else {
            Issue.record("Expected the reopened snapshot to retain packed quota events")
            return
        }
        #expect(block.eventsV1.count == 12000 * 25)
        #expect(snapshot.quotaSlices == fixture.envelope.report.quotaSlices)
        #expect(counter.snapshot()[0] == 0)

        var envelope = try claudeMemoObjectForTesting(at: fixture.memoURL)
        var packed = try #require(envelope["quotaSlices"] as? [String: Any])
        packed["checksum"] = Data(repeating: 0, count: 32).base64EncodedString()
        envelope["quotaSlices"] = packed
        try JSONSerialization.data(withJSONObject: envelope).write(to: fixture.memoURL, options: .atomic)
        #expect(fixture.load() == nil)
    }

    @Test
    func `wire conversion materializes at most one entry at a time`() throws {
        let fixture = try Fixture(count: 4096)
        defer { fixture.cleanup() }
        let counter = WireCounter()
        let observer: @Sendable (Int) -> Void = { counter.record($0) }
        try CostUsageClaudeReportMemo.$observeWireEntriesForTesting.withValue(observer) {
            fixture.store()
            #expect(counter.snapshot() == [4096, 1, 4096])
            counter.reset()
            CostUsageClaudeFragments.shared.evict(at: fixture.memoURL)
            let loaded = try #require(fixture.load())
            #expect(loaded.report.quotaSlices.count == 4096)
            #expect(counter.snapshot() == [4096, 1, 4096])
        }
    }

    @Test
    func `stale or corrupt refresh metadata cannot override a replaced report`() throws {
        let fixture = try Fixture(count: 8)
        defer { fixture.cleanup() }
        let memo = CostUsageClaudeReportMemo()
        func store(_ key: CostUsageClaudeReportMemoKey, report: CostUsageDailyReport) {
            memo.store(
                provider: .claude,
                canonicalCachePath: fixture.cacheURL.path,
                sourceInventory: [:],
                reportKey: key,
                report: report,
                hasWindowScopedRows: true)
        }
        var key = fixture.envelope.reportKey
        store(key, report: fixture.envelope.report)
        key.cacheArtifactStamp = CostUsageClaudeFileStamp(
            fileID: "first", size: 1, modifiedSeconds: 1, modifiedNanoseconds: 0)
        store(key, report: fixture.envelope.report)
        let metadataURL = fixture.memoURL.appendingPathExtension("metadata")
        let staleMetadata = try Data(contentsOf: metadataURL)
        key.cacheArtifactStamp = CostUsageClaudeFileStamp(
            fileID: "second", size: 2, modifiedSeconds: 2, modifiedNanoseconds: 0)
        let replacement = CostUsageDailyReport(data: [], summary: nil, quotaSlices: [
            CostUsageTimedEntry(timestamp: Date(timeIntervalSince1970: 0), totalTokens: 999, costUSD: 1),
        ])
        store(key, report: replacement)
        try staleMetadata.write(to: metadataURL, options: .atomic)
        #expect(fixture.load()?.reportKey == key)
        #expect(fixture.load()?.report.quotaSlices == replacement.quotaSlices)
        try Data("invalid".utf8).write(to: metadataURL, options: .atomic)
        #expect(fixture.load()?.reportKey == key)
        #expect(fixture.load()?.report.quotaSlices == replacement.quotaSlices)
    }

    @Test
    func `progress only refreshes persist small metadata without reencoding report contents`() throws {
        let fixture = try CostUsageClaudeWriteAmplificationTests.Fixture(rowCount: 24000)
        defer { fixture.env.cleanup() }
        let source = fixture.env.claudeProjectsRoot.appendingPathComponent("session.jsonl")
        func append(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: source)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }
        for (index, context) in [CostUsageReportContext.regular, .spendDashboard].enumerated() {
            let initial = try fixture.load(context: context, includeBreakdowns: true)
            let memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(cacheFileURL: fixture.cacheURL(context: context))
            let bytes = try Data(contentsOf: memoURL)
            let work = ReportWorkCounter()
            let observeHeader: @Sendable (Data) -> Data = { work.header($0) }
            let observeWrites: @Sendable (Int) -> Void = { work.write($0) }
            try CostUsageClaudeFragments.$encodedHeaderStorageForTesting.withValue(observeHeader) {
                try CostUsageClaudeArtifactWriter.$observeWrittenBytesForTesting.withValue(observeWrites) {
                    for cycle in 1...3 {
                        try append("{\"type\":\"progress\"}\n")
                        let report = try fixture.load(context: context, cycle: cycle, includeBreakdowns: true)
                        #expect(report.data == initial.data)
                        #expect(report.hourly == initial.hourly)
                        #expect(report.quotaSlices == initial.quotaSlices)
                        #expect(try Data(contentsOf: memoURL) == bytes)
                    }
                }
            }
            print("[claude-memo-progress] context=\(context) rows=24000 memoBytes=\(bytes.count) " +
                "refreshes=3 headerEncodes=\(work.snapshot().encodes) " +
                "encodedBytes=\(work.snapshot().encodedBytes) writtenBytes=\(work.snapshot().writtenBytes)")
            #expect(work.snapshot().encodes == 0)
            #expect(work.snapshot().writtenBytes == 0)
            let warm = try #require(CostUsageClaudeReportMemo.shared.entry(
                provider: .claude,
                canonicalCachePath: fixture.cacheURL(context: context)
                    .standardizedFileURL.resolvingSymlinksInPath().path))
            let fingerprintBytes = try #require(warm.contentFingerprint).count
            let metadataBytes = try Data(contentsOf: memoURL.appendingPathExtension("metadata")).count
            print("[claude-memo-metadata] context=\(context) fingerprintBytes=\(fingerprintBytes) " +
                "manifestBytes=\(metadataBytes)")
            #expect(fingerprintBytes < bytes.count / 10)
            #expect(metadataBytes < bytes.count / 10)
            #expect(CostUsageClaudeFragments.shared.retainedDecodedHeaderCountForTesting == index + 1)
            try append(fixture.event(index: 24001 + index))
            let changed = try fixture.load(context: context, cycle: 4, includeBreakdowns: true)
            #expect(changed.summary?.totalInputTokens == (initial.summary?.totalInputTokens ?? 0) + 10)
            CostUsageScanner.evictClaudeReportMemoForTesting(
                provider: .claude, cacheRoot: fixture.env.cacheRoot, reportContext: context)
            let coldWork = CostUsageScanner.ClaudeScanWorkRecorder()
            let cold = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(coldWork) {
                try fixture.load(context: context, cycle: 5, includeBreakdowns: true)
            }
            #expect(cold.data == changed.data)
            #expect(cold.quotaSlices == changed.quotaSlices)
            #expect(coldWork.snapshot().transcriptParses == 0)
        }
    }

    private final class ReportWorkCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var isReport = false
        private var encodes = 0
        private var encodedBytes = 0
        private var writtenBytes = 0

        func header(_ data: Data) -> Data {
            self.lock.withLock {
                self.isReport = data.range(of: Data("\"reportSemanticsVersion\":".utf8)) != nil
                if self.isReport {
                    self.encodes += 1
                    self.encodedBytes += data.count
                }
            }
            return data
        }

        func write(_ count: Int) {
            self.lock.withLock {
                if self.isReport { self.writtenBytes += count }
            }
        }

        func snapshot() -> (encodes: Int, encodedBytes: Int, writtenBytes: Int) {
            self.lock.withLock { (self.encodes, self.encodedBytes, self.writtenBytes) }
        }
    }

    @Test
    func `unchanged refresh rebuilds reuse both persisted report windows before encoding`() throws {
        let fixture = try CostUsageClaudeWriteAmplificationTests.Fixture(rowCount: 128)
        defer { fixture.env.cleanup() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for context in [CostUsageReportContext.regular, .spendDashboard] {
            let initial = try fixture.load(context: context, includeBreakdowns: true)
            let url = CostUsageClaudeReportMemo.reportMemoFileURL(cacheFileURL: fixture.cacheURL(context: context))
            let bytes = try Data(contentsOf: url)
            let encoded = WireCounter()
            let observeHeader: @Sendable (Data) -> Data = { data in
                if data.range(of: Data("\"reportSemanticsVersion\":".utf8)) != nil { encoded.record(data.count) }
                return data
            }
            try CostUsageClaudeFragments.$encodedHeaderStorageForTesting.withValue(observeHeader) {
                for cycle in 1...3 {
                    CostUsageScanner.evictClaudeReportMemoForTesting(
                        provider: .claude, cacheRoot: fixture.env.cacheRoot, reportContext: context)
                    let report = try fixture.load(
                        context: context, cycle: cycle, forceRescan: true, includeBreakdowns: true)
                    #expect(try encoder.encode(report) == encoder.encode(initial))
                    #expect(report.hourly == initial.hourly)
                    #expect(report.quotaSlices == initial.quotaSlices)
                    #expect(try Data(contentsOf: url) == bytes)
                }
            }
            #expect(encoded.snapshot()[0] == 0)
        }
    }

    @Test
    func `an interrupted memo save is retried before unchanged saves are skipped`() throws {
        let fixture = try Fixture(count: 8)
        defer { fixture.cleanup() }
        let memo = CostUsageClaudeReportMemo()
        func store(_ certified: Bool) {
            memo.store(
                provider: .claude,
                canonicalCachePath: fixture.cacheURL.path,
                sourceInventory: fixture.envelope.sourceInventory,
                reportKey: fixture.envelope.reportKey,
                report: fixture.envelope.report,
                hasWindowScopedRows: certified)
        }
        store(false)
        let original = try Data(contentsOf: fixture.memoURL)
        let interrupt: @Sendable () throws -> Void = {
            throw CocoaError(.fileWriteUnknown)
        }
        CostUsageClaudeFragments.$beforeManifestForTesting.withValue(interrupt) {
            store(true)
        }
        #expect(try Data(contentsOf: fixture.memoURL) == original)
        let encoded = WireCounter()
        let observeHeader: @Sendable (Data) -> Data = { data in
            encoded.record(data.count)
            return data
        }
        CostUsageClaudeFragments.$encodedHeaderStorageForTesting.withValue(observeHeader) {
            store(true)
            store(true)
        }
        #expect(encoded.snapshot()[0] == 1)
        #expect(fixture.load()?.hasWindowScopedRows == true)
    }

    @Test
    func `repeated large report saves skip header encoding and recover after replacement`() throws {
        let fixture = try Fixture(count: 100_000)
        defer { fixture.cleanup() }
        let memo = CostUsageClaudeReportMemo()
        func store(_ key: CostUsageClaudeReportMemoKey) {
            memo.store(
                provider: .claude,
                canonicalCachePath: fixture.cacheURL.path,
                sourceInventory: fixture.envelope.sourceInventory,
                reportKey: key,
                report: fixture.envelope.report,
                hasWindowScopedRows: true)
        }
        store(fixture.envelope.reportKey)
        let original = try Data(contentsOf: fixture.memoURL)
        let encoded = WireCounter()
        let written = WireCounter()
        let observeHeader: @Sendable (Data) -> Data = { data in
            encoded.record(data.count)
            return data
        }
        let observeWrites: @Sendable (Int) -> Void = { written.record($0) }
        try CostUsageClaudeFragments.$encodedHeaderStorageForTesting.withValue(observeHeader) {
            try CostUsageClaudeArtifactWriter.$observeWrittenBytesForTesting.withValue(observeWrites) {
                for _ in 0..<3 {
                    store(fixture.envelope.reportKey)
                }
                print("[claude-memo-steady] rows=100000 memoBytes=\(original.count) refreshes=3 " +
                    "headerEncodes=\(encoded.snapshot()[0]) " +
                    "encodedBytes=\(encoded.snapshot()[2]) writtenBytes=\(written.snapshot()[2])")
                #expect(encoded.snapshot()[0] == 0)
                #expect(written.snapshot()[2] == 0)
                #expect(try Data(contentsOf: fixture.memoURL) == original)
                var changedKey = fixture.envelope.reportKey
                changedKey.cacheArtifactStamp = CostUsageClaudeFileStamp(
                    fileID: "replacement", size: 1, modifiedSeconds: 1, modifiedNanoseconds: 0)
                encoded.reset()
                store(changedKey)
                store(changedKey)
                #expect(encoded.snapshot()[0] == 1)
                #expect(fixture.load()?.report.quotaSlices == fixture.envelope.report.quotaSlices)
                try Data("invalid".utf8).write(to: fixture.memoURL, options: .atomic)
                encoded.reset()
                store(changedKey)
                // Replacing the report also rebinds its existing small metadata to the new artifact.
                #expect(encoded.snapshot()[0] == 2)
                #expect(fixture.load()?.report.quotaSlices == fixture.envelope.report.quotaSlices)
            }
        }
    }

    private final class WireCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var peak = 0
        private var bytes = 0

        func record(_ count: Int) {
            self.lock.withLock {
                self.calls += 1
                self.peak = max(self.peak, count)
                self.bytes += count
            }
        }

        func snapshot() -> [Int] {
            self.lock.withLock { [self.calls, self.peak, self.bytes] }
        }

        func reset() {
            self.lock.withLock {
                self.calls = 0
                self.peak = 0
                self.bytes = 0
            }
        }
    }

    private struct Fixture {
        let root: URL
        let cacheURL: URL
        let memoURL: URL
        let envelope: LegacyEnvelope

        init(count: Int) throws {
            self.root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
            self.cacheURL = self.root.appendingPathComponent("claude-v6.json")
            self.memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(cacheFileURL: self.cacheURL)
            var slices: [CostUsageTimedEntry] = []
            slices.reserveCapacity(count)
            for index in 0..<count {
                let seconds = 1_780_000_000.0 + Double(index) / 1000.0
                let tokens: Int? = index % 3 == 0 ? nil : index
                let cost: Double? = index % 5 == 0 ? nil : Double(index) / 100.0
                slices.append(CostUsageTimedEntry(
                    timestamp: Date(timeIntervalSince1970: seconds),
                    totalTokens: tokens,
                    costUSD: cost,
                    tokensAreComplete: index % 7 != 0,
                    costIsComplete: index % 11 != 0))
            }
            let hourly = [CostUsageHourlyEntry(
                hour: Date(timeIntervalSince1970: 1_780_000_000), totalTokens: 7, costUSD: nil)]
            let report = CostUsageDailyReport(data: [], summary: nil, hourly: hourly, quotaSlices: slices)
            self.envelope = LegacyEnvelope(
                reportKey: CostUsageClaudeReportMemoKey(
                    provider: .claude,
                    providerFilter: "fixture",
                    sinceKey: "2026-01-01",
                    untilKey: "2026-10-04",
                    scanSinceKey: "2026-01-01",
                    scanUntilKey: "2026-10-04",
                    timeZoneIdentifier: "UTC",
                    roots: [self.root.path],
                    cacheArtifactStamp: nil,
                    pricingArtifactStamp: nil),
                report: report,
                hourly: hourly.map(CostUsageCodexPreviousReport.HourlyEntry.init),
                quotaSlices: slices.map(CostUsageCodexPreviousReport.QuotaSlice.init))
        }

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(self.envelope)
        }

        func store(report: CostUsageDailyReport? = nil) {
            CostUsageClaudeReportMemo().store(
                provider: .claude,
                canonicalCachePath: self.cacheURL.path,
                sourceInventory: self.envelope.sourceInventory,
                reportKey: self.envelope.reportKey,
                report: report ?? self.envelope.report,
                hasWindowScopedRows: true)
        }

        func load() -> CostUsageClaudeReportMemo.Entry? {
            CostUsageClaudeReportMemo().entry(provider: .claude, canonicalCachePath: self.cacheURL.path)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }
}
