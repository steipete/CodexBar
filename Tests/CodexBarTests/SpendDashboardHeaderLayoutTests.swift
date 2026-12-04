import AppKit
import CodexBarCore
import SwiftUI
import XCTest
@testable import CodexBar

@MainActor
final class SpendDashboardHeaderLayoutTests: XCTestCase {
    func test_headerFitsNarrowSettingsInBothAppearances() throws {
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let settings = testSettingsStore(
                suiteName: "SpendDashboardHeaderLayout",
                userDefaults: InMemoryUserDefaults(),
                config: testConfigWithAllProvidersDisabled())
            settings.costUsageEnabled = true
            let store = UsageStore(
                fetcher: UsageFetcher(environment: [:]),
                browserDetection: BrowserDetection(cacheTTL: 0),
                settings: settings,
                startupBehavior: .testing,
                environmentBase: [:])
            store.sharedSpendDashboardControllerStorage = SpendDashboardController(
                userDefaults: InMemoryUserDefaults(),
                requestBuilder: { _ in fatalError("Rendering the header must not load spend data") })
            defer {
                store.stopSharedSpendDashboardPublication()
                settings.configFileWatcher?.stop()
            }
            for dark in [false, true] {
                let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
                let view = SpendDashboardPane(settings: settings, store: store).header
                    .frame(width: 520, alignment: .leading)
                    .padding(24)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.locale, Locale(identifier: "en_US"))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = appearance
                let size = hosting.fittingSize
                XCTAssertEqual(size.width, 568, accuracy: 1)
                XCTAssertLessThan(size.height, 150, "Title and subtitle must not collapse beside the range picker")
                hosting.frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(
                    contentRect: hosting.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = appearance
                window.contentView = hosting
                defer { window.contentView = nil }
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()
                if let directory = ProcessInfo.processInfo.environment["CODEXBAR_HEADER_PROOF_DIR"] {
                    let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    let name = "4064-header-\(dark ? "dark" : "light").png"
                    try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
            }
        }
    }

    func test_rangePickerFallsBackToMenuWhenSegmentsDoNotFit() throws {
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let settings = testSettingsStore(
                suiteName: "SpendDashboardRangePickerFallback",
                userDefaults: InMemoryUserDefaults(),
                config: testConfigWithAllProvidersDisabled())
            settings.costUsageEnabled = true
            let store = UsageStore(
                fetcher: UsageFetcher(environment: [:]),
                browserDetection: BrowserDetection(cacheTTL: 0),
                settings: settings,
                startupBehavior: .testing,
                environmentBase: [:])
            store.sharedSpendDashboardControllerStorage = SpendDashboardController(
                userDefaults: InMemoryUserDefaults(),
                requestBuilder: { _ in fatalError("Rendering the header must not load spend data") })
            defer {
                store.stopSharedSpendDashboardPublication()
                settings.configFileWatcher?.stop()
            }
            for (width, segmented) in [
                (CGFloat(372), false),
                (CGFloat(470), false),
                (CGFloat(492), false),
                (CGFloat(572), true),
            ] {
                let hosting = NSHostingView(rootView: SpendDashboardPane(settings: settings, store: store).header
                    .frame(width: width, alignment: .leading)
                    .environment(\.locale, Locale(identifier: "en_US")))
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                let window = NSWindow(
                    contentRect: hosting.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = hosting
                defer { window.contentView = nil }
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()

                let controls = Self.subviews(of: hosting).compactMap { $0 as? NSSegmentedControl }
                XCTAssertEqual(!controls.isEmpty, segmented, "width \(width)")
                for control in controls {
                    let frame = control.convert(control.bounds, to: hosting)
                    XCTAssertLessThanOrEqual(frame.maxX, width + 0.5, "Segments must not run past the pane")
                }
            }
        }
    }

    func test_detailPickerFallsBackWhenSegmentsDoNotFit() {
        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            let group = SpendDashboardModel.CurrencyGroup(
                currencyCode: "USD",
                providers: [],
                models: [.init(
                    rank: 1,
                    provider: .codex,
                    providerName: "Codex",
                    modelName: "example-model",
                    totalTokens: 10,
                    totalCost: 0.01)],
                dailyPoints: [],
                totalTokens: 10,
                totalCost: 0.01,
                coveredDayCount: 1,
                chartDomain: now...now,
                modelHistoryCompleteness: .complete)
            for width in [CGFloat(372), 492, 700] {
                let selection = SpendDashboardDetailSection.sessions
                let hosting = NSHostingView(rootView: SpendDashboardDetailPanel(
                    group: group,
                    hidePersonalInfo: true,
                    supportsCodexDetails: true,
                    selection: .constant(selection))
                    .frame(width: width, alignment: .leading)
                    .environment(\.locale, Locale(identifier: "en_US")))
                hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
                let window = NSWindow(
                    contentRect: hosting.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = hosting
                defer { window.contentView = nil }
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()

                let segments = Self.subviews(of: hosting).compactMap { $0 as? NSSegmentedControl }
                XCTAssertEqual(!segments.isEmpty, width == 700, "width \(width)")
                if let control = segments.first {
                    XCTAssertEqual(control.segmentCount, 5)
                    XCTAssertEqual(control.selectedSegment, 4)
                    XCTAssertEqual(control.label(forSegment: 4), selection.title)
                }
                for control in segments {
                    let frame = control.convert(control.bounds, to: hosting)
                    XCTAssertGreaterThanOrEqual(frame.minX, -0.5)
                    XCTAssertLessThanOrEqual(frame.maxX, width + 0.5)
                }
            }
        }
    }

    private static func subviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { self.subviews(of: $0) }
    }
}
