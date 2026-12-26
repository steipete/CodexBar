import AppKit
import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct StatusItemIconObservationSignatureTests {
    private func makeController(
        suiteName: String,
        menuBarLayout: MenuBarLayout? = nil,
        provider: UsageProvider = .codex)
        -> (SettingsStore, UsageStore, StatusItemController)
    {
        let settings = testSettingsStore(suiteName: suiteName)
        settings.statusChecksEnabled = true
        settings.refreshFrequency = .manual
        settings.usageBarsShowUsed = false
        settings.showOptionalCreditsAndExtraUsage = true
        settings.menuBarShowsBrandIconWithPercent = false
        settings.menuBarShowsHighestUsage = false
        settings.mergeIcons = true
        settings.mergedMenuLastSelectedWasOverview = false
        settings.selectedMenuProvider = provider.instanceID
        if let menuBarLayout {
            settings.menuBarShowsBrandIconWithPercent = true
            settings.setMenuBarLayout(menuBarLayout, for: nil)
        }

        let registry = ProviderRegistry.shared
        if provider != .codex, let codexMeta = registry.metadata[.codex] {
            settings.setProviderEnabled(provider: .codex, metadata: codexMeta, enabled: false)
        }
        if provider != .claude, let claudeMeta = registry.metadata[.claude] {
            settings.setProviderEnabled(provider: .claude, metadata: claudeMeta, enabled: false)
        }
        if let providerMeta = registry.metadata[provider] {
            settings.setProviderEnabled(provider: provider, metadata: providerMeta, enabled: true)
        }

        let fetcher = UsageFetcher()
        let environmentBase = provider == .openrouter
            ? [OpenRouterSettingsReader.envKey: "test-openrouter-key"]
            : [:]
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: environmentBase)
        store._setSnapshotForTesting(
            Self.makeSnapshot(provider: provider, email: "icon@example.com"),
            provider: provider)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: .system)
        return (settings, store, controller)
    }

    @Test
    func `merged grid observes metric changes in both right column providers`() throws {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-grid",
            menuBarLayout: MenuBarLayout(lines: [[.percent(window: .session)]]))
        defer { controller.releaseStatusItemsForTesting() }
        let providers: [UsageProvider] = [.codex, .claude, .cursor, .gemini]
        settings.setProviderOrder(providers.map(\.instanceID))
        for provider in providers {
            settings.setProviderEnabled(provider: provider, metadata: store.metadata(for: provider), enabled: true)
            store._setSnapshotForTesting(Self.makeSnapshot(provider: provider, email: ""), provider: provider)
        }
        settings.mergedIconDisplayStyle = .grid
        try #require(controller.stackedMergeIconProvidersIfActive()?.providers == providers)
        for provider in providers.suffix(2) {
            let before = controller.storeIconObservationSignature()
            store._setSnapshotForTesting(
                Self.makeSnapshot(provider: provider, email: "", primaryUsedPercent: 88), provider: provider)
            #expect(controller.storeIconObservationSignature() != before)
        }
    }

    @Test
    func `store icon observation signature ignores refresh and status metadata churn`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-refresh-metadata")
        defer { controller.releaseStatusItemsForTesting() }

        store.statuses[.codex] = ProviderStatus(
            indicator: .none,
            description: "initial",
            updatedAt: Date(timeIntervalSince1970: 10))
        let baseline = controller.storeIconObservationSignature()

        store.isRefreshing = true
        store.statuses[.codex] = ProviderStatus(
            indicator: .none,
            description: "same indicator, newer timestamp",
            updatedAt: Date(timeIntervalSince1970: 20))

        #expect(controller.storeIconObservationSignature() == baseline)
    }

    @Test
    func `custom menu bar layout preserves accessibility without a hover tooltip`() throws {
        let (_, _, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-custom-layout-tooltip",
            menuBarLayout: MenuBarLayout(lines: [[.icon, .providerName]]))
        defer { controller.releaseStatusItemsForTesting() }

        let button = try #require(controller.statusItem.button)
        #expect(button.accessibilityTitle()?.isEmpty == false)
        #expect(button.toolTip == nil)
    }

    @Test
    func `store icon observation signature ignores non visual snapshot churn`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-snapshot-metadata")
        defer { controller.releaseStatusItemsForTesting() }

        let baseline = controller.storeIconObservationSignature()
        #expect(!baseline.contains("icon@example.com"))

        store._setSnapshotForTesting(
            Self.makeSnapshot(
                provider: .codex,
                email: "rotated-account@example.com",
                updatedAt: Date(timeIntervalSince1970: 200)),
            provider: .codex)

        let signature = controller.storeIconObservationSignature()

        #expect(signature == baseline)
        #expect(!signature.contains("rotated-account@example.com"))
    }

    @Test
    func `custom account label changes the store icon observation signature`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-custom-account-label",
            menuBarLayout: MenuBarLayout(lines: [[.accountLabel]]))
        defer { controller.releaseStatusItemsForTesting() }

        let baseline = controller.storeIconObservationSignature()
        #expect(!baseline.contains("icon@example.com"))

        store._setSnapshotForTesting(
            Self.makeSnapshot(
                provider: .codex,
                email: "rotated-account@example.com",
                updatedAt: Date(timeIntervalSince1970: 200)),
            provider: .codex)

        let signature = controller.storeIconObservationSignature()

        #expect(signature != baseline)
        #expect(!signature.contains("rotated-account@example.com"))
    }

    @Test
    func `hidden custom account label ignores account changes`() {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-hidden-custom-account-label",
            menuBarLayout: MenuBarLayout(lines: [[.accountLabel]]))
        defer { controller.releaseStatusItemsForTesting() }
        settings.hidePersonalInfo = true
        let baseline = controller.storeIconObservationSignature()

        store._setSnapshotForTesting(
            Self.makeSnapshot(
                provider: .codex,
                email: "rotated-account@example.com",
                updatedAt: Date(timeIntervalSince1970: 200)),
            provider: .codex)

        let signature = controller.storeIconObservationSignature()

        #expect(signature == baseline)
        #expect(!signature.contains("rotated-account@example.com"))
    }

    @Test
    func `merged store icon observation signature ignores non primary snapshot churn`() throws {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-merged-secondary-snapshot")
        defer { controller.releaseStatusItemsForTesting() }

        let registry = ProviderRegistry.shared
        let claudeMetadata = try #require(registry.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: claudeMetadata, enabled: true)
        settings.selectedMenuProvider = .codex
        store._setSnapshotForTesting(
            Self.makeSnapshot(provider: .claude, email: "claude@example.com"),
            provider: .claude)
        let baseline = controller.storeIconObservationSignature()

        store._setSnapshotForTesting(
            Self.makeSnapshot(
                provider: .claude,
                email: "changed@example.com",
                primaryUsedPercent: 99,
                secondaryUsedPercent: 88,
                updatedAt: Date(timeIntervalSince1970: 300)),
            provider: .claude)

        #expect(controller.storeIconObservationSignature() == baseline)
    }

    @Test
    func `store icon observation signature changes when icon percentages change`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-percent-change")
        defer { controller.releaseStatusItemsForTesting() }

        let baseline = controller.storeIconObservationSignature()

        store._setSnapshotForTesting(
            Self.makeSnapshot(
                provider: .codex,
                email: "icon@example.com",
                primaryUsedPercent: 42,
                secondaryUsedPercent: 63),
            provider: .codex)

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `store icon observation signature tracks selected copilot budget`() throws {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-copilot-budget")
        defer { controller.releaseStatusItemsForTesting() }

        let registry = ProviderRegistry.shared
        let codexMetadata = try #require(registry.metadata[.codex])
        let copilotMetadata = try #require(registry.metadata[.copilot])
        settings.setProviderEnabled(provider: .codex, metadata: codexMetadata, enabled: false)
        settings.setProviderEnabled(provider: .copilot, metadata: copilotMetadata, enabled: true)
        settings.selectedMenuProvider = .copilot
        settings.copilotBudgetExtrasEnabled = true
        settings.copilotIconSecondaryWindowID = "copilot-budget-agent"

        store._setSnapshotForTesting(
            Self.makeCopilotSnapshot(budgetUsedPercent: 25),
            provider: .copilot)
        let baseline = controller.storeIconObservationSignature()

        store._setSnapshotForTesting(
            Self.makeCopilotSnapshot(budgetUsedPercent: 75),
            provider: .copilot)

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `store icon observation signature changes when credit fallback changes`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-credit-fallback")
        defer { controller.releaseStatusItemsForTesting() }

        store._setSnapshotForTesting(
            Self.makeSnapshot(
                provider: .codex,
                email: "icon@example.com",
                primaryUsedPercent: 100,
                secondaryUsedPercent: 20),
            provider: .codex)
        store.credits = CreditsSnapshot(remaining: 80, events: [], updatedAt: Date(timeIntervalSince1970: 100))
        let baseline = controller.storeIconObservationSignature()

        store.credits = CreditsSnapshot(remaining: 42, events: [], updatedAt: Date(timeIntervalSince1970: 200))

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `store icon observation signature ignores unused credit balance`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-unused-credits")
        defer { controller.releaseStatusItemsForTesting() }

        store.credits = CreditsSnapshot(remaining: 80, events: [], updatedAt: Date(timeIntervalSince1970: 100))
        let baseline = controller.storeIconObservationSignature()

        store.credits = CreditsSnapshot(remaining: 42, events: [], updatedAt: Date(timeIntervalSince1970: 200))

        #expect(controller.storeIconObservationSignature() == baseline)
    }

    @Test
    func `merged store icon observation signature ignores non primary status changes`() throws {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-merged-secondary-status")
        defer { controller.releaseStatusItemsForTesting() }

        let registry = ProviderRegistry.shared
        let claudeMetadata = try #require(registry.metadata[.claude])
        settings.setProviderEnabled(provider: .claude, metadata: claudeMetadata, enabled: true)
        let baseline = controller.storeIconObservationSignature()

        store.statuses[.claude] = ProviderStatus(
            indicator: .major,
            description: "Claude status issue",
            updatedAt: Date(timeIntervalSince1970: 20))

        #expect(controller.storeIconObservationSignature() == baseline)
    }

    @Test
    func `store icon observation signature changes when status indicator changes`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-status-indicator")
        defer { controller.releaseStatusItemsForTesting() }

        store.statuses[.codex] = ProviderStatus(
            indicator: .none,
            description: "initial",
            updatedAt: Date(timeIntervalSince1970: 10))
        let baseline = controller.storeIconObservationSignature()

        store.statuses[.codex] = ProviderStatus(
            indicator: .major,
            description: "major outage",
            updatedAt: Date(timeIntervalSince1970: 20))

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `store icon observation signature changes when hide critters toggles`() {
        let (settings, _, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-hide-critters")
        defer { controller.releaseStatusItemsForTesting() }

        settings.menuBarHidesCritters = false
        let baseline = controller.storeIconObservationSignature()

        settings.menuBarHidesCritters = true

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test(arguments: [MenuBarLayoutToken.costToday, .costWindow])
    func `custom cost token changes the store icon observation signature`(layoutElement: MenuBarLayoutToken) {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-custom-cost-\(layoutElement)",
            menuBarLayout: MenuBarLayout(lines: [[layoutElement]]))
        defer { controller.releaseStatusItemsForTesting() }

        let baseline = controller.storeIconObservationSignature()

        store._setTokenSnapshotForTesting(
            Self.makeTokenSnapshot(todayCost: 1.25, last30DaysCost: 12.50),
            provider: .codex)

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `custom cost layout ignores token fields it does not render`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-custom-cost-irrelevant",
            menuBarLayout: MenuBarLayout(lines: [[.costWindow]]))
        defer { controller.releaseStatusItemsForTesting() }

        store._setTokenSnapshotForTesting(
            Self.makeTokenSnapshot(todayCost: 1.25, last30DaysCost: 12.50, sessionTokens: 100),
            provider: .codex)
        let baseline = controller.storeIconObservationSignature()

        store._setTokenSnapshotForTesting(
            Self.makeTokenSnapshot(todayCost: 9.99, last30DaysCost: 12.50, sessionTokens: 999),
            provider: .codex)

        #expect(controller.storeIconObservationSignature() == baseline)
    }

    @Test
    func `direct tertiary lane token changes the store icon observation signature`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-tertiary-lane",
            menuBarLayout: MenuBarLayout(lines: [[.icon, .lanePercent(lane: .tertiary)]]),
            provider: .cursor)
        defer { controller.releaseStatusItemsForTesting() }

        store._setSnapshotForTesting(
            Self.makeLaneSnapshot(primary: 90, secondary: 20, tertiary: 60),
            provider: .cursor)
        let baseline = controller.storeIconObservationSignature()

        store._setSnapshotForTesting(
            Self.makeLaneSnapshot(primary: 90, secondary: 20, tertiary: 61),
            provider: .cursor)

        #expect(baseline.contains("layoutLanes=tertiary="))
        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `direct lane layout ignores unused lane churn`() {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-unused-lane",
            menuBarLayout: MenuBarLayout(lines: [[.icon, .lanePercent(lane: .secondary)]]),
            provider: .cursor)
        defer { controller.releaseStatusItemsForTesting() }

        store._setSnapshotForTesting(
            Self.makeLaneSnapshot(primary: 90, secondary: 20, tertiary: 60),
            provider: .cursor)
        let baseline = controller.storeIconObservationSignature()

        store._setSnapshotForTesting(
            Self.makeLaneSnapshot(primary: 90, secondary: 20, tertiary: 61),
            provider: .cursor)

        #expect(baseline.contains("layoutLanes=secondary="))
        #expect(!baseline.contains("tertiary="))
        #expect(controller.storeIconObservationSignature() == baseline)
    }

    @Test
    func `custom OpenRouter balance token changes the store icon observation signature`() throws {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-openrouter-balance",
            menuBarLayout: MenuBarLayout(lines: [[.balance]]),
            provider: .openrouter)
        defer { controller.releaseStatusItemsForTesting() }

        settings.setMenuBarMetricPreference(.primary, for: .openrouter)
        try store._setSnapshotForTesting(Self.makeBalanceSnapshot("$12.34"), provider: .openrouter)
        let baseline = controller.storeIconObservationSignature()

        try store._setSnapshotForTesting(Self.makeBalanceSnapshot("$9.87"), provider: .openrouter)

        #expect(controller.storeIconObservationSignature() != baseline)
    }

    @Test
    func `stored automatic tokens redraw when a visible prepaid balance changes`() {
        let automatic = MenuBarLayoutToken.percent(window: .automatic)
        let rule = MenuBarLayoutConditional(
            clauses: [.init(
                combinator: nil,
                predicate: .init(metric: .session, comparison: .greaterThan, threshold: 10))],
            thenToken: .providerName,
            elseToken: automatic)
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-prepaid-auto",
            menuBarLayout: MenuBarLayout(lines: [[automatic]]),
            provider: .grok)
        defer { controller.releaseStatusItemsForTesting() }
        settings.menuBarLayoutConditionals = [rule]
        let now = Date(timeIntervalSince1970: 1_795_176_000)
        let weekly = RateWindow(usedPercent: 100, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)

        func signature(balance: Double?, quota: RateWindow? = nil) -> String {
            let snapshot = UsageSnapshot(
                primary: quota,
                secondary: nil,
                providerCost: balance
                    .map { .init(used: 0, limit: 0, currencyCode: "USD", balance: $0, updatedAt: now) },
                updatedAt: now)
            store._setSnapshotForTesting(snapshot, provider: .grok)
            return controller.storeIconObservationSignature()
        }

        let tokens: [MenuBarLayoutToken] = [
            automatic, .progressBar(window: .automatic), .conditional(id: rule.id), .resetCountdown, .resetAbsolute,
        ]
        for token in tokens {
            settings.setMenuBarLayout(MenuBarLayout(lines: [[token]]), for: nil)
            settings.showOptionalCreditsAndExtraUsage = true
            let visible = signature(balance: 17.61)
            #expect(signature(balance: 12.34) != visible)
            #expect(signature(balance: nil) != visible)
            let withQuota = signature(balance: 17.61, quota: weekly)
            #expect(signature(balance: 12.34, quota: weekly) == withQuota)

            settings.showOptionalCreditsAndExtraUsage = false
            let hidden = signature(balance: 17.61)
            #expect(signature(balance: 12.34) == hidden)
        }
    }

    @Test
    func `token cost publication enters the icon refresh path without a usage change`() async {
        let (_, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-custom-cost-title",
            menuBarLayout: MenuBarLayout(lines: [[.costWindow]]))
        defer { controller.releaseStatusItemsForTesting() }
        controller.updateIcons()
        let baseline = controller.lastObservedStoreIconWorkSignature
        let usageUpdatedAt = store.snapshot(for: .codex)?.updatedAt
        let usagePrimaryPercent = store.snapshot(for: .codex)?.primary?.usedPercent

        store._setTokenSnapshotForTesting(
            Self.makeTokenSnapshot(todayCost: 1.25, last30DaysCost: 12.50),
            provider: .codex)

        await expectEventually { controller.lastObservedStoreIconWorkSignature != baseline }
        #expect(store.snapshot(for: .codex)?.updatedAt == usageUpdatedAt)
        #expect(store.snapshot(for: .codex)?.primary?.usedPercent == usagePrimaryPercent)
        #expect(controller.lastObservedStoreIconWorkSignature != baseline)
        #expect(
            controller.menuBarLayoutCosts(provider: .codex).last30Days ==
                UsageFormatter.currencyString(12.50, currencyCode: "USD"))
    }

    @Test
    func `display settings persist cached widget snapshot`() async {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-widget-display")
        defer { controller.releaseStatusItemsForTesting() }

        var widgetSnapshots: [WidgetSnapshot] = []
        store._test_widgetSnapshotSaveOverride = { widgetSnapshots.append($0) }
        defer { store._test_widgetSnapshotSaveOverride = nil }

        settings.usageBarsShowUsed = true
        try? await Task.sleep(nanoseconds: 50_000_000)
        await store.widgetSnapshotPersistTask?.value

        #expect(widgetSnapshots.last?.usageBarsShowUsed == true)
        #expect(widgetSnapshots.last?.entries.contains(where: { $0.provider == .codex }) == true)
    }

    @Test
    func `config only settings do not persist cached widget snapshot`() async {
        let (settings, store, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-widget-config-only")
        defer { controller.releaseStatusItemsForTesting() }

        var widgetSnapshots: [WidgetSnapshot] = []
        store._test_widgetSnapshotSaveOverride = { widgetSnapshots.append($0) }
        defer { store._test_widgetSnapshotSaveOverride = nil }

        settings.zaiAPIToken = "test-token"
        try? await Task.sleep(nanoseconds: 100_000_000)
        await store.widgetSnapshotPersistTask?.value

        #expect(widgetSnapshots.isEmpty)
    }

    @Test
    func `updateIcons reuses a precomputed store icon signature instead of recomputing it`() {
        let (_, _, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-precomputed-reuse")
        defer { controller.releaseStatusItemsForTesting() }

        let precomputed = "precomputed-store-icon-signature-sentinel"
        controller.updateIcons(precomputedStoreIconSignature: precomputed)

        // A supplied signature must be stored verbatim; if updateIcons recomputed it, the gate would
        // never equal the sentinel value.
        #expect(controller.lastObservedStoreIconWorkSignature == precomputed)
    }

    @Test
    func `updateIcons recomputes the store icon signature when none is provided`() {
        let (_, _, controller) = self.makeController(
            suiteName: "StatusItemIconObservationSignatureTests-recompute-default")
        defer { controller.releaseStatusItemsForTesting() }

        controller.updateIcons()

        #expect(controller.lastObservedStoreIconWorkSignature == controller.storeIconObservationSignature())
    }

    private static func makeSnapshot(
        provider: UsageProvider,
        email: String,
        primaryUsedPercent: Double = 10,
        secondaryUsedPercent: Double = 20,
        updatedAt: Date = Date(timeIntervalSince1970: 100))
        -> UsageSnapshot
    {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: primaryUsedPercent,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: secondaryUsedPercent,
                windowMinutes: 10080,
                resetsAt: nil,
                resetDescription: nil),
            updatedAt: updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: provider.instanceID,
                accountEmail: email,
                accountOrganization: nil,
                loginMethod: "plus"))
    }

    private static func makeLaneSnapshot(
        primary primaryUsedPercent: Double,
        secondary secondaryUsedPercent: Double,
        tertiary tertiaryUsedPercent: Double)
        -> UsageSnapshot
    {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: primaryUsedPercent,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: secondaryUsedPercent,
                windowMinutes: 10080,
                resetsAt: nil,
                resetDescription: nil),
            tertiary: RateWindow(
                usedPercent: tertiaryUsedPercent,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: nil),
            updatedAt: Date(timeIntervalSince1970: 100),
            identity: ProviderIdentitySnapshot(
                providerID: .cursor,
                accountEmail: "icon@example.com",
                accountOrganization: nil,
                loginMethod: "plus"))
    }

    private static func makeCopilotSnapshot(budgetUsedPercent: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: 10,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 20,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: nil),
            extraRateWindows: [
                NamedRateWindow(
                    id: "copilot-budget-agent",
                    title: "Budget - Copilot Agent Premium Requests",
                    window: RateWindow(
                        usedPercent: budgetUsedPercent,
                        windowMinutes: nil,
                        resetsAt: nil,
                        resetDescription: nil)),
            ],
            updatedAt: Date(timeIntervalSince1970: 100),
            identity: ProviderIdentitySnapshot(
                providerID: .copilot,
                accountEmail: "copilot@example.com",
                accountOrganization: nil,
                loginMethod: "individual"))
    }

    private static func makeBalanceSnapshot(_ balance: String) throws -> UsageSnapshot {
        let row = try ProviderDetailSection.Row(label: "Remaining", value: balance)
        let section = try ProviderDetailSection(title: "Credits", rows: [row])
        return UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [section],
            updatedAt: Date(timeIntervalSince1970: 100),
            identity: ProviderIdentitySnapshot(
                providerID: .openrouter,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "api_key"))
    }

    private static func makeTokenSnapshot(
        todayCost: Double,
        last30DaysCost: Double,
        sessionTokens: Int? = nil,
        now: Date = .init())
        -> CostUsageTokenSnapshot
    {
        let formatter = DateFormatter()
        formatter.calendar = .current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return CostUsageTokenSnapshot(
            sessionTokens: sessionTokens,
            sessionCostUSD: nil,
            last30DaysTokens: nil,
            last30DaysCostUSD: last30DaysCost,
            daily: [
                CostUsageDailyReport.Entry(
                    date: formatter.string(from: now),
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: todayCost,
                    modelsUsed: nil,
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
    }
}
