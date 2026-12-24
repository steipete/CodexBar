import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct UsageStoreHighestUsageTests {
    @Test(arguments: [UsageProvider.alibabatokenplan, .qwencloud])
    func `exhausted months stay visible and packs never drive quota alarms`(provider: UsageProvider) throws {
        let store = self.makeStore(suite: #function, providers: [provider])
        store.settings.setMenuBarMetricPreference(.automatic, for: provider)
        store.settings.quotaWarningNotificationsEnabled = true
        store.settings.setQuotaWarningWindowEnabled(.session, enabled: true)
        store.settings.setQuotaWarningWindowEnabled(.weekly, enabled: true)
        for (month, left) in [(1.0, 90), (0.1, 0)] {
            let data = Data(#"""
            {"per5HourPercentage":0.2,"per1WeekPercentage":0.3,"per1MonthPercentage":\#(month)}
            """#.utf8)
            var plan = try AlibabaTokenPlanCLIUsageParser.parse(data)
            plan.addOn = try #require(OneConsoleAddOn(data: Data(
                #"{"activeCount":1,"totalCredits":100,"remainingCredits":\#(left)}"#.utf8)))
            let usage = plan.usageSnapshot(for: provider)
            #expect(usage.extraRateWindows?.map(\.id) == ["monthly", "addon"])
            #expect(MenuBarLayoutBalanceResolver.balance(provider: provider, snapshot: usage) == "\(left) credits")
            store._setSnapshotForTesting(usage, provider: provider)
            store.handleQuotaWarningTransitions(provider: provider, snapshot: usage)
            #expect(store.quotaWarningState.count == 2)
            #expect(store.quotaWarningState.keys.allSatisfy { $0.windowID == nil })
            let expected = month == 1 ? 100.0 : 30.0
            #expect(store.providerWithHighestUsage()?.usedPercent == expected)
            let icon = IconRemainingResolver.resolvedPercents(
                snapshot: usage, style: store.style(for: provider), showUsed: true)
            #expect(icon.primary == 20)
            #expect(icon.secondary == expected)
        }
    }

    @Test
    func `selects highest usage among enabled providers`() {
        let store = self.makeStore(suite: "UsageStoreHighestUsageTests-selects", providers: [.codex, .claude])

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let claudeSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 60, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(claudeSnapshot, provider: .claude)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .claude)
        #expect(highest?.usedPercent == 60)

        let overviewHighest = store.providerWithHighestUsage(candidateProviders: [.codex])
        #expect(overviewHighest?.provider == .codex)
        #expect(overviewHighest?.usedPercent == 25)
        #expect(store.providerWithHighestUsage(candidateProviders: []) == nil)
    }

    @Test
    func `automatic highest usage ignores pace unsupported OpenCode lane`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-opencode-lane-pace",
            providers: [.claude, .opencode])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .claude)
        settings.setMenuBarMetricPreference(.automatic, for: .opencode)

        let claude = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 99,
                windowMinutes: 300,
                resetsAt: now.addingTimeInterval(1800),
                resetDescription: nil),
            secondary: nil,
            updatedAt: now)
        let opencode = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 99.5,
                windowMinutes: 300,
                resetsAt: now.addingTimeInterval(1800),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 95,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(86400),
                resetDescription: nil),
            updatedAt: now)

        store._setSnapshotForTesting(claude, provider: .claude)
        store._setSnapshotForTesting(opencode, provider: .opencode)

        let highest = store.providerWithHighestUsage(now: now)
        #expect(highest?.provider == .claude)
        #expect(highest?.usedPercent == 99)
    }

    @Test
    func `highest usage keeps Doubao until all personal Agent Plan quotas are exhausted`() {
        let store = self.makeStore(suite: #function, providers: [.doubao])
        store.settings.setMenuBarMetricPreference(.automatic, for: .doubao)
        func update(weekly: Double) {
            let snapshot = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
                .init(level: "agent_5h", percent: 100, resetTime: nil),
                .init(level: "agent_weekly", percent: weekly, resetTime: nil),
                .init(level: "agent_team_5h", percent: 10, resetTime: nil),
            ]).toUsageSnapshot(updatedAt: Date())
            store._setSnapshotForTesting(snapshot, provider: .doubao)
        }

        update(weekly: 20)
        #expect(store.providerWithHighestUsage()?.provider == .doubao)
        update(weekly: 100)
        #expect(store.providerWithHighestUsage() == nil)
    }

    @Test
    func `skips fully used providers`() {
        let store = self.makeStore(suite: "UsageStoreHighestUsageTests-skips", providers: [.codex, .claude])

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 100, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let claudeSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 80, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(claudeSnapshot, provider: .claude)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .claude)
        #expect(highest?.usedPercent == 80)
    }

    @Test(arguments: [false, true])
    func `automatic metric uses rate limit unless kimi membership is exhausted`(monthlyExhausted: Bool) {
        let store = self.makeStore(suite: "UsageStoreHighestUsageTests-kimi-automatic", providers: [.codex, .kimi])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .kimi)

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 70, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let kimiSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 90, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            extraRateWindows: [NamedRateWindow(
                id: "kimi-monthly", title: "Total usage", window: RateWindow(
                    usedPercent: monthlyExhausted ? 100 : 50,
                    windowMinutes: ProviderPaceCapability.monthlyWindowSentinelMinutes,
                    resetsAt: nil,
                    resetDescription: nil))],
            updatedAt: Date())

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(kimiSnapshot, provider: .kimi)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == (monthlyExhausted ? .kimi : .codex))
        #expect(highest?.usedPercent == (monthlyExhausted ? 100 : 70))
    }

    @Test
    func `automatic metric keeps partially exhausted kimi eligible for highest usage`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-kimi-partially-exhausted",
            providers: [.codex, .kimi])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .kimi)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 70, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date()),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 100, windowMinutes: nil, resetsAt: nil, resetDescription: "Weekly"),
                secondary: RateWindow(
                    usedPercent: 20,
                    windowMinutes: 300,
                    resetsAt: nil,
                    resetDescription: "5-hour"),
                updatedAt: Date()),
            provider: .kimi)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .kimi)
        #expect(highest?.usedPercent == 100)
    }

    @Test
    func `automatic metric ignores antigravity tertiary when compact icon has no quota summary`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-tertiary",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 70, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let antigravitySnapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: RateWindow(usedPercent: 85, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            updatedAt: Date())

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(antigravitySnapshot, provider: .antigravity)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 70)
    }

    @Test
    func `automatic metric ignores unclassified antigravity compact fallback until exhausted priority is enabled`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-unclassified",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)
        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 50, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let antigravitySnapshot = UsageSnapshot.antigravityCompactFallbackFixture

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(antigravitySnapshot, provider: .antigravity)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 50)

        settings.antigravityPrioritizeExhaustedQuotas = true
        let optInHighest = store.providerWithHighestUsage()
        #expect(optInHighest?.provider == .antigravity)
        #expect(optInHighest?.usedPercent == 64)
    }

    @Test
    func `automatic metric ignores legacy antigravity family lanes without quota summary`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-constrained-gemini",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 70, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let antigravitySnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 0, windowMinutes: nil, resetsAt: nil, resetDescription: "Claude"),
            secondary: RateWindow(usedPercent: 100, windowMinutes: nil, resetsAt: nil, resetDescription: "Gemini Pro"),
            tertiary: RateWindow(usedPercent: 40, windowMinutes: nil, resetsAt: nil, resetDescription: "Gemini Flash"),
            updatedAt: Date())

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(antigravitySnapshot, provider: .antigravity)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 70)
    }
}

extension UsageStoreHighestUsageTests {
    @Test
    func `antigravity automatic ranking keeps usable first until exhausted priority is enabled`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-all-summary",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 80, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date()),
            provider: .codex)
        let antigravity = self.antigravityQuotaSummarySnapshot(
            geminiSessionUsed: 10,
            geminiWeeklyUsed: 20,
            otherSessionUsed: 95,
            otherWeeklyUsed: 90)
        let unknownCadence = NamedRateWindow(
            id: "antigravity-quota-summary-future-daily",
            title: "Future daily lane",
            window: RateWindow(
                usedPercent: 99,
                windowMinutes: 24 * 60,
                resetsAt: nil,
                resetDescription: nil))
        store._setSnapshotForTesting(
            antigravity.with(extraRateWindows: (antigravity.extraRateWindows ?? []) + [unknownCadence]),
            provider: .antigravity)

        var highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .antigravity)
        #expect(highest?.usedPercent == 95)

        store._setSnapshotForTesting(
            self.antigravityQuotaSummarySnapshot(
                geminiSessionUsed: 95,
                geminiWeeklyUsed: 20,
                otherSessionUsed: 10,
                otherWeeklyUsed: 10),
            provider: .antigravity)
        highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .antigravity)
        #expect(highest?.usedPercent == 95)

        store._setSnapshotForTesting(
            self.antigravityQuotaSummarySnapshot(
                geminiSessionUsed: 100,
                geminiWeeklyUsed: 100,
                otherSessionUsed: 50,
                otherWeeklyUsed: 50),
            provider: .antigravity)
        highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 80)

        settings.antigravityPrioritizeExhaustedQuotas = true
        highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .antigravity)
        #expect(highest?.usedPercent == 100)
    }

    @Test
    func `opt in automatic metric excludes antigravity only when every summary family is blocked`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-summary-usable",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)
        settings.antigravityPrioritizeExhaustedQuotas = true

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 80, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let antigravitySnapshot = self.antigravityQuotaSummarySnapshot(
            geminiSessionUsed: 100,
            geminiWeeklyUsed: 40,
            otherSessionUsed: 100,
            otherWeeklyUsed: 100)

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(antigravitySnapshot, provider: .antigravity)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 80)

        let unsupportedRow = NamedRateWindow(
            id: "antigravity-quota-summary-future-daily",
            title: "Future daily lane",
            window: RateWindow(
                usedPercent: 100,
                windowMinutes: 1440,
                resetsAt: nil,
                resetDescription: nil))
        store._setSnapshotForTesting(
            antigravitySnapshot.with(
                extraRateWindows: (antigravitySnapshot.extraRateWindows ?? []) + [unsupportedRow]),
            provider: .antigravity)

        let failOpenHighest = store.providerWithHighestUsage()
        #expect(failOpenHighest?.provider == .antigravity)
        #expect(failOpenHighest?.usedPercent == 100)
    }

    @Test
    func `automatic metric ignores antigravity legacy detail rows`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-fallback-detail",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 80, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date()),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                tertiary: nil,
                extraRateWindows: [
                    NamedRateWindow(
                        id: "antigravity-compact-fallback-model-a",
                        title: "Model A",
                        window: RateWindow(
                            usedPercent: 100,
                            windowMinutes: nil,
                            resetsAt: nil,
                            resetDescription: nil)),
                    NamedRateWindow(
                        id: "model-b",
                        title: "Model B",
                        window: RateWindow(
                            usedPercent: 50,
                            windowMinutes: nil,
                            resetsAt: nil,
                            resetDescription: nil)),
                ],
                updatedAt: Date()),
            provider: .antigravity)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 80)
    }

    @Test
    func `automatic metric skips antigravity with no quota lanes`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-empty",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .antigravity)

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 80, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let antigravitySnapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: "user@example.com",
                accountOrganization: nil,
                loginMethod: "Pro"))

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(antigravitySnapshot, provider: .antigravity)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
        #expect(highest?.usedPercent == 80)
    }

    @Test
    func `automatic metric uses zai 5-hour token lane when ranking highest usage`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-zai-automatic-primary",
            providers: [.codex, .zai])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.automatic, for: .zai)
        settings.addTokenAccount(provider: .zai, label: "Primary", token: "zai-token")

        let codexSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 70, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        let zaiSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 90, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 15, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            tertiary: nil,
            updatedAt: Date())

        store._setSnapshotForTesting(codexSnapshot, provider: .codex)
        store._setSnapshotForTesting(zaiSnapshot, provider: .zai)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .zai)
        #expect(highest?.usedPercent == 90)
    }

    @Test(arguments: [
        RankingCase(
            name: "automatic metric keeps copilot most constrained ranking",
            provider: .copilot,
            metric: .automatic,
            codex: 70,
            primary: 20,
            secondary: 80,
            tertiary: nil,
            winner: .copilot,
            used: 80),
        RankingCase(
            name: "automatic metric does not exclude partially available copilot at hundred percent",
            provider: .copilot,
            metric: .automatic,
            codex: 90,
            primary: 100,
            secondary: 20,
            tertiary: nil,
            winner: .copilot,
            used: 100),
        RankingCase(
            name: "automatic metric excludes copilot when both lanes are exhausted",
            provider: .copilot,
            metric: .automatic,
            codex: 80,
            primary: 100,
            secondary: 100,
            tertiary: nil,
            winner: .codex,
            used: 80),
        RankingCase(
            name: "automatic metric uses tertiary when it is most constrained for cursor",
            provider: .cursor,
            metric: .automatic,
            codex: 50,
            primary: 10,
            secondary: 20,
            tertiary: 95,
            winner: .cursor,
            used: 95),
        RankingCase(
            name: "automatic metric keeps perplexity in highest usage when purchased credits remain",
            provider: .perplexity,
            metric: .automatic,
            codex: 15,
            primary: nil,
            secondary: 100,
            tertiary: 45,
            winner: .perplexity,
            used: 45),
        RankingCase(
            name: "automatic metric ignores exhausted recurring perplexity lane when fallback remains",
            provider: .perplexity,
            metric: .automatic,
            codex: 25,
            primary: 100,
            secondary: 100,
            tertiary: 40,
            winner: .perplexity,
            used: 40),
        RankingCase(
            name: "automatic metric prefers purchased perplexity credits before bonus in highest usage",
            provider: .perplexity,
            metric: .automatic,
            codex: 30,
            primary: 100,
            secondary: 20,
            tertiary: 45,
            winner: .perplexity,
            used: 45),
        RankingCase(
            name: "primary metric keeps exhausted recurring perplexity lane in highest usage selection",
            provider: .perplexity,
            metric: .primary,
            codex: 25,
            primary: 100,
            secondary: 100,
            tertiary: 40,
            winner: .codex,
            used: 25),
        RankingCase(
            name: "automatic metric excludes cursor when all opus lanes are exhausted",
            provider: .cursor,
            metric: .automatic,
            codex: 80,
            primary: 100,
            secondary: 100,
            tertiary: 100,
            winner: .codex,
            used: 80),
        RankingCase(
            name: "cursor highest usage keeps provider when saved tertiary falls back to automatic",
            provider: .cursor,
            metric: .tertiary,
            codex: 40,
            primary: 100,
            secondary: 60,
            tertiary: nil,
            winner: .cursor,
            used: 100),
    ])
    func `ranks configured provider lanes against Codex`(_ test: RankingCase) {
        let store = self.makeStore(suite: test.name, providers: [.codex, test.provider])
        store.settings.setMenuBarMetricPreference(test.metric, for: test.provider)
        store._setSnapshotForTesting(Self.snapshot(primary: test.codex), provider: .codex)
        store._setSnapshotForTesting(
            Self.snapshot(primary: test.primary, secondary: test.secondary, tertiary: test.tertiary),
            provider: test.provider)

        let highest = store.providerWithHighestUsage()
        #expect(highest?.provider == test.winner)
        #expect(highest?.usedPercent == test.used)
    }

    struct RankingCase: Sendable, CustomTestStringConvertible {
        let name: String
        let provider: UsageProvider
        let metric: MenuBarMetricPreference
        let codex: Double
        let primary: Double?
        let secondary: Double?
        let tertiary: Double?
        let winner: UsageProvider
        let used: Double

        var testDescription: String {
            self.name
        }
    }

    private static func snapshot(
        primary: Double?, secondary: Double? = nil, tertiary: Double? = nil) -> UsageSnapshot
    {
        func window(_ used: Double) -> RateWindow {
            RateWindow(usedPercent: used, windowMinutes: nil, resetsAt: nil, resetDescription: nil)
        }
        return UsageSnapshot(
            primary: primary.map(window),
            secondary: secondary.map(window),
            tertiary: tertiary.map(window),
            updatedAt: Date())
    }

    private func makeStore(suite: String, providers: [UsageProvider]) -> UsageStore {
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        enableTestProviders(Set(providers), settings: settings)
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(homeDirectory: "/synthetic-ranking", fileExists: { _ in false }),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }

    private func antigravityQuotaSummarySnapshot(
        geminiSessionUsed: Double,
        geminiWeeklyUsed: Double,
        otherSessionUsed: Double,
        otherWeeklyUsed: Double) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini Session",
                    window: RateWindow(
                        usedPercent: geminiSessionUsed,
                        windowMinutes: 5 * 60,
                        resetsAt: nil,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini Weekly",
                    window: RateWindow(
                        usedPercent: geminiWeeklyUsed,
                        windowMinutes: 7 * 24 * 60,
                        resetsAt: nil,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-5h",
                    title: "Claude + GPT Session",
                    window: RateWindow(
                        usedPercent: otherSessionUsed,
                        windowMinutes: 5 * 60,
                        resetsAt: nil,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude + GPT Weekly",
                    window: RateWindow(
                        usedPercent: otherWeeklyUsed,
                        windowMinutes: 7 * 24 * 60,
                        resetsAt: nil,
                        resetDescription: nil)),
            ],
            updatedAt: Date())
    }
}

extension UsageStoreHighestUsageTests {
    @Test
    func `explicit antigravity metric remains authoritative for highest usage`() {
        let store = self.makeStore(
            suite: "UsageStoreHighestUsageTests-antigravity-explicit",
            providers: [.codex, .antigravity])
        let settings = store.settings
        settings.setMenuBarMetricPreference(.secondary, for: .antigravity)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 80, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date()),
            provider: .codex)
        let antigravity = self.antigravityQuotaSummarySnapshot(
            geminiSessionUsed: 10,
            geminiWeeklyUsed: 20,
            otherSessionUsed: 95,
            otherWeeklyUsed: 90)
            .with(
                primary: RateWindow(usedPercent: 10, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: RateWindow(usedPercent: 95, windowMinutes: nil, resetsAt: nil, resetDescription: nil))
        store._setSnapshotForTesting(antigravity, provider: .antigravity)

        var highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .antigravity)
        #expect(highest?.usedPercent == 95)

        store._setSnapshotForTesting(
            antigravity.with(
                primary: antigravity.primary,
                secondary: RateWindow(usedPercent: 100, windowMinutes: nil, resetsAt: nil, resetDescription: nil)),
            provider: .antigravity)
        highest = store.providerWithHighestUsage()
        #expect(highest?.provider == .codex)
    }
}
