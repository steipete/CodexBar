import Foundation
import Testing
@testable import CodexBarCore

struct AlibabaCodingPlanInstanceNameTests {
    @Test
    func `active instance name wins over an earlier expired sibling`() throws {
        let json = """
        {"code":"200","data":{"codingPlanInstanceInfos":[
          {"status":"EXPIRED","instanceName":"Coding Plan Lite","per5HourUsedQuota":90,"per5HourTotalQuota":100},
          {"status":"VALID","instanceName":"Coding Plan Pro","per5HourUsedQuota":12,"per5HourTotalQuota":100}
        ]}}
        """
        let snapshot = try AlibabaCodingPlanUsageFetcher.parseUsageSnapshot(from: Data(json.utf8))
        #expect(snapshot.planName == "Coding Plan Pro")
        #expect(snapshot.fiveHourUsedQuota == 12)
    }

    @Test(arguments: [nil, "Model Studio Coding Plan"] as [String?])
    func `unnamed active instance can inherit only the enclosing plan name`(name: String?) throws {
        let json = """
        {"code":"200","data":{"planName":"\(name ?? "")","codingPlanInstanceInfos":[
          {"status":"EXPIRED","planName":"Expired Lite"},
          {"status":"VALID","per5HourUsedQuota":5,"per5HourTotalQuota":100}
        ]}}
        """
        let snapshot = try AlibabaCodingPlanUsageFetcher.parseUsageSnapshot(from: Data(json.utf8))
        #expect(snapshot.planName == name)
        #expect(snapshot.fiveHourUsedQuota == 5)
    }
}
