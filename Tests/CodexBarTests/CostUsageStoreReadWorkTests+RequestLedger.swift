import Foundation
import Testing
@testable import CodexBarCore

extension CostUsageStoreReadWorkTests {
    @Test
    func `status and activity read views omit the request ledger while reports and scans keep it`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 2)
        defer { fixture.remove() }
        let path = try #require(fixture.canonical.files.keys.min())
        let nowMs = Int64(fixture.now.timeIntervalSince1970 * 1000)
        var cache = fixture.canonical
        var usage = try #require(cache.files[path])
        usage.codexRows = (usage.codexRows ?? []).enumerated().map { index, row in
            CostUsageScanner.CodexUsageRow(
                day: row.day,
                model: row.model,
                turnID: row.turnID,
                eventIndex: row.eventIndex,
                timestampUnixMs: nowMs - 1000,
                input: row.input,
                cached: row.cached,
                output: row.output,
                knownCostNanos: row.knownCostNanos,
                pricingModel: row.pricingModel,
                pricingMode: row.pricingMode,
                responseID: "fixture-response-\(index)")
        }
        let turnID = try #require(usage.codexRows?.first?.turnID)
        var ledger = CostUsageScanner.CodexRequestLedgerState()
        ledger.responseIDs = ["fixture-response-0", "fixture-response-1"]
        ledger.mirroredResponses = ["fixture-snapshot-0": "fixture-response-0"]
        ledger.legacyRowIndices = ["fixture-legacy-0": 0]
        ledger.turnModels = [turnID: ReadWorkFixture.model]
        var performance = CostUsageScanner.CodexTurnPerformanceState()
        performance.reportedOutputTokens = 3
        performance.completion = .init(
            turnID: turnID,
            timestamp: "2026-08-01T12:00:00Z",
            completedAtUnixMs: nowMs,
            durationMilliseconds: 2000,
            firstTokenMilliseconds: 100,
            startedAtUnixMs: nowMs - 5000)
        ledger.turnPerformance = [turnID: performance]
        usage.codexRequestLedgerState = ledger
        cache.files[path] = usage
        #expect(!fixture.save(cache).catchUpRequired)
        let persisted = await fixture.store.readSnapshot()
        let scanned = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        // The stored full text of an earlier version is compacted on read.
        #expect(scanned.files[path]?.codexRequestLedgerState == ledger.compactingIdentities())
        #expect(ledger.compactingIdentities() != ledger)

        let reader = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var recordingHooks = CostUsageStoreTestHooks.current
        recordingHooks.readWorkRecorder = recorder
        try await CostUsageStoreTestHooks.$current.withValue(recordingHooks) {
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            let statusWork = recorder.snapshot()
            #expect(statusWork.fullRequestLedgerDecodeAttempts == 0)
            #expect(statusWork.turnPerformanceLedgerDecodeAttempts == 0)
            let retainedStatus = try #require(await reader.retainedCodexRead)
            #expect(retainedStatus.purpose == .status)
            #expect(retainedStatus.decoded.files.count == fixture.fileCount)
            #expect(retainedStatus.decoded.files.values.allSatisfy { $0.codexRequestLedgerState == nil })

            recorder.reset()
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .activity)
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .activity)
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            let activityWork = recorder.snapshot()
            #expect(activityWork.fullRequestLedgerDecodeAttempts == 0)
            #expect(activityWork.turnPerformanceLedgerDecodeAttempts == 0)
            let retainedActivity = try #require(await reader.retainedCodexRead)
            #expect(retainedActivity.purpose == .activity)
            #expect(retainedActivity.decoded.files.values.allSatisfy { $0.codexRequestLedgerState == nil })

            // A ledger-stripped warm view must never satisfy a report request.
            #expect(!CostUsageStoreReadPurpose.status.includes(.report))
            #expect(!CostUsageStoreReadPurpose.activity.includes(.report))
            recorder.reset()
            let roots = CostUsageScanner.codexSessionsRoots(options: fixture.options)
            let report = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .report).scoped(to: roots)
            let reportWork = recorder.snapshot()
            #expect(reportWork.fullRequestLedgerDecodeAttempts == 0)
            #expect(reportWork.turnPerformanceLedgerDecodeAttempts == 1)
            let projections = report.reports(range: fixture.range, cacheRoot: fixture.env.cacheRoot, roots: roots)
            let expected = CostUsageScanner.buildCodexReportProjectionsFromCache(
                cache: CostUsageScanner.codexCache(scanned, scopedTo: roots),
                range: fixture.range,
                modelsDevCacheRoot: fixture.env.cacheRoot,
                sessionRoots: roots)
            #expect(projections.daily.data == expected.daily.data)
            #expect(projections.sessions == expected.sessions)
            #expect(projections.sessions.contains { !$0.turnPerformanceSamples.isEmpty })
            #expect(await reader.retainedCodexRead?.purpose == .activity)

            recorder.reset()
            #expect(reader.syncLoadCodexCache(calendar: fixture.calendar).files[path]?
                .codexRequestLedgerState == ledger.compactingIdentities())
            let fullWork = recorder.snapshot()
            #expect(fullWork.fullRequestLedgerDecodeAttempts == 1)
            #expect(fullWork.turnPerformanceLedgerDecodeAttempts == 0)
        }
        #expect(await fixture.store.readSnapshot() == persisted)
    }

    @Test(arguments: SnapshotReadState.allCases)
    func `codex report views avoid repeated file reads and reuse the shared read store`(
        state: SnapshotReadState) async throws
    {
        let pending = state != .complete
        let retainedReport = state == .retainedReport
        let fixture = try ReadWorkFixture(fileCount: 4, rowsPerFile: 4, incomplete: pending)
        defer { fixture.remove() }
        let path = try #require(fixture.canonical.files.keys.min())
        let nowMs = Int64(fixture.now.timeIntervalSince1970 * 1000)
        var cache = fixture.canonical
        var usage = try #require(cache.files[path])
        usage.codexRows = (usage.codexRows ?? []).enumerated().map { index, row in
            CostUsageScanner.CodexUsageRow(
                day: row.day,
                model: row.model,
                turnID: row.turnID,
                eventIndex: row.eventIndex,
                timestampUnixMs: nowMs - 1000,
                input: row.input,
                cached: row.cached,
                output: row.output,
                knownCostNanos: row.knownCostNanos,
                pricingModel: row.pricingModel,
                pricingMode: row.pricingMode,
                responseID: "report-reuse-response-\(index)")
        }
        let turnID = try #require(usage.codexRows?.first?.turnID)
        var ledger = CostUsageScanner.CodexRequestLedgerState()
        ledger.responseIDs = Set((0..<4).map { "report-reuse-response-\($0)" })
        ledger.mirroredResponses = Dictionary(
            uniqueKeysWithValues: (0..<128).map { ("snapshot-\($0)", "report-reuse-response-0") })
        var performance = CostUsageScanner.CodexTurnPerformanceState()
        performance.reportedOutputTokens = 3
        performance.completion = .init(
            turnID: turnID,
            timestamp: "2026-08-01T12:00:00Z",
            completedAtUnixMs: nowMs,
            durationMilliseconds: 2000,
            firstTokenMilliseconds: 100,
            startedAtUnixMs: nowMs - 5000)
        ledger.turnPerformance = [turnID: performance]
        usage.codexRequestLedgerState = ledger
        cache.files[path] = usage
        if retainedReport {
            var previousCache = cache
            previousCache.lastScanUnixMs -= 60000
            cache.codexPreviousReport = CostUsageCodexPreviousReport(
                report: fixture.fullReport(cache),
                cache: previousCache,
                reportSinceKey: fixture.range.sinceKey,
                reportUntilKey: fixture.range.untilKey)
        }
        #expect(!fixture.save(cache).catchUpRequired)
        let persisted = await fixture.store.readSnapshot()
        let canonical = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        let expectedFull = fixture.fullCachedSnapshot(cache: canonical)

        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var recordingHooks = CostUsageStoreTestHooks.current
        recordingHooks.readWorkRecorder = recorder
        try await CostUsageStoreTestHooks.$current.withValue(recordingHooks) {
            let first = try #require(await fixture.cachedSnapshot(details: true))
            let firstWork = recorder.snapshot()
            #expect(first.snapshot.daily == expectedFull.daily)
            #expect(first.snapshot.projects == (retainedReport ? [] : expectedFull.projects))
            #expect(first.snapshot.sessions == (retainedReport ? [] : expectedFull.sessions))
            #expect(first.snapshot.sessions.contains { !$0.turnPerformanceSamples.isEmpty } == !retainedReport)
            #expect(firstWork.fileRows == fixture.fileCount)
            #expect(firstWork.fileDetailsDecodeAttempts == fixture.fileCount)
            #expect(firstWork.fullRequestLedgerDecodeAttempts == 0)
            #expect(firstWork.turnPerformanceLedgerDecodeAttempts == (retainedReport ? 0 : 1))
            #expect(firstWork.readViewConversions == 1)
            #expect(firstWork.readViewConversionsInTransaction == 0)
            #expect(firstWork.retryPresenceRows == (pending ? 1 : 0))
            #expect(firstWork.usageRowDecodeAttempts == (retainedReport ? 0 : fixture.rowCount))
            #expect(firstWork.integrityChecks == 1)

            // Re-reading reuses the shared read store without repeating integrity checks.
            recorder.reset()
            let second = try #require(await fixture.cachedSnapshot(details: true))
            let secondWork = recorder.snapshot()
            #expect(second.snapshot == first.snapshot)
            #expect(secondWork.integrityChecks == 0)
            #expect(secondWork.readViewConversions == 1)
            if retainedReport {
                #expect(secondWork.fileRows == 0)
                #expect(secondWork.cacheConversions == 0)
                #expect(secondWork.usageRowDecodeAttempts == 0)
            } else {
                #expect(secondWork.fileRows == fixture.fileCount)
                #expect(secondWork.fileDetailsDecodeAttempts == fixture.fileCount)
            }

            // Requiring complete history while pending must not decode full usage rows only to discard them.
            recorder.reset()
            let strict = await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
                now: fixture.now,
                historyDays: 1,
                includePiSessions: false,
                requireCompleteHistory: true,
                scannerOptions: fixture.options)
            let strictWork = recorder.snapshot()
            #expect((strict == nil) == pending)
            #expect(strictWork.integrityChecks == 0)
            #expect(strictWork.usageRowDecodeAttempts == (pending ? 0 : fixture.rowCount))

            // External writes invalidate the warm retained read state on the shared read store.
            // Target fixture-session-1, which has scan_complete = 1 in all three states.
            let writer = try BaselineSQLiteConnection(url: fixture.store.databaseURL)
            try writer.execute("UPDATE files SET scan_complete = 0 WHERE session_id = 'fixture-session-1'")
            recorder.reset()
            let invalidated = await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
                now: fixture.now,
                historyDays: 1,
                includePiSessions: false,
                requireCompleteHistory: true,
                scannerOptions: fixture.options)
            #expect(invalidated == nil)
            #expect(recorder.snapshot().fileRows == fixture.fileCount)
        }

        // Restore untouched snapshot expectations on a separate unmodified assertion check.
        #expect(persisted.files.count == fixture.fileCount)
    }

    @Test
    func `status activity and report views do not decode unused request ledger fields`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 2)
        defer { fixture.remove() }
        let path = try #require(fixture.canonical.files.keys.min())
        let nowMs = Int64(fixture.now.timeIntervalSince1970 * 1000)
        var cache = fixture.canonical
        var usage = try #require(cache.files[path])
        usage.codexRows = (usage.codexRows ?? []).enumerated().map { index, row in
            CostUsageScanner.CodexUsageRow(
                day: row.day,
                model: row.model,
                turnID: row.turnID,
                eventIndex: row.eventIndex,
                timestampUnixMs: nowMs - 1000,
                input: row.input,
                cached: row.cached,
                output: row.output,
                knownCostNanos: row.knownCostNanos,
                pricingModel: row.pricingModel,
                pricingMode: row.pricingMode,
                responseID: "lazy-ledger-response-\(index)")
        }
        let turnID = try #require(usage.codexRows?.first?.turnID)
        var ledger = CostUsageScanner.CodexRequestLedgerState()
        ledger.responseIDs = ["lazy-ledger-response-0", "lazy-ledger-response-1"]
        ledger.mirroredResponses = ["lazy-snapshot-0": "lazy-ledger-response-0"]
        var performance = CostUsageScanner.CodexTurnPerformanceState()
        performance.reportedOutputTokens = 3
        performance.completion = .init(
            turnID: turnID,
            timestamp: "2026-08-01T12:00:00Z",
            completedAtUnixMs: nowMs,
            durationMilliseconds: 2000,
            firstTokenMilliseconds: 100,
            startedAtUnixMs: nowMs - 5000)
        ledger.turnPerformance = [turnID: performance]
        usage.codexRequestLedgerState = ledger
        cache.files[path] = usage
        #expect(!fixture.save(cache).catchUpRequired)

        let baseline = fixture.store.syncLoadCodexCache(calendar: fixture.calendar)
        let roots = CostUsageScanner.codexSessionsRoots(options: fixture.options)
        let expected = CostUsageScanner.buildCodexReportProjectionsFromCache(
            cache: CostUsageScanner.codexCache(baseline, scopedTo: roots),
            range: fixture.range,
            modelsDevCacheRoot: fixture.env.cacheRoot,
            sessionRoots: roots)
        #expect(expected.sessions.contains { !$0.turnPerformanceSamples.isEmpty })

        // Replace scanner-only `mirroredResponses` in the persisted details JSON with a non-object sentinel
        // while keeping `turnPerformance` intact. Any reader that skips scanner-only ledger fields succeeds;
        // any reader decoding full `CodexRequestLedgerState` throws and drops the file.
        var file = try #require(await fixture.store.readSnapshot().files.first { $0.path == path })
        let detailsData = try #require(file.scanState.detailsPayload)
        var detailsJSON = try #require(try JSONSerialization.jsonObject(with: detailsData) as? [String: Any])
        var ledgerJSON = try #require(detailsJSON["requestLedgerState"] as? [String: Any])
        ledgerJSON["mirroredResponses"] = 12345
        detailsJSON["requestLedgerState"] = ledgerJSON
        file.scanState.detailsPayload = try JSONSerialization.data(withJSONObject: detailsJSON)
        #expect(await fixture.store.upsertFile(file))

        let reader = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
        let statusView = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
        let retainedStatus = try #require(await reader.retainedCodexRead)
        #expect(retainedStatus.decoded.files[path] != nil)
        #expect(retainedStatus.decoded.files[path]?.codexRequestLedgerState == nil)
        #expect(statusView.hasPendingScan == false)

        let activityView = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .activity)
        let retainedActivity = try #require(await reader.retainedCodexRead)
        #expect(retainedActivity.decoded.files[path] != nil)
        #expect(retainedActivity.decoded.files[path]?.codexRequestLedgerState == nil)
        #expect(activityView.days == baseline.days)

        let reportView = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .report).scoped(to: roots)
        let projections = reportView.reports(range: fixture.range, cacheRoot: fixture.env.cacheRoot, roots: roots)
        #expect(projections.daily.data == expected.daily.data)
        #expect(projections.sessions == expected.sessions)
        #expect(projections.sessions.contains { !$0.turnPerformanceSamples.isEmpty })

        // Single-session details also opt out of ledger decoding.
        let snapshot = await fixture.store.readSnapshot()
        let decodedWithoutLedger = CostUsageStore.decodeCodexCache(
            from: snapshot,
            recorder: nil,
            requestLedgerDecodeMode: .omit)
        #expect(decodedWithoutLedger.files[path] != nil)
        #expect(decodedWithoutLedger.files[path]?.codexRequestLedgerState == nil)
    }
}
