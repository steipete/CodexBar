import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct OpenCodeGoEstimatedPaceTests {
    @Test(arguments: [UsageDataConfidence.estimated, .unknown, .exact])
    func `CLI quota and disclosure survive while only authoritative windows get pace`(
        confidence: UsageDataConfidence)
    {
        let snapshot = OpenCodeGoPaceTestSupport.snapshot(confidence: confidence)
        let expectedPace = confidence != .estimated
        let context = RenderContext(
            header: "OpenCode Go",
            status: nil,
            useColor: false,
            resetStyle: .countdown,
            notes: CodexBarCLI.usageTextNotes(
                provider: .opencodego,
                sourceMode: .auto,
                resolvedSourceLabel: expectedPace ? "local+api" : "local",
                dataConfidence: confidence))
        let text = CLIRenderer.renderText(
            provider: .opencodego,
            snapshot: snapshot,
            credits: nil,
            context: context,
            now: OpenCodeGoPaceTestSupport.now)
        let pace = CLIRenderer.providerPacePayload(
            provider: .opencodego, snapshot: snapshot, now: OpenCodeGoPaceTestSupport.now)

        #expect(text.contains("Monthly: 95% left"))
        #expect(text.contains("Weekly: 96% left"))
        #expect(text.contains("Resets in"))
        #expect(text.contains("Resets in ~6d (unverified)") == !expectedPace)
        #expect(text.contains("Quota estimated from local usage history") == !expectedPace)
        #expect(text.contains("Pace:") == expectedPace)
        #expect(text.contains("Lasts until reset") == expectedPace)
        #expect((pace != nil) == expectedPace)
        if expectedPace {
            #expect(pace?.primary != nil)
            #expect(pace?.secondary != nil)
            #expect(pace?.tertiary != nil)
        }
    }

    @Test
    func `CLI failure diagnostic maps the rejected key wrapper to the terminal command`() {
        let rejection = OpenCodeGoRejectedKeyError(
            diagnostic: OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning)
        let mapped = CodexBarCLI.cliDiagnosticError(provider: .opencodego, error: rejection)
        #expect(mapped.localizedDescription == OpenCodeGoAPIUsageFetchStrategy.rejectedKeyCLIWarning)

        let timeout = URLError(.timedOut)
        let unchanged = CodexBarCLI.cliDiagnosticError(provider: .opencodego, error: timeout)
        #expect(unchanged.localizedDescription == timeout.localizedDescription)
    }

    @Test
    func `rejected key warning wraps in narrow cards without hiding usage`() {
        let warning = OpenCodeGoAPIUsageFetchStrategy.rejectedKeyCLIWarning
        let input = CLICardBuildInput(
            provider: .opencodego,
            snapshot: OpenCodeGoPaceTestSupport.snapshot(confidence: .estimated),
            credits: nil,
            source: "local",
            status: nil,
            notes: [warning],
            diagnostic: warning,
            useColor: false,
            resetStyle: .countdown,
            weeklyWorkDays: nil,
            now: OpenCodeGoPaceTestSupport.now)
        let grid = CLICardsRenderer.makeCard(input)
        let brief = CLICardsRenderer.makeCard(input, layout: .brief)
        let rows = CLICardsBriefRenderer.makeRows(cards: [brief])
        #expect(rows.first?.usedPercent == 0)
        #expect(rows.first?.resetLabel == "~3h")
        #expect(grid.metrics.last?.resetText == "⏳ Resets in ~6d")
        let full = CLICardsRenderer.renderCard(grid, width: 38, useColor: false).joined(separator: " ")
        let summary = CLICardsBriefRenderer.render(
            rows: rows, failures: [], terminalWidth: 48, useColor: false, now: input.now)
        for output in [full, summary] {
            #expect(output.contains("API key rejected"))
            #expect(output.contains("codexbar"))
            #expect(output.contains("set-api-key"))
            #expect(output.contains("clear-credential"))
            #expect(output.contains("--api-key"))
            #expect(output.contains("--stdin"))
            #expect(output.components(separatedBy: "OPENCODE_API_KEY").count == 2)
        }
    }

    @Test
    func `successful browser quota keeps the rejected key warning distinct from a failed fetch`() throws {
        let settings = testSettingsStore(
            suiteName: "OpenCodeGoEstimatedPaceTests-warning", config: testConfigWithAllProvidersDisabled())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let warning = OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning
        store.diagnostics[.opencodego] = warning
        store.snapshots[.opencodego] = OpenCodeGoPaceTestSupport.snapshot(confidence: .exact)
        let pane = ProvidersPane(provider: .opencodego, settings: settings, store: store)
        let display = try #require(pane.providerErrorDisplay(.opencodego))
        #expect(display.title == L("quota_warning_warning"))
        #expect(display.preview == warning)
        #expect(!store.isStale(provider: .opencodego))
        let menu = store.menuCardModel(for: .opencodego, now: OpenCodeGoPaceTestSupport.now)
        #expect(menu.subtitleText == warning)
        #expect(menu.metrics.last?.resetText?.contains("~") == false)
        store.errors[.opencodego] = "Request failed"
        #expect(pane.providerErrorDisplay(.opencodego)?.title != display.title)
    }

    @Test
    func `menu bar percentages disclose local estimates`() {
        let settings = testSettingsStore(
            suiteName: "OpenCodeGoEstimatedPaceTests-marker", config: testConfigWithAllProvidersDisabled())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let layout = MenuBarLayout(lines: [[.percent(window: .automatic), .space, .lanePercent(lane: .tertiary)]])
        let preview = MenuBarLayoutPreview(layout: layout, provider: .opencodego, settings: settings, store: store)
        let renderer = MenuBarLayoutRenderer()
        let options = MenuBarLayoutRenderOptions(
            size: .regular,
            highContrast: false,
            showUsed: false,
            conditionals: [],
            appearanceName: "aqua",
            isDebugApp: false,
            now: OpenCodeGoPaceTestSupport.now)
        let estimated = renderer.render(
            layout: layout,
            data: preview.liveData(
                provider: .opencodego,
                snapshot: OpenCodeGoPaceTestSupport.snapshot(confidence: .estimated)),
            icon: nil,
            options: options)
        #expect(estimated.attributedTitle.string == "M ~95% ~95%")
        let exact = renderer.render(
            layout: layout,
            data: preview.liveData(
                provider: .opencodego,
                snapshot: OpenCodeGoPaceTestSupport.snapshot(confidence: .exact)),
            icon: nil,
            options: options)
        #expect(exact.attributedTitle.string == "M 95% 95%")
    }

    @Test
    func `encoded local usage omits pace but keeps confidence and reset windows`() throws {
        let snapshot = OpenCodeGoPaceTestSupport.snapshot(confidence: .estimated, now: Date())
        let payload = ProviderPayload(
            provider: .opencodego,
            account: nil,
            version: nil,
            source: "local",
            status: nil,
            usage: snapshot,
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil,
            diagnostic: OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning,
            pace: CLIRenderer.providerPacePayload(provider: .opencodego, snapshot: snapshot))
        let data = try JSONEncoder().encode(payload)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let usage = try #require(json["usage"] as? [String: Any])

        #expect(json["pace"] == nil)
        #expect(json["diagnostic"] as? String == OpenCodeGoAPIUsageFetchStrategy.rejectedKeyWarning)
        #expect(usage["dataConfidence"] as? String == "estimated")
        #expect((usage["tertiary"] as? [String: Any])?["usedPercent"] as? Double == 5)
        #expect((usage["tertiary"] as? [String: Any])?["resetsAt"] != nil)
    }

    @Test(arguments: [UsageDataConfidence.estimated, .unknown, .exact])
    func `menu card preserves quotas but does not forecast from local estimates`(
        confidence: UsageDataConfidence) throws
    {
        let model = UsageMenuCardView.Model.make(OpenCodeGoPaceTestSupport.input(confidence: confidence))
        let monthly = try #require(model.metrics.first { $0.id == "tertiary" })
        let expectedPace = confidence != .estimated

        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly", "Monthly"])
        #expect(monthly.percentLabel == "95% left")
        let reset = try #require(monthly.resetText)
        #expect(reset == (expectedPace ? "Resets in 6d" : "Resets in ~6d"))
        #expect(model.usageNotes == (expectedPace ? [] : [L("Quota estimated from local usage history")]))
        #expect((monthly.detailRightText != nil) == expectedPace)
        #expect((monthly.pacePercent != nil) == expectedPace)
        if !expectedPace {
            #expect(model.metrics.allSatisfy { $0.pacePercent == nil })
            #expect(model.metrics.allSatisfy { $0.detailLeftText == nil && $0.detailRightText == nil })
        }
    }

    @Test(arguments: [UsageDataConfidence.estimated, .unknown, .exact])
    func `menu bar pace uses the displayed snapshot confidence instead of the selected account`(
        confidence: UsageDataConfidence) throws
    {
        let settings = testSettingsStore(
            suiteName: "OpenCodeGoEstimatedPaceTests-layout-\(confidence)",
            config: testConfigWithAllProvidersDisabled())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let expectedPace = confidence != .estimated
        store._setSnapshotForTesting(
            OpenCodeGoPaceTestSupport.snapshot(confidence: expectedPace ? .estimated : .exact), provider: .opencodego)
        let window = try #require(OpenCodeGoPaceTestSupport.snapshot(confidence: confidence).secondary)
        let pace = store.weeklyPace(
            provider: .opencodego, window: window, dataConfidence: confidence, now: OpenCodeGoPaceTestSupport.now)
        let text = store.menuBarLayoutPaceText(
            provider: .opencodego, window: window, dataConfidence: confidence, now: OpenCodeGoPaceTestSupport.now)

        #expect((pace != nil) == expectedPace)
        #expect((text != nil) == expectedPace)
        if !expectedPace {
            for mode in [MenuBarDisplayMode.pace, .both] {
                #expect(MenuBarDisplayText.displayText(
                    mode: mode, percentWindow: window, pace: pace, showUsed: false, estimated: true) == "~96%")
            }
        }
        #expect(store.weeklyPace(
            provider: .zai, window: window, dataConfidence: .estimated, now: OpenCodeGoPaceTestSupport.now) != nil)
    }

    @Test
    func `only OpenCode Go opts out of estimated pace`() {
        for provider in UsageProvider.allCases {
            let capability = ProviderDescriptorRegistry.descriptor(for: provider).pace
            #expect(capability.allowsPace(dataConfidence: .estimated) == (provider != .opencodego))
            #expect(capability.allowsPace(dataConfidence: .unknown))
            #expect(capability.allowsPace(dataConfidence: .exact))
        }
    }

    @Test
    func `menu card and CLI follow the descriptor inferred reset policy`() throws {
        let estimated = OpenCodeGoPaceTestSupport.snapshot(confidence: .estimated)
        let museMetadata = try #require(ProviderDefaults.metadata[.muse])
        let museInput = UsageMenuCardView.Model.Input(
            provider: .muse,
            metadata: museMetadata,
            snapshot: estimated,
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
            now: OpenCodeGoPaceTestSupport.now)
        let museMenu = UsageMenuCardView.Model.make(museInput)
        #expect(museMenu.metrics.allSatisfy { $0.resetText?.contains("~") != true })

        let museText = CLIRenderer.renderText(
            provider: .muse,
            snapshot: estimated,
            credits: nil,
            context: RenderContext(header: "Muse", status: nil, useColor: false, resetStyle: .countdown),
            now: OpenCodeGoPaceTestSupport.now)
        #expect(!museText.contains("~"))
        #expect(!museText.contains("(unverified)"))
    }
}

enum OpenCodeGoPaceTestSupport {
    static let now = Date(timeIntervalSince1970: 10_368_000)

    static func snapshot(confidence: UsageDataConfidence, now: Date = Self.now) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: 0, windowMinutes: 300, resetsAt: now.addingTimeInterval(3 * 3600), resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 4,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(8 * 3600),
                resetDescription: nil),
            tertiary: RateWindow(
                usedPercent: 5,
                windowMinutes: 43200,
                resetsAt: now.addingTimeInterval(6 * 86400),
                resetDescription: nil),
            updatedAt: now,
            dataConfidence: confidence)
    }

    static func input(confidence: UsageDataConfidence) -> UsageMenuCardView.Model.Input {
        .init(
            provider: .opencodego,
            metadata: ProviderDefaults.metadata[.opencodego]!,
            snapshot: self.snapshot(confidence: confidence),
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
            now: self.now)
    }
}
