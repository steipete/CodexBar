import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct MuseMenuCardModelTests {
    @Test(arguments: [(120, "2h"), (90, "90m"), (1440, "1d"), (300, "5 hours")])
    func `CLI quota details and menu show the same window`(minutes: Int, title: String) throws {
        let body = """
        {"schemaVersion":1,"allowance":{"window":{"usedPercent":20,"windowDurationMins":\(minutes)},
        "weekly":{"usedPercent":15}}}
        """
        let snapshot = try MuseCLIUsage.parse(body)
        let model = try ProviderMenuCardTestFixture.make(
            provider: .muse,
            metadata: #require(ProviderDefaults.metadata[.muse]),
            snapshot: snapshot,
            usageBarsShowUsed: true,
            hidePersonalInfo: false,
            now: snapshot.updatedAt)
        #expect(snapshot.details.first?.rows.map(\.label) == [title, "Weekly"])
        #expect(model.metrics.map(\.title) == [L(title), L("Weekly")])
        #expect(model.metrics.map(\.percent) == [20, 15])
    }

    @Test(arguments: [
        (UsageDataConfidence.estimated, [L("Quota from the selected dev.meta.ai browser team")]),
        (.exact, []),
    ])
    func `browser team quotas are disclosed under the usage bars`(
        confidence: UsageDataConfidence,
        expectedNotes: [String]) throws
    {
        let now = Date(timeIntervalSince1970: 1_790_341_873)
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 15, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: now,
            identity: nil,
            dataConfidence: confidence)
        let metadata = try #require(ProviderDefaults.metadata[.muse])

        let model = ProviderMenuCardTestFixture.make(
            provider: .muse,
            metadata: metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            hidePersonalInfo: false,
            now: now)

        #expect(model.usageNotes == expectedNotes)
    }
}
