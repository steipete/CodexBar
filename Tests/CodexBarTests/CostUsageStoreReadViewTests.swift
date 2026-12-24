import Foundation
import Testing
@testable import CodexBarCore

extension CostUsageStoreReadWorkTests {
    @Test
    func `malformed retained replay keeps read only coverage incomplete without reading its body`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        let path = try #require(fixture.canonical.files.keys.min())
        let malformed = CostUsageStoreBufferedLine(
            path: path,
            kind: .unresolvedFork,
            lineIndex: 0,
            payload: Data("invalid replay JSON".utf8))
        #expect(await fixture.store.replaceBufferedLines(path: path, kind: .unresolvedFork, lines: [malformed]))
        let persisted = await fixture.store.readSnapshot()
        #expect(persisted.bufferedLines == [malformed])
        // The full loader currently drops undecodable bodies; the read view deliberately retains presence.
        #expect(fixture.store.syncLoadCodexCache(calendar: fixture.calendar) == fixture.canonical)
        let expected = fixture.fullCachedSnapshot(cache: fixture.canonical)

        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var recordingHooks = CostUsageStoreTestHooks.current
        recordingHooks.readWorkRecorder = recorder
        try await CostUsageStoreTestHooks.$current.withValue(recordingHooks) {
            let fetcher = CostUsageFetcher(scannerOptions: fixture.options)
            let status = await fetcher.codexScanCatchUpStatus()
            let statusWork = recorder.snapshot()
            #expect(status.pending)
            #expect(status.totalFiles == 2)
            #expect(status.completedFiles == 2)
            #expect(statusWork.retryPresenceRows == 1)
            #expect(statusWork.usageRows == 0)
            #expect(statusWork.usageRowDecodeAttempts == 0)
            #expect(statusWork.bufferedLines == 0)
            #expect(statusWork.bufferedPayloadBytes == 0)
            #expect(statusWork.readViewConversions == 1)
            #expect(statusWork.readViewConversionsInTransaction == 0)
            #expect(await fetcher.codexScanCatchUpStatus() == status)

            recorder.reset()
            let result = try #require(await fixture.cachedSnapshot(details: true))
            let reportWork = recorder.snapshot()
            #expect(!result.snapshot.historyCoverageIsEstablished)
            #expect(result.snapshot.last30DaysTokens == 104)
            #expect(result.snapshot.last30DaysCostUSD == 0.008)
            #expect(result.snapshot.daily == expected.daily)
            #expect(result.snapshot.projects == expected.projects)
            #expect(result.snapshot.sessions == expected.sessions)
            // Without a retained previous report, the report read runs once on the shared read store
            // without loading replay bodies or re-running integrity checks.
            #expect(reportWork.fileRows == fixture.fileCount)
            #expect(reportWork.retryPresenceRows == 1)
            #expect(reportWork.usageRows == 8)
            #expect(reportWork.usageRowDecodeAttempts == 8)
            #expect(reportWork.usagePayloadBytes > 0)
            #expect(reportWork.bufferedLines == 0)
            #expect(reportWork.bufferedPayloadBytes == 0)
            #expect(reportWork.tokenSnapshotRows == 0)
            #expect(reportWork.accumulatorRows == 0)
            #expect(reportWork.readViewConversions == 1)
            #expect(reportWork.integrityChecks == 0)
            #expect(reportWork.readViewConversionsInTransaction == 0)
            print("[cost-store-read-proof] malformed-replay pending=\(status.pending) " +
                "coverage=\(result.snapshot.historyCoverageIsEstablished) " +
                "status_usage_rows=\(statusWork.usageRows) report_usage_rows=\(reportWork.usageRows) " +
                "status_replay_bytes=\(statusWork.bufferedPayloadBytes) " +
                "report_replay_bytes=\(reportWork.bufferedPayloadBytes)")
            var unrecordedHooks = CostUsageStoreTestHooks.current
            unrecordedHooks.readWorkRecorder = nil
            try await CostUsageStoreTestHooks.$current.withValue(unrecordedHooks) {
                #expect(await fixture.store.readSnapshot() == persisted)
            }

            let scan = fixture.store.syncLoadCodexScan(calendar: fixture.calendar)
            scan.release()
            recorder.reset()
            let reused = try #require(fixture.store.syncRetainedCodexReportView(calendar: fixture.calendar))
            #expect(reused.hasPendingScan)
            #expect(recorder.snapshot().usageRowDecodeAttempts == 0)
            fixture.store.syncReleaseIdleCodexScan()
            #expect(fixture.store.syncRetainedCodexReportView(calendar: fixture.calendar) == nil)
        }
    }

    @Test(arguments: [false, true])
    func `projections preserve retry kinds and full scanner state`(subagent: Bool) async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4, incomplete: true)
        defer { fixture.remove() }
        var cache = fixture.canonical
        let path = try #require(cache.files.keys.min())
        if subagent {
            let lines = cache.files[path]?.codexBufferedUnresolvedForkLines
            cache.files[path]?.codexBufferedSubagentLines = lines
            cache.files[path]?.codexBufferedUnresolvedForkLines = nil
        }
        // Retry presence alone must keep coverage pending, even with a completed byte scan.
        cache.files[path]?.codexScanComplete = true
        #expect(!fixture.save(cache).catchUpRequired)
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        #expect(baseline.files[path]?.hasBufferedCodexForkRetryLines == true)
        try fixture.expectProjectionParity(baseline)
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var recordingHooks = CostUsageStoreTestHooks.current
        recordingHooks.readWorkRecorder = recorder
        try await CostUsageStoreTestHooks.$current.withValue(recordingHooks) {
            _ = fixture.store.syncLoadCodexReport(range: fixture.range, cacheRoot: fixture.env.cacheRoot)
            #expect(recorder.snapshot().retryPresenceRows == 1)
            #expect(recorder.snapshot().bufferedPayloadBytes == 0)
            recorder.reset()
            let buffers = await fixture.store.fetchBufferedLines(path: path)
            #expect(buffers.count == 1)
            #expect(recorder.snapshot().bufferedLines == 1)
            #expect(recorder.snapshot().bufferedPayloadBytes == buffers.reduce(0) { $0 + $1.payload.count })
            #expect(await fixture.store.fetchAccumulator(path: path) != nil)
            #expect(recorder.snapshot().accumulatorRows == 1)
            #expect(baseline.files[path]?.lastCountedTotals != nil)
            #expect(baseline.files[path]?.codexTokenSnapshots?.count == 4)
            #expect(baseline.files[path]?.codexReadRetryBufferPresence == nil)
            #expect(!fixture.save(baseline).catchUpRequired)
            #expect(fixture.store.syncLoadCodexCache(calendar: fixture.calendar) == baseline)
        }
    }

    @Test(arguments: [false, true])
    func `identity normalization and invalidation agree with full reads`(changed: Bool) async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        var file = try #require(await fixture.store.readSnapshot().files.first)
        let inode = try #require(file.scanState.fileIdentity?.split(separator: ":").last)
        file.scanState.fileIdentity = "0:\(inode)"
        #expect(await fixture.store.upsertFile(file))
        if changed {
            try Data("changed fixture\n".utf8).write(to: URL(fileURLWithPath: file.path))
        }
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        #expect(baseline.files[file.path]?.codexScanComplete == !changed)
        #expect(baseline.codexScanCatchUpPending == changed)
        try fixture.expectProjectionParity(baseline)
    }

    @Test
    func `deferred identity validation remains pending beyond the bounded slice`() async throws {
        let count = CostUsageScanner.codexCatchUpScanCandidateLimit + 2
        let fixture = try ReadWorkFixture(fileCount: count, rowsPerFile: 1)
        defer { fixture.remove() }
        let snapshot = await fixture.store.readSnapshot()
        for var file in snapshot.files {
            let inode = try #require(file.scanState.fileIdentity?.split(separator: ":").last)
            file.scanState.fileIdentity = "0:\(inode)"
            #expect(await fixture.store.upsertFile(file))
        }
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        #expect(baseline.codexActiveLookbackState?.pendingFilePaths.count == 2)
        #expect(baseline.codexScanCatchUpPending == true)
        try fixture.expectProjectionParity(baseline)
    }

    @Test
    func `previous report timestamps and completed pending reconciliation survive projections`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4, incomplete: true)
        defer { fixture.remove() }
        var cache = fixture.canonical
        let range = fixture.range
        var previousCache = cache
        previousCache.lastScanUnixMs -= 60000
        cache.codexPreviousReport = CostUsageCodexPreviousReport(
            report: fixture.fullReport(cache),
            cache: previousCache,
            reportSinceKey: range.sinceKey,
            reportUntilKey: range.untilKey)
        #expect(!fixture.save(cache).catchUpRequired)
        var baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        try fixture.expectProjectionParity(baseline)
        let cached = try #require(await fixture.cachedSnapshot(details: true))
        #expect(cached.snapshot.updatedAt == fixture.now.addingTimeInterval(-60))
        #expect(cached.lastRefreshAt == nil)
        #expect(cached.staleSnapshotUpdatedAt == fixture.now.addingTimeInterval(-60))
        #expect(cached.snapshot.projects.isEmpty)
        #expect(cached.snapshot.sessions.isEmpty)
        for path in cache.files.keys {
            cache.files[path]?.codexBufferedUnresolvedForkLines = nil
            cache.files[path]?.codexScanComplete = true
        }
        #expect(!fixture.save(cache).catchUpRequired)
        baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        #expect(baseline.codexScanCatchUpPending == false)
        #expect(baseline.codexPreviousReport == nil)
        try fixture.expectProjectionParity(baseline)
        #expect(await fixture.cachedSnapshot(details: true)?.snapshot.updatedAt == fixture.now)
    }

    @Test(arguments: [
        (false, false, true, false),
        (false, true, true, false),
        (true, false, true, false),
        (false, false, false, false),
        (true, false, true, true),
    ])
    func `completed current window publishes while historical catch up continues`(
        scenario: (Bool, Bool, Bool, Bool)) async throws
    {
        let (pendingCurrentWindow, staleParser, activeLookbackComplete, metadataOnlyPending) = scenario
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        var cache = fixture.canonical
        let paths = cache.files.keys.sorted()
        let currentPath = try #require(paths.first)
        let historicalPath = try #require(paths.last)
        let historicalDay = "2026-06-01"
        cache.files[historicalPath]?.days = [historicalDay: [ReadWorkFixture.model: [40, 8, 12]]]
        cache.files[historicalPath]?.codexRows = nil
        cache.files[historicalPath]?.codexStandardTokens = [historicalDay: [ReadWorkFixture.model: 52]]
        cache.files[historicalPath]?.codexCostNanos = [historicalDay: [ReadWorkFixture.model: 4_000_000]]
        cache.days = [:]
        for usage in cache.files.values {
            CostUsageScanner.applyFileDays(cache: &cache, fileDays: usage.days, sign: 1)
        }

        let roots = CostUsageScanner.codexSessionsRoots(options: fixture.options)
            .map { $0.resolvingSymlinksInPath().standardizedFileURL.path }.sorted()
        let previousReport = CostUsageDailyReport(data: [.init(
            date: ReadWorkFixture.day,
            inputTokens: 10,
            outputTokens: 3,
            totalTokens: 13,
            costUSD: nil,
            modelsUsed: [ReadWorkFixture.model],
            modelBreakdowns: nil)], summary: nil)
        cache.codexScanCatchUpPending = true
        cache.codexPreviousReport = CostUsageCodexPreviousReport(
            report: previousReport,
            cache: fixture.canonical,
            reportSinceKey: fixture.range.sinceKey,
            reportUntilKey: fixture.range.untilKey)
        let pendingPath = pendingCurrentWindow ? currentPath : historicalPath
        if staleParser {
            cache.files[pendingPath]?.codexParserRevision = nil
        }
        cache.codexActiveLookbackState = CostUsageCodexActiveLookbackState(
            scanSinceKey: fixture.range.scanSinceKey,
            rootPaths: roots,
            completedRootPaths: activeLookbackComplete ? roots : [],
            pendingFilePaths: [pendingPath],
            legacyRecursivePendingRootPaths: activeLookbackComplete ? [] : roots,
            completedCurrentWindowRootPaths: roots,
            completedCurrentWindowFlatRootPaths: roots,
            cacheWideMigrationQueueActive: metadataOnlyPending ? nil : true)
        CostUsageStoreAccess.replace(
            cacheRoot: fixture.env.cacheRoot,
            home: fixture.env.codexStoreHome,
            cache: cache,
            calendar: fixture.calendar)

        let status = await CostUsageFetcher(scannerOptions: fixture.options).codexScanCatchUpStatus()
        let cached = try #require(await fixture.cachedSnapshot())
        let shouldPreservePrevious = (pendingCurrentWindow && !metadataOnlyPending)
            || staleParser || !activeLookbackComplete

        #expect(status.pending)
        #expect(cached.snapshot.historyCoverageIsEstablished)
        #expect(cached.snapshot.last30DaysTokens == (shouldPreservePrevious ? 13 : 52))
        #expect((cached.staleSnapshotUpdatedAt != nil) == shouldPreservePrevious)
    }

    @Test
    func `default details preserve mixed authoritative and estimated row pricing`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        var cache = fixture.canonical
        let path = try #require(cache.files.keys.min())
        let model = ReadWorkFixture.model
        cache.files[path]?.codexRows = [
            .init(
                day: ReadWorkFixture.day,
                model: model,
                turnID: "billed",
                eventIndex: 0,
                input: 10,
                cached: 2,
                output: 3,
                knownCostNanos: 2_000_000,
                pricingModel: model,
                pricingMode: "standard"),
            .init(
                day: ReadWorkFixture.day,
                model: model,
                turnID: "estimated",
                eventIndex: 1,
                input: 30,
                cached: 6,
                output: 9,
                pricingModel: model,
                pricingMode: "priority"),
        ]
        cache.files[path]?.codexStandardTokens = [ReadWorkFixture.day: [model: 13]]
        cache.files[path]?.codexPriorityTokens = [ReadWorkFixture.day: [model: 39]]
        #expect(!fixture.save(cache).catchUpRequired)
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        try fixture.expectProjectionParity(baseline)
        let result = try #require(await fixture.cachedSnapshot(details: true))
        let expected = fixture.fullReport(baseline)
        #expect(result.snapshot == fixture.fullCachedSnapshot(cache: baseline))
        #expect(result.snapshot.sessions == CostUsageScanner.buildCodexSessionBreakdownsFromCache(
            cache: baseline, range: fixture.range, modelsDevCacheRoot: fixture.env.cacheRoot))
        let breakdown = try #require(expected.data.first?.modelBreakdowns?.first)
        #expect(breakdown.standardTokens == 65)
        #expect(breakdown.priorityTokens == 39)
        #expect(try #require(breakdown.priorityCostUSD) > 0)
        #expect(try #require(breakdown.costUSD) > 0.006)
    }

    @Test(arguments: [false, true])
    func `settled fork only cache retains unmetered rows and session details`(startsBeforeWindow: Bool) async throws {
        let fixture = try ReadWorkFixture(fileCount: 1, rowsPerFile: 4)
        defer { fixture.remove() }
        var cache = fixture.canonical
        cache.codexPreviousReport = CostUsageCodexPreviousReport(
            report: fixture.fullReport(cache),
            cache: cache,
            reportSinceKey: fixture.range.sinceKey,
            reportUntilKey: fixture.range.untilKey)
        let path = try #require(cache.files.keys.first)
        cache.files[path]?.days = [:]
        cache.files[path]?.codexRows = []
        cache.files[path]?.forkedFromId = "missing-fixture-parent"
        cache.files[path]?.forkBaselineDependencyKey = "missing|fixture-parent"
        cache.files[path]?.codexSession?.startedAtUnixMs = cache.lastScanUnixMs
            - (startsBeforeWindow ? 86_400_000 : 0)
        cache.days = [:]
        #expect(!fixture.save(cache).catchUpRequired)
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        let report = fixture.fullReport(baseline)
        #expect(report.data.first?.unmeteredRequestCount == (startsBeforeWindow ? nil : 1))
        let cached = try #require(await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
            now: fixture.now,
            historyDays: 1,
            includePiSessions: false,
            requireCompleteHistory: true,
            scannerOptions: fixture.options,
            environment: [:]))
        #expect(cached.snapshot.daily.first?.coverageCounts == report.data.first?.coverageCounts)
        #expect(cached.snapshot.summary(forLastDays: 1, calendar: fixture.calendar).coverage.unmetered
            == (startsBeforeWindow ? 0 : 1))
        #expect(cached.snapshot.sessions.count == 1)
        #expect(cached.snapshot.detailsAreComplete)
        #expect(cached.snapshot.hasSettledMissingParentGap)
        #expect(!cached.snapshot.historyCoverageIsEstablished)
    }

    @Test(arguments: [false, true])
    func `missing parent forks retain unmetered coverage in project and session reports`(
        pending: Bool) async throws
    {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4, incomplete: pending)
        defer { fixture.remove() }
        var cache = fixture.canonical
        let path = try #require(cache.files.keys.min())
        cache.files[path]?.days = [:]
        cache.files[path]?.codexRows = []
        cache.files[path]?.forkedFromId = "missing-fixture-parent"
        cache.files[path]?.forkBaselineDependencyKey = "missing|fixture-parent"
        cache.files[path]?.codexSession?.startedAtUnixMs = cache.lastScanUnixMs
        cache.days = [:]
        for usage in cache.files.values {
            CostUsageScanner.applyFileDays(cache: &cache, fileDays: usage.days, sign: 1)
        }
        #expect(!fixture.save(cache).catchUpRequired)
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        try fixture.expectProjectionParity(baseline)
        let report = fixture.fullReport(baseline)
        #expect(report.data.first?.unmeteredRequestCount == 1)
        let cached = try #require(await fixture.cachedSnapshot(details: true))
        #expect(cached.snapshot.daily.first?.coverageCounts == report.data.first?.coverageCounts)
        #expect(cached.snapshot.summary(forLastDays: 1, calendar: fixture.calendar).coverage.unmetered == 1)
        #expect(!cached.snapshot.historyCoverageIsEstablished)
        #expect(cached.snapshot.historyScanIsPartial == !pending)
        #expect(cached.snapshot.hasSettledMissingParentGap == !pending)
        // Settled details carry the fork as unmetered coverage, so they replace older retained details.
        #expect(cached.snapshot.detailsAreComplete == !pending)
        let previous = try #require(CostUsageCodexPreviousReport(
            report: report,
            cache: cache,
            reportSinceKey: fixture.range.sinceKey,
            reportUntilKey: fixture.range.untilKey))
        #expect(previous.hasMissingParentGap(sinceKey: fixture.range.sinceKey, untilKey: fixture.range.untilKey))
        #expect(report.summary?.totalTokens == 52)
        let view = fixture.store.syncLoadCodexReport(range: fixture.range, cacheRoot: fixture.env.cacheRoot)
        let sessions = view.sessions(
            range: fixture.range,
            cacheRoot: fixture.env.cacheRoot,
            roots: CostUsageScanner.codexSessionsRoots(options: fixture.options))
        #expect(sessions.count == 2)
    }

    @Test
    func `empty and malformed file metadata preserve owner behavior`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        var file = try #require(await fixture.store.readSnapshot().files.first)
        file.scanState.detailsPayload = Data("malformed".utf8)
        #expect(await fixture.store.upsertFile(file))
        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        #expect(baseline.files.count == 1)
        try fixture.expectProjectionParity(baseline)

        let empty = try ReadWorkFixture(fileCount: 0, rowsPerFile: 0)
        defer { empty.remove() }
        try empty.expectProjectionParity(empty.canonical)
        let established = try #require(await empty.cachedSnapshot(details: true))
        #expect(established.snapshot.historyCoverageIsEstablished)
        #expect(established.snapshot.last30DaysTokens == 0)
        #expect(established.snapshot.last30DaysCostUSD == 0)
        let missingRoot = empty.env.root.appendingPathComponent("uninitialized-cache")
        let missing = CostUsageStoreAccess.readView(cacheRoot: missingRoot, calendar: empty.calendar, purpose: .status)
        #expect(missing.lastScanUnixMs == 0)
        #expect(!missing.historyCoverageIsEstablished(
            range: empty.range, rootsFingerprint: CostUsageScanner.codexRootsFingerprint(options: empty.options)))
    }
}

extension ReadWorkFixture {
    /// The pre-projection full-load path, including the fetcher's existing merge normalization.
    /// Full details are complete only when this fixture's scan is complete.
    func fullCachedSnapshot(cache: CostUsageCache? = nil) -> CostUsageTokenSnapshot {
        let roots = CostUsageScanner.codexSessionsRoots(options: self.options)
        let full = CostUsageScanner.codexCache(
            cache ?? CostUsageStoreAccess.read(
                cacheRoot: self.env.cacheRoot,
                home: self.env.codexStoreHome,
                calendar: self.calendar), scopedTo: roots)
        return CostUsageFetcher.tokenSnapshot(
            from: .merged([self.fullReport(full)]),
            now: self.now,
            historyDays: 1,
            calendar: self.calendar,
            historyCoverageIsEstablished: !self.incomplete,
            costProvenance: .listPriceEstimate,
            projects: CostUsageFetcher.mergedProjectBreakdowns(
                CostUsageScanner.buildCodexProjectBreakdownsFromCache(
                    cache: full, range: self.range, modelsDevCacheRoot: self.env.cacheRoot)),
            sessions: CostUsageScanner.buildCodexSessionBreakdownsFromCache(
                cache: full, range: self.range, modelsDevCacheRoot: self.env.cacheRoot, sessionRoots: roots),
            detailsAreComplete: !self.incomplete,
            updatedAt: self.now)
    }

    var range: CostUsageScanner.CostUsageDayRange {
        .init(since: self.now, until: self.now, calendar: self.calendar)
    }

    func fullReport(_ cache: CostUsageCache) -> CostUsageDailyReport {
        CostUsageScanner.buildCodexReportFromCache(
            cache: cache,
            range: self.range,
            modelsDevCacheRoot: self.env.cacheRoot)
    }

    func expectProjectionParity(_ baseline: CostUsageCache) throws {
        let roots = CostUsageScanner.codexSessionsRoots(options: self.options)
        let fingerprint = CostUsageScanner.codexRootsFingerprint(options: self.options)
        let scoped = CostUsageScanner.codexCache(baseline, scopedTo: roots)
        let pending = baseline.codexScanCatchUpPending == true || scoped.files.values.contains {
            $0.codexScanComplete == false || $0.hasBufferedCodexForkRetryLines
        }
        let expectedStatus = CostUsageFetcher.CodexScanCatchUpStatus(
            pending: pending,
            progressKey: CostUsageFetcher.codexScanProgressKey(cache: baseline, scopedFiles: scoped.files),
            processedBytes: baseline.codexScanProcessedBytes ?? 0,
            totalBytes: baseline.codexScanTotalBytes ?? 0,
            completedFiles: baseline.codexScanCompletedFiles ?? 0,
            totalFiles: baseline.codexScanTotalFiles ?? 0,
            staleSnapshotUpdatedAt: pending ? baseline.codexPreviousReport?.updatedAt : nil)
        for purpose in [CostUsageStoreReadPurpose.status, .activity, .report] {
            let view = purpose == .report
                ? self.store.syncLoadCodexReport(range: self.range, cacheRoot: self.env.cacheRoot)
                : self.store.syncLoadCodexReadView(calendar: self.calendar, purpose: purpose)
            #expect(view.catchUpStatus(roots: roots, rootsFingerprint: fingerprint) == expectedStatus)
            #expect(view.previousReport(range: self.range, rootsFingerprint: fingerprint)
                == CostUsageScanner.codexPreviousReport(
                    cache: baseline,
                    range: self.range,
                    rootsFingerprint: fingerprint))
            if purpose == .activity {
                #expect(view.scoped(to: roots).days == scoped.days)
            }
            if purpose == .report {
                let report = view.scoped(to: roots).dailyReport(range: self.range, cacheRoot: self.env.cacheRoot)
                let full = self.fullReport(scoped)
                #expect(report.data == full.data)
                #expect(report.hourly == full.hourly)
                #expect(report.quotaSlices == full.quotaSlices)
                #expect(report.summary.map(CostUsageCodexPreviousReport.Summary.init)
                    == full.summary.map(CostUsageCodexPreviousReport.Summary.init))
                #expect(view.projects(range: self.range, cacheRoot: self.env.cacheRoot)
                    == CostUsageScanner.buildCodexProjectBreakdownsFromCache(
                        cache: baseline, range: self.range, modelsDevCacheRoot: self.env.cacheRoot))
                #expect(view.sessions(range: self.range, cacheRoot: self.env.cacheRoot, roots: roots)
                    == CostUsageScanner.buildCodexSessionBreakdownsFromCache(
                        cache: baseline,
                        range: self.range,
                        modelsDevCacheRoot: self.env.cacheRoot,
                        sessionRoots: roots))
            }
        }
    }
}
