#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
import XCTest
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct CursorGrokBotSpendTests {
    @Test
    func `grok bot spend sums real charged cents of grok-bot events only`() throws {
        let page = try JSONDecoder().decode(CursorUsageEventsPage.self, from: Data(Self.includedFixture.utf8))
        let spend = try #require(CursorUsageEventsFetcher.grokBotSpend(from: page.usageEventsDisplay))
        #expect(spend == CursorGrokBotSpend(chargedUSD: 0, requests: 3))
        #expect(CursorUsageEventsFetcher.grokBotSpend(from: page.usageEventsDisplay.filter {
            !$0.isGrokBotModel
        }) == nil)
    }

    @Test
    func `grok bot spend accumulates paid charges across grok-bot model variants`() {
        let events = [
            CursorUsageEvent(
                timestampMS: 1_796_137_614_535,
                model: "grok-bot-default",
                tokenUsage: nil,
                chargedCents: 45),
            CursorUsageEvent(
                timestampMS: 1_796_137_714_535,
                model: "Grok-Bot-Automation",
                tokenUsage: nil,
                chargedCents: 80),
            CursorUsageEvent(
                timestampMS: 1_796_137_814_535,
                model: "grok-botanical-synthetic",
                tokenUsage: nil,
                chargedCents: 999),
            CursorUsageEvent(
                timestampMS: 1_796_137_914_535,
                model: "synthetic-model",
                tokenUsage: nil,
                chargedCents: 250),
        ]

        let spend = CursorUsageEventsFetcher.grokBotSpend(from: events)
        #expect(spend == CursorGrokBotSpend(chargedUSD: 1.25, requests: 2))
    }

    @Test
    func `grok bot spend fails closed when any valid grok-bot event omits charged cents`() {
        let events = [
            CursorUsageEvent(
                timestampMS: 1_796_137_614_535,
                model: "grok-bot-default",
                tokenUsage: nil,
                chargedCents: 25),
            CursorUsageEvent(
                timestampMS: 1_796_137_714_535,
                model: "grok-bot-automation",
                tokenUsage: nil,
                chargedCents: nil),
        ]

        #expect(CursorUsageEventsFetcher.grokBotSpend(from: events) == nil)
    }

    @Test
    func `grok bot spend ignores events with missing or non-positive timestamps`() {
        let events = [
            CursorUsageEvent(timestampMS: nil, model: "grok-bot-default", tokenUsage: nil, chargedCents: 50),
            CursorUsageEvent(timestampMS: 0, model: "grok-bot-default", tokenUsage: nil, chargedCents: 50),
        ]

        #expect(CursorUsageEventsFetcher.grokBotSpend(from: events) == nil)
    }

    @Test
    func `local JSON cache preserves grok bot spend and request counts`() throws {
        let cache = try CursorJSONTestFixtures.Cache()
        defer { cache.remove() }
        try cache.write(CursorJSONTestFixtures.document([
            [
                "usageEventId": "synthetic-grok-1",
                "conversationId": "synthetic-conversation",
                "timestamp": "1794564000000",
                "model": "grok-bot-default",
                "chargedCents": 15,
            ],
            [
                "usageEventId": "synthetic-grok-2",
                "conversationId": "synthetic-conversation",
                "timestamp": "1794564100000",
                "model": "grok-bot-automation",
                "chargedCents": 0,
            ],
            CursorJSONTestFixtures.event(id: "synthetic-regular-1", charged: 50),
        ]))

        let since = Date(timeIntervalSince1970: 1_794_500_000)
        let result = CursorLocalJSONReader.load(
            home: cache.home,
            since: since,
            until: CursorJSONTestFixtures.now,
            calendar: CursorJSONTestFixtures.calendar)
        guard case let .report(report) = result else {
            Issue.record("Expected local JSON report")
            return
        }
        #expect(report.grokBot == CursorGrokBotSpend(chargedUSD: 0.15, requests: 2))
    }

    @Test
    func `local fallback preserves independently known grok bot spend when metered total is nil`() async throws {
        let cache = try CursorJSONTestFixtures.Cache()
        defer { cache.remove() }
        try cache.write(CursorJSONTestFixtures.document([
            [
                "usageEventId": "synthetic-grok-1",
                "conversationId": "synthetic-conversation",
                "timestamp": "1794564000000",
                "model": "grok-bot-default",
                "chargedCents": 25,
            ],
            [
                "usageEventId": "synthetic-tokenless-no-charge",
                "conversationId": "synthetic-conversation",
                "timestamp": "1794564100000",
                "model": "synthetic-model",
            ],
        ]))

        let snapshot = await CursorLocalCSVReader.$cacheHomeForTesting.withValue(cache.home) {
            await CostUsageFetcher.loadCursorLocalSnapshot(
                now: CursorJSONTestFixtures.now,
                historyDays: 30,
                calendar: CursorJSONTestFixtures.calendar)
        }
        let resolved = try #require(snapshot)
        #expect(resolved.daily.isEmpty)
        #expect(resolved.meteredCostUSD == nil)
        #expect(resolved.cursorGrokBot == CursorGrokBotSpend(chargedUSD: 0.25, requests: 1))
        #expect(resolved.costProvenance == .vendorMetered)
        #expect(CodexBarCLI.makeCostPayload(provider: .cursor, snapshot: resolved, error: nil).source == "local")
    }

    @Test
    @MainActor
    func `usage store publishes snapshot with independently known grok bot spend`() async throws {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let grokOnly = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 30,
            historyCoverageIsEstablished: true,
            meteredCostUSD: nil,
            cursorGrokBot: CursorGrokBotSpend(chargedUSD: 0.25, requests: 1),
            costProvenance: .vendorMetered,
            daily: [],
            updatedAt: now)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = testSettingsStore(
            suiteName: "CursorGrokBotSpendTests",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { false }))
        settings.costUsageEnabled = false
        settings.codexLocalSessionCostLedgerEnabled = false
        settings.costUsageHistoryDays = 30
        settings.costUsageBucketTimeZoneIdentifier = "UTC"
        settings.cursorCookieSource = .auto
        settings.refreshFrequency = .manual
        settings.openAIWebAccessEnabled = false
        settings.providerDetectionCompleted = true
        enableTestProviders([.cursor], settings: settings)
        let environment = ["HOME": root.path, "CODEX_HOME": root.appendingPathComponent("codex").path]
        let store = UsageStore(
            fetcher: UsageFetcher(environment: environment),
            browserDetection: BrowserDetection(homeDirectory: root.path, cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: environment)
        store._test_widgetSnapshotSaveOverride = { _ in }
        store._test_cursorCostCredentialFingerprintOverride = { "cookie-grok" }
        store._test_tokenUsageSnapshotLoaderOverride = { _, _, _, _, _ in grokOnly }
        settings.costUsageEnabled = true

        #expect(try !store.regularTokenSnapshotIsConfirmedEmpty(grokOnly, for: .cursor))
        await store.refreshTokenUsageNow(for: .cursor, force: true)
        #expect(store.tokenError(for: .cursor) == nil)
        #expect(store.tokenSnapshot(for: .cursor)?.cursorGrokBot == CursorGrokBotSpend(chargedUSD: 0.25, requests: 1))

        settings.costUsageEnabled = false
        store._test_tokenUsageSnapshotLoaderOverride = nil
        store._test_cursorCostCredentialFingerprintOverride = nil
    }

    @Test
    @MainActor
    func `menu card formats grok bot spend respects disabled cost and updates height fingerprint`() throws {
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let absent = try Self.makeModel(grokBot: nil)
            let singular = try Self.makeModel(grokBot: CursorGrokBotSpend(chargedUSD: 1.25, requests: 1))
            let plural = try Self.makeModel(grokBot: CursorGrokBotSpend(chargedUSD: 0, requests: 3))

            #expect(absent.tokenUsage?.comparisonLines.isEmpty == true)
            #expect(singular.tokenUsage?.comparisonLines.first == "Grok Bot: $1.25 charged · 1 request (last 30 days)")
            #expect(plural.tokenUsage?.comparisonLines.first == "Grok Bot: $0.00 charged · 3 requests (last 30 days)")
            #expect(try Self.makeModel(grokBot: .init(chargedUSD: 1, requests: 1), showCost: false).tokenUsage == nil)
            #expect(absent.heightFingerprint(section: "card") != singular.heightFingerprint(section: "card"))
        }

        try CodexBarLocalizationOverride.$appLanguage.withValue("de") {
            let localized = try Self.makeModel(grokBot: CursorGrokBotSpend(chargedUSD: 1.25, requests: 2))
            #expect(localized.tokenUsage?.comparisonLines.first?.contains("berechnet") == true)
            #expect(localized.tokenUsage?.comparisonLines.first?.contains("2 Anfragen") == true)
        }
    }

    @Test
    @MainActor
    func `inline cost summary renders Grok Bot breakdown when token section is disabled`() throws {
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let absent = try Self.makeModel(
                grokBot: nil,
                costSummaryInlineEnabled: true,
                tokenCostMenuSectionEnabled: false,
                hasMeteredTotal: true)
            let grokOnly = try Self.makeModel(
                grokBot: CursorGrokBotSpend(chargedUSD: 0.25, requests: 1),
                costSummaryInlineEnabled: true,
                tokenCostMenuSectionEnabled: false,
                hasMeteredTotal: false)

            #expect(grokOnly.tokenUsage == nil)
            let expectedLine = "Grok Bot: $0.25 charged · 1 request (last 30 days)"
            #expect(grokOnly.inlineUsageDashboard?.detailLines.contains(expectedLine) == true)
            #expect(absent.inlineUsageDashboard?.detailLines.contains { $0.contains("Grok Bot:") } == false)
            #expect(absent.heightFingerprint(section: "card") != grokOnly.heightFingerprint(section: "card"))
        }

        try CodexBarLocalizationOverride.$appLanguage.withValue("de") {
            let localized = try Self.makeModel(
                grokBot: CursorGrokBotSpend(chargedUSD: 1.25, requests: 2),
                costSummaryInlineEnabled: true,
                tokenCostMenuSectionEnabled: false,
                hasMeteredTotal: false)
            #expect(localized.tokenUsage == nil)
            let hasLocalizedLine = localized.inlineUsageDashboard?.detailLines
                .contains { $0.contains("berechnet") && $0.contains("2 Anfragen") } == true
            #expect(hasLocalizedLine)
        }
    }

    @Test
    func `window provenance excludes Grok spend while the complete CLI payload includes it`() {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 1,
            last30DaysTokens: 10,
            last30DaysCostUSD: 1,
            historyDays: 30,
            cursorGrokBot: .init(chargedUSD: 0.25, requests: 1),
            costProvenance: .mixed,
            daily: [.init(
                date: CostUsageLocalDay.key(from: now, calendar: calendar),
                inputTokens: 8,
                outputTokens: 2,
                totalTokens: 10,
                costUSD: 1,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            updatedAt: now)

        let summary = snapshot.summary(forLastDays: 30, calendar: calendar)
        #expect(summary.totalCostUSD == 1)
        #expect(summary.meteredCostUSD == nil)
        #expect(summary.provenance == .listPriceEstimate)
        let payload = CodexBarCLI.makeCostPayload(provider: .cursor, snapshot: snapshot, error: nil, calendar: calendar)
        #expect(payload.cursorGrokBot == snapshot.cursorGrokBot)
        #expect(payload.provenance == "mixed")
    }

    @Test
    func `CLI cost text and JSON payload surface cursorGrokBot when present`() throws {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 30,
            meteredCostUSD: 0,
            cursorGrokBot: CursorGrokBotSpend(chargedUSD: 0, requests: 3),
            costProvenance: .vendorMetered,
            daily: [],
            updatedAt: now)

        let text = CodexBarCLI.renderCostText(
            provider: .cursor,
            snapshot: snapshot,
            useColor: false)
        #expect(text.contains("Grok Bot: $0.00 charged · 3 requests (last 30 days)"))
        #expect(text.contains("usage dashboard"))

        let payload = CodexBarCLI.makeCostPayload(
            provider: .cursor,
            snapshot: snapshot,
            error: nil)
        #expect(payload.cursorGrokBot == CursorGrokBotSpend(chargedUSD: 0, requests: 3))
        #expect(payload.source == "web")
    }

    @MainActor
    static func makeModel(
        grokBot: CursorGrokBotSpend?,
        showCost: Bool = true,
        costSummaryInlineEnabled: Bool? = nil,
        tokenCostMenuSectionEnabled: Bool? = nil,
        hasMeteredTotal: Bool = true) throws -> UsageMenuCardView.Model
    {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let metadata = try #require(ProviderDefaults.metadata[.cursor])
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 74, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: now)

        let tokenSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 30,
            meteredCostUSD: hasMeteredTotal ? (grokBot?.chargedUSD ?? 1.25) : nil,
            cursorGrokBot: grokBot,
            costProvenance: .vendorMetered,
            daily: [],
            updatedAt: now)
        return UsageMenuCardView.Model.make(.init(
            provider: .cursor,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: tokenSnapshot,
            tokenError: nil,
            account: AccountInfo(email: "user@example.com", plan: "Cursor super"),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: showCost,
            costSummaryInlineEnabled: costSummaryInlineEnabled,
            tokenCostMenuSectionEnabled: tokenCostMenuSectionEnabled,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))
    }

    private static let includedFixture = #"""
    {"totalUsageEventsCount": 5, "usageEventsDisplay": [
      {"timestamp": "1796137614535", "model": "grok-bot-automation", "chargedCents": 0},
      {"timestamp": "1796117945621", "model": "grok-bot-default", "chargedCents": 0},
      {"timestamp": "1796065393562", "model": "synthetic-other-model", "chargedCents": 0},
      {"timestamp": "1796032632323", "model": "claude-sonnet-4", "chargedCents": 0},
      {"timestamp": "1796117929565", "model": "grok-bot-default", "chargedCents": 0}
    ]}
    """#
}

@MainActor
extension MenuLayoutScreenshotRenderTests {
    func test_renderCursorGrokBotSpend() throws {
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_CURSOR_GROK_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_CURSOR_GROK_SCREENSHOT_DIR to render synthetic Cursor cards.")
        }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (name, spend, hasMeteredTotal) in [
            ("before", nil, true),
            ("paid", CursorGrokBotSpend(chargedUSD: 1.25, requests: 2), true),
            ("included", CursorGrokBotSpend(chargedUSD: 0, requests: 3), true),
            ("mixed", CursorGrokBotSpend(chargedUSD: 0.25, requests: 1), false),
        ] {
            let model = try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
                try CursorGrokBotSpendTests.makeModel(grokBot: spend, hasMeteredTotal: hasMeteredTotal)
            }
            let view = AnyView(UsageMenuCardView(model: model, width: 360)
                .padding(12)
                .frame(width: 384)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, .light)
                .environment(\.displayScale, 2)
                .background(Color(nsColor: .windowBackgroundColor)))
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: .aqua)
            let data = try XCTUnwrap(Self.pngDataWithWindow(hosting: hosting))
            try data.write(to: output.appendingPathComponent("cursor-grok-\(name).png"))
        }
    }
}
#endif
