import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct UsageStoreMenuCardModelTests {
    @Test
    func `Claude menu separates stale usage from its error while settings retain the notice`() throws {
        try KeychainAccessGate.withTaskOverrideForTesting(false) {
            try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
                let store = self.makeStore()
                let snapshot = self.snapshot()
                let raw = ClaudeOAuthCredentialsError.missingAccessToken.localizedDescription
                store.snapshots[.claude] = snapshot
                store.errors[.claude] = raw

                let menu = store.menuCardModel(for: .claude, now: snapshot.updatedAt.addingTimeInterval(3600))
                #expect(menu.subtitleText == raw)
                #expect(menu.subtitleStyle == .error)
                #expect(menu.lastKnownUsageText?.hasPrefix("Showing last-known usage captured ") == true)
                #expect(!menu.subtitleText.contains("Showing last-known usage"))

                let settings = store.menuCardModel(for: .claude, context: .settings)
                let message = try #require(store.userFacingError(for: .claude))
                let pane = ProvidersPane(settings: store.settings, store: store)
                let preview = try #require(pane.providerErrorDisplay(.claude)?.preview)
                for text in [settings.subtitleText, message, preview] {
                    #expect(text.components(separatedBy: "Showing last-known usage").count == 2)
                }
                #expect(settings.lastKnownUsageText == nil)
            }
        }
    }

    @Test
    func `Claude error without a snapshot has no stale line`() {
        let store = self.makeStore()
        store.errors[.claude] = "Claude request failed"
        let model = store.menuCardModel(for: .claude)
        #expect(model.subtitleText == "Claude request failed")
        #expect(model.lastKnownUsageText == nil)
    }

    @Test
    func `non Claude errors and diagnostics keep separate refresh outcomes`() {
        let store = self.makeStore()
        store.snapshots[.mistral] = self.snapshot()
        store.errors[.mistral] = "Mistral request failed"
        let model = store.menuCardModel(for: .mistral)
        #expect(model.subtitleText == store.userFacingError(for: .mistral))
        #expect(model.subtitleText == "Mistral request failed")
        #expect(model.lastKnownUsageText == nil)
        #expect(model.showsRetainedMeasurement)

        store.errors[.mistral] = nil
        store.diagnostics[.mistral] = "Fallback succeeded"
        let recovered = store.menuCardModel(for: .mistral)
        #expect(recovered.subtitleText == "Fallback succeeded")
        #expect(!recovered.showsRetainedMeasurement)
    }

    @Test(arguments: [false, true], [false, true])
    func `Nous menu only warns when the stored portal host was rejected`(
        verbose: Bool,
        rejectedHost: Bool) async throws
    {
        let result = try await NousPluginTests.fetchWithStoredCredential(
            runtime: .app,
            verbose: verbose,
            storedHost: rejectedHost ? "stored.example" : "portal.nousresearch.com")
        let store = self.makeStore(environment: [NousSettingsReader.accessTokenEnvironmentKey: "fixture-token"])
        store.snapshots[.nous] = result.usage
        store.diagnostics[.nous] = result.diagnostic

        let model = store.menuCardModel(for: .nous)
        #expect(result.usage.primary?.usedPercent == 75)
        #expect((model.subtitleStyle == .error) == rejectedHost)
        if rejectedHost {
            #expect(model.subtitleText.contains("rejectedStoredHost=stored.example"))
        } else {
            #expect(result.diagnostic == nil)
            #expect(!model.subtitleText.contains("credential=hermes"))
        }
    }

    @Test
    func `Claude account card keeps its own stale timestamp and error`() {
        let store = self.makeStore()
        let snapshot = self.snapshot()
        let model = store.menuCardModel(for: .claude, context: .account(.init(
            snapshot: snapshot,
            error: "Account request failed",
            lastKnownUsageCapturedAt: snapshot.updatedAt)))
        #expect(model.subtitleText == "Account request failed")
        #expect(model.lastKnownUsageText != nil)
    }

    @Test(arguments: [false, true], [false, true])
    func `failed account switch does not dim successfully refreshed Claude quotas`(
        usageFailed: Bool,
        adapterFailed: Bool)
    {
        let store = self.makeStore()
        let snapshot = self.snapshot()
        let account = ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(source: "claude-swap", opaqueID: "2"),
            provider: .claude,
            displayLabel: "account@example.com",
            isActive: true,
            usesLastKnownUsage: usageFailed,
            snapshot: snapshot,
            error: usageFailed ? "Quota refresh failed" : nil,
            sourceLabel: "claude-swap")
        let context = ClaudeSwapAccountMenuDisplay.cardContext(
            for: account,
            planLabel: nil,
            adapterError: adapterFailed ? "Account list refresh failed" : nil,
            switchError: "Activation failed")

        let model = store.menuCardModel(for: .claude, context: context, now: snapshot.updatedAt)

        #expect(model.subtitleText == "Account switch failed: Activation failed")
        #expect(!model.metrics.isEmpty)
        #expect(model.showsRetainedMeasurement == (usageFailed || adapterFailed))
    }

    @Test(arguments: ClaudeSwapAccountSource.allCases)
    func `current exhausted account quotas keep their tint despite a limit notice`(
        source: ClaudeSwapAccountSource) throws
    {
        let store = self.makeStore()
        store.settings.usageBarsShowUsed = true
        let now = self.snapshot().updatedAt
        let list = ClaudeSwapAccountList(
            activeAccountNumber: 2,
            accounts: [ClaudeSwapAccountRow(
                number: 2,
                email: "account@example.com",
                isActive: true,
                usageStatus: .unavailable,
                fiveHour: ClaudeSwapUsageWindow(usedPercent: 100, resetsAt: now.addingTimeInterval(3600)),
                sevenDay: nil)])
        let account = try #require(ClaudeSwapAccountProjection.accountSnapshots(
            from: list, source: source, now: now).first)
        #expect(!account.usesLastKnownUsage)
        #expect(account.error != nil)
        let context = ClaudeSwapAccountMenuDisplay.cardContext(
            for: account, planLabel: nil, adapterError: nil, switchError: nil)

        let model = store.menuCardModel(for: .claude, context: context, now: now)

        #expect(model.subtitleText.contains("Session limit reached."))
        #expect(model.metrics.first?.percent == 100)
        #expect(!model.showsRetainedMeasurement)
    }

    @Test(arguments: [UsageProvider.claude, .grok])
    func `empty account context cannot borrow live usage identity or cost`(provider: UsageProvider) {
        let store = self.makeStore()
        store.settings.costUsageEnabled = true
        store.settings.hidePersonalInfo = false
        store.snapshots[provider.instanceID] = self.snapshot()
        store.errors[provider.instanceID] = "Live account failed"
        store._setTokenSnapshotForTesting(.init(
            sessionTokens: 100,
            sessionCostUSD: 2,
            last30DaysTokens: 100,
            last30DaysCostUSD: 2,
            daily: [],
            updatedAt: Date()), provider: provider)

        let model = store.menuCardModel(for: provider, context: .account(.init()))

        #expect(model.metrics.isEmpty)
        #expect(model.email.isEmpty)
        #expect(model.tokenUsage == nil)
        #expect(model.subtitleStyle != .error)
        #expect(!model.usesLiveSubtitle)
        #expect(store.menuCardModel(for: provider).subtitleStyle == .error)
    }

    @Test
    func `settings catalogue exposes globally gated extra usage without changing rendered preferences`() {
        let store = self.makeStore()
        store.settings.showOptionalCreditsAndExtraUsage = false
        store.snapshots[.claude] = self.snapshot().with(providerCost: ProviderCostSnapshot(
            used: 12, limit: 100, currencyCode: "USD", updatedAt: Date()))

        let displayed = store.menuCardModel(for: .claude, context: .settings)
        let catalogue = UsageMenuCardView.Model.make(store.menuCardInput(
            for: .claude, context: .settings, optionalUsageOverride: true))
        #expect(displayed.providerCost == nil)
        #expect(!displayed.metrics.contains { $0.id == "claude-extra-usage" })
        #expect(catalogue.usageItemDescriptors.contains { $0.id == .claudeExtraUsage && $0.requiresOptionalUsage })
        #expect(!store.settings.showOptionalCreditsAndExtraUsage)

        store.settings.setUsageItemVisible(false, itemID: .claudeExtraUsage, for: .claude)
        store.settings.showOptionalCreditsAndExtraUsage = true
        #expect(store.menuCardModel(for: .claude).providerCost == nil)
        #expect(store.menuCardModel(for: .claude, context: .settings).providerCost == nil)
        store.settings.setUsageItemVisible(true, itemID: .claudeExtraUsage, for: .claude)
        #expect(store.menuCardModel(for: .claude).providerCost != nil)
    }

    @Test
    func `settings catalogue keeps the Codex credit lane while optional usage is off`() {
        let store = self.makeStore()
        store.settings.showOptionalCreditsAndExtraUsage = false
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = UsageSnapshot(primary: nil, secondary: nil, updatedAt: now)
        let credits = CreditsSnapshot(
            remaining: 0,
            events: [],
            updatedAt: now,
            codexCreditLimit: CodexCreditLimitSnapshot(
                used: 27, limit: 100, remainingPercent: 73, resetsAt: nil, updatedAt: now))
        let context = UsageMenuCardContext.settingsAccount(.init(snapshot: snapshot, credits: credits))
        let rendered = UsageMenuCardView.Model.make(store.menuCardInput(for: .codex, context: context))
        let catalogue = UsageMenuCardView.Model.make(store.menuCardInput(
            for: .codex, context: context, optionalUsageOverride: true))
        #expect(!rendered.metrics.contains { $0.id == "monthly" })
        #expect(catalogue.usageItemDescriptors.contains {
            $0.id == .metric("monthly") && $0.requiresOptionalUsage
        })
        #expect(!store.settings.showOptionalCreditsAndExtraUsage)
    }

    @Test
    func `real monthly Codex quota is not marked as optional credits`() {
        let store = self.makeStore()
        store.settings.showOptionalCreditsAndExtraUsage = false
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 27, windowMinutes: 43200, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let model = UsageMenuCardView.Model.make(store.menuCardInput(
            for: .codex, context: .settingsAccount(.init(snapshot: snapshot))))
        #expect(model.usageItemDescriptors.contains {
            $0.id == .metric("monthly") && !$0.requiresOptionalUsage
        })
    }

    @Test
    func `settings keeps diagnostic cost policy separate from menu display choices`() {
        let store = self.makeStore()
        store.settings.costUsageEnabled = true
        store.settings.costSummaryDisplayStyle = .costSubmenu
        store.settings.costComparisonPeriodsEnabled = true
        store.settings.costChartSpikeCapEnabled = true
        store.settings.preferredCurrencyCode = "EUR"
        store.tokenRefreshInFlight.insert(.claude)
        store.snapshots[.claude] = self.snapshot()

        let menu = store.menuCardInput(for: .claude, context: .menu)
        let settings = store.menuCardInput(for: .claude, context: .settings)

        #expect(!menu.costSummaryInlineEnabled)
        #expect(settings.costSummaryInlineEnabled)
        #expect(menu.tokenCostMenuSectionEnabled)
        #expect(settings.tokenCostMenuSectionEnabled)
        #expect(menu.tokenCostIsRefreshing)
        #expect(!settings.tokenCostIsRefreshing)
        #expect(menu.costComparisonPeriodsEnabled)
        #expect(menu.costChartSpikeCapEnabled)
        #expect(!settings.costComparisonPeriodsEnabled)
        #expect(menu.preferredCurrencyCode == "EUR")
        #expect(settings.preferredCurrencyCode == "auto")
        #expect(menu.usesLiveSubtitle)
        #expect(!settings.usesLiveSubtitle)
        #expect(settings.showsAllUsageLanes)
        #expect(!menu.showsAllUsageLanes)
    }

    @Test
    func `Antigravity statusLine menu preserves idle family filtering`() throws {
        let store = self.makeStore()
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let url = AntigravityStatusLine.fileURL(home: env.homeURL)
        let event = Data(#"""
        {"quota":{"gemini-5h":{"remaining_fraction":1},"gemini-weekly":{"remaining_fraction":0.91},
                  "3p-5h":{"remaining_fraction":1},"3p-weekly":{"remaining_fraction":1}}}
        """#.utf8)
        try AntigravityStatusLine.capture(event, at: Date(), to: url)
        store.snapshots[.antigravity] = try AntigravityStatusLine.read(from: url).usage()

        #expect(store.menuCardModel(for: .antigravity).metrics.count == 2)
        store.settings.antigravityUsageDataSource = .statusline
        #expect(store.menuCardModel(for: .antigravity).metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h", "antigravity-quota-summary-gemini-weekly",
        ])
    }

    @Test
    func `Antigravity CLI menu preserves enabled unused Gemini allowances`() {
        let store = self.makeStore()
        store.settings.usageBarsShowUsed = false
        store.lastSourceLabels[.antigravity] = "cli"
        let definitions: [(String, String, Double)] = [
            ("gemini-5h", "Gemini 5-hour", 0), ("gemini-weekly", "Gemini weekly", 0),
            ("3p-5h", "Claude/GPT 5-hour", 20), ("3p-weekly", "Claude/GPT weekly", 40),
        ]
        let windows = definitions.map { id, title, used in
            NamedRateWindow(
                id: "antigravity-quota-summary-\(id)",
                title: title,
                window: RateWindow(
                    usedPercent: used,
                    windowMinutes: id.hasSuffix("weekly") ? 10080 : 300,
                    resetsAt: nil,
                    resetDescription: nil))
        }
        store.snapshots[.antigravity] = UsageSnapshot(
            primary: nil, secondary: nil, extraRateWindows: windows, updatedAt: Date())
        #expect(store.menuCardModel(for: .antigravity).metrics.map(\.id) == windows.map(\.id))

        for window in windows.suffix(2) {
            store.settings.setUsageItemVisible(false, itemID: .metric(window.id), for: .antigravity)
        }
        let model = store.menuCardModel(for: .antigravity)
        #expect(model.metrics.map(\.id) == windows.prefix(2).map(\.id))
        #expect(model.metrics.map(\.percent) == [100, 100])
    }

    @Test
    func `combined reset times are limited to the open menu`() {
        let store = self.makeStore()
        let snapshot = self.snapshot()
        store.snapshots[.claude] = snapshot
        let now = snapshot.updatedAt
        let original = store.menuCardModel(for: .claude, context: .settings, now: now)
        store.settings.menuResetTimeDisplayStyle = .combined

        let menu = store.menuCardModel(for: .claude, now: now)
        let settings = store.menuCardModel(for: .claude, context: .settings, now: now)
        let expected = [snapshot.primary, snapshot.secondary].compactMap(\.self).map {
            UsageFormatter.resetLine(for: $0, style: .combined, now: now)
        }
        #expect(menu.metrics.map(\.resetText) == expected)
        #expect(settings.metrics.map(\.resetText) == original.metrics.map(\.resetText))
    }

    @Test
    func `menu and settings share live quota presentation preferences`() {
        let store = self.makeStore()
        store.snapshots[.claude] = self.snapshot()
        store.settings.usageBarsShowUsed = true
        store.settings.resetTimesShowAbsolute = true
        store.settings.hidePersonalInfo = true
        store.settings.paceVisible = false
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let menu = store.menuCardModel(for: .claude, now: now)
        let settings = store.menuCardModel(for: .claude, context: .settings, now: now)

        #expect(menu.metrics.map(\.percent) == [25, 50])
        #expect(menu.metrics.map(\.percent) == settings.metrics.map(\.percent))
        #expect(menu.metrics.map(\.resetText) == settings.metrics.map(\.resetText))
        #expect(menu.email == settings.email)
        #expect(!menu.email.contains("fixture@example.com"))
    }

    @Test
    func `hidden lanes remain available to the settings visibility editor`() {
        let store = self.makeStore()
        store.snapshots[.claude] = self.snapshot()
        store.settings.setUsageItemVisible(false, itemID: .metric("primary"), for: .claude)

        let menu = store.menuCardModel(for: .claude)
        let settings = store.menuCardModel(for: .claude, context: .settings)
        let editor = UsageMenuCardView.Model.make(store.menuCardInput(for: .claude, context: .settings))

        #expect(!menu.metrics.contains { $0.id == "primary" })
        #expect(!settings.metrics.contains { $0.id == "primary" })
        #expect(editor.metrics.contains { $0.id == "primary" })
    }

    @Test
    func `shared card inputs preserve scoped weekly observations without changing history`() throws {
        let store = self.makeStore()
        let snapshot = self.snapshot()
        store.snapshots[.claude] = snapshot
        let accountKey = try #require(UsageStore.planUtilizationIdentityAccountKey(
            provider: .claude, snapshot: snapshot))
        let reset = try #require(snapshot.secondary?.resetsAt)
        let history = PlanUtilizationSeriesHistory(name: .weekly, windowMinutes: 10080, entries: [
            .init(capturedAt: snapshot.updatedAt, usedPercent: 50, resetsAt: reset),
        ])
        store.planUtilizationHistory[.claude] = PlanUtilizationHistoryBuckets(
            preferredAccountKey: accountKey,
            accounts: [accountKey: [history]])
        let original = store.planUtilizationHistory
        let revision = store.planUtilizationHistoryRevision
        let expected = [CostUsageQuotaResetObservation(capturedAt: snapshot.updatedAt, resetsAt: reset)]

        let menu = store.menuCardInput(for: .claude, context: .menu, now: snapshot.updatedAt)
        let settings = store.menuCardInput(for: .claude, context: .settings, now: snapshot.updatedAt)
        let empty = store.menuCardInput(for: .claude, context: .account(.init()), now: snapshot.updatedAt)
        let identityless = store.menuCardInput(
            for: .claude,
            context: .account(.init(snapshot: UsageSnapshot(
                primary: snapshot.primary,
                secondary: snapshot.secondary,
                updatedAt: snapshot.updatedAt))),
            now: snapshot.updatedAt)
        let selected = store.menuCardInput(
            for: .claude,
            context: .account(.init(historySelection: .init(accountKey: accountKey, histories: [history]))),
            now: snapshot.updatedAt)

        #expect(menu.observedWeeklyResets == expected)
        #expect(settings.observedWeeklyResets == expected)
        #expect(empty.observedWeeklyResets.isEmpty)
        #expect(identityless.observedWeeklyResets.isEmpty)
        #expect(selected.observedWeeklyResets == expected)
        #expect(store.planUtilizationHistory == original)
        #expect(store.planUtilizationHistoryRevision == revision)
    }

    private func makeStore(environment: [String: String] = ProcessInfo.processInfo.environment) -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "UsageStoreMenuCardModelTests",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { false }))
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: environment)
        store._cancelPlanUtilizationHistoryLoadForTesting()
        store.planUtilizationHistory = [:]
        return store
    }

    private func snapshot() -> UsageSnapshot {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return UsageSnapshot(
            primary: .init(
                usedPercent: 25,
                windowMinutes: 300,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: .init(
                usedPercent: 50,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(86400),
                resetDescription: nil),
            updatedAt: now,
            identity: .init(
                providerID: .claude,
                accountEmail: "fixture@example.com",
                accountOrganization: nil,
                loginMethod: "max"))
    }
}
