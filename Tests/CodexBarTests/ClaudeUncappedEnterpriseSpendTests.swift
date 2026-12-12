import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeUncappedEnterpriseSpendTests {
    @Test(arguments: [0.0, 4250.0])
    func `uncapped enterprise spend maps to monthly spend`(usedCredits: Double) throws {
        let data = Data("""
        {"five_hour":null,"seven_day":null,"limits":[],
         "extra_usage":{"is_enabled":true,"monthly_limit":null,"used_credits":\(usedCredits),"currency":"USD"}}
        """.utf8)
        let usage = try ClaudeUsageFetcher._mapOAuthUsageForTesting(data)
        let cost = try #require(usage.providerCost)
        #expect(cost.used == usedCredits / 100)
        #expect(cost.limit == 0)
        #expect(cost.period == "This month")
        #expect(usage.primary == nil)
    }
}
