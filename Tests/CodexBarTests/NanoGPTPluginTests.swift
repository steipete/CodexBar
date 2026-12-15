import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct NanoGPTPluginTests {
    static let managementKey = "sk-nano-mgmt-fixture"
    static let inferenceKey = "sk-nano-inference-fixture"
    static let managementURL = "https://nano-gpt.com/api/management/v1/subscription/usage"
    static let inferenceURL = "https://api.nano-gpt.com/api/subscription/v1/usage"
    static let balanceURL = "https://api.nano-gpt.com/api/check-balance"

    static let subscriptionFixture = #"""
    {"active":true,"state":"active","limits":{"dailyInputTokens":1000,"weeklyInputTokens":6000,"dailyImages":10},
     "dailyInputTokens":{"used":250,"remaining":750,"percentUsed":0.25,"resetAt":1788652800000},
     "weeklyInputTokens":{"used":1500,"remaining":4500,"percentUsed":0.25,"resetAt":1788739200000},
     "dailyImages":{"used":2,"remaining":8,"percentUsed":0.2,"resetAt":1788652800000},
     "period":{"currentPeriodEnd":"2026-10-05T00:00:00.000Z"}}
    """#

    static let balanceFixture = #"{"usd_balance":"12.34000000","nano_balance":"4.50000000"}"#

    final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(url: String, method: String, authorization: String?, apiKey: String?)] = []

        func record(_ request: URLRequest) {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.entries.append((
                request.url?.absoluteString ?? "",
                request.httpMethod ?? "",
                request.value(forHTTPHeaderField: "Authorization"),
                request.value(forHTTPHeaderField: "x-api-key")))
        }

        var requests: [(url: String, method: String, authorization: String?, apiKey: String?)] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.entries
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `management token reads subscription quotas without calling balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let log = RequestLog()
        let snapshot = try await Self.fetch(
            engine: engine,
            secret: Self.managementKey,
            body: Self.subscriptionFixture,
            log: log)
        #expect(snapshot.primary?.usedPercent == 25)
        #expect(snapshot.primary?.windowMinutes == 1440)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_788_652_800))
        #expect(snapshot.secondary?.usedPercent == 25)
        #expect(snapshot.secondary?.windowMinutes == 10080)
        #expect(snapshot.extraRateWindows?.first?.id == "daily-images")
        #expect(snapshot.extraRateWindows?.first?.window.usedPercent == 20)
        #expect(snapshot.subscriptionRenewsAt == Date(timeIntervalSince1970: 1_791_158_400))
        #expect(snapshot.dataConfidence == .exact)
        #expect(snapshot.details.first?.rows.map(\.value) == [
            "Active", "250 / 1,000", "1,500 / 6,000", "2 / 10", "Oct 5",
        ])
        #expect(log.requests.count == 1)
        #expect(log.requests.first?.url == Self.managementURL)
        #expect(log.requests.first?.method == "GET")
        #expect(log.requests.first?.authorization == "Bearer \(Self.managementKey)")
        #expect(log.requests.first?.apiKey == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `inference key adds routing and pay as you go balance`(engine: ProviderPluginEngineKind) async throws {
        let log = RequestLog()
        let body = Self.subscriptionFixture.replacingOccurrences(
            of: #""period":"#,
            with: #""routing":{"recommendedMode":"subscription"},"period":"#)
        let snapshot = try await Self.fetch(
            engine: engine,
            secret: Self.inferenceKey,
            body: body,
            balance: Self.balanceFixture,
            log: log)
        #expect(log.requests.map(\.url) == [Self.inferenceURL, Self.balanceURL])
        #expect(log.requests.map(\.method) == ["GET", "POST"])
        #expect(log.requests.allSatisfy { $0.authorization == "Bearer \(Self.inferenceKey)" })
        #expect(log.requests.last?.apiKey == Self.inferenceKey)
        #expect(snapshot.details.map(\.title) == ["Subscription", "Balance"])
        #expect(snapshot.details.last?.rows.map(\.label) == ["USD", "NANO"])
        #expect(snapshot.details.last?.rows.map(\.value) == ["$12.34", "4.5"])
        #expect(snapshot.details.first?.rows.last?.value == "subscription")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `failed balance request keeps subscription quotas`(engine: ProviderPluginEngineKind) async throws {
        let log = RequestLog()
        let snapshot = try await Self.fetch(
            engine: engine,
            secret: Self.inferenceKey,
            body: Self.subscriptionFixture,
            balance: "private-response",
            balanceCode: 500,
            log: log)
        #expect(snapshot.primary?.usedPercent == 25)
        #expect(snapshot.details.map(\.title) == ["Subscription"])
        #expect(log.requests.count == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `degraded grace and inactive states never invent usage`(engine: ProviderPluginEngineKind) async throws {
        let degraded = #"""
        {"active":true,"state":"grace","limits":{"dailyInputTokens":1000,"weeklyInputTokens":6000},
         "dailyInputTokens":{"used":0,"remaining":null,"percentUsed":null,"degraded":true,"resetAt":null},
         "weeklyInputTokens":{"used":1500,"remaining":4500,"percentUsed":0.25,"resetAt":1788739200000},
         "dailyImages":null,"period":{"currentPeriodEnd":"2026-10-05T00:00:00.000Z"}}
        """#
        let grace = try await Self.fetch(engine: engine, secret: Self.managementKey, body: degraded)
        #expect(grace.primary == nil)
        #expect(grace.secondary?.usedPercent == 25)
        #expect(grace.extraRateWindows == nil)
        #expect(grace.details.first?.rows.map(\.value) == [
            "Grace period", "Temporarily unavailable", "1,500 / 6,000", "Oct 5",
        ])

        let inactive = #"""
        {"active":false,"state":"inactive","limits":{},"dailyInputTokens":null,"weeklyInputTokens":null,
         "dailyImages":null,"period":{"currentPeriodEnd":null}}
        """#
        let paygo = try await Self.fetch(engine: engine, secret: Self.managementKey, body: inactive)
        #expect(paygo.primary == nil)
        #expect(paygo.secondary == nil)
        #expect(paygo.subscriptionRenewsAt == nil)
        #expect(paygo.details.first?.rows.map(\.value) == ["Inactive"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `degraded image quota is omitted from windows and kept as an unavailable row`(
        engine: ProviderPluginEngineKind) async throws
    {
        let body = #"""
        {"active":true,"state":"active","limits":{"dailyInputTokens":1000,"weeklyInputTokens":6000,"dailyImages":10},
         "dailyInputTokens":{"used":250,"remaining":750,"percentUsed":0.25,"resetAt":1788652800000},
         "weeklyInputTokens":{"used":1500,"remaining":4500,"percentUsed":0.25,"resetAt":1788739200000},
         "dailyImages":{"degraded":true,"used":null,"remaining":null,"percentUsed":null,"resetAt":null},
         "period":{"currentPeriodEnd":null}}
        """#
        let snapshot = try await Self.fetch(engine: engine, secret: Self.managementKey, body: body)
        #expect(snapshot.extraRateWindows == nil)
        #expect(snapshot.details.first?.rows.map(\.value) == [
            "Active", "250 / 1,000", "1,500 / 6,000", "Temporarily unavailable",
        ])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `overage stays above one hundred percent`(engine: ProviderPluginEngineKind) async throws {
        let body = #"""
        {"active":true,"state":"active","limits":{"dailyInputTokens":1000},
         "dailyInputTokens":{"used":1250,"remaining":-250,"percentUsed":1.25,"resetAt":1788652800000},
         "weeklyInputTokens":null,"dailyImages":null,"period":{"currentPeriodEnd":null}}
        """#
        let snapshot = try await Self.fetch(engine: engine, secret: Self.managementKey, body: body)
        #expect(snapshot.primary?.usedPercent == 125)
        #expect(snapshot.details.first?.rows[1].value == "1,250 / 1,000")
        #expect(snapshot.details.first?.rows[1].severity == .critical)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP failures remain classified without echoing bodies`(engine: ProviderPluginEngineKind) async {
        for (code, kind) in [
            (401, ProviderFetchClassifiedError.Kind.authenticationExpired), (403, .permissionDenied),
            (429, .rateLimited), (503, .providerUnavailable), (400, .apiFailure),
        ] {
            await Self.expectFailure("private-response", engine: engine, code: code, kind: kind)
        }
        await Self.expectFailure(
            #"{"error":{"code":"insufficient_scope","message":"private-response"}}"#,
            engine: engine,
            code: 403,
            kind: .permissionDenied)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed payloads fail closed`(engine: ProviderPluginEngineKind) async {
        for body in [
            "private-response",
            "null",
            "[]",
            "{}",
            #"{"state":"active","dailyInputTokens":"private-response"}"#,
        ] {
            await Self.expectFailure(body, engine: engine, kind: .parseFailure)
        }
        for (limits, quota) in [
            (#"{"dailyInputTokens":1000}"#, #"{"used":"250","percentUsed":0.25}"#),
            (#"{"dailyInputTokens":"1000"}"#, #"{"used":250,"percentUsed":0.25}"#),
            (#"{"dailyInputTokens":1000}"#, #"{"used":250,"percentUsed":"0.25"}"#),
            (#"{"dailyInputTokens":1000}"#, #"{"used":250,"percentUsed":0.25,"degraded":"yes"}"#),
        ] {
            let body = #"{"active":true,"state":"active","limits":\#(limits),"dailyInputTokens":\#(quota)}"#
            await Self.expectFailure(body, engine: engine, kind: .parseFailure)
        }
        await Self.expectFailure(
            #"{"active":true,"state":"active","limits":{},"period":{"currentPeriodEnd":5}}"#,
            engine: engine,
            kind: .parseFailure)
    }

    @Test
    func `registration uses only the explicit provider key and defaults off`() throws {
        let provider = try #require(UsageProvider(rawValue: "nanogpt"))
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.widgetSelectable)
        #expect(ProviderSelection(argument: "nano-gpt")?.asList == [.nanogpt])
        let credentials = try #require(descriptor.credentials)
        #expect(credentials.resolveToken(environment: ["NANOGPT_API_KEY": "fixture-key"])?.token == "fixture-key")
        #expect(credentials.resolveToken(environment: ["NANOGPT_API_KEY": "  "]) == nil)
        #expect(credentials.resolveToken(environment: ["OTHER_API_KEY": "fixture-key"]) == nil)
        let environment = ProviderConfigEnvironment.applyAPIKeyOverride(
            base: ["NANOGPT_API_KEY": "environment-key"],
            provider: provider,
            config: ProviderConfig(id: provider.instanceID, apiKey: "config-key"))
        #expect(environment["NANOGPT_API_KEY"] == "config-key")
    }

    private static func expectFailure(
        _ body: String,
        engine: ProviderPluginEngineKind,
        code: Int = 200,
        kind: ProviderFetchClassifiedError.Kind) async
    {
        do {
            _ = try await self.fetch(engine: engine, secret: self.managementKey, body: body, code: code)
            Issue.record("Expected classified failure")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == kind)
            #expect(!error.message.contains("private-response"))
        } catch {
            Issue.record("Unexpected failure: \(error)")
        }
    }

    private static func fetch(
        engine: ProviderPluginEngineKind,
        secret: String,
        body: String,
        balance: String? = nil,
        balanceCode: Int = 200,
        code: Int = 200,
        log: RequestLog = RequestLog()) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "nanogpt",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                log.record(request)
                let url = request.url?.absoluteString ?? ""
                let responseCode = url == Self.balanceURL ? balanceCode : code
                let responseBody = url == Self.balanceURL ? (balance ?? Self.balanceFixture) : body
                let response = try #require(HTTPURLResponse(
                    url: request.url!,
                    statusCode: responseCode,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                return (Data(responseBody.utf8), response)
            })
        return try await runtime.fetchUsage(
            secrets: ["NANOGPT_API_KEY": secret],
            now: Date(timeIntervalSince1970: 1_788_600_000))
    }
}
