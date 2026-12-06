import AppKit
import XCTest
@testable import CodexBar
@testable import CodexBarCore

@MainActor
final class MenuLayoutScreenshotRenderTests: XCTestCase {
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
