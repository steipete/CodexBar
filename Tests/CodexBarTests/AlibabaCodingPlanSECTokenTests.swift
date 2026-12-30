import Foundation
import Testing
@testable import CodexBarCore

struct AlibabaCodingPlanSECTokenTests {
    @Test
    func `dashboard and user info network outages throw networkError instead of loginRequired`() async {
        let transport = ProviderHTTPTransportStub { _ in
            throw URLError(.notConnectedToInternet)
        }

        do {
            _ = try await AlibabaCodingPlanUsageFetcher.fetchUsage(
                cookieHeader: "login_aliyunid_ticket=ticket; login_aliyunid_pk=user",
                region: .international,
                environment: [:],
                transport: transport)
            Issue.record("Expected networkError for offline console probes")
        } catch let error as AlibabaCodingPlanUsageError {
            guard case .networkError = error else {
                Issue.record("Expected networkError, got \(error)")
                return
            }
            #expect(!error.isAuthenticationFailure)
        } catch {
            Issue.record("Expected AlibabaCodingPlanUsageError.networkError, got \(error)")
        }

        // International outage must not fall back to China mainland (only dashboard + userInfo on intl).
        #expect(await transport.requests().count == 2)
    }

    @Test
    func `console 503 outage throws apiError instead of loginRequired`() async {
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 503,
                httpVersion: nil,
                headerFields: nil))
            return (Data("Service Unavailable".utf8), response)
        }

        await #expect(throws: AlibabaCodingPlanUsageError.apiError("HTTP 503")) {
            _ = try await AlibabaCodingPlanUsageFetcher.fetchUsage(
                cookieHeader: "login_aliyunid_ticket=ticket; login_aliyunid_pk=user",
                region: .international,
                environment: [:],
                transport: transport)
        }
        #expect(await transport.requests().count == 2)
    }

    @Test
    func `dashboard host-only sec_token cookie is used when api cookies omit sec_token`() async throws {
        let region = AlibabaCodingPlanAPIRegion.international
        let dashboardHost = try #require(region.dashboardURL.host)
        let sessionCookie = try #require(HTTPCookie(properties: [
            .domain: ".alibabacloud.com",
            .path: "/",
            .name: "login_aliyunid_ticket",
            .value: "intl-ticket",
        ]))
        let dashboardSecToken = try #require(HTTPCookie(properties: [
            .domain: dashboardHost,
            .path: "/",
            .name: "sec_token",
            .value: "dashboard-only-sec-token",
        ]))
        let cookies = try #require(AlibabaCodingPlanCookies(
            cookies: [sessionCookie, dashboardSecToken],
            region: region))
        #expect(OneConsole.cookie("sec_token", from: cookies.api) == nil)
        #expect(cookies.dashboard.flatMap { OneConsole.cookie("sec_token", from: $0) } == "dashboard-only-sec-token")

        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET", url.path == "/tool/user/info.json" {
                throw URLError(.timedOut)
            }
            if request.httpMethod == "GET" {
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data("<html></html>".utf8), response)
            }

            let body = try #require(request.httpBody)
            let fields = try FormBodyTestSupport.decode(body)
            #expect(fields["sec_token"] == "dashboard-only-sec-token")
            let json = """
            {
              "data": {
                "codingPlanInstanceInfos": [
                  { "planName": "Alibaba Coding Plan Pro", "status": "VALID" }
                ],
                "codingPlanQuotaInfo": {
                  "per5HourUsedQuota": 12,
                  "per5HourTotalQuota": 100
                }
              },
              "status_code": 0
            }
            """
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(json.utf8), response)
        }

        let snapshot = try await AlibabaCodingPlanUsageFetcher.fetchUsageOnce(
            cookies: cookies,
            region: region,
            environment: [:],
            transport: transport)
        #expect(snapshot.fiveHourUsedQuota == 12)
        #expect(snapshot.fiveHourTotalQuota == 100)
    }
}
