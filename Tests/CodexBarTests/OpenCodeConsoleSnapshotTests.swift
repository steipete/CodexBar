import Foundation
import Testing
@testable import CodexBarCore

struct OpenCodeConsoleSnapshotTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test
    func `legacy public initializers and integer reset accessors remain source compatible`() {
        let makeSpend: (Double, Double?, Double?) -> OpenCodeUsageSnapshot.PayAsYouGoUsage =
            OpenCodeUsageSnapshot.PayAsYouGoUsage.init
        let makeQuota: (Double, Double, Int, Int, Date?, OpenCodeUsageSnapshot.PayAsYouGoUsage?, Date)
            -> OpenCodeUsageSnapshot = OpenCodeUsageSnapshot.init
        let spend = makeSpend(3, 20, 4)
        let quota = makeQuota(17, 75, 600, 7200, nil, nil, Self.now)
        let rollingReset: Int = quota.rollingResetInSec
        let weeklyReset: Int = quota.weeklyResetInSec

        #expect(spend.monthlyUsageUSD == 3)
        #expect(spend.monthlyLimitUSD == 20)
        #expect(spend.period == .monthly)
        #expect(rollingReset == 600)
        #expect(weeklyReset == 7200)
    }

    @Test
    func `unknown Console resets remain unknown`() {
        let snapshot = OpenCodeUsageSnapshot(quota: .init(
            hasWeeklyUsage: true,
            hasMonthlyUsage: false,
            rollingUsagePercent: 17,
            weeklyUsagePercent: 75,
            monthlyUsagePercent: 0,
            rollingResetInSec: nil,
            weeklyResetInSec: nil,
            monthlyResetInSec: nil,
            updatedAt: Self.now))

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary?.usedPercent == 17)
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.secondary?.usedPercent == 75)
        #expect(usage.secondary?.resetsAt == nil)
    }

    @Test
    func `missing Console weekly quota does not appear as unused quota`() {
        let snapshot = OpenCodeUsageSnapshot(quota: .init(
            hasWeeklyUsage: false,
            hasMonthlyUsage: false,
            rollingUsagePercent: 17,
            weeklyUsagePercent: 0,
            monthlyUsagePercent: 0,
            rollingResetInSec: 600,
            weeklyResetInSec: nil,
            monthlyResetInSec: nil,
            updatedAt: Self.now))

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary?.usedPercent == 17)
        #expect(usage.primary?.resetsAt == Self.now.addingTimeInterval(600))
        #expect(usage.secondary == nil)
    }

    @Test
    func `zero usage and immediate reset remain valid supplied quota values`() {
        let snapshot = OpenCodeUsageSnapshot(
            rollingUsagePercent: 0,
            weeklyUsagePercent: 0,
            rollingResetInSec: 0,
            weeklyResetInSec: 0,
            updatedAt: Self.now)

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.primary?.resetsAt == Self.now)
        #expect(usage.secondary?.usedPercent == 0)
        #expect(usage.secondary?.resetsAt == Self.now)
    }

    @Test
    func `Console monthly meter supplies Monthly and keeps renewal metadata in the snapshot`() throws {
        let monthlyReset = 29 * 24 * 60 * 60 + 3 * 60 * 60
        let renewsAt = Self.now.addingTimeInterval(TimeInterval(monthlyReset) + 0.5)
        let snapshot = OpenCodeUsageSnapshot(quota: .init(
            hasWeeklyUsage: true,
            hasMonthlyUsage: true,
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: 8,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            monthlyResetInSec: monthlyReset,
            renewsAt: renewsAt,
            updatedAt: Self.now))

        let usage = snapshot.toUsageSnapshot()
        let decoded = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(usage))

        #expect(usage.tertiary?.usedPercent == 8)
        #expect(usage.tertiary?.windowMinutes == 30 * 24 * 60)
        #expect(usage.tertiary?.resetsAt == Self.now.addingTimeInterval(TimeInterval(monthlyReset)))
        #expect(usage.extraRateWindows?.map(\.id) == ["renewal"])
        #expect(usage.extraRateWindows?.first?.window.resetsAt == renewsAt)
        #expect(decoded.extraRateWindows?.map(\.id) == ["renewal"])
        #expect(decoded.extraRateWindows?.first?.window.resetsAt == renewsAt)
    }

    @Test
    func `monthly reset that differs from the renewal date keeps the renewal marker`() {
        let snapshot = OpenCodeUsageSnapshot(quota: .init(
            hasWeeklyUsage: true,
            hasMonthlyUsage: true,
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: 8,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            monthlyResetInSec: 7200,
            renewsAt: Self.now.addingTimeInterval(2_592_000),
            updatedAt: Self.now))

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.tertiary?.usedPercent == 8)
        #expect(usage.extraRateWindows?.map(\.id) == ["renewal"])
    }

    @Test
    func `missing monthly meter keeps the renewal marker`() {
        let renewsAt = Self.now.addingTimeInterval(2_592_000)
        let snapshot = OpenCodeUsageSnapshot(quota: .init(
            hasWeeklyUsage: true,
            hasMonthlyUsage: false,
            rollingUsagePercent: 5,
            weeklyUsagePercent: 16,
            monthlyUsagePercent: 0,
            rollingResetInSec: 5940,
            weeklyResetInSec: 361_440,
            monthlyResetInSec: nil,
            renewsAt: renewsAt,
            updatedAt: Self.now))

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.tertiary == nil)
        #expect(usage.extraRateWindows?.map(\.id) == ["renewal"])
        #expect(usage.extraRateWindows?.first?.window.resetsAt == renewsAt)
    }

    @Test
    func `Console spend keeps its rolling thirty day period`() {
        let snapshot = OpenCodeUsageSnapshot.payAsYouGo(
            .init(monthlyUsageUSD: 3.25, monthlyLimitUSD: nil, balanceUSD: 12.5, period: .last30Days),
            updatedAt: Self.now)

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.providerCost?.used == 3.25)
        #expect(usage.providerCost?.limit == 0)
        #expect(usage.providerCost?.balance == 12.5)
        #expect(usage.providerCost?.period == "Last 30 days")
        #expect(usage.providerCost?.currencyCode == "USD")
    }

    @Test
    func `rolling spend cannot consume a monthly quota`() {
        let payAsYouGo = OpenCodeUsageSnapshot.PayAsYouGoUsage(
            monthlyUsageUSD: 15,
            monthlyLimitUSD: 20,
            balanceUSD: nil,
            period: .last30Days)
        let usage = OpenCodeUsageSnapshot.payAsYouGo(payAsYouGo, updatedAt: Self.now).toUsageSnapshot()

        #expect(payAsYouGo.usedPercent == nil)
        #expect(usage.primary == nil)
        #expect(usage.providerCost?.limit == 0)
    }
}
