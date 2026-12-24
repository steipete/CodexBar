import Foundation
import Observation
import os
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct ProviderStatusRefreshPublicationTests {
    @Test
    func `the last cancelled waiter stops the shared request and neither publishes late status`() async throws {
        let store = Self.makeStore(providers: [.gemini, .antigravity])
        store.settings.antigravityUsageDataSource = .auto
        let gate = TestGate()
        let transport = ProviderHTTPTransportStub { request in
            await gate.wait()
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data("[]".utf8), response)
        }
        let refresh = ProviderStatusRefresh()
        let metadata = try #require(ProviderDefaults.metadata[.gemini])
        let request = try #require(refresh.request(for: metadata, transport: transport))
        let first = Task { await store.refreshProviderStatus(.gemini, refresh: refresh) }
        let second = Task { await store.refreshProviderStatus(.antigravity, refresh: refresh) }
        await gate.waitForArrival()
        await expectEventually { store.providerStatusRequestGeneration == 2 }
        first.cancel()
        await yieldForPendingTasks(5)
        #expect(!request.isCancelled)
        second.cancel()
        await expectEventually(timeout: .seconds(3)) { request.isCancelled }
        gate.open()
        await first.value
        await second.value
        #expect(store.statuses.isEmpty)
    }

    @Test
    func `unchanged status refresh skips redundant publications`() async {
        let providers = UsageProvider.allCases.filter { $0 != .antigravity }.prefix(30)
        let store = Self.makeStore(providers: Set(providers))
        store._test_providerStatusFetchOverride = { Self.status(.none, description: $0.rawValue) }
        for provider in providers {
            await store.refreshProviderStatus(provider)
        }
        #expect(store.statuses.count == 30)

        let changes = OSAllocatedUnfairLock(initialState: 0)
        for provider in providers {
            withObservationTracking {
                _ = store.statuses
            } onChange: {
                changes.withLock { $0 += 1 }
            }
            await store.refreshProviderStatus(provider)
        }
        #expect(changes.withLock { $0 } == 0)
        #expect(store.providerStatusRequestGeneration == 60)
    }

    @Test
    func `late scoped status cannot replace a newer background status`() async {
        let store = Self.makeStore()
        let gate = TestGate()
        var requests = 0
        store._test_providerStatusFetchOverride = { _ in
            requests += 1
            if requests == 1 {
                await gate.wait()
                return Self.status(.none, description: "Older operational status")
            }
            return Self.status(.major, description: "Current incident")
        }

        let scopedRefresh = Task {
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await store.refreshProvider(.codex)
                await store.refreshProviderStatus(.codex)
            }
        }
        await gate.waitForArrival()
        #expect(!store.isRefreshing)
        let completed = await store.runRefresh(startupConnectivityRetryAttempt: nil)
        #expect(completed)
        #expect(requests == 2)
        #expect(store.statuses[.codex]?.description == "Current incident")
        #expect(store.providerStatusHadIssue[.codex] == true)

        gate.open()
        await scopedRefresh.value

        #expect(store.statuses[.codex]?.description == "Current incident")
        #expect(store.providerStatusHadIssue[.codex] == true)
        await store.creditsRefreshTask?.value
        await store.tokenRefreshSequenceTask?.value
        store.memoryPressureReliefTask?.cancel()
        await store.memoryPressureReliefTask?.value
    }

    @Test
    func `a newer request can publish after an overlapping older success`() async {
        let store = Self.makeStore()
        let olderGate = TestGate()
        let newerGate = TestGate()
        var requests = 0
        store._test_providerStatusFetchOverride = { _ in
            requests += 1
            if requests == 1 {
                await olderGate.wait()
                return Self.status(.none, description: "Older operational status")
            }
            await newerGate.wait()
            return Self.status(.major, description: "Current incident")
        }

        let older = Task { await store.refreshProviderStatus(.codex) }
        await olderGate.waitForArrival()
        let newer = Task { await store.refreshProviderStatus(.codex) }
        await newerGate.waitForArrival()
        olderGate.open()
        await older.value
        #expect(store.statuses[.codex]?.description == "Older operational status")
        newerGate.open()
        await newer.value

        #expect(store.statuses[.codex]?.description == "Current incident")
        #expect(store.providerStatusHadIssue[.codex] == true)
    }

    @Test
    func `an older success remains useful when a newer request fails`() async {
        let store = Self.makeStore()
        let gate = TestGate()
        var requests = 0
        store._test_providerStatusFetchOverride = { _ in
            requests += 1
            if requests == 1 {
                await gate.wait()
                return Self.status(.major, description: "Available incident")
            }
            throw URLError(.timedOut)
        }

        let older = Task { await store.refreshProviderStatus(.codex) }
        await gate.waitForArrival()
        await store.refreshProviderStatus(.codex)
        #expect(store.statuses[.codex] == nil)
        gate.open()
        await older.value

        #expect(store.statuses[.codex]?.description == "Available incident")
        #expect(store.providerStatusHadIssue[.codex] == true)
    }

    @Test
    func `an older status failure cannot request a retry after newer success`() async {
        let store = Self.makeStore()
        let gate = TestGate()
        var requests = 0
        store.startupConnectivityRetryRefreshActive = true
        store._test_providerStatusFetchOverride = { _ in
            requests += 1
            if requests == 1 {
                await gate.wait()
                throw URLError(.notConnectedToInternet)
            }
            return Self.status(.major, description: "Current incident")
        }

        let older = Task { await store.refreshProviderStatus(.codex) }
        await gate.waitForArrival()
        await store.refreshProviderStatus(.codex)
        gate.open()
        await older.value

        #expect(store.statuses[.codex]?.description == "Current incident")
        #expect(store.startupConnectivityRetryNeeded == false)
    }

    @Test
    func `Antigravity statusLine skips the Google status check without suppressing other providers`() async {
        let store = Self.makeStore(providers: [.antigravity, .codex])
        store.settings.antigravityUsageDataSource = .statusline
        store.statuses[.antigravity] = Self.status(.major, description: "Previous status")
        store.statusComponents[.antigravity] = []
        var requests: [UsageProvider] = []
        store._test_providerStatusFetchOverride = { provider in
            requests.append(provider)
            return Self.status(.none, description: provider.rawValue)
        }

        await store.refreshProviderStatus(.antigravity)
        await store.refreshProviderStatus(.codex)

        #expect(requests == [.codex])
        #expect(store.statuses[.antigravity] == nil)
        #expect(store.statusComponents[.antigravity] == nil)
        #expect(store.statuses[.codex]?.description == "codex")
    }

    @Test
    func `status publication ordering is independent for each provider`() async {
        let store = Self.makeStore(providers: [.codex, .claude])
        let gate = TestGate()
        store._test_providerStatusFetchOverride = { provider in
            if provider == .codex {
                await gate.wait()
            }
            return Self.status(.major, description: provider.rawValue)
        }

        let codex = Task { await store.refreshProviderStatus(.codex) }
        await gate.waitForArrival()
        await store.refreshProviderStatus(.claude)
        gate.open()
        await codex.value

        #expect(store.statuses[.codex]?.description == "codex")
        #expect(store.statuses[.claude]?.description == "claude")
    }

    @Test
    func `a later successful request can report a genuine recovery`() async {
        let store = Self.makeStore()
        store._test_providerStatusFetchOverride = { _ in
            Self.status(.major, description: "Incident")
        }
        await store.refreshProviderStatus(.codex)
        #expect(store.providerStatusHadIssue[.codex] == true)

        store._test_providerStatusFetchOverride = { _ in
            Self.status(.none, description: "Recovered")
        }
        await store.refreshProviderStatus(.codex)

        #expect(store.statuses[.codex]?.description == "Recovered")
        #expect(store.providerStatusHadIssue[.codex] == false)
    }

    @Test
    func `switching to statusline rejects an in flight public status`() async {
        let store = Self.makeStore(providers: [.antigravity])
        let gate = TestGate()
        store.settings.antigravityUsageDataSource = .auto
        store._test_providerStatusFetchOverride = { _ in
            await gate.wait()
            return Self.status(.major, description: "Previous source incident")
        }
        let refresh = Task { await store.refreshProviderStatus(.antigravity) }
        await gate.waitForArrival()
        store.settings.antigravityUsageDataSource = .statusline
        await store.refreshProviderStatus(.antigravity)
        gate.open()
        await refresh.value

        #expect(store.statuses[.antigravity] == nil)
        #expect(store.statusComponents[.antigravity] == nil)
        #expect(store.providerStatusHadIssue[.antigravity] != true)
    }

    private static func makeStore(providers: Set<UsageProvider> = [.codex]) -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "ProviderStatusRefreshPublicationTests",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        settings._test_codexAccountSnapshotLoader = { _ in
            CodexAccountReconciliationSnapshot(
                storedAccounts: [],
                activeStoredAccount: nil,
                liveSystemAccount: nil,
                matchingStoredAccountForLiveSystemAccount: nil,
                activeSource: .liveSystem,
                hasUnreadableAddedAccountStore: false)
        }
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = true
        settings.costUsageEnabled = false
        settings.openAIWebAccessEnabled = false
        settings.providerStorageFootprintsEnabled = false
        enableTestProviders(providers, settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store._test_providerRefreshOverride = { _ in }
        store._test_codexCreditsLoaderOverride = {
            CreditsSnapshot(remaining: 0, events: [], updatedAt: Date(timeIntervalSince1970: 1_750_000_000))
        }
        store._test_tokenUsageRefreshOverride = { _, _ in }
        return store
    }

    private static func status(_ indicator: ProviderStatusIndicator, description: String) -> ProviderStatus {
        ProviderStatus(indicator: indicator, description: description, updatedAt: nil)
    }
}
