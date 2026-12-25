import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct SpendDashboardControllerTests {
    @Test
    func `empty codex history loads as successful inactive source`() async {
        let now = Date(timeIntervalSince1970: 1_784_179_200)
        let recorder = SpendDashboardCodexLoadRecorder()
        let account = CodexSpendScanRequest(
            id: "inactive",
            displayName: "Codex",
            source: .profileHome(path: "/synthetic/codex-home"),
            homePath: "/synthetic/codex-home",
            authFingerprint: nil,
            authFileWasReadable: false,
            cacheIdentity: "inactive-cache")
        let request = SpendDashboardLoadRequest(
            configuration: Self.configuration(account: "inactive|inactive-cache"),
            capturedInputs: [],
            unavailableSourceIDs: [],
            codexRequests: [account],
            now: now,
            force: false)

        let result = await SpendDashboardSource.load(request, codexSnapshotLoader: { context in
            await recorder.record(context)
            return CostUsageTokenSnapshot(
                sessionTokens: nil,
                sessionCostUSD: nil,
                last30DaysTokens: 0,
                last30DaysCostUSD: 0,
                historyDays: context.historyDays,
                daily: [],
                updatedAt: context.now)
        })
        let contexts = await recorder.contexts

        #expect(result.inputs.count == 1)
        #expect(result.inputs.first?.id == "codex:inactive")
        #expect(result.inputs.first?.snapshot.daily.isEmpty == true)
        #expect(result.failedSourceIDs.isEmpty)
        #expect(contexts.count == 1)
        #expect(contexts.first?.account == account)
        #expect(contexts.first?.cacheRoot.lastPathComponent == "inactive-cache")
        #expect(contexts.first?.now == now)
        #expect(contexts.first?.force == false)
        #expect(contexts.first?.historyDays == SpendDashboardSource.scanDays)
        #expect(contexts.first?.refreshPricingInBackground == false)
        #expect(contexts.first?.includePiSessions == false)
    }

    @Test(CodexCredentialFixtures(), arguments: [Duration.zero, .milliseconds(100)])
    func `Codex auth rotation invalidates stale spend while retaining unrelated providers`(
        completionDelay: Duration) async throws
    {
        let home = CodexCredentialFixtures.root
            .appendingPathComponent(
                "SpendDashboardControllerTests-auth-rotation-\(UUID().uuidString)",
                isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let authURL = CodexAuthFingerprint.authFileURL(homePath: home.path)
        let originalAuth = Data("{\"profile\":\"owner-one\"}".utf8)
        try originalAuth.write(to: authURL, options: .atomic)
        let account = CodexSpendScanRequest(
            id: "account",
            displayName: "Codex",
            source: .profileHome(path: home.path),
            homePath: home.path,
            authFingerprint: CodexAuthFingerprint.fingerprint(data: originalAuth),
            authFileWasReadable: true,
            cacheIdentity: "auth-rotation")
        let gate = SpendDashboardPendingLoads<CostUsageTokenSnapshot>()
        let recorder = SpendDashboardLoadResultRecorder()
        let configuration = SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: [UsageProvider.codex.rawValue, UsageProvider.openai.rawValue],
            codexAccountIdentities: ["account|auth-rotation"],
            codexAccountDisplayNames: ["codex:account": "Codex"],
            sourceOwnershipFingerprints: ["openai:stable"])
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                SpendDashboardLoadRequest(
                    configuration: configuration,
                    capturedInputs: [Self.input(id: "openai", provider: .openai, cost: 2)],
                    unavailableSourceIDs: [],
                    codexRequests: [account],
                    now: Date(timeIntervalSince1970: 1_784_179_200),
                    force: mode.forcesLoader)
            },
            loader: { request in
                let result = await SpendDashboardSource.load(request, codexSnapshotLoader: { _ in
                    let snapshot = try await gate.load()
                    try await Task.sleep(for: completionDelay)
                    return snapshot
                })
                await recorder.record(result)
                return result
            })
        defer {
            controller.stop()
            gate.close()
        }

        controller.update(configuration: configuration)
        try await gate.waitForPendingCount(1)
        gate.resume(returning: Self.input(cost: 6).snapshot)
        try await SpendDashboardStateWait.until { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 8)

        controller.refresh()
        try await gate.waitForPendingCount(1)
        let replacementAuth = Data("{\"profile\":\"owner-two\"}".utf8)
        try replacementAuth.write(to: authURL, options: .atomic)
        gate.resume(returning: Self.input(cost: 99).snapshot)
        try await SpendDashboardStateWait.until { !controller.isRefreshing }

        let results = await recorder.results
        try #require(results.count == 2)
        #expect(results.last?.invalidatedSourceIDs == ["codex:account"])
        #expect(results.last?.failedSourceIDs == ["codex:account"])
        #expect(controller.failedSourceCount == 1)
        #expect(controller.model.groups.first?.totalCost == 2)
        #expect(Set(controller.model.groups.flatMap(\.providers).map(\.id)) == ["openai"])
    }

    @Test
    func `replacement generation rejects stale completion`() async throws {
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)
        let firstConfiguration = Self.configuration(account: "first")
        let secondConfiguration = Self.configuration(account: "second")

        controller.update(configuration: firstConfiguration)
        try await gate.waitForPendingCount(1)
        controller.update(configuration: secondConfiguration)
        try await gate.waitForPendingCount(2)

        gate.resume(at: 1, result: .init(inputs: [Self.input(cost: 2)], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 2)
        #expect(controller.generation == 2)

        gate.resume(at: 0, result: .init(inputs: [Self.input(cost: 1)], failedSourceIDs: []))
        await Task.yield()
        #expect(controller.model.groups.first?.totalCost == 2)
    }

    @Test(arguments: [false, true])
    func `refresh retains failed sources and drops omitted sources`(omittedSource: Bool) async throws {
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)
        let configuration = Self.configuration(account: "same")
        var inputs = [
            Self.input(cost: 7),
            Self.input(id: "claude", provider: .claude, cost: 3),
        ]
        if omittedSource { inputs.append(Self.input(id: "openai", provider: .openai, cost: 2)) }

        controller.update(configuration: configuration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: inputs, failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == (omittedSource ? 12 : 10))

        controller.refresh()
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [Self.input(cost: 8)], failedSourceIDs: ["claude"]))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 11)
        #expect(controller.model.groups.first?.providers.count == 2)
        #expect(Set(controller.model.groups.flatMap(\.providers).map(\.id)) == ["codex", "claude"])
        #expect(controller.failedSourceCount == 1)
    }

    @Test
    func `changed data revision retains failed source with same ownership`() async throws {
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)

        controller.update(configuration: Self.configuration(account: "same", revision: "first"))
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(
            inputs: [
                Self.input(cost: 7),
                Self.input(id: "claude", provider: .claude, cost: 3),
            ],
            failedSourceIDs: ["openai"]))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.failedSourceCount == 1)

        controller.update(configuration: Self.configuration(account: "same", revision: "second"))
        try await gate.waitForPendingCount(1)
        #expect(controller.isRefreshing)
        #expect(controller.model.groups.first?.totalCost == 10)
        #expect(controller.failedSourceCount == 1)
        gate.resume(at: 0, result: .init(
            inputs: [Self.input(cost: 8)],
            failedSourceIDs: ["claude"]))
        await expectEventually { !controller.isRefreshing }

        #expect(controller.model.groups.first?.totalCost == 11)
        #expect(Set(controller.model.groups.flatMap(\.providers).map(\.id)) == ["codex", "claude"])
    }

    @Test
    func `snapshot spend replacement with unchanged metadata triggers reload`() async throws {
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)
        let firstInput = Self.input(provider: .claude, cost: 3)
        let replacementInput = Self.input(provider: .claude, cost: 8)
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-snapshot-replacement",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)

        store._setTokenSnapshotForTesting(firstInput.snapshot, provider: .claude)
        let firstConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        store._setTokenSnapshotForTesting(replacementInput.snapshot, provider: .claude)
        let replacementConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)

        #expect(firstInput.snapshot.daily.count == replacementInput.snapshot.daily.count)
        #expect(firstInput.snapshot.updatedAt == replacementInput.snapshot.updatedAt)
        #expect(firstInput.snapshot.historyDays == replacementInput.snapshot.historyDays)
        #expect(firstConfiguration.providerIDs == [UsageProvider.claude.rawValue])
        #expect(firstConfiguration.sourceRevisions != replacementConfiguration.sourceRevisions)

        controller.update(configuration: firstConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [firstInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 3)

        controller.update(configuration: replacementConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [replacementInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        #expect(controller.generation == 2)
        #expect(controller.model.groups.first?.totalCost == 8)
    }

    @Test
    func `same day unchanged Grok rescan advances 24H observation hour without rescanning`() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let firstScanAt = try #require(iso.date(from: "2025-01-02T09:05:00Z"))
        let sameHourScanAt = try #require(iso.date(from: "2025-01-02T09:45:00Z"))
        let laterHourScanAt = try #require(iso.date(from: "2025-01-02T12:02:00Z"))
        let viewNow = try #require(iso.date(from: "2025-01-02T12:05:00Z"))
        let hour10 = try #require(iso.date(from: "2025-01-02T10:00:00Z"))
        let hour11 = try #require(iso.date(from: "2025-01-02T11:00:00Z"))
        let hour12 = try #require(iso.date(from: "2025-01-02T12:00:00Z"))

        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-grok-observation-hour",
            provider: .grok)
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        let store = SpendDashboardTestStore.make(settings: settings)

        func publishGrok(scannedAt: Date) throws -> SpendDashboardModel.ProviderInput {
            let summary = GrokLocalSessionSummary(
                totalTokens: 40,
                daily: [
                    GrokLocalDailyBucket(
                        date: "2025-01-01",
                        totalTokens: 40,
                        sessionCount: 1,
                        models: ["grok-3"],
                        costUSD: 0.4),
                ],
                scannedAt: scannedAt,
                calendar: calendar)
            let tokenSnapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 30))
            store._setTokenSnapshotForTesting(tokenSnapshot, provider: .grok)
            return SpendDashboardModel.ProviderInput(
                provider: .grok,
                displayName: "Grok",
                snapshot: tokenSnapshot)
        }

        let firstInput = try publishGrok(scannedAt: firstScanAt)
        let firstConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)

        var latestPublication = SpendDashboardPublication.empty
        let gate = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                SpendDashboardLoadRequest(
                    configuration: firstConfiguration,
                    capturedInputs: [],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: firstScanAt,
                    force: mode.forcesLoader)
            },
            loader: { request in await gate.load(request) },
            publicationHandler: { publication in
                latestPublication = publication
            })

        controller.update(configuration: firstConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [firstInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.generation == 1)

        _ = try publishGrok(scannedAt: sameHourScanAt)
        let sameHourConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(sameHourConfiguration == firstConfiguration)

        _ = try publishGrok(scannedAt: laterHourScanAt)
        let laterHourConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(laterHourConfiguration.sourceRevisions == firstConfiguration.sourceRevisions)
        #expect(laterHourConfiguration.sourceObservationHours["grok"] == hour12)
        #expect(laterHourConfiguration != firstConfiguration)

        controller.update(configuration: laterHourConfiguration)
        #expect(controller.generation == 1)
        #expect(!controller.isRefreshing)

        let model = latestPublication.model(
            requestedDays: 7,
            now: viewNow,
            calendar: calendar,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.grok])
        let trend = try #require(model.overviewTrend)
        #expect(trend.hours.buckets.first { $0.date == hour10 }?.total.value == 0)
        #expect(trend.hours.buckets.first { $0.date == hour11 }?.total.value == 0)
        #expect(trend.hours.buckets.first { $0.date == hour12 }?.total.value == 0)
    }

    @Test
    func `identical successful republication reloads and clears retained failure warning`() async {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-identical-republication",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        let snapshot = Self.input(id: "claude", provider: .claude, cost: 3).snapshot
        store._setTokenSnapshotForTesting(snapshot, provider: .claude)
        store._test_tokenUsageRefreshOverride = { _, _ in }
        let controller = Self.dashboardController(settings: settings, store: store)

        let baselineConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        controller.update(configuration: baselineConfiguration)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 3)

        controller.refresh()
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 3)
        #expect(controller.failedSourceCount == 1)

        store._setTokenSnapshotForTesting(snapshot, provider: .claude)
        let replacementConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(replacementConfiguration.sourceRevisions != baselineConfiguration.sourceRevisions)
        controller.update(configuration: replacementConfiguration)
        await expectEventually { !controller.isRefreshing }

        #expect(controller.generation == 4)
        #expect(controller.model.groups.first?.totalCost == 3)
        #expect(controller.failedSourceCount == 0)

        let settledGeneration = controller.generation
        controller.update(configuration: replacementConfiguration)
        await Task.yield()
        #expect(controller.generation == settledGeneration)
    }

    @Test
    func `capture request distinguishes confirmed empty provider from unavailable provider`() async {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-confirmed-empty-capture",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        store._setSpendDashboardTokenSnapshotForTesting(nil, for: .claude)

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly)

        #expect(request.capturedInputs.isEmpty)
        #expect(request.unavailableSourceIDs.isEmpty)
        #expect(request.confirmedEmptySourceIDs == [UsageProvider.claude.rawValue])
    }

    @Test
    func `changed provider ownership drops only stale source and retains unchanged failures`() async throws {
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)
        let firstConfiguration = SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: ["codex", "claude", "openai"],
            codexAccountIdentities: ["same|cache"],
            sourceOwnershipFingerprints: ["claude:owner-one", "openai:owner"],
            sourceRevisions: ["first"])
        let replacementConfiguration = SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: ["codex", "claude", "openai"],
            codexAccountIdentities: ["same|cache"],
            sourceOwnershipFingerprints: ["claude:owner-two", "openai:owner"],
            sourceRevisions: ["second"])

        controller.update(configuration: firstConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(
            inputs: [
                Self.input(cost: 7),
                Self.input(id: "claude", provider: .claude, cost: 3),
                Self.input(id: "openai", provider: .openai, cost: 2),
            ],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        controller.update(configuration: replacementConfiguration)
        try await gate.waitForPendingCount(1)
        #expect(controller.isRefreshing)
        #expect(controller.model.groups.first?.totalCost == 9)
        #expect(Set(controller.model.groups.flatMap(\.providers).map(\.id)) == ["codex", "openai"])
        #expect(controller.failedSourceCount == 0)
        gate.resume(at: 0, result: .init(
            inputs: [Self.input(cost: 8)],
            failedSourceIDs: ["claude", "openai"]))
        await expectEventually { !controller.isRefreshing }

        #expect(controller.model.groups.first?.totalCost == 10)
        #expect(Set(controller.model.groups.flatMap(\.providers).map(\.id)) == ["codex", "openai"])
        #expect(controller.failedSourceCount == 2)
    }

    @Test
    func `changed provider ownership requires a confirmed fresh store snapshot`() async {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-owner-freshness",
            provider: .claude)
        settings.updateProviderConfig(provider: .claude) { config in
            config.enterpriseHost = "owner-one.invalid"
        }
        let store = SpendDashboardTestStore.make(settings: settings)
        store._setTokenSnapshotForTesting(Self.input(provider: .claude, cost: 3).snapshot, provider: .claude)
        store._test_tokenUsageRefreshOverride = { _, _ in }
        let controller = Self.dashboardController(settings: settings, store: store)

        let firstConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        controller.update(configuration: firstConfiguration)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 3)

        settings.updateProviderConfig(provider: .claude) { config in
            config.enterpriseHost = "owner-two.invalid"
        }
        let replacementConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(firstConfiguration.sourceOwnershipFingerprints != replacementConfiguration.sourceOwnershipFingerprints)

        controller.update(configuration: replacementConfiguration)
        #expect(controller.model.groups.isEmpty)
        await expectEventually { !controller.isRefreshing }

        #expect(controller.model.groups.isEmpty)
        #expect(controller.failedSourceCount == 1)
        #expect(store.tokenSnapshot(for: .claude)?.last30DaysCostUSD == 3)

        let reopenedController = Self.dashboardController(settings: settings, store: store)
        reopenedController.update(configuration: replacementConfiguration)
        await expectEventually { !reopenedController.isRefreshing }
        #expect(reopenedController.model.groups.isEmpty)
        #expect(reopenedController.failedSourceCount == 1)

        let identicalSnapshot = store.tokenSnapshot(for: .claude)
        store._test_tokenUsageRefreshOverride = { provider, _ in
            guard provider == .claude, let identicalSnapshot else { return }
            store._setTokenSnapshotForTesting(identicalSnapshot, provider: provider)
        }
        settings.updateProviderConfig(provider: .claude) { config in
            config.enterpriseHost = "owner-three.invalid"
        }
        let thirdConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        reopenedController.update(configuration: thirdConfiguration)
        await expectEventually { !reopenedController.isRefreshing }
        #expect(reopenedController.model.groups.first?.totalCost == 3)
        #expect(reopenedController.failedSourceCount == 0)
    }

    @Test
    func `selected token account ownership ignores inactive edits and drops failed replacement`() async throws {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-token-account-owner",
            provider: .mistral)
        settings.addTokenAccount(provider: .mistral, label: "Primary", token: UUID().uuidString)
        settings.addTokenAccount(provider: .mistral, label: "Backup", token: UUID().uuidString)
        settings.setActiveTokenAccountIndex(0, for: .mistral)
        let store = SpendDashboardTestStore.make(settings: settings)

        let primaryConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        let accounts = settings.tokenAccounts(for: .mistral)
        let backup = try #require(accounts.last)
        settings.updateTokenAccount(provider: .mistral, accountID: backup.id, label: "Renamed backup")
        let inactiveEditConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(primaryConfiguration.sourceOwnershipFingerprints == inactiveEditConfiguration
            .sourceOwnershipFingerprints)

        settings.setActiveTokenAccountIndex(1, for: .mistral)
        let selectedBackupConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(inactiveEditConfiguration.sourceOwnershipFingerprints != selectedBackupConfiguration
            .sourceOwnershipFingerprints)

        store._setTokenSnapshotForTesting(Self.input(provider: .mistral, cost: 3).snapshot, provider: .mistral)
        store._test_providerRefreshOverride = { _ in }
        let controller = Self.dashboardController(settings: settings, store: store)
        controller.update(configuration: selectedBackupConfiguration)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 3)

        let selectedBackup = try #require(settings.effectiveSelectedTokenAccount(for: .mistral))
        settings.updateTokenAccount(
            provider: .mistral,
            accountID: selectedBackup.id,
            token: UUID().uuidString)
        let replacementConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(selectedBackupConfiguration.sourceOwnershipFingerprints != replacementConfiguration
            .sourceOwnershipFingerprints)

        controller.update(configuration: replacementConfiguration)
        #expect(controller.model.groups.isEmpty)
        await expectEventually { !controller.isRefreshing }

        #expect(controller.model.groups.isEmpty)
        #expect(controller.failedSourceCount == 1)
    }

    @Test
    func `ordinary force failure retains same owner last good snapshot with warning`() async {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-force-failure",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        store._setTokenSnapshotForTesting(Self.input(provider: .claude, cost: 4).snapshot, provider: .claude)
        store._test_tokenUsageRefreshOverride = { _, _ in }
        let controller = Self.dashboardController(settings: settings, store: store)
        controller.update(configuration: SpendDashboardSource.configuration(settings: settings, store: store))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 4)

        controller.refresh()
        await expectEventually { !controller.isRefreshing }

        #expect(controller.model.groups.first?.totalCost == 4)
        #expect(controller.failedSourceCount == 1)
    }

    @Test
    func `menu history scope change does not drop spend dashboard ownership`() async {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-history-scope",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        store._setTokenSnapshotForTesting(Self.input(provider: .claude, cost: 5).snapshot, provider: .claude)
        store._test_tokenUsageRefreshOverride = { _, _ in }
        let controller = Self.dashboardController(settings: settings, store: store)
        let firstConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        controller.update(configuration: firstConfiguration)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 5)

        settings.costUsageHistoryDays = 7
        let replacementConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(firstConfiguration.sourceOwnershipFingerprints == replacementConfiguration.sourceOwnershipFingerprints)
        #expect(store.tokenSnapshotForCurrentProviderConfig(for: .claude) == nil)

        controller.update(configuration: replacementConfiguration)
        #expect(controller.model.groups.first?.totalCost == 5)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 5)
        #expect(controller.failedSourceCount == 0)
    }

    @Test
    func `Vertex spend ownership includes Claude fallback enablement`() {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-vertex-scope",
            provider: .vertexai)
        let store = SpendDashboardTestStore.make(settings: settings)
        store._setTokenSnapshotForTesting(Self.input(provider: .vertexai, cost: 6).snapshot, provider: .vertexai)
        let firstConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        let firstVertexOwnership = firstConfiguration.sourceOwnershipFingerprints.first {
            $0.hasPrefix("vertexai:")
        }
        #expect(firstVertexOwnership != nil)

        if let claudeMetadata = ProviderRegistry.shared.metadata[.claude] {
            settings.setProviderEnabled(provider: .claude, metadata: claudeMetadata, enabled: true)
        }
        let replacementConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        let replacementVertexOwnership = replacementConfiguration.sourceOwnershipFingerprints.first {
            $0.hasPrefix("vertexai:")
        }

        #expect(firstVertexOwnership != replacementVertexOwnership)
        #expect(store.tokenSnapshotForCurrentProviderConfig(for: .vertexai) == nil)
    }

    @Test
    func `cost tracking disable and reenable cannot revive the prior snapshot`() async {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-cost-enable-epoch",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        store._setTokenSnapshotForTesting(Self.input(provider: .claude, cost: 5).snapshot, provider: .claude)
        store._test_tokenUsageRefreshOverride = { _, _ in }
        let controller = Self.dashboardController(settings: settings, store: store)
        controller.update(configuration: SpendDashboardSource.configuration(settings: settings, store: store))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.first?.totalCost == 5)

        settings.costUsageEnabled = false
        controller.update(configuration: SpendDashboardSource.configuration(settings: settings, store: store))
        #expect(controller.model.groups.isEmpty)
        settings.costUsageEnabled = true
        let reenabledConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(store.tokenSnapshotForCurrentProviderConfig(for: .claude) == nil)
        controller.update(configuration: reenabledConfiguration)
        await expectEventually { !controller.isRefreshing }
        #expect(controller.model.groups.isEmpty)
        #expect(controller.failedSourceCount == 1)

        let reopenedController = Self.dashboardController(settings: settings, store: store)
        reopenedController.update(configuration: reenabledConfiguration)
        await expectEventually { !reopenedController.isRefreshing }
        #expect(reopenedController.model.groups.isEmpty)
        #expect(reopenedController.failedSourceCount == 1)
    }

    @Test
    func `force refresh coalesces volatile revisions and finishes every provider`() async {
        let controllerBox = SpendDashboardControllerBox()
        let refreshRecorder = SpendDashboardRefreshRecorder()
        let initialConfiguration = Self.configuration(account: "same", revision: "initial")
        let firstProviderConfiguration = Self.configuration(account: "same", revision: "claude-fresh")
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                if mode == .forceRefresh {
                    await refreshRecorder.append(.claude)
                    controllerBox.controller?.update(configuration: firstProviderConfiguration)
                    await refreshRecorder.append(.openai)
                }
                return SpendDashboardLoadRequest(
                    configuration: firstProviderConfiguration,
                    capturedInputs: [
                        Self.input(id: "claude", provider: .claude, cost: 3),
                        Self.input(id: "openai", provider: .openai, cost: 4),
                    ],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: Date(timeIntervalSince1970: 1_784_179_200),
                    force: mode.forcesLoader)
            },
            loader: { request in
                SpendDashboardLoadResult(inputs: request.capturedInputs, failedSourceIDs: [])
            })
        controllerBox.controller = controller

        controller.update(configuration: initialConfiguration, force: true)
        await expectEventually { !controller.isRefreshing }

        #expect(await refreshRecorder.providers == [.claude, .openai])
        #expect(controller.configuration == firstProviderConfiguration)
        #expect(controller.generation == 2)
        #expect(controller.model.groups.first?.totalCost == 7)
        #expect(Set(controller.model.groups.flatMap(\.providers).map(\.id)) == ["claude", "openai"])
    }

    @Test
    func `force refresh reconciles loader drift through capture barrier without second loader`() async throws {
        let gate = SpendDashboardResultBatchGate()
        let forceRecorder = SpendDashboardForceRecorder()
        let initialConfiguration = Self.configuration(account: "same", revision: "initial")
        let latestConfiguration = Self.configuration(account: "same", revision: "latest")
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                await forceRecorder.append(mode)
                if mode == .forceRefresh {
                    return Self.request(configuration: initialConfiguration, force: true)
                }
                return SpendDashboardLoadRequest(
                    configuration: latestConfiguration,
                    capturedInputs: [Self.input(id: "claude", provider: .claude, cost: 2)],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: Date(timeIntervalSince1970: 1_784_179_200),
                    force: false)
            },
            loader: { request in await gate.load(request) })

        controller.update(configuration: initialConfiguration, force: true)
        try await gate.waitForPendingCount(1)
        controller.update(configuration: latestConfiguration)
        gate.resume(at: 0, result: .init(inputs: [Self.input(cost: 1)], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        #expect(controller.configuration == latestConfiguration)
        #expect(controller.generation == 2)
        #expect(controller.model.groups.first?.totalCost == 2)
        #expect(await forceRecorder.values == [.forceRefresh, .captureOnly])
        #expect(gate.pendingCount == 0)
    }

    @Test
    func `disablement cancels pending work and clears safely`() async throws {
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)
        controller.update(configuration: Self.configuration(account: "enabled"))
        try await gate.waitForPendingCount(1)

        controller.update(configuration: SpendDashboardConfiguration(
            costUsageEnabled: false,
            providerIDs: [UsageProvider.codex.rawValue],
            codexAccountIdentities: ["enabled"]))
        #expect(!controller.isRefreshing)
        #expect(controller.model.groups.isEmpty)

        gate.resume(at: 0, result: .init(inputs: [Self.input(cost: 99)], failedSourceIDs: []))
        await Task.yield()
        #expect(controller.model.groups.isEmpty)
    }

    @Test
    func `range selection persists the shared reporting period`() {
        let defaults = InMemoryUserDefaults()
        let controller = SpendDashboardController(
            userDefaults: defaults,
            requestBuilder: { mode in
                Self.request(
                    configuration: Self.configuration(account: "unused"),
                    force: mode.forcesLoader)
            })

        #expect(controller.selectedPeriod == .rolling(days: 30))
        controller.selectPeriod(.rolling(days: 7))
        #expect(defaults.string(forKey: "settingsSpendDashboardPeriod") == "rolling:7")
        controller.selectPeriod(.allTime)
        #expect(defaults.string(forKey: "settingsSpendDashboardPeriod") == "all")
        controller.selectPeriod(.monthToDate)
        #expect(controller.selectedPeriod == .monthToDate)
        #expect(defaults.string(forKey: "settingsSpendDashboardPeriod") == "month-to-date")
        controller.selectPeriod(.rolling(days: 90))
        #expect(controller.selectedPeriod == .rolling(days: 90))
    }

    private nonisolated static let fixtureNow = Date(timeIntervalSince1970: 1_784_179_200)

    private static func dashboardController(
        settings: SettingsStore,
        store: UsageStore) -> SpendDashboardController
    {
        SpendDashboardController(
            userDefaults: settings.userDefaults,
            requestBuilder: { mode in
                await SpendDashboardSource.makeRequest(
                    settings: settings,
                    store: store,
                    mode: mode,
                    now: Self.fixtureNow)
            },
            nowProvider: { Self.fixtureNow })
    }

    static func controller(gate: SpendDashboardResultBatchGate) -> SpendDashboardController {
        let controllerBox = SpendDashboardControllerBox()
        let captureStore = SpendDashboardCapturedInputStore()
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                let configuration = controllerBox.controller?.configuration
                    ?? Self.configuration(account: "pending")
                return await SpendDashboardLoadRequest(
                    configuration: configuration,
                    capturedInputs: mode == .captureOnly ? captureStore.inputs : [],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: Date(timeIntervalSince1970: 1_784_179_200),
                    force: mode.forcesLoader)
            },
            loader: { request in
                let result = await gate.load(request)
                await captureStore.replace(with: result.inputs)
                return result
            })
        controllerBox.controller = controller
        return controller
    }

    private static func request(
        configuration: SpendDashboardConfiguration,
        force: Bool) -> SpendDashboardLoadRequest
    {
        SpendDashboardLoadRequest(
            configuration: configuration,
            capturedInputs: [],
            unavailableSourceIDs: [],
            codexRequests: [],
            now: Date(timeIntervalSince1970: 1_784_179_200),
            force: force)
    }

    private static func configuration(
        account: String,
        revision: String = "",
        sourceOwnershipFingerprint: String = "") -> SpendDashboardConfiguration
    {
        SpendDashboardConfiguration(
            costUsageEnabled: true,
            providerIDs: [UsageProvider.codex.rawValue],
            codexAccountIdentities: [account],
            sourceOwnershipFingerprints: [sourceOwnershipFingerprint],
            sourceRevisions: [revision])
    }

    private static func input(
        id: String? = nil,
        provider: UsageProvider = .codex,
        cost: Double) -> SpendDashboardModel.ProviderInput
    {
        let entry = CostUsageDailyReport.Entry(
            date: "2026-07-15",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: 10,
            costUSD: cost,
            modelsUsed: nil,
            modelBreakdowns: nil)
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 10,
            last30DaysCostUSD: cost,
            currencyCode: "USD",
            daily: [entry],
            updatedAt: Date(timeIntervalSince1970: 1_784_179_200))
        return SpendDashboardModel.ProviderInput(
            id: id,
            provider: provider,
            displayName: provider.rawValue,
            snapshot: snapshot)
    }
}

@MainActor
extension SpendDashboardControllerTests {
    @Test
    func `Mistral observation hours quantize in display calendar for half-hour time zones`() async throws {
        var kolkata = Calendar(identifier: .gregorian)
        kolkata.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let iso = ISO8601DateFormatter()
        let startDate = try #require(iso.date(from: "2024-12-20T00:00:00Z"))
        let jan02 = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        let firstFetchAt = try #require(iso.date(from: "2025-01-02T10:15:00Z")) // 15:45 IST
        let refreshAt = try #require(iso.date(from: "2025-01-02T12:45:00Z")) // 18:15 IST
        let viewNow = try #require(iso.date(from: "2025-01-02T12:50:00Z")) // 18:20 IST
        let afterMidnightNow = try #require(iso.date(from: "2025-01-03T00:05:00Z")) // 05:35 IST
        let bucket18IST = try #require(iso.date(from: "2025-01-02T12:30:00Z")) // 18:00 IST
        let bucket03IST = try #require(iso.date(from: "2025-01-02T21:30:00Z")) // 03:00 IST (Jan 3)

        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-mistral-kolkata-observation-hour",
            provider: .mistral)
        settings.costUsageBucketTimeZoneIdentifier = "Asia/Kolkata"
        let store = SpendDashboardTestStore.make(settings: settings)

        func publishMistral(fetchedAt: Date) -> SpendDashboardModel.ProviderInput {
            let usage = MistralUsageSnapshot(
                totalCost: 0,
                currency: "USD",
                currencySymbol: "$",
                totalInputTokens: 0,
                totalOutputTokens: 0,
                totalCachedTokens: 0,
                modelCount: 0,
                daily: [],
                startDate: startDate,
                endDate: jan02,
                updatedAt: fetchedAt)
            let tokenSnapshot = usage.toCostUsageTokenSnapshot(historyDays: 30)
            store._setSnapshotForTesting(usage.toUsageSnapshot(), provider: .mistral)
            store._setTokenSnapshotForTesting(tokenSnapshot, provider: .mistral)
            return SpendDashboardModel.ProviderInput(
                provider: .mistral,
                displayName: "Mistral",
                snapshot: tokenSnapshot)
        }

        let firstInput = publishMistral(fetchedAt: firstFetchAt)
        let firstConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)

        var latestPublication = SpendDashboardPublication.empty
        let gate = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                SpendDashboardLoadRequest(
                    configuration: firstConfiguration,
                    capturedInputs: [],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: firstFetchAt,
                    force: mode.forcesLoader)
            },
            loader: { request in await gate.load(request) },
            publicationHandler: { publication in
                latestPublication = publication
            })

        controller.update(configuration: firstConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [firstInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.generation == 1)

        _ = publishMistral(fetchedAt: refreshAt)
        let refreshedConfiguration = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(refreshedConfiguration.sourceRevisions == firstConfiguration.sourceRevisions)
        #expect(refreshedConfiguration.sourceObservationHours["mistral"] == bucket18IST)

        controller.update(configuration: refreshedConfiguration)
        #expect(controller.generation == 1)
        #expect(!controller.isRefreshing)

        let model = latestPublication.model(
            requestedDays: 7,
            now: viewNow,
            calendar: kolkata,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.mistral])
        let trend = try #require(model.overviewTrend)
        #expect(trend.hours.buckets.first { $0.date == bucket18IST }?.total.value == 0)
        #expect(!trend.hours.total.hasGap)

        let afterMidnightModel = latestPublication.model(
            requestedDays: 7,
            now: afterMidnightNow,
            calendar: kolkata,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.mistral])
        let afterMidnightTrend = try #require(afterMidnightModel.overviewTrend)
        #expect(afterMidnightTrend.hours.buckets.first { $0.date == bucket18IST }?.total.value == nil)
        #expect(afterMidnightTrend.hours.buckets.first { $0.date == bucket03IST }?.total.value == nil)
        #expect(afterMidnightTrend.hours.total.hasGap)
    }

    @Test
    func `Mistral billing-day completion publishes via display-only updates in half-hour zones`() async throws {
        var kolkata = Calendar(identifier: .gregorian)
        kolkata.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let iso = ISO8601DateFormatter()
        let startDate = try #require(iso.date(from: "2024-12-20T00:00:00Z"))
        let jan02UTC = try #require(iso.date(from: "2025-01-02T00:00:00Z"))
        let jan03UTC = try #require(iso.date(from: "2025-01-03T00:00:00Z"))
        let jan02IST = kolkata.startOfDay(for: jan02UTC)
        let beforeCloseAt = try #require(iso.date(from: "2025-01-02T23:45:00Z")) // 05:15 IST (Jan 3)
        let afterCloseAt = try #require(iso.date(from: "2025-01-03T00:05:00Z")) // 05:35 IST (Jan 3)
        let bucket05IST = try #require(iso.date(from: "2025-01-02T23:30:00Z")) // 05:00 IST (Jan 3)

        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-mistral-kolkata-day-completion",
            provider: .mistral)
        settings.costUsageBucketTimeZoneIdentifier = "Asia/Kolkata"
        let store = SpendDashboardTestStore.make(settings: settings)

        func publishMistral(fetchedAt: Date) -> SpendDashboardModel.ProviderInput {
            let usage = MistralUsageSnapshot(
                totalCost: 0,
                currency: "USD",
                currencySymbol: "$",
                totalInputTokens: 0,
                totalOutputTokens: 0,
                totalCachedTokens: 0,
                modelCount: 0,
                daily: [],
                startDate: startDate,
                endDate: jan02UTC,
                updatedAt: fetchedAt)
            let tokenSnapshot = usage.toCostUsageTokenSnapshot(historyDays: 30)
            store._setSnapshotForTesting(usage.toUsageSnapshot(), provider: .mistral)
            store._setTokenSnapshotForTesting(tokenSnapshot, provider: .mistral)
            return SpendDashboardModel.ProviderInput(
                provider: .mistral,
                displayName: "Mistral",
                snapshot: tokenSnapshot)
        }

        let initialInput = publishMistral(fetchedAt: beforeCloseAt)
        let initialConfig = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(initialConfig.sourceObservationHours["mistral"] == bucket05IST)

        var latestPublication = SpendDashboardPublication.empty
        let gate = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                SpendDashboardLoadRequest(
                    configuration: initialConfig,
                    capturedInputs: [],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: beforeCloseAt,
                    force: mode.forcesLoader)
            },
            loader: { request in await gate.load(request) },
            publicationHandler: { publication in latestPublication = publication })

        controller.update(configuration: initialConfig)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [initialInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.generation == 1)

        // Before the post-midnight refresh, the elapsed Jan 2 UTC bucket has unobserved minutes.
        let beforeRefreshTrend = try #require(latestPublication.model(
            requestedDays: 7,
            now: afterCloseAt,
            calendar: kolkata,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.mistral]).overviewTrend)
        #expect(beforeRefreshTrend.week.buckets.first { $0.date == jan02IST }?.total.value == nil)
        #expect(beforeRefreshTrend.week.buckets.first { $0.date == jan02IST }?.total.hasGap == true)
        #expect(beforeRefreshTrend.month.buckets.first { $0.date == jan02IST }?.total.value == nil)
        #expect(beforeRefreshTrend.month.buckets.first { $0.date == jan02IST }?.total.hasGap == true)

        // Refreshing identical rows after 00:00 UTC still falls in 05:00 IST, but must advance to 00:00 UTC.
        _ = publishMistral(fetchedAt: afterCloseAt)
        let settledConfig = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(settledConfig.sourceRevisions == initialConfig.sourceRevisions)
        #expect(settledConfig.sourceObservationHours["mistral"] == jan03UTC)
        #expect(settledConfig != initialConfig)

        controller.update(configuration: settledConfig)
        #expect(controller.generation == 1)
        #expect(!controller.isRefreshing)

        let settledTrend = try #require(latestPublication.model(
            requestedDays: 7,
            now: afterCloseAt,
            calendar: kolkata,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.mistral]).overviewTrend)
        for series in [settledTrend.week, settledTrend.month] {
            let bucket = try #require(series.buckets.first { $0.date == jan02IST })
            #expect(bucket.total.value == 0)
            #expect(!bucket.total.hasGap)
        }
    }

    @Test
    func `Grok refresh crossing UTC scanner midnight reloads under Los Angeles reporting`() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var la = Calendar(identifier: .gregorian)
        la.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let iso = ISO8601DateFormatter()
        let beforeMidnightUTC = try #require(iso.date(from: "2025-01-01T23:55:00Z")) // Jan 1 15:55 PST
        let afterMidnightUTC = try #require(iso.date(from: "2025-01-02T01:05:00Z")) // Jan 1 17:05 PST
        let hour16PST = try #require(iso.date(from: "2025-01-02T00:00:00Z")) // Jan 1 16:00 PST (Jan 2 00:00 UTC)

        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-grok-utc-midnight-la",
            provider: .grok)
        settings.costUsageBucketTimeZoneIdentifier = "America/Los_Angeles"
        let store = SpendDashboardTestStore.make(settings: settings)

        func makeGrokInput(scannedAt: Date) throws -> SpendDashboardModel.ProviderInput {
            let summary = GrokLocalSessionSummary(
                totalTokens: 150,
                daily: [
                    GrokLocalDailyBucket(
                        date: "2024-12-31",
                        totalTokens: 150,
                        sessionCount: 1,
                        models: ["grok-3"],
                        costUSD: 0.25),
                ],
                scannedAt: scannedAt,
                calendar: utc)
            let tokenSnapshot = try #require(summary.toCostUsageTokenSnapshot(historyDays: 30))
            store._setTokenSnapshotForTesting(tokenSnapshot, provider: .grok)
            return SpendDashboardModel.ProviderInput(
                provider: .grok,
                displayName: "Grok",
                snapshot: tokenSnapshot)
        }

        let initialInput = try makeGrokInput(scannedAt: beforeMidnightUTC)
        let initialConfig = SpendDashboardSource.configuration(settings: settings, store: store)

        var latestPublication = SpendDashboardPublication.empty
        let gate = SpendDashboardResultBatchGate()
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                SpendDashboardLoadRequest(
                    configuration: SpendDashboardSource.configuration(settings: settings, store: store),
                    capturedInputs: [],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: afterMidnightUTC,
                    force: mode.forcesLoader)
            },
            loader: { request in await gate.load(request) },
            publicationHandler: { publication in latestPublication = publication })

        controller.update(configuration: initialConfig)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [initialInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.generation == 1)

        // Crossing UTC scanner midnight stays on Jan 1 PST, but sourceRevisions must advance so the
        // controller adopts the new UTC scan day instead of clamping to the prior day.
        let rolledInput = try makeGrokInput(scannedAt: afterMidnightUTC)
        let rolledConfig = SpendDashboardSource.configuration(settings: settings, store: store)
        #expect(rolledConfig.sourceRevisions != initialConfig.sourceRevisions)

        controller.update(configuration: rolledConfig)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(inputs: [rolledInput], failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        #expect(controller.generation == 2)

        let trend = try #require(latestPublication.model(
            requestedDays: 7,
            now: afterMidnightUTC,
            calendar: la,
            preferredCurrencyCode: "USD",
            includeOverviewTrend: true,
            providerScope: [.grok]).overviewTrend)
        let bucket16PST = try #require(trend.hours.buckets.first { $0.date == hour16PST })
        #expect(bucket16PST.total.value == 0)
        #expect(!bucket16PST.total.hasGap)
    }

    @Test
    func `capture keeps inclusive claude totals when pi source is absent`() async throws {
        let settings = SpendDashboardTestStore.settings(
            suiteName: "SpendDashboardControllerTests-pi-absent-projection",
            provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        let inclusive = Self.input(provider: .claude, cost: 9).snapshot
        let native = Self.input(provider: .claude, cost: 4).snapshot
        store._setSpendDashboardTokenSnapshotForTesting(
            inclusive,
            for: .claude,
            accounting: .includesPi(scope: "pi-scope", native: native))

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly)

        let captured = try #require(request.capturedInputs.first)
        #expect(request.capturedInputs.count == 1)
        #expect(captured.provider == .claude)
        #expect(captured.snapshot.last30DaysCostUSD == inclusive.last30DaysCostUSD)
    }

    @Test
    func `hidden pi source still owns pi rows in the claude projection`() async throws {
        let settings = testSettingsStore(suiteName: "SpendDashboardControllerTests-pi-hidden-projection")
        settings.costUsageEnabled = true
        enableTestProviders([.claude, .pi], settings: settings)
        settings.spendDashboardHiddenSourceIDs = [UsageProvider.pi.rawValue]
        let store = SpendDashboardTestStore.make(settings: settings)
        let inclusive = Self.input(provider: .claude, cost: 9).snapshot
        let native = Self.input(provider: .claude, cost: 4).snapshot
        let pi = Self.input(provider: .pi, cost: 5).snapshot
        store._setSpendDashboardTokenSnapshotForTesting(
            inclusive,
            for: .claude,
            accounting: .includesPi(scope: "pi-scope", native: native))
        store._setSpendDashboardTokenSnapshotForTesting(pi, for: .pi)

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .captureOnly)

        let claude = try #require(request.capturedInputs.first { $0.provider == .claude })
        #expect(request.configuration.hiddenSourceIDs == [UsageProvider.pi.rawValue])
        #expect(claude.snapshot.last30DaysCostUSD == native.last30DaysCostUSD)
    }
}

@MainActor
struct SpendDashboardRequestTimeTests {
    @Test
    func `default request time resolves after provider refresh boundary`() async throws {
        let (settings, store) = Self.store(suiteName: "SpendDashboardRequestTimeTests-capture")
        let refreshFinished = LockIsolated(false)
        store._test_tokenUsageRefreshOverride = { _, _ in
            refreshFinished.setValue(true)
        }
        let afterMidnight = try #require(ISO8601DateFormatter().date(from: "2026-07-17T00:00:01Z"))

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .forceRefresh,
            nowProvider: {
                #expect(refreshFinished.value)
                return afterMidnight
            })

        #expect(request.now == afterMidnight)
    }

    @Test
    func `explicit request time remains authoritative after refresh`() async throws {
        let (settings, store) = Self.store(suiteName: "SpendDashboardRequestTimeTests-explicit")
        store._test_tokenUsageRefreshOverride = { _, _ in }
        let injected = try #require(ISO8601DateFormatter().date(from: "2026-07-16T23:59:59Z"))

        let request = await SpendDashboardSource.makeRequest(
            settings: settings,
            store: store,
            mode: .forceRefresh,
            now: injected,
            nowProvider: {
                Issue.record("Explicit request time must not read the default clock")
                return Date.distantFuture
            })

        #expect(request.now == injected)
    }

    private static func store(suiteName: String) -> (SettingsStore, UsageStore) {
        let settings = SpendDashboardTestStore.settings(suiteName: suiteName, provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        return (settings, store)
    }
}

@MainActor
struct SpendDashboardControllerRevisionTests {
    #if DEBUG
    @Test
    func `independent history is hashed once per publication across configuration reads`() {
        let (settings, store) = Self.revisionStore(suiteName: "SpendDashboardControllerTests-hash-count")
        let counter = CostUsageTestCounter()
        SpendDashboardSource.$observeSnapshotRevision.withValue(counter.increment) {
            let initial = Self.configuration(snapshot: Self.completenessSnapshot(), settings: settings, store: store)
            for _ in 0..<3 {
                #expect(SpendDashboardSource.configuration(settings: settings, store: store) == initial)
            }
            #expect(counter.value == 1)

            let replacement = Self.configuration(
                snapshot: Self.completenessSnapshot(entryRequestCount: 2), settings: settings, store: store)
            #expect(replacement.sourceRevisions != initial.sourceRevisions)
            #expect(counter.value == 2)
        }
    }
    #endif

    private struct CompletenessReloadCase {
        let name: String
        let snapshot: CostUsageTokenSnapshot
        let expectedTokens: Int?
        let expectedCost: Double?
        let expectedCompleteness: SpendDashboardModel.ModelHistoryCompleteness
    }

    @Test
    func `snapshot revision includes every dashboard completeness metric`() {
        let baseline = Self.completenessSnapshot()
        let baselineRevision = Self.sourceRevision(
            snapshot: baseline,
            suiteName: "SpendDashboardControllerTests-completeness-revision-baseline")
        let mutations: [(String, CostUsageTokenSnapshot)] = [
            ("history coverage", Self.completenessSnapshot(historyCoverageIsEstablished: false)),
            ("last 30 day tokens", Self.completenessSnapshot(last30DaysTokens: 1)),
            ("last 30 day cost", Self.completenessSnapshot(last30DaysCostUSD: 1)),
            ("last 30 day requests", Self.completenessSnapshot(last30DaysRequests: 1)),
            ("entry input tokens", Self.completenessSnapshot(entryInputTokens: 1)),
            ("entry cache read tokens", Self.completenessSnapshot(entryCacheReadTokens: 1)),
            ("entry cache creation tokens", Self.completenessSnapshot(entryCacheCreationTokens: 1)),
            ("entry output tokens", Self.completenessSnapshot(entryOutputTokens: 1)),
            ("entry request count", Self.completenessSnapshot(entryRequestCount: 1)),
            ("breakdown request count", Self.completenessSnapshot(breakdownRequestCount: 1)),
            ("breakdown standard cost", Self.completenessSnapshot(breakdownStandardCostUSD: 1)),
            ("breakdown priority cost", Self.completenessSnapshot(breakdownPriorityCostUSD: 1)),
            ("breakdown standard tokens", Self.completenessSnapshot(breakdownStandardTokens: 1)),
            ("breakdown priority tokens", Self.completenessSnapshot(breakdownPriorityTokens: 1)),
        ]

        for (index, mutation) in mutations.enumerated() {
            let revision = Self.sourceRevision(
                snapshot: mutation.1,
                suiteName: "SpendDashboardControllerTests-completeness-revision-\(index)")
            #expect(revision != baselineRevision, "\(mutation.0) must affect the snapshot revision")
        }
    }

    @Test
    func `same amounts and timestamp still publish detail completeness and chat classification`() {
        let snapshots = [false, true].flatMap { isProjectless in
            [false, true].map { complete in
                CostUsageTokenSnapshot(
                    sessionTokens: nil,
                    sessionCostUSD: nil,
                    last30DaysTokens: 10,
                    last30DaysCostUSD: 1,
                    daily: [],
                    projects: [.init(
                        name: "Synthetic workspace",
                        path: "/synthetic/workspace",
                        totalTokens: 10,
                        totalCostUSD: 1,
                        daily: [],
                        modelBreakdowns: nil,
                        isProjectless: isProjectless)],
                    detailsAreComplete: complete,
                    updatedAt: Date(timeIntervalSince1970: 1_784_179_200))
            }
        }
        let revisions = snapshots.enumerated().map { index, snapshot in
            Self.sourceRevision(snapshot: snapshot, suiteName: "SpendDashboardDetailRevision-\(index)")
        }
        #expect(Set(revisions).count == snapshots.count)
    }

    @Test
    func `same timestamp completeness mutations reload with metric specific validity`() async throws {
        let mutations: [CompletenessReloadCase] = [
            .init(
                name: "last 30 day aggregates",
                snapshot: Self.completenessSnapshot(
                    date: "malformed",
                    last30DaysTokens: 1,
                    last30DaysCostUSD: 1),
                expectedTokens: nil,
                expectedCost: nil,
                expectedCompleteness: .incomplete),
            .init(
                name: "entry request count",
                snapshot: Self.completenessSnapshot(date: "malformed", entryRequestCount: 1),
                expectedTokens: 0,
                expectedCost: 0,
                expectedCompleteness: .complete),
            .init(
                name: "breakdown standard cost",
                snapshot: Self.completenessSnapshot(date: "malformed", breakdownStandardCostUSD: 1),
                expectedTokens: 0,
                expectedCost: nil,
                expectedCompleteness: .incomplete),
        ]

        for (index, mutation) in mutations.enumerated() {
            let baseline = Self.completenessSnapshot(date: "malformed")
            let (settings, store) = Self.revisionStore(
                suiteName: "SpendDashboardControllerTests-completeness-reload-\(index)")
            let baselineConfiguration = Self.configuration(snapshot: baseline, settings: settings, store: store)
            let replacementConfiguration = Self.configuration(
                snapshot: mutation.snapshot,
                settings: settings,
                store: store)
            let gate = SpendDashboardResultBatchGate()
            let controller = Self.controller(gate: gate)

            #expect(
                baselineConfiguration.sourceRevisions != replacementConfiguration.sourceRevisions,
                "\(mutation.name) must invalidate the dashboard request")

            controller.update(configuration: baselineConfiguration)
            try await gate.waitForPendingCount(1)
            gate.resume(at: 0, result: .init(
                inputs: [Self.input(provider: .claude, snapshot: baseline)],
                failedSourceIDs: []))
            await expectEventually { !controller.isRefreshing }
            #expect(controller.model.groups.first?.providers.first?.totalTokens == 0)
            #expect(controller.model.groups.first?.modelHistoryCompleteness == .complete)

            controller.update(configuration: replacementConfiguration)
            try await gate.waitForPendingCount(1)
            gate.resume(at: 0, result: .init(
                inputs: [Self.input(provider: .claude, snapshot: mutation.snapshot)],
                failedSourceIDs: []))
            await expectEventually { !controller.isRefreshing }

            #expect(controller.generation == 2, "\(mutation.name) must trigger a replacement load")
            #expect(controller.model.groups.first?.providers.first?.totalTokens == mutation.expectedTokens)
            #expect(controller.model.groups.first?.providers.first?.totalCost == mutation.expectedCost)
            #expect(
                controller.model.groups.first?.modelHistoryCompleteness == mutation.expectedCompleteness)
            #expect(controller.model.groups.first?.dailyPoints.isEmpty == true)
        }
    }

    @Test
    func `cached request aggregate replacement reloads ledger availability`() async throws {
        let baseline = Self.completenessSnapshot(entryRequestCount: 3)
        let replacement = Self.completenessSnapshot(
            last30DaysRequests: 99,
            entryRequestCount: 3)
        let (settings, store) = Self.revisionStore(
            suiteName: "SpendDashboardControllerTests-request-aggregate-replacement")
        let baselineConfiguration = Self.configuration(snapshot: baseline, settings: settings, store: store)
        let baselineRevision = store.tokenSnapshotPublicationRevision(for: .claude)
        let replacementConfiguration = Self.configuration(snapshot: replacement, settings: settings, store: store)
        let gate = SpendDashboardResultBatchGate()
        let controller = Self.controller(gate: gate)

        #expect(store.tokenSnapshotPublicationRevision(for: .claude) == baselineRevision)
        #expect(baseline.daily == replacement.daily)
        #expect(baselineConfiguration.sourceRevisions != replacementConfiguration.sourceRevisions)

        controller.update(configuration: baselineConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(
            inputs: [Self.input(provider: .claude, snapshot: baseline)],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }
        let baselineGroup = try #require(controller.model.groups.first)
        #expect(baselineGroup.dailySummaries.contains { $0.requestCount == 3 })

        controller.update(configuration: replacementConfiguration)
        try await gate.waitForPendingCount(1)
        gate.resume(at: 0, result: .init(
            inputs: [Self.input(provider: .claude, snapshot: replacement)],
            failedSourceIDs: []))
        await expectEventually { !controller.isRefreshing }

        #expect(controller.generation == 2)
        let replacementGroup = try #require(controller.model.groups.first)
        #expect(replacementGroup.dailySummaries.allSatisfy { $0.requestCount == nil })
    }

    private static func controller(gate: SpendDashboardResultBatchGate) -> SpendDashboardController {
        let controllerBox = SpendDashboardControllerBox()
        let controller = SpendDashboardController(
            requestBuilder: { mode in
                let configuration = controllerBox.controller?.configuration
                    ?? SpendDashboardConfiguration(
                        costUsageEnabled: false,
                        providerIDs: [],
                        codexAccountIdentities: [])
                return SpendDashboardLoadRequest(
                    configuration: configuration,
                    capturedInputs: [],
                    unavailableSourceIDs: [],
                    codexRequests: [],
                    now: Date(timeIntervalSince1970: 1_784_179_200),
                    force: mode.forcesLoader)
            },
            loader: { request in await gate.load(request) })
        controllerBox.controller = controller
        return controller
    }

    private static func revisionStore(suiteName: String) -> (SettingsStore, UsageStore) {
        let settings = SpendDashboardTestStore.settings(suiteName: suiteName, provider: .claude)
        let store = SpendDashboardTestStore.make(settings: settings)
        return (settings, store)
    }

    private static func configuration(
        snapshot: CostUsageTokenSnapshot,
        settings: SettingsStore,
        store: UsageStore) -> SpendDashboardConfiguration
    {
        store._setSpendDashboardTokenSnapshotForTesting(snapshot, for: .claude)
        return SpendDashboardSource.configuration(settings: settings, store: store)
    }

    private static func sourceRevision(
        snapshot: CostUsageTokenSnapshot,
        suiteName: String) -> [String]
    {
        let (settings, store) = Self.revisionStore(suiteName: suiteName)
        return Self.configuration(snapshot: snapshot, settings: settings, store: store).sourceRevisions
    }

    private static func completenessSnapshot(
        date: String = "2026-07-15",
        historyCoverageIsEstablished: Bool = true,
        last30DaysTokens: Int? = 0,
        last30DaysCostUSD: Double? = 0,
        last30DaysRequests: Int? = nil,
        entryInputTokens: Int? = nil,
        entryCacheReadTokens: Int? = nil,
        entryCacheCreationTokens: Int? = nil,
        entryOutputTokens: Int? = nil,
        entryRequestCount: Int? = nil,
        breakdownRequestCount: Int? = nil,
        breakdownStandardCostUSD: Double? = nil,
        breakdownPriorityCostUSD: Double? = nil,
        breakdownStandardTokens: Int? = nil,
        breakdownPriorityTokens: Int? = nil) -> CostUsageTokenSnapshot
    {
        let breakdown = CostUsageDailyReport.ModelBreakdown(
            modelName: "",
            costUSD: 0,
            totalTokens: 0,
            requestCount: breakdownRequestCount,
            standardCostUSD: breakdownStandardCostUSD,
            priorityCostUSD: breakdownPriorityCostUSD,
            standardTokens: breakdownStandardTokens,
            priorityTokens: breakdownPriorityTokens)
        let entry = CostUsageDailyReport.Entry(
            date: date,
            inputTokens: entryInputTokens,
            outputTokens: entryOutputTokens,
            cacheReadTokens: entryCacheReadTokens,
            cacheCreationTokens: entryCacheCreationTokens,
            totalTokens: 0,
            requestCount: entryRequestCount,
            costUSD: 0,
            modelsUsed: nil,
            modelBreakdowns: [breakdown])
        return CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: last30DaysTokens,
            last30DaysCostUSD: last30DaysCostUSD,
            last30DaysRequests: last30DaysRequests,
            historyCoverageIsEstablished: historyCoverageIsEstablished,
            daily: [entry],
            updatedAt: Date(timeIntervalSince1970: 1_784_179_200))
    }

    private static func input(
        provider: UsageProvider,
        snapshot: CostUsageTokenSnapshot) -> SpendDashboardModel.ProviderInput
    {
        SpendDashboardModel.ProviderInput(
            provider: provider,
            displayName: provider.rawValue,
            snapshot: snapshot)
    }
}

@MainActor
private final class SpendDashboardControllerBox {
    var controller: SpendDashboardController?
}

private actor SpendDashboardRefreshRecorder {
    private(set) var providers: [UsageProvider] = []

    func append(_ provider: UsageProvider) {
        self.providers.append(provider)
    }
}

private actor SpendDashboardForceRecorder {
    private(set) var values: [SpendDashboardRequestBuildMode] = []

    func append(_ mode: SpendDashboardRequestBuildMode) {
        self.values.append(mode)
    }
}

private actor SpendDashboardCapturedInputStore {
    private(set) var inputs: [SpendDashboardModel.ProviderInput] = []

    func replace(with inputs: [SpendDashboardModel.ProviderInput]) {
        self.inputs = inputs
    }
}

private actor SpendDashboardCodexLoadRecorder {
    private(set) var contexts: [CodexSpendSnapshotLoadContext] = []

    func record(_ context: CodexSpendSnapshotLoadContext) {
        self.contexts.append(context)
    }
}

private actor SpendDashboardLoadResultRecorder {
    private(set) var results: [SpendDashboardLoadResult] = []

    func record(_ result: SpendDashboardLoadResult) {
        self.results.append(result)
    }
}
