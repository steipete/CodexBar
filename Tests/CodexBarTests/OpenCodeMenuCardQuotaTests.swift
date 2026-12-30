import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct OpenCodeMenuCardQuotaTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)
    private static let monthlyReset = 29 * 24 * 60 * 60 + 3 * 60 * 60

    private func makeModel(
        _ snapshot: UsageSnapshot,
        provider: UsageProvider = .opencode,
        hiddenItemIDs: Set<ProviderUsageItemID> = []) throws -> UsageMenuCardView.Model
    {
        let metadata = try #require(ProviderDefaults.metadata[provider])
        return ProviderMenuCardTestFixture.make(
            provider: provider,
            metadata: metadata,
            snapshot: snapshot,
            hidePersonalInfo: false,
            now: Self.now)
            .applyingUsageItemVisibility(hiddenItemIDs: hiddenItemIDs)
    }

    private func makeConsoleQuota(
        monthlyUsagePercent: Double,
        monthlyResetInSec: Int = Self.monthlyReset) -> OpenCodeUsageSnapshot
    {
        OpenCodeUsageSnapshot(quota: .init(
            hasWeeklyUsage: true,
            hasMonthlyUsage: true,
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: monthlyUsagePercent,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            monthlyResetInSec: monthlyResetInSec,
            renewsAt: Self.now.addingTimeInterval(TimeInterval(monthlyResetInSec)),
            updatedAt: Self.now))
    }

    @Test
    func `Console monthly quota renders as Monthly without a duplicate Renews row`() throws {
        let model = try self.makeModel(self.makeConsoleQuota(monthlyUsagePercent: 8).toUsageSnapshot())

        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly", "Monthly"])
        let monthly = try #require(model.metrics.first { $0.id == "tertiary" })
        #expect(monthly.percentLabel == "92% left")
        #expect(monthly.resetText == "Resets in 29d 3h")
    }

    @Test
    func `monthly quota ahead of pace shows deficit and projected run out`() throws {
        let model = try self.makeModel(
            self.makeConsoleQuota(monthlyUsagePercent: 30, monthlyResetInSec: 24 * 24 * 60 * 60).toUsageSnapshot())

        let monthly = try #require(model.metrics.first { $0.id == "tertiary" })
        #expect(monthly.detailLeftText == "10% in deficit")
        #expect(monthly.detailRightText?.hasPrefix("Runs out in") == true)
    }

    @Test
    func `monthly quota below pace shows reserve and lasts to reset`() throws {
        let model = try self.makeModel(
            self.makeConsoleQuota(monthlyUsagePercent: 10, monthlyResetInSec: 24 * 24 * 60 * 60).toUsageSnapshot())

        let monthly = try #require(model.metrics.first { $0.id == "tertiary" })
        #expect(monthly.detailLeftText == "10% in reserve")
        #expect(monthly.detailRightText == "Lasts until reset")
    }

    @Test
    func `OpenCode Go snapshot suppresses the renewal row covered by Monthly`() throws {
        let snapshot = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: 8,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            monthlyResetInSec: Self.monthlyReset,
            renewsAt: Self.now.addingTimeInterval(TimeInterval(Self.monthlyReset)),
            updatedAt: Self.now).toUsageSnapshot()
        let model = try self.makeModel(snapshot, provider: .opencodego)

        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly", "Monthly"])
    }

    @Test
    func `OpenCode Go fractional overlay hides the Renews row covered by Monthly`() throws {
        let localObservedAt = Self.now.addingTimeInterval(0.4)
        let webObservedAt = Self.now.addingTimeInterval(3.2)
        let billingEnd = Self.now.addingTimeInterval(1004)
        let web = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 0,
            weeklyUsagePercent: 1,
            monthlyUsagePercent: 2,
            rollingResetInSec: 200,
            weeklyResetInSec: 300,
            monthlyResetInSec: 1000,
            renewsAt: billingEnd,
            updatedAt: webObservedAt)
        let local = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 1,
            weeklyUsagePercent: 2,
            monthlyUsagePercent: 3,
            rollingResetInSec: 100,
            weeklyResetInSec: 200,
            monthlyResetInSec: 300,
            updatedAt: localObservedAt)

        let model = try self.makeModel(local.applyingWebUsage(web).toUsageSnapshot(), provider: .opencodego)

        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly", "Monthly"])
    }

    @Test
    func `hiding Monthly keeps the matching Renews row visible`() throws {
        let snapshot = OpenCodeGoUsageSnapshot(
            hasMonthlyUsage: true,
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: 8,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            monthlyResetInSec: Self.monthlyReset,
            renewsAt: Self.now.addingTimeInterval(TimeInterval(Self.monthlyReset)),
            updatedAt: Self.now).toUsageSnapshot()

        let model = try self.makeModel(
            snapshot,
            provider: .opencodego,
            hiddenItemIDs: [.metric("tertiary")])

        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly", "Renews"])
    }

    @Test
    func `legacy quota without Monthly keeps the Renews row`() throws {
        let snapshot = OpenCodeUsageSnapshot(
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            renewsAt: Self.now.addingTimeInterval(TimeInterval(Self.monthlyReset)),
            updatedAt: Self.now)
        let model = try self.makeModel(snapshot.toUsageSnapshot())

        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly", "Renews"])
        let renewal = try #require(model.metrics.first { $0.id == "renewal" })
        #expect(renewal.percentLabel == "100% left")
        #expect(renewal.resetText == "Resets in 29d 3h")
    }
}
