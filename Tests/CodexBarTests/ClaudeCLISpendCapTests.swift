import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeCLISpendCapTests {
    @Test
    func `credits only usage is a complete valid panel without invented session quotas`() throws {
        let text = """
        Settings Status Config Usage Stats
        What's contributing to your usage?
        Approximate · sessions on this computer only
        Last 24h · shares overlap
        80% Start fresh when you switch tasks
        Usage credits
        █████ 57% used
        $57.00 / $100.00 spent · Resets Dec 1 (Asia/Calcutta)
        Session
        Estimated cost: $0.0000
        """
        let normalized = text.lowercased().filter { !$0.isWhitespace }
        #expect(ClaudeStatusProbe.usageCaptureIsComplete(normalized))
        #expect(!ClaudeStatusProbe.usageCaptureIsComplete("usagecreditsloadingusagedata"))
        let usage = try ClaudeUsageFetcher.makeSnapshot(from: ClaudeStatusProbe.parse(
            text: text,
            statusText: "\nSettings Status Config Usage Stats\nAccount: synthetic@example.invalid\n"))
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.extraRateWindows.isEmpty)
        #expect(usage.providerCost?.used == 57)
        #expect(usage.providerCost?.limit == 100)
        let percent = try #require(usage.providerCost?.spendLimitWindow?.usedPercent)
        #expect(abs(percent - 57) < 0.0001)
        #expect(throws: ClaudeStatusProbeError.self) {
            try ClaudeStatusProbe.parse(text: "Usage credits\nLoading usage data")
        }
    }

    @Test
    func `earlier credits cannot validate a loading or empty usage panel`() throws {
        let earlier = "Usage credits\n$25 / $100 spent\n"
        for panel in ["Loading usage data", "No usage data"] {
            #expect(throws: ClaudeStatusProbeError.self) {
                try ClaudeStatusProbe.parse(text: earlier + "Settings Status Config Usage Stats\n" + panel)
            }
        }
        let quota = try ClaudeStatusProbe.parse(
            text: earlier + "Settings Status Config Usage Stats\nCurrent session\n12% used")
        #expect(try ClaudeUsageFetcher.makeSnapshot(from: quota).providerCost == nil)
    }

    @Test
    func `trailing status screen keeps the newest usage panel authoritative`() throws {
        let header = "Settings:  Status   Config   Usage"
        let status = "\(header)\nLogin method: Claude Max Account\nAccount: user@example.com\n"
        let quota = "\(header)\nCurrent session\n10% used\nCurrent week (all models)\n20% used\n"
        let snap = try ClaudeStatusProbe.parse(text: quota + status)
        #expect(snap.sessionPercentLeft == 90)
        #expect(snap.weeklyPercentLeft == 80)
        let garbled = "\(header)\nCurretsession\n30% used"
        #expect(ClaudeStatusProbe.trimToLatestUsagePanel(quota + garbled + "\n" + status) == garbled)
        for newer in ["Loading usage data", "No usage data"] {
            #expect(throws: ClaudeStatusProbeError.self) {
                try ClaudeStatusProbe.parse(text: quota + "\(header)\n\(newer)\n" + status)
            }
        }
    }

    @Test
    func `newest invalid or incomplete spend frame never falls back to stale amounts`() {
        let old = "Usage credits\n$25.00 / $100.00 spent\n"
        #expect(ClaudeCLISpendCapParser.parse(old + "Usage credits\n€40.00 / €100.00 spent") == nil)
        #expect(ClaudeCLISpendCapParser.parse(old + "Usage credits\nLoading usage") == nil)
    }

    @Test
    func `newest valid spend frame wins over an older invalid frame`() throws {
        let cost = try #require(ClaudeCLISpendCapParser.parse(
            "Usage credits\n€40.00 / €100.00 spent\nUsage credits\n$42.00 / $1,000.00 spent"))
        #expect(cost.used == 42)
        #expect(cost.limit == 1000)
        #expect(cost.currencyCode == "USD")
    }

    @Test
    func `CLI cap enrichment preserves quota and rejects an unsupported currency`() throws {
        let quota = "Current session\n12% used\nCurrent week (all models)\n25% used\n"
        let valid = try ClaudeStatusProbe.parse(text: quota + "Usage credits\n$42 / $100 spent")
        let drifted = try ClaudeStatusProbe.parse(text: quota + "Usage credits\nCA$42 / CA$100 spent")
        let usage = try ClaudeUsageFetcher.makeSnapshot(from: valid)
        #expect(usage.providerCost?.used == 42)
        #expect(usage.primary?.usedPercent == 12)
        #expect(try ClaudeUsageFetcher.makeSnapshot(from: drifted).providerCost == nil)
    }
}
