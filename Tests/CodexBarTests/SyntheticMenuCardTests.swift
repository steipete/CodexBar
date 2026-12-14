import CodexBarCore
import Foundation
import SwiftUI
import Testing
@testable import CodexBar

struct SyntheticMenuCardTests {
    private static func makeModel(
        primary: RateWindow?,
        secondary: RateWindow? = nil,
        providerCost: ProviderCostSnapshot? = nil,
        showUsed: Bool = false,
        now: Date) throws -> UsageMenuCardView.Model
    {
        let identity = ProviderIdentitySnapshot(
            providerID: .synthetic,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: nil)
        let snapshot = UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: nil,
            providerCost: providerCost,
            updatedAt: now,
            identity: identity)
        let metadata = try #require(ProviderDefaults.metadata[.synthetic])
        return UsageMenuCardView.Model.make(.init(
            provider: .synthetic,
            metadata: metadata,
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
            hidePersonalInfo: false,
            now: now))
    }

    @Test
    func `regeneration rows prefer window percentages and fall back to weekly credit amounts`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = now.addingTimeInterval(3600)
        let primary = RateWindow(
            usedPercent: 1, windowMinutes: 300, resetsAt: reset, resetDescription: nil, nextRegenPercent: 10)
        let cost = ProviderCostSnapshot(
            used: 3,
            limit: 100,
            currencyCode: "USD",
            period: "Weekly",
            resetsAt: reset,
            nextRegenAmount: 4,
            updatedAt: now)
        let cases: [(tick: Double?, showUsed: Bool, left: [String], right: String)] = [
            (2, false, ["100% after next regen", "97% after next regen"], "Full in ~3 regens"),
            (nil, true, ["0% used after next regen", "1% used after next regen"], "Full in ~1 regen"),
            (0, false, ["100% after next regen", "99% after next regen"], "Full in ~1 regen"),
        ]
        for row in cases {
            let weekly = RateWindow(
                usedPercent: 5,
                windowMinutes: 10080,
                resetsAt: reset,
                resetDescription: nil,
                nextRegenPercent: row.tick)
            let model = try Self.makeModel(
                primary: primary, secondary: weekly, providerCost: cost, showUsed: row.showUsed, now: now)
            #expect(model.metrics.map(\.id) == ["primary", "secondary"])
            #expect(model.metrics.map(\.percent) == (row.showUsed ? [1, 5] : [99, 95]))
            #expect(model.metrics.map(\.resetText) == ["Regenerates in 1h", "Regenerates in 1h"])
            #expect(model.metrics.map(\.detailLeftText) == row.left)
            #expect(model.metrics.map(\.detailRightText) == ["Near full", row.right])
        }
    }

    @Test
    func `weekly percentage quota shows regeneration without credit amounts`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let weekly = RateWindow(
            usedPercent: 5,
            windowMinutes: nil,
            resetsAt: now.addingTimeInterval(3600),
            resetDescription: nil,
            nextRegenPercent: 2)
        let model = try Self.makeModel(primary: nil, secondary: weekly, now: now)
        let metric = try #require(model.metrics.first(where: { $0.id == "secondary" }))

        #expect(metric.percent == 95)
        #expect(metric.title == "Weekly quota")
        #expect(metric.resetText?.hasPrefix("Regenerates") == true)
        #expect(metric.detailLeftText == "97% after next regen")
        #expect(metric.detailRightText == "Full in ~3 regens")
    }

    @Test
    func `rolling regen text uses parsed tickPercent not hardcoded fallback`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let primary = RateWindow(
            usedPercent: 50,
            windowMinutes: 300,
            resetsAt: now.addingTimeInterval(900),
            resetDescription: nil,
            nextRegenPercent: 2)
        let model = try Self.makeModel(primary: primary, now: now)
        let metric = try #require(model.metrics.first)
        // 50% used / 2% per tick = 25 ticks to full.
        #expect(metric.detailRightText == "Full in ~25 regens")
        #expect(metric.detailLeftText == "52% after next regen")
    }

    @Test
    func `rolling regen omits Synthetic-specific text when tickPercent is missing`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let primary = RateWindow(
            usedPercent: 50,
            windowMinutes: 300,
            resetsAt: now.addingTimeInterval(900),
            resetDescription: nil,
            nextRegenPercent: nil)
        let model = try Self.makeModel(primary: primary, now: now)
        let metric = try #require(model.metrics.first)
        // Without nextRegenPercent we no longer assert a regen-specific label;
        // the renderer must not fabricate ticks-to-full from a guessed rate.
        #expect(metric.detailRightText?.contains("regen") != true)
    }

    @Test
    func `weekly regen text near full reports both labels consistently`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let secondary = RateWindow(
            usedPercent: 1,
            windowMinutes: 10080,
            resetsAt: now.addingTimeInterval(3600),
            resetDescription: nil)
        let cost = ProviderCostSnapshot(
            used: 0.36,
            limit: 36,
            currencyCode: "USD",
            period: "Weekly",
            resetsAt: now.addingTimeInterval(3600),
            nextRegenAmount: 0.72,
            updatedAt: now)
        let model = try Self.makeModel(
            primary: nil,
            secondary: secondary,
            providerCost: cost,
            now: now)
        let weekly = try #require(model.metrics.first(where: { $0.id == "secondary" }))
        // used=$0.36 / nextRegen=$0.72 = 0.5 ticks → between 0.1 and 1.5 → "Full in ~1 regen".
        #expect(weekly.detailRightText == "Full in ~1 regen")
        // remaining 99% + 2% next regen caps at 100% → "100% after next regen".
        #expect(weekly.detailLeftText == "100% after next regen")
    }
}
