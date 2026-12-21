import AppKit
import CodexBarCore
import Foundation
import SwiftUI
import Testing
@testable import CodexBar

@MainActor
struct AntigravityBarSelectionTests {
    private let geminiID = "antigravity-quota-summary-gemini-weekly"
    private let otherWeeklyID = "antigravity-quota-summary-3p-weekly"
    private let fableID = "antigravity-quota-summary-fictional-fable-weekly"

    private func bucket(_ suffix: String, minutes: Int, used: Double, known: Bool = true) -> NamedRateWindow {
        NamedRateWindow(
            id: "antigravity-quota-summary-\(suffix)",
            title: "Quota",
            window: RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil),
            usageKnown: known)
    }

    @Test
    func `saved Antigravity picker drives both compact status item bars`() throws {
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(suiteName: #function, userDefaults: defaults)
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.menuBarIconStyle = .bars
        settings.usageBarsShowUsed = false
        enableTestProviders([.codex, .antigravity], settings: settings)
        settings.selectedMenuProvider = .antigravity

        let view = ProviderMenuBarPercentWindowSettingsView(provider: .antigravity, settings: settings)
        let picker = ProviderMenuBarPercentWindowPicker(
            provider: .antigravity, iconStyle: settings.menuBarIconStyle, layout: view.layoutBinding)
        let gemini = "antigravity-quota-summary-gemini-5h"
        for id in [gemini, self.otherWeeklyID] {
            picker.selectionBinding.wrappedValue = .extra(id: id)
            let restored = testSettingsStore(suiteName: #function, userDefaults: defaults, config: settings.config)
            let saved = MenuBarPercentWindowPreference.current(in: restored.menuBarLayout(for: .antigravity))
            #expect(saved == .extra(id: id))
            #expect(restored.menuBarIconStyle == .bars)
            let store = testUsageStore(settings: restored, fetcherEnvironment: [:], environmentBase: [:])
            let controller = StatusItemController(
                store: store,
                settings: restored,
                account: AccountInfo(email: nil, plan: nil),
                updater: DisabledUpdaterController(),
                preferencesSelection: PreferencesSelection(),
                statusBar: testStatusBar())
            defer { controller.releaseStatusItemsForTesting() }

            let session: Double = id == gemini ? 70 : 90
            let weekly: Double = id == gemini ? 50 : 10
            let unknown = id == gemini ? self.geminiID : self.otherWeeklyID
            store._setSnapshotForTesting(self.iconSnapshot(), provider: .antigravity)
            try self.checkIcon(controller, session: session, weekly: weekly)
            store._setSnapshotForTesting(self.iconSnapshot(unknown: unknown), provider: .antigravity)
            try self.checkIcon(controller, session: session, weekly: nil)
        }
    }

    private func iconSnapshot(unknown: String? = nil) -> UsageSnapshot {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                self.bucket("gemini-5h", minutes: 300, used: 30),
                self.bucket("gemini-weekly", minutes: 10080, used: 50, known: unknown != self.geminiID),
                self.bucket("3p-5h", minutes: 300, used: 10),
                self.bucket("3p-weekly", minutes: 10080, used: 90, known: unknown != self.otherWeeklyID),
            ],
            updatedAt: Date())
    }

    private func checkIcon(_ controller: StatusItemController, session: Double, weekly: Double?) throws {
        #expect(controller.primaryProviderForUnifiedIcon() == .antigravity)
        controller.applyIcon(phase: nil)
        let signature = try #require(controller.lastAppliedMergedIconRenderSignature)
        #expect(signature.contains("style=combined|"))
        #expect(signature.contains("primary=\(StatusItemController.iconSignatureValue(session))|"))
        #expect(signature.contains("weekly=\(StatusItemController.iconSignatureValue(weekly))|"))
        let installed = try #require(controller.statusItem.button?.image)
        let data = try #require(installed.tiffRepresentation)
        let expected = IconRenderer.makeIcon(
            primaryRemaining: session,
            weeklyRemaining: weekly,
            creditsRemaining: nil,
            stale: false,
            style: .combined,
            hideCritters: true,
            quotaLayoutPolicy: .provider(.antigravity))
        #expect(data == expected.tiffRepresentation)

        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_ANTIGRAVITY_ICON_PROOF_DIR"] else { return }
        let layout = controller.settings.menuBarLayout(for: .antigravity)
        let saved = try #require(MenuBarPercentWindowPreference.current(in: layout))
        let name = saved.id.replacingOccurrences(of: "extra:", with: "") + (weekly == nil ? "-unknown" : "")
        let bitmap = try #require(NSBitmapImageRep(data: data))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        print("Antigravity meter saved=\(saved.id) weeklyKnown=\(weekly != nil) \(signature)")
    }

    @Test
    func `named menu bar metrics pin both icon bars to one family`() {
        let snapshot = self.iconSnapshot()
        for suffix in ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"] {
            let id = "antigravity-quota-summary-\(suffix)"
            let layout = MenuBarLayout(lines: [[.icon, .extraPercent(id: id)]])
            let bars = IconRemainingResolver.resolvedPercents(
                snapshot: snapshot,
                style: .antigravity,
                showUsed: false,
                percentWindowPreference: MenuBarPercentWindowPreference.current(in: layout))
            let gemini = suffix.hasPrefix("gemini-")
            #expect(bars.primary == (gemini ? 70 : 90))
            #expect(bars.secondary == (gemini ? 50 : 10))
        }

        for preference in [MenuBarPercentWindowPreference.automatic, .session, .weekly, .extra(id: "other")] {
            let bars = IconRemainingResolver.resolvedPercents(
                snapshot: snapshot, style: .antigravity, showUsed: false, percentWindowPreference: preference)
            #expect(bars.primary == 70)
            #expect(bars.secondary == 10)
        }
    }

    @Test
    func `a missing or unknown pinned lane never borrows another quota`() {
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                self.bucket("gemini-5h", minutes: 300, used: 45),
                self.bucket("gemini-fictional-weekly", minutes: 10080, used: 80),
                self.bucket("3p-5h", minutes: 300, used: 0, known: false),
                self.bucket("3p-weekly", minutes: 10080, used: 90),
            ],
            updatedAt: Date())
        let gemini = IconRemainingResolver.resolvedPercents(
            snapshot: snapshot, style: .antigravity, showUsed: true, percentWindowPreference: .extra(id: self.geminiID))
        #expect(gemini.primary == 45)
        #expect(gemini.secondary == nil)
        let other = IconRemainingResolver.resolvedPercents(
            snapshot: snapshot,
            style: .antigravity,
            showUsed: true,
            percentWindowPreference: .extra(id: "antigravity-quota-summary-3p-weekly"))
        #expect(other.primary == nil)
        #expect(other.secondary == 90)
    }

    @Test
    func `saved Cursor extra uses the unified weekly projection`() {
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 80, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            cursorHasUnifiedWeeklyPool: true,
            updatedAt: Date())
        #expect(snapshot.extraRateWindows == nil)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .cursor,
            snapshot: snapshot,
            showUsed: false,
            percentWindowPreference: .extra(id: "cursor-grok-bot")) == 20)
    }

    @Test
    func `an inherited Cursor allowance preserves the Claude weekly switcher bar`() {
        let layout = MenuBarLayout(lines: [[.extraPercent(id: "cursor-grok-bot")]])
        let selected = MenuBarPercentWindowPreference.current(in: layout)
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: RateWindow(usedPercent: 27, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: Date())
        #expect(selected == .extra(id: "cursor-grok-bot"))
        for showUsed in [true, false] {
            let expected = StatusItemController.switcherWeeklyMetricPercent(
                for: .claude, snapshot: snapshot, showUsed: showUsed)
            #expect(expected == (showUsed ? 27 : 73))
            #expect(StatusItemController.switcherWeeklyMetricPercent(
                for: .claude, snapshot: snapshot, showUsed: showUsed, percentWindowPreference: selected) == expected)
        }
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .cursor, snapshot: snapshot, showUsed: false, percentWindowPreference: selected) == nil)
    }

    private func snapshot(selected: NamedRateWindow?) -> UsageSnapshot {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "antigravity-quota-summary-3p-weekly",
                title: "Claude/GPT weekly",
                window: RateWindow(usedPercent: 84, windowMinutes: 10080, resetsAt: nil, resetDescription: nil))]
                + (selected.map { [$0] } ?? []),
            updatedAt: Date())
    }

    @Test
    func `dynamic family can be selected and drives the switcher`() {
        let selected = NamedRateWindow(
            id: self.fableID,
            title: "Fictional Fable weekly",
            window: RateWindow(usedPercent: 12, windowMinutes: 10080, resetsAt: nil, resetDescription: nil))
        let snapshot = self.snapshot(selected: selected)
        let layout = MenuBarLayout(lines: [[.icon, .extraPercent(id: self.geminiID)]])
        let picker = ProviderMenuBarPercentWindowPicker(
            provider: .antigravity, iconStyle: .iconAndPercent, layout: .constant(layout), snapshot: snapshot)
        let option = MenuBarPercentWindowPreference.extra(id: self.fableID)
        #expect(picker.available.contains(option))
        #expect(option.label(for: .antigravity, snapshot: snapshot) == selected.title)
        #expect(option.label(for: .antigravity, snapshot: nil) == "fictional fable weekly")
        #expect(MenuBarPercentWindowPreference.current(in: option.applied(to: layout)) == option)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .antigravity, snapshot: snapshot, showUsed: false, percentWindowPreference: option) == 88)
    }

    @Test
    func `unavailable selected family never falls back to a different family`() {
        let ordinary = RateWindow(usedPercent: 12, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)
        let missing: NamedRateWindow? = nil
        let candidates = [
            missing,
            NamedRateWindow(id: self.fableID, title: "Fable", window: ordinary, usageKnown: false),
            NamedRateWindow(
                id: self.fableID,
                title: "Fable",
                window: RateWindow(usedPercent: .nan, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)),
            NamedRateWindow(
                id: self.fableID,
                title: "Fable",
                window: RateWindow(
                    usedPercent: 0,
                    windowMinutes: 10080,
                    resetsAt: nil,
                    resetDescription: nil,
                    isSyntheticPlaceholder: true)),
        ]
        for selected in candidates {
            #expect(StatusItemController.switcherWeeklyMetricPercent(
                for: .antigravity,
                snapshot: self.snapshot(selected: selected),
                showUsed: false,
                percentWindowPreference: .extra(id: self.fableID)) == nil)
        }
    }

    @Test
    func `independent multi window layouts do not offer no op family choices`() {
        let selected = NamedRateWindow(
            id: self.fableID,
            title: "Fictional Fable weekly",
            window: RateWindow(usedPercent: 12, windowMinutes: 10080, resetsAt: nil, resetDescription: nil))
        for layout in [
            MenuBarLayout(lines: [[.extraPercent(id: self.geminiID), .extraPercent(id: "other")]]),
            MenuBarLayout(lines: [[.percent(window: .weekly), .extraPercent(id: self.geminiID)]]),
        ] {
            let picker = ProviderMenuBarPercentWindowPicker(
                provider: .antigravity,
                iconStyle: .iconAndPercent,
                layout: .constant(layout),
                snapshot: self.snapshot(selected: selected))
            #expect(!picker.available.contains(.extra(id: self.fableID)))
        }
    }
}
