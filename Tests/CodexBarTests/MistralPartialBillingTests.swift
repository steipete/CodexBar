import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MistralPartialBillingTests {
    private static let header = "ory_session_test=synthetic; csrftoken=synthetic-csrf"
    private static let credits = #"{"wallet_amount":40,"ongoing_usage_balance":5,"currency":"EUR"}"#

    @Test(arguments: [200, 404, 410, 500])
    func `unavailable billing preserves same-session allowances and credits without inventing spend`(status: Int)
        async throws
    {
        let html = try Self.subscriptionHTML()
        let usage = try await Self.fetch { request in
            #expect(request.value(forHTTPHeaderField: "Cookie") == Self.header)
            #expect(request.url?.host == "admin.mistral.ai")
            switch request.url?.path {
            case "/api/billing/v2/usage":
                return try Self.response(request, status: status, body: #"{"detail":"synthetic-private-body"}"#)
            case "/subscription": return try Self.response(request, status: 200, body: html)
            case "/api/billing/credits": return try Self.response(request, status: 200, body: Self.credits)
            default: throw URLError(.unsupportedURL)
            }
        }
        #expect(usage.primary?.usedPercent == 20)
        #expect(usage.extraRateWindows?.first { $0.id == "mistral-monthly-plan" }?.window.usedPercent == 37)
        #expect(usage.details.first?.rows.first?.usageValue == 35)
        #expect(usage.mistralUsage == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.costUsage == nil)
        #expect(usage.identity == nil)
        #expect(MistralProviderDescriptor.descriptor.tokenCost.isUsageUnavailable(usage))
    }

    @Test
    func `a credit balance alone survives unavailable billing without requesting the console`() async throws {
        let usage = try await Self.fetch { request in
            #expect(request.url?.host == "admin.mistral.ai")
            switch request.url?.path {
            case "/api/billing/v2/usage": return try Self.response(request, status: 502)
            case "/subscription": return try Self.response(request, status: 404)
            case "/api/billing/credits": return try Self.response(request, status: 200, body: Self.credits)
            default: throw URLError(.unsupportedURL)
            }
        }
        #expect(usage.primary == nil)
        #expect(usage.details.first?.title == "Credits")
        #expect(usage.details.first?.rows.first?.usageValue == 35)
        #expect(usage.mistralUsage == nil)
    }

    @Test(arguments: [302, 401, 403, 429])
    func `auth and rate-limit failures do not request supplemental data`(status: Int) async {
        await #expect(throws: MistralUsageError.self) {
            try await Self.fetch { request in
                #expect(request.url?.path == "/api/billing/v2/usage")
                return try Self.response(request, status: status)
            }
        }
    }

    @Test
    func `an unusable session never publishes an empty replacement`() async {
        await #expect(throws: MistralUsageError.self) {
            try await Self.fetch { request in
                #expect(request.url?.host == "admin.mistral.ai")
                return try Self.response(request, status: request.url?.path == "/api/billing/v2/usage" ? 500 : 404)
            }
        }
    }

    @Test
    func `supplemental session rejection reaches existing alternate-session recovery`() async {
        await #expect {
            try await Self.fetch { request in
                try Self.response(request, status: request.url?.path == "/api/billing/v2/usage" ? 404 : 401)
            }
        } throws: { error in
            if case MistralUsageError.invalidCredentials = error { return true }
            return false
        }
    }

    @Test
    func `usable allowances survive a rejected optional credit request`() async throws {
        let html = try Self.subscriptionHTML()
        let usage = try await Self.fetch { request in
            switch request.url?.path {
            case "/api/billing/v2/usage": try Self.response(request, status: 404)
            case "/subscription": try Self.response(request, status: 200, body: html)
            case "/api/billing/credits": try Self.response(request, status: 401)
            default: throw URLError(.unsupportedURL)
            }
        }
        #expect(usage.primary?.usedPercent == 20)
        #expect(usage.mistralUsage == nil)
    }

    @Test
    func `cancellation stops partial recovery`() async {
        await #expect(throws: CancellationError.self) {
            try await Self.fetch { request in
                if request.url?.path == "/api/billing/v2/usage" {
                    return try Self.response(request, status: 404)
                }
                #expect(request.url?.path == "/subscription")
                throw CancellationError()
            }
        }
    }

    private static func fetch(
        _ handler: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> UsageSnapshot
    {
        try await MistralWebFetchStrategy.fetchUsageWithVibe(
            cookieHeader: self.header,
            csrfToken: "synthetic-csrf",
            timeout: 60,
            transport: ProviderHTTPTransportHandler(handler))
    }

    private static func subscriptionHTML() throws -> String {
        let api = #"{"usage_percentage":20,"initial_budget":100,"currency":"EUR"}"#
        let vibe = #"{"usage_percentage":37,"initial_budget":200,"currency":"EUR"}"#
        let row = "7:{\"budget\":{\"api_budget\":\(api),\"vibe_budget\":\(vibe)}}\n"
        let data = try JSONSerialization.data(withJSONObject: [1, row])
        let push = try #require(String(bytes: data, encoding: .utf8))
        return "<script>self.__next_f.push(\(push))</script>"
    }

    private static func response(_ request: URLRequest, status: Int, body: String = "") throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let headers = status == 302 ? ["Location": "https://auth.mistral.ai/self-service/login/browser"] : nil
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers))
        return (Data(body.utf8), response)
    }
}
