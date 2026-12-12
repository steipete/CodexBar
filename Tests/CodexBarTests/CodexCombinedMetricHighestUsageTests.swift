import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct CodexCombinedMetricHighestUsageTests {
    struct RankingCase: Sendable {
        let name: String
        let codex: UsageSnapshot
        let claude: UsageSnapshot
        let claudeCombined: Bool
        let expectedProvider: UsageProvider
        let expectedPercent: Double
    }

    private nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: Self.rankingCases)
    func `combined metrics rank eligible quota lanes`(testCase: RankingCase) {
        let store = self.makeStore(
            suiteName: "CodexCombinedMetricHighestUsageTests-\(testCase.name)",
            claudeCombined: testCase.claudeCombined)
        store._setSnapshotForTesting(testCase.codex, provider: .codex)
        store._setSnapshotForTesting(testCase.claude, provider: .claude)

        let highest = store.providerWithHighestUsage(now: Self.now)
        #expect(highest?.provider == testCase.expectedProvider)
        #expect(highest?.usedPercent == testCase.expectedPercent)
    }

    private nonisolated static let rankingCases: [RankingCase] = [
        .init(
            name: "weekly-ranking",
            codex: Self.snapshot(12, weekly: 91),
            claude: Self.snapshot(80, minutes: nil),
            claudeCombined: false,
            expectedProvider: .codex,
            expectedPercent: 91),
        .init(
            name: "expired-weekly-ranking",
            codex: Self.snapshot(1, reset: 3600, weekly: 100, weeklyReset: 0, age: 7200),
            claude: Self.snapshot(80, minutes: nil),
            claudeCombined: false,
            expectedProvider: .claude,
            expectedPercent: 80),
        .init(
            name: "binding-weekly-cap",
            codex: Self.snapshot(1, reset: 3600, weekly: 100, weeklyReset: 7200),
            claude: Self.snapshot(80, minutes: nil),
            claudeCombined: false,
            expectedProvider: .claude,
            expectedPercent: 80),
        .init(
            name: "one-exhausted",
            codex: Self.snapshot(100, weekly: 30),
            claude: Self.snapshot(80, minutes: nil),
            claudeCombined: false,
            expectedProvider: .codex,
            expectedPercent: 100),
        .init(
            name: "both-exhausted",
            codex: Self.snapshot(100, weekly: 100),
            claude: Self.snapshot(80, minutes: nil),
            claudeCombined: false,
            expectedProvider: .claude,
            expectedPercent: 80),
        .init(
            name: "claude-one-exhausted",
            codex: Self.snapshot(50, weekly: 50),
            claude: Self.snapshot(100, weekly: 30),
            claudeCombined: true,
            expectedProvider: .claude,
            expectedPercent: 100),
        .init(
            name: "claude-both-exhausted",
            codex: Self.snapshot(80, weekly: 80),
            claude: Self.snapshot(100, weekly: 100),
            claudeCombined: true,
            expectedProvider: .codex,
            expectedPercent: 80),
        .init(
            name: "claude-placeholder-exhausted",
            codex: Self.snapshot(80, weekly: 80),
            claude: Self.snapshot(0, weekly: 100, placeholder: true),
            claudeCombined: true,
            expectedProvider: .codex,
            expectedPercent: 80),
        .init(
            name: "claude-spend-limit-exhausted",
            codex: Self.snapshot(80, weekly: 80),
            claude: Self.snapshot(0, placeholder: true, cost: ProviderCostSnapshot(
                used: 100,
                limit: 100,
                currencyCode: "USD",
                period: "Spend limit",
                updatedAt: Self.now)),
            claudeCombined: true,
            expectedProvider: .codex,
            expectedPercent: 80),
    ]

    private nonisolated static func snapshot(
        _ used: Double,
        minutes: Int? = 300,
        reset: TimeInterval? = nil,
        weekly: Double? = nil,
        weeklyReset: TimeInterval? = nil,
        age: TimeInterval = 0,
        placeholder: Bool = false,
        cost: ProviderCostSnapshot? = nil) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: used,
                windowMinutes: minutes,
                resetsAt: reset.map { Self.now.addingTimeInterval($0) },
                resetDescription: nil,
                isSyntheticPlaceholder: placeholder),
            secondary: weekly.map {
                RateWindow(
                    usedPercent: $0,
                    windowMinutes: 7 * 24 * 60,
                    resetsAt: weeklyReset.map { Self.now.addingTimeInterval($0) },
                    resetDescription: nil)
            },
            providerCost: cost,
            updatedAt: self.now.addingTimeInterval(-age))
    }

    private func makeStore(suiteName: String, claudeCombined: Bool = false) -> UsageStore {
        let settings = SettingsStore(
            configStore: testConfigStore(suiteName: suiteName),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        settings.setMenuBarMetricPreference(.primaryAndSecondary, for: .codex)
        if claudeCombined {
            settings.setMenuBarMetricPreference(.primaryAndSecondary, for: .claude)
        }

        let registry = ProviderRegistry.shared
        if let codexMeta = registry.metadata[.codex] {
            settings.setProviderEnabled(provider: .codex, metadata: codexMeta, enabled: true)
        }
        if let claudeMeta = registry.metadata[.claude] {
            settings.setProviderEnabled(provider: .claude, metadata: claudeMeta, enabled: true)
        }

        let fetcher = UsageFetcher()
        return UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)
    }
}
