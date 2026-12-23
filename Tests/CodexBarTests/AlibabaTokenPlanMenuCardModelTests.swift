import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct AlibabaTokenPlanMenuCardModelTests {
    @Test
    func `Personal rolling windows use duration labels`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = AlibabaTokenPlanUsageSnapshot(
            planName: "Pro",
            usedQuota: nil,
            totalQuota: nil,
            remainingQuota: nil,
            resetsAt: nil,
            fiveHourUsedPercent: 0,
            fiveHourTotalQuota: 100,
            weeklyUsedPercent: 10,
            weeklyTotalQuota: 200,
            updatedAt: now)
            .toUsageSnapshot()
        let metadata = try #require(ProviderDefaults.metadata[.alibabatokenplan])

        let model = ProviderMenuCardTestFixture.make(
            provider: .alibabatokenplan,
            metadata: metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            hidePersonalInfo: false,
            now: now)

        #expect(model.metrics.compactMap(\.detailText) == ["0 / 100 credits used", "20 / 200 credits used"])
        #expect(model.metrics.compactMap(\.resetText).isEmpty)
        #expect(model.metrics.map(\.title) == ["5-hour", "7-day"])
    }

    @Test
    func `monthly quota shows deficit and run out details`() throws {
        let now = Date(timeIntervalSince1970: 10_368_000) // 1970-05-01T00:00:00Z
        let snapshot = AlibabaTokenPlanUsageSnapshot(
            planName: "TOKEN PLAN",
            usedQuota: 900,
            totalQuota: 1000,
            remainingQuota: nil,
            resetsAt: now.addingTimeInterval(6 * 24 * 3600),
            updatedAt: now)
            .toUsageSnapshot()
        let metadata = try #require(ProviderDefaults.metadata[.alibabatokenplan])

        let model = ProviderMenuCardTestFixture.make(
            provider: .alibabatokenplan,
            metadata: metadata,
            snapshot: snapshot,
            hidePersonalInfo: false,
            now: now)

        #expect(model.metrics.map(\.title) == ["Credits"])
        let monthly = try #require(model.metrics.first { $0.id == "primary" })
        #expect(monthly.percentLabel == "10% left")
        #expect(monthly.detailText == "900 / 1,000 credits used")
        #expect(monthly.detailLeftText == "10% in deficit")
        #expect(monthly.detailRightText == "Runs out in 2d 16h")
        #expect(monthly.pacePercent == 20)
        #expect(monthly.paceOnTop == false)
    }
}
