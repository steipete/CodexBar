import Commander
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

private actor OpenRouterAccountFetchRecorder {
    struct Request: Sendable {
        let accountID: UUID?
        let accountValue: String?
    }

    private(set) var requests: [Request] = []
    private var failure: NSError?

    func setOffline() {
        self.failure = URLError(.notConnectedToInternet) as NSError
    }

    func setFailure(_ error: NSError) {
        self.failure = error
    }

    func record(context: ProviderFetchContext) throws {
        self.requests.append(Request(
            accountID: context.selectedTokenAccountID,
            accountValue: context.env[OpenRouterSettingsReader.envKey]))
        if let failure { throw failure }
    }
}

private struct OpenRouterAccountFetchStrategy: ProviderFetchStrategy {
    let recorder: OpenRouterAccountFetchRecorder

    let id = "openrouter-account-test"
    let kind: ProviderFetchKind = .apiToken

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try await self.recorder.record(context: context)
        let accountValue = context.env[OpenRouterSettingsReader.envKey]
        let totalUsage = accountValue == "test-key" ? 10.0 : 40.0
        let usage = OpenRouterUsageSnapshot(
            totalCredits: 100,
            totalUsage: totalUsage,
            balance: 100 - totalUsage,
            usedPercent: totalUsage,
            keyDataFetched: true,
            keyLimit: 100,
            keyUsage: totalUsage,
            updatedAt: Date(timeIntervalSince1970: totalUsage))
            .toUsageSnapshot()
        return self.makeResult(usage: usage, sourceLabel: self.id)
    }

    func shouldFallback(on _: any Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

@MainActor
@Suite(.serialized)
struct OpenRouterMultiAccountTests {
    @Test
    func `app settings snapshot contributes the optional management key`() throws {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-management-key")
        settings.updateProviderConfig(provider: .openrouter) { config in
            config.pluginSecrets = [
                OpenRouterSettingsReader.managementAPIKeyEnvironmentKey: "fixture-management-key",
            ]
        }

        let snapshot = ProviderRegistry.makeSettingsSnapshot(
            provider: .openrouter,
            settings: settings,
            tokenOverride: nil)
        let providerSettings = try #require(snapshot[OpenRouterProviderSettingsKey.self])

        #expect(providerSettings.managementAPIKey == "fixture-management-key")
    }

    @Test
    func `catalog entry exposes OpenRouter accounts in provider settings`() throws {
        let support = try #require(TokenAccountSupportCatalog.support(for: .openrouter))
        #expect(support.title == "API keys")
        #expect(support.subtitle == "Store multiple OpenRouter API keys.")
        #expect(support.placeholder == "sk-or-v1-...")
        #expect(!support.requiresManualCookieSource)
        #expect(support.cookieName == nil)
        guard case let .environment(key) = support.injection else {
            Issue.record("Expected OpenRouter token accounts to use environment injection")
            return
        }
        #expect(key == OpenRouterSettingsReader.envKey)

        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-settings")
        let store = try Self.makeStore(settings: settings)
        let descriptor = try #require(
            ProvidersPane(settings: settings, store: store).tokenAccountDescriptor(for: .openrouter))
        #expect(descriptor.id == "token-accounts-openrouter")
        #expect(descriptor.title == support.title)
        #expect(descriptor.isVisible?() == true)
    }

    @Test
    func `two OpenRouter accounts fetch with isolated keys and caches`() async throws {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-fetch")
        settings[providerConfig: .openrouter, field: .apiKey] = "decoy-token"
        settings.addTokenAccount(provider: .openrouter, label: "Personal", token: "test-key")
        settings.addTokenAccount(provider: .openrouter, label: "Work", token: "test-auth-token")
        let accounts = settings.tokenAccounts(for: .openrouter)
        let recorder = OpenRouterAccountFetchRecorder()
        let store = try Self.makeStore(settings: settings, recorder: recorder)

        await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)

        let requests = await recorder.requests
        #expect(Set(requests.compactMap(\.accountValue)) == ["test-key", "test-auth-token"])
        #expect(Set(requests.compactMap(\.accountID)) == Set(accounts.map(\.id)))
        #expect(!requests.contains {
            $0.accountValue == "decoy-token" || $0.accountValue == "test-token-placeholder"
        })

        let snapshots = try #require(store.accountSnapshots[.openrouter])
        #expect(snapshots.map(\.account.id) == accounts.map(\.id))
        #expect(snapshots.map { $0.snapshot?.accountEmail(for: .openrouter) } == ["Personal", "Work"])
        #expect(snapshots.map { $0.snapshot?.detailRow(label: "Remaining")?.value } == ["$90.00", "$60.00"])
        #expect(Set(snapshots.map(\.cacheKey)).count == 2)

        settings.setActiveTokenAccountIndex(0, for: .openrouter)
        store.activateCachedTokenAccountSnapshot(provider: .openrouter, accountID: accounts[0].id)
        #expect(store.snapshot(for: .openrouter)?.detailRow(label: "Remaining")?.value == "$90.00")
        settings.setActiveTokenAccountIndex(1, for: .openrouter)
        store.activateCachedTokenAccountSnapshot(provider: .openrouter, accountID: accounts[1].id)
        #expect(store.snapshot(for: .openrouter)?.detailRow(label: "Remaining")?.value == "$60.00")
    }

    @Test
    func `offline account refreshes retain account rows selected usage and widget data`() async throws {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-offline")
        settings.setProviderEnabled(
            provider: .openrouter,
            metadata: ProviderDescriptorRegistry.descriptor(for: .openrouter).metadata,
            enabled: true)
        settings.addTokenAccount(provider: .openrouter, label: "Personal", token: "test-key")
        settings.addTokenAccount(provider: .openrouter, label: "Work", token: "test-auth-token")
        settings.setActiveTokenAccountIndex(0, for: .openrouter)
        let accounts = settings.tokenAccounts(for: .openrouter)
        let recorder = OpenRouterAccountFetchRecorder()
        let store = try Self.makeStore(settings: settings, recorder: recorder)
        await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)
        let prior = try #require(store.accountSnapshots[.openrouter])
        let selected = try #require(store.snapshots[.openrouter])
        var widgets: [WidgetSnapshot] = []
        store._test_widgetSnapshotSaveOverride = { widgets.append($0) }
        defer { store._test_widgetSnapshotSaveOverride = nil }
        await recorder.setOffline()
        for _ in 0..<2 {
            await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)
            #expect(store.accountSnapshots[.openrouter]?.map { $0.snapshot?.primary } == prior
                .map { $0.snapshot?.primary })
            #expect(store.accountSnapshots[.openrouter]?.map { $0.snapshot?.updatedAt } == prior
                .map { $0.snapshot?.updatedAt })
            #expect(store.accountSnapshots[.openrouter]?.map(\.sourceLabel) == prior.map(\.sourceLabel))
            #expect(store.snapshots[.openrouter]?.primary == selected.primary)
            #expect(store.snapshots[.openrouter]?.updatedAt == selected.updatedAt)
            #expect(store.snapshots[.openrouter]?.accountEmail(for: .openrouter) == selected
                .accountEmail(for: .openrouter))
            store.persistWidgetSnapshot(reason: "synthetic-account-offline")
            await store.widgetSnapshotPersistTask?.value
            let entry = widgets.last?.entries.first { $0.provider == .openrouter }
            #expect(entry?.primary == selected.primary)
            #expect(entry?.updatedAt == selected.updatedAt)
        }
        #expect(store.errors[.openrouter] != nil)
        #expect(store.accountSnapshots[.openrouter]?.allSatisfy { $0.error != nil } == true)
    }

    @Test(arguments: [false, true])
    func `selected failure never restores a changed credential or provider scope`(_ changesConfig: Bool) async throws {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-stale-fallback")
        settings.addTokenAccount(provider: .openrouter, label: "Personal", token: "test-key")
        let account = try #require(settings.tokenAccounts(for: .openrouter).first)
        let recorder = OpenRouterAccountFetchRecorder()
        let store = try Self.makeStore(settings: settings, recorder: recorder)
        await store.refreshTokenAccounts(provider: .openrouter, accounts: [account])
        let prior = try #require(store.accountSnapshots[.openrouter]?.first)
        if changesConfig {
            settings.updateProviderConfig(provider: .openrouter) {
                $0.pluginSecrets = [OpenRouterSettingsReader.managementAPIKeyEnvironmentKey: "replacement-fixture-key"]
            }
        } else {
            settings.updateTokenAccount(provider: .openrouter, accountID: account.id, token: "replacement-fixture-key")
        }
        store.activateCachedTokenAccountSnapshot(provider: .openrouter, accountID: account.id)
        #expect(store.snapshots[.openrouter] == nil)
        await store.applySelectedOutcome(
            ProviderFetchOutcome(result: .failure(URLError(.notConnectedToInternet)), attempts: []),
            provider: .openrouter,
            account: settings.effectiveSelectedTokenAccount(for: .openrouter),
            fallbackSnapshot: prior.snapshot,
            fallbackAccountSnapshot: prior)
        #expect(store.snapshots[.openrouter] == nil)
    }

    @Test(arguments: [false, true])
    func `late failure for a switched or removed account leaves the current account alone`(
        _ removesAccount: Bool) async throws
    {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-late-failure")
        settings.addTokenAccount(provider: .openrouter, label: "Personal", token: "test-key")
        settings.addTokenAccount(provider: .openrouter, label: "Work", token: "test-auth-token")
        settings.setActiveTokenAccountIndex(0, for: .openrouter)
        let accounts = settings.tokenAccounts(for: .openrouter)
        let recorder = OpenRouterAccountFetchRecorder()
        let store = try Self.makeStore(settings: settings, recorder: recorder)
        await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)
        let prior = try #require(store.accountSnapshots[.openrouter]?.first)
        if removesAccount {
            settings.removeTokenAccount(provider: .openrouter, accountID: accounts[0].id)
        } else {
            settings.setActiveTokenAccountIndex(1, for: .openrouter)
        }
        store.activateCachedTokenAccountSnapshot(provider: .openrouter, accountID: accounts[1].id)
        let current = try #require(store.snapshots[.openrouter])
        for _ in 0..<2 {
            await store.applySelectedOutcome(
                ProviderFetchOutcome(result: .failure(URLError(.notConnectedToInternet)), attempts: []),
                provider: .openrouter,
                account: accounts[0],
                fallbackSnapshot: prior.snapshot,
                fallbackAccountSnapshot: prior)
        }
        #expect(store.snapshots[.openrouter]?.primary == current.primary)
        #expect(store.snapshots[.openrouter]?.accountEmail(for: .openrouter) == "Work")
        #expect(store.errors[.openrouter] == nil)
    }

    @Test(arguments: [false, true])
    func `offline without prior data and rejected credentials do not invent cached usage`(
        _ rejectsCredentials: Bool) async throws
    {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-no-fallback")
        settings.addTokenAccount(provider: .openrouter, label: "Personal", token: "test-key")
        let accounts = settings.tokenAccounts(for: .openrouter)
        let recorder = OpenRouterAccountFetchRecorder()
        let store = try Self.makeStore(settings: settings, recorder: recorder)
        if rejectsCredentials {
            await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)
            await recorder.setFailure(NSError(
                domain: "synthetic-auth", code: 401, userInfo: [NSLocalizedDescriptionKey: "401 Unauthorized"]))
        } else {
            await recorder.setOffline()
        }
        for _ in 0..<2 {
            await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)
        }
        #expect(store.snapshots[.openrouter] == nil)
        #expect(store.accountSnapshots[.openrouter]?.allSatisfy { $0.snapshot == nil } == true)
        #expect(store.errors[.openrouter] != nil)
    }

    @Test
    func `OpenRouter menu projection supports stacked and segmented layouts`() async throws {
        let settings = Self.makeSettings(suite: "OpenRouterMultiAccountTests-menu")
        settings.addTokenAccount(provider: .openrouter, label: "Personal", token: "test-key")
        settings.addTokenAccount(provider: .openrouter, label: "Work", token: "test-auth-token")
        let accounts = settings.tokenAccounts(for: .openrouter)
        let recorder = OpenRouterAccountFetchRecorder()
        let store = try Self.makeStore(settings: settings, recorder: recorder)
        await store.refreshTokenAccounts(provider: .openrouter, accounts: accounts)

        let fetcher = UsageFetcher(environment: [:])
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        defer { controller.releaseStatusItemsForTesting() }

        settings.multiAccountMenuLayout = .stacked
        let stacked = try #require(controller.tokenAccountMenuDisplay(for: .openrouter))
        #expect(stacked.layout == .stacked)
        #expect(stacked.accounts.map(\.label) == ["Personal", "Work"])
        #expect(stacked.snapshots.map(\.account.id) == accounts.map(\.id))
        let cardModels = stacked.snapshots.compactMap {
            store.tokenAccountMenuCardModel(for: .openrouter, accountSnapshot: $0)
        }
        #expect(cardModels.map(\.provider) == [.openrouter, .openrouter])
        #expect(cardModels.map(\.email) == ["Personal", "Work"])

        settings.multiAccountMenuLayout = .segmented
        let segmented = try #require(controller.tokenAccountMenuDisplay(for: .openrouter))
        #expect(segmented.layout == .segmented)
        #expect(segmented.activeIndex == 1)
        #expect(segmented.snapshots.isEmpty)
    }

    @Test
    func `OpenRouter CLI routes selected and all accounts`() throws {
        let accounts = [
            Self.account(label: "Personal", token: "test-key", seed: 1),
            Self.account(label: "Work", token: "test-auth-token", seed: 2),
        ]
        let config = CodexBarConfig(providers: [
            ProviderConfig(
                id: .openrouter,
                apiKey: "decoy-token",
                tokenAccounts: ProviderTokenAccountData(version: 1, accounts: accounts, activeIndex: 0)),
        ])
        let parser = CommandParser(signature: CommandSignature.describe(UsageOptions()).flattened())
        let selectedValues = try parser.parse(arguments: [
            "--provider", "openrouter",
            "--account", "Work",
        ])
        let allValues = try parser.parse(arguments: [
            "--provider", "openrouter",
            "--all-accounts",
        ])

        let selectedContext = try TokenAccountCLIContext(
            selection: TokenAccountCLISelection(
                label: selectedValues.options["account"]?.last,
                index: nil,
                allAccounts: false),
            config: config,
            verbose: false,
            baseEnvironment: [OpenRouterSettingsReader.envKey: "test-token-placeholder"])
        let selected = try selectedContext.resolvedAccounts(for: .openrouter)
        #expect(selected.map(\.label) == ["Work"])
        #expect(selectedContext.environment(
            base: [OpenRouterSettingsReader.envKey: "test-token-placeholder"],
            provider: .openrouter,
            account: selected[0])[OpenRouterSettingsReader.envKey] == "test-auth-token")

        let allContext = try TokenAccountCLIContext(
            selection: TokenAccountCLISelection(
                label: nil,
                index: nil,
                allAccounts: allValues.flags.contains("allAccounts")),
            config: config,
            verbose: false,
            baseEnvironment: [OpenRouterSettingsReader.envKey: "test-token-placeholder"])
        let all = try allContext.resolvedAccounts(for: .openrouter)
        #expect(all.map(\.label) == ["Personal", "Work"])
        #expect(all.map {
            allContext.environment(base: [:], provider: .openrouter, account: $0)[OpenRouterSettingsReader.envKey]
        } == ["test-key", "test-auth-token"])
    }

    private static func makeSettings(suite: String) -> SettingsStore {
        testSettingsStore(
            suiteName: "\(suite)-\(UUID().uuidString)",
            userDefaults: InMemoryUserDefaults(),
            tokenAccountStore: InMemoryTokenAccountStore())
    }

    private static func makeStore(
        settings: SettingsStore,
        recorder: OpenRouterAccountFetchRecorder? = nil) throws -> UsageStore
    {
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [OpenRouterSettingsReader.envKey: "test-token-placeholder"])
        guard let recorder else { return store }
        let baseSpec = try #require(store.providerSpecs[.openrouter])
        let baseDescriptor = baseSpec.descriptor
        let strategy = OpenRouterAccountFetchStrategy(recorder: recorder)
        store.providerSpecs[.openrouter] = ProviderSpec(
            style: baseSpec.style,
            isEnabled: { true },
            descriptor: ProviderDescriptor(
                id: .openrouter,
                metadata: baseDescriptor.metadata,
                branding: baseDescriptor.branding,
                tokenCost: baseDescriptor.tokenCost,
                fetchPlan: ProviderFetchPlan(
                    sourceModes: [.auto, .api],
                    pipeline: ProviderFetchPipeline { _ in [strategy] }),
                cli: baseDescriptor.cli),
            makeFetchContext: baseSpec.makeFetchContext)
        return store
    }

    private static func account(label: String, token: String, seed: UInt8) -> ProviderTokenAccount {
        ProviderTokenAccount(
            id: UUID(uuid: (seed, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, seed)),
            label: label,
            token: token,
            addedAt: TimeInterval(seed),
            lastUsed: nil)
    }
}
