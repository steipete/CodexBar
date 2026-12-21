import Foundation
import Testing
@testable import CodexBarCore

struct FreebuffUsageSnapshotTests {
    @Test
    func `primary row is daily hours`() {
        let snapshot = FreebuffUsageSnapshot(
            dailyLimit: 20,
            dailySpent: 5,
            dailyRemaining: 15,
            dailyResetAt: Date(timeIntervalSince1970: 1_790_000_000),
            accessTier: "limited")

        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(usage.primary?.resetDescription == nil)
        #expect(usage.identity?.providerID == .freebuff)
    }

    @Test
    func `percent clamps at 100`() {
        let snapshot = FreebuffUsageSnapshot(dailyLimit: 20, dailySpent: 40, dailyRemaining: 0)
        #expect(snapshot.toUsageSnapshot().primary?.usedPercent == 100)
    }

    @Test
    func `wallet shows hours in login method only`() {
        let snapshot = FreebuffUsageSnapshot(
            dailyLimit: 25,
            dailySpent: 5,
            dailyRemaining: 20,
            walletBalance: 50,
            accessTier: "limited")

        let usage = snapshot.toUsageSnapshot()
        #expect(usage.secondary == nil)
        #expect(usage.identity?.loginMethod?.contains("10 hrs in wallet") == true)
    }

    @Test
    func `active session appears in login method`() {
        let expiresAt = Date(timeIntervalSince1970: 1_790_000_000)
        let active = FreebuffUsageSnapshot(
            accessTier: "limited",
            sessionStatus: "active",
            sessionExpiresAt: expiresAt)
        let usage = active.toUsageSnapshot()
        #expect(usage.identity?.loginMethod?.contains("session until") == true)

        let inactive = FreebuffUsageSnapshot(
            accessTier: "limited",
            sessionStatus: "none",
            sessionExpiresAt: expiresAt)
        #expect(inactive.toUsageSnapshot().identity?.loginMethod?.contains("session") == false)
    }

    @Test
    func `tier is capitalised`() {
        let snapshot = FreebuffUsageSnapshot(accessTier: "limited")
        #expect(snapshot.toUsageSnapshot().identity?.loginMethod == "Limited")
    }

    @Test
    func `missing daily block has no primary window and keeps tier`() {
        let snapshot = FreebuffUsageSnapshot(accessTier: "limited")
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.identity?.loginMethod == "Limited")
    }

    @Test
    func `detail rows show daily hours converted from freebucks`() {
        let snapshot = FreebuffUsageSnapshot(
            dailyLimit: 25,
            dailySpent: 10,
            dailyRemaining: 15,
            accessTier: "limited")

        let usage = snapshot.toUsageSnapshot()
        let rows = usage.details.flatMap(\.rows)
        #expect(usage.details.first?.title == "Hours")
        let daily = rows.first { $0.label == "Daily hours" }
        #expect(daily?.value == "2 / 5 hrs used")
        let remaining = rows.first { $0.label == "Daily hours remaining" }
        #expect(remaining?.value == "3 hrs")
    }

    @Test
    func `fractional hours are rounded to one decimal`() {
        let snapshot = FreebuffUsageSnapshot(dailyLimit: 200, dailySpent: 3, dailyRemaining: 197)
        let rows = snapshot.toUsageSnapshot().details.flatMap(\.rows)
        #expect(rows.first?.value == "0.6 / 40 hrs used")
        #expect(rows.last?.value == "39.4 hrs")
    }

    @Test
    func `no detail rows without daily counts`() {
        let snapshot = FreebuffUsageSnapshot(accessTier: "limited")
        #expect(snapshot.toUsageSnapshot().details.isEmpty)
    }

    @Test
    func `no weekly bar is invented`() {
        let snapshot = FreebuffUsageSnapshot(
            dailyLimit: 25,
            dailySpent: 1,
            dailyRemaining: 24,
            walletBalance: 10,
            accessTier: "limited")
        #expect(snapshot.toUsageSnapshot().secondary == nil)
    }
}
