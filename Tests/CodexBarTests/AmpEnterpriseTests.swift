import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AmpEnterpriseTests {
    @Test
    func `enterprise paid workspace is usable without a fabricated balance or quota`() throws {
        let snapshot = try AmpUsageParser.parse(displayText: """
        Signed in as member@example.test (member)
        **Workspace example:** usage paid by your enterprise - https://ampcode.com/workspaces/example
        """)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity?.loginMethod == "Enterprise")
        #expect(usage.identity?.accountEmail == "member@example.test")
        #expect(usage.detailRow(label: "Workspace example")?.value == "Enterprise")
        let mixed = try AmpUsageParser.parse(displayText: """
        Signed in as member@example.test (member)
        Amp Free: 75% remaining today (resets daily)
        Workspace example: usage paid by your enterprise
        """).toUsageSnapshot()
        #expect(mixed.primary?.usedPercent == 25)
        #expect(mixed.identity?.loginMethod == "Amp Free")
        #expect(mixed.detailRow(label: "Workspace example")?.value == "Enterprise")
    }
}
