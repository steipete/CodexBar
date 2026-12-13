import Foundation
import Observation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AntigravityStatusLineHistoryTests {
    @Test
    func `cached refreshes keep their capture time and do not extend quota history`() async throws {
        let store = self.makeStore()
        let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let source = self.snapshot(capturedAt: capturedAt)
        let initial = try self.outcome(source, fetchedAt: capturedAt.addingTimeInterval(60))
        store._test_providerFetchOutcomeOverride = { _ in initial }
        await store.refreshProvider(.antigravity, allowDisabled: true)
        let histories = store.planUtilizationHistory(for: .antigravity)
        try #require(!histories.isEmpty)
        #expect(histories.flatMap(\.entries).allSatisfy { $0.capturedAt == capturedAt })
        let revision = store.planUtilizationHistoryRevision

        // Re-reading the same snapshot across hours, even after its reset, remains the same observation.
        for elapsed in [3600.0, 86400.0, 86400.0 * 8] {
            let fetchedAt = capturedAt.addingTimeInterval(elapsed)
            let outcome = try self.outcome(source, fetchedAt: fetchedAt)
            store._test_providerFetchOutcomeOverride = { _ in outcome }
            await store.refreshProvider(.antigravity, allowDisabled: true)
            #expect(store.snapshot(for: .antigravity)?.updatedAt == fetchedAt)
            #expect(store.planUtilizationHistory(for: .antigravity) == histories)
            #expect(store.planUtilizationHistoryRevision == revision)
        }

        let nextCapture = capturedAt.addingTimeInterval(86400 * 9)
        let next = try self.outcome(self.snapshot(capturedAt: nextCapture), fetchedAt: nextCapture)
        store._test_providerFetchOutcomeOverride = { _ in next }
        await store.refreshProvider(.antigravity, allowDisabled: true)
        let updated = store.planUtilizationHistory(for: .antigravity)
        #expect(updated.flatMap(\.entries).contains { $0.capturedAt == nextCapture })
        #expect(store.planUtilizationHistoryRevision > revision)
    }

    @Test
    func `loaded history suppresses a repeated cached capture after restart`() async throws {
        let source = self.snapshot(capturedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let first = self.makeStore()
        let initial = try self.outcome(source, fetchedAt: source.capturedAt)
        first._test_providerFetchOutcomeOverride = { _ in initial }
        await first.refreshProvider(.antigravity, allowDisabled: true)
        try #require(!first.planUtilizationHistory(for: .antigravity).isEmpty)

        let restarted = self.makeStore()
        restarted.planUtilizationHistory = first.planUtilizationHistory
        let revision = restarted.planUtilizationHistoryRevision
        let replay = try self.outcome(source, fetchedAt: source.capturedAt.addingTimeInterval(86400))
        restarted._test_providerFetchOutcomeOverride = { _ in replay }
        await restarted.refreshProvider(.antigravity, allowDisabled: true)
        #expect(restarted.planUtilizationHistory == first.planUtilizationHistory)
        #expect(restarted.planUtilizationHistoryRevision == revision)
    }

    @Test
    func `Auto refresh with four retired accounts avoids account updates`() async throws {
        let accounts = (0..<4).map { index in
            ProviderTokenAccount(
                id: UUID(), label: "old-\(index)@example.test", token: "fixture-\(index)", addedAt: 0, lastUsed: nil)
        }
        let config = CodexBarConfig(providers: [ProviderConfig(
            id: .antigravity,
            source: .auto,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: accounts, activeIndex: 0))])
        let store = self.makeStore(config: config)
        try #require(store.settings.antigravityUsageDataSource == .auto)
        try #require(store.tokenAccountRefreshPreparation(for: .antigravity).accounts.isEmpty)
        let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let outcome = try self.outcome(self.snapshot(capturedAt: capturedAt), fetchedAt: capturedAt)
        var fetches = 0
        store._test_providerFetchOutcomeOverride = { _ in
            fetches += 1
            return outcome
        }
        let revision = store.settings.backgroundWorkSettingsRevision
        let configRevision = store.settings.configRevision
        withObservationTracking {
            _ = store.accountSnapshots
        } onChange: {
            Issue.record("Unchanged Antigravity refresh published account snapshots")
        }
        for _ in 0..<4 {
            await store.refreshProvider(.antigravity, allowDisabled: true)
        }
        #expect(fetches == 4)
        #expect(store.settings.configRevision == configRevision)
        #expect(store.settings.backgroundWorkSettingsRevision == revision)
    }

    private func makeStore(config: CodexBarConfig? = nil) -> UsageStore {
        let suite = "AntigravityStatusLineHistoryTests-\(UUID().uuidString)"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults(), config: config)
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        if config == nil { settings.antigravityUsageDataSource = .statusline }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            planUtilizationHistoryStore: testPlanUtilizationHistoryStore(suiteName: suite),
            startupBehavior: .testing)
        store._cancelPlanUtilizationHistoryLoadForTesting()
        store.planUtilizationHistory = [:]
        return store
    }

    private func snapshot(capturedAt: Date) -> AntigravityStatusLine.Snapshot {
        AntigravityStatusLine.Snapshot(capturedAt: capturedAt, quota: [
            "gemini-session": .init(fraction: 0.25, amount: nil, reset: capturedAt.addingTimeInterval(600)),
            "gemini-weekly": .init(fraction: 0.5, amount: nil, reset: capturedAt.addingTimeInterval(86400)),
        ])
    }

    private func outcome(_ source: AntigravityStatusLine.Snapshot, fetchedAt: Date) throws -> ProviderFetchOutcome {
        try ProviderFetchOutcome(result: .success(AntigravityStatusLineFetchStrategy().makeResult(
            usage: source.usage(updatedAt: fetchedAt),
            sourceLabel: "statusline",
            observedAt: source.capturedAt)), attempts: [])
    }
}
