import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import CodexBar
@testable import CodexBarCore

/// Developer tool, skipped by default: renders the stacked (before) and compact
/// (after) claude-swap multi-account menu layouts to PNGs for documentation.
///
/// Run with:
///   CODEXBAR_SCREENSHOT_DIR=docs/screenshots swift test --filter MenuLayoutScreenshotRenderTests
@MainActor
final class MenuLayoutScreenshotRenderTests: XCTestCase {
    private static let width: CGFloat = 320
    private static let now = Date(timeIntervalSince1970: 1_782_000_000)

    func test_renderCatalanLocalizationProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_CATALAN_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_CATALAN_SCREENSHOT_DIR to render the Catalan localization proof.")
        }
        XCTAssertTrue(SettingsStore.isRunningTests)
        guard SettingsStore.isRunningTests else { return }
        let previousOverride = KeychainAccessGate.currentOverrideForTesting
        defer {
            if let previousOverride {
                KeychainAccessGate.isDisabled = previousOverride
            } else {
                KeychainAccessGate.resetOverrideForTesting()
            }
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("catalan-proof-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try CodexCredentialFileAccess.withFixtureScope(.init()) {
            try OpenAIDashboardCacheStore.$cacheURLOverride.withValue(root.appendingPathComponent("dashboard.json")) {
                try CodexBarLocalizationOverride.$appLanguage.withValue("ca") {
                    let settings = testSettingsStore(
                        suiteName: "MenuLayoutScreenshotRenderTests-catalan",
                        config: testConfigWithAllProvidersDisabled(),
                        prepareDefaults: { defaults in
                            defaults.set(AppGroupSupport.migrationVersion, forKey: AppGroupSupport.migrationVersionKey)
                            defaults.set(true, forKey: "debugDisableKeychainAccess")
                        })
                    let state = CloudSyncState()
                    state.availability = .noICloudAccount
                    let store = UsageStore(
                        fetcher: UsageFetcher(environment: [:]),
                        browserDetection: BrowserDetection(
                            homeDirectory: root.path,
                            fileExists: { _ in false },
                            directoryContents: { _ in nil }),
                        settings: settings,
                        historicalUsageHistoryStore: HistoricalUsageHistoryStore(
                            fileURL: root.appendingPathComponent("history.json")),
                        planUtilizationHistoryStore: PlanUtilizationHistoryStore(
                            directoryURL: root.appendingPathComponent("plan-history")),
                        startupBehavior: .testing,
                        environmentBase: [:],
                        widgetSnapshotURL: root.appendingPathComponent("widget.json"))
                    let fixture = try CursorOverviewProofFixture.make()
                    let group = try XCTUnwrap(fixture.model.groups.first)
                    // Render production views, with no engine, providers, hooks, or credential access running.
                    // Offscreen Forms do not expose their children through the accessibility traversal.
                    let views: [(String, AnyView, [String])] = [
                        ("sidebar", AnyView(SettingsSidebarView(
                            settings: settings, store: store, selection: .constant(.plugins))
                            .frame(width: SettingsPane.sidebarMinWidth, height: 620)), []),
                        ("icloud", AnyView(ICloudSyncPane(settings: settings, state: state)
                                .frame(width: 560, height: 600)), []),
                        ("hooks", AnyView(HooksPane(settings: settings)
                                .frame(width: 560, height: 350)), []),
                        ("layout", AnyView(MenuBarLayoutEditor(settings: settings, store: store)
                                .frame(width: 560).padding(16)), ["menu_bar_layout_drag_remove"]),
                        ("spend", AnyView(SpendDashboardCurrencySection(group: group, requestedDays: 30)
                                .padding(24).frame(width: 680)), ["Input", "Cache write", "List-price equivalent"]),
                    ]
                    for dark in [false, true] {
                        for (name, content, keys) in views {
                            let view = AnyView(content
                                .environment(\.locale, Locale(identifier: "ca_ES"))
                                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                                .environment(\.colorScheme, dark ? .dark : .light)
                                .environment(\.displayScale, 2)
                                .environment(\.accessibilityEnabled, true)
                                .background(Color(nsColor: .windowBackgroundColor)))
                            let hosting = NSHostingView(rootView: view)
                            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                            let stem = "catalan-\(name)-\(dark ? "dark" : "light")"
                            let data = name == "sidebar"
                                ? Self.pngDataWithWindow(hosting: hosting)
                                : Self.pngData(hosting: hosting)
                            let png = try XCTUnwrap(data)
                            XCTAssertFalse(png.isEmpty)
                            try png.write(to: directory.appendingPathComponent("\(stem).png"))
                            let accessibility = Self.accessibilityText(hosting)
                            try accessibility.write(
                                to: directory.appendingPathComponent("\(stem)-accessibility.txt"),
                                atomically: true,
                                encoding: .utf8)
                            for key in keys {
                                XCTAssertTrue(accessibility.contains(L(key)), "\(stem): missing \(key)")
                            }
                        }
                    }
                    XCTAssertTrue(store.snapshots.isEmpty)
                    XCTAssertFalse(settings.iCloudSyncEnabled)
                    XCTAssertFalse(settings.hooksEnabled)
                }
            }
        }
    }

    func test_renderCursorOverviewCoverageProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_CURSOR_OVERVIEW_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_CURSOR_OVERVIEW_SCREENSHOT_DIR to render the Cursor Overview proof.")
        }
        // This override changes assertions only; the fixture and production renderer are identical.
        let expectedDays = ProcessInfo.processInfo.environment["CODEXBAR_CURSOR_OVERVIEW_EXPECTED_DAYS"] ?? "30"
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let fixture = try CursorOverviewProofFixture.make()
            XCTAssertEqual(fixture.model.groups.count, 1)
            XCTAssertEqual(fixture.model.groups.first?.coveredDayCount, 30)
            XCTAssertEqual(fixture.model.groups.first?.totalCost, 12)
            XCTAssertEqual(fixture.model.groups.first?.totalTokens, 1000)
            XCTAssertEqual(fixture.counts.total, 2)
            XCTAssertEqual(fixture.counts.cost, 1)
            XCTAssertEqual(fixture.counts.tokens, 1)
            XCTAssertTrue(fixture.summary.isPartial)
            try CursorOverviewProofFixture.eventJSON.write(
                to: directory.appendingPathComponent("input.json"), atomically: true, encoding: .utf8)
            for dark in [false, true] {
                let view = AnyView(OverviewSpendSummaryCardView(summary: fixture.summary, days: 30, width: 310)
                    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.displayScale, 2)
                    .environment(\.accessibilityEnabled, true)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let name = "cursor-overview-\(dark ? "dark" : "light")"
                let png = try XCTUnwrap(Self.pngData(hosting: hosting))
                XCTAssertEqual(hosting.frame.width, 310)
                XCTAssertFalse(png.isEmpty)
                try png.write(to: directory.appendingPathComponent("\(name).png"))
                let accessibility = Self.accessibilityText(hosting)
                try accessibility.write(
                    to: directory.appendingPathComponent("\(name)-accessibility.txt"),
                    atomically: true,
                    encoding: .utf8)
                for text in [
                    "Coverage: \(expectedDays) / 30", "~$12.00", "1 of 2 subscriptions have spend", "~1K tokens",
                    "Priced 1 · Unpriced 0 · Unmetered 0 · Estimated 0", "List-price equivalent",
                ] {
                    XCTAssertTrue(accessibility.contains(text), accessibility)
                }
            }
        }
    }

    func test_renderOpenRouterLimitClarityProof() async throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_OPENROUTER_CLARITY_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_OPENROUTER_CLARITY_SCREENSHOT_DIR to render the OpenRouter proof.")
        }
        let snapshot = try await OpenRouterLimitTestSupport.snapshot()
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for language in ["en", "de"] {
            try CodexBarLocalizationOverride.$appLanguage.withValue(language) {
                for showUsed in [false, true] {
                    let model = try OpenRouterLimitTestSupport.model(snapshot, showUsed: showUsed)
                    for dark in [false, true] {
                        for sectioned in [false, true] {
                            let content = sectioned
                                ? AnyView(UsageMenuCardHeaderAndUsageSectionView(
                                    model: model,
                                    layoutModel: model,
                                    bottomPadding: UsageMenuCardLayout.sectionBottomPadding,
                                    width: 310))
                                : AnyView(UsageMenuCardView(model: model, width: 310))
                            let view = AnyView(content
                                .environment(\.locale, Locale(identifier: language == "en" ? "en_US_POSIX" : "de_DE"))
                                .environment(\.colorScheme, dark ? .dark : .light)
                                .environment(\.displayScale, 2)
                                .environment(\.accessibilityEnabled, true)
                                .background(Color(nsColor: .windowBackgroundColor)))
                            let hosting = NSHostingView(rootView: view)
                            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                            let name = "openrouter-\(language)-\(dark ? "dark" : "light")"
                                + "-\(sectioned ? "sectioned" : "card")-\(showUsed ? "used" : "remaining")"
                            let png = try XCTUnwrap(Self.pngData(hosting: hosting))
                            XCTAssertEqual(hosting.frame.width, 310)
                            try png.write(to: directory.appendingPathComponent("\(name).png"))
                            // Inspect hosted accessibility children independently of pixels and model text.
                            let accessibility = Self.accessibilityText(hosting)
                            try accessibility.write(
                                to: directory.appendingPathComponent("\(name)-accessibility.txt"),
                                atomically: true,
                                encoding: .utf8)
                            XCTAssertTrue(accessibility.contains("$1.90"), accessibility)
                            XCTAssertTrue(accessibility.contains("$30.00"), accessibility)
                            XCTAssertTrue(accessibility.contains(L("API key limit")), accessibility)
                            XCTAssertTrue(accessibility.contains(L(showUsed ? "Usage used" : "Usage remaining")))
                            XCTAssertTrue(accessibility.contains(L("%d percent", showUsed ? 0 : 100)))
                            XCTAssertTrue(accessibility.contains(L("Spending cap, not balance")), accessibility)
                        }
                    }
                }
            }
        }
    }

    static func accessibilityText(_ element: Any, depth: Int = 0) -> String {
        guard depth < 30, let accessible = element as? NSObject else { return "" }
        // SwiftUI nodes implement these public selectors without adopting the full NSAccessibility protocol.
        let fields = [
            #selector(NSAccessibilityProtocol.accessibilityRole),
            #selector(NSAccessibilityProtocol.accessibilityLabel),
            #selector(NSAccessibilityProtocol.accessibilityValue),
            #selector(NSAccessibilityProtocol.accessibilityValueDescription),
            #selector(NSAccessibilityProtocol.accessibilityHelp),
        ].compactMap { selector in
            self.accessibilityProperty(accessible, selector: selector).map { String(describing: $0) }
        }.joined(separator: " | ")
        let children = self.accessibilityProperty(
            accessible, selector: #selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any] ?? []
        return ([fields] + children.map {
            self.accessibilityText($0, depth: depth + 1)
        }).joined(separator: "\n")
    }

    private static func accessibilityProperty(_ element: NSObject, selector: Selector) -> Any? {
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }

    func test_renderLayoutOverrideDisclosureProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_LAYOUT_OVERRIDE_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_LAYOUT_OVERRIDE_SCREENSHOT_DIR to render the layout override proof.")
        }
        XCTAssertTrue(SettingsStore.isRunningTests)
        guard SettingsStore.isRunningTests else { return }
        XCTAssertTrue(CodexCredentialFileAccess.isTestContext)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("layout-override-proof-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // This XCTest needs no credential files; keep authorization empty and the dashboard cache temporary.
        try CodexCredentialFileAccess.withFixtureScope(.init()) {
            try OpenAIDashboardCacheStore.$cacheURLOverride.withValue(root.appendingPathComponent("dashboard.json")) {
                try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
                    let order: [UsageProvider] = [.claude, .cursor]
                    let config =
                        CodexBarConfig(providers: (order + UsageProvider.allCases.filter { !order.contains($0) })
                            .map { ProviderConfig(id: $0.instanceID, enabled: order.contains($0)) })
                    let settings = testSettingsStore(
                        suiteName: "MenuLayoutScreenshotRenderTests-overrides",
                        userDefaults: InMemoryUserDefaults(),
                        config: config,
                        prepareDefaults: { defaults in
                            defaults.set(AppGroupSupport.migrationVersion, forKey: AppGroupSupport.migrationVersionKey)
                            defaults.set(true, forKey: "debugDisableKeychainAccess")
                        })
                    settings.menuBarIconStyle = .iconAndPercent
                    let global = MenuBarLayout(lines: [[.providerName, .space, .percent(window: .session)]])
                    let override = MenuBarLayout(lines: [[.percent(window: .weekly)]])
                    settings.setMenuBarLayout(global, for: nil)
                    settings.setMenuBarLayout(override, for: .claude)
                    let browserDetection = BrowserDetection(
                        homeDirectory: root.path,
                        fileExists: { _ in false },
                        directoryContents: { _ in nil })
                    let store = UsageStore(
                        fetcher: UsageFetcher(environment: [:]),
                        browserDetection: browserDetection,
                        settings: settings,
                        historicalUsageHistoryStore: HistoricalUsageHistoryStore(
                            fileURL: root.appendingPathComponent("history.json")),
                        planUtilizationHistoryStore: PlanUtilizationHistoryStore(
                            directoryURL: root.appendingPathComponent("plan-history")),
                        startupBehavior: .testing,
                        environmentBase: [:],
                        widgetSnapshotURL: root.appendingPathComponent("widget.json"))
                    XCTAssertEqual(store.enabledFirstPartyProvidersForDisplay(), order)
                    XCTAssertTrue(store.snapshots.isEmpty)
                    XCTAssertEqual(settings.menuBarLayoutForGlobalEditing(representativeProvider: .claude), global)
                    XCTAssertEqual(settings.menuBarLayout(for: .claude), override)

                    let directory = URL(fileURLWithPath: dir, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    for dark in [false, true] {
                        let view = AnyView(VStack(alignment: .leading, spacing: 12) {
                            MenuBarLayoutEditor(settings: settings, store: store)
                            SettingsSectionFooter(L("menu_bar_layout_footer"))
                        }
                        .frame(width: 560)
                        .padding(16)
                        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.accessibilityEnabled, true)
                        .background(Color(nsColor: .windowBackgroundColor)))
                        let hosting = NSHostingView(rootView: view)
                        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        let data = try XCTUnwrap(Self.pngData(hosting: hosting))
                        XCTAssertTrue(Self.accessibilityText(hosting).contains(L("menu_bar_layout_footer")))
                        let appearance = dark ? "dark" : "light"
                        try data.write(to: directory.appendingPathComponent("layout-override-\(appearance).png"))
                    }
                    XCTAssertEqual(settings.menuBarLayoutOverrides, [.claude: override])
                    XCTAssertEqual(settings.menuBarLayout, global)
                }
            }
        }
    }

    func test_renderClaudeExtraUsageFillProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_CLAUDE_EXTRA_USAGE_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_CLAUDE_EXTRA_USAGE_SCREENSHOT_DIR to render the Claude Extra Usage proof.")
        }

        let metadata = try XCTUnwrap(ProviderDefaults.metadata[.claude])
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: 25,
                limit: 100,
                currencyCode: "USD",
                period: "Monthly",
                updatedAt: Self.now),
            updatedAt: Self.now)
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for showUsed in [true, false] {
            let model = UsageMenuCardView.Model.make(.init(
                provider: .claude,
                metadata: metadata,
                snapshot: snapshot,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: nil,
                tokenError: nil,
                account: AccountInfo(email: nil, plan: nil),
                isRefreshing: false,
                lastError: nil,
                usageBarsShowUsed: showUsed,
                resetTimeDisplayStyle: .countdown,
                tokenCostUsageEnabled: false,
                showOptionalCreditsAndExtraUsage: true,
                hidePersonalInfo: true,
                usesLiveSubtitle: false,
                preferredCurrencyCode: "USD",
                now: Self.now))
            let view = AnyView(UsageMenuCardExtraUsageSectionView(
                model: model,
                topPadding: 12,
                bottomPadding: 12,
                width: Self.width)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, .dark)
                .background(Color(nsColor: .windowBackgroundColor)))
            let mode = showUsed ? "used" : "remaining"
            let png = try XCTUnwrap(Self.pngData(for: view), "Claude Extra Usage \(mode) render failed")
            let url = directory.appendingPathComponent("claude-extra-usage-\(mode).png")
            try png.write(to: url, options: .atomic)
            print("Wrote \(url.path)")
        }
    }

    func test_renderAntigravitySemanticLayoutProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_ANTIGRAVITY_LAYOUT_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_ANTIGRAVITY_LAYOUT_SCREENSHOT_DIR to render the Antigravity layout proof.")
        }

        let json = antigravityQuotaSummaryJSON(
            geminiSession: 0.86,
            geminiWeekly: 0.55,
            claudeSession: 1,
            claudeWeekly: 1)
        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
        let windows = MenuBarLayoutSemanticWindowResolver.windows(provider: .antigravity, snapshot: snapshot)
        let data = MenuBarLayoutRenderData(
            provider: .antigravity,
            iconKey: "antigravity",
            providerName: nil,
            accountLabel: nil,
            laneLabels: MenuBarLayoutLaneLabels(provider: .antigravity, snapshot: snapshot),
            primary: MenuBarLayoutRenderWindow(snapshot.primary),
            secondary: MenuBarLayoutRenderWindow(snapshot.secondary),
            tertiary: MenuBarLayoutRenderWindow(snapshot.tertiary),
            session: MenuBarLayoutRenderWindow(windows.session),
            weekly: MenuBarLayoutRenderWindow(windows.weekly),
            scopedWeekly: nil,
            scopedWeeklyTitle: nil,
            automatic: nil,
            automaticText: nil,
            sessionPace: nil,
            weeklyPace: nil,
            automaticPace: nil,
            runsOut: nil,
            balance: nil,
            costToday: nil,
            cost30d: nil,
            metrics: .unavailable)
        let rendered = MenuBarLayoutRenderer().render(
            layout: MenuBarLayout(lines: [[.percent(window: .session), .separatorDot, .percent(window: .weekly)]]),
            data: data,
            icon: nil,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: false,
                conditionals: [],
                appearanceName: "antigravity-proof",
                isDebugApp: false,
                now: Self.now))
        let view = AnyView(VStack(alignment: .leading, spacing: 12) {
            Text("Antigravity · synthetic quota data")
                .font(.headline)
            Text("Remaining quota · session / weekly")
                .font(.caption)
                .foregroundStyle(.secondary)
            MenuBarLayoutPreviewText(rendered: rendered)
                .frame(height: 30)
        }
        .padding(16)
        .frame(width: Self.width)
        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
        .environment(\.colorScheme, .dark)
        .background(Color(nsColor: .windowBackgroundColor)))

        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try XCTUnwrap(Self.pngData(for: view), "Antigravity layout proof render failed")
        let url = directory.appendingPathComponent("antigravity-semantic-layout.png")
        try png.write(to: url, options: .atomic)
        print("Rendered: \(rendered.attributedTitle.string); accessibility: \(rendered.accessibilityLabel)")
        print("Wrote \(url.path)")
    }

    func test_renderMultiAccountLayoutScreenshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_SCREENSHOT_DIR to render menu layout screenshots.")
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let accounts = Self.screenshotAccounts()
        let before = AnyView(Self.stackedPreview(accounts: accounts))
        let after = AnyView(Self.compactPreview(accounts: accounts))
        for (name, view) in [
            ("claude-multi-account-stacked-before", before),
            ("claude-multi-account-compact-after", after),
        ] {
            let data = try XCTUnwrap(Self.pngData(for: view), "render failed for \(name)")
            let url = directory.appendingPathComponent("\(name).png")
            try data.write(to: url, options: .atomic)
            print("Wrote \(url.path)")
        }
    }

    func test_renderCachedCostRefreshScreenshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_COST_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_COST_SCREENSHOT_DIR to render cached cost screenshots.")
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for isRefreshing in [false, true] {
            let tokenUsage = UsageMenuCardView.Model.TokenUsageSection(
                isRefreshing: isRefreshing,
                sessionLine: "Today: $1.24 · 18.4K tokens",
                monthLine: "Last 30 days: $38.62 · 612K tokens",
                hintLine: "Costs are estimated from local usage.",
                errorLine: nil,
                errorCopyText: nil)
            let view = AnyView(UsageMenuCardView(
                model: Self.costModel(tokenUsage: tokenUsage),
                width: Self.width))
            let suffix = isRefreshing ? "refreshing" : "idle"
            let data = try XCTUnwrap(Self.pngData(for: view), "render failed for cached cost \(suffix)")
            let url = directory.appendingPathComponent("usage-spend-cached-menu-\(suffix).png")
            try data.write(to: url, options: .atomic)
            print("Wrote \(url.path)")
        }
    }

    func test_renderDeepSeekMenuBarLayoutProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_DEEPSEEK_LAYOUT_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_DEEPSEEK_LAYOUT_SCREENSHOT_DIR to render the DeepSeek layout proof.")
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let settings = testSettingsStore(suiteName: "MenuLayoutScreenshotRenderTests-deepseek")
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = UsageProvider.deepseek.instanceID
        if let metadata = ProviderRegistry.shared.metadata[.deepseek] {
            settings.setProviderEnabled(provider: .deepseek, metadata: metadata, enabled: true)
        }
        let layout = MenuBarLayout(lines: [[.resetCountdown, .separatorDot, .resetAbsolute]])
        settings.setMenuBarLayout(layout, for: nil)
        let fetcher = UsageFetcher()
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        defer { controller.releaseStatusItemsForTesting() }
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 0,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: "¥2.23 (Paid: ¥2.23 / Granted: ¥0.00)"),
            secondary: nil,
            updatedAt: Self.now)
        store._setSnapshotForTesting(snapshot, provider: .deepseek)
        store._setErrorForTesting(nil, provider: .deepseek)

        let statusData = controller.menuBarLayoutRenderData(
            provider: .deepseek,
            snapshot: snapshot,
            warningFlash: false,
            now: Self.now)
        let statusRendered = MenuBarLayoutRenderer().render(
            layout: layout,
            data: statusData,
            icon: nil,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: true,
                conditionals: [],
                appearanceName: "proof",
                isDebugApp: false,
                now: Self.now))
        let view = AnyView(VStack(alignment: .leading, spacing: 14) {
            Text("Synthetic DeepSeek custom layout")
                .font(.headline)
            Self.proofRow(title: "Live editor preview") {
                MenuBarLayoutPreview(
                    layout: layout,
                    provider: .deepseek,
                    settings: settings,
                    store: store)
            }
            Self.proofRow(title: "Saved menu-bar render") {
                MenuBarLayoutPreviewText(rendered: statusRendered)
            }
        }
        .padding(18)
        .frame(width: 390)
        .background(Color(nsColor: .windowBackgroundColor)))

        let data = try XCTUnwrap(Self.pngData(for: view), "DeepSeek layout proof render failed")
        let url = directory.appendingPathComponent("deepseek-custom-layout-preview-status-proof.png")
        try data.write(to: url, options: .atomic)
        print("Wrote \(url.path)")
    }

    func test_renderEarlyWeeklyPaceTokenProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_PACE_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_PACE_SCREENSHOT_DIR to render the early-window pace token proof.")
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let settings = testSettingsStore(suiteName: "MenuLayoutScreenshotRenderTests-pace")
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = UsageProvider.zai.instanceID
        if let metadata = ProviderRegistry.shared.metadata[.zai] {
            settings.setProviderEnabled(provider: .zai, metadata: metadata, enabled: true)
        }
        let fetcher = UsageFetcher()
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: testStatusBar())
        defer { controller.releaseStatusItemsForTesting() }
        let now = Self.now
        // Weekly window 4 hours in of 7 days (2.38% expected): inside the 1-3% band only the
        // weekly token opens early. The session window is 2 minutes in of 120 (1.67% expected)
        // and stays hidden on its 3% floor.
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 5,
                windowMinutes: 120,
                resetsAt: now.addingTimeInterval(118 * 60),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 5,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(7 * 24 * 60 * 60 - 4 * 60 * 60),
                resetDescription: nil),
            updatedAt: now)
        store._setSnapshotForTesting(snapshot, provider: .zai)
        store._setErrorForTesting(nil, provider: .zai)

        func renderedRow(window: PercentWindow) -> MenuBarLayoutRenderedTitle {
            let layout = MenuBarLayout(lines: [[
                .percent(window: window),
                .separatorDot,
                .pace(window: window),
            ]])
            let data = controller.menuBarLayoutRenderData(
                provider: .zai,
                snapshot: snapshot,
                warningFlash: false,
                now: now)
            return MenuBarLayoutRenderer().render(
                layout: layout,
                data: data,
                icon: nil,
                options: MenuBarLayoutRenderOptions(
                    size: .regular,
                    highContrast: false,
                    showUsed: true,
                    conditionals: [],
                    appearanceName: "proof",
                    isDebugApp: false,
                    now: now))
        }

        let view = AnyView(VStack(alignment: .leading, spacing: 14) {
            Text("Early weekly window pace tokens (synthetic snapshot)")
                .font(.headline)
            Self.proofRow(title: "Weekly token: pace visible (+3%, 1% floor)") {
                MenuBarLayoutPreviewText(rendered: renderedRow(window: .weekly))
            }
            Self.proofRow(title: "Session token: pace hidden (3% floor)") {
                MenuBarLayoutPreviewText(rendered: renderedRow(window: .session))
            }
            Self.proofRow(title: "Automatic token: pace hidden (3% floor)") {
                MenuBarLayoutPreviewText(rendered: renderedRow(window: .automatic))
            }
        }
        .padding(18)
        .frame(width: 430)
        .background(Color(nsColor: .windowBackgroundColor)))

        let data = try XCTUnwrap(Self.pngData(for: view), "early-window pace proof render failed")
        let url = directory.appendingPathComponent("early-weekly-pace-token-proof.png")
        try data.write(to: url, options: .atomic)
        print("Wrote \(url.path)")
    }

    // MARK: - Fixture

    private static func screenshotAccounts() -> [ProviderAccountUsageSnapshot] {
        let list = ClaudeSwapAccountList(
            activeAccountNumber: 1,
            accounts: [
                self.row(1, "alice@example.com", active: true, session: 4, weekly: 1, fable: 0),
                self.row(2, "work@example.com", session: 3, weekly: 0, fable: 0),
                self.row(3, "spare@example.com", session: 0, weekly: 0, fable: 0),
                self.row(4, "team@example.com", session: 0, weekly: 4, fable: 8),
                self.row(5, "burner@example.com", session: 0, weekly: 57, fable: 100),
                self.row(6, "backup@example.com", session: 0, weekly: 0, fable: 0),
            ])
        return ClaudeSwapAccountProjection.accountSnapshots(from: list, now: self.now)
    }

    private static func row(
        _ number: Int,
        _ email: String,
        active: Bool = false,
        session: Double,
        weekly: Double,
        fable: Double) -> ClaudeSwapAccountRow
    {
        ClaudeSwapAccountRow(
            number: number,
            email: email,
            isActive: active,
            usageStatus: .ok,
            fiveHour: ClaudeSwapUsageWindow(usedPercent: session, resetsAt: self.now.addingTimeInterval(4.75 * 3600)),
            sevenDay: ClaudeSwapUsageWindow(usedPercent: weekly, resetsAt: self.now.addingTimeInterval(6.9 * 3600)),
            scoped: [
                ClaudeSwapScopedUsageWindow(
                    name: "Fable",
                    usedPercent: fable,
                    resetsAt: self.now.addingTimeInterval(6.9 * 3600)),
            ])
    }

    private static func cardModel(for account: ProviderAccountUsageSnapshot) -> UsageMenuCardView.Model? {
        guard let metadata = ProviderDefaults.metadata[.claude] else { return nil }
        return UsageMenuCardView.Model.make(.init(
            provider: .claude,
            metadata: metadata,
            snapshot: account.snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: account.displayLabel, plan: nil),
            planOverride: .label(account.isActive ? L("Active") : L("Switch Account...")),
            isRefreshing: false,
            lastError: account.error,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: self.now))
    }

    private static func costModel(
        tokenUsage: UsageMenuCardView.Model.TokenUsageSection) -> UsageMenuCardView.Model
    {
        UsageMenuCardView.Model(
            provider: .codex,
            providerName: "Codex",
            email: "",
            subtitleText: "Updated now",
            subtitleStyle: .info,
            planText: nil,
            metrics: [],
            usageNotes: [],
            openAIAPIUsage: nil,
            inlineUsageDashboard: nil,
            creditsText: nil,
            creditsRemaining: nil,
            creditsProgressPercent: nil,
            creditsScaleText: nil,
            creditsHintText: nil,
            creditsHintCopyText: nil,
            providerCost: nil,
            tokenUsage: tokenUsage,
            placeholder: nil,
            progressColor: .blue)
    }

    // MARK: - Preview composition

    private static func stackedPreview(accounts: [ProviderAccountUsageSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.offset) { index, account in
                if let model = self.cardModel(for: account) {
                    UsageMenuCardView(model: model, width: self.width)
                    if index < accounts.count - 1 {
                        Divider().padding(.horizontal, 10)
                    }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private static func compactPreview(
        accounts: [ProviderAccountUsageSnapshot], healthyTailExpanded: Bool = false) -> some View
    {
        let plan = AccountMenuLayoutPlanner.plan(accounts: accounts, healthyTailExpanded: healthyTailExpanded)
        let accountsByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let progressColor = UsageMenuCardView.Model.progressColor(for: .claude)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(plan.rows.enumerated()), id: \.offset) { index, row in
                switch row {
                case let .card(accountID):
                    if let account = accountsByID[accountID], let model = self.cardModel(for: account) {
                        UsageMenuCardView(model: model, width: self.width)
                        if index < plan.rows.count - 1 {
                            Divider().padding(.horizontal, 10)
                        }
                    }
                case let .compact(compactRow):
                    MenuCardCompactAccountRowView(
                        model: MenuCardCompactAccountRowView.Model(
                            row: compactRow,
                            resetTimeDisplayStyle: .countdown,
                            now: Self.now),
                        progressColor: progressColor,
                        width: self.width)
                case let .collapsedHealthy(count):
                    MenuCardCollapsedAccountsRowView(count: count, width: self.width)
                case .collapseHealthy:
                    MenuCardCollapsedAccountsRowView(count: 0, width: self.width, isExpanded: true)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private static func proofRow(
        title: String,
        @ViewBuilder content: () -> some View)
        -> some View
    {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.background.opacity(0.75)))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(.separator.opacity(0.65), lineWidth: 1))
        }
    }

    // MARK: - Rendering

    private static func pngData(for view: AnyView) -> Data? {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        return self.pngData(hosting: hosting)
    }

    private static func pngData(hosting: NSHostingView<AnyView>) -> Data? {
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return nil }
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        else { return nil }
        representation.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: representation) else { return nil }
        hosting.displayIgnoringOpacity(hosting.bounds, in: context)
        return representation.representation(using: .png, properties: [:])
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderClaudeUsageDetailProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_CLAUDE_DETAIL_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_CLAUDE_DETAIL_SCREENSHOT_DIR to render the Claude detail proof.")
        }
        let expected = ProcessInfo.processInfo.environment["CODEXBAR_CLAUDE_DETAIL_EXPECTED_NOTE"]
            ?? "Limited usage detail"
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let snapshot = ClaudeUsageDetailTestSupport.snapshot()
            XCTAssertNil(snapshot.identity)
            let model = ClaudeUsageDetailTestSupport.model(
                snapshot: snapshot,
                lastError: "Could not refresh. Showing last-known usage captured 5 minutes ago.",
                sourceLabel: "auto")
            XCTAssertEqual(model.usageNotes, [expected])
            for dark in [false, true] {
                let view = AnyView(UsageMenuCardView(model: model, width: Self.width)
                    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.displayScale, 2)
                    .environment(\.accessibilityEnabled, true)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let name = "claude-detail-\(dark ? "dark" : "light")"
                let png = try XCTUnwrap(Self.pngData(hosting: hosting))
                try png.write(to: directory.appendingPathComponent("\(name).png"))
                let accessibility = Self.accessibilityText(hosting)
                XCTAssertTrue(accessibility.contains(expected), accessibility)
                XCTAssertTrue(accessibility.contains("last-known usage"), accessibility)
                try accessibility.write(
                    to: directory.appendingPathComponent("\(name)-accessibility.txt"),
                    atomically: true,
                    encoding: .utf8)
            }
        }
    }

    func test_renderOllamaMonthlyCompatibilityProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_OLLAMA_MONTHLY_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_OLLAMA_MONTHLY_SCREENSHOT_DIR to render the Ollama compatibility proof.")
        }
        UsageFormatter.setLocalizationProvider { $0 }
        defer { UsageFormatter.clearLocalizationProvider() }
        let now = Date(timeIntervalSince1970: 1_789_473_600)
        let html = """
        <h2><span>Included usage</span><span>pro</span
        ></h2>
        <div>
          <span>Monthly usage</span><span>$7.50 of $60 used</span>
          <div style="width: 12.5%;"></div>
          <div data-time="2026-09-30T15:14:29Z">Resets in 2 weeks.</div>
        </div>
        """
        var snapshot: UsageSnapshot?
        var failure: String?
        do {
            snapshot = try OllamaUsageParser.parse(html: html, now: now).toUsageSnapshot()
        } catch {
            failure = OllamaUIErrorMapper.userFacingMessage(error.localizedDescription)
        }
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .ollama,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.ollama]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: failure,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: true,
            paceVisible: false,
            usesLiveSubtitle: false,
            now: now))
        // Only the assertions change for a baseline capture; input and production rendering stay identical.
        let expectsMissing = ProcessInfo.processInfo.environment["CODEXBAR_OLLAMA_MONTHLY_EXPECT_MISSING"] == "1"
        if expectsMissing {
            XCTAssertNil(snapshot)
            XCTAssertTrue(failure?.contains("Missing Ollama usage data") == true)
            XCTAssertTrue(model.metrics.isEmpty)
        } else {
            XCTAssertNil(failure)
            XCTAssertEqual(snapshot?.primary?.usedPercent, 12.5)
            XCTAssertEqual(model.metrics.map(\.title), ["Monthly"])
            XCTAssertEqual(model.metrics.first?.percent, 12.5)
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = try AnyView(UsageMenuCardView(model: model, width: Self.width)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.timeZone, XCTUnwrap(TimeZone(secondsFromGMT: 0)))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.displayScale, 2)
                .environment(\.accessibilityEnabled, true)
                .background(Color(nsColor: .windowBackgroundColor)))
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let stem = "ollama-monthly-\(dark ? "dark" : "light")"
            let png = try XCTUnwrap(Self.pngData(hosting: hosting))
            try png.write(to: directory.appendingPathComponent("\(stem).png"))
            let accessibility = Self.accessibilityText(hosting)
            XCTAssertTrue(
                accessibility.contains(expectsMissing ? "Missing Ollama usage data" : "Monthly"),
                accessibility)
            try accessibility.write(
                to: directory.appendingPathComponent("\(stem)-accessibility.txt"),
                atomically: true,
                encoding: .utf8)
        }
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderSingularResetLabelProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_RESET_LABEL_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_RESET_LABEL_SCREENSHOT_DIR to render the reset label proof.")
        }
        UsageFormatter.setLocalizationProvider { $0 }
        defer { UsageFormatter.clearLocalizationProvider() }
        let expected = ProcessInfo.processInfo.environment["CODEXBAR_RESET_LABEL_EXPECTED"]
            ?? "Resets Jul 10 at 2:59am (Europe/Prague)"
        let metadata = try XCTUnwrap(ProviderDefaults.metadata[.claude])
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "claude-weekly-scoped-example",
                title: "Example Model only",
                window: RateWindow(
                    usedPercent: 68,
                    windowMinutes: 10080,
                    resetsAt: nil,
                    resetDescription: "Reset Jul 10 at 2:59am (Europe/Prague)"))],
            updatedAt: Self.now)
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for style in [ResetTimeDisplayStyle.countdown, .absolute] {
            let model = UsageMenuCardView.Model.make(.init(
                provider: .claude,
                metadata: metadata,
                snapshot: snapshot,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: nil,
                tokenError: nil,
                account: AccountInfo(email: nil, plan: nil),
                isRefreshing: false,
                lastError: nil,
                usageBarsShowUsed: true,
                resetTimeDisplayStyle: style,
                tokenCostUsageEnabled: false,
                showOptionalCreditsAndExtraUsage: false,
                hidePersonalInfo: true,
                paceVisible: false,
                usesLiveSubtitle: false,
                now: Self.now))
            XCTAssertEqual(model.metrics.count, 1)
            XCTAssertEqual(model.metrics.first?.resetText, expected)
            for dark in [false, true] {
                let view = AnyView(UsageMenuCardUsageSectionView(
                    model: model,
                    layoutModel: model,
                    showBottomDivider: false,
                    bottomPadding: 12,
                    width: Self.width)
                    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.accessibilityEnabled, true)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let stem = "reset-label-\(style.rawValue)-\(dark ? "dark" : "light")"
                let png = try XCTUnwrap(Self.pngData(hosting: hosting))
                try png.write(to: directory.appendingPathComponent("\(stem).png"))
                let accessibility = Self.accessibilityText(hosting)
                XCTAssertTrue(accessibility.contains(expected), accessibility)
                try accessibility.write(
                    to: directory.appendingPathComponent("\(stem)-accessibility.txt"),
                    atomically: true,
                    encoding: .utf8)
            }
        }
    }

    func test_ampTierPaceMatchesSharedPresentation() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-20T12:00:00Z"))
        for showUsed in [false, true] {
            for (remaining, expectedDetail, orbHours, orbDetail) in [
                (18, "15% in reserve", 450, "15% in deficit"),
                (10, "25% in deficit", 675, "15% in reserve"),
            ] {
                let output = """
                Amp Example Tier: agent usage $\(remaining) of $20 remaining, \
                orb usage \(orbHours)h of 750h a1.small orb hours remaining - \
                period 2026-09-13 to 2026-10-13, resets upon renewal in 22 days
                Individual credits: $11 remaining
                """
                let snapshot = try AmpUsageParser.parse(displayText: output, now: now).toUsageSnapshot()
                let model = try UsageMenuCardView.Model.make(.init(
                    provider: .amp,
                    metadata: XCTUnwrap(ProviderDefaults.metadata[.amp]),
                    snapshot: snapshot,
                    credits: nil,
                    creditsError: nil,
                    dashboardError: nil,
                    tokenSnapshot: nil,
                    tokenError: nil,
                    account: AccountInfo(email: nil, plan: nil),
                    isRefreshing: false,
                    lastError: nil,
                    usageBarsShowUsed: showUsed,
                    resetTimeDisplayStyle: .countdown,
                    tokenCostUsageEnabled: false,
                    showOptionalCreditsAndExtraUsage: true,
                    hidePersonalInfo: true,
                    paceVisible: true,
                    usesLiveSubtitle: false,
                    now: now))
                let agent = try XCTUnwrap(model.metrics.first)
                XCTAssertEqual(agent.title, "Agent usage")
                XCTAssertEqual(agent.detailLeftText, expectedDetail)
                XCTAssertEqual(agent.pacePercent, showUsed ? 25 : 75)
                XCTAssertEqual(agent.paceOnTop, remaining == 18)
                XCTAssertEqual(agent.percent, showUsed ? Double(20 - remaining) * 5 : Double(remaining) * 5)
                let orb = try XCTUnwrap(model.metrics.last)
                XCTAssertEqual(model.metrics.count, 2)
                XCTAssertEqual(orb.title, "Orb usage")
                XCTAssertEqual(orb.detailLeftText, orbDetail)
                XCTAssertEqual(orb.pacePercent, showUsed ? 25 : 75)
                XCTAssertEqual(orb.paceOnTop, orbHours == 675)
                XCTAssertEqual(orb.percent, showUsed ? (orbHours == 675 ? 10 : 40) : (orbHours == 675 ? 90 : 60))

                guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_AMP_SCREENSHOT_DIR"] else { continue }
                let directory = URL(fileURLWithPath: dir, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for dark in [false, true] {
                    let view = AnyView(UsageMenuCardView(model: model, width: Self.width)
                        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.displayScale, 2)
                        .background(Color(nsColor: .windowBackgroundColor)))
                    let hosting = NSHostingView(rootView: view)
                    hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let stem = "amp-\(remaining)-\(showUsed ? "used" : "left")-\(dark ? "dark" : "light")"
                    let png = try XCTUnwrap(Self.pngData(hosting: hosting))
                    try png.write(to: directory.appendingPathComponent("\(stem).png"))
                }
            }
        }
    }

    func test_ampAllowanceDisplayCleanup() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-16T12:00:00Z"))
        for (name, orbHours, expectedHours) in [
            ("sample", "732.8", "732h"), ("subhour", "0.75", "< 1h"), ("zero", "0", "0h"),
            ("agent-only", "", ""), ("legacy", "", ""),
        ] {
            let orbText = orbHours.isEmpty ? "" : "orb usage \(orbHours)h of 750h a1.small orb hours remaining"
            let tier = name == "legacy"
                ? "Amp Megawatt Subscription: 68% other usage and 97% orb usage remaining"
                : "Amp Megawatt Tier: agent usage $18.57 of $20 remaining, \(orbText)"
            let period = name == "legacy" ? "" : "period 2026-09-13 to 2026-10-13, "
            let output = """
            \(tier) - \(period)resets upon renewal in 27 days
            Individual credits: $20 remaining
            """
            let snapshot = try AmpUsageParser.parse(displayText: output, now: now).toUsageSnapshot()
            for showUsed in [false, true] {
                let model = try UsageMenuCardView.Model.make(.init(
                    provider: .amp,
                    metadata: XCTUnwrap(ProviderDefaults.metadata[.amp]),
                    snapshot: snapshot,
                    credits: nil,
                    creditsError: nil,
                    dashboardError: nil,
                    tokenSnapshot: nil,
                    tokenError: nil,
                    account: AccountInfo(email: nil, plan: nil),
                    isRefreshing: false,
                    lastError: nil,
                    usageBarsShowUsed: showUsed,
                    resetTimeDisplayStyle: .countdown,
                    tokenCostUsageEnabled: false,
                    showOptionalCreditsAndExtraUsage: true,
                    hidePersonalInfo: true,
                    paceVisible: true,
                    usesLiveSubtitle: false,
                    now: now))
                XCTAssertEqual(model.metrics.first?.title, name == "legacy" ? "Other usage" : "Agent usage")
                XCTAssertEqual(
                    model.providerDetails.map(\.title),
                    name == "legacy" ? ["Credits"] : ["Monthly allowances", "Credits"])
                XCTAssertEqual(model.providerDetails.last?.rows.first?.label, "Individual")
                XCTAssertEqual(model.providerDetails.last?.rows.first?.value, "$20.00")
                XCTAssertEqual(model.providerDetails.last?.rows.first?.secondaryValue, "For agent and orb usage")
                if !orbHours.isEmpty {
                    XCTAssertEqual(model.providerDetails.first?.rows.last?.value, expectedHours)
                }
                guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_AMP_SCREENSHOT_DIR"] else { continue }
                let directory = URL(fileURLWithPath: dir, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for dark in [false, true] {
                    let view = AnyView(UsageMenuCardView(model: model, width: Self.width)
                        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.displayScale, 2)
                        .background(Color(nsColor: .windowBackgroundColor)))
                    let hosting = NSHostingView(rootView: view)
                    hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let stem = "amp-\(name)-\(showUsed ? "used" : "left")-\(dark ? "dark" : "light")"
                    try XCTUnwrap(Self.pngData(hosting: hosting))
                        .write(to: directory.appendingPathComponent("\(stem).png"))
                }
            }
        }
    }

    func test_renderQuotaWindowCostScreenshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_QUOTA_WINDOW_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_QUOTA_WINDOW_SCREENSHOT_DIR to render quota-window cost screenshots.")
        }
        UsageFormatter.setLocalizationProvider { $0 }
        defer { UsageFormatter.clearLocalizationProvider() }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: 2026,
            month: 7,
            day: 15,
            hour: 12)))
        let resetAt = try XCTUnwrap(calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: 2026,
            month: 7,
            day: 18,
            hour: 15)))
        let tokenSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 1000,
            sessionCostUSD: 10,
            last30DaysTokens: 1400,
            last30DaysCostUSD: 14,
            historyDays: 30,
            historyCoverageIsEstablished: ProcessInfo.processInfo.environment["CODEXBAR_QUOTA_WINDOW_PARTIAL"] != "1",
            daily: [
                CostUsageDailyReport.Entry(
                    date: "2026-07-08",
                    inputTokens: 300,
                    outputTokens: 100,
                    totalTokens: 400,
                    costUSD: 4,
                    modelsUsed: ["gpt-5.4"],
                    modelBreakdowns: [
                        CostUsageDailyReport.ModelBreakdown(
                            modelName: "gpt-5.4",
                            costUSD: 4,
                            totalTokens: 400),
                    ]),
                CostUsageDailyReport.Entry(
                    date: "2026-07-13",
                    inputTokens: 800,
                    outputTokens: 200,
                    totalTokens: 1000,
                    costUSD: 10,
                    modelsUsed: ["gpt-5.4"],
                    modelBreakdowns: [
                        CostUsageDailyReport.ModelBreakdown(
                            modelName: "gpt-5.4",
                            costUSD: 10,
                            totalTokens: 1000),
                    ]),
            ],
            updatedAt: now)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 20,
                windowMinutes: 5 * 60,
                resetsAt: now.addingTimeInterval(4 * 3600),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 50,
                windowMinutes: CostUsageTokenSnapshot.quotaWeekMinutes,
                resetsAt: resetAt,
                resetDescription: nil),
            updatedAt: now)
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for provider in [UsageProvider.codex, .claude] {
            let metadata = try XCTUnwrap(ProviderDefaults.metadata[provider])
            let model = UsageMenuCardView.Model.make(.init(
                provider: provider,
                metadata: metadata,
                snapshot: snapshot,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: tokenSnapshot,
                tokenError: nil,
                account: AccountInfo(email: nil, plan: nil),
                isRefreshing: false,
                lastError: nil,
                usageBarsShowUsed: false,
                resetTimeDisplayStyle: .countdown,
                tokenCostUsageEnabled: true,
                showOptionalCreditsAndExtraUsage: true,
                hidePersonalInfo: true,
                costUsageBucketCalendar: calendar,
                now: now))
            XCTAssertEqual(
                model.inlineUsageDashboard?.quotaWindows.map(\.title),
                ["Current window", "Previous window"])
            for dark in [false, true] {
                let view = AnyView(UsageMenuCardView(model: model, width: Self.width)
                    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .background(Color(nsColor: .windowBackgroundColor)))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let stem = "quota-window-\(provider.rawValue)-\(dark ? "dark" : "light")"
                let png = try XCTUnwrap(Self.pngData(hosting: hosting), "render failed for \(stem)")
                try png.write(to: directory.appendingPathComponent("\(stem).png"), options: .atomic)
                print("Wrote \(directory.appendingPathComponent("\(stem).png").path)")
            }
        }
    }

    static func pngDataWithWindow(hosting: NSView) -> Data? {
        // Native List rows need a window to materialize, but it never needs to be ordered onscreen.
        let size = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = hosting.appearance
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        return representation.representation(using: .png, properties: [:])
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderMenuHoverHighlightProof() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_HOVER_PROOF_DIR"] else {
            throw XCTSkip("Set CODEXBAR_HOVER_PROOF_DIR to render synthetic menu card hover states.")
        }
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 22,
                windowMinutes: 300,
                resetsAt: Self.now.addingTimeInterval(7200),
                resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 38,
                windowMinutes: 10080,
                resetsAt: Self.now.addingTimeInterval(86400 * 3),
                resetDescription: nil),
            updatedAt: Self.now,
            identity: ProviderIdentitySnapshot(
                providerID: .codex, accountEmail: nil, accountOrganization: nil, loginMethod: "Pro"))
        let projection = CodexConsumerProjection.make(surface: .liveCard, context: .init(
            snapshot: snapshot,
            rawUsageError: nil,
            liveCredits: nil,
            rawCreditsError: nil,
            liveDashboard: nil,
            rawDashboardError: nil,
            dashboardAttachmentAuthorized: false,
            dashboardRequiresLogin: false,
            now: Self.now))
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .codex,
            metadata: XCTUnwrap(ProviderDefaults.metadata[.codex]),
            snapshot: snapshot,
            codexProjection: projection,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: true,
            paceVisible: false,
            usesLiveSubtitle: false,
            now: Self.now))
        XCTAssertEqual(model.metrics.map(\.title), ["Session", "Weekly"])
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for highlighted in [true, false] {
            let state = MenuCardHighlightState()
            state.isHighlighted = highlighted
            let card = MenuCardSectionContainerView(
                highlightState: state,
                showsSubmenuIndicator: true,
                submenuIndicatorAlignment: .topTrailing,
                submenuIndicatorTopPadding: 8,
                refreshMonitor: nil)
            {
                UsageMenuCardView(model: model, width: Self.width)
            }
            let hosting = NSHostingView(rootView: AnyView(card
                    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                    .environment(\.colorScheme, .light)
                    .environment(\.displayScale, 2)
                    .background(Color(nsColor: .windowBackgroundColor))))
            hosting.appearance = NSAppearance(named: .aqua)
            let png = try XCTUnwrap(Self.pngData(hosting: hosting))
            try png.write(to: directory.appendingPathComponent("hover-\(highlighted ? "on" : "off").png"))
        }
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderRememberedAccountRevealProof() throws {
        guard let dir = ProcessInfo.processInfo.environment["CODEXBAR_ACCOUNT_REVEAL_PROOF_DIR"] else {
            throw XCTSkip("Set CODEXBAR_ACCOUNT_REVEAL_PROOF_DIR for synthetic account reveal proof.")
        }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let accounts = (1...6).map { (slot: Int) -> ProviderAccountUsageSnapshot in
            let window = RateWindow(
                usedPercent: slot == 5 ? 95 : Double(slot),
                windowMinutes: 300,
                resetsAt: Self.now.addingTimeInterval(3600),
                resetDescription: nil)
            let snapshot = UsageSnapshot(primary: window, secondary: nil, updatedAt: Self.now)
            return ProviderAccountUsageSnapshot(
                id: ProviderAccountIdentity(source: "synthetic", opaqueID: String(slot)),
                provider: .claude,
                displayLabel: "Account \(slot)",
                isActive: slot == 1,
                canActivate: slot != 1,
                snapshot: snapshot,
                error: nil,
                sourceLabel: "synthetic")
        }
        var session = MenuSessionCoordinator<String>()
        session.toggleHealthyTail(for: .claude)
        session.beginTrackingSession("menu")
        session.endTrackingSession("menu")
        let reopened = session.expandedHealthyTailProviders.contains(.claude)
        XCTAssertTrue(reopened)
        session.toggleHealthyTail(for: .claude)
        let collapsed = session.expandedHealthyTailProviders.contains(.claude)
        XCTAssertFalse(collapsed)
        for (name, expanded) in [("before", false), ("after", reopened), ("collapsed", collapsed)] {
            let view = AnyView(Self.compactPreview(
                accounts: accounts, healthyTailExpanded: expanded))
            let png = try XCTUnwrap(Self.pngData(for: view))
            try png.write(to: directory.appendingPathComponent("account-reveal-\(name).png"))
        }
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_meshyBalanceCard() async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "meshy", engine: .javaScriptCore, transport: ProviderHTTPTransportHandler { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.meshy.ai/openapi/v2/balance")
                let response = try XCTUnwrap(try HTTPURLResponse(
                    url: XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil))
                return (Data(#"{"balance":125}"#.utf8), response)
            })
        let snapshot = try await runtime.fetchUsage(
            settings: ["CLIENT_VERSION": "1.2.3"], secrets: ["MESHY_API_KEY": "meshy_fixture"])
        XCTAssertEqual(MenuBarLayoutBalanceResolver.balance(provider: .meshy, snapshot: snapshot), "125")
        XCTAssertEqual(StatusItemController.menuBarLayoutAutomaticText(
            provider: .meshy, snapshot: snapshot, automatic: nil), "125")
        let model = UsageMenuCardView.Model.make(.init(
            provider: .meshy,
            metadata: MeshyProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: snapshot.updatedAt))
        XCTAssertTrue(model.metrics.isEmpty)
        XCTAssertEqual(model.providerDetails.first?.rows.first?.label, "Balance")
        XCTAssertEqual(model.providerDetails.first?.rows.first?.value, "125")
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_MESHY_SCREENSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for dark in [false, true] {
            let view = AnyView(UsageMenuCardView(model: model, width: Self.width)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, dark ? .dark : .light)
                .background(Color(nsColor: .windowBackgroundColor)))
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let png = try XCTUnwrap(Self.pngData(hosting: hosting))
            try png.write(to: directory.appendingPathComponent("meshy-balance-\(dark ? "dark" : "light").png"))
        }
    }
}

extension MenuLayoutScreenshotRenderTests {
    func test_renderLocalSocialCardProof() async throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_SOCIAL_SCREENSHOT"] else {
            throw XCTSkip("Set CODEXBAR_SOCIAL_SCREENSHOT to render the social card.")
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 630), configuration: configuration)
        let source = try XCTUnwrap(
            ProcessInfo.processInfo.environment["CODEXBAR_SOCIAL_SOURCE_URL"].flatMap(URL.init(string:)))
        guard source.scheme == "http", source.host == "127.0.0.1" else {
            XCTFail("Social-card proof must use the local docs server.")
            return
        }
        let window = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            window.contentView = nil
            window.close()
        }
        webView.load(URLRequest(url: source))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            if !webView.isLoading { break }
        }
        XCTAssertFalse(webView.isLoading)
        try await Task.sleep(for: .seconds(1))
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = webView.bounds
        snapshot.snapshotWidth = 1200
        let image = try await webView.takeSnapshot(configuration: snapshot)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1200,
            pixelsHigh: 630,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        bitmap.size = NSSize(width: 1200, height: 630)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 1200, height: 630))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: path))
    }
}
