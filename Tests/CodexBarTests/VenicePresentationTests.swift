import AppKit
import SwiftUI
import Testing
import XCTest
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct VenicePresentationTests {
    static let now = Date(timeIntervalSince1970: 1_788_000_000)

    static func snapshot() throws -> UsageSnapshot {
        try VeniceWebUsageFetcher.snapshot(fromClaims: [
            "exp": self.now.timeIntervalSince1970 + 3600,
            "userType": "MAX",
            "veniceCredits": 40500,
            "bundledCreditsUsage": [
                "usedThisCycle": 30000, "monthlyRefillCredits": 22500,
                "availableCredits": 40000, "tierCap": 67500,
                "nextRefillAt": (self.now.timeIntervalSince1970 + 86400) * 1000,
            ],
        ], now: self.now)
    }

    static func model(snapshot: UsageSnapshot?, extras: Bool) throws -> UsageMenuCardView.Model {
        UsageMenuCardView.Model.make(.init(
            provider: .venice,
            metadata: VeniceProviderDescriptor.descriptor.metadata,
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
            showOptionalCreditsAndExtraUsage: extras,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: snapshot?.updatedAt ?? self.now))
    }

    @Test(arguments: [false, true])
    func `banked credits remain visible without an exhausted quota`(extras: Bool) throws {
        let snapshot = try Self.snapshot()
        let model = try Self.model(snapshot: snapshot, extras: extras)
        #expect(model.placeholder == nil)
        #expect(model.metrics.isEmpty)
        let rows = model.providerDetails.flatMap(\.rows)
        #expect(rows.first { $0.label == "Subscription credits available" }?.value == "40,000")
        let spending = try #require(rows.first { $0.label == "Used this cycle" })
        #expect(spending.value == "30,000")
        #expect(spending.secondaryValue == "Monthly refill: 22,500")
        #expect(spending.progress?.usedPercent == 30000.0 / 22500 * 100)
        #expect(snapshot.subscriptionRenewsAt == nil)
        let card = CLICardsRenderer.makeCard(CLICardBuildInput(
            provider: .venice,
            snapshot: snapshot,
            credits: nil,
            source: "web",
            status: nil,
            notes: [],
            useColor: false,
            resetStyle: .countdown,
            weeklyWorkDays: nil,
            now: Self.now))
        let output = CLICardsRenderer.render(cards: [card], failures: [], terminalWidth: 100, useColor: false)
        #expect(output.contains("40,000"))
        #expect(!output.contains("0% left"))
    }

    @Test
    func `prepaid API balance shows no usage bar in the menu or the CLI`() async throws {
        let snapshot = try await VenicePluginGoldenTests.fetch("""
        {"canConsume":true,"consumptionCurrency":"USD","balances":{"diem":null,"usd":12.34}}
        """)
        let model = try Self.model(snapshot: snapshot, extras: false)
        #expect(model.placeholder == nil)
        #expect(model.metrics.isEmpty)
        #expect(model.providerDetails.flatMap(\.rows).first { $0.label == "Balance" }?.value == "$12.34")
        let input = CLICardBuildInput(
            provider: .venice,
            snapshot: snapshot,
            credits: nil,
            source: "api",
            status: nil,
            notes: [],
            useColor: false,
            resetStyle: .countdown,
            weeklyWorkDays: nil,
            now: Self.now)
        let card = CLICardsRenderer.makeCard(input)
        let output = CLICardsRenderer.render(cards: [card], failures: [], terminalWidth: 100, useColor: false)
        #expect(output.contains("$12.34"))
        #expect(!output.contains("%"))
        let rows = CLICardsBriefRenderer.makeRows(cards: [CLICardsRenderer.makeCard(input, layout: .brief)])
        let brief = CLICardsBriefRenderer.render(
            rows: rows, failures: [], terminalWidth: 100, useColor: false, now: Self.now)
        #expect(brief.contains("$12.34"))
        #expect(!brief.contains("%"))
    }

    @Test
    func `blocked API balance is an amount rather than a reset time`() async throws {
        let snapshot = try await VenicePluginGoldenTests.fetch("""
        {"canConsume":false,"consumptionCurrency":"USD","balances":{"diem":null,"usd":0.09549}}
        """)
        let metric = try #require(Self.model(snapshot: snapshot, extras: false).metrics.first)
        #expect(metric.percent == 0)
        #expect(metric.resetText == "$0.10")
    }
}
