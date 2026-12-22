import CodexBarCore
import Foundation
import Testing
@testable import CodexBarWidget

struct KiroWidgetSnapshotTests {
    @Test(arguments: [true, false])
    func `bonus expiry is not a widget reset caption`(hasUsageRows: Bool) throws {
        let now = Date()
        let snapshot = KiroUsageSnapshot(
            planName: "KIRO POWER",
            creditsUsed: 1000,
            creditsTotal: 10000,
            creditsPercent: 10,
            bonusCreditsUsed: 80,
            bonusCreditsTotal: 100,
            bonusExpiryDays: 5,
            resetsAt: now.addingTimeInterval(10 * 24 * 3600),
            updatedAt: now).toUsageSnapshot()
        let usageRows = try [
            ("primary", "Credits", #require(snapshot.primary)),
            ("secondary", "Bonus", #require(snapshot.secondary)),
        ].map { id, title, window in
            WidgetSnapshot.WidgetUsageRowSnapshot(id: id, title: title, percentLeft: window.remainingPercent)
        }
        let entry = WidgetSnapshot.ProviderEntry(
            provider: .kiro,
            updatedAt: now,
            primary: snapshot.primary,
            secondary: snapshot.secondary,
            tertiary: nil,
            usageRows: hasUsageRows ? usageRows : nil,
            creditsRemaining: nil,
            codeReviewRemainingPercent: nil,
            tokenUsage: nil,
            dailyUsage: [])
        let plan = WidgetTilePlan.make(lanes: WidgetTileLane.lanes(for: entry), maxSecondaryLanes: 5)

        #expect(snapshot.secondary?.resetsAt != nil)
        #expect(plan.hero?.id == "secondary")
        #expect(plan.hero?.remainingPercent == 20)
        #expect(WidgetLaneCopy.reset(
            resetsAt: plan.hero?.resetsAt,
            resetDescription: plan.hero?.resetDescription) == nil)
        #expect(plan.lanes.first?.id == "primary")
        #expect(plan.lanes.first?.resetsAt == snapshot.primary?.resetsAt)
    }
}
