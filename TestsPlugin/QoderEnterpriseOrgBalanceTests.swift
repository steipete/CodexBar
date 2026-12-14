import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CodexBarCore

struct QoderEnterpriseOrgBalanceTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise empty member exposes shared organization balance and plan refresh`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let invalidations = Counter()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedJSON),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: invalidations)

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.primary?.resetDescription == "0 / 0 credits")
        #expect(usage.primary?.resetsAt == Self.freshRefresh)
        #expect(usage.primary?.resetsAt != Self.fallbackEnd)
        #expect(usage.secondary?.usedPercent == 24)
        #expect(usage.secondary?.remainingPercent == 76)
        #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
        #expect(usage.secondary?.resetDescription != "20,000 / 80,000 credits")
        #expect(usage.secondary?.resetsAt == nil)
        #expect(usage.extraRateWindows == nil)
        #expect(usage.subscriptionRenewsAt == nil)

        let captured = requests.value
        #expect(captured.map(\.url?.path) == [
            "/api/v2/me/usages/big_model_credits",
            "/sash/api/v2/me/usage",
            "/api/v1/me/organization-shared-usages/big_model_credits",
            "/api/v1/me/userplan",
        ])
        #expect(captured.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "qoder.com" })
        #expect(captured.allSatisfy { $0.value(forHTTPHeaderField: "Origin") == "https://qoder.com" })
        #expect(captured.allSatisfy { $0.value(forHTTPHeaderField: "Referer") == "https://qoder.com/account/usage" })
        #expect(captured.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "session=fixture" })
        #expect(captured.dropFirst().allSatisfy { $0.timeoutInterval == 3 })
        #expect(invalidations.value == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Shared organization remaining balance wins over stale used counters`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedRemainingWinsJSON),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.secondary?.usedPercent == 24)
        #expect(usage.secondary?.remainingPercent == 76)
        #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
        #expect(usage.primary?.resetsAt == Self.freshRefresh)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Exhausted enterprise shared balance marks the window exhausted`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedExhaustedJSON),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.secondary?.usedPercent == 100)
        #expect(usage.secondary?.remainingPercent == 0)
        #expect(usage.secondary?.resetDescription == "5,000 / 5,000 credits")
        #expect(requests.value.count == 4)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `CamelCase enterprise shared quota without remaining derives the balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedCamelJSON),
            plan: Self.presentation(Self.planCamelJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.primary?.resetsAt == Self.freshRefresh)
        #expect(usage.secondary?.usedPercent == 24)
        #expect(usage.secondary?.remainingPercent == 76)
        #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise non-empty member skips supplemental organization requests`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            member: Self.nonzeroMemberJSON,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedJSON),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.primary?.resetDescription == "25 / 100 credits")
        #expect(usage.secondary == nil)
        #expect(requests.value.map(\.url?.path) == ["/api/v2/me/usages/big_model_credits"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Empty member total with legacy shared quota stays on the member endpoint`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            member: Self.legacySharedMemberJSON,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedJSON),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 20)
        #expect(usage.primary?.resetDescription == "200 / 1,000 credits")
        #expect(usage.secondary == nil)
        #expect(requests.value.map(\.url?.path) == ["/api/v2/me/usages/big_model_credits"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise plan failure keeps shared balance and member reset`(
        engine: ProviderPluginEngineKind) async throws
    {
        for plan in [
            Self.presentation(#"{"error":"server_error"}"#, status: 500),
            Self.presentation(#"{"error":"unauthorized"}"#, status: 401),
            Self.presentation(#"{"error":"forbidden"}"#, status: 403),
            Self.presentation("not json"),
            Self.presentation(#"{}"#),
            Self.presentation(#"{"next_refresh_date":"not-a-date"}"#),
            Self.presentation(#"{"next_refresh_date":0}"#),
            Self.presentation(#"{"next_refresh_date":"not-a-date","end_date":"not-a-date"}"#),
        ] {
            let requests = RequestLog()
            let invalidations = Counter()
            let runtime = try Self.runtime(
                engine: engine,
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: plan,
                requests: requests)
            let usage = try await Self.fetch(runtime, invalidations: invalidations)

            #expect(usage.primary?.usedPercent == 100)
            #expect(usage.primary?.resetsAt == Self.staleReset)
            #expect(usage.secondary?.usedPercent == 24)
            #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
            #expect(requests.value.count == 4)
            #expect(invalidations.value == 0)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise plan refresh falls back from missing or invalid next refresh to end date`(
        engine: ProviderPluginEngineKind) async throws
    {
        for planBody in [
            #"{"end_date": 1860000000000}"#,
            #"{"next_refresh_date": 0, "end_date": 1860000000000}"#,
            #"{"next_refresh_date": "not-a-date", "end_date": 1860000000000}"#,
        ] {
            let requests = RequestLog()
            let runtime = try Self.runtime(
                engine: engine,
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: Self.presentation(planBody),
                requests: requests)
            let usage = try await Self.fetch(runtime, invalidations: Counter())

            #expect(usage.primary?.usedPercent == 100)
            #expect(usage.primary?.resetsAt == Self.fallbackEnd)
            #expect(usage.secondary?.usedPercent == 24)
            #expect(requests.value.count == 4)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise plan refresh parses ISO and second timestamps`(
        engine: ProviderPluginEngineKind) async throws
    {
        for planBody in [
            #"{"next_refresh_date":"2028-08-16T00:53:20Z"}"#,
            #"{"next_refresh_date":1850000000}"#,
        ] {
            let requests = RequestLog()
            let runtime = try Self.runtime(
                engine: engine,
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: Self.presentation(planBody),
                requests: requests)
            let usage = try await Self.fetch(runtime, invalidations: Counter())

            #expect(usage.primary?.resetsAt == Self.freshRefresh)
            #expect(usage.secondary?.usedPercent == 24)
        }

        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedJSON),
            plan: Self.presentation(#"{"next_refresh_date":0,"end_date":1860000000}"#),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.resetsAt == Self.fallbackEnd)
        #expect(usage.secondary?.usedPercent == 24)
    }

    @Test(arguments: BundledPluginTestSupport.engines, [
        "401", "403", "404", "malformed", "empty-object", "missing-shared", "organization-pool-only",
        "zero-shared", "negative-shared", "remaining-over-total",
    ])
    func `Enterprise organization failures preserve the member snapshot without invalidation`(
        engine: ProviderPluginEngineKind,
        failure: String) async throws
    {
        let requests = RequestLog()
        let invalidations = Counter()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.failureShared(failure),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: invalidations)

        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.primary?.resetDescription == "0 / 0 credits")
        #expect(usage.primary?.resetsAt == Self.staleReset)
        #expect(usage.secondary == nil)
        #expect(requests.value.map(\.url?.path) == [
            "/api/v2/me/usages/big_model_credits",
            "/sash/api/v2/me/usage",
            "/api/v1/me/organization-shared-usages/big_model_credits",
        ])
        #expect(invalidations.value == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise deadline exhaustion between optional requests keeps completed data`(
        engine: ProviderPluginEngineKind) async throws
    {
        let base = Self.now.timeIntervalSince1970 * 1000

        let skipSharedRequests = RequestLog()
        let skipSharedClock = "var clockOffsets = [0, 0, 17000]; var clockCalls = 0; "
            + "Date.now = () => \(base) + (clockOffsets[clockCalls++] ?? 17000);\n"
        let skipSharedRuntime = try Self.clockRuntime(
            engine: engine,
            transport: Self.transport(
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: Self.presentation(Self.planJSON),
                requests: skipSharedRequests),
            clock: skipSharedClock)
        let skipSharedUsage = try await Self.fetch(skipSharedRuntime, invalidations: Counter())

        #expect(skipSharedUsage.primary?.usedPercent == 0)
        #expect(skipSharedUsage.secondary == nil)
        #expect(skipSharedRequests.value.map(\.url?.path) == [
            "/api/v2/me/usages/big_model_credits",
            "/sash/api/v2/me/usage",
        ])

        let skipPlanRequests = RequestLog()
        let skipPlanClock = "var clockOffsets = [0, 0, 0, 17000]; var clockCalls = 0; "
            + "Date.now = () => \(base) + (clockOffsets[clockCalls++] ?? 17000);\n"
        let skipPlanRuntime = try Self.clockRuntime(
            engine: engine,
            transport: Self.transport(
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: Self.presentation(Self.planJSON),
                requests: skipPlanRequests),
            clock: skipPlanClock)
        let skipPlanUsage = try await Self.fetch(skipPlanRuntime, invalidations: Counter())

        #expect(skipPlanUsage.primary?.usedPercent == 100)
        #expect(skipPlanUsage.primary?.resetsAt == Self.staleReset)
        #expect(skipPlanUsage.secondary?.usedPercent == 24)
        #expect(skipPlanUsage.secondary?.resetDescription == "1,200 / 5,000 credits")
        #expect(skipPlanRequests.value.map(\.url?.path) == [
            "/api/v2/me/usages/big_model_credits",
            "/sash/api/v2/me/usage",
            "/api/v1/me/organization-shared-usages/big_model_credits",
        ])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise optional timeouts fall back while cancellation propagates`(
        engine: ProviderPluginEngineKind) async throws
    {
        let paths = [
            "/api/v1/me/organization-shared-usages/big_model_credits",
            "/api/v1/me/userplan",
        ]
        for path in paths {
            for code in [URLError.timedOut, URLError.cancelled] {
                let requests = RequestLog()
                let runtime = try BundledPluginTestSupport.runtime(
                    "qoder",
                    engine: engine,
                    wallClock: Self.now,
                    transport: ProviderHTTPTransportHandler { request in
                        requests.append(request)
                        switch request.url?.path {
                        case "/api/v2/me/usages/big_model_credits":
                            return try Self.response(request, body: Self.memberJSON)
                        case "/sash/api/v2/me/usage":
                            return try Self.response(request, body: Self.enterpriseJSON)
                        case "/api/v1/me/organization-shared-usages/big_model_credits":
                            if path == "/api/v1/me/organization-shared-usages/big_model_credits" {
                                throw URLError(code)
                            }
                            return try Self.response(request, body: Self.sharedJSON)
                        case "/api/v1/me/userplan":
                            if path == "/api/v1/me/userplan" {
                                throw URLError(code)
                            }
                            return try Self.response(request, body: Self.planJSON)
                        default:
                            Issue.record("Unexpected Qoder request: \(request.url?.absoluteString ?? "nil")")
                            return try Self.response(request, body: "{}", status: 404)
                        }
                    })
                if code == .cancelled {
                    await #expect {
                        try await Self.fetch(runtime, invalidations: Counter())
                    } throws: { error in
                        error is CancellationError || (error as? URLError)?.code == .cancelled
                    }
                } else if path == paths[0] {
                    let usage = try await Self.fetch(runtime, invalidations: Counter())
                    #expect(usage.primary?.usedPercent == 0)
                    #expect(usage.secondary == nil)
                    #expect(usage.primary?.resetsAt == Self.staleReset)
                    #expect(requests.value.count == 3)
                } else {
                    let usage = try await Self.fetch(runtime, invalidations: Counter())
                    #expect(usage.primary?.usedPercent == 100)
                    #expect(usage.primary?.resetsAt == Self.staleReset)
                    #expect(usage.secondary?.usedPercent == 24)
                    #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
                    #expect(requests.value.count == 4)
                }
                #expect(requests.value.contains { $0.url?.path == path })
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise optional requests honor configured timeout and deadline budget`(
        engine: ProviderPluginEngineKind) async throws
    {
        for settings in [
            ["REQUEST_TIMEOUT": "1"],
            ["REQUEST_DEADLINE_MILLIS": String(Self.now.addingTimeInterval(2).timeIntervalSince1970 * 1000)],
        ] {
            let requests = RequestLog()
            let runtime = try Self.runtime(
                engine: engine,
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: Self.presentation(Self.planJSON),
                requests: requests)
            _ = try await Self.fetch(runtime, invalidations: Counter(), settings: settings)
            let captured = requests.value
            #expect(captured.count == 4)
            #expect(captured.dropFirst().allSatisfy { $0.timeoutInterval == 1 })
        }

        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedJSON),
            plan: Self.presentation(Self.planJSON),
            requests: requests)
        let closeDeadline = String(Self.now.addingTimeInterval(0.5).timeIntervalSince1970 * 1000)
        let usage = try await Self.fetch(
            runtime,
            invalidations: Counter(),
            settings: ["REQUEST_DEADLINE_MILLIS": closeDeadline])

        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.secondary == nil)
        #expect(requests.value.map(\.url?.path) == ["/api/v2/me/usages/big_model_credits"])

        let tightRequests = RequestLog()
        let tightRuntime = try Self.runtime(
            engine: engine,
            sash: Self.presentation(Self.enterpriseJSON),
            shared: Self.presentation(Self.sharedJSON),
            plan: Self.presentation(Self.planJSON),
            requests: tightRequests)
        let tightDeadline = String(Self.now.addingTimeInterval(1.2).timeIntervalSince1970 * 1000)
        let tightUsage = try await Self.fetch(
            tightRuntime,
            invalidations: Counter(),
            settings: ["REQUEST_DEADLINE_MILLIS": tightDeadline])

        #expect(tightUsage.primary?.usedPercent == 0)
        #expect(tightUsage.secondary == nil)
        #expect(tightRequests.value.map(\.url?.path) == ["/api/v2/me/usages/big_model_credits"])

        let shrinkingRequests = RequestLog()
        let base = Self.now.timeIntervalSince1970 * 1000
        let shrinkingClock = "var clockOffsets = [0, 0, 1000, 2000]; var clockCalls = 0; "
            + "Date.now = () => \(base) + (clockOffsets[clockCalls++] ?? 17000);\n"
        let shrinkingRuntime = try Self.clockRuntime(
            engine: engine,
            transport: Self.transport(
                sash: Self.presentation(Self.enterpriseJSON),
                shared: Self.presentation(Self.sharedJSON),
                plan: Self.presentation(Self.planJSON),
                requests: shrinkingRequests),
            clock: shrinkingClock)
        let shrinkingDeadline = String(base + 3500)
        _ = try await Self.fetch(
            shrinkingRuntime,
            invalidations: Counter(),
            settings: ["REQUEST_DEADLINE_MILLIS": shrinkingDeadline])

        let captured = shrinkingRequests.value
        #expect(captured.count == 4)
        #expect(captured.dropFirst().map(\.timeoutInterval) == [3, 2, 1])
    }

    private struct Presentation {
        let body: String
        let status: Int
    }

    private static func presentation(_ body: String, status: Int = 200) -> Presentation {
        Presentation(body: body, status: status)
    }

    private static func failureShared(_ failure: String) -> Presentation {
        switch failure {
        case "401":
            self.presentation(#"{"error":"unauthorized"}"#, status: 401)
        case "403":
            self.presentation(#"{"error":"forbidden"}"#, status: 403)
        case "404":
            self.presentation(#"{"error":"not found"}"#, status: 404)
        case "empty-object":
            self.presentation("{}")
        case "missing-shared":
            self.presentation(#"{"shared_quota":{}}"#)
        case "organization-pool-only":
            self
                .presentation(
                    #"{"organization_pool":{"used_value":20000,"limit_value":80000,"remaining_value":60000}}"#)
        case "zero-shared":
            self.presentation(self.sharedJSON.replacingOccurrences(
                of: "\"limit_value\": 5000",
                with: "\"limit_value\": 0"))
        case "negative-shared":
            self.presentation(self.sharedJSON.replacingOccurrences(
                of: "\"used_value\": 1200",
                with: "\"used_value\": -1"))
        case "remaining-over-total":
            self.presentation(self.sharedJSON.replacingOccurrences(
                of: "\"remaining_value\": 3800",
                with: "\"remaining_value\": 6000"))
        default:
            self.presentation("not json")
        }
    }

    private static func runtime(
        engine: ProviderPluginEngineKind,
        member: String = Self.memberJSON,
        sash: Presentation,
        shared: Presentation,
        plan: Presentation?,
        requests: RequestLog) throws -> ProviderPluginRuntime
    {
        try BundledPluginTestSupport.runtime(
            "qoder",
            engine: engine,
            wallClock: self.now,
            transport: self.transport(
                member: member,
                sash: sash,
                shared: shared,
                plan: plan,
                requests: requests))
    }

    private static func transport(
        member: String = Self.memberJSON,
        sash: Presentation,
        shared: Presentation,
        plan: Presentation?,
        requests: RequestLog) -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            requests.append(request)
            switch request.url?.path {
            case "/api/v2/me/usages/big_model_credits":
                return try Self.response(request, body: member)
            case "/sash/api/v2/me/usage":
                return try Self.response(request, body: sash.body, status: sash.status)
            case "/api/v1/me/organization-shared-usages/big_model_credits":
                return try Self.response(request, body: shared.body, status: shared.status)
            case "/api/v1/me/userplan":
                if let plan {
                    return try Self.response(request, body: plan.body, status: plan.status)
                }
                Issue.record("Unexpected Qoder plan request")
                return try Self.response(request, body: "{}", status: 404)
            default:
                Issue.record("Unexpected Qoder request: \(request.url?.absoluteString ?? "nil")")
                return try Self.response(request, body: "{}", status: 404)
            }
        }
    }

    private static func clockRuntime(
        engine: ProviderPluginEngineKind,
        transport: any ProviderHTTPTransport,
        clock: String) throws -> ProviderPluginRuntime
    {
        let bundle = try #require(CodexBarCoreResources.bundle)
        let url = try #require(bundle.url(forResource: "qoder", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        return try ProviderPluginRuntime(
            source: clock + source,
            resourceBundle: bundle,
            transport: transport,
            timeout: 300,
            contextOptions: BundledPluginTestSupport.contextOptions,
            engine: engine)
    }

    private static func fetch(
        _ runtime: ProviderPluginRuntime,
        invalidations: Counter,
        settings: [String: String] = [:]) async throws -> UsageSnapshot
    {
        try await runtime.fetchUsage(
            settings: settings,
            now: self.now,
            timeZone: TimeZone(identifier: "UTC")!,
            cookieInvalidator: { _ in invalidations.increment() },
            cookieResolver: { _, _ in "session=fixture" })
    }

    private static func response(
        _ request: URLRequest,
        body: String,
        status: Int = 200) throws -> (Data, HTTPURLResponse)
    {
        let response = try #require(HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }

    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [URLRequest] = []

        func append(_ request: URLRequest) {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.storage.append(request)
        }

        var value: [URLRequest] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.storage
        }
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let freshRefresh = Date(timeIntervalSince1970: 1_850_000_000)
    private static let fallbackEnd = Date(timeIntervalSince1970: 1_860_000_000)
    private static let staleReset = Date(timeIntervalSince1970: 1_767_225_600)

    private static let memberJSON = """
    {
      "quota_key": "big_model_credits",
      "status": "active",
      "total_quota": {
        "quota_summary": {
          "used_value": 0,
          "limit_value": 0,
          "remaining_value": 0,
          "usage_percentage": 0,
          "unit": "credits"
        },
        "quota_detail": []
      },
      "nextResetAt": 1767225600000
    }
    """

    private static let nonzeroMemberJSON = """
    {
      "quota_key": "big_model_credits",
      "status": "active",
      "total_quota": {
        "quota_summary": {
          "used_value": 25,
          "limit_value": 100,
          "remaining_value": 75,
          "usage_percentage": 25,
          "unit": "credits"
        },
        "quota_detail": []
      },
      "nextResetAt": 1800000000000
    }
    """

    private static let legacySharedMemberJSON = """
    {
      "quota_key": "big_model_credits",
      "total_quota": {
        "quota_summary": {
          "used_value": 0,
          "limit_value": 0,
          "remaining_value": 0,
          "usage_percentage": 0,
          "unit": "credits"
        }
      },
      "shared_quota": {
        "quota_summary": {
          "used_value": 200,
          "limit_value": 1000,
          "remaining_value": 800,
          "usage_percentage": 20,
          "unit": "credits"
        }
      },
      "nextResetAt": 1767225600000
    }
    """

    private static let enterpriseJSON = """
    {
      "displayMode": "enterprise",
      "enterpriseUsage": {
        "detailUrl": "https://qoder.com/account/usage",
        "openMode": "systemDeepLink"
      }
    }
    """

    private static let sharedJSON = """
    {
      "user_id": "<redacted>",
      "organization_id": "<redacted>",
      "quota_key": "big_model_credits",
      "shared_quota": {
        "quota_summary": {
          "used_value": 1200,
          "limit_value": 5000,
          "remaining_value": 3800,
          "usage_percentage": 24,
          "unit": "credits"
        },
        "quota_detail": [
          {
            "id": "00000000-0000-0000-0000-000000000002",
            "limit_value": 5000,
            "used_value": 1200,
            "remaining_value": 3800,
            "unit": "credits",
            "is_active": true,
            "usage_percentage": 24,
            "expires_at": 1800000000000,
            "source": "ORGANIZATION_RESOURCE_PACKAGE",
            "status": "ACTIVE"
          }
        ]
      },
      "organization_pool": {
        "used_value": 20000,
        "limit_value": 80000,
        "remaining_value": 60000,
        "usage_percentage": 25,
        "unit": "credits"
      }
    }
    """

    private static let sharedRemainingWinsJSON = """
    {
      "quota_key": "big_model_credits",
      "shared_quota": {
        "quota_summary": {
          "used_value": 5000,
          "limit_value": 5000,
          "remaining_value": 3800,
          "usage_percentage": 100,
          "unit": "credits"
        }
      },
      "organization_pool": {
        "used_value": 20000,
        "limit_value": 80000,
        "remaining_value": 60000,
        "usage_percentage": 25,
        "unit": "credits"
      }
    }
    """

    private static let sharedExhaustedJSON = """
    {
      "quota_key": "big_model_credits",
      "shared_quota": {
        "quota_summary": {
          "used_value": 1200,
          "limit_value": 5000,
          "remaining_value": 0,
          "usage_percentage": 24,
          "unit": "credits"
        }
      }
    }
    """

    private static let sharedCamelJSON = """
    {
      "quota_key": "big_model_credits",
      "sharedQuota": {
        "quotaSummary": {
          "usedValue": 1200,
          "limitValue": 5000,
          "usagePercentage": 24,
          "unit": "credits"
        }
      }
    }
    """

    private static let planCamelJSON = """
    {
      "nextRefreshDate": 1850000000000
    }
    """

    private static let planJSON = """
    {
      "id": "plan-fixture",
      "plan_tier": "PLAN_TIER_TEAM",
      "plan_tier_name": "PLAN_TIER_TEAM",
      "status": "USER_PLAN_STATUS_ACTIVE",
      "start_date": 1795363200000,
      "end_date": 1860000000000,
      "next_refresh_date": 1850000000000
    }
    """
}
