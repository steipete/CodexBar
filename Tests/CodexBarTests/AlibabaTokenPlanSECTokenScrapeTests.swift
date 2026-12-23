import Foundation
import Testing
@testable import CodexBarCore

struct AlibabaTokenPlanSECTokenScrapeTests {
    @Test
    func `extracts the OneConsole SEC_TOKEN embedded in the dashboard shell`() {
        // The aliyun OneConsole shell embeds the token as an upper-case, unquoted key inside
        // `window.ALIYUN_CONSOLE_CONFIG` — the shape the mainland Personal/Solo gateway requires.
        let html = """
        <script>
          window.ALIYUN_CONSOLE_CONFIG = {
            LANG: "zh",
            SEC_TOKEN: "NwsiCAv9SDsHsNab4Jexample",
            ACCOUNT_NAME: "someone"
          };
        </script>
        """
        #expect(AlibabaTokenPlanUsageFetcher.extractSECToken(from: html) == "NwsiCAv9SDsHsNab4Jexample")
    }

    @Test
    func `still extracts the lower-case secToken and sec_token shapes`() {
        #expect(
            AlibabaTokenPlanUsageFetcher.extractSECToken(from: #"{"secToken":"abc123"}"#) == "abc123")
        #expect(
            AlibabaTokenPlanUsageFetcher.extractSECToken(from: #"var x = { sec_token: 'def456' };"#) == "def456")
    }

    @Test
    func `returns nil when no token is present`() {
        #expect(AlibabaTokenPlanUsageFetcher.extractSECToken(from: "<html><body>no token here</body></html>") == nil)
    }
}

struct AlibabaHTTPSessionReuseTests {
    @Test
    func `API and dashboard refreshes share their connection pool`() {
        let api = AlibabaTokenPlanUsageFetcher.usageSession
        let dashboard = AlibabaTokenPlanUsageFetcher.usageSession
        #expect(api === dashboard)
        #expect(api.delegate == nil)
        #expect(api.configuration.timeoutIntervalForRequest == URLSessionConfiguration.default
            .timeoutIntervalForRequest)
        #expect(api.configuration.timeoutIntervalForResource == URLSessionConfiguration.default
            .timeoutIntervalForResource)
    }
}

struct AlibabaTokenPlanWebCancellationTests {
    private static let dashboardHTMLWithToken =
        #"<html><script>window.ALIYUN_CONSOLE_CONFIG = { SEC_TOKEN: "tok" };</script></html>"#
    private static let emptySuccess =
        #"{"code":"SUCCESS","successResponse":true,"msg":"Success.","data":{}}"#

    private static func httpResponse(url: URL, body: String, statusCode: Int = 200) throws -> (Data, URLResponse) {
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }

    private static func matchesCancellation(_ error: Error, urlCancellation: Bool) -> Bool {
        urlCancellation ? (error as? URLError)?.code == .cancelled : error is CancellationError
    }

    @Test(arguments: [false, true])
    func `SEC_TOKEN dashboard scrape cancellation stops without user info or quota requests`(
        urlCancellation: Bool) async throws
    {
        let cancelError: @Sendable () -> any Error = {
            urlCancellation ? URLError(.cancelled) : CancellationError()
        }
        let transport = ProviderHTTPTransportStub { _ in throw cancelError() }

        await #expect {
            try await AlibabaTokenPlanUsageFetcher.fetchUsage(
                apiCookieHeader: "login_aliyunid_ticket=ticket; sec_token=cookie-token",
                dashboardCookieHeader: "login_aliyunid_ticket=ticket; sec_token=cookie-token",
                region: .chinaMainlandPersonal,
                environment: [:],
                transport: transport)
        } throws: { Self.matchesCancellation($0, urlCancellation: urlCancellation) }
        #expect(await transport.requests().count == 1)
    }

    @Test(arguments: [false, true])
    func `SEC_TOKEN user info fallback cancellation stops without quota requests`(
        urlCancellation: Bool) async throws
    {
        let cancelError: @Sendable () -> any Error = {
            urlCancellation ? URLError(.cancelled) : CancellationError()
        }
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if url.path != "/tool/user/info.json" {
                return try Self.httpResponse(url: url, body: "<html></html>")
            }
            throw cancelError()
        }

        await #expect {
            try await AlibabaTokenPlanUsageFetcher.fetchUsage(
                apiCookieHeader: "login_aliyunid_ticket=ticket; sec_token=cookie-token",
                dashboardCookieHeader: "login_aliyunid_ticket=ticket; sec_token=cookie-token",
                region: .chinaMainlandPersonal,
                environment: [:],
                transport: transport)
        } throws: { Self.matchesCancellation($0, urlCancellation: urlCancellation) }
        let requests = await transport.requests()
        #expect(requests.count == 2)
        #expect(requests.last?.url?.path == "/tool/user/info.json")
    }

    @Test(arguments: [false, true])
    func `optional personal API cancellation stops before quota-config and usage requests`(
        urlCancellation: Bool) async throws
    {
        let cancelError: @Sendable () -> any Error = {
            urlCancellation ? URLError(.cancelled) : CancellationError()
        }
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET" {
                return try Self.httpResponse(url: url, body: Self.dashboardHTMLWithToken)
            }
            throw cancelError()
        }

        await #expect {
            try await AlibabaTokenPlanUsageFetcher.fetchUsage(
                apiCookieHeader: "login_aliyunid_ticket=ticket",
                dashboardCookieHeader: "login_aliyunid_ticket=ticket",
                region: .chinaMainlandPersonal,
                environment: [:],
                transport: transport)
        } throws: { Self.matchesCancellation($0, urlCancellation: urlCancellation) }
        let apis = await transport.requests().compactMap { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first(where: { $0.name == "api" })?.value
        }
        #expect(apis == ["zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/subscription"])
    }

    @Test(arguments: [false, true])
    func `quota fetch cancellation propagates instead of wrapping as networkError`(
        urlCancellation: Bool) async throws
    {
        let cancelError: @Sendable () -> any Error = {
            urlCancellation ? URLError(.cancelled) : CancellationError()
        }

        // Team subscription summary endpoint.
        let teamTransport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET" {
                return try Self.httpResponse(url: url, body: Self.dashboardHTMLWithToken)
            }
            throw cancelError()
        }
        await #expect {
            try await AlibabaTokenPlanUsageFetcher.fetchUsage(
                apiCookieHeader: "login_aliyunid_ticket=ticket",
                dashboardCookieHeader: "login_aliyunid_ticket=ticket",
                region: .chinaMainland,
                environment: [:],
                transport: teamTransport)
        } throws: { Self.matchesCancellation($0, urlCancellation: urlCancellation) }
        #expect(await teamTransport.requests().count == 2)

        // Personal usage endpoint after optional metadata requests succeed.
        let personalTransport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET" {
                return try Self.httpResponse(url: url, body: Self.dashboardHTMLWithToken)
            }
            let api = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "api" })?.value
            if api == "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage" {
                throw cancelError()
            }
            return try Self.httpResponse(url: url, body: "{}")
        }
        await #expect {
            try await AlibabaTokenPlanUsageFetcher.fetchUsage(
                apiCookieHeader: "login_aliyunid_ticket=ticket",
                dashboardCookieHeader: "login_aliyunid_ticket=ticket",
                region: .chinaMainlandPersonal,
                environment: [:],
                transport: personalTransport)
        } throws: { Self.matchesCancellation($0, urlCancellation: urlCancellation) }
        let usageRequests = await personalTransport.requests().filter { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first(where: { $0.name == "api" })?.value
                == "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"
        }
        #expect(usageRequests.count == 1)
    }

    @Test
    func `personal usage retry sleep propagates cancellation without issuing a second attempt`() async throws {
        let (firstAttemptSent, firstAttemptContinuation) = AsyncStream<Void>.makeStream()
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if request.httpMethod == "GET" {
                return try Self.httpResponse(url: url, body: Self.dashboardHTMLWithToken)
            }
            let api = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "api" })?.value
            if api == "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage" {
                firstAttemptContinuation.yield()
                firstAttemptContinuation.finish()
                return try Self.httpResponse(url: url, body: Self.emptySuccess)
            }
            return try Self.httpResponse(url: url, body: "{}")
        }

        let task = Task {
            try await AlibabaTokenPlanUsageFetcher.fetchUsage(
                apiCookieHeader: "login_aliyunid_ticket=ticket",
                dashboardCookieHeader: "login_aliyunid_ticket=ticket",
                region: .chinaMainlandPersonal,
                environment: [:],
                transport: transport)
        }
        for await _ in firstAttemptSent {
            task.cancel()
        }
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        let usageRequests = await transport.requests().filter { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first(where: { $0.name == "api" })?.value
                == "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"
        }
        #expect(usageRequests.count == 1)
    }
}
