import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct KiroBonusGrantTests {
    static let now = Date(timeIntervalSince1970: 1_796_083_200)

    static func snapshot(bonuses: String) throws -> UsageSnapshot {
        let json = """
        {"nextDateReset":1798761600,"usageBreakdownList":[{
          "resourceType":"CREDIT","currentUsageWithPrecision":30,"usageLimitWithPrecision":50,
          "bonuses":\(bonuses)}]}
        """
        let limits = try KiroUsageLimitsAPI.parse(Data(json.utf8))
        #expect(limits.hasUnseparatedBonus)
        return KiroUsageSnapshot(
            planName: "KIRO FREE",
            creditsUsed: 5,
            creditsTotal: 50,
            creditsPercent: 10,
            bonusCreditsUsed: 5,
            bonusCreditsTotal: 10,
            bonusExpiryDays: 32,
            resetsAt: self.now.addingTimeInterval(31 * 86400),
            updatedAt: self.now)
            .withUsageLimits(limits).toUsageSnapshot()
    }

    @Test
    func `API grants preserve plan separation and select an active balance for the caption`() throws {
        let snapshot = try Self.snapshot(bonuses: #"""
        [{"displayName":"Past campaign","currentUsage":100,"usageLimit":100,"expiresAt":1796083100},
         {"displayName":"Autumn campaign","currentUsage":25,"usageLimit":100,"expiresAt":1798848000},
         {"displayName":"Welcome grant","currentUsage":200,"usageLimit":200,"expiresAt":1798934400}]
        """#)
        #expect(snapshot.primary?.usedPercent == 10)
        #expect(snapshot.secondary?.usedPercent == 25)
        #expect(snapshot.secondary?.resetsAt == Self.now.addingTimeInterval(32 * 86400))
        let rows = snapshot.details.flatMap(\.rows)
        #expect(rows.first { $0.label == "Autumn campaign" }?.value == "75")
        #expect(rows.first { $0.label == "Welcome grant" }?.value == "0")
        #expect(rows.first { $0.label == "Past campaign" }?.secondaryValue?.contains("Expired") == true)
        #expect(rows.first { $0.label == "Autumn campaign" }?.secondaryValue?
            .contains("≈ 2.34 credits/day") == true)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .kiro,
            metadata: #require(ProviderDefaults.metadata[.kiro]),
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
            hidePersonalInfo: true,
            now: Self.now))
        #expect(model.metrics.first { $0.title == "Bonus" }?.detailLeftText == "75 of 100 bonus credits left")
        CodexBarLocalizationOverride.$appLanguage.withValue("de") {
            let localized = UsageMenuCardView.Model.localizedProviderDetails(snapshot.details, provider: .kiro)
            #expect(localized.flatMap(\.rows).first { $0.label == "Autumn campaign" }?.secondaryValue?
                .contains("≈ 2.34 Credits/Tag") == true)
        }
    }

    @Test
    func `unusable API grant amounts keep the CLI bonus and ambiguous plan guard`() throws {
        let snapshot = try Self.snapshot(bonuses: #"""
        [{},{"currentUsage":-1,"usageLimit":100},{"usageLimit":100},{"currentUsage":1,"usageLimit":0}]
        """#)
        #expect(snapshot.primary?.usedPercent == 10)
        #expect(snapshot.secondary?.usedPercent == 50)
        #expect(snapshot.detailRow(label: "Bonus credits left")?.value == "5")
    }
}
