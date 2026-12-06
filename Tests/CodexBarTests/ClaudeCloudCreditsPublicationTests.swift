import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct ClaudeCloudCreditsPublicationTests {
    private static let payload = Data(#"""
    {"five_hour":{"utilization":12},"seven_day":{"utilization":34},
     "extra_usage":{"is_enabled":true,"monthly_limit":2000,"used_credits":500},
     "iguana_necktie":{"limit_dollars":100,"used_dollars":25,"remaining_dollars":75,
                       "resets_at":"2099-11-05T07:59:00Z","locked_reason":null}}
    """#.utf8)

    @Test
    func `OAuth publishes cloud dollars separately from quota and spend`() throws {
        let usage = try ClaudeUsageFetcher._mapOAuthUsageForTesting(Self.payload)
        let snapshot = ClaudeOAuthFetchStrategy._snapshotForTesting(from: usage)
        #expect(snapshot.primary?.usedPercent == 12)
        #expect(snapshot.secondary?.usedPercent == 34)
        #expect(snapshot.providerCost?.used == 5)
        #expect(snapshot.providerCost?.limit == 20)
        let row = try #require(snapshot.details.first { $0.title == "Cloud credits" }?.rows.first)
        #expect(row.label == "Cloud credits")
        #expect(row.usageValue == 75)
        #expect(row.progress?.used == 25)
        #expect(row.progress?.total == 100)
    }

    @MainActor
    @Test
    func `menu exposes cloud credits as an independently visible balance`() throws {
        let usage = try ClaudeUsageFetcher._mapOAuthUsageForTesting(Self.payload)
        let model = try Self.menuModel(ClaudeOAuthFetchStrategy._snapshotForTesting(from: usage))
        #expect(model.usageItemDescriptors.contains {
            $0.id == .detailSection("Cloud credits") && $0.title == "Cloud credits"
        })
    }

    @Test
    func `cloud balances never change CLI quota pacing`() throws {
        let now = Date(timeIntervalSince1970: 1_790_812_800)
        var object = try #require(JSONSerialization.jsonObject(with: Self.payload) as? [String: Any])
        object["seven_day"] = ["utilization": 34, "resets_at": now.addingTimeInterval(3 * 86400).ISO8601Format()]
        var snapshots: [UsageSnapshot] = []
        for _ in 0..<2 {
            let data = try JSONSerialization.data(withJSONObject: object)
            let usage = try ClaudeUsageFetcher._mapOAuthUsageForTesting(data)
            snapshots.append(ClaudeOAuthFetchStrategy._snapshotForTesting(from: usage))
            object.removeValue(forKey: "iguana_necktie")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let pace = try snapshots.map {
            try encoder.encode(#require(CLIRenderer.providerPacePayload(provider: .claude, snapshot: $0, now: now)))
        }
        #expect(pace[0] == pace[1])
        #expect(snapshots[0].primary == snapshots[1].primary)
        #expect(snapshots[0].secondary == snapshots[1].secondary)
        #expect(snapshots[0].extraRateWindows == snapshots[1].extraRateWindows)
    }

    private static func menuModel(_ snapshot: UsageSnapshot) throws -> UsageMenuCardView.Model {
        try UsageMenuCardView.Model.make(.init(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            usesLiveSubtitle: false,
            now: snapshot.updatedAt))
    }
}
