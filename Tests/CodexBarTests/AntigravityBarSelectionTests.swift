import CodexBarCore
import Foundation
import SwiftUI
import Testing
@testable import CodexBar

@MainActor
struct AntigravityBarSelectionTests {
    private let geminiID = "antigravity-quota-summary-gemini-weekly"
    private let fableID = "antigravity-quota-summary-fictional-fable-weekly"

    private func bucket(_ suffix: String, minutes: Int, used: Double, known: Bool = true) -> NamedRateWindow {
        NamedRateWindow(
            id: "antigravity-quota-summary-\(suffix)",
            title: "Quota",
            window: RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil),
            usageKnown: known)
    }

    @Test
    func `named menu bar metrics pin both icon bars to one family`() {
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                self.bucket("gemini-5h", minutes: 300, used: 30),
                self.bucket("gemini-weekly", minutes: 10080, used: 50),
                self.bucket("3p-5h", minutes: 300, used: 10),
                self.bucket("3p-weekly", minutes: 10080, used: 90),
            ],
            updatedAt: Date())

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
