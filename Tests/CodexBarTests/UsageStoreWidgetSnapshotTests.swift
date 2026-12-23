import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct UsageStoreWidgetSnapshotTests {
    @Test
    func `widget writes only notify iCloud when snapshot sync is enabled`() async {
        let fixture = WidgetSnapshotFixture(config: testConfigWithAllProvidersDisabled())
        let settings = fixture.store.settings
        let deviceID = settings.iCloudSyncDeviceID
        fixture.store._setSnapshotForTesting(
            UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()), provider: .zai)

        await confirmation("one sync publication") { published in
            let observer = NotificationCenter.default.addObserver(
                forName: .codexbarUsageSnapshotsDidChange, object: nil, queue: nil)
            { notification in
                guard let event = notification.object as? UsageSnapshotsDidChangeEvent,
                      event.snapshots.contains(where: { $0.deviceID == deviceID }) else { return }
                published()
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            await fixture.persist(reason: "sync-off")
            settings.iCloudSyncSnapshotsEnabled = false
            settings.iCloudSyncEnabled = true
            await fixture.persist(reason: "snapshots-off")
            settings.iCloudSyncSnapshotsEnabled = true
            await fixture.persist(reason: "sync-on")
        }
        #expect(fixture.snapshots.count == 3)
    }

    @Test(arguments: [300, 43200])
    func `widget snapshot keeps Ollama period labels consistent`(minutes: Int) async throws {
        let fixture = WidgetSnapshotFixture(config: testConfigWithAllProvidersDisabled())
        let store = fixture.store
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 12.5, windowMinutes: minutes, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_789_473_600)),
            provider: .ollama)
        await fixture.persist(reason: "ollama-period-label-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .ollama })
        #expect(entry.usageRows?.map(\.title) == [minutes == 43200 ? "Monthly" : "Session"])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [87.5])
    }

    @Test
    func `widget snapshot preserves raw Codex windows for timeline projection`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let now = Date()
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 1,
                    windowMinutes: 300,
                    resetsAt: now.addingTimeInterval(1800),
                    resetDescription: nil),
                secondary: RateWindow(
                    usedPercent: 100,
                    windowMinutes: 10080,
                    resetsAt: now.addingTimeInterval(3600),
                    resetDescription: nil),
                updatedAt: now.addingTimeInterval(-7200)),
            provider: .codex)

        await fixture.persist(reason: "codex-weekly-cap-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .codex })
        #expect(entry.usageRows?.map(\.id) == ["session", "weekly"])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [99, 0])
        #expect(entry.usageRows?.first?.window?.usedPercent == 1)
        #expect(entry.usageRows?.last?.window?.resetsAt == now.addingTimeInterval(3600))
    }

    @Test
    func `widget snapshot includes Kimi subscription quota rows`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 50, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "kimi-code-7d",
                    title: "Code 7-day",
                    window: RateWindow(
                        usedPercent: 10,
                        windowMinutes: 7 * 24 * 60,
                        resetsAt: nil,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "kimi-future-quota",
                    title: "Future quota",
                    window: RateWindow(
                        usedPercent: 5,
                        windowMinutes: nil,
                        resetsAt: nil,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "kimi-monthly",
                    title: "Total usage",
                    window: RateWindow(
                        usedPercent: 75,
                        windowMinutes: nil,
                        resetsAt: nil,
                        resetDescription: nil)),
            ],
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .kimi,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: nil))
        store._setSnapshotForTesting(snapshot, provider: .kimi)

        await fixture.persist(reason: "kimi-subscription-rows-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .kimi })
        // Widgets preserve persisted lane order; menu-only presentation may reorder these lanes.
        #expect(entry.usageRows?.map(\.id) == ["primary", "secondary", "kimi-monthly", "kimi-code-7d"])
        #expect(entry.usageRows?.map(\.title) == ["7-day usage", "5-hour usage", "Total usage", "Code 7-day"])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [75, 50, 25, 90])
    }

    @Test
    func `widget snapshot includes known Claude model scoped weekly quotas only when enabled`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store
        let settings = store.settings

        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 50, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "claude-weekly-scoped-fable",
                    title: "Fable only",
                    window: RateWindow(usedPercent: 30, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "claude-weekly-scoped-unknown",
                    title: "Unknown model only",
                    window: RateWindow(usedPercent: 20, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
                    usageKnown: false),
                NamedRateWindow(
                    id: "claude-routines",
                    title: "Daily Routines",
                    window: RateWindow(usedPercent: 10, windowMinutes: 1440, resetsAt: nil, resetDescription: nil)),
            ],
            updatedAt: Date())
        store._setSnapshotForTesting(snapshot, provider: .claude)

        // The setting is opt-in, so untouched defaults must project the standard quota lanes only.
        #expect(settings.claudeModelScopedWeeklyUsageVisible == false)
        await fixture.persist(reason: "claude-model-scoped-weekly-rows-default-test")

        let defaultEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(defaultEntry.usageRows?.map(\.id) == ["primary", "secondary"])

        settings.claudeModelScopedWeeklyUsageVisible = true
        await fixture.persist(reason: "claude-model-scoped-weekly-rows-test")

        let visibleEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(visibleEntry.usageRows?.map(\.id) == ["primary", "secondary", "claude-weekly-scoped-fable"])
        #expect(visibleEntry.usageRows?.map(\.title) == ["Session", "Weekly", "Fable only"])
        #expect(visibleEntry.usageRows?.compactMap(\.percentLeft) == [75, 50, 70])

        settings.claudeModelScopedWeeklyUsageVisible = false
        await fixture.persist(reason: "claude-model-scoped-weekly-rows-disabled-test")

        let hiddenEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(hiddenEntry.usageRows?.map(\.id) == ["primary", "secondary"])
    }

    @Test
    func `widget snapshot drops persisted Claude model scoped weekly rows once the setting is off`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store
        let settings = store.settings
        settings.claudeModelScopedWeeklyUsageVisible = true
        let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: RateWindow(usedPercent: 50, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
                tertiary: nil,
                extraRateWindows: [
                    NamedRateWindow(
                        id: "claude-weekly-scoped-fable",
                        title: "Fable only",
                        window: RateWindow(
                            usedPercent: 30,
                            windowMinutes: 10080,
                            resetsAt: nil,
                            resetDescription: nil)),
                ],
                updatedAt: updatedAt),
            provider: .claude)

        await fixture.persist(reason: "claude-model-scoped-weekly-fallback-seed")

        let seededEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(seededEntry.usageRows?.map(\.id) == ["primary", "secondary", "claude-weekly-scoped-fable"])
        let quotaOwnerKey = try #require(seededEntry.quotaOwnerKey)

        // No live Claude snapshot: the projection now falls back to the persisted rows above.
        store.snapshots.removeValue(forKey: .claude)
        settings.claudeModelScopedWeeklyUsageVisible = false
        await fixture.persist(reason: "claude-model-scoped-weekly-fallback-disabled")

        let fallbackEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(fallbackEntry.usageRows?.map(\.id) == ["primary", "secondary"])
        #expect(fallbackEntry.usageRows?.contains { $0.id.hasPrefix("claude-weekly-scoped-") } == false)

        // A persisted entry whose only rows are scoped carve-outs drops out of the projection entirely.
        store.lastQueuedWidgetSnapshot = WidgetSnapshot(
            entries: [
                WidgetSnapshot.ProviderEntry(
                    provider: .claude,
                    updatedAt: updatedAt,
                    primary: nil,
                    secondary: nil,
                    tertiary: nil,
                    usageRows: [
                        WidgetSnapshot.WidgetUsageRowSnapshot(
                            id: "claude-weekly-scoped-fable",
                            title: "Fable only",
                            percentLeft: 70),
                    ],
                    creditsRemaining: nil,
                    codeReviewRemainingPercent: nil,
                    tokenUsage: nil,
                    dailyUsage: [],
                    quotaOwnerKey: quotaOwnerKey),
            ],
            enabledProviders: [.claude],
            generatedAt: updatedAt)

        await fixture.persist(reason: "claude-model-scoped-weekly-fallback-scoped-only")

        #expect(fixture.snapshots.last?.entries.contains { $0.provider == .claude } == false)
    }

    @Test
    func `widget snapshot includes antigravity grouped usage rows`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store
        let settings = store.settings
        settings.usageBarsShowUsed = true
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 10, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 20, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            tertiary: RateWindow(usedPercent: 30, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))

        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        await fixture.persist(reason: "antigravity-grouped-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .antigravity })
        #expect(fixture.snapshots.last?.usageBarsShowUsed == true)
        #expect(entry.usageRows?.map(\.id) == ["primary", "secondary"])
        #expect(entry.usageRows?.map(\.title) == ["Gemini Models", "Claude and GPT"])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [90, 80])
    }

    @Test
    func `widget snapshot includes antigravity quota summary rows`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 27, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini Models Five Hour Limit",
                    window: RateWindow(usedPercent: 9, windowMinutes: 300, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini Models Weekly Limit",
                    window: RateWindow(usedPercent: 18, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-5h",
                    title: "Claude and GPT models Five Hour Limit",
                    window: RateWindow(usedPercent: 27, windowMinutes: 300, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude and GPT models Weekly Limit",
                    window: RateWindow(usedPercent: 36, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
            ],
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))

        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        await fixture.persist(reason: "antigravity-quota-summary-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .antigravity })
        #expect(entry.usageRows?.map(\.title) == [
            "Gemini Models Five Hour Limit",
            "Gemini Models Weekly Limit",
            "Claude and GPT models Five Hour Limit",
            "Claude and GPT models Weekly Limit",
        ])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [91, 82, 73, 64])
    }

    @Test
    func `widget snapshot hides untouched antigravity model families`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 1, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini 5-hour",
                    window: RateWindow(usedPercent: 1, windowMinutes: 300, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini weekly",
                    window: RateWindow(usedPercent: 4, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-5h",
                    title: "Claude/GPT 5-hour",
                    window: RateWindow(usedPercent: 0, windowMinutes: 300, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude/GPT weekly",
                    window: RateWindow(usedPercent: 0, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
            ],
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Google AI Pro"))

        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        await fixture.persist(reason: "antigravity-untouched-family-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .antigravity })
        #expect(entry.usageRows?.map(\.title) == [
            "Gemini 5-hour",
            "Gemini weekly",
        ])
    }

    @Test(arguments: [false, true])
    func `widget snapshot pairs named and unfamiliar antigravity family lanes`(unfamiliar: Bool) async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let family = unfamiliar ? "grok" : "3p"
        let label = unfamiliar ? "Grok" : "Third-party models"
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 1, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini 5-hour",
                    window: RateWindow(usedPercent: 1, windowMinutes: 300, resetsAt: nil, resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-\(family)-5h",
                    title: "\(label) 5-hour",
                    window: RateWindow(
                        usedPercent: unfamiliar ? 30 : 27,
                        windowMinutes: 300,
                        resetsAt: nil,
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-\(family)-weekly",
                    title: "\(label) weekly",
                    window: RateWindow(usedPercent: 0, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
            ],
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Google AI Pro"))

        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        await fixture.persist(reason: "antigravity-renamed-third-party-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .antigravity })
        // The reset weekly lane stays because its 5-hour sibling is active.
        #expect(entry.usageRows?.map(\.title) == [
            "Gemini 5-hour",
            "\(label) 5-hour",
            "\(label) weekly",
        ])
    }

    @Test
    func `widget snapshot labels antigravity compact fallback with model name`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let snapshot = UsageSnapshot.antigravityCompactFallbackFixture
        store._setSnapshotForTesting(snapshot, provider: .antigravity)

        await fixture.persist(reason: "antigravity-compact-fallback-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .antigravity })
        #expect(entry.primary == nil)
        #expect(entry.usageRows?.map(\.id) == ["antigravity-compact-fallback-MODEL_PLACEHOLDER_NEW"])
        #expect(entry.usageRows?.map(\.title) == ["Experimental Model"])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [36])
    }

    @Test
    func `widget snapshot excludes mimo balance from quota rows`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let snapshot = MiMoUsageSnapshot(
            balance: 25.51,
            currency: "USD",
            updatedAt: Date())
            .toUsageSnapshot()
        store._setSnapshotForTesting(snapshot, provider: .mimo)

        await fixture.persist(reason: "mimo-balance-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .mimo })
        #expect(entry.primary == nil)
        #expect(entry.secondary == nil)
        #expect(entry.usageRows?.isEmpty == true)
    }

    @Test
    func `widget snapshot keeps Claude local cost without quota data`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 4200,
                sessionCostUSD: 1.25,
                last30DaysTokens: 42000,
                last30DaysCostUSD: 12.50,
                daily: [],
                updatedAt: updatedAt),
            provider: .claude)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 30, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: updatedAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .codex)

        await fixture.persist(reason: "claude-local-cost-only-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(entry.updatedAt == updatedAt)
        #expect(entry.primary == nil)
        #expect(entry.secondary == nil)
        #expect(entry.usageRows?.isEmpty == true)
        #expect(entry.tokenUsage?.sessionTokens == 4200)
        #expect(entry.tokenUsage?.last30DaysTokens == 42000)
    }

    @Test(arguments: ["read", "empty", "off"])
    func `widget keeps its cost until a launch has read the histories`(end: String) async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store
        let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 30, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: updatedAt),
            provider: .claude)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 4200,
                sessionCostUSD: 1.25,
                last30DaysTokens: 42000,
                last30DaysCostUSD: 12.50,
                daily: [],
                updatedAt: updatedAt),
            provider: .claude)
        await fixture.persist(reason: "before-launch")

        store.tokenSnapshotPublications = [:]
        store.launchHistories = .reading
        store.settings.costUsageEnabled = true
        await fixture.persist(reason: "launch")
        let atLaunch = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(atLaunch.tokenUsage?.sessionTokens == 4200)
        #expect(atLaunch.tokenUsage?.updatedAt == updatedAt)

        switch end {
        case "off": store.settings.costUsageEnabled = false
        case "empty": store.publishTokenSnapshot(nil, for: .claude)
        default: store.launchHistories = .read
        }
        await fixture.persist(reason: "no-history")
        let afterLaunch = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(afterLaunch.tokenUsage == nil)
    }

    @Test
    func `widget snapshot preserves prior Claude quota rows during token only refresh`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let quotaUpdatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let tokenUpdatedAt = quotaUpdatedAt.addingTimeInterval(60)
        let primary = RateWindow(
            usedPercent: 28,
            windowMinutes: 300,
            resetsAt: quotaUpdatedAt.addingTimeInterval(3600),
            resetDescription: nil)
        let secondary = RateWindow(
            usedPercent: 12,
            windowMinutes: 10080,
            resetsAt: quotaUpdatedAt.addingTimeInterval(86400),
            resetDescription: nil)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: primary,
                secondary: secondary,
                updatedAt: quotaUpdatedAt),
            provider: .claude)

        await fixture.persist(reason: "claude-pre-token-preserves-quota-test")

        let preTokenEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(preTokenEntry.updatedAt == quotaUpdatedAt)
        #expect(preTokenEntry.primary == primary)
        #expect(preTokenEntry.secondary == secondary)
        #expect(preTokenEntry.usageRows?.map(\.id) == ["primary", "secondary"])
        #expect(preTokenEntry.tokenUsage == nil)
        let quotaOwnerKey = try #require(preTokenEntry.quotaOwnerKey)

        store.snapshots.removeValue(forKey: .claude)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 4300,
                sessionCostUSD: 1.50,
                last30DaysTokens: 43000,
                last30DaysCostUSD: 13.50,
                daily: [],
                updatedAt: tokenUpdatedAt),
            provider: .claude)
        await fixture.persist(reason: "claude-token-only-preserves-quota-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(entry.updatedAt == quotaUpdatedAt)
        #expect(entry.primary == primary)
        #expect(entry.secondary == secondary)
        #expect(entry.usageRows?.map(\.id) == ["primary", "secondary"])
        #expect(entry.usageRows?.compactMap(\.percentLeft) == [72, 88])
        #expect(entry.tokenUsage?.updatedAt == tokenUpdatedAt)
        #expect(entry.tokenUsage?.sessionTokens == 4300)

        store.lastQueuedWidgetSnapshot = WidgetSnapshot(
            entries: [
                WidgetSnapshot.ProviderEntry(
                    provider: .claude,
                    updatedAt: quotaUpdatedAt,
                    primary: primary,
                    secondary: secondary,
                    tertiary: nil,
                    usageRows: [
                        WidgetSnapshot.WidgetUsageRowSnapshot(
                            id: "primary",
                            title: "Session",
                            percentLeft: 72),
                        WidgetSnapshot.WidgetUsageRowSnapshot(
                            id: "secondary",
                            title: "Weekly",
                            percentLeft: 88),
                    ],
                    creditsRemaining: nil,
                    codeReviewRemainingPercent: nil,
                    tokenUsage: nil,
                    dailyUsage: [],
                    quotaOwnerKey: quotaOwnerKey),
            ],
            enabledProviders: [.claude],
            generatedAt: quotaUpdatedAt)
        store.widgetUsagePreservationBlockedProviders.insert(.claude)

        await fixture.persist(reason: "claude-token-only-credential-change-test")

        let blockedEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(blockedEntry.updatedAt == tokenUpdatedAt)
        #expect(blockedEntry.primary == nil)
        #expect(blockedEntry.secondary == nil)
        #expect(blockedEntry.usageRows?.isEmpty == true)

        let placeholder = RateWindow(
            usedPercent: 0,
            windowMinutes: 300,
            resetsAt: nil,
            resetDescription: nil,
            isSyntheticPlaceholder: true)
        store.widgetUsagePreservationBlockedProviders.remove(.claude)
        store.lastQueuedWidgetSnapshot = WidgetSnapshot(
            entries: [
                WidgetSnapshot.ProviderEntry(
                    provider: .claude,
                    updatedAt: quotaUpdatedAt,
                    primary: placeholder,
                    secondary: nil,
                    tertiary: nil,
                    usageRows: [
                        WidgetSnapshot.WidgetUsageRowSnapshot(
                            id: "primary",
                            title: "Session",
                            percentLeft: 100),
                    ],
                    creditsRemaining: nil,
                    codeReviewRemainingPercent: nil,
                    tokenUsage: nil,
                    dailyUsage: [],
                    quotaOwnerKey: quotaOwnerKey),
            ],
            enabledProviders: [.claude],
            generatedAt: quotaUpdatedAt)

        await fixture.persist(reason: "claude-token-only-drops-placeholder-test")

        let filteredEntry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(filteredEntry.updatedAt == tokenUpdatedAt)
        #expect(filteredEntry.primary == nil)
        #expect(filteredEntry.usageRows?.isEmpty == true)
    }

    @Test
    func `widget snapshot uses Claude enterprise spend limit instead of placeholder quota`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 0,
                    windowMinutes: 300,
                    resetsAt: nil,
                    resetDescription: nil,
                    isSyntheticPlaceholder: true),
                secondary: nil,
                providerCost: ProviderCostSnapshot(
                    used: 25545.63,
                    limit: 30000,
                    currencyCode: "USD",
                    period: "Monthly cap",
                    updatedAt: updatedAt),
                updatedAt: updatedAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .claude)

        await fixture.persist(reason: "claude-enterprise-spend-limit-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        let row = try #require(entry.usageRows?.first)
        #expect(entry.usageRows?.count == 1)
        #expect(row.id == "extraUsage")
        #expect(row.title == "Monthly cap")
        #expect(abs((row.percentLeft ?? 0) - 14.8479) < 0.0001)
        #expect(row.window?.isSyntheticPlaceholder == false)
    }
}

@MainActor
struct UsageStoreWidgetSnapshotVisibilityTests {
    @Test(arguments: [true, false])
    func `widget snapshot respects extra usage visibility for Devin`(_ showsExtraUsage: Bool) async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store
        let settings = store.settings
        settings.showOptionalCreditsAndExtraUsage = showsExtraUsage
        let updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                providerCost: ProviderCostSnapshot(
                    used: 48,
                    limit: 0,
                    currencyCode: "USD",
                    period: "Extra usage balance",
                    updatedAt: updatedAt),
                updatedAt: updatedAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .devin,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .devin)

        await fixture.persist(reason: "devin-extra-usage-visibility-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .devin })
        #expect((entry.providerCost != nil) == showsExtraUsage)
    }

    @Test
    func `widget snapshot carries token usage age separately from entry freshness`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        let entryUpdatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let tokenUpdatedAt = entryUpdatedAt.addingTimeInterval(-45 * 60)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 30, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: entryUpdatedAt,
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .claude)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 4200,
                sessionCostUSD: 1.25,
                last30DaysTokens: 42000,
                last30DaysCostUSD: 12.50,
                daily: [],
                updatedAt: tokenUpdatedAt),
            provider: .claude)

        await fixture.persist(reason: "token-usage-age-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .claude })
        #expect(entry.updatedAt == entryUpdatedAt)
        #expect(entry.tokenUsage?.updatedAt == tokenUpdatedAt)
        #expect(entry.tokenUsage?.isStale(comparedTo: entry.updatedAt) == true)
    }

    @Test
    func `widget snapshot labels legacy Cursor request quota as Requests`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        try store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 40, windowMinutes: 43200, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                tertiary: nil,
                details: [ProviderDetailSection(rows: [
                    ProviderDetailSection.Row(label: "Request quota", value: "200 / 500"),
                ])],
                updatedAt: Date()),
            provider: .cursor)

        await fixture.persist(reason: "cursor-requests-label-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .cursor })
        #expect(entry.usageRows?.map(\.id) == ["primary"])
        #expect(entry.usageRows?.map(\.title) == ["Requests"])
    }

    @Test
    func `widget snapshot keeps Cursor Total label for token based plans`() async throws {
        let fixture = WidgetSnapshotFixture()
        let store = fixture.store

        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 10, windowMinutes: 43200, resetsAt: nil, resetDescription: nil),
                secondary: RateWindow(usedPercent: 20, windowMinutes: 43200, resetsAt: nil, resetDescription: nil),
                tertiary: RateWindow(usedPercent: 0, windowMinutes: 43200, resetsAt: nil, resetDescription: nil),
                updatedAt: Date()),
            provider: .cursor)

        await fixture.persist(reason: "cursor-total-label-test")

        let entry = try #require(fixture.snapshots.last?.entries.first { $0.provider == .cursor })
        #expect(entry.usageRows?.map(\.title) == ["Total", "Cursor", "Third Party"])
    }
}

@MainActor
final class WidgetSnapshotFixture {
    let store: UsageStore
    private(set) var snapshots: [WidgetSnapshot] = []

    init(config: CodexBarConfig? = nil) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = testSettingsStore(
            suiteName: "UsageStoreWidgetSnapshotTests",
            userDefaults: InMemoryUserDefaults(),
            config: config)
        settings.statusChecksEnabled = false
        self.store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(homeDirectory: root.path, fileExists: { _ in false }),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:],
            widgetSnapshotURL: root.appendingPathComponent("widget.json"))
        self.store._test_widgetSnapshotSaveOverride = { [weak self] in self?.snapshots.append($0) }
    }

    func persist(reason: String) async {
        self.store.persistWidgetSnapshot(reason: reason)
        await self.store.widgetSnapshotPersistTask?.value
    }
}
