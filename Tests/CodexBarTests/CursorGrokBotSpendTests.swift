#if os(macOS)
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct CursorGrokBotSpendTests {
    @Test
    func `grok bot spend sums real charged cents of grok-bot events only`() throws {
        let page = try JSONDecoder().decode(CursorUsageEventsPage.self, from: Data(Self.includedFixture.utf8))
        let spend = try #require(CursorUsageEventsFetcher.grokBotSpend(from: page.usageEventsDisplay))
        #expect(spend == CursorGrokBotSpend(chargedUSD: 0, requests: 3))
        #expect(CursorUsageEventsFetcher.grokBotSpend(from: page.usageEventsDisplay.filter {
            !$0.isGrokBotModel
        }) == nil)
    }

    @Test
    func `grok bot spend accumulates paid charges across grok-bot model variants`() {
        let events = [
            CursorUsageEvent(
                timestampMS: 1_796_137_614_535,
                model: "grok-bot-default",
                tokenUsage: nil,
                chargedCents: 45),
            CursorUsageEvent(
                timestampMS: 1_796_137_714_535,
                model: "Grok-Bot-Automation",
                tokenUsage: nil,
                chargedCents: 80),
            CursorUsageEvent(
                timestampMS: 1_796_137_814_535,
                model: "grok-botanical-synthetic",
                tokenUsage: nil,
                chargedCents: 999),
            CursorUsageEvent(
                timestampMS: 1_796_137_914_535,
                model: "synthetic-model",
                tokenUsage: nil,
                chargedCents: 250),
        ]

        let spend = CursorUsageEventsFetcher.grokBotSpend(from: events)
        #expect(spend == CursorGrokBotSpend(chargedUSD: 1.25, requests: 2))
    }

    @Test
    func `grok bot spend fails closed when any valid grok-bot event omits charged cents`() {
        let events = [
            CursorUsageEvent(
                timestampMS: 1_796_137_614_535,
                model: "grok-bot-default",
                tokenUsage: nil,
                chargedCents: 25),
            CursorUsageEvent(
                timestampMS: 1_796_137_714_535,
                model: "grok-bot-automation",
                tokenUsage: nil,
                chargedCents: nil),
        ]

        #expect(CursorUsageEventsFetcher.grokBotSpend(from: events) == nil)
    }

    @Test
    func `grok bot spend ignores events with missing or non-positive timestamps`() {
        let events = [
            CursorUsageEvent(timestampMS: nil, model: "grok-bot-default", tokenUsage: nil, chargedCents: 50),
            CursorUsageEvent(timestampMS: 0, model: "grok-bot-default", tokenUsage: nil, chargedCents: 50),
        ]

        #expect(CursorUsageEventsFetcher.grokBotSpend(from: events) == nil)
    }

    @Test
    func `local JSON cache preserves grok bot spend and request counts`() throws {
        let cache = try CursorJSONTestFixtures.Cache()
        defer { cache.remove() }
        try cache.write(CursorJSONTestFixtures.document([
            [
                "usageEventId": "synthetic-grok-1",
                "conversationId": "synthetic-conversation",
                "timestamp": "1794564000000",
                "model": "grok-bot-default",
                "chargedCents": 15,
            ],
            [
                "usageEventId": "synthetic-grok-2",
                "conversationId": "synthetic-conversation",
                "timestamp": "1794564100000",
                "model": "grok-bot-automation",
                "chargedCents": 0,
            ],
            CursorJSONTestFixtures.event(id: "synthetic-regular-1", charged: 50),
        ]))

        let since = Date(timeIntervalSince1970: 1_794_500_000)
        let result = CursorLocalJSONReader.load(
            home: cache.home,
            since: since,
            until: CursorJSONTestFixtures.now,
            calendar: CursorJSONTestFixtures.calendar)
        guard case let .report(report) = result else {
            Issue.record("Expected local JSON report")
            return
        }
        #expect(report.grokBot == CursorGrokBotSpend(chargedUSD: 0.15, requests: 2))
    }

    @Test
    func `menu card formats grok bot spend respects tokensOnly and updates height fingerprint`() throws {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let metadata = try #require(ProviderDefaults.metadata[.cursor])
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 74, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: now)

        func makeModel(grokBot: CursorGrokBotSpend?, showCost: Bool = true) -> UsageMenuCardView.Model {
            let tokenSnapshot = CostUsageTokenSnapshot(
                sessionTokens: 0,
                sessionCostUSD: 0,
                last30DaysTokens: 0,
                last30DaysCostUSD: 0,
                historyDays: 30,
                meteredCostUSD: grokBot?.chargedUSD ?? 0,
                cursorGrokBot: grokBot,
                costProvenance: .vendorMetered,
                daily: [],
                updatedAt: now)
            return UsageMenuCardView.Model.make(.init(
                provider: .cursor,
                metadata: metadata,
                snapshot: snapshot,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: tokenSnapshot,
                tokenError: nil,
                account: AccountInfo(email: "user@example.com", plan: "Cursor super"),
                isRefreshing: false,
                lastError: nil,
                usageBarsShowUsed: true,
                resetTimeDisplayStyle: .countdown,
                tokenCostUsageEnabled: showCost,
                showOptionalCreditsAndExtraUsage: true,
                hidePersonalInfo: false,
                now: now))
        }

        let absent = makeModel(grokBot: nil)
        let singular = makeModel(grokBot: CursorGrokBotSpend(chargedUSD: 1.25, requests: 1))
        let plural = makeModel(grokBot: CursorGrokBotSpend(chargedUSD: 0, requests: 3))

        #expect(absent.tokenUsage?.grokBotLine == nil)
        #expect(singular.tokenUsage?.grokBotLine == "Grok Bot: $1.25 charged · 1 request (last 30 days)")
        #expect(plural.tokenUsage?.grokBotLine == "Grok Bot: $0.00 charged · 3 requests (last 30 days)")
        #expect(absent.heightFingerprint(section: "card") != singular.heightFingerprint(section: "card"))
    }

    @Test
    func `CLI cost text and JSON payload surface cursorGrokBot when present`() throws {
        let now = Date(timeIntervalSince1970: 1_796_200_000)
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 0,
            sessionCostUSD: 0,
            last30DaysTokens: 0,
            last30DaysCostUSD: 0,
            historyDays: 30,
            meteredCostUSD: 0,
            cursorGrokBot: CursorGrokBotSpend(chargedUSD: 0, requests: 3),
            costProvenance: .vendorMetered,
            daily: [],
            updatedAt: now)

        let text = CodexBarCLI.renderCostText(
            provider: .cursor,
            snapshot: snapshot,
            useColor: false)
        #expect(text.contains("Grok Bot: $0.00 charged · 3 requests (last 30 days)"))

        let payload = CodexBarCLI.makeCostPayload(
            provider: .cursor,
            snapshot: snapshot,
            error: nil)
        #expect(payload.cursorGrokBot == CursorGrokBotSpend(chargedUSD: 0, requests: 3))
    }

    private static let includedFixture = #"""
    {
      "totalUsageEventsCount": 5,
      "usageEventsDisplay": [
        {
          "timestamp": "1796137614535",
          "model": "grok-bot-automation",
          "kind": "USAGE_EVENT_KIND_INCLUDED_IN_PRO",
          "customSubscriptionName": "super",
          "usageBasedCosts": "$0.00",
          "isTokenBasedCall": false,
          "owningUser": "<redacted>",
          "cursorTokenFee": 0,
          "isChargeable": false,
          "serviceAccountId": "<redacted>",
          "isHeadless": false,
          "chargedCents": 0,
          "conversationId": "sand-subagent-1",
          "subscriptionProductId": "super",
          "usageEventId": "synthetic-event-1",
          "usageType": "included"
        },
        {
          "timestamp": "1796117945621",
          "model": "grok-bot-default",
          "kind": "USAGE_EVENT_KIND_INCLUDED_IN_PRO",
          "customSubscriptionName": "super",
          "usageBasedCosts": "$0.00",
          "isTokenBasedCall": false,
          "owningUser": "<redacted>",
          "cursorTokenFee": 0,
          "isChargeable": false,
          "serviceAccountId": "<redacted>",
          "isHeadless": false,
          "chargedCents": 0,
          "conversationId": "synthetic-conv-2",
          "subscriptionProductId": "super",
          "usageEventId": "synthetic-event-2",
          "usageType": "included"
        },
        {
          "timestamp": "1796065393562",
          "model": "synthetic-other-model",
          "kind": "USAGE_EVENT_KIND_INCLUDED_IN_PRO",
          "customSubscriptionName": "super",
          "usageBasedCosts": "$0.00",
          "isTokenBasedCall": false,
          "owningUser": "<redacted>",
          "cursorTokenFee": 0,
          "isChargeable": false,
          "serviceAccountId": "<redacted>",
          "isHeadless": false,
          "chargedCents": 0,
          "conversationId": "synthetic-conv-3",
          "subscriptionProductId": "super",
          "usageEventId": "synthetic-event-3",
          "usageType": "included"
        },
        {
          "timestamp": "1796032632323",
          "model": "claude-sonnet-4",
          "kind": "USAGE_EVENT_KIND_INCLUDED_IN_PRO",
          "customSubscriptionName": "super",
          "usageBasedCosts": "$0.00",
          "isTokenBasedCall": false,
          "owningUser": "<redacted>",
          "cursorTokenFee": 0,
          "isChargeable": false,
          "serviceAccountId": "<redacted>",
          "isHeadless": false,
          "chargedCents": 0,
          "conversationId": "synthetic-conv-4",
          "subscriptionProductId": "super",
          "usageEventId": "synthetic-event-4",
          "usageType": "included"
        },
        {
          "timestamp": "1796117929565",
          "model": "grok-bot-default",
          "kind": "USAGE_EVENT_KIND_INCLUDED_IN_PRO",
          "customSubscriptionName": "super",
          "usageBasedCosts": "$0.00",
          "isTokenBasedCall": false,
          "owningUser": "<redacted>",
          "cursorTokenFee": 0,
          "isChargeable": false,
          "serviceAccountId": "<redacted>",
          "isHeadless": false,
          "chargedCents": 0,
          "conversationId": "synthetic-conv-2",
          "subscriptionProductId": "super",
          "usageEventId": "synthetic-event-5",
          "usageType": "included"
        }
      ]
    }
    """#
}
#endif
