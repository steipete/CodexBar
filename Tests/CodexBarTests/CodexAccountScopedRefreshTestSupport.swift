import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

extension CodexAccountScopedRefreshTests {
    func makeSettingsStore(suite: String) -> SettingsStore {
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults(), prepareDefaults: {
            $0.set(true, forKey: "providerDetectionCompleted")
        })
        settings._test_activeManagedCodexAccount = nil
        settings._test_activeManagedCodexRemoteHomePath = nil
        settings._test_unreadableManagedCodexAccountStore = false
        settings._test_managedCodexAccountStoreURL = nil
        settings._test_liveSystemCodexAccount = nil
        settings._test_codexReconciliationEnvironment = nil
        settings.providerDetectionCompleted = true
        return settings
    }

    static func writeCodexAuthFile(
        homeURL: URL,
        email: String,
        plan: String,
        accountId: String? = nil) throws
    {
        try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        var tokens: [String: Any] = [
            "accessToken": "access-token",
            "refreshToken": "refresh-token",
            "idToken": Self.fakeJWT(email: email, plan: plan, accountId: accountId),
        ]
        if let accountId {
            tokens["accountId"] = accountId
        }
        let data = try JSONSerialization.data(withJSONObject: ["tokens": tokens], options: [.sortedKeys])
        try data.write(to: homeURL.appendingPathComponent("auth.json"))
    }

    static func fakeJWT(email: String, plan: String, accountId: String? = nil) -> String {
        let header = (try? JSONSerialization.data(withJSONObject: ["alg": "none"])) ?? Data()
        var authClaims: [String: Any] = [
            "chatgpt_plan_type": plan,
        ]
        if let accountId {
            authClaims["chatgpt_account_id"] = accountId
        }
        let payload = (try? JSONSerialization.data(withJSONObject: [
            "email": email,
            "chatgpt_plan_type": plan,
            "https://api.openai.com/auth": authClaims,
        ])) ?? Data()

        func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        }

        return "\(base64URL(header)).\(base64URL(payload))."
    }

    func makeUsageStore(
        settings: SettingsStore,
        environmentBase: [String: String] = [:],
        codexAccountUsageSnapshotStore: (any CodexAccountUsageSnapshotStoring)? = nil) -> UsageStore
    {
        let root = CodexCredentialFixtures.root
            .appendingPathComponent("codexbar-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        var environment = [
            "HOME": root.path,
            "CODEX_HOME": root.appendingPathComponent(".codex", isDirectory: true).path,
            "XDG_CONFIG_HOME": root.appendingPathComponent(".config", isDirectory: true).path,
        ]
        if let reconciliationEnvironment = settings._test_codexReconciliationEnvironment {
            environment.merge(reconciliationEnvironment) { _, override in override }
        }
        environment.merge(environmentBase) { _, override in override }
        settings._test_codexReconciliationEnvironment = environment
        return UsageStore(
            fetcher: UsageFetcher(environment: environment),
            browserDetection: BrowserDetection(homeDirectory: environment["HOME"] ?? root.path, cacheTTL: 0),
            settings: settings,
            codexAccountUsageSnapshotStore: codexAccountUsageSnapshotStore,
            startupBehavior: .testing,
            environmentBase: environment)
    }

    func liveAccount(email: String, identity: CodexIdentity = .unresolved) -> ObservedSystemCodexAccount {
        let workspaceAccountID: String? = switch identity {
        case let .providerAccount(id):
            id
        case .emailOnly, .unresolved:
            nil
        }
        return CodexAccountTestFixtures.live(email: email, workspaceAccountID: workspaceAccountID, identity: identity)
    }

    func codexSnapshot(email: String, usedPercent: Double) -> UsageSnapshot {
        CodexAccountTestFixtures.usage(
            usedPercent: usedPercent,
            identity: CodexAccountTestFixtures.identity(email: email, loginMethod: "Pro"))
    }

    func credits(remaining: Double) -> CreditsSnapshot {
        CreditsSnapshot(remaining: remaining, events: [], updatedAt: Date())
    }

    func dashboard(email: String, creditsRemaining: Double, usedPercent: Double) -> OpenAIDashboardSnapshot {
        OpenAIDashboardSnapshot(
            signedInEmail: email,
            codeReviewRemainingPercent: 88,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            primaryLimit: RateWindow(
                usedPercent: usedPercent,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondaryLimit: nil,
            creditsRemaining: creditsRemaining,
            accountPlan: "Pro",
            updatedAt: Date())
    }

    func makeManagedAccountStoreURL(accounts: [ManagedCodexAccount]) throws -> URL {
        let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FileManagedCodexAccountStore(fileURL: storeURL)
        try store.storeAccounts(ManagedCodexAccountSet(
            version: FileManagedCodexAccountStore.currentVersion,
            accounts: accounts))
        return storeURL
    }

    @MainActor
    func withCodexVisibleAccountFailureStore(
        suite: String,
        errorMessage: String,
        body: (UsageStore, RecordingCodexAccountUsageSnapshotStore, [CodexAccountUsageSnapshot]) async throws -> Void)
        async throws
    {
        let settings = self.makeSettingsStore(suite: suite)
        settings.refreshFrequency = .manual
        settings.multiAccountMenuLayout = .stacked
        settings._test_liveSystemCodexAccount = self.liveAccount(email: "live@example.com")
        settings.codexActiveSource = .liveSystem

        let managedAccountID = try #require(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-111111111111"))
        let managedAccount = CodexAccountTestFixtures.managed(
            id: managedAccountID,
            email: "managed@example.com",
            managedHomePath: "/tmp/managed-home")
        let storeURL = try self.makeManagedAccountStoreURL(accounts: [managedAccount])
        defer {
            settings._test_managedCodexAccountStoreURL = nil
            settings._test_liveSystemCodexAccount = nil
            try? FileManager.default.removeItem(at: storeURL)
        }
        settings._test_managedCodexAccountStoreURL = storeURL

        let priorSnapshots = settings.codexVisibleAccountProjection.visibleAccounts.map { account in
            CodexAccountUsageSnapshot(
                account: account,
                snapshot: self.codexSnapshot(email: account.email, usedPercent: 17),
                error: nil,
                sourceLabel: "cached")
        }
        let snapshotStore = RecordingCodexAccountUsageSnapshotStore(initialSnapshots: priorSnapshots)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            codexAccountUsageSnapshotStore: snapshotStore,
            startupBehavior: .testing)
        self.installFailingCodexProvider(
            on: store,
            error: TestRefreshError(message: errorMessage))

        try await body(store, snapshotStore, priorSnapshots)
    }

    func installBlockingCodexProvider(on store: UsageStore, blocker: BlockingCodexFetchStrategy) {
        let baseSpec = store.providerSpecs[.codex]!
        store.providerSpecs[.codex] = Self.makeCodexProviderSpec(baseSpec: baseSpec) {
            try await blocker.awaitResult()
        }
    }

    func installImmediateCodexProvider(on store: UsageStore, snapshot: UsageSnapshot) {
        let baseSpec = store.providerSpecs[.codex]!
        store.providerSpecs[.codex] = Self.makeCodexProviderSpec(baseSpec: baseSpec) {
            snapshot
        }
    }

    func installFailingCodexProvider(on store: UsageStore, error: Error) {
        let baseSpec = store.providerSpecs[.codex]!
        store.providerSpecs[.codex] = Self.makeThrowingCodexProviderSpec(baseSpec: baseSpec) {
            throw error
        }
    }

    func installContextualCodexProvider(
        on store: UsageStore,
        sourceLabel: String = "test-codex",
        kind: ProviderFetchKind = .cli,
        loader: @escaping @Sendable (ProviderFetchContext) async throws -> UsageSnapshot)
    {
        let baseSpec = store.providerSpecs[.codex]!
        store.providerSpecs[.codex] = Self.makeCodexProviderSpec(baseSpec: baseSpec) { _ in
            [ContextualTestCodexFetchStrategy(loader: loader, sourceLabel: sourceLabel, kind: kind)]
        }
    }

    static func makeCodexProviderSpec(
        baseSpec: ProviderSpec,
        loader: @escaping @Sendable () async throws -> UsageSnapshot) -> ProviderSpec
    {
        let baseDescriptor = baseSpec.descriptor
        let strategy = TestCodexFetchStrategy(loader: loader)
        let descriptor = ProviderDescriptor(
            id: .codex,
            metadata: baseDescriptor.metadata,
            branding: baseDescriptor.branding,
            tokenCost: baseDescriptor.tokenCost,
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli, .oauth],
                pipeline: ProviderFetchPipeline { _ in [strategy] }),
            cli: baseDescriptor.cli)
        return ProviderSpec(
            style: baseSpec.style,
            isEnabled: baseSpec.isEnabled,
            descriptor: descriptor,
            makeFetchContext: baseSpec.makeFetchContext)
    }

    static func makeThrowingCodexProviderSpec(
        baseSpec: ProviderSpec,
        loader: @escaping @Sendable () async throws -> UsageSnapshot) -> ProviderSpec
    {
        let baseDescriptor = baseSpec.descriptor
        let strategy = ThrowingTestCodexFetchStrategy(loader: loader)
        let descriptor = ProviderDescriptor(
            id: .codex,
            metadata: baseDescriptor.metadata,
            branding: baseDescriptor.branding,
            tokenCost: baseDescriptor.tokenCost,
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli, .oauth],
                pipeline: ProviderFetchPipeline { _ in [strategy] }),
            cli: baseDescriptor.cli)
        return ProviderSpec(
            style: baseSpec.style,
            isEnabled: baseSpec.isEnabled,
            descriptor: descriptor,
            makeFetchContext: baseSpec.makeFetchContext)
    }

    static func makeCodexProviderSpec(
        baseSpec: ProviderSpec,
        resolveStrategies: @escaping @Sendable (ProviderFetchContext) async -> [any ProviderFetchStrategy])
        -> ProviderSpec
    {
        let baseDescriptor = baseSpec.descriptor
        let descriptor = ProviderDescriptor(
            id: .codex,
            metadata: baseDescriptor.metadata,
            branding: baseDescriptor.branding,
            tokenCost: baseDescriptor.tokenCost,
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli, .oauth],
                pipeline: ProviderFetchPipeline(resolveStrategies: resolveStrategies)),
            cli: baseDescriptor.cli)
        return ProviderSpec(
            style: baseSpec.style,
            isEnabled: baseSpec.isEnabled,
            descriptor: descriptor,
            makeFetchContext: baseSpec.makeFetchContext)
    }
}

struct TestRefreshError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? {
        self.message
    }
}

final class RecordingCodexAccountUsageSnapshotStore: CodexAccountUsageSnapshotStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var loadedSnapshots: [CodexAccountUsageSnapshot]
    private var snapshotsStored: [CodexAccountUsageSnapshot] = []

    init(initialSnapshots: [CodexAccountUsageSnapshot]) {
        self.loadedSnapshots = initialSnapshots
    }

    var storedSnapshots: [CodexAccountUsageSnapshot] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.snapshotsStored
    }

    func load(for accounts: [CodexVisibleAccount]) -> [CodexAccountUsageSnapshot] {
        self.lock.lock()
        defer { self.lock.unlock() }
        let accountIDs = Set(accounts.map(\.id))
        return self.loadedSnapshots.filter { accountIDs.contains($0.id) }
    }

    func store(_ snapshots: [CodexAccountUsageSnapshot]) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.snapshotsStored = snapshots
    }
}

struct TestCodexFetchStrategy: ProviderFetchStrategy {
    let loader: @Sendable () async throws -> UsageSnapshot
    var credits: CreditsSnapshot?
    var id = "test-codex"
    var kind: ProviderFetchKind = .cli
    var sourceLabel = "test-codex"
    var codexMonthlyLimitEnrichmentFailed = false

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        let snapshot = try await self.loader()
        return ProviderFetchResult(
            usage: snapshot,
            credits: self.credits,
            dashboard: nil,
            sourceLabel: self.sourceLabel,
            strategyID: self.id,
            strategyKind: self.kind,
            codexMonthlyLimitEnrichmentFailed: self.codexMonthlyLimitEnrichmentFailed)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

struct ContextualTestCodexFetchStrategy: ProviderFetchStrategy {
    let loader: @Sendable (ProviderFetchContext) async throws -> UsageSnapshot
    let sourceLabel: String

    var id = "contextual-test-codex"
    var kind: ProviderFetchKind = .cli

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let snapshot = try await self.loader(context)
        return self.makeResult(
            usage: snapshot,
            credits: nil,
            sourceLabel: self.sourceLabel)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

struct ThrowingTestCodexFetchStrategy: ProviderFetchStrategy {
    let loader: @Sendable () async throws -> UsageSnapshot

    var id: String {
        "test-codex-throwing"
    }

    var kind: ProviderFetchKind {
        .cli
    }

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        let snapshot = try await self.loader()
        return self.makeResult(usage: snapshot, sourceLabel: "test-codex-throwing")
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

extension CodexAccountScopedRefreshTests {
    @Test
    func `early snapshot releases keep their results in order`() async throws {
        let loader = BlockingCodexFetchStrategy()
        await loader.resume(with: .success(self.codexSnapshot(email: "alpha@example.com", usedPercent: 10)))
        await loader.resume(with: .success(self.codexSnapshot(email: "alpha@example.com", usedPercent: 20)))
        let finished = TestGate()
        let reads = Task {
            defer { finished.open() }
            let first = try await loader.awaitResult()
            let second = try await loader.awaitResult()
            #expect(first.primary?.usedPercent == 10)
            #expect(second.primary?.usedPercent == 20)
        }
        await finished.waitForOpen()
        if !finished.isOpen { await loader.resume(with: .failure(CancellationError())) }
        try await reads.value
    }
}

typealias BlockingCodexFetchStrategy = BlockingSnapshotLoader<UsageSnapshot>
typealias BlockingOpenAIDashboardLoader = BlockingSnapshotLoader<OpenAIDashboardSnapshot>

/// Each release completes the current batch. An early result belongs to the next request.
actor BlockingSnapshotLoader<Snapshot: Sendable> {
    private var waiters: [CheckedContinuation<Snapshot, any Error>] = []
    private var earlyResults: [Result<Snapshot, any Error>] = []

    func awaitResult() async throws -> Snapshot {
        if !self.earlyResults.isEmpty { return try self.earlyResults.removeFirst().get() }
        return try await withCheckedThrowingContinuation { self.waiters.append($0) }
    }

    func waitUntilStarted(sourceLocation: SourceLocation = #_sourceLocation) async {
        await expectEventually(timeout: TestGate.timeout, sourceLocation: sourceLocation) {
            !self.waiters.isEmpty
        }
    }

    func resume(with result: Result<Snapshot, any Error>) {
        if self.waiters.isEmpty {
            self.earlyResults.append(result)
            return
        }
        for waiter in self.waiters {
            waiter.resume(with: result)
        }
        self.waiters.removeAll()
    }
}

struct SequencedCodexSnapshotLoadStep: Sendable {
    let result: Result<UsageSnapshot, TestRefreshError>
    let isGated: Bool

    static func success(_ snapshot: UsageSnapshot, gated: Bool = false) -> Self {
        Self(result: .success(snapshot), isGated: gated)
    }

    static func failure(_ message: String, gated: Bool = false) -> Self {
        Self(result: .failure(TestRefreshError(message: message)), isGated: gated)
    }
}

actor SequencedCodexSnapshotLoader {
    private let steps: [SequencedCodexSnapshotLoadStep]
    private var completedCallCount = 0
    private var startedCallCount = 0
    private let gates: [TestGate]

    init(steps: [SequencedCodexSnapshotLoadStep]) {
        self.steps = steps
        self.gates = steps.map { _ in TestGate() }
    }

    var callCount: Int {
        self.startedCallCount
    }

    func load() async throws -> UsageSnapshot {
        let call = self.startedCallCount + 1
        self.startedCallCount = call

        guard self.steps.indices.contains(call - 1) else {
            throw TestRefreshError(message: "Unexpected Codex fetch call \(call)")
        }
        let step = self.steps[call - 1]
        if step.isGated { await self.gates[call - 1].wait() }
        self.completedCallCount += 1
        return try step.result.get()
    }

    @discardableResult
    func waitUntilCallCount(_ count: Int, timeout: Duration = testWaitTimeout) async -> Bool {
        await pollUntil(timeout: timeout) { self.startedCallCount >= count }
    }

    func release(call: Int) {
        guard self.gates.indices.contains(call - 1) else {
            Issue.record("No gate for Codex snapshot call \(call)")
            return
        }
        self.gates[call - 1].open()
    }

    @discardableResult
    func waitUntilCompletedCallCount(_ count: Int, timeout: Duration = testWaitTimeout) async -> Bool {
        await pollUntil(timeout: timeout) { self.completedCallCount >= count }
    }
}

extension CodexAccountScopedRefreshTests {
    func codexWeeklySnapshot(
        email: String,
        weeklyUsedPercent: Double?,
        weeklyReset: Date?,
        updatedAt: Date,
        sessionUsedPercent: Double = 25,
        resetCredits: CodexRateLimitResetCreditsSnapshot? = nil,
        dataConfidence: UsageDataConfidence = .unknown) -> UsageSnapshot
    {
        CodexAccountTestFixtures.usage(
            usedPercent: sessionUsedPercent,
            resetsAt: updatedAt.addingTimeInterval(4 * 60 * 60),
            secondary: weeklyUsedPercent.map {
                RateWindow(
                    usedPercent: $0,
                    windowMinutes: 10080,
                    resetsAt: weeklyReset,
                    resetDescription: nil)
            },
            codexResetCredits: resetCredits,
            updatedAt: updatedAt,
            identity: CodexAccountTestFixtures.identity(email: email, loginMethod: "Pro"),
            dataConfidence: dataConfidence)
    }

    func makeCodexWeeklyPublicationStore(
        settings: SettingsStore,
        suite: String,
        snapshotStore: (any CodexAccountUsageSnapshotStoring)? = nil) -> UsageStore
    {
        let root = CodexCredentialFixtures.root
            .appendingPathComponent("codexbar-weekly-publication-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let environment = [
            "HOME": root.path,
            "CODEX_HOME": root.appendingPathComponent(".codex", isDirectory: true).path,
            "XDG_CONFIG_HOME": root.appendingPathComponent(".config", isDirectory: true).path,
            "CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS": "1",
        ]
        settings._test_codexReconciliationEnvironment = environment
        let store = UsageStore(
            fetcher: UsageFetcher(environment: environment),
            browserDetection: BrowserDetection(homeDirectory: root.path, cacheTTL: 0),
            settings: settings,
            planUtilizationHistoryStore: testPlanUtilizationHistoryStore(suiteName: suite),
            codexAccountUsageSnapshotStore: snapshotStore,
            startupBehavior: .testing,
            environmentBase: environment)
        store._cancelPlanUtilizationHistoryLoadForTesting()
        store._test_codexResetCreditsFetcherOverride = { _ in nil }
        return store
    }

    func makeManagedCodexWeeklyPublicationAccount(
        id: UUID,
        email: String,
        workspaceID: String,
        workspaceLabel: String,
        homeURL: URL) throws -> ManagedCodexAccount
    {
        try Self.writeCodexAuthFile(
            homeURL: homeURL,
            email: email,
            plan: "Pro",
            accountId: workspaceID)
        let fingerprint = try #require(CodexAuthFingerprint.fingerprint(homePath: homeURL.path))
        return CodexAccountTestFixtures.managed(
            id: id,
            email: email,
            providerAccountID: workspaceID,
            workspaceLabel: workspaceLabel,
            workspaceAccountID: workspaceID,
            authFingerprint: fingerprint,
            managedHomePath: homeURL.path)
    }

    func seedCodexWeeklyPublicationState(
        store: UsageStore,
        settings: SettingsStore,
        snapshot: UsageSnapshot,
        error: String? = "prior error") async -> Int
    {
        store.snapshots[.codex] = snapshot
        store.lastKnownResetSnapshots[.codex] = snapshot
        store.lastSourceLabels[.codex] = "prior-source"
        if let error {
            store.errors[.codex] = error
        } else {
            store.errors.removeValue(forKey: .codex)
        }
        store.lastFetchAttempts[.codex] = [ProviderFetchAttempt(
            strategyID: "prior-strategy",
            kind: .cli,
            wasAvailable: true,
            errorDescription: "prior diagnostic")]

        let guardValue = store.currentCodexAccountScopedRefreshGuard(preferCurrentSnapshot: false)
        store.lastCodexUsagePublicationGuard = guardValue
        store.lastCodexAccountScopedRefreshGuard = guardValue
        let ownerKey = store.codexLimitResetOwnerKey(
            expectedGuard: guardValue,
            visibleAccounts: settings.codexVisibleAccountProjection.visibleAccounts)
        await store.recordPlanUtilizationHistorySample(
            provider: .codex,
            snapshot: snapshot,
            codexLimitResetOwnerKey: ownerKey,
            now: snapshot.updatedAt)
        return store.planUtilizationHistoryRevision
    }
}

actor BlockingWidgetSnapshotSaver {
    private var snapshots: [WidgetSnapshot] = []
    private var gates: [TestGate] = []
    private var released = 0

    func save(_ snapshot: WidgetSnapshot) async {
        self.snapshots.append(snapshot)
        let gate = TestGate()
        self.gates.append(gate)
        if self.gates.count > self.released { await gate.wait() }
    }

    func waitUntilStarted(count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await expectEventually(timeout: TestGate.timeout, sourceLocation: sourceLocation) {
            self.snapshots.count >= count
        }
    }

    func waitUntilStartedWithin(count: Int, timeout: Duration = .seconds(10)) async -> Bool {
        await pollUntil(timeout: timeout) { self.snapshots.count >= count }
    }

    func startedCount() -> Int { self.snapshots.count }

    func resumeNext() {
        if self.released < self.gates.count { self.gates[self.released].open() }
        self.released += 1
    }

    func savedSnapshots() -> [WidgetSnapshot] { self.snapshots }
}

actor RecordingWidgetSnapshotSaver {
    private var snapshots: [WidgetSnapshot] = []

    func save(_ snapshot: WidgetSnapshot) {
        self.snapshots.append(snapshot)
    }

    func waitUntilSavedWithin(count: Int, timeout: Duration = testWaitTimeout) async -> Bool {
        await pollUntil(timeout: timeout) { self.snapshots.count >= count }
    }

    func savedSnapshots() -> [WidgetSnapshot] {
        self.snapshots
    }
}
