import Foundation
import Testing
@testable import CodexBarCore

struct AlibabaCodingPlanInstanceNameTests {
    @Test
    func `active instance instanceName wins over earlier expired sibling`() throws {
        let json = """
        {
          "code": "200",
          "data": {
            "codingPlanInstanceInfos": [
              {
                "status": "EXPIRED",
                "instanceName": "Coding Plan Lite",
                "codingPlanQuotaInfo": {
                  "per5HourUsedQuota": 90,
                  "per5HourTotalQuota": 100
                }
              },
              {
                "status": "VALID",
                "instanceName": "Coding Plan Pro",
                "codingPlanQuotaInfo": {
                  "per5HourUsedQuota": 12,
                  "per5HourTotalQuota": 100
                }
              }
            ]
          }
        }
        """

        let snapshot = try AlibabaCodingPlanUsageFetcher.parseResponse(Data(json.utf8), now: Date())
        #expect(snapshot.planName == "Coding Plan Pro")
        #expect(snapshot.fiveHourUsedQuota == 12)
        #expect(snapshot.fiveHourTotalQuota == 100)
    }

    @Test
    func `unnamed active instance does not inherit expired sibling planName`() throws {
        let json = """
        {
          "code": "200",
          "data": {
            "codingPlanInstanceInfos": [
              {
                "status": "EXPIRED",
                "planName": "Expired Lite",
                "instanceName": "Expired Instance"
              },
              {
                "status": "VALID",
                "codingPlanQuotaInfo": {
                  "per5HourUsedQuota": 5,
                  "per5HourTotalQuota": 100
                }
              }
            ]
          }
        }
        """

        let snapshot = try AlibabaCodingPlanUsageFetcher.parseResponse(Data(json.utf8), now: Date())
        #expect(snapshot.planName == nil)
        #expect(snapshot.fiveHourUsedQuota == 5)
        #expect(snapshot.fiveHourTotalQuota == 100)
    }

    @Test
    func `unnamed active instance still falls back to top-level planName outside instances array`() throws {
        let json = """
        {
          "code": "200",
          "data": {
            "planName": "Model Studio Coding Plan",
            "codingPlanInstanceInfos": [
              {
                "status": "EXPIRED",
                "planName": "Expired Lite"
              },
              {
                "status": "VALID",
                "codingPlanQuotaInfo": {
                  "per5HourUsedQuota": 7,
                  "per5HourTotalQuota": 100
                }
              }
            ]
          }
        }
        """

        let snapshot = try AlibabaCodingPlanUsageFetcher.parseResponse(Data(json.utf8), now: Date())
        #expect(snapshot.planName == "Model Studio Coding Plan")
        #expect(snapshot.fiveHourUsedQuota == 7)
    }
}
