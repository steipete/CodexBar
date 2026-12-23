import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
@Suite(.serialized)
struct UsageStoreCodexCostCatchUpPublicationTests {
    @Test
    func `automatic discovery publishes fresh today before the next scheduling sleep`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let now = try env.makeLocalNoon(year: 2026, month: 10, day: 3)
        let iso = env.isoString(for: now)
        let today = try env.writeCodexSessionFile(
            day: now,
            filename: "rollout-today.jsonl",
            contents: """
            {"type":"session_meta","timestamp":"\(iso)","payload":{"session_id":"today"}}
            {"type":"turn_context","timestamp":"\(iso)","payload":{"model":"openai/gpt-5.2-codex"}}
            \(Self.tokenRecord(iso: iso, input: 100))

            """)
        for index in 0..<1600 {
            _ = try env.writeCodexSessionFile(
                day: now.addingTimeInterval(-86400),
                filename: "rollout-history-\(index).jsonl",
                contents: "{\"type\":\"session_meta\",\"payload\":{\"session_id\":\"history-\(index)\"}}\n")
        }
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        let initial = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: now,
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: options)
        #expect(initial.historyCoverageIsEstablished)
        #expect(initial.last30DaysTokens == 100)
        // A pricing refresh starts the same durable migration/discovery queue as the reported corpus.
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        cache.codexPricingKey = "previous-pricing-generation"
        CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        try Self.append(Self.tokenRecord(iso: iso, input: 200), to: today)
        let instant = ContinuousClock.now
        options.codexScanBudgetForTesting = .init(
            maxFileBytes: 0, maxBytesPerRefresh: 0, maxDuration: 2, now: { instant })
        options.maxCodexScanDurationPerRefresh = 2
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex,
            since: now.addingTimeInterval(-29 * 86400),
            until: now,
            now: now.addingTimeInterval(1),
            options: options)
        cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.codexScanCatchUpPending == true)
        #expect(cache.codexActiveLookbackState?.currentWindowNextDayKeyByRoot?.isEmpty == false)
        _ = try env.writeCodexSessionFile(
            day: now,
            filename: "rollout-fresh-today.jsonl",
            contents: """
            {"type":"session_meta","timestamp":"\(iso)","payload":{"session_id":"fresh-today"}}
            {"type":"turn_context","timestamp":"\(iso)","payload":{"model":"openai/gpt-5.2-codex"}}
            \(Self.tokenRecord(iso: iso, input: 50))

            """)
        let scanOptions = options
        let fetcher = CostUsageFetcher(scannerOptions: scanOptions)
        let store = try Self.makeStore(suite: "discovery-scheduling", costUsageFetcher: fetcher)
        defer { store.cancelCodexCostCatchUp() }
        store.settings.backgroundWorkLowPowerModePreference = .off
        store.publishTokenSnapshot(initial, for: .codex)
        store._test_widgetSnapshotSaveOverride = { _ in }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, days in
            await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
                now: now.addingTimeInterval(2),
                historyDays: days,
                includePiSessions: false,
                requireCompleteHistory: true,
                scannerOptions: scanOptions)
                .map { ($0.snapshot, $0.lastRefreshAt, $0.staleSnapshotUpdatedAt) }
        }
        var advances = 0
        store._test_codexCostCatchUpActiveDuration = 0.1
        store._test_codexCostCatchUpAdvanceOverride = { _, _, days in
            advances += 1
            return try await fetcher.advanceCodexScanCatchUp(now: now.addingTimeInterval(2), historyDays: days).value
        }
        var scheduledDelay: TimeInterval = 0
        store._test_codexCostCatchUpSleepOverride = { delay in
            scheduledDelay += delay
            if advances >= 8 { throw CancellationError() }
        }
        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value
        #expect(advances > 1 && advances <= 8)
        #expect(scheduledDelay == 0)
        let published = try #require(store.tokenSnapshot(for: .codex))
        #expect(published.last30DaysTokens == 250)
        #expect(published.historyCoverageIsEstablished)
        #expect(!published.historyScanIsPartial)
        #expect(store.codexCostCatchUpActivity?.phase == .complete)
    }

    @Test
    func `completed catch-up publishes its cached report without scanning later growth`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let now = Date()
        let iso = env.isoString(for: now)
        let url = try env.writeCodexSessionFile(
            day: now,
            filename: "rollout-publication.jsonl",
            contents: """
            {"type":"session_meta","timestamp":"\(iso)","payload":{"session_id":"publication-test"}}
            {"type":"turn_context","timestamp":"\(iso)","payload":{"model":"openai/gpt-5.2-codex"}}
            \(Self.tokenRecord(iso: iso, input: 100))

            """)
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            claudeProjectsRoots: nil,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        let initial = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: now,
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: options)
        #expect(initial.last30DaysTokens == 100)
        #expect(initial.historyCoverageIsEstablished)

        let store = try Self.makeStore(suite: "real-cache")
        defer { store.cancelCodexCostCatchUp() }
        store.publishTokenSnapshot(initial, for: .codex)
        store._setSnapshotForTesting(UsageSnapshot(primary: nil, secondary: nil, updatedAt: now), provider: .codex)
        var widgetSnapshots: [WidgetSnapshot] = []
        store._test_widgetSnapshotSaveOverride = { widgetSnapshots.append($0) }
        defer { store._test_widgetSnapshotSaveOverride = nil }
        var scanLoads = 0
        let scannerOptions = options
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, _, _, _ in
            scanLoads += 1
            return try await CostUsageFetcher.loadTokenSnapshot(
                provider: .codex,
                environment: [:],
                now: now.addingTimeInterval(2),
                allowPricingRefresh: false,
                includePiSessions: false,
                scannerOptions: scannerOptions)
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, days in
            await CostUsageFetcher.loadCachedCodexTokenSnapshotResult(
                now: now.addingTimeInterval(2),
                historyDays: days,
                includePiSessions: false,
                requireCompleteHistory: true,
                scannerOptions: scannerOptions)
                .map { ($0.snapshot, $0.lastRefreshAt, $0.staleSnapshotUpdatedAt) }
        }
        var didAdvance = false
        var completedOffset: Int64?
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(pending: !didAdvance, progressKey: "status")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            try Self.append(Self.tokenRecord(iso: iso, input: 200), to: url)
            let completed = try await CostUsageFetcher.loadTokenSnapshot(
                provider: .codex,
                environment: [:],
                now: now.addingTimeInterval(1),
                allowPricingRefresh: false,
                includePiSessions: false,
                scannerOptions: scannerOptions)
            #expect(completed.last30DaysTokens == 200)
            #expect(completed.historyCoverageIsEstablished)
            completedOffset = try #require(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
                .files[url.path]?
                .parsedBytes)
            didAdvance = true
            // Growth after completion belongs to the next refresh, not the publication handoff.
            try Self.append(Self.tokenRecord(iso: iso, input: 300), to: url)
            return CostUsageFetcher.CodexScanCatchUpStatus(pending: false, progressKey: "completed")
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value

        #expect(scanLoads == 0)
        #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == 200)
        let tokenUpdatedAt = try #require(store.tokenSnapshot(for: .codex)?.updatedAt)
        #expect(abs(tokenUpdatedAt.timeIntervalSince(now.addingTimeInterval(1))) < 0.002)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == 3)
        let widget = try #require(widgetSnapshots.last?.entries.first { $0.provider == .codex })
        #expect(widget.tokenUsage?.last30DaysTokens == 200)
        #expect(widget.tokenUsage?.updatedAt == tokenUpdatedAt)
        #expect(CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome).files[url.path]?
            .parsedBytes == completedOffset)

        let next = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: now.addingTimeInterval(3),
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: scannerOptions)
        #expect(next.last30DaysTokens == 300)
        #expect(next.historyCoverageIsEstablished)
    }

    @Test
    func `finished file rows update a partial card while older discovery still prevents final coverage`() async throws {
        let store = try Self.makeStore(suite: "finished-files")
        let now = Date()
        let partial = Self.snapshot(tokens: 13, now: now.addingTimeInterval(-60), complete: false)
        store.publishTokenSnapshot(partial, for: .codex)
        store._test_widgetSnapshotSaveOverride = { _ in }
        var advanced = false
        store._test_codexCostCatchUpActiveDuration = 2
        store._test_codexCostCatchUpStatusOverride = { _ in
            .init(
                pending: true,
                progressKey: advanced ? "history" : "first",
                completedFiles: advanced ? 359 : 1,
                totalFiles: 359)
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            guard advanced else { return nil }
            return (Self.snapshot(tokens: 52, now: now, complete: false), now, nil)
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanced = true
            return .init(pending: true, progressKey: "history", completedFiles: 359, totalFiles: 359)
        }
        store._test_codexCostCatchUpSleepOverride = { delay in
            if delay > 0 { throw CancellationError() }
        }
        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value
        let current = try #require(store.tokenSnapshot(for: .codex))
        #expect(current.last30DaysTokens == 52)
        #expect(!current.historyIsFullyScanned)
        #expect(store.lastTokenFetchAt[.codex] == nil)
    }

    @Test
    func `a ledger completed before the worker starts replaces the first partial estimate`() async throws {
        let store = try Self.makeStore(suite: "finished-before-start")
        let now = Date()
        let partial = Self.snapshot(tokens: 13, now: now.addingTimeInterval(-60), complete: false)
        store.publishTokenSnapshot(partial, for: .codex)
        store._test_widgetSnapshotSaveOverride = { _ in }
        store._test_codexCostCatchUpStatusOverride = { _ in
            .init(pending: false, progressKey: "done", completedFiles: 359, totalFiles: 359)
        }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            (Self.snapshot(tokens: 52, now: now), now, nil)
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            Issue.record("An already completed ledger must not trigger another scan")
            return .init(pending: false, progressKey: "unexpected")
        }

        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value
        let current = try #require(store.tokenSnapshot(for: .codex))
        #expect(current.last30DaysTokens == 52)
        #expect(current.historyIsFullyScanned)
        #expect(store.codexCostCatchUpActivity?.phase == .complete)
    }

    @Test(arguments: ["missing", "pending", "incomplete"])
    func `unavailable completed history preserves prior publication and freshness`(kind: String) async throws {
        let store = try Self.makeStore(suite: "unavailable-\(kind)")
        let oldTime = Date().addingTimeInterval(-3600)
        let initial = Self.snapshot(tokens: 100, now: oldTime)
        store.publishTokenSnapshot(initial, for: .codex)
        store.lastTokenFetchAt[.codex] = oldTime
        store.tokenErrors[.codex] = "existing error"
        Self.stubCompletion(on: store)
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            if kind == "missing" {
                return nil
            }
            return (
                Self.snapshot(tokens: 200, now: oldTime, complete: kind != "incomplete"),
                nil,
                kind == "pending" ? oldTime : nil)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value

        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == 1)
        #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == 100)
        #expect(store.lastTokenFetchAt[.codex] == oldTime)
        #expect(store.tokenErrors[.codex] == "existing error")
        #expect(store.codexCostCatchUpActivity?.phase == .paused)
        guard case .error = store.codexCostCatchUpActivity?.pauseReason else {
            Issue.record("Expected unavailable-history pause")
            return
        }
    }

    @Test(arguments: [false, true])
    func `foreground publication supersedes both successful and unavailable cached reads`(
        unavailable: Bool) async throws
    {
        let store = try Self.makeStore(suite: "foreground-\(unavailable)")
        let now = Date()
        store.publishTokenSnapshot(Self.snapshot(tokens: 100, now: now), for: .codex)
        Self.stubCompletion(on: store)
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            store.publishTokenSnapshot(Self.snapshot(tokens: 300, now: now), for: .codex)
            store.tokenErrors[.codex] = "foreground error"
            if unavailable {
                return nil
            }
            return (Self.snapshot(tokens: 200, now: now), now, nil)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value

        #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == 300)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == 2)
        #expect(store.tokenErrors[.codex] == "foreground error")
        #expect(store.codexCostCatchUpActivity?.pauseReason == nil)
    }

    @Test(arguments: ["stop", "window", "disabled"])
    func `obsolete completion cannot publish after its context changes`(change: String) async throws {
        let store = try Self.makeStore(suite: "context-\(change)")
        let now = Date()
        store.publishTokenSnapshot(Self.snapshot(tokens: 100, now: now), for: .codex)
        Self.stubCompletion(on: store)
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            switch change {
            case "stop": store.stopCodexCostCatchUp()
            case "window": store.settings.costUsageHistoryDays = 7
            default: store.settings.costUsageEnabled = false
            }
            return (Self.snapshot(tokens: 200, now: now), now, nil)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value

        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == 1)
        #expect(store.tokenErrors[.codex] == nil)
    }

    @Test(arguments: [0, 50])
    func `completed history permits downward reconciliation without inventing refresh time`(tokens: Int) async throws {
        let store = try Self.makeStore(suite: "reconcile-\(tokens)")
        let oldTime = Date().addingTimeInterval(-3600)
        store.publishTokenSnapshot(Self.snapshot(tokens: 100, now: oldTime), for: .codex)
        store.lastTokenFetchAt[.codex] = oldTime
        Self.stubCompletion(on: store)
        var reads = 0
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            reads += 1
            if reads == 2 { #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == 200) }
            return (Self.snapshot(tokens: reads == 1 ? 200 : tokens, now: oldTime), nil, nil)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value

        #expect(reads == 2)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == 3)
        #expect(store.lastTokenFetchAt[.codex] == oldTime)
        if tokens == 0 {
            #expect(store.tokenSnapshot(for: .codex) == nil)
        } else {
            #expect(store.tokenSnapshot(for: .codex)?.last30DaysTokens == tokens)
            #expect(store.tokenSnapshot(for: .codex)?.updatedAt == oldTime)
        }
    }

    @Test
    func `catch-up publishes recovered temporal evidence with unchanged daily totals`() async throws {
        let store = try Self.makeStore(suite: "temporal-evidence")
        let now = Date()
        let previous = Self.snapshot(tokens: 100, now: now)
        let recovered = CostUsageTokenSnapshot(
            sessionTokens: previous.sessionTokens,
            sessionCostUSD: previous.sessionCostUSD,
            last30DaysTokens: previous.last30DaysTokens,
            last30DaysCostUSD: previous.last30DaysCostUSD,
            daily: previous.daily,
            quotaSlices: [.init(
                timestamp: now.addingTimeInterval(-1800),
                totalTokens: 100,
                costUSD: 0,
                costIsComplete: false)],
            updatedAt: now)
        store.publishTokenSnapshot(previous, for: .codex)
        Self.stubCompletion(on: store)
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in (recovered, now, nil) }
        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value
        #expect(store.tokenSnapshot(for: .codex)?.quotaSlices == recovered.quotaSlices)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) > 1)
    }

    @Test
    func `completed catch-up remains native only when Pi owns history and no Pi cache exists`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let now = Date()
        let iso = env.isoString(for: now)
        _ = try env.writeCodexSessionFile(
            day: now,
            filename: "rollout-pi-owned-publication.jsonl",
            contents: """
            {"type":"session_meta","timestamp":"\(iso)","payload":{"session_id":"pi-owned-publication"}}
            {"type":"turn_context","timestamp":"\(iso)","payload":{"model":"openai/gpt-5.2-codex"}}
            \(Self.tokenRecord(iso: iso, input: 100))

            """)
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        let expected = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: now,
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: options)
        #expect(expected.last30DaysTokens == 100)
        #expect(expected.historyCoverageIsEstablished)
        let piCacheURL = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot)
        #expect(!FileManager.default.fileExists(atPath: piCacheURL.path))

        let store = try Self.makeStore(
            suite: "pi-owned-native-cache",
            costUsageFetcher: CostUsageFetcher(scannerOptions: options))
        defer { store.cancelCodexCostCatchUp() }
        store.settings.codexLocalSessionCostLedgerEnabled = true
        store.settings.costUsageBucketTimeZoneIdentifier = options.calendar.timeZone.identifier
        let piMetadata = try #require(ProviderRegistry.shared.metadata[.pi])
        store.settings.setProviderEnabled(provider: .pi, metadata: piMetadata, enabled: true)
        #expect(!store.shouldIncludePiSessionsInTokenSnapshot(for: .codex))
        store._test_piHistoryScopeResolver = { _ in
            Issue.record("A native-only Codex completion must not resolve Pi processes or roots")
            return "unexpected-pi-scope"
        }
        store._test_widgetSnapshotSaveOverride = { _ in }
        store.publishTokenSnapshot(
            Self.snapshot(tokens: 1, now: now.addingTimeInterval(-3600)),
            for: .codex,
            accounting: .nativeOnly)
        Self.stubCompletion(on: store)
        // Leave the cached loader override unset: this must exercise the production
        // completed-cache helper and its forwarded includePiSessions policy.
        #expect(store._test_cachedCodexTokenSnapshotLoaderOverride == nil)

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        await store.codexCostCatchUpTask?.value
        await store.widgetSnapshotPersistTask?.value

        let publication = try #require(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .codex))
        let completed = try #require(publication.snapshot)
        #expect(completed.last30DaysTokens == 100)
        #expect(completed.historyCoverageIsEstablished)
        #expect(completed.hourly == expected.hourly)
        #expect(completed.quotaSlices == expected.quotaSlices)
        #expect(abs(completed.updatedAt.timeIntervalSince(expected.updatedAt)) < 0.002)
        #expect(publication.accounting == .nativeOnly)
        #expect(store.codexCostCatchUpActivity?.phase == .complete)
        #expect(store.tokenErrors[.codex] == nil)
        #expect(!FileManager.default.fileExists(atPath: piCacheURL.path))
    }

    @Test(arguments: [false, true])
    func `suspended completed cache cannot publish across a Pi root generation change`(
        returnsToOriginalRoot: Bool) async throws
    {
        let store = try Self.makeStore(suite: "pi-root-change-\(returnsToOriginalRoot)")
        let gate = PiCatchUpCachedReadGate()
        defer {
            gate.release()
            store.cancelCodexCostCatchUp()
        }
        let piMetadata = try #require(ProviderRegistry.shared.metadata[.pi])
        store.settings.setProviderEnabled(provider: .pi, metadata: piMetadata, enabled: false)
        store.settings.codexLocalSessionCostLedgerEnabled = true
        let root = PiCatchUpScopeValue("root-A")
        store._test_piHistoryScopeResolver = { _ in await root.read() }
        #expect(await store.refreshPiHistoryScope(for: .codex))
        let initialGeneration = store.piHistoryScopeGeneration
        let oldTime = Date().addingTimeInterval(-3600)
        store.publishTokenSnapshot(Self.snapshot(tokens: 100, now: oldTime), for: .codex)
        let originalPublicationRevision = store.tokenSnapshotPublicationRevision(for: .codex)
        Self.stubCompletion(on: store)
        // A rejected completion legitimately requests another refresh. Keep that retry
        // contained while this test checks only the obsolete publication.
        store._test_tokenUsageRefreshOverride = { _, _ in }
        store._test_widgetSnapshotSaveOverride = { _ in }
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, _ in
            await gate.enter()
            return (Self.snapshot(tokens: 200, now: oldTime), oldTime, nil)
        }

        store.startCodexCostCatchUpIfNeeded(mode: .accelerated)
        let catchUp = try #require(store.codexCostCatchUpTask)
        await gate.waitForStart()
        await root.set("root-B")
        #expect(await store.refreshPiHistoryScope(for: .codex))
        if returnsToOriginalRoot {
            await root.set("root-A")
            #expect(await store.refreshPiHistoryScope(for: .codex))
        }
        #expect(store.piHistoryScopeGeneration == initialGeneration + (returnsToOriginalRoot ? 2 : 1))
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == originalPublicationRevision)
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .codex) == nil)
        store.tokenErrors[.codex] = "Error belonging to the current Pi scope"
        gate.release()
        await catchUp.value

        #expect(store.piHistoryScopeFingerprint == (returnsToOriginalRoot ? "root-A" : "root-B"))
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .codex) == nil)
        #expect(store.tokenSnapshotPublicationRevision(for: .codex) == originalPublicationRevision)
        #expect(store.tokenErrors[.codex] == "Error belonging to the current Pi scope")
        #expect(store.codexCostCatchUpTask == nil)

        // Prevent a queued retry from surviving the test's synthetic scope.
        store.settings.costUsageEnabled = false
        store.settings.codexLocalSessionCostLedgerEnabled = false
        let retry = store.tokenRefreshSequenceTask
        retry?.cancel()
        await retry?.value
        await Task.yield()
        store.tokenRefreshRetryProviders.removeAll()
        await store.widgetSnapshotPersistTask?.value
        let relief = store.memoryPressureReliefTask
        relief?.cancel()
        await relief?.value
    }

    @Test
    func `retained Pi history from another stable scope does not request immediate retries`() async throws {
        let store = try Self.makeStore(suite: "stable-pi-scope-mismatch")
        let piMetadata = try #require(ProviderRegistry.shared.metadata[.pi])
        store.settings.setProviderEnabled(provider: .pi, metadata: piMetadata, enabled: true)
        store._test_piHistoryScopeResolver = { _ in "scope-B" }
        #expect(await store.refreshPiHistoryScope(for: .pi))
        let now = Date()
        let signature = store.tokenSnapshotScopeSignature(for: .pi)
        let context = UsageStore.TokenUsageRefreshContext(
            provider: .pi,
            now: now,
            historyDays: store.settings.costUsageHistoryDays,
            costScopeSignature: signature,
            publicationScope: store.tokenRefreshPublicationScope(
                for: .pi,
                historyDays: store.settings.costUsageHistoryDays,
                costScopeSignature: signature),
            startedAt: now)
        let result = CostUsageTokenResult(
            snapshot: Self.snapshot(tokens: 100, now: now.addingTimeInterval(-3600), complete: false),
            accounting: .piOnly(scope: "scope-A"))

        do {
            try store.commitTokenUsageResult(result, context: context)
            Issue.record("Unavailable replacement roots must surface a normal history failure")
        } catch UsageStore.TokenSnapshotError.historyUnavailable {
            // Expected: a periodic or explicit refresh can retry after the root is available.
        }
        #expect(store.tokenSnapshotPublicationForCurrentProviderConfig(for: .pi) == nil)
        #expect(store.tokenRefreshRetryProviders.isEmpty)
        #expect(store.tokenRefreshSequenceTask == nil)
        store.settings.costUsageEnabled = false
    }

    private static func stubCompletion(on store: UsageStore) {
        var advanced = false
        store._test_codexCostCatchUpStatusOverride = { _ in
            CostUsageFetcher.CodexScanCatchUpStatus(pending: !advanced, progressKey: "status")
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, _ in
            advanced = true
            return CostUsageFetcher.CodexScanCatchUpStatus(pending: false, progressKey: "done")
        }
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, now, _, _ in
            Issue.record("Final publication must not invoke the scanning loader")
            return Self.snapshot(tokens: 999, now: now)
        }
    }

    private static func snapshot(tokens: Int, now: Date, complete: Bool = true) -> CostUsageTokenSnapshot {
        CostUsageTokenSnapshot(
            sessionTokens: tokens,
            sessionCostUSD: 0,
            last30DaysTokens: tokens,
            last30DaysCostUSD: 0,
            historyCoverageIsEstablished: complete,
            daily: tokens == 0 ? [] : [CostUsageDailyReport.Entry(
                date: CostUsageLocalDay.key(from: now),
                inputTokens: tokens,
                outputTokens: 0,
                totalTokens: tokens,
                costUSD: 0,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            updatedAt: now)
    }

    private static func makeStore(
        suite: String,
        costUsageFetcher: CostUsageFetcher = CostUsageFetcher()) throws -> UsageStore
    {
        let settings = testSettingsStore(
            suiteName: "UsageStoreCodexCostCatchUpPublicationTests-\(suite)",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { false }))
        settings.costUsageEnabled = true
        settings.costUsageHistoryDays = 30
        let metadata = try #require(ProviderRegistry.shared.metadata[.codex])
        settings.setProviderEnabled(
            provider: .codex,
            metadata: metadata,
            enabled: true)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            costUsageFetcher: costUsageFetcher,
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store._test_codexCostCatchUpResourceStateOverride = { (.ac, false, .nominal) }
        store._test_codexCostCatchUpSleepOverride = { _ in await Task.yield() }
        return store
    }

    private static func append(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
    }

    private static func tokenRecord(iso: String, input: Int) -> String {
        #"{"type":"event_msg","timestamp":"\#(iso)","payload":{"type":"token_count","info":"#
            + #"{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":0},"#
            + #""model":"openai/gpt-5.2-codex"}}}"#
    }
}

private actor PiCatchUpScopeValue {
    private var value: String

    init(_ value: String) {
        self.value = value
    }

    func read() -> String {
        self.value
    }

    func set(_ value: String) {
        self.value = value
    }
}

@MainActor
private final class PiCatchUpCachedReadGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        self.started = true
        let waiters = self.startWaiters
        self.startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        guard !self.released else { return }
        await withCheckedContinuation { self.releaseWaiters.append($0) }
    }

    func waitForStart() async {
        guard !self.started else { return }
        await withCheckedContinuation { self.startWaiters.append($0) }
    }

    func release() {
        self.released = true
        let waiters = self.releaseWaiters
        self.releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

extension UsageStoreCodexCostCatchUpPublicationTests {
    @Test
    func `appends keep each day's floor while other days replay`() throws {
        let now = Date()
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let range = CostUsageScanner.CostUsageDayRange(since: yesterday, until: now)
        func report(_ old: Int, _ today: Int) -> CostUsageDailyReport {
            let entries = Self.snapshot(tokens: old, now: yesterday).daily + Self.snapshot(tokens: today, now: now)
                .daily
            return CostUsageDailyReport(data: entries, summary: nil)
        }
        let prior = try #require(CostUsageCodexPreviousReport(
            report: report(100, 50),
            cache: CostUsageCache(),
            reportSinceKey: range.sinceKey,
            reportUntilKey: range.untilKey))
        let advanced = prior.advancing(with: report(10, 75), range: range, updatedAt: 42)
        #expect(advanced.data.map(\.totalTokens) == [100, 75])
        #expect(advanced.summary?.totalTokens == 175)
        #expect(advanced.isPartial == true)
        #expect(advanced.advancing(with: report(5, 60), range: range, updatedAt: 43) == advanced)
    }

    @Test
    func `live appends advance before older migration work and remain partial`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let now = try env.makeLocalNoon(year: 2026, month: 12, day: 21)
        let iso = env.isoString(for: now)
        let today = try env.seedCodexSessionFile(day: now, filename: "live.jsonl", contents: """
        {"type":"session_meta","timestamp":"\(iso)","payload":{"session_id":"live"}}
        {"type":"turn_context","timestamp":"\(iso)","payload":{"model":"openai/gpt-5.2-codex"}}
        \(Self.tokenRecord(iso: iso, input: 100))

        """)
        let old = try env.makeLocalNoon(year: 2026, month: 8, day: 1)
        let history = try (0..<2).map { index in
            try env.seedCodexSessionFile(
                day: old,
                filename: "old-\(index).jsonl",
                contents: "{\"type\":\"session_meta\",\"payload\":{\"session_id\":\"old-\(index)\"}}\n")
        }
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing.sqlite"))
        options.refreshMinIntervalSeconds = 0
        _ = CostUsageScanner.loadDailyReport(provider: .codex, since: old, until: now, now: now, options: options)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let since = now.addingTimeInterval(-89 * 86400)
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: now)
        let prior = CostUsageScanner.buildCodexReportFromCache(
            cache: cache,
            range: range,
            modelsDevCacheRoot: env.cacheRoot)
        #expect(prior.summary?.totalTokens == 100)
        #expect(cache.files.count == history.count + 1)
        cache.codexPreviousReport = CostUsageCodexPreviousReport(
            report: prior,
            cache: cache,
            reportSinceKey: range.sinceKey,
            reportUntilKey: range.untilKey)
        cache.codexScanCatchUpPending = true
        cache.codexScanInventoryPaths = nil
        cache.codexScanCompletedFiles = 1
        let roots = try #require(cache.roots).keys.sorted()
        for file in history {
            try Self.append(String(repeating: " ", count: 8192), to: file)
            cache.files[file.path]?.codexScanComplete = false
        }
        try Self.append(Self.tokenRecord(iso: iso, input: 200), to: today)
        options.maxCodexScanBytesPerRefresh = 1024
        cache.codexActiveLookbackState = .init(
            scanSinceKey: "0001-12-30",
            rootPaths: roots,
            completedRootPaths: roots,
            pendingFilePaths: history.map(\.path) + [today.path],
            legacyRecursivePendingRootPaths: [],
            completedCurrentWindowRootPaths: roots,
            completedCurrentWindowFlatRootPaths: roots,
            cacheWideMigrationQueueActive: true)
        cache.scanSinceKey = "0001-12-30"
        options.cacheRoot = env.root.appendingPathComponent("upgrade")
        let hash = "0b6b97f655230b83" // 0.88.0
        let predecessor = CostUsageStore(
            cacheRoot: options.cacheRoot,
            home: env.codexStoreHome,
            schemaVersion: CostUsageStore.combinedSchemaVersion(
                base: CostUsageStore.baseSchemaVersion,
                parserHash: hash),
            parserHash: hash)
        _ = predecessor.syncSaveCodexCache(
            cache,
            calendar: options.calendar,
            requestedScanWindow: (range.scanSinceKey, range.scanUntilKey))
        let refreshed = try await CostUsageFetcher.loadTokenSnapshot(
            provider: .codex,
            environment: [:],
            now: now.addingTimeInterval(60),
            forceRefresh: true,
            historyDays: 90,
            allowPricingRefresh: false,
            includePiSessions: false,
            scannerOptions: options)
        let saved = CostUsageStoreAccess.read(cacheRoot: options.cacheRoot, home: env.codexStoreHome)
        #expect(saved.codexScanCatchUpPending == true)
        #expect(saved.files[today.path]?.parsedBytes == CostUsageScanner.codexFileMetadata(fileURL: today).size)
        #expect(history.contains { file in
            (saved.files[file.path]?.parsedBytes ?? 0) > (cache.files[file.path]?.parsedBytes ?? 0)
        })
        #expect(refreshed.sessionTokens == 200)
        #expect((refreshed.sessionCostUSD ?? 0) > 0)
        #expect(refreshed.sessionCostUSD == (prior.summary?.totalCostUSD ?? 0) * 2)
        #expect(refreshed.historyScanIsPartial)
        #expect(!refreshed.historyCoverageIsEstablished)
        let fetcher = CostUsageFetcher(scannerOptions: options)
        let store = try Self.makeStore(suite: "live-backfill", costUsageFetcher: fetcher)
        defer { store.cancelCodexCostCatchUp() }
        store.settings.costUsageHistoryDays = 90
        store.settings.backgroundWorkLowPowerModePreference = .off
        store.publishTokenSnapshot(CostUsageFetcher.tokenSnapshot(from: prior, now: now, historyDays: 90), for: .codex)
        store._test_widgetSnapshotSaveOverride = { _ in }
        var passes = 0
        store._test_codexCostCatchUpActiveDuration = 2
        store._test_cachedCodexTokenSnapshotLoaderOverride = { _, _, days in
            await fetcher.loadCachedCodexTokenSnapshotResult(
                now: now.addingTimeInterval(120),
                historyDays: days,
                includePiSessions: false,
                requireCompleteHistory: true,
                allowPartialNativeHistory: true,
                environment: [:])
                .map { ($0.snapshot, $0.lastRefreshAt, $0.staleSnapshotUpdatedAt) }
        }
        store._test_codexCostCatchUpAdvanceOverride = { _, _, days in
            passes += 1
            try Self.append(Self.tokenRecord(iso: iso, input: 300), to: today)
            return try await fetcher.advanceCodexScanCatchUp(
                now: now.addingTimeInterval(120), historyDays: days, environment: [:]).value
        }
        store._test_codexCostCatchUpSleepOverride = { delay in
            if delay > 0 { throw CancellationError() }
        }
        store.startCodexCostCatchUpIfNeeded()
        await store.codexCostCatchUpTask?.value
        #expect(passes == 1)
        #expect(store.tokenSnapshot(for: .codex)?.sessionTokens == 300)
        #expect(store.tokenSnapshot(for: .codex)?.historyScanIsPartial == true)
        let tomorrow = now.addingTimeInterval(86400)
        try Self.append(Self.tokenRecord(iso: env.isoString(for: tomorrow), input: 400), to: today)
        func refreshTomorrow() async throws -> CostUsageTokenSnapshot {
            try await CostUsageFetcher.loadTokenSnapshot(
                provider: .codex,
                environment: [:],
                now: tomorrow,
                forceRefresh: true,
                historyDays: 90,
                allowPricingRefresh: false,
                includePiSessions: false,
                scannerOptions: options)
        }
        let replay = try await refreshTomorrow()
        #expect((replay.last30DaysTokens ?? 0) >= 300)
        #expect(!replay.historyIsFullyScanned)
        let published = try #require(store.tokenSnapshot(for: .codex))
        #expect(replay.sessionTokens == nil)
        #expect(!published.retainsCodexHistory(over: replay))
        #expect(replay.retainsCodexHistory(over: replay))
        let rolled = try await refreshTomorrow()
        #expect(rolled.sessionTokens == 100)
        #expect(rolled.last30DaysTokens == 400)
        #expect(!rolled.historyIsFullyScanned)
    }
}
