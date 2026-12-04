import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeUncappedEnterpriseSpendTests {
    @Test
    func `uncapped enterprise spend maps to monthly spend`() throws {
        let data = Data(#"""
        {"five_hour":null,"seven_day":null,"limits":[],
         "extra_usage":{"is_enabled":true,"monthly_limit":null,"used_credits":4250,"currency":"USD"}}
        """#.utf8)
        let usage = try ClaudeUsageFetcher._mapOAuthUsageForTesting(data)
        let cost = try #require(usage.providerCost)
        #expect(cost.used == 42.5)
        #expect(cost.limit == 0)
        #expect(cost.period == "This month")
        #expect(usage.primary == nil)
    }
}
