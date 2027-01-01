import Foundation
import Testing
@testable import CodexBarCore

#if DEBUG && canImport(Darwin)
@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct CostUsageClaudeVolumeIdentityTests {
    private typealias Fixture = CostUsageClaudeReportContextTests.Fixture

    private static let syntheticVolA = "vol-11111111-1111-4111-8111-111111111111"
    private static let syntheticVolB = "vol-22222222-2222-4222-8222-222222222222"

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

    private static func filesystemType(atPath path: String) -> String? {
        var info = statfs()
        guard path.withCString({ statfs($0, &info) }) == 0 else { return nil }
        return withUnsafeBytes(of: &info.f_fstypename) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }

    @Test
    func `shared readers preserve numeric device identity while persistent readers opt into volume UUID`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let persistent = try #require(CostUsageClaudeFileStamp.readPersistent(at: file))
        let numericURL = try #require(CostUsageClaudeFileStamp.read(at: file))
        let numericURLThrowing = try #require(try CostUsageClaudeFileStamp.readIfPresent(at: file))
        let numericPath = try #require(try CostUsageClaudeFileStamp.readIfPresent(atPath: file.path))
        #expect(numericURL == numericURLThrowing)
        #expect(numericURL == numericPath)
        let parts = numericPath.fileID.split(separator: ":", maxSplits: 1)
        #expect(parts.count == 2)
        #expect(Int64(parts[0]) != nil)
        #expect(Int64(parts[1]) != nil)
        #expect(!numericPath.fileID.hasPrefix("vol-"))
        #expect(persistent.size == numericPath.size)
        #expect(persistent.modifiedSeconds == numericPath.modifiedSeconds)
        #expect(persistent.modifiedNanoseconds == numericPath.modifiedNanoseconds)
    }

    @Test
    func `UUID lookup failure falls back to numeric device identity`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let fallback = try Self.withLegacyIdentity(deviceShift: 0) {
            try #require(CostUsageClaudeFileStamp.readPersistent(at: file))
        }
        let parts = fallback.fileID.split(separator: ":", maxSplits: 1)
        #expect(parts.count == 2)
        #expect(Int64(parts[0]) != nil)
        #expect(!fallback.fileID.hasPrefix("vol-"))
    }

    @Test
    func `real APFS lookup returns volume UUID, matches inventory hint, and disables hint on root mount`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let file = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)
        let inventory = try CostUsageClaudeInventory.shared.stamps(in: [fixture.env.claudeProjectsRoot])
        let direct = try #require(CostUsageClaudeFileStamp.readPersistent(at: file))
        let shared = try #require(CostUsageClaudeFileStamp.read(at: file))
        #expect(inventory.count == 1)
        #expect(inventory.values.first == direct)
        #expect(!shared.fileID.hasPrefix("vol-"))

        // Root/System mounts (/ and /usr) can firmlink into Data with the same st_dev, so hints must be nil.
        var usrInfo = stat()
        if stat("/usr", &usrInfo) == 0 {
            #expect(CostUsageClaudeFileStamp.volumeHint(forFolderAtPath: "/usr", device: usrInfo.st_dev) == nil)
        }

        // On APFS, ATTR_VOL_UUID must resolve a persistent UUID rather than silently falling back to st_dev.
        if Self.filesystemType(atPath: file.path) == "apfs" {
            #expect(direct.fileID.hasPrefix("vol-"))
            var rootInfo = stat()
            try #require(stat(fixture.env.claudeProjectsRoot.path, &rootInfo) == 0)
            let hint = try #require(CostUsageClaudeFileStamp.volumeHint(
                forFolderAtPath: fixture.env.claudeProjectsRoot.path,
                device: rootInfo.st_dev))
            #expect(hint.volumeID.hasPrefix("vol-"))
            #expect(direct.fileID.hasPrefix(hint.volumeID + ":"))
            let shift: @Sendable (dev_t) -> dev_t = { $0 &+ 1 }
            let afterShift = try CostUsageClaudeFileStamp.$deviceOverrideForTesting.withValue(shift) {
                try #require(CostUsageClaudeFileStamp.readPersistent(at: file))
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

    @Test(arguments: [CostUsageReportContext.regular, .spendDashboard])
    func `legacy numeric cache rebuilds once on upgrade then reuses across reboots`(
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
        let initial = try Self.withLegacyIdentity(deviceShift: 7) {
            try fixture.load(context: context, days: days)
        }
        #expect(initial.0.summary?.totalInputTokens == 100)

        // Upgrading from legacy numeric st_dev:st_ino rebuilds once to establish verified volume-UUID identities.
        Self.evictCaches(for: fixture, context: context)
        let (upgraded, upgradeWork) = try Self.withSyntheticVolume {
            try fixture.load(context: context, days: days, cold: true)
        }
        #expect(upgraded.summary?.totalInputTokens == 100)
        #expect(upgradeWork.transcriptParses == 10)
        #expect(upgradeWork.incrementalTranscriptParses == 0)

        let saved = CostUsageClaudeCacheIO.load(
            provider: .claude,
            cacheRoot: fixture.env.cacheRoot,
            reportContext: context,
            calendar: fixture.options.calendar)
        #expect(saved.sourceFileIDs.count == 10)
        #expect(saved.sourceFileIDs.values.allSatisfy { $0.hasPrefix(Self.syntheticVolA + ":") })

        // Every subsequent reboot reuses the validated report memo with zero parses, decodes, or writes.
        Self.evictCaches(for: fixture, context: context)
        let (steady, steadyWork) = try Self.withSyntheticVolume(deviceShift: 13) {
            try fixture.load(context: context, days: days, cold: true)
        }
        #expect(steady.summary?.totalInputTokens == 100)
        #expect(steadyWork.transcriptParses == 0)
        #expect(steadyWork.cacheDecodes == 0)
        #expect(steadyWork.fragmentEncodes == 0)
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
    func `symlinked transcript reuses volume UUID identity across reboots`() throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let targetDir = fixture.env.root.appendingPathComponent("external-target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetFile = targetDir.appendingPathComponent("real.jsonl")
        try Data(fixture.event(day: fixture.day(-2), id: "linked", input: 15).utf8).write(to: targetFile)
        let linkURL = fixture.env.claudeProjectsRoot.appendingPathComponent("linked.jsonl")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetFile)

        let initial = try Self.withSyntheticVolume(deviceShift: 0) {
            try fixture.load(context: .regular, days: 30).0
        }
        #expect(initial.summary?.totalInputTokens == 15)

        Self.evictCaches(for: fixture, context: .regular)
        let (afterReboot, rebootWork) = try Self.withSyntheticVolume(deviceShift: 9) {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(afterReboot.summary?.totalInputTokens == 15)
        #expect(rebootWork.transcriptParses == 0)
        #expect(rebootWork.cacheDecodes == 0)
    }

    @Test
    func `vertexAI cache preserves provider filter and reuses report memo across reboots`() throws {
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
        let (upgraded, upgradeWork) = try Self.withSyntheticVolume {
            try loadVertex(cold: true)
        }
        #expect(upgraded.summary?.totalInputTokens == 20)
        #expect(upgradeWork.transcriptParses == 1)

        Self.evictCaches(for: fixture, provider: .vertexai, context: .regular)
        let (afterReboot, rebootWork) = try Self.withSyntheticVolume(deviceShift: 12) {
            try loadVertex(cold: true)
        }
        #expect(afterReboot.summary?.totalInputTokens == 20)
        #expect(rebootWork.transcriptParses == 0)
        #expect(rebootWork.cacheDecodes == 0)
    }

    @Test
    func `antigravity scan cache keeps numeric stamps across upgrades and detects WAL changes`() throws {
        let fixture = try AntigravityLocalFixture()
        let databaseURL = try fixture.database("session-1", blobs: [AntigravityLocalFixture.blob()])

        let initial = try Self.withLegacyIdentity(deviceShift: 0) {
            try fixture.report()
        }
        #expect(initial.coverage == .complete)
        #expect(initial.report.summary?.totalTokens == 187)
        #expect(initial.statistics.files == 1)

        // Antigravity keeps numeric st_dev:st_ino stamps so existing bounded caches do not rebuild on upgrade.
        let cacheURL = fixture.context.scanCacheURL
        CostUsageClaudeFragments.shared.evict(at: cacheURL)
        let afterUpgrade = try Self.withSyntheticVolume {
            try fixture.report()
        }
        #expect(afterUpgrade.coverage == .complete)
        #expect(afterUpgrade.report.summary?.totalTokens == 187)
        #expect(afterUpgrade.statistics.files == 0)
        #expect(afterUpgrade.statistics.sqliteHandlesOpened == 0)

        let fragmentDir = cacheURL.appendingPathExtension("fragments")
        let shardFiles = try FileManager.default.contentsOfDirectory(
            at: fragmentDir,
            includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let persistedText = try shardFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(!persistedText.contains("vol-"))

        // Adding a WAL sidecar still invalidates the cached conversation and forces a fresh database read.
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        try Data("wal-change".utf8).write(to: walURL)
        defer { try? FileManager.default.removeItem(at: walURL) }
        CostUsageClaudeFragments.shared.evict(at: cacheURL)
        let afterWAL = try Self.withSyntheticVolume {
            try fixture.report()
        }
        #expect(afterWAL.statistics.files == 1)
    }

    @Test
    func `pricing refresh sidecar stays numeric while Claude memo survives reboot`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "project/session.jsonl", day: fixture.day(-2), id: "one", input: 10)

        let now = Date(timeIntervalSince1970: 200_000)
        let expiredBodyFetchedAt = now.addingTimeInterval(-ModelsDevCache.ttlSeconds - 3600)
        let freshSidecarFetchedAt = now.addingTimeInterval(-60)
        let syntheticTag = "\"synthetic-refresh-etag\""
        let catalog = try ModelsDevIdenticalRefreshTests.catalog()

        // Create a v0.88.3-equivalent catalog whose body timestamp is past TTL and a fresh numeric .refresh sidecar.
        let seedRoot = fixture.env.cacheRoot.appendingPathComponent("seed", isDirectory: true)
        Self.withLegacyIdentity(deviceShift: 0) {
            #expect(ModelsDevCache.save(
                catalog: catalog,
                fetchedAt: expiredBodyFetchedAt,
                entityTag: syntheticTag,
                cacheRoot: seedRoot))
            #expect(ModelsDevCache.confirm(
                entityTag: syntheticTag,
                fetchedAt: freshSidecarFetchedAt,
                cacheRoot: seedRoot))
        }

        // Hard-link catalog + copy .refresh into the test cache root so ModelsDevCache.memo starts cold.
        let seedCatalogURL = ModelsDevCache.cacheFileURL(cacheRoot: seedRoot)
        let catalogURL = ModelsDevCache.cacheFileURL(cacheRoot: fixture.env.cacheRoot)
        try FileManager.default.createDirectory(
            at: catalogURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: seedCatalogURL, to: catalogURL)
        let refreshURL = catalogURL.appendingPathExtension("refresh")
        try FileManager.default.copyItem(
            at: seedCatalogURL.appendingPathExtension("refresh"),
            to: refreshURL)
        let sidecarText = try String(contentsOf: refreshURL, encoding: .utf8)
        #expect(!sidecarText.contains("vol-"))

        let transport = try ModelsDevIdenticalRefreshTests.Transport(catalog: catalog, entityTag: syntheticTag)
        let client = ModelsDevClient(transport: transport)

        // Under volume-UUID mode, ModelsDevCache keeps numeric stamps, honors the sidecar, and skips refresh.
        let volumeOverride: @Sendable (String, dev_t) -> String? = { _, _ in Self.syntheticVolA }
        await CostUsageClaudeFileStamp.$volumeIdentityOverrideForTesting.withValue(volumeOverride) {
            let loaded = ModelsDevCache.load(now: now, cacheRoot: fixture.env.cacheRoot)
            #expect(!loaded.isStale)
            #expect(loaded.artifact?.fetchedAt == freshSidecarFetchedAt)
            #expect(loaded.artifact?.entityTag == syntheticTag)
            let refreshed = await ModelsDevPricingPipeline.refreshStaleCache(
                now: now,
                cacheRoot: fixture.env.cacheRoot,
                client: client)
            #expect(refreshed)
            #expect(transport.calls == 0)
        }

        // Claude's report memo persists a volume-UUID pricingArtifactStamp and survives a reboot st_dev shift.
        let initial = try Self.withSyntheticVolume {
            try fixture.load(context: .regular, days: 30)
        }
        #expect(initial.0.summary?.totalInputTokens == 10)
        #expect(initial.1.transcriptParses == 1)

        Self.evictCaches(for: fixture, context: .regular)
        let afterReboot = try Self.withSyntheticVolume(deviceShift: 9) {
            try fixture.load(context: .regular, days: 30, cold: true)
        }
        #expect(afterReboot.0.summary?.totalInputTokens == 10)
        #expect(afterReboot.1.transcriptParses == 0)
        #expect(afterReboot.1.cacheDecodes == 0)
    }
}
#endif
