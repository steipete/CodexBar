import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct CostUsageClaudeVolumeIdentityTests {
    private typealias Fixture = CostUsageClaudeReportContextTests.Fixture

    private static let syntheticVolA = "vol-11111111-1111-4111-8111-111111111111"
    private static let syntheticVolB = "vol-22222222-2222-4222-8222-222222222222"

    @Test
    func `legacy device identity matching accepts numeric to volume UUID migration only`() {
        #expect(CostUsageClaudeFileStamp.isLegacyDeviceFileIDMatch(
            cachedFileID: "16777230:42",
            currentFileID: "\(Self.syntheticVolA):42"))
        #expect(!CostUsageClaudeFileStamp.isLegacyDeviceFileIDMatch(
            cachedFileID: "16777230:42",
            currentFileID: "\(Self.syntheticVolA):43"))
        #expect(!CostUsageClaudeFileStamp.isLegacyDeviceFileIDMatch(
            cachedFileID: "\(Self.syntheticVolA):42",
            currentFileID: "\(Self.syntheticVolB):42"))
        #expect(!CostUsageClaudeFileStamp.isLegacyDeviceFileIDMatch(
            cachedFileID: "16777230:42",
            currentFileID: "16777231:42"))
        #expect(!CostUsageClaudeFileStamp.isLegacyDeviceFileIDMatch(
            cachedFileID: nil,
            currentFileID: "\(Self.syntheticVolA):42"))
        #expect(!CostUsageClaudeFileStamp.isLegacyDeviceFileIDMatch(
            cachedFileID: "corrupt",
            currentFileID: "\(Self.syntheticVolA):42"))

        let legacy = CostUsageClaudeFileStamp(
            fileID: "16777230:42",
            size: 128,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 500)
        let migrated = CostUsageClaudeFileStamp(
            fileID: "\(Self.syntheticVolA):42",
            size: 128,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 500)
        let differentNanos = CostUsageClaudeFileStamp(
            fileID: migrated.fileID,
            size: 128,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 501)
        let differentSize = CostUsageClaudeFileStamp(
            fileID: migrated.fileID,
            size: 256,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 500)
        let differentVolume = CostUsageClaudeFileStamp(
            fileID: "\(Self.syntheticVolB):42",
            size: 128,
            modifiedSeconds: 1_700_000_000,
            modifiedNanoseconds: 500)
        #expect(migrated.matchesPersisted(legacy))
        #expect(!differentNanos.matchesPersisted(legacy))
        #expect(!differentSize.matchesPersisted(legacy))
        #expect(!differentVolume.matchesPersisted(migrated))
    }

    #if DEBUG && canImport(Darwin)
    private static func withLegacyIdentity<T>(
        deviceShift: dev_t = 7,
        operation: () throws -> T) rethrows -> T
    {
        let noUUID: @Sendable (String, dev_t) -> String? = { _, _ in nil }
        let shift: @Sendable (dev_t) -> dev_t = { $0 &+ deviceShift }
        return try CostUsageClaudeFileStamp.$volumeIdentityOverrideForTesting.withValue(noUUID) {
            try CostUsageClaudeFileStamp.$deviceOverrideForTesting.withValue(shift) {
                try operation()
            }
        }
    }

    private static func withSyntheticVolume<T>(
        _ volumeID: String = CostUsageClaudeVolumeIdentityTests.syntheticVolA,
        deviceShift: dev_t = 0,
        operation: () throws -> T) rethrows -> T
    {
        let volumeOverride: @Sendable (String, dev_t) -> String? = { _, _ in volumeID }
        let shift: @Sendable (dev_t) -> dev_t = { $0 &+ deviceShift }
        return try CostUsageClaudeFileStamp.$volumeIdentityOverrideForTesting.withValue(volumeOverride) {
            try CostUsageClaudeFileStamp.$deviceOverrideForTesting.withValue(shift) {
                try operation()
            }
        }
    }

    private static func evictCaches(
        for fixture: Fixture,
        provider: UsageProvider = .claude,
        context: CostUsageReportContext)
    {
        let cacheURL = CostUsageClaudeCacheIO.cacheFileURL(
            provider: provider,
            cacheRoot: fixture.env.cacheRoot,
            reportContext: context)
        CostUsageClaudeCacheIO.evictArtifactMemoForTesting(at: cacheURL)
        let memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(
            cacheFileURL: cacheURL.standardizedFileURL.resolvingSymlinksInPath())
        for artifact in [memoURL, memoURL.appendingPathExtension("metadata")] {
            CostUsageClaudeFragments.shared.evict(at: artifact)
        }
    }

    private static func setSubMillisecondMtime(of file: URL, nanoseconds: Int) throws {
        let time = timespec(tv_sec: 1_700_000_000, tv_nsec: nanoseconds)
        var times = [time, time]
        try #require(utimensat(AT_FDCWD, file.path, &times, 0) == 0)
    }

    @Test
    func `single-stat atPath helper preserves numeric device identity for Codex reuse paths`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let persistent = try #require(CostUsageClaudeFileStamp.read(at: file))
        let numeric = try #require(try CostUsageClaudeFileStamp.readIfPresent(atPath: file.path))
        let parts = numeric.fileID.split(separator: ":", maxSplits: 1)
        #expect(parts.count == 2)
        #expect(Int64(parts[0]) != nil)
        #expect(Int64(parts[1]) != nil)
        #expect(!numeric.fileID.hasPrefix("vol-"))
        #expect(persistent.size == numeric.size)
        #expect(persistent.modifiedSeconds == numeric.modifiedSeconds)
        #expect(persistent.modifiedNanoseconds == numeric.modifiedNanoseconds)
    }

    @Test
    func `UUID lookup failure falls back to numeric device identity`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let fallback = try Self.withLegacyIdentity(deviceShift: 0) {
            try #require(CostUsageClaudeFileStamp.read(at: file))
        }
        let parts = fallback.fileID.split(separator: ":", maxSplits: 1)
        #expect(parts.count == 2)
        #expect(Int64(parts[0]) != nil)
        #expect(!fallback.fileID.hasPrefix("vol-"))
    }

    @Test
    func `real volume UUID and inventory hint match direct stamps and disable on root system mount`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let inventory = try CostUsageClaudeInventory.shared.stamps(in: [fixture.env.claudeProjectsRoot])
        let direct = try #require(CostUsageClaudeFileStamp.read(at: file))
        #expect(inventory.count == 1)
        #expect(inventory.values.first == direct)

        // Root/System mounts (/ and /usr) can firmlink into Data with the same st_dev, so hints must be nil.
        var usrInfo = stat()
        if stat("/usr", &usrInfo) == 0 {
            #expect(CostUsageClaudeFileStamp.volumeHint(forFolderAtPath: "/usr", device: usrInfo.st_dev) == nil)
        }
        if direct.fileID.hasPrefix("vol-") {
            var rootInfo = stat()
            try #require(stat(fixture.env.claudeProjectsRoot.path, &rootInfo) == 0)
            let hint = try #require(CostUsageClaudeFileStamp.volumeHint(
                forFolderAtPath: fixture.env.claudeProjectsRoot.path,
                device: rootInfo.st_dev))
            #expect(direct.fileID.hasPrefix(hint.volumeID + ":"))
            let shift: @Sendable (dev_t) -> dev_t = { $0 &+ 1 }
            let afterShift = try CostUsageClaudeFileStamp.$deviceOverrideForTesting.withValue(shift) {
                try #require(CostUsageClaudeFileStamp.read(at: file))
            }
            #expect(afterShift == direct)
        }
    }

    @Test(arguments: [CostUsageReportContext.regular, .spendDashboard])
    func `simulated APFS device number change across reboot reuses report memo without reparsing`(
        context: CostUsageReportContext) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        for index in 0..<10 {
            _ = try fixture.write(
                path: "project-\(index)/session.jsonl",
                day: fixture.day(-2),
                id: "\(index)",
                input: 10)
        }
        let days = context == .regular ? 30 : 365
        let initial = try Self.withSyntheticVolume(deviceShift: 0) {
            try fixture.load(context: context, days: days).0
        }
        #expect(initial.summary?.totalInputTokens == 100)

        Self.evictCaches(for: fixture, context: context)
        let (afterReboot, work) = try Self.withSyntheticVolume(deviceShift: 1) {
            try fixture.load(context: context, days: days, cold: true)
        }
        #expect(afterReboot.summary?.totalInputTokens == 100)
        #expect(work.transcriptParses == 0)
        #expect(work.cacheDecodes == 0)
        #expect(work.fragmentEncodes == 0)
    }

    @Test(arguments: [CostUsageReportContext.regular, .spendDashboard], [true, false])
    func `legacy numeric cache migrates without reparsing when memo certifies stamps and reparses safely without memo`(
        context: CostUsageReportContext,
        keepMemo: Bool) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        for index in 0..<10 {
            _ = try fixture.write(
                path: "project-\(index)/session.jsonl",
                day: fixture.day(-2),
                id: "\(index)",
                input: 10)
        }
        let days = context == .regular ? 30 : 365
        let initial = try Self.withLegacyIdentity(deviceShift: 7) {
            try fixture.load(context: context, days: days)
        }
        #expect(initial.0.summary?.totalInputTokens == 100)

        if !keepMemo { try fixture.removeReport(context: context) }
        Self.evictCaches(for: fixture, context: context)

        let (migrated, migrateWork) = try Self.withSyntheticVolume {
            try fixture.load(context: context, days: days, cold: true)
        }
        #expect(migrated.summary?.totalInputTokens == 100)
        #expect(migrateWork.transcriptParses == (keepMemo ? 0 : 10))

        let saved = CostUsageClaudeCacheIO.load(
            provider: .claude,
            cacheRoot: fixture.env.cacheRoot,
            reportContext: context,
            calendar: fixture.options.calendar)
        #expect(saved.sourceFileIDs.count == 10)
        #expect(saved.sourceFileIDs.values.allSatisfy { $0.hasPrefix(Self.syntheticVolA + ":") })

        // Subsequent cold refresh with another simulated device-number shift hits the memo directly.
        Self.evictCaches(for: fixture, context: context)
        let (steady, steadyWork) = try Self.withSyntheticVolume(deviceShift: 13) {
            try fixture.load(context: context, days: days, cold: true)
        }
        #expect(steady.summary?.totalInputTokens == 100)
        #expect(steadyWork.transcriptParses == 0)
        #expect(steadyWork.cacheDecodes == 0)
        #expect(steadyWork.fragmentEncodes == 0)
    }

    @Test(arguments: [CostUsageReportContext.regular, .spendDashboard], [true, false])
    func `same millisecond edits survive a device change during migration whether memo is kept or missing`(
        context: CostUsageReportContext,
        keepMemo: Bool) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "p/a.jsonl", day: fixture.day(-2), id: "one", input: 10)
        try Self.setSubMillisecondMtime(of: file, nanoseconds: 100_000)
        let before = try #require(try CostUsageClaudeFileStamp.readIfPresent(atPath: file.path))

        let initial = try Self.withLegacyIdentity(deviceShift: 7) {
            try fixture.load(context: context, days: 30)
        }
        #expect(initial.0.summary?.totalInputTokens == 10)
        if !keepMemo { try fixture.removeReport(context: context) }

        let replacement = try fixture.event(day: fixture.day(-2), id: "one", input: 33)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(replacement.utf8))
        try handle.truncate(atOffset: UInt64(replacement.utf8.count))
        try handle.close()
        try Self.setSubMillisecondMtime(of: file, nanoseconds: 300_000)
        let after = try #require(try CostUsageClaudeFileStamp.readIfPresent(atPath: file.path))
        try #require(before.fileID == after.fileID && before.size == after.size)
        try #require(before.mtimeUnixMs == after.mtimeUnixMs && before.modifiedNanoseconds != after.modifiedNanoseconds)

        for pass in 0...1 {
            Self.evictCaches(for: fixture, context: context)
            let (report, work) = try Self.withSyntheticVolume {
                try fixture.load(context: context, days: 30, cold: true)
            }
            #expect(report.summary?.totalInputTokens == 33)
            #expect(work.transcriptParses == (pass == 0 ? 1 : 0))
        }
    }

    @Test
    func `legacy report memo metadata sidecar is reused during migration without reparsing`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)

        try Self.withLegacyIdentity(deviceShift: 5) {
            _ = try fixture.load(context: .regular, days: 30)
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("{\"type\":\"progress\"}\n".utf8))
            try handle.close()
            _ = try fixture.load(context: .regular, days: 30)
        }
        #expect(FileManager.default.fileExists(atPath: fixture.reportFiles(context: .regular)[1].path))

        Self.evictCaches(for: fixture, context: .regular)
        let (migrated, work) = try Self.withSyntheticVolume {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(migrated.summary?.totalInputTokens == 10)
        #expect(work.transcriptParses == 0)
    }

    @Test
    func `appending one file during legacy migration reparses only that file from start`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        var files: [URL] = []
        for index in 0..<10 {
            try files.append(fixture.write(
                path: "project-\(index)/session.jsonl",
                day: fixture.day(-2),
                id: "\(index)",
                input: 10))
        }

        try Self.withLegacyIdentity(deviceShift: 3) {
            _ = try fixture.load(context: .regular, days: 30)
        }

        let handle = try FileHandle(forWritingTo: files[0])
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.event(day: fixture.day(-1), id: "append", input: 5).utf8))
        try handle.close()

        Self.evictCaches(for: fixture, context: .regular)
        let (report, work) = try Self.withSyntheticVolume {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(report.summary?.totalInputTokens == 105)
        #expect(work.transcriptParses == 1)
        #expect(work.incrementalTranscriptParses == 0)
    }

    @Test
    func `replacing a file with a new inode during legacy migration forces a full reparse`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: file.path)

        try Self.withLegacyIdentity(deviceShift: 0) {
            _ = try fixture.load(context: .regular, days: 30)
        }

        let replacement = try fixture.event(day: fixture.day(-2), id: "one", input: 25)
        let originalSize = try Data(contentsOf: file).count
        #expect(replacement.utf8.count == originalSize)
        try Data(replacement.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: file.path)

        Self.evictCaches(for: fixture, context: .regular)
        let (report, work) = try Self.withSyntheticVolume {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(report.summary?.totalInputTokens == 25)
        #expect(work.transcriptParses == 1)
        #expect(work.incrementalTranscriptParses == 0)
    }

    @Test
    func `symlinked transcript reparses safely during legacy migration then reuses across reboots`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let targetDir = fixture.env.root.appendingPathComponent("external-target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetFile = targetDir.appendingPathComponent("real.jsonl")
        try Data(fixture.event(day: fixture.day(-2), id: "linked", input: 15).utf8).write(to: targetFile)
        let linkURL = fixture.env.claudeProjectsRoot.appendingPathComponent("linked.jsonl")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetFile)

        try Self.withLegacyIdentity(deviceShift: 4) {
            _ = try fixture.load(context: .regular, days: 30)
        }

        Self.evictCaches(for: fixture, context: .regular)
        let (migrated, migrateWork) = try Self.withSyntheticVolume {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(migrated.summary?.totalInputTokens == 15)
        #expect(migrateWork.transcriptParses == 1)

        Self.evictCaches(for: fixture, context: .regular)
        let (afterReboot, rebootWork) = try Self.withSyntheticVolume(deviceShift: 9) {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(afterReboot.summary?.totalInputTokens == 15)
        #expect(rebootWork.transcriptParses == 0)
        #expect(rebootWork.cacheDecodes == 0)
    }

    @Test
    func `legacy migration combined with day rollover and forceRescan preserves cold oracle`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let boundary = try fixture.event(day: fixture.day(-2), id: "dup", input: 10)
            + fixture.event(day: fixture.day(-30), id: "dup", input: 20)
        _ = try fixture.env.writeClaudeProjectFile(relativePath: "boundary.jsonl", contents: boundary)
        _ = try fixture.write(path: "stable.jsonl", day: fixture.day(-1), id: "stable", input: 5)

        let initial = try Self.withLegacyIdentity(deviceShift: 0) {
            try fixture.load(context: .regular, days: 30).0
        }
        #expect(initial.summary?.totalInputTokens == 5)

        Self.evictCaches(for: fixture, context: .regular)
        let (rolled, rollWork) = try Self.withSyntheticVolume {
            try fixture.load(context: .regular, days: 30, until: fixture.day(1), cold: true)
        }
        #expect(rolled.summary?.totalInputTokens == 15)
        #expect(rollWork.transcriptParses == 1)
        try fixture.expectColdOracle(rolled, days: 30, until: fixture.day(1))

        var forceOptions = fixture.options
        forceOptions.forceRescan = true
        let end = fixture.day(1)
        let start = try #require(forceOptions.calendar.date(byAdding: .day, value: -29, to: end))
        let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
        let forced = try Self.withSyntheticVolume {
            try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
                try CostUsageScanner.loadDailyReportCancellable(
                    provider: .claude,
                    since: start,
                    until: end,
                    now: end,
                    options: forceOptions,
                    reportContext: .regular,
                    checkCancellation: nil)
            }
        }
        #expect(forced.summary?.totalInputTokens == 15)
        #expect(recorder.snapshot().transcriptParses == 2)
    }

    @Test
    func `vertexAI legacy cache migrates without reparsing and preserves provider filter`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let vertexEvent = try fixture.event(day: fixture.day(-2), id: "vertex", input: 20)
            .replacingOccurrences(of: "request-vertex", with: "req_vrtx_synthetic")
        let nativeEvent = try fixture.event(day: fixture.day(-2), id: "native", input: 10)
        _ = try fixture.env.writeClaudeProjectFile(
            relativePath: "mixed.jsonl",
            contents: vertexEvent + nativeEvent)

        var options = fixture.options
        options.claudeLogProviderFilter = .vertexAIOnly
        let start = try #require(options.calendar.date(byAdding: .day, value: -29, to: fixture.now))

        func loadVertex(cold: Bool) throws -> (CostUsageDailyReport, CostUsageScanner.ClaudeScanWorkMetrics) {
            if cold {
                CostUsageScanner.evictClaudeReportMemoForTesting(
                    provider: .vertexai,
                    cacheRoot: fixture.env.cacheRoot,
                    reportContext: .regular)
            }
            let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
            let report = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
                try CostUsageScanner.loadDailyReportCancellable(
                    provider: .vertexai,
                    since: start,
                    until: fixture.now,
                    now: fixture.now,
                    options: options,
                    reportContext: .regular,
                    checkCancellation: nil)
            }
            return (report, recorder.snapshot())
        }

        let initial = try Self.withLegacyIdentity(deviceShift: 6) {
            try loadVertex(cold: false)
        }
        #expect(initial.0.summary?.totalInputTokens == 20)

        Self.evictCaches(for: fixture, provider: .vertexai, context: .regular)
        let (migrated, work) = try Self.withSyntheticVolume {
            try loadVertex(cold: true)
        }
        #expect(migrated.summary?.totalInputTokens == 20)
        #expect(work.transcriptParses == 0)
    }

    @Test
    func `different volume UUID with matching inode and metadata still forces a full reparse`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let initial = try Self.withSyntheticVolume(Self.syntheticVolA) {
            try fixture.load(context: .regular, days: 30).0
        }
        #expect(initial.summary?.totalInputTokens == 10)

        Self.evictCaches(for: fixture, context: .regular)
        let (reloaded, work) = try Self.withSyntheticVolume(Self.syntheticVolB) {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(reloaded.summary?.totalInputTokens == 10)
        #expect(work.transcriptParses == 1)
        #expect(work.incrementalTranscriptParses == 0)
    }

    @Test
    func `antigravity scan cache migrates legacy numeric stamps, persists volume UUIDs, and detects WAL changes`()
        throws
    {
        let fixture = try AntigravityLocalFixture()
        let databaseURL = try fixture.database("session-1", blobs: [AntigravityLocalFixture.blob()])

        let initial = try Self.withLegacyIdentity(deviceShift: 5) {
            try fixture.report()
        }
        #expect(initial.coverage == .complete)
        #expect(initial.report.summary?.totalTokens == 187)
        #expect(initial.statistics.files == 1)

        let cacheURL = fixture.context.scanCacheURL
        CostUsageClaudeFragments.shared.evict(at: cacheURL)
        let migrated = try Self.withSyntheticVolume {
            try fixture.report()
        }
        #expect(migrated.coverage == .complete)
        #expect(migrated.report.summary?.totalTokens == 187)
        #expect(migrated.statistics.files == 0)
        #expect(migrated.statistics.sqliteHandlesOpened == 0)

        let fragmentDir = cacheURL.appendingPathExtension("fragments")
        let shardFiles = try FileManager.default.contentsOfDirectory(
            at: fragmentDir,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let persistedText = try shardFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(persistedText.contains(Self.syntheticVolA))

        CostUsageClaudeFragments.shared.evict(at: cacheURL)
        let afterReboot = try Self.withSyntheticVolume(deviceShift: 11) {
            try fixture.report()
        }
        #expect(afterReboot.coverage == .complete)
        #expect(afterReboot.report.summary?.totalTokens == 187)
        #expect(afterReboot.statistics.files == 0)
        #expect(afterReboot.statistics.sqliteHandlesOpened == 0)

        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        try Data("wal-change".utf8).write(to: walURL)
        defer { try? FileManager.default.removeItem(at: walURL) }
        CostUsageClaudeFragments.shared.evict(at: cacheURL)
        let afterWAL = try Self.withSyntheticVolume {
            try fixture.report()
        }
        #expect(afterWAL.statistics.files == 1)
    }
    #endif
}
