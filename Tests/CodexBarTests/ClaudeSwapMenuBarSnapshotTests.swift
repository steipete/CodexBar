import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

/// Regression coverage for issue #2731: with two (or more) claude-swap accounts the
/// menu showed real per-account usage while the menu-bar indicator kept rendering the
/// ambient Claude snapshot, which can have no usable windows. The menu-bar presentation
/// snapshot must follow the active claude-swap account whenever the adapter owns Claude
/// account presentation, and keep the ambient snapshot as the fallback otherwise.
@MainActor
struct ClaudeSwapMenuBarSnapshotTests {
    @Test
    func `menu bar dimming follows the source of the displayed Claude usage`() throws {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-dimming")
        let controller = StatusItemController(
            store: store,
            settings: store.settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection())
        func titleColor() throws -> NSColor? {
            let snapshot = controller.menuBarUsageSource(for: .claude).snapshot
            let title = controller.menuBarLayoutRenderer.render(
                layout: MenuBarLayout(lines: [[.percent(window: .session), .percent(window: .weekly)]]),
                data: controller.menuBarLayoutRenderData(
                    provider: .claude, snapshot: snapshot, warningFlash: false, now: Self.now),
                icon: nil,
                options: controller.menuBarLayoutRenderOptions(
                    forInstanceID: .claude, button: nil, now: Self.now)).attributedTitle
            try #require(title.length > 0)
            return title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        }

        store.claudeSwapAccountSnapshots = Self.swapAccounts(count: 2, activeNumber: 1)
        store._setErrorForTesting("Claude usage unavailable", provider: .claude)
        #expect(try titleColor() == .controlTextColor)

        store._setErrorForTesting(nil, provider: .claude)
        store.claudeSwapLastError = "Account list unavailable"
        #expect(try titleColor() == .secondaryLabelColor)

        store.claudeSwapAccountSnapshots = []
        store._setSnapshotForTesting(Self.ambientSnapshot(usedPercent: 42), provider: .claude)
        #expect(try titleColor() == .controlTextColor)
        store._setErrorForTesting("Claude usage unavailable", provider: .claude)
        #expect(try titleColor() == .secondaryLabelColor)
    }

    @Test
    func `swap presentation keeps combined costs despite a saved token account mapping`() {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-cost-scope")
        store.settings.claudeSwapEnabled = true
        store.settings.addTokenAccount(
            provider: .claude,
            label: "Personal",
            token: "fixture",
            claudeConfigDirectory: "/fixtures/claude-personal")
        #expect(store.claudeTokenCostConfigDirectory == "/fixtures/claude-personal")
        store.claudeSwapAccountSnapshots = Self.swapAccounts(count: 2, activeNumber: 1)
        #expect(store.claudeTokenCostConfigDirectory == nil)
        #expect(store.tokenCostScope(for: .claude).signature == "claude")
    }

    @Test(arguments: [(2, 1, 25.0), (4, 3, 27.0)])
    func `multiple swap accounts drive the bar from the active account`(
        count: Int,
        activeNumber: Int,
        expected: Double) throws
    {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-\(count)")
        store.claudeSwapAccountSnapshots = Self.swapAccounts(count: count, activeNumber: activeNumber)

        #expect(store.snapshot(for: .claude) == nil)
        let snapshot = try #require(store.menuBarSnapshot(for: UsageProvider.claude.instanceID))
        #expect(snapshot.primary?.usedPercent == expected)
        if count == 2 {
            #expect(snapshot.secondary?.usedPercent == 60)
        }
    }

    @Test
    func `two swap accounts win over a present ambient snapshot`() throws {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-two-ambient")
        store.claudeSwapAccountSnapshots = Self.swapAccounts(count: 2, activeNumber: 2)
        store._setSnapshotForTesting(Self.ambientSnapshot(usedPercent: 99), provider: .claude)

        // The menu renders the adapter cards, so the bar must agree with the active card.
        let snapshot = try #require(store.menuBarSnapshot(for: UsageProvider.claude.instanceID))
        #expect(snapshot.primary?.usedPercent == 26)
    }

    @Test(arguments: [false, true])
    func `single swap account drives the bar only with opt in`(optIn: Bool) throws {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-one-\(optIn)")
        store.settings.claudeSwapShowSingleAccount = optIn
        store.claudeSwapAccountSnapshots = Self.swapAccounts(count: 1, activeNumber: 1)
        store._setSnapshotForTesting(Self.ambientSnapshot(usedPercent: 42), provider: .claude)

        let snapshot = try #require(store.menuBarSnapshot(for: UsageProvider.claude.instanceID))
        #expect(snapshot.primary?.usedPercent == (optIn ? 25 : 42))
    }

    @Test(arguments: [false, true])
    func `active account without live usage falls back on the bar`(hasLastGood: Bool) throws {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-fallback-\(hasLastGood)")
        var rows = Self.swapRows(count: 2, activeNumber: 1)
        rows[0] = ClaudeSwapAccountRow(
            number: 1,
            email: "active@example.com",
            isActive: true,
            usageStatus: .tokenExpired,
            fiveHour: nil,
            sevenDay: nil,
            scoped: [],
            lastGoodUsage: hasLastGood ? ClaudeSwapLastGoodUsage(
                measurement: ClaudeSwapUsageMeasurement(
                    fiveHour: ClaudeSwapUsageWindow(usedPercent: 71, resetsAt: nil),
                    sevenDay: nil),
                fetchedAt: Self.now.addingTimeInterval(-3600)) : nil)
        store.claudeSwapAccountSnapshots = ClaudeSwapAccountProjection.accountSnapshots(
            from: ClaudeSwapAccountList(activeAccountNumber: 1, accounts: rows),
            now: Self.now)
        store._setSnapshotForTesting(Self.ambientSnapshot(usedPercent: 55), provider: .claude)

        if hasLastGood {
            let activeAccount = store.claudeSwapAccountSnapshots.first(where: \.isActive)
            let active = try #require(activeAccount)
            #expect(active.usesLastKnownUsage)
            #expect(active.snapshot?.primary?.usedPercent == 71)
        }
        let snapshot = try #require(store.menuBarSnapshot(for: UsageProvider.claude.instanceID))
        #expect(snapshot.primary?.usedPercent == 55)
    }

    @Test(arguments: [false, true])
    func `dated unavailable usage drives the bar until its own exhausted window resets`(hasLastGood: Bool) {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-limit-\(hasLastGood)")
        var rows = Self.swapRows(count: 2, activeNumber: 1)
        let reset = Self.now.addingTimeInterval(60)
        rows[0] = ClaudeSwapAccountRow(
            number: 1,
            email: "active@example.com",
            isActive: true,
            usageStatus: .unavailable,
            fiveHour: .init(usedPercent: 100, resetsAt: reset),
            sevenDay: nil,
            usageFetchedAt: Self.now.addingTimeInterval(-90),
            lastGoodUsage: hasLastGood ? .init(
                measurement: .init(fiveHour: .init(usedPercent: 12, resetsAt: nil), sevenDay: nil),
                fetchedAt: Self.now.addingTimeInterval(-120)) : nil)
        let list = ClaudeSwapAccountList(activeAccountNumber: 1, accounts: rows)
        let id = UsageProvider.claude.instanceID
        store.claudeSwapAccountSnapshots = ClaudeSwapAccountProjection.accountSnapshots(from: list, now: Self.now)
        #expect(store.menuBarSnapshot(for: id)?.primary?.usedPercent == 100)
        store.claudeSwapAccountSnapshots = ClaudeSwapAccountProjection.accountSnapshots(from: list, now: reset)
        #expect(store.menuBarSnapshot(for: id) == nil)
        #expect(store.claudeSwapAccountSnapshots.first?.usesLastKnownUsage == true)
    }

    @Test
    func `no swap accounts keeps the ambient snapshot`() throws {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-none")
        store._setSnapshotForTesting(Self.ambientSnapshot(usedPercent: 33), provider: .claude)

        let snapshot = try #require(store.menuBarSnapshot(for: UsageProvider.claude.instanceID))
        #expect(snapshot.primary?.usedPercent == 33)
    }

    @Test
    func `swap accounts never override other providers`() throws {
        let store = Self.makeUsageStore(suite: "ClaudeSwapMenuBarSnapshotTests-other")
        store.claudeSwapAccountSnapshots = Self.swapAccounts(count: 2, activeNumber: 1)
        store._setSnapshotForTesting(Self.ambientSnapshot(usedPercent: 12), provider: .codex)

        let snapshot = try #require(store.menuBarSnapshot(for: UsageProvider.codex.instanceID))
        #expect(snapshot.primary?.usedPercent == 12)
    }

    // MARK: - Fixtures

    private static let now = Date(timeIntervalSince1970: 1_782_000_000)

    private static func swapAccounts(count: Int, activeNumber: Int) -> [ProviderAccountUsageSnapshot] {
        ClaudeSwapAccountProjection.accountSnapshots(
            from: ClaudeSwapAccountList(
                activeAccountNumber: activeNumber,
                accounts: self.swapRows(count: count, activeNumber: activeNumber)),
            now: self.now)
    }

    private static func swapRows(count: Int, activeNumber: Int) -> [ClaudeSwapAccountRow] {
        (1...count).map { number in
            ClaudeSwapAccountRow(
                number: number,
                email: "account\(number)@example.com",
                isActive: number == activeNumber,
                usageStatus: .ok,
                fiveHour: ClaudeSwapUsageWindow(
                    usedPercent: Double(24 + number),
                    resetsAt: self.now.addingTimeInterval(3600)),
                sevenDay: ClaudeSwapUsageWindow(
                    usedPercent: Double(59 + number),
                    resetsAt: self.now.addingTimeInterval(86400)),
                scoped: [])
        }
    }

    private static func ambientSnapshot(usedPercent: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: usedPercent,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondary: nil,
            updatedAt: self.now)
    }

    private static func makeUsageStore(suite: String) -> UsageStore {
        let settings = testSettingsStore(suiteName: suite)
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: [:])
    }
}
