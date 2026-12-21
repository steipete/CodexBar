import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct AlibabaTokenPlanIsolationTests {
    @Test
    func `import region maps all token plan variants to their gateway unless overridden`() {
        #expect(AlibabaTokenPlanWebFetchStrategy.importRegion(for: .international, environment: [:]) == .international)
        #expect(
            AlibabaTokenPlanWebFetchStrategy.importRegion(for: .internationalPersonal, environment: [:])
                == .international)
        #expect(AlibabaTokenPlanWebFetchStrategy.importRegion(for: .chinaMainland, environment: [:]) == .chinaMainland)
        #expect(
            AlibabaTokenPlanWebFetchStrategy.importRegion(for: .chinaMainlandPersonal, environment: [:])
                == .chinaMainland)
        #expect(AlibabaTokenPlanWebFetchStrategy.importRegion(
            for: .international,
            environment: ["ALIBABA_TOKEN_PLAN_HOST": "https://bailian.console.aliyun.com"]) == nil)
        #expect(AlibabaTokenPlanWebFetchStrategy.importRegion(
            for: .chinaMainland,
            environment: ["ALIBABA_TOKEN_PLAN_QUOTA_URL": "https://bailian.console.aliyun.com/data/api.json"]) == nil)
    }

    @Test
    func `usage session disables shared cookie and credential storage`() {
        let config = AlibabaTokenPlanUsageFetcher.usageSession.configuration
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil)
    }

    @Test
    func `redirects strip CSRF headers across origins and ports and block cross-origin POST bodies`() throws {
        let sourceURL = try #require(URL(string: "https://bailian.console.aliyun.com/data/api.json"))
        let crossOriginURL = try #require(URL(string: "https://signin.aliyun.com/login"))
        let alternatePortURL = try #require(URL(string: "https://bailian.console.aliyun.com:8443/data/api.json"))
        let response302 = try #require(HTTPURLResponse(
            url: sourceURL,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: nil))
        let response307 = try #require(HTTPURLResponse(
            url: sourceURL,
            statusCode: 307,
            httpVersion: "HTTP/1.1",
            headerFields: nil))

        var crossOriginGet = URLRequest(url: crossOriginURL)
        crossOriginGet.setValue("old=cookie", forHTTPHeaderField: "Cookie")
        crossOriginGet.setValue("csrf-secret", forHTTPHeaderField: "x-csrf-token")
        crossOriginGet.setValue("xsrf-secret", forHTTPHeaderField: "x-xsrf-token")
        crossOriginGet.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let redirectedGet = try #require(AlibabaTokenPlanUsageFetcher.redirectedRequest(
            response: response302,
            request: crossOriginGet,
            cookieHeader: "login_aliyunid_ticket=ticket"))
        #expect(redirectedGet.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(redirectedGet.value(forHTTPHeaderField: "x-csrf-token") == nil)
        #expect(redirectedGet.value(forHTTPHeaderField: "x-xsrf-token") == nil)
        #expect(redirectedGet.value(forHTTPHeaderField: "Authorization") == nil)

        var portRedirectRequest = URLRequest(url: alternatePortURL)
        portRedirectRequest.setValue("old=cookie", forHTTPHeaderField: "Cookie")
        portRedirectRequest.setValue("csrf-secret", forHTTPHeaderField: "x-csrf-token")
        let redirectedPort = try #require(AlibabaTokenPlanUsageFetcher.redirectedRequest(
            response: response302,
            request: portRedirectRequest,
            cookieHeader: "login_aliyunid_ticket=ticket"))
        #expect(redirectedPort.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(redirectedPort.value(forHTTPHeaderField: "x-csrf-token") == nil)

        var crossOriginPost = URLRequest(url: crossOriginURL)
        crossOriginPost.httpMethod = "POST"
        crossOriginPost.httpBody = Data("sec_token=secret&params=%7B%7D".utf8)
        let blockedPost = AlibabaTokenPlanUsageFetcher.redirectedRequest(
            response: response307,
            request: crossOriginPost,
            cookieHeader: "login_aliyunid_ticket=ticket")
        #expect(blockedPost == nil)
    }

    @Test
    func `browser support exemption allows environment cookie on web source unless cookies are off`() {
        let exempt = AlibabaTokenPlanProviderDescriptor.descriptor.cli.browserSupportExemption
        let env = ["ALIBABA_TOKEN_PLAN_COOKIE": "login_aliyunid_ticket=synthetic"]

        #expect(exempt?(
            .web,
            env,
            .make(alibabaTokenPlan: .init(cookieSource: .auto, manualCookieHeader: nil))) == true)
        #expect(exempt?(
            .web,
            env,
            .make(alibabaTokenPlan: .init(cookieSource: .off, manualCookieHeader: nil))) == false)
        #expect(exempt?(
            .web,
            [:],
            .make(alibabaTokenPlan: .init(cookieSource: .manual, manualCookieHeader: nil))) == true)
    }
}
