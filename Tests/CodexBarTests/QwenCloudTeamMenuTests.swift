import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct QwenCloudTeamMenuTests {
    @Test
    @MainActor
    func `Team label without a cycle date is not a reset`() async throws {
        let now = Date(timeIntervalSince1970: 1_789_500_000)
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "qwencloud-team", transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let body = if url.path == "/tool/user/info.json" {
                    #"{"data":{"secToken":"synthetic-token"}}"#
                } else if url.query?.contains("LoadHumanInfo") == true {
                    #"{"successResponse":true,"data":{"Data":{"SellerInfoDto":{"Nbid":"synthetic"}}}}"#
                } else {
                    #"""
                    {"successResponse":true,"data":{"Success":true,"Data":{
                      "StartTime":1784894400000,"EndTime":1790251200000,"ProductCode":"sfm_tokenplanteams_dp_intl",
                      "SubscriptionGroupList":[{"SpecType":"standard","SubscriptionAssignedNumber":1,
                        "SubscriptionTotalNumber":1,"EquityList":[
                          {"EquityCode":"credit_value","TotalValue":"25000","SurplusValue":"6373.93922996"}
                        ]}]
                    }}}
                    """#
                }
                return try (
                    Data(body.utf8),
                    #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
            })
        let usage = try await runtime.fetchUsage(now: now, cookieResolver: { _, _ in "session=synthetic" })

        let model = ProviderMenuCardTestFixture.make(
            provider: .qwencloud,
            metadata: QwenCloudProviderDescriptor.descriptor.metadata,
            snapshot: usage,
            usageBarsShowUsed: true,
            now: now)
        let team = try #require(model.metrics.first)
        #expect(team.title == "Team")
        #expect(team.percentLabel == "75% used")
        #expect(team.resetText == nil)
        #expect(team.detailText == nil)
    }
}
