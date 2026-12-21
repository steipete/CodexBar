import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct FreebuffUsageFetcherTests {
    private static let fullPayload = """
    {
      "status": "active",
      "currentModel": "deepseek/example",
      "expiresAt": "2026-11-14T05:00:00Z",
      "accessTier": "limited",
      "freebucks": {
        "balance": 25,
        "daily": {
          "limit": 25,
          "spent": 10,
          "remaining": 15,
          "resetAt": "2026-10-02T16:00:00.000Z",
          "resetTimeZone": "Asia/Shanghai"
        },
        "wallet": { "balance": 0, "monthlyBonus": 0 }
      }
    }
    """

    @Test
    func `parses daily freebucks`() throws {
        let snapshot = try FreebuffUsageFetcher.parseSessionPayload(Data(Self.fullPayload.utf8))
        #expect(snapshot.dailyLimit == 25)
        #expect(snapshot.dailySpent == 10)
        #expect(snapshot.dailyRemaining == 15)
        let expectedReset = try #require(ISO8601DateParser.parse("2026-10-02T16:00:00.000Z"))
        #expect(snapshot.dailyResetAt == expectedReset)
        #expect(snapshot.accessTier == "limited")
        #expect(snapshot.sessionStatus == "active")
        #expect(snapshot.walletBalance == 0)
    }

    @Test
    func `uses GET only with bearer auth and no body`() async throws {
        let captured = LockIsolated<URLRequest?>(nil)
        let transport = ProviderHTTPTransportHandler { request in
            captured.setValue(request)
            let response = try Self.makeResponse(url: try #require(request.url), body: Self.fullPayload)
            return (response.1, response.0)
        }

        _ = try await FreebuffUsageFetcher.fetchUsage(
            apiKey: "fb-token",
            environment: [:],
            transport: transport)

        let request = try #require(captured.value)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/freebuff/session")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fb-token")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let userAgent = try #require(request.value(forHTTPHeaderField: "User-Agent"))
        #expect(userAgent.hasPrefix("CodexBar/"))
        #expect(userAgent.contains("(Freebuff)"))
    }

    @Test
    func `missing freebucks block is not an error`() async throws {
        let transport = Self.staticTransport(body: #"{"status":"none","accessTier":"limited"}"#)
        let snapshot = try await FreebuffUsageFetcher.fetchUsage(
            apiKey: "fb-token",
            environment: [:],
            transport: transport)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary == nil)
        #expect(usage.identity?.loginMethod == "Limited")
    }

    @Test
    func `null freebucks block is not an error`() async throws {
        let transport = Self.staticTransport(body: #"{"status":"none","freebucks":null}"#)
        let snapshot = try await FreebuffUsageFetcher.fetchUsage(
            apiKey: "fb-token",
            environment: [:],
            transport: transport)
        #expect(snapshot.toUsageSnapshot().primary == nil)
    }

    @Test
    func `banned account maps to suspended error`() async throws {
        let transport = Self.staticTransport(body: #"{"banned":true,"freebucks":{"daily":{"limit":25}}}"#)
        await #expect(throws: FreebuffUsageError.accountSuspended) {
            try await FreebuffUsageFetcher.fetchUsage(
                apiKey: "fb-token",
                environment: [:],
                transport: transport)
        }
    }

    @Test
    func `error field maps to suspended error`() async throws {
        let transport = Self.staticTransport(body: #"{"error":"account_suspended"}"#)
        await #expect(throws: FreebuffUsageError.accountSuspended) {
            try await FreebuffUsageFetcher.fetchUsage(
                apiKey: "fb-token",
                environment: [:],
                transport: transport)
        }
    }

    @Test
    func `status codes map to errors`() {
        #expect(FreebuffUsageFetcher.statusError(for: 401) == .unauthorized)
        #expect(FreebuffUsageFetcher.statusError(for: 403) == .apiError(403))
        #expect(FreebuffUsageFetcher.statusError(for: 403)?.isAuthRelated == false)
        #expect(FreebuffUsageFetcher.statusError(for: 404) == .endpointNotFound)
        #expect(FreebuffUsageFetcher.statusError(for: 429) == .rateLimited)
        guard case .serviceUnavailable(500) = FreebuffUsageFetcher.statusError(for: 500) else {
            Issue.record("Expected .serviceUnavailable(500)")
            return
        }
        #expect(FreebuffUsageFetcher.statusError(for: 418) == .apiError(418))
        #expect(FreebuffUsageFetcher.statusError(for: 200) == nil)
    }

    @Test
    func `typed 403 banned body maps to suspended error`() async throws {
        let transport = Self.staticTransport(body: #"{"status":"banned"}"#, statusCode: 403)
        await #expect(throws: FreebuffUsageError.accountSuspended) {
            try await FreebuffUsageFetcher.fetchUsage(
                apiKey: "fb-token",
                environment: [:],
                transport: transport)
        }
    }

    @Test
    func `typed 403 country block reports the region and keeps credentials`() async throws {
        let transport = Self.staticTransport(
            body: #"{"status":"country_blocked","countryCode":"KP","message":"Not available here."}"#,
            statusCode: 403)
        do {
            _ = try await FreebuffUsageFetcher.fetchUsage(
                apiKey: "fb-token",
                environment: [:],
                transport: transport)
            Issue.record("Expected countryBlocked error")
        } catch let error as FreebuffUsageError {
            #expect(error == .countryBlocked(countryCode: "KP", message: "Not available here."))
            #expect(!error.isAuthRelated)
            #expect(error.errorDescription?.contains("KP") == true)
            #expect(error.errorDescription?.contains("Not available here.") == true)
        }
    }

    @Test
    func `plain 403 is an API error and does not invalidate credentials`() async throws {
        let transport = Self.staticTransport(body: "{}", statusCode: 403)
        await #expect(throws: FreebuffUsageError.apiError(403)) {
            try await FreebuffUsageFetcher.fetchUsage(
                apiKey: "fb-token",
                environment: [:],
                transport: transport)
        }
    }

    @Test
    func `typed blocked status in a 200 body is handled`() throws {
        #expect(throws: FreebuffUsageError.accountSuspended) {
            _ = try FreebuffUsageFetcher.parseSessionPayload(Data(#"{"status":"banned"}"#.utf8))
        }
        #expect(throws: FreebuffUsageError.countryBlocked(countryCode: "KP", message: nil)) {
            _ = try FreebuffUsageFetcher.parseSessionPayload(Data(#"{"status":"country_blocked","countryCode":"KP"}"#.utf8))
        }
    }

    @Test
    func `status codes surface from fetch`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            let response = try Self.makeResponse(
                url: try #require(request.url),
                body: "{}",
                statusCode: 429)
            return (response.1, response.0)
        }
        await #expect(throws: FreebuffUsageError.rateLimited) {
            try await FreebuffUsageFetcher.fetchUsage(
                apiKey: "fb-token",
                environment: [:],
                transport: transport)
        }
    }

    @Test
    func `invalid JSON throws parse failed`() {
        #expect {
            _ = try FreebuffUsageFetcher.parseSessionPayload(Data("not-json".utf8))
        } throws: { error in
            guard case FreebuffUsageError.parseFailed = error else { return false }
            return true
        }
    }

    @Test
    func `reset at without fractional seconds parses`() throws {
        let payload = #"{"freebucks":{"daily":{"limit":25,"spent":0,"resetAt":"2026-10-02T16:00:00Z"}}}"#
        let snapshot = try FreebuffUsageFetcher.parseSessionPayload(Data(payload.utf8))
        let expected = try #require(ISO8601DateParser.parse("2026-10-02T16:00:00Z"))
        #expect(snapshot.dailyResetAt == expected)
    }

    @Test
    func `reset at with milliseconds parses`() throws {
        let payload = #"{"freebucks":{"daily":{"limit":25,"spent":0,"resetAt":"2026-10-02T16:00:00.000Z"}}}"#
        let snapshot = try FreebuffUsageFetcher.parseSessionPayload(Data(payload.utf8))
        let expected = try #require(ISO8601DateParser.parse("2026-10-02T16:00:00.000Z"))
        #expect(snapshot.dailyResetAt == expected)
    }

    @Test
    func `zero limit does not divide by zero`() throws {
        let payload = #"{"freebucks":{"daily":{"limit":0,"spent":0,"remaining":0}}}"#
        let snapshot = try FreebuffUsageFetcher.parseSessionPayload(Data(payload.utf8))
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary == nil || usage.primary?.usedPercent == 100)
    }

    @Test
    func `negative limit is treated as no limit`() throws {
        let payload = #"{"freebucks":{"daily":{"limit":-5,"spent":1,"remaining":2}}}"#
        let snapshot = try FreebuffUsageFetcher.parseSessionPayload(Data(payload.utf8))
        #expect(snapshot.dailyLimit == nil)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary == nil || (usage.primary?.usedPercent ?? 101) <= 100)
    }

    @Test
    func `negative remaining clamps at zero`() throws {
        let payload = #"{"freebucks":{"daily":{"limit":25,"spent":30,"remaining":-4}}}"#
        let snapshot = try FreebuffUsageFetcher.parseSessionPayload(Data(payload.utf8))
        #expect(snapshot.dailyRemaining == 0)
        #expect(snapshot.toUsageSnapshot().primary?.usedPercent == 100)
    }

    @Test
    func `empty api key throws missing credentials`() async {
        await #expect(throws: FreebuffUsageError.missingCredentials) {
            try await FreebuffUsageFetcher.fetchUsage(apiKey: "   ")
        }
    }

    @Test
    func `endpoint override rejects plain HTTP`() {
        #expect(throws: FreebuffSettingsError.invalidEndpointOverride("FREEBUFF_API_URL")) {
            try FreebuffSettingsReader.validateEndpointOverrides(
                environment: ["FREEBUFF_API_URL": "http://www.freebuff.com"])
        }
    }

    // MARK: - Helpers

    private static func staticTransport(
        body: String,
        statusCode: Int = 200) -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            let response = try Self.makeResponse(
                url: try #require(request.url),
                body: body,
                statusCode: statusCode)
            return (response.1, response.0)
        }
    }

    private static func makeResponse(
        url: URL,
        body: String,
        statusCode: Int = 200) throws -> (HTTPURLResponse, Data)
    {
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])
        else {
            throw URLError(.badServerResponse)
        }
        return (response, Data(body.utf8))
    }
}
