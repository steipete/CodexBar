import AppKit
import Observation
import XCTest
@testable import CodexBar
@testable import CodexBarCore

@MainActor
final class OpenCodeMonthlyPickerProofTests: XCTestCase {
    func test_monthlySelectionUsesRealRendererAndUnavailableState() {
        let model = MonthlyPickerProofModel()
        model.layout = MenuBarPercentWindowPreference.tertiary.applied(to: MenuBarLayout(lines: [[
            .percent(window: .session),
        ]]))
        XCTAssertEqual(model.rendered.attributedTitle.string, "79%")
        XCTAssertEqual(model.rendered.accessibilityLabel, "Monthly 79%")
        model.showUsed = true
        XCTAssertEqual(model.rendered.attributedTitle.string, "21%")
        XCTAssertEqual(model.rendered.accessibilityLabel, "Monthly 21%")
        model.tertiaryAvailable = false
        XCTAssertEqual(model.rendered.attributedTitle.string, "–")
        XCTAssertEqual(model.rendered.accessibilityLabel, "Monthly unavailable")
    }
}

@MainActor
@Observable
private final class MonthlyPickerProofModel {
    var layout = MenuBarLayout(lines: [[.percent(window: .session), .separatorDot, .pace(window: .weekly)]])
    var showUsed = false
    var tertiaryAvailable = true
    private let renderer = MenuBarLayoutRenderer()

    var rendered: MenuBarLayoutRenderedTitle {
        let primary = MenuBarLayoutRenderWindow(RateWindow(
            usedPercent: 0, windowMinutes: 300, resetsAt: nil, resetDescription: nil))
        let secondary = MenuBarLayoutRenderWindow(RateWindow(
            usedPercent: 0, windowMinutes: 10080, resetsAt: nil, resetDescription: nil))
        let tertiary = self.tertiaryAvailable ? MenuBarLayoutRenderWindow(RateWindow(
            usedPercent: 21, windowMinutes: 43200, resetsAt: nil, resetDescription: nil)) : nil
        let data = MenuBarLayoutRenderData(
            provider: .opencodego,
            iconKey: "synthetic-monthly",
            providerName: nil,
            accountLabel: nil,
            laneLabels: MenuBarLayoutLaneLabels(provider: .opencodego, snapshot: nil),
            primary: primary,
            secondary: secondary,
            tertiary: tertiary,
            session: primary,
            weekly: secondary,
            scopedWeekly: nil,
            scopedWeeklyTitle: nil,
            automatic: primary,
            automaticText: nil,
            sessionPace: nil,
            weeklyPace: nil,
            automaticPace: nil,
            runsOut: nil,
            balance: nil,
            costToday: nil,
            cost30d: nil,
            metrics: .unavailable)
        return self.renderer.render(
            layout: self.layout,
            data: data,
            icon: nil,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: self.showUsed,
                conditionals: [],
                appearanceName: NSAppearance.Name.aqua.rawValue,
                isDebugApp: false,
                now: Date(timeIntervalSince1970: 1_700_000_000)))
    }
}
