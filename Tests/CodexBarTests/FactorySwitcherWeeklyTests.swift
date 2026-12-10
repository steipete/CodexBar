import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct FactorySwitcherWeeklyTests {
    @Test(arguments: [false, true], [0.0, 75.0, 100.0])
    func `switcher tracks standard weekly regardless of core usage`(_ showUsed: Bool, _ coreUsed: Double) {
        let snapshot = Self.snapshot(weeklyUsed: 38, coreUsed: coreUsed)
        let window = snapshot.switcherWeeklyWindow(for: .factory, showUsed: showUsed)
        #expect(window == snapshot.secondary)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .factory,
            snapshot: snapshot,
            showUsed: showUsed) == (showUsed ? 38 : 62))
        #expect(snapshot.extraRateWindows?.last?.window.usedPercent == coreUsed)
    }

    @Test(arguments: [false, true])
    func `exhausted standard weekly stays exhausted when core has quota`(_ showUsed: Bool) {
        let snapshot = Self.snapshot(weeklyUsed: 100, coreUsed: 0)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .factory,
            snapshot: snapshot,
            showUsed: showUsed) == (showUsed ? 100 : 0))
    }

    /// Preserves switcherWeeklyWindow's pre-existing fallback (secondary ?? primary) when no
    /// 7-day standard window exists, keeping the switcher bar visible on primary instead of Core.
    @Test
    func `missing standard weekly falls back to primary not core`() {
        let snapshot = Self.snapshot(weeklyUsed: nil, coreUsed: 100)
        #expect(snapshot.switcherWeeklyWindow(for: .factory, showUsed: false) == snapshot.primary)
        #expect(StatusItemController.switcherWeeklyMetricPercent(
            for: .factory,
            snapshot: snapshot,
            showUsed: false) == 97)
    }

    @Test
    func `legacy factory secondary fallback is preserved`() {
        let snapshot = UsageSnapshot(
            primary: Self.window(used: 3, minutes: nil),
            secondary: Self.window(used: 38, minutes: nil),
            updatedAt: Date(timeIntervalSince1970: 1_788_480_000))
        #expect(snapshot.switcherWeeklyWindow(for: .factory, showUsed: false) == snapshot.secondary)
    }

    @Test
    func `core exclusion does not affect other providers`() {
        let snapshot = Self.snapshot(weeklyUsed: 38, coreUsed: 100)
        #expect(snapshot.switcherWeeklyWindow(for: .codex, showUsed: false)?.remainingPercent == 0)
    }

    @MainActor
    @Test(arguments: [false, true])
    func `native droid indicator tracks standard weekly through refresh`(_ showsIcons: Bool) throws {
        var snapshot = Self.snapshot(weeklyUsed: 38, coreUsed: 100)
        let view = ProviderSwitcherView(
            providers: [.claude, .factory],
            selected: .provider(.factory),
            includesOverview: false,
            width: 380,
            showsIcons: showsIcons,
            iconProvider: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
            weeklyRemainingProvider: { provider in
                provider == .factory
                    ? StatusItemController.switcherWeeklyMetricPercent(
                        for: .factory,
                        snapshot: snapshot,
                        showUsed: false)
                    : 60
            },
            onSelect: { _ in })
        view.updateConstraintsForSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        #expect(view._test_quotaIndicatorFillRatios().last == 0.62)
        #expect(try #require(view._test_quotaIndicatorFillFrames().last).width > 0)
        if !showsIcons, let output = ProcessInfo.processInfo.environment["CODEXBAR_FACTORY_SWITCHER_PROOF"] {
            try Self.renderProof(view, output: output)
        }

        snapshot = Self.snapshot(weeklyUsed: 100, coreUsed: 0)
        view.updateQuotaIndicators()
        view.layoutSubtreeIfNeeded()
        #expect(view._test_quotaIndicatorFillRatios().last == 0)
        #expect(view._test_quotaIndicatorFillFrames().last?.width == 0)

        snapshot = Self.snapshot(weeklyUsed: 25, coreUsed: 100)
        view.updateQuotaIndicators()
        view.layoutSubtreeIfNeeded()
        #expect(view._test_quotaIndicatorFillRatios().last == 0.75)
        #expect(try #require(view._test_quotaIndicatorFillFrames().last).width > 0)
    }

    private static func snapshot(weeklyUsed: Double?, coreUsed: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: self.window(used: 3, minutes: 300),
            secondary: weeklyUsed.map { Self.window(used: $0, minutes: 10080) },
            tertiary: self.window(used: 29, minutes: nil),
            extraRateWindows: [
                NamedRateWindow(
                    id: "factory-core-5h",
                    title: "Core 5h",
                    window: self.window(used: 100, minutes: 300)),
                NamedRateWindow(
                    id: "factory-core-7d",
                    title: "Core 7-day",
                    window: self.window(used: coreUsed, minutes: 10080)),
            ],
            updatedAt: Date(timeIntervalSince1970: 1_788_480_000))
    }

    private static func window(used: Double, minutes: Int?) -> RateWindow {
        RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil)
    }

    @MainActor
    private static func renderProof(_ view: NSView, output: String) throws {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 150))
        container.appearance = NSAppearance(named: .aqua)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.white.cgColor
        let title = NSTextField(labelWithString: "Droid: standard Weekly 62% left, Core 7-day 0% left")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 20, y: 111, width: 380, height: 22)
        container.addSubview(title)
        view.frame.origin = NSPoint(x: 20, y: 33)
        container.addSubview(view)
        container.updateConstraintsForSubtreeIfNeeded()
        container.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 840,
            pixelsHigh: 300,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        bitmap.size = container.bounds.size
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        container.displayIgnoringOpacity(container.bounds, in: context)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: output), options: .atomic)
        print("[factory-switcher-proof] weekly_remaining=62 core_remaining=0 fill_ratio=0.62 image=\(output)")
    }
}
