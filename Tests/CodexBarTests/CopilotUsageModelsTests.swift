import Foundation
import Testing
@testable import CodexBarCore

struct CopilotUsageModelsTests {
    @Test
    func `decodes quota snapshots payload`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 500,
                    remaining: 450,
                    percent: 90),
                "chat": CopilotUsageFixture.quota("chat", entitlement: 300, remaining: 150, percent: 50),
            ],
            fields: ["assigned_date": "2025-01-01", "quota_reset_date": "2025-02-01"]))

        #expect(response.copilotPlan == "free")
        #expect(response.assignedDate == "2025-01-01")
        #expect(response.quotaResetDate == "2025-02-01")
        #expect(response.quotaSnapshots.premiumInteractions?.remaining == 450)
        #expect(response.quotaSnapshots.chat?.remaining == 150)
    }

    @Test
    func `decodes chat only quota snapshots payload`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 200, remaining: 75, percent: 37.5),
            ]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat?.quotaId == "chat")
        #expect(response.quotaSnapshots.chat?.entitlement == 200)
        #expect(response.quotaSnapshots.chat?.remaining == 75)
    }

    @Test
    func `preserves missing date fields as nil`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 200, remaining: 75, percent: 37.5),
            ]))

        #expect(response.assignedDate == nil)
        #expect(response.quotaResetDate == nil)
    }

    @Test
    func `preserves explicit empty date fields`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 200, remaining: 75, percent: 37.5),
            ],
            fields: ["assigned_date": "", "quota_reset_date": ""]))

        #expect(response.assignedDate?.isEmpty == true)
        #expect(response.quotaResetDate?.isEmpty == true)
    }

    @Test
    func `uses free plan reset date when quota reset date is missing`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "individual",
            fields: [
                "monthly_quotas": ["chat": 50, "completions": 2000],
                "limited_user_quotas": ["chat": 40, "completions": 1800],
                "limited_user_reset_date": "2026-02-01",
            ]))

        #expect(response.quotaResetDate == "2026-02-01")
    }

    @Test
    func `uses free plan reset date when quota reset date is empty`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "individual",
            fields: [
                "monthly_quotas": ["chat": 50],
                "limited_user_quotas": ["chat": 40],
                "quota_reset_date": "",
                "limited_user_reset_date": "2026-02-01",
            ]))

        #expect(response.quotaResetDate == "2026-02-01")
    }

    @Test
    func `quota reset date takes priority over free plan reset date`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "individual",
            fields: [
                "monthly_quotas": ["chat": 50],
                "limited_user_quotas": ["chat": 40],
                "quota_reset_date": "2026-03-01",
                "limited_user_reset_date": "2026-02-01",
            ]))

        #expect(response.quotaResetDate == "2026-03-01")
    }

    @Test
    func `malformed free plan reset date does not fail decoding`() throws {
        for resetDate: Any in [20_260_201, ""] {
            let response = try Self.decodeFixture(CopilotUsageFixture.data(
                plan: "individual",
                fields: [
                    "monthly_quotas": ["chat": 50, "completions": 2000],
                    "limited_user_quotas": ["chat": 40, "completions": 1800],
                    "limited_user_reset_date": resetDate,
                ]))

            #expect(response.quotaResetDate == nil)
            #expect(response.quotaSnapshots.premiumInteractions?.remaining == 1800)
            #expect(response.quotaSnapshots.chat?.remaining == 40)
        }
    }

    @Test
    func `decodes monthly and limited quota payload`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            fields: [
                "monthly_quotas": ["chat": "500", "completions": 300],
                "limited_user_quotas": ["chat": 125, "completions": "75"],
            ]))

        #expect(response.quotaSnapshots.premiumInteractions?.quotaId == "completions")
        #expect(response.quotaSnapshots.premiumInteractions?.entitlement == 300)
        #expect(response.quotaSnapshots.premiumInteractions?.remaining == 75)
        #expect(response.quotaSnapshots.premiumInteractions?.percentRemaining == 25)

        #expect(response.quotaSnapshots.chat?.quotaId == "chat")
        #expect(response.quotaSnapshots.chat?.entitlement == 500)
        #expect(response.quotaSnapshots.chat?.remaining == 125)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 25)
    }

    @Test
    func `does not assume full quota when limited quotas are missing`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            fields: ["monthly_quotas": ["chat": 500, "completions": 300]]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat == nil)
    }

    @Test
    func `computes monthly fallback per quota only when limited value exists`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            fields: ["monthly_quotas": ["chat": 500, "completions": 300], "limited_user_quotas": ["completions": 60]]))

        #expect(response.quotaSnapshots.premiumInteractions?.quotaId == "completions")
        #expect(response.quotaSnapshots.premiumInteractions?.entitlement == 300)
        #expect(response.quotaSnapshots.premiumInteractions?.remaining == 60)
        #expect(response.quotaSnapshots.premiumInteractions?.percentRemaining == 20)
        #expect(response.quotaSnapshots.chat == nil)
    }

    @Test
    func `merges direct and monthly fallback lanes when direct is partial`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 200, remaining: 75, percent: 37.5),
            ],
            fields: [
                "monthly_quotas": ["chat": 500, "completions": 300],
                "limited_user_quotas": ["chat": 125, "completions": 60],
            ]))

        #expect(response.quotaSnapshots.chat?.quotaId == "chat")
        #expect(response.quotaSnapshots.chat?.entitlement == 200)
        #expect(response.quotaSnapshots.chat?.remaining == 75)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 37.5)

        #expect(response.quotaSnapshots.premiumInteractions?.quotaId == "completions")
        #expect(response.quotaSnapshots.premiumInteractions?.entitlement == 300)
        #expect(response.quotaSnapshots.premiumInteractions?.remaining == 60)
        #expect(response.quotaSnapshots.premiumInteractions?.percentRemaining == 20)
    }

    @Test
    func `decodes unknown quota snapshot keys using fallback`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "mystery_bucket": CopilotUsageFixture.quota(
                    "mystery_bucket",
                    entitlement: 100,
                    remaining: 40,
                    percent: 40),
            ]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat?.quotaId == "mystery_bucket")
        #expect(response.quotaSnapshots.chat?.entitlement == 100)
        #expect(response.quotaSnapshots.chat?.remaining == 40)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 40)
    }

    @Test
    func `ignores placeholder known snapshot when selecting unknown key fallback`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "premium_interactions": [:],
                "mystery_bucket": CopilotUsageFixture.quota(
                    "mystery_bucket",
                    entitlement: 100,
                    remaining: 40,
                    percent: 40),
            ]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat?.quotaId == "mystery_bucket")
        #expect(response.quotaSnapshots.chat?.hasPercentRemaining == true)
    }

    @Test
    func `derives percent remaining when missing but entitlement exists`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 120, remaining: 30),
            ]))

        #expect(response.quotaSnapshots.chat?.hasPercentRemaining == true)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 25)
    }

    @Test
    func `preserves over quota percent remaining`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "paid",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 500,
                    remaining: -75,
                    percent: -15),
            ]))

        let snapshot = try #require(response.quotaSnapshots.premiumInteractions)
        #expect(snapshot.percentRemaining == -15)
        #expect(snapshot.usedPercent == 115)
        #expect(snapshot.overQuotaUsedPercent == 115)
        let window = try #require(CopilotUsageFetcher.makeRateWindow(from: snapshot))
        #expect(window.usedPercent == 115)
        #expect(window.resetDescription == "115% used")
    }

    @Test
    func `derives over quota percent from negative remaining`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "paid",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 500, remaining: -75),
            ]))

        let snapshot = try #require(response.quotaSnapshots.chat)
        #expect(snapshot.hasPercentRemaining)
        #expect(snapshot.percentRemaining == -15)
        #expect(snapshot.usedPercent == 115)
        #expect(snapshot.overQuotaUsedPercent == 115)
    }

    @Test
    func `marks percent remaining as unavailable when underdetermined`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", remaining: 30),
            ]))

        #expect(response.quotaSnapshots.chat?.hasPercentRemaining == false)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 0)
    }

    @Test
    func `marks percent remaining as unavailable when remaining is missing`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 120),
            ]))

        #expect(response.quotaSnapshots.chat?.hasPercentRemaining == false)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 0)
    }

    @Test
    func `falls back to monthly when direct snapshot is missing remaining`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 120),
            ],
            fields: ["monthly_quotas": ["chat": 400], "limited_user_quotas": ["chat": 100]]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat?.quotaId == "chat")
        #expect(response.quotaSnapshots.chat?.entitlement == 400)
        #expect(response.quotaSnapshots.chat?.remaining == 100)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 25)
        #expect(response.quotaSnapshots.chat?.hasPercentRemaining == true)
    }

    @Test
    func `falls back to monthly when direct snapshots lack computable percent`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", remaining: 30),
            ],
            fields: ["monthly_quotas": ["chat": 400], "limited_user_quotas": ["chat": 100]]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat?.quotaId == "chat")
        #expect(response.quotaSnapshots.chat?.entitlement == 400)
        #expect(response.quotaSnapshots.chat?.remaining == 100)
        #expect(response.quotaSnapshots.chat?.percentRemaining == 25)
        #expect(response.quotaSnapshots.chat?.hasPercentRemaining == true)
    }

    @Test
    func `skips monthly fallback when monthly denominator is zero`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "free",
            fields: ["monthly_quotas": ["chat": 0], "limited_user_quotas": ["chat": 0]]))

        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat == nil)
    }

    @Test
    func `treats business token billing zero entitlement quotas as unavailable`() throws {
        // GitHub Copilot Business token-based billing reports every quota as
        // entitlement=0, remaining=0, percent_remaining=100. That previously rendered as a
        // misleading "0% used" (100 - 100). A zero-entitlement quota carries no usage signal,
        // so the snapshots must drop out instead of showing as usage. (#1258)
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "business",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 0,
                    remaining: 0,
                    percent: 100),
                "chat": CopilotUsageFixture.quota("chat", entitlement: 0, remaining: 0, percent: 100),
                "completions": CopilotUsageFixture.quota("completions", entitlement: 0, remaining: 0, percent: 100),
            ],
            fields: ["token_based_billing": true]))

        #expect(response.tokenBasedBilling)
        #expect(response.quotaSnapshots.premiumInteractions == nil)
        #expect(response.quotaSnapshots.chat == nil)
    }

    @Test
    func `keeps unlimited chat fallback quota without percent remaining`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "individual",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 200,
                    remaining: 191,
                    percent: 95.5),
                "chat_messages": CopilotUsageFixture.quota(
                    "chat_messages",
                    entitlement: 0,
                    remaining: 0,
                    unlimited: true),
            ]))

        #expect(response.quotaSnapshots.premiumInteractions?.quotaId == "premium_interactions")
        #expect(response.quotaSnapshots.chat?.quotaId == "chat_messages")
        #expect(response.quotaSnapshots.chat?.unlimited == true)
        #expect(response.quotaSnapshots.chat?.usedPercent == 0)
    }

    @Test
    func `unlimited quota overrides placeholder percent remaining`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "individual",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", entitlement: 0, remaining: 0, percent: 0, unlimited: true),
            ]))

        let chat = try #require(response.quotaSnapshots.chat)
        #expect(chat.percentRemaining == 100)
        #expect(chat.usedPercent == 0)
        #expect(!chat.isPlaceholder)
    }

    @Test
    func `decodes credits used counter from token billed business payload`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "business",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 0,
                    remaining: 0,
                    percent: 100.0,
                    unlimited: true,
                    credits: 31),
                "chat": CopilotUsageFixture.quota(
                    "chat",
                    entitlement: 0,
                    remaining: 0,
                    percent: 100.0,
                    unlimited: true,
                    credits: 0),
            ],
            fields: ["token_based_billing": true, "quota_reset_date": "2026-09-01"]))

        let premium = try #require(response.quotaSnapshots.premiumInteractions)
        #expect(response.tokenBasedBilling == true)
        #expect(premium.creditsUsed == 31)
        #expect(premium.unlimited)
        #expect(premium.usedPercent == 0)
    }

    @Test
    func `keeps credit counter when zero entitlement direct snapshot falls back to monthly quota`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "business",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 0,
                    remaining: 0,
                    percent: 100,
                    credits: 31),
            ],
            fields: [
                "token_based_billing": true,
                "monthly_quotas": ["completions": 300],
                "limited_user_quotas": ["completions": 75],
            ]))

        let premium = try #require(response.quotaSnapshots.premiumInteractions)
        #expect(premium.creditsUsed == 31)
        #expect(premium.quotaId == "completions")
        #expect(premium.usedPercent == 75)
    }

    @Test
    func `keeps credit counter when unlimited direct snapshot falls back to monthly quota`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "business",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 0,
                    remaining: 0,
                    percent: 100,
                    unlimited: true,
                    credits: 31),
            ],
            fields: [
                "token_based_billing": true,
                "monthly_quotas": ["completions": 300],
                "limited_user_quotas": ["completions": 75],
            ]))

        let premium = try #require(response.quotaSnapshots.premiumInteractions)
        #expect(premium.creditsUsed == 31)
        #expect(premium.quotaId == "completions")
        #expect(premium.usedPercent == 75)
    }

    @Test
    func `keeps credit counter accessible without unlimited marker`() throws {
        // A zero-entitlement snapshot without `unlimited` is still a placeholder
        // for percentage windows, but its absolute counter must not be lost.
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "business",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 0,
                    remaining: 0,
                    percent: 100,
                    credits: 31),
            ],
            fields: ["token_based_billing": true]))

        let premium = try #require(response.quotaSnapshots.premiumInteractions)
        #expect(premium.creditsUsed == 31)
        #expect(premium.isPlaceholder)
    }

    @Test
    func `flags zero entitlement snapshot as placeholder`() {
        let snapshot = CopilotUsageResponse.QuotaSnapshot(
            entitlement: 0,
            remaining: 0,
            percentRemaining: 100,
            quotaId: "chat")
        #expect(snapshot.isPlaceholder)
    }

    @Test
    func `keeps fully consumed quota with positive entitlement`() {
        // entitlement > 0 with remaining 0 is a real "100% used" window, not a placeholder.
        let snapshot = CopilotUsageResponse.QuotaSnapshot(
            entitlement: 500,
            remaining: 0,
            percentRemaining: 0,
            quotaId: "premium_interactions")
        #expect(!snapshot.isPlaceholder)
        #expect(snapshot.usedPercent == 100)
    }

    @Test
    func `keeps percent only quota snapshots available`() throws {
        let response = try Self.decodeFixture(CopilotUsageFixture.data(
            plan: "business",
            quotas: [
                "chat": CopilotUsageFixture.quota("chat", percent: 40),
            ]))

        #expect(response.quotaSnapshots.chat?.percentRemaining == 40)
        #expect(response.quotaSnapshots.chat?.usedPercent == 60)
        #expect(response.quotaSnapshots.chat?.isPlaceholder == false)
    }

    private static func decodeFixture(_ fixture: Data) throws -> CopilotUsageResponse {
        try JSONDecoder().decode(CopilotUsageResponse.self, from: fixture)
    }
}
