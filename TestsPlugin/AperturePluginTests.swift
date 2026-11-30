import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AperturePluginTests {
    private static let now = ISO8601DateFormatter().date(from: "2026-04-20T18:30:00Z")!

    @Test(arguments: BundledPluginTestSupport.engines)
    func `parses ConnectRPC quotas zoned spend provider breakdown and 30 day history`(
        engine: ProviderPluginEngineKind) async throws
    {
        let recorder = RequestRecorder()
        let dailyRows = try Self.makeDailyHistory(
            throughLocalDay: "2026-04-20",
            count: 15,
            utcOffsetHours: 7,
            costForOffsetFromToday: { daysAgo in
                switch daysAgo {
                case 0: 3.25
                case 1...7: 2.00
                case 8...14: 1.00
                default: 0
                }
            })
        let usageJSON = try Self.jsonString([
            "daily": dailyRows,
            "models": [
                ["key": "gpt-5.4", "estimatedCostDollars": 18.5, "requestCount": 120],
                ["key": "claude-sonnet-4-6", "estimatedCostDollars": 9.25, "requestCount": 45],
                ["key": "shared-model", "estimatedCostDollars": 4.0, "requestCount": 20],
                ["key": "foo", "estimatedCostDollars": 1.5, "requestCount": 5],
            ],
        ])
        let quotasJSON = """
        {
          "buckets": [
            {
              "name": "daily-t1",
              "scope": "user",
              "currentNanodollars": "30000000000",
              "capacityNanodollars": "50000000000",
              "effectiveBalanceNanodollars": "30000000000",
              "rate": "$50/day",
              "active": true,
              "paused": false,
              "status": "QUOTA_STATUS_ACTIVE",
              "modelIds": ["openai/gpt-5.4", "openai/shared-model", "constructor/foo"]
            },
            {
              "name": "burst-t1",
              "scope": "user",
              "currentNanodollars": "12500000000",
              "capacityNanodollars": "50000000000",
              "effectiveBalanceNanodollars": "62500000000",
              "rate": "$10/hr",
              "active": true,
              "paused": false,
              "status": "QUOTA_STATUS_ACTIVE",
              "modelIds": ["anthropic/claude-sonnet-4-6", "gemini/shared-model"],
              "backupSources": [
                {
                  "name": "spill-t1",
                  "scope": "shared",
                  "currentNanodollars": "50000000000",
                  "capacityNanodollars": "100000000000",
                  "rate": "$100/wk",
                  "active": false,
                  "paused": false
                }
              ]
            }
          ]
        }
        """
        let runtime = try Self.runtime(
            engine: engine,
            recorder: recorder,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, #"{"loginName":"alice@example.com"}"#),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, usageJSON),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, quotasJSON),
            ])

        let snapshot = try await runtime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.tailnet.ts.net/v1/"],
            now: Self.now,
            timeZone: #require(TimeZone(identifier: "America/Los_Angeles")),
            sourceMode: .api,
            cookieSource: .off)

        let requests = recorder.requests
        #expect(requests.compactMap { $0.url?.absoluteString } == [
            "https://ai.tailnet.ts.net/aperture.chat.v1.ChatService/GetMe",
            "https://ai.tailnet.ts.net/aperture.chat.v1.ChatService/GetPersonalUsage",
            "https://ai.tailnet.ts.net/aperture.chat.v1.ChatService/GetMyQuotas",
        ])
        for request in requests {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1")
            #expect(request.value(forHTTPHeaderField: "X-Timezone") == "America/Los_Angeles")
        }
        let usageBody = try #require(requests[1].httpBody)
        let usageRequestBody = try #require(JSONSerialization.jsonObject(with: usageBody) as? [String: Any])
        #expect(usageRequestBody["days"] as? Int == 365)
        #expect(usageRequestBody["metric"] as? String == "PERSONAL_USAGE_METRIC_TOKENS")

        #expect(snapshot.primary?.usedPercent == 75)
        #expect(snapshot.primary?.resetDescription == "burst-t1 · $37.50 / $50.00 used")
        #expect(snapshot.identity?.accountOrganization == "Aperture (alice@example.com)")
        #expect(snapshot.identity?.accountEmail == "alice@example.com")
        #expect(snapshot.identity?.loginMethod == "Tailscale")

        let quotaSection = try #require(snapshot.details.first { $0.title == "Quota buckets" })
        #expect(quotaSection.rows.contains {
            $0.label == "daily-t1" && $0.value == "$30.00 left / $50.00"
        })
        #expect(quotaSection.rows.contains {
            $0.label == "burst-t1" && $0.value == "$12.50 left / $50.00"
        })
        #expect(quotaSection.rows.contains {
            $0.label.contains("spill-t1") && $0.value == "$50.00 left / $100.00"
        })

        let spendSection = try #require(snapshot.details.first { $0.title == "Estimated personal spend" })
        #expect(spendSection.rows.first { $0.label == "Today so far" }?.value == "$3.25")
        #expect(spendSection.rows.first { $0.label == "Last 7 full days" }?.value == "$14.00")
        #expect(spendSection.rows.first { $0.label == "Last 7 full days" }?
            .secondaryValue == "2026-04-13 to 2026-04-19")
        #expect(spendSection.rows.first { $0.label == "Daily average" }?.value == "$2.00")
        #expect(spendSection.rows.first { $0.label == "vs prior 7 days" }?.value == "+$7.00 (+100.0%)")

        let providerSection = try #require(snapshot.details.first { $0.title == "Estimated spend by provider" })
        #expect(providerSection.rows.map(\.label) == ["OpenAI", "Anthropic", "other", "Constructor"])
        #expect(providerSection.rows.first?.value == "$18.50")

        let dailySection = try #require(snapshot.details.first { $0.title == "Daily spend (last 30d)" })
        #expect(dailySection.rows.first?.label == "2026-04-20")
        #expect(dailySection.rows.first?.value == "$3.25")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `handles zero capacity large int64 nanodollars overdrafts and invalid budgets`(
        engine: ProviderPluginEngineKind) async throws
    {
        let zeroCapQuotas = """
        {
          "buckets": [
            {
              "name": "zero-cap",
              "scope": "user",
              "currentNanodollars": "0",
              "capacityNanodollars": "0",
              "effectiveBalanceNanodollars": "10000000000",
              "overdrafts": ["org-pool"]
            }
          ]
        }
        """
        let zeroRuntime = try Self.runtime(
            engine: engine,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, #"{}"#),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, #"{"daily":[]}"#),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, zeroCapQuotas),
            ])
        let zeroSnapshot = try await zeroRuntime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
            now: Self.now,
            timeZone: .gmt,
            sourceMode: .api,
            cookieSource: .off)
        #expect(zeroSnapshot.primary?.usedPercent == 100)
        #expect(zeroSnapshot.primary?.resetDescription == "$0.00 / $0.00 used")
        let zeroQuotas = try #require(zeroSnapshot.details.first { $0.title == "Quota buckets" })
        #expect(zeroQuotas.rows.contains { $0.label.contains("org-pool") && $0.value == "Unknown" })

        // Exceeds Number.MAX_SAFE_INTEGER (9_007_199_254_740_991): $20,000,000 capacity, $5,000,000 remaining -> 75%.
        let bigIntQuotas = """
        {
          "buckets": [
            {
              "name": "enterprise-pool",
              "scope": "user",
              "currentNanodollars": "5000000000000000",
              "capacityNanodollars": "20000000000000000",
              "effectiveBalanceNanodollars": "5000000000000000"
            }
          ]
        }
        """
        let bigIntRuntime = try Self.runtime(
            engine: engine,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, #"{}"#),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, #"{"daily":[]}"#),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, bigIntQuotas),
            ])
        let bigIntSnapshot = try await bigIntRuntime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
            now: Self.now,
            timeZone: .gmt,
            sourceMode: .api,
            cookieSource: .off)
        #expect(bigIntSnapshot.primary?.usedPercent == 75)

        let invalidBudgetQuotas = """
        {
          "buckets": [
            {
              "name": "broken",
              "scope": "user",
              "currentNanodollars": "0x10",
              "capacityNanodollars": 1.5,
              "effectiveBalanceNanodollars": true
            }
          ]
        }
        """
        let invalidRuntime = try Self.runtime(
            engine: engine,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, #"{}"#),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, #"{"daily":[]}"#),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, invalidBudgetQuotas),
            ])
        let invalidSnapshot = try await invalidRuntime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
            now: Self.now,
            timeZone: .gmt,
            sourceMode: .api,
            cookieSource: .off)
        #expect(invalidSnapshot.primary == nil)
        let brokenQuotas = try #require(invalidSnapshot.details.first { $0.title == "Quota buckets" })
        #expect(brokenQuotas.rows.contains { $0.label == "broken" && $0.value == "Unknown" })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `numeric spend dates do not hide valid quotas`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try Self.runtime(
            engine: engine,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, "{}"),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, #"{"daily":[{"date":0}]}"#),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, #"""
                {"buckets":[{"name":"personal","scope":"user","currentNanodollars":"50","capacityNanodollars":"100"}]}
                """#),
            ])
        let snapshot = try await runtime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
            now: Self.now,
            timeZone: .gmt,
            sourceMode: .api,
            cookieSource: .off)
        #expect(snapshot.primary?.usedPercent == 50)
        let spend = try #require(snapshot.details.first { $0.title == "Estimated personal spend" })
        #expect(spend.rows.first { $0.label == "Today so far" }?.value == "Unavailable")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `suppresses malformed daily dates and preserves negative credit adjustments`(
        engine: ProviderPluginEngineKind) async throws
    {
        let badDatesUsage = try Self.jsonString([
            "daily": [
                ["date": "2026-02-30T08:00:00Z", "estimatedCostDollars": 5.0],
                ["date": "2026-04-20T00:00:00Z", "estimatedCostDollars": 2.0],
            ],
        ])
        let badRuntime = try Self.runtime(
            engine: engine,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, #"{"loginName":"bob"}"#),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, badDatesUsage),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, #"{"buckets":[]}"#),
            ])
        let badSnapshot = try await badRuntime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
            now: Self.now,
            timeZone: .gmt,
            sourceMode: .api,
            cookieSource: .off)
        let badSpend = try #require(badSnapshot.details.first { $0.title == "Estimated personal spend" })
        #expect(badSpend.rows.first { $0.label == "Today so far" }?.value == "Unavailable")
        #expect(badSpend.rows.first { $0.label == "Last 7 full days" }?.value == "History incomplete")

        let negativeRows = try Self.makeDailyHistory(
            throughLocalDay: "2026-04-20",
            count: 8,
            utcOffsetHours: 0,
            costForOffsetFromToday: { daysAgo in daysAgo == 1 ? -1.5 : (daysAgo == 0 ? 0 : 2.0) })
        let creditUsage = try Self.jsonString(["daily": negativeRows])
        let creditRuntime = try Self.runtime(
            engine: engine,
            responses: [
                "/aperture.chat.v1.ChatService/GetMe": (200, #"{"loginName":"bob"}"#),
                "/aperture.chat.v1.ChatService/GetPersonalUsage": (200, creditUsage),
                "/aperture.chat.v1.ChatService/GetMyQuotas": (200, #"{"buckets":[]}"#),
            ])
        let creditSnapshot = try await creditRuntime.fetchUsage(
            settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
            now: Self.now,
            timeZone: .gmt,
            sourceMode: .api,
            cookieSource: .off)
        let creditSpend = try #require(creditSnapshot.details.first { $0.title == "Estimated personal spend" })
        #expect(creditSpend.rows.first { $0.label == "Today so far" }?.value == "$0.00")
        #expect(creditSpend.rows.first { $0.label == "Last 7 full days" }?.value == "$10.50")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `classifies HTTP JSON network and cancellation errors`(engine: ProviderPluginEngineKind) async throws {
        let statusCases: [(Int, ProviderFetchClassifiedError.Kind)] = [
            (401, .authenticationExpired),
            (403, .permissionDenied),
            (429, .rateLimited),
            (503, .providerUnavailable),
            (418, .apiFailure),
        ]
        for (status, expectedKind) in statusCases {
            let runtime = try Self.runtime(
                engine: engine,
                responses: ["/aperture.chat.v1.ChatService/GetMe": (status, "{}")])
            await #expect {
                try await runtime.fetchUsage(
                    settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
                    now: Self.now,
                    timeZone: .gmt,
                    sourceMode: .api,
                    cookieSource: .off)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == expectedKind
            }
        }

        let malformedRuntime = try Self.runtime(
            engine: engine,
            responses: ["/aperture.chat.v1.ChatService/GetMe": (200, "not-json")])
        await #expect {
            try await malformedRuntime.fetchUsage(
                settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
                now: Self.now,
                timeZone: .gmt,
                sourceMode: .api,
                cookieSource: .off)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
        }

        let offlineRuntime = try BundledPluginTestSupport.runtime(
            "aperture",
            engine: engine,
            transport: ProviderHTTPTransportHandler { _ in throw URLError(.cannotConnectToHost) })
        await #expect {
            try await offlineRuntime.fetchUsage(
                settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
                now: Self.now,
                timeZone: .gmt,
                sourceMode: .api,
                cookieSource: .off)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .networkFailure
        }

        let cancelledRuntime = try BundledPluginTestSupport.runtime(
            "aperture",
            engine: engine,
            transport: ProviderHTTPTransportHandler { _ in throw URLError(.cancelled) })
        await #expect {
            try await cancelledRuntime.fetchUsage(
                settings: ["APERTURE_BASE_URL": "https://ai.example.com"],
                now: Self.now,
                timeZone: .gmt,
                sourceMode: .api,
                cookieSource: .off)
        } throws: { error in
            (error as? ProviderFetchClassifiedError) == nil
        }
    }

    @Test
    func `endpoint only provider projects its URL without an API key`() throws {
        let spec = PluginProviderSpec(
            id: .trustedrouter,
            displayName: "Endpoint fixture",
            sessionLabel: "Quota",
            weeklyLabel: "Usage",
            dashboardURL: nil,
            color: .init(hex: 0),
            confetti: [],
            noDataMessage: "No cost history data.",
            endpoint: .init(
                environmentKey: "FIXTURE_BASE_URL",
                requirement: .required(.validated),
                resolve: { ProviderEndpointOverrideValidator().validatedURL($0["FIXTURE_BASE_URL"]) },
                field: .init(id: "fixture-url", title: "Base URL", subtitle: "", placeholder: nil)),
            requiresAPIKeyForFetch: false)
        let adapter = try #require(spec.makeCredentials())
        let config = ProviderConfig(id: spec.id.instanceID, enterpriseHost: "https://fixture.example.com")
        let environment = adapter.applyConfig(base: [:], config: config)
        #expect(environment == ["FIXTURE_BASE_URL": "https://fixture.example.com"])
        #expect(!adapter.supportsAPIKeyOverride)
        #expect(!adapter.requiresAPIKeyForAPISource)
        #expect(adapter.resolveToken(environment: environment) == nil)
        #expect(adapter.diagnosticAuthSummary(account: nil, config: nil, environment: environment, settings: nil)
            .configured)
    }

    @Test(arguments: [
        "https://gateway.example.test",
        "https://gateway.example.test/v1",
        "https://gateway.example.test?param=value",
        "https://gateway.example.test/#fragment",
        "http://gateway.example.test",
    ])
    func `config validation agrees with the Aperture endpoint resolver`(endpoint: String) {
        let allowed = endpoint == "https://gateway.example.test" || endpoint == "https://gateway.example.test/v1"
        let config = ProviderConfig(id: .aperture, enterpriseHost: endpoint)
        let issues = CodexBarConfigValidator.validate(CodexBarConfig(providers: [config]))
        #expect(issues.contains { $0.field == "enterpriseHost" && $0.code == "invalid_enterprise_host" } == !allowed)
    }

    private static func runtime(
        engine: ProviderPluginEngineKind,
        recorder: RequestRecorder? = nil,
        responses: [String: (Int, String)]) throws -> ProviderPluginRuntime
    {
        try BundledPluginTestSupport.runtime(
            "aperture",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                recorder?.append(request)
                let path = request.url?.path ?? ""
                let (status, body) = responses[path] ?? (404, "{}")
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]))
                return (Data(body.utf8), response)
            })
    }

    private static func makeDailyHistory(
        throughLocalDay endDay: String,
        count: Int,
        utcOffsetHours: Int,
        costForOffsetFromToday: (Int) -> Double) throws -> [[String: Any]]
    {
        let formatter = ISO8601DateFormatter()
        let baseMidnightUTC = try #require(formatter.date(from: "\(endDay)T00:00:00Z"))
        return (0..<count).map { daysAgo in
            let instant = baseMidnightUTC
                .addingTimeInterval(TimeInterval(-daysAgo * 86400 + utcOffsetHours * 3600))
            return [
                "date": formatter.string(from: instant),
                "estimatedCostDollars": costForOffsetFromToday(daysAgo),
                "requestCount": 10,
            ]
        }
    }

    private static func jsonString(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return try #require(String(bytes: data, encoding: .utf8))
    }
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []

    var requests: [URLRequest] {
        self.lock.withLock { self.stored }
    }

    func append(_ request: URLRequest) {
        self.lock.withLock { self.stored.append(request) }
    }
}
