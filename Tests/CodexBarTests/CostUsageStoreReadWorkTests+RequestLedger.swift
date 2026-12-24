import Foundation
import Testing
@testable import CodexBarCore

extension CostUsageStoreReadWorkTests {
    @Test
    func `read views and scans leave the request ledgers in the store`() async throws {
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
        #expect(scanned.files[path]?.codexRequestLedgerState == ledger)

        let reader = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var recordingHooks = CostUsageStoreTestHooks.current
        recordingHooks.readWorkRecorder = recorder
        try await CostUsageStoreTestHooks.$current.withValue(recordingHooks) {
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            let statusWork = recorder.snapshot()
            #expect(statusWork.requestLedgerRows == 0)
            let retainedStatus = try #require(await reader.retainedCodexRead)
            #expect(retainedStatus.purpose == .status)
            #expect(retainedStatus.decoded.files.count == fixture.fileCount)
            #expect(retainedStatus.decoded.files.values.allSatisfy { $0.codexRequestLedgerState == nil })

            recorder.reset()
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .activity)
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .activity)
            _ = reader.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .status)
            let activityWork = recorder.snapshot()
            #expect(activityWork.requestLedgerRows == 0)
            let retainedActivity = try #require(await reader.retainedCodexRead)
            #expect(retainedActivity.purpose == .activity)
            #expect(retainedActivity.decoded.files.values.allSatisfy { $0.codexRequestLedgerState == nil })

            // A warm view without event history must never satisfy a report request.
            #expect(!CostUsageStoreReadPurpose.status.includes(.report))
            #expect(!CostUsageStoreReadPurpose.activity.includes(.report))
            recorder.reset()
            let roots = CostUsageScanner.codexSessionsRoots(options: fixture.options)
            let report = reader.syncLoadCodexReport(
                range: fixture.range, cacheRoot: fixture.env.cacheRoot).scoped(to: roots)
            let reportWork = recorder.snapshot()
            #expect(reportWork.requestLedgerRows == 0)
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
                .codexRequestLedgerState == ledger)
            #expect(recorder.snapshot().requestLedgerRows == 1)

            recorder.reset()
            let load = reader.syncLoadCodexScan(calendar: fixture.calendar)
            #expect(load.cache.files[path]?.codexRequestLedger == .stored)
            #expect(load.cache.files[path]?.codexTurnPerformance == ledger.turnPerformance)
            #expect(recorder.snapshot().requestLedgerRows == 0)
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
            #expect(firstWork.requestLedgerRows == 0)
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
    func `a save moves the request ledgers of an earlier version out of the file details`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 2)
        defer { fixture.remove() }
        let path = try #require(fixture.canonical.files.keys.min())
        var ledger = CostUsageScanner.CodexRequestLedgerState()
        ledger.responseIDs = ["earlier-version-response-identifier"]
        ledger.mirroredResponses = ["earlier-version-snapshot-identifier": "earlier-version-response-identifier"]
        ledger.turnPerformance = ["turn": CostUsageScanner.CodexTurnPerformanceState()]
        var file = try #require(await fixture.store.readSnapshot().files.first { $0.path == path })
        let stored = try #require(file.scanState.detailsPayload)
        var details = try #require(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        details["requestLedgerState"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger))
        file.scanState.detailsPayload = try JSONSerialization.data(withJSONObject: details)
        #expect(await fixture.store.upsertFile(file))

        let reader = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
        let load = reader.syncLoadCodexScan(calendar: fixture.calendar)
        #expect(load.cache.files[path]?.codexRequestLedgerState == ledger.compactingIdentities())
        #expect(ledger.compactingIdentities() != ledger)
        #expect(!reader.syncSaveCodexCache(
            load.cache,
            calendar: fixture.calendar,
            requestedScanWindow: (sinceKey: fixture.range.scanSinceKey, untilKey: fixture.range.scanUntilKey),
            unloadedTokenSnapshotPaths: load.unloadedTokenSnapshotPaths,
            skipIdenticalContent: true,
            receipt: load.receipt).catchUpRequired)

        let moved = try #require(await reader.readSnapshot().files.first { $0.path == path })
        let movedPayload = try #require(moved.scanState.detailsPayload)
        let movedDetails = try JSONDecoder().decode(CostUsageStore.StoredFileDetails.self, from: movedPayload)
        #expect(movedDetails.requestLedgerState == nil)
        #expect(movedDetails.hasRequestLedger == true)
        let reopened = CostUsageStore(cacheRoot: fixture.env.cacheRoot, home: fixture.env.codexStoreHome)
        #expect(reopened.syncLoadCodexScan(calendar: fixture.calendar).cache.files[path]?
            .codexRequestLedger == .stored)
        #expect(reopened.syncLoadCodexCache(calendar: fixture.calendar).files[path]?
            .codexRequestLedgerState == ledger.compactingIdentities())
    }

    @Test(arguments: [false, true])
    func `only a session that grew loads its request ledger`(lost: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 10)
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0
        func lines(_ session: String, _ responses: ClosedRange<Int>, header: Bool) throws -> String {
            let timestamp = env.isoString(for: day)
            let head: [[String: Any]] = [
                ["type": "session_meta", "timestamp": timestamp, "payload": ["id": session, "session_id": session]],
                ["type": "turn_context", "timestamp": timestamp, "payload": ["model": "gpt-5.4", "turn_id": "turn"]],
            ]
            return try env.jsonl((header ? head : []) + responses.map { index in
                ["type": "token_usage_record", "timestamp": timestamp, "payload": [
                    "thread_id": session, "session_id": session, "turn_id": "turn",
                    "response_id": "\(session)-response-\(index)",
                    "usage": ["input_tokens": 100, "cached_input_tokens": 0, "output_tokens": 10],
                    "thread_token_usage": [
                        "input_tokens": 100 * index, "cached_input_tokens": 0, "output_tokens": 10 * index,
                    ],
                ]]
            })
        }
        func total(_ options: CostUsageScanner.Options) -> Int? {
            CostUsageScanner.loadDailyReport(provider: .codex, since: day, until: day, now: day, options: options)
                .data.first?.totalTokens
        }
        let grown = try env.writeCodexSessionFile(
            day: day, filename: "grown.jsonl", contents: lines("grown", 1...2, header: true))
        _ = try env.writeCodexSessionFile(
            day: day, filename: "settled.jsonl", contents: lines("settled", 1...2, header: true))
        #expect(total(options) == 440)

        let store = CostUsageStore(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(store.syncLoadCodexCache(calendar: .current).files.values.allSatisfy {
            $0.codexRequestLedgerState?.responseIDs.count == 2
        })
        if lost {
            try BaselineSQLiteConnection(url: store.databaseURL).execute("DELETE FROM request_ledgers")
        }
        let handle = try FileHandle(forWritingTo: grown)
        try handle.seekToEnd()
        // The first of the appended requests is a copy of one that already counts.
        try handle.write(contentsOf: Data(lines("grown", 2...3, header: false).utf8))
        try handle.close()

        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: store.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder
        CostUsageStoreTestHooks.$current.withValue(hooks) {
            #expect(total(options) == 550)
        }
        #expect(recorder.snapshot().requestLedgerRows == (lost ? 0 : 1))
    }
}
