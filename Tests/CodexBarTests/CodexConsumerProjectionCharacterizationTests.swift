import AppKit
import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct CodexConsumerProjectionCharacterizationTests {
    private func makeSettings() -> SettingsStore {
        testSettingsStore(suiteName: "CodexConsumerProjectionCharacterizationTests")
    }

    private func makeCodexStore(settings: SettingsStore, dashboardAuthorized: Bool) -> UsageStore {
        let now = Date()
        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 22,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(1800),
                    resetDescription: nil),
                secondary: nil,
                tertiary: nil,
                updatedAt: now,
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: "codex@example.com",
                    accountOrganization: nil,
                    loginMethod: "Plus Plan")),
            provider: .codex)
        store.openAIDashboard = OpenAIDashboardSnapshot(
            signedInEmail: "other@example.com",
            codeReviewRemainingPercent: 88,
            codeReviewLimit: RateWindow(
                usedPercent: 12,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            updatedAt: now)
        store.openAIDashboardAttachmentAuthorized = dashboardAuthorized
        store.openAIDashboardRequiresLogin = false
        return store
    }

    private func enableCodexProvider(settings: SettingsStore) {
        if let codexMeta = ProviderRegistry.shared.metadata[.codex] {
            settings.setProviderEnabled(provider: .codex, metadata: codexMeta, enabled: true)
        }
    }

    private func makeMenuBarController(settings: SettingsStore) -> (UsageStore, StatusItemController) {
        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        return (store, controller)
    }

    @Test
    func `snapshot override menu card stays isolated from live codex extras`() throws {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual

        let fetcher = UsageFetcher()
        let store = self.makeCodexStore(settings: settings, dashboardAuthorized: true)
        store.credits = CreditsSnapshot(remaining: 42, events: [], updatedAt: Date())
        store._setTokenSnapshotForTesting(CostUsageTokenSnapshot(
            sessionTokens: 123,
            sessionCostUSD: 1.23,
            last30DaysTokens: 456,
            last30DaysCostUSD: 4.56,
            daily: [],
            updatedAt: Date()), provider: .codex)
        store._setErrorForTesting("Live store error", provider: .codex)

        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        defer { controller.releaseStatusItemsForTesting() }

        let overrideSnapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 15,
                windowMinutes: 300,
                resetsAt: Date().addingTimeInterval(1800),
                resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .codex,
                accountEmail: "override@example.com",
                accountOrganization: nil,
                loginMethod: "Plus Plan"))

        let model = try #require(controller.menuCardModel(
            for: .codex,
            context: .account(.init(snapshot: overrideSnapshot, error: "Override error"))))

        #expect(model.creditsText == nil)
        #expect(model.tokenUsage == nil)
        #expect(model.metrics.contains { $0.id == "code-review" } == false)
        #expect(model.subtitleText == "Override error")
    }

    struct DisplayCase: Sendable {
        let session: RateWindow?
        let weekly: RateWindow?
        let showUsed: Bool
        let metric: MenuBarMetricPreference
        let credits: Double
        let expected: String
    }

    @Test(arguments: [
        DisplayCase(
            session: Self.window(100, minutes: nil),
            weekly: Self.window(40, minutes: nil),
            showUsed: true,
            metric: .primary,
            credits: 80,
            expected: "100%"),
        DisplayCase(
            session: Self.window(7, minutes: 300),
            weekly: Self.window(18, minutes: 10080),
            showUsed: false,
            metric: .primaryAndSecondary,
            credits: 42.5,
            expected: "5h 93% · W 82%"),
        DisplayCase(
            session: nil,
            weekly: Self.window(18, minutes: 10080),
            showUsed: false,
            metric: .primaryAndSecondary,
            credits: 42.5,
            expected: "W 82%"),
        DisplayCase(
            session: nil,
            weekly: nil,
            showUsed: false,
            metric: .primaryAndSecondary,
            credits: 42.5,
            expected: "42.5"),
        DisplayCase(
            session: Self.window(100, minutes: 300),
            weekly: Self.window(18, minutes: 10080),
            showUsed: false,
            metric: .primaryAndSecondary,
            credits: 42.5,
            expected: "42.5"),
    ])
    func `menu bar percent mode preserves quota lanes and credit fallback`(testCase: DisplayCase) {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.menuBarDisplayMode = .percent
        settings.usageBarsShowUsed = testCase.showUsed
        settings.setMenuBarMetricPreference(testCase.metric, for: .codex)
        self.enableCodexProvider(settings: settings)
        let (store, controller) = self.makeMenuBarController(settings: settings)
        defer { controller.releaseStatusItemsForTesting() }
        let snapshot = UsageSnapshot(
            primary: testCase.session,
            secondary: testCase.weekly,
            updatedAt: Date())
        store._setSnapshotForTesting(snapshot, provider: .codex)
        store._setErrorForTesting(nil, provider: .codex)
        store.credits = CreditsSnapshot(remaining: testCase.credits, events: [], updatedAt: Date())

        #expect(controller.menuBarDisplayText(for: .codex, snapshot: snapshot) == testCase.expected)
    }

    @Test
    func `menu bar combined codex option preserves single metric choices`() {
        let settings = self.makeSettings()
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = .codex
        settings.menuBarDisplayMode = .percent
        settings.usageBarsShowUsed = false

        self.enableCodexProvider(settings: settings)

        let (store, controller) = self.makeMenuBarController(settings: settings)
        defer { controller.releaseStatusItemsForTesting() }

        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 7, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 18, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: Date())

        store._setSnapshotForTesting(snapshot, provider: .codex)
        store._setErrorForTesting(nil, provider: .codex)

        settings.setMenuBarMetricPreference(.primary, for: .codex)
        let primaryText = controller.menuBarDisplayText(for: .codex, snapshot: snapshot)

        settings.setMenuBarMetricPreference(.secondary, for: .codex)
        let secondaryText = controller.menuBarDisplayText(for: .codex, snapshot: snapshot)

        #expect(primaryText == "93%")
        #expect(secondaryText == "82%")
    }

    private nonisolated static func window(_ used: Double, minutes: Int?) -> RateWindow {
        RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil)
    }
}
