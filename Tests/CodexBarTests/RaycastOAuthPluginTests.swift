import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct RaycastOAuthPluginTests {
    private static let now = Date(timeIntervalSince1970: 1_791_979_200)
    private static let accessToken = "fixture-access"
    private static let full = #"""
    {
      "remaining_balance_credits": "125",
      "total_balance_credits": "500",
      "next_credits_at": "2026-10-18T00:00:00.000Z",
      "next_credits_amount_credits": "500",
      "funding_subscription": {
        "source": "personal",
        "provider": "stripe",
        "tier": "pro",
        "status": "active",
        "current_period_end": 1792281600,
        "canceled": false,
        "organization": null
      },
      "can_top_up": true,
      "can_upgrade_plan": false,
      "top_up_count": 0
    }
    """#

    @Test
    func `bearer credits request uses the backend credits route`() async throws {
        let recorder = Recorder()
        _ = try await Self.fetchOAuth(Self.full, recorder: recorder)
        let request = try #require(recorder.all.first)
        #expect(recorder.all.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.host == "backend.raycast.com")
        #expect(request.url?.path == "/api/v1/ai/credits")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.accessToken)")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test
    func `string balances match the website cookie script`() async throws {
        let oauth = try await Self.fetchOAuth(Self.full)
        let cookie = try await Self.fetchCookie(Self.full)
        Self.expectParity(oauth, cookie)
        #expect(oauth.primary?.usedPercent == 75)
        #expect(oauth.primary?.resetDescription == "125 / 500 credits left")
        #expect(oauth.identity?.loginMethod == "Pro")
        #expect(oauth.details.isEmpty)
    }

    @Test
    func `rollover remaining matches the website cookie script`() async throws {
        let body = #"{"remaining_balance_credits":"750","total_balance_credits":"500"}"#
        let oauth = try await Self.fetchOAuth(body)
        let cookie = try await Self.fetchCookie(body)
        Self.expectParity(oauth, cookie)
        #expect(oauth.primary?.usedPercent == 0)
        #expect(oauth.primary?.resetDescription == "750 / 500 credits left")
    }

    @Test
    func `zero allowance matches the website cookie script`() async throws {
        let body = #"""
        {
          "remaining_balance_credits": "0",
          "total_balance_credits": "0",
          "next_credits_at": "2026-10-18T00:00:00.000Z",
          "funding_subscription": {"tier": "max"}
        }
        """#
        let oauth = try await Self.fetchOAuth(body)
        let cookie = try await Self.fetchCookie(body)
        Self.expectParity(oauth, cookie)
        #expect(oauth.primary == nil)
        #expect(oauth.identity?.loginMethod == "Max")
        #expect(oauth.subscriptionRenewsAt != nil)
        #expect(oauth.details.first?.rows.map(\.label) == ["Left", "Total"])
        #expect(oauth.details.first?.rows.map(\.value) == ["0", "0"])
    }

    @Test
    func `missing tier matches the website cookie script`() async throws {
        let body = #"{"remaining_balance_credits":"125","total_balance_credits":"500"}"#
        let oauth = try await Self.fetchOAuth(body)
        let cookie = try await Self.fetchCookie(body)
        Self.expectParity(oauth, cookie)
        #expect(oauth.identity?.loginMethod == nil)
        #expect(oauth.primary?.usedPercent == 75)
    }

    @Test
    func `expired bearer is a sign-in failure`() async {
        await Self.expectStatus(
            401,
            body: "",
            contentType: "text/html",
            kind: .authenticationExpired,
            message: "Raycast sign-in expired. Sign in again in Settings → Providers → Raycast.")
    }

    @Test
    func `forbidden bearer is permission denied`() async {
        await Self.expectStatus(
            403,
            kind: .permissionDenied,
            message: "Raycast denied access to AI credits for this account.")
    }

    @Test
    func `rate limited bearer matches the website copy`() async {
        await Self.expectStatus(
            429,
            kind: .rateLimited,
            message: "Raycast credits requests are rate limited.")
    }

    @Test
    func `server failure names the status`() async {
        await Self.expectStatus(
            503,
            kind: .providerUnavailable,
            message: "Raycast credits API returned HTTP 503.")
    }

    @Test
    func `other statuses are api failures`() async {
        await Self.expectStatus(
            404,
            kind: .apiFailure,
            message: "Raycast credits API returned HTTP 404.")
    }

    @Test
    func `malformed credits json is a parse failure`() async {
        await Self.expectStatus(
            200,
            body: "not-json",
            kind: .parseFailure,
            message: "Invalid Raycast credits response: expected JSON")
    }

    private static func expectParity(_ oauth: UsageSnapshot, _ cookie: UsageSnapshot) {
        #expect(oauth.primary == cookie.primary)
        #expect(oauth.details == cookie.details)
        #expect(oauth.subscriptionRenewsAt == cookie.subscriptionRenewsAt)
        #expect(oauth.identity?.providerID == cookie.identity?.providerID)
        #expect(oauth.identity?.loginMethod == cookie.identity?.loginMethod)
        #expect(oauth.identity?.accountEmail == cookie.identity?.accountEmail)
        #expect(oauth.identity?.accountOrganization == cookie.identity?.accountOrganization)
        #expect(oauth.identity?.accountID == cookie.identity?.accountID)
    }

    private static func expectStatus(
        _ status: Int,
        body: String = "{}",
        contentType: String = "application/json",
        kind: ProviderFetchClassifiedError.Kind,
        message: String) async
    {
        do {
            _ = try await self.fetchOAuth(body, status: status, contentType: contentType)
            Issue.record("Expected \(kind)")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == kind)
            #expect(error.message == message)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private static func fetchOAuth(
        _ body: String,
        status: Int = 200,
        contentType: String = "application/json",
        recorder: Recorder? = nil) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "raycast-oauth",
            engine: .quickJS,
            transport: ProviderHTTPTransportHandler { request in
                recorder?.append(request)
                return try Self.http(request, body: body, status: status, contentType: contentType)
            })
        return try await runtime.fetchUsage(
            settings: ["webTimeoutSeconds": "15"],
            secrets: [RaycastOAuthConfig.accessTokenSecretKey: Self.accessToken],
            now: Self.now)
    }

    private static func fetchCookie(_ body: String) async throws -> UsageSnapshot {
        let runtime = try BundledPluginTestSupport.runtime(
            "raycast",
            engine: .quickJS,
            transport: ProviderHTTPTransportHandler { request in
                try Self.http(request, body: body, status: 200, contentType: "application/json")
            })
        return try await runtime.fetchUsage(
            settings: ["webTimeoutSeconds": "15"],
            now: Self.now,
            cookieResolver: { _, _ in
                "__raycast_session=fixture-session; csrf_token=fixture-csrf"
            })
    }

    private static func http(
        _ request: URLRequest,
        body: String,
        status: Int,
        contentType: String) throws -> (Data, URLResponse)
    {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": contentType]))
        return (Data(body.utf8), response)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []

        func append(_ request: URLRequest) {
            self.lock.withLock { self.requests.append(request) }
        }

        var all: [URLRequest] {
            self.lock.withLock { self.requests }
        }
    }
}
