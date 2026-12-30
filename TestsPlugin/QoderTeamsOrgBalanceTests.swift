import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct QoderTeamsOrgBalanceTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `Teams empty member exposes the organization balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let invalidations = Counter()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.organizationJSON),
            clockOffsets: [0, 15600],
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: invalidations)

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.primary?.resetDescription == "0 / 0 credits")
        #expect(usage.primary?.resetsAt == Self.refreshDate)
        #expect(usage.secondary?.usedPercent == 24)
        #expect(usage.secondary?.remainingPercent == 76)
        #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
        #expect(usage.secondary?.resetsAt == nil)
        #expect(usage.extraRateWindows == nil)
        #expect(usage.subscriptionRenewsAt == nil)

        let captured = requests.value
        #expect(captured.count == 2)
        #expect(captured.last?.timeoutInterval == 3)
        #expect(captured.contains { $0.url?.path == "/api/v2/me/usages/big_model_credits" })
        #expect(captured.contains { $0.url?.path == "/sash/api/v2/me/usage" })
        #expect(captured.allSatisfy { $0.url?.host == "qoder.com" })
        #expect(invalidations.value == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise user in Qoder display mode uses the organization package`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.enterpriseOrganizationJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_798_732_800))
        let balance = try #require(usage.secondary)
        #expect(abs(balance.usedPercent - 2500.0 / 6000 * 100) < 0.000_001)
        #expect(balance.resetDescription == "2,500 / 6,000 credits")
        #expect(requests.value.map(\.url?.path) == [
            "/api/v2/me/usages/big_model_credits", "/sash/api/v2/me/usage",
        ])
    }

    @Test(arguments: BundledPluginTestSupport.engines, [0, -1])
    func `Zero or negative refreshAt falls back to expiresAt`(
        engine: ProviderPluginEngineKind,
        refreshAt: Int) async throws
    {
        let payload = Self.organizationJSON
            .replacingOccurrences(of: "\"refreshAt\": 1800000000000", with: "\"refreshAt\": \(refreshAt)")
            .replacingOccurrences(of: "\"expiresAt\": 1800000000000", with: "\"expiresAt\": 1798732800000")
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(payload),
            requests: RequestLog())
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_798_732_800))
    }

    @Test(arguments: BundledPluginTestSupport.engines, [0, -1])
    func `Zero or negative nextResetAt omits bogus epoch reset date`(
        engine: ProviderPluginEngineKind,
        nextResetAt: Int) async throws
    {
        let member = Self.nonzeroMemberJSON
            .replacingOccurrences(of: "\"nextResetAt\": 1800000000000", with: "\"nextResetAt\": \(nextResetAt)")
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.organizationJSON),
            member: member,
            requests: RequestLog())
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.resetsAt == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Non-empty member skips the supplemental request`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.organizationJSON),
            member: Self.nonzeroMemberJSON,
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.primary?.resetDescription == "25 / 100 credits")
        #expect(usage.secondary == nil)
        #expect(requests.value.count == 1)
        #expect(!requests.value.contains { $0.url?.path == "/sash/api/v2/me/usage" })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `isQuotaExceeded marks the organization balance exhausted without remaining credits`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.exhaustedOrganizationJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.secondary?.usedPercent == 100)
        #expect(usage.secondary?.remainingPercent == 0)
        #expect(usage.secondary?.resetDescription == "5,000 / 5,000 credits")
        #expect(requests.value.count == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `A positive balance wins over used capacity`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.positiveBalanceOrganizationJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.secondary?.usedPercent == 98)
        #expect(usage.secondary?.remainingPercent == 2)
        #expect(usage.secondary?.resetDescription == "4,900 / 5,000 credits")
        #expect(usage.secondary?.remainingPercent ?? 0 > 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `isQuotaExceeded exhausts a missing remaining counter`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.flagOnlyExhaustedOrganizationJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.secondary?.usedPercent == 100)
        #expect(usage.secondary?.remainingPercent == 0)
        #expect(
            usage.secondary?.resetDescription == nil,
            "A flag-only exhaustion must not invent a numeric balance detail")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Personal user type does not accept the organization package`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.personalOrganizationJSON),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.secondary == nil)
        #expect(requests.value.count == 2)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Supplemental request is skipped after the fetch budget is consumed`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.organizationJSON),
            clockOffsets: [0, 17000],
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: Counter())

        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.secondary == nil)
        #expect(requests.value.count == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Sash failure preserves the empty member snapshot`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let invalidations = Counter()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.reply(Self.failureJSON, status: 401),
            requests: requests)
        let usage = try await Self.fetch(runtime, invalidations: invalidations)

        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.primary?.resetDescription == "0 / 0 credits")
        #expect(usage.secondary == nil)
        #expect(requests.value.count == 2)
        #expect(invalidations.value == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `supplemental timeout falls back but cancellation propagates`(
        engine: ProviderPluginEngineKind) async throws
    {
        for code in [URLError.timedOut, URLError.cancelled] {
            let failure: Reply = { _ in throw URLError(code) }
            for (presentation, shared, plan, count) in [
                (failure, Self.shared, failure, 2),
                (Self.enterprise, failure, failure, 3),
                (Self.enterprise, Self.shared, failure, 4),
            ] {
                let requests = RequestLog()
                let invalidations = Counter()
                let runtime = try Self.runtime(
                    engine: engine, presentation: presentation, shared: shared, plan: plan, requests: requests)
                if code == .cancelled {
                    await #expect {
                        try await Self.fetch(runtime, invalidations: invalidations)
                    } throws: { error in
                        error is CancellationError || (error as? URLError)?.code == .cancelled
                    }
                } else {
                    let usage = try await Self.fetch(runtime, invalidations: invalidations)
                    #expect(usage.primary?.resetsAt == Self.memberReset)
                    #expect(usage.secondary?.remainingPercent == (count == 4 ? 76 : nil))
                }
                #expect(requests.value.count == count)
                #expect(invalidations.value == 0)
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise shows only the member shared balance and refreshes the empty plan`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = RequestLog()
        let runtime = try Self.runtime(
            engine: engine,
            presentation: Self.enterprise,
            shared: Self.shared,
            plan: Self.reply(#"{"next_refresh_date":1850000000000,"end_date":1860000000000}"#),
            requests: requests)
        let origin = "https://qoder.com.cn"
        let usage = try await runtime.fetchUsage(
            settings: ["REQUEST_TIMEOUT": "1"],
            now: Self.now,
            cookieSource: .manual,
            cookieSessionResolver: { domain, cachedOnly in
                guard !cachedOnly, domain == "qoder.com.cn" else { return nil }
                return .init(header: "session=fixture", source: "manual", origin: origin)
            })

        #expect(usage.identity?.loginMethod == "manual / qoder.com.cn")
        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_850_000_000))
        #expect(usage.secondary?.remainingPercent == 76)
        #expect(usage.secondary?.resetDescription == "1,200 / 5,000 credits")
        #expect(usage.secondary?.resetsAt == nil)
        #expect(requests.value.map(\.url?.path) == [
            "/api/v2/me/usages/big_model_credits", "/sash/api/v2/me/usage",
            "/api/v1/me/organization-shared-usages/big_model_credits", "/api/v1/me/userplan",
        ])
        #expect(requests.value.allSatisfy { $0.url?.host == "qoder.com.cn" && $0.httpMethod == "GET" })
        #expect(requests.value.allSatisfy { $0.timeoutInterval == 1 })
        #expect(requests.value.allSatisfy { $0.value(forHTTPHeaderField: "Origin") == origin })
        #expect(requests.value.allSatisfy { $0.value(forHTTPHeaderField: "Referer") == origin + "/account/usage" })
        #expect(requests.value.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "session=fixture" })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise rejects invalid shared quotas without requesting a plan or invalidating cookies`(
        engine: ProviderPluginEngineKind) async throws
    {
        for response in [
            Self.reply("{}", status: 401),
            Self.reply("not JSON"),
            Self.reply(#"{"organization_pool":{"used_value":10,"limit_value":100}}"#),
            Self.reply(#"{"shared_quota":{"quota_summary":{"used_value":0,"limit_value":0}}}"#),
            Self.reply(#"{"shared_quota":{"quota_summary":{"used_value":-1,"limit_value":10}}}"#),
            Self.reply(#"{"shared_quota":{"quota_summary":{"used_value":0,"limit_value":1,"remaining_value":2}}}"#),
        ] {
            let requests = RequestLog()
            let invalidations = Counter()
            let runtime = try Self.runtime(
                engine: engine, presentation: Self.enterprise, shared: response, requests: requests)
            let usage = try await Self.fetch(runtime, invalidations: invalidations)

            #expect(usage.primary?.usedPercent == 0)
            #expect(usage.primary?.resetsAt == Self.memberReset)
            #expect(usage.secondary == nil)
            #expect(requests.value.count == 3)
            #expect(invalidations.value == 0)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Enterprise keeps a valid balance when the plan date is unavailable`(
        engine: ProviderPluginEngineKind) async throws
    {
        for (plan, reset) in [
            (Self.reply("{}", status: 403), Self.memberReset),
            (Self.reply("not JSON"), Self.memberReset),
            (
                Self.reply(#"{"next_refresh_date":0,"end_date":1860000000000}"#),
                Date(timeIntervalSince1970: 1_860_000_000)),
        ] {
            let invalidations = Counter()
            let runtime = try Self.runtime(
                engine: engine, presentation: Self.enterprise, shared: Self.shared, plan: plan, requests: RequestLog())
            let usage = try await Self.fetch(runtime, invalidations: invalidations)

            #expect(usage.primary?.resetsAt == reset)
            #expect(usage.secondary?.remainingPercent == 76)
            #expect(invalidations.value == 0)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Each optional lookup keeps the original timeout and checks the elapsed budget`(
        engine: ProviderPluginEngineKind) async throws
    {
        for (offsets, count, remaining) in [
            ([0, 15600, 17000], 2, nil as Double?),
            ([0, 0, 15600, 17000], 3, 76),
        ] {
            let requests = RequestLog()
            let runtime = try Self.runtime(
                engine: engine,
                presentation: Self.enterprise,
                shared: Self.shared,
                clockOffsets: offsets,
                requests: requests)
            let usage = try await Self.fetch(runtime, invalidations: Counter())

            #expect(requests.value.count == count)
            #expect(requests.value.dropFirst().allSatisfy { $0.timeoutInterval == 3 })
            #expect(usage.secondary?.remainingPercent == remaining)
            #expect(usage.primary?.resetsAt == Self.memberReset)
        }
    }

    @Test(arguments: [
        ("text/html; charset=utf-8", "Sign in"),
        ("application/json", "  <!DOCTYPE html><html>Sign in</html>"),
    ], BundledPluginTestSupport.engines)
    func `HTTP 200 HTML login page evicts stale session and fails over`(
        htmlCase: (contentType: String, body: String),
        engine: ProviderPluginEngineKind) async throws
    {
        let stale = ProviderPluginCookieSession(
            header: "session=stale", source: "First", origin: "https://qoder.com")
        let fresh = ProviderPluginCookieSession(
            header: "session=fresh", source: "Second", origin: "https://qoder.com")
        let sessions = SessionQueue([stale, fresh])
        let rejected = StringLog()
        let runtime = try BundledPluginTestSupport.runtime(
            "qoder",
            engine: engine,
            wallClock: Self.now,
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let cookie = request.value(forHTTPHeaderField: "Cookie")
                if cookie == stale.header {
                    let response = try #require(HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": htmlCase.contentType]))
                    return (Data(htmlCase.body.utf8), response)
                }
                return try BundledPluginTestSupport.response(request, body: Self.nonzeroMemberJSON)
            })
        let utc = try #require(TimeZone(identifier: "UTC"))
        let usage = try await runtime.fetchUsage(
            now: Self.now,
            timeZone: utc,
            cookieSource: .auto,
            cookieSessionResolver: { domain, cachedOnly in
                guard !cachedOnly, domain == "qoder.com" else { return nil }
                return await sessions.next()
            },
            cookieSessionInvalidator: { domain, id in
                #expect(domain == "qoder.com")
                rejected.append(id)
            })
        #expect(usage.primary?.usedPercent == 25)
        #expect(rejected.value == [stale.id])
    }

    @Test(arguments: [
        (429, ProviderFetchClassifiedError.Kind.rateLimited),
        (503, .providerUnavailable),
    ], BundledPluginTestSupport.engines)
    func `HTTP 429 and 503 classify as transient failures without evicting cookies`(
        statusCase: (status: Int, kind: ProviderFetchClassifiedError.Kind),
        engine: ProviderPluginEngineKind) async throws
    {
        let invalidations = Counter()
        let runtime = try BundledPluginTestSupport.runtime(
            "qoder",
            engine: engine,
            wallClock: Self.now,
            transport: ProviderHTTPTransportHandler { request in
                try BundledPluginTestSupport.response(request, body: #"{"error":"busy"}"#, status: statusCase.status)
            })
        let utc = try #require(TimeZone(identifier: "UTC"))
        await #expect {
            try await runtime.fetchUsage(
                now: Self.now,
                timeZone: utc,
                cookieSource: .manual,
                cookieInvalidator: { _ in invalidations.increment() },
                cookieResolver: { _, _ in "session=fixture" })
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == statusCase.kind }
        #expect(invalidations.value == 0)
    }

    private actor SessionQueue {
        private var sessions: [ProviderPluginCookieSession]

        init(_ sessions: [ProviderPluginCookieSession]) {
            self.sessions = sessions
        }

        func next() -> ProviderPluginCookieSession? {
            self.sessions.isEmpty ? nil : self.sessions.removeFirst()
        }
    }

    private final class StringLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        func append(_ entry: String) {
            self.lock.withLock { self.storage.append(entry) }
        }

        var value: [String] {
            self.lock.withLock { self.storage }
        }
    }

    private static let memberReset = Date(timeIntervalSince1970: 1_767_225_600)
    private static let enterprise = reply("""
    {"displayMode":"enterprise","enterpriseUsage":{"detailUrl":"https://qoder.com/account/usage"}}
    """)
    private static let shared = reply("""
    {
      "shared_quota": {"quota_summary": {
        "used_value": 1200, "limit_value": 5000, "remaining_value": 3800, "unit": "credits"
      }},
      "organization_pool": {"used_value": 20000, "limit_value": 80000, "remaining_value": 60000}
    }
    """)

    private typealias Reply = @Sendable (URLRequest) throws -> (Data, URLResponse)

    private static func reply(_ body: String, status: Int = 200) -> Reply {
        { try BundledPluginTestSupport.response($0, body: body, status: status) }
    }

    private static func runtime(
        engine: ProviderPluginEngineKind,
        presentation: @escaping Reply,
        member: String = Self.memberJSON,
        shared: Reply? = nil,
        plan: Reply? = nil,
        clockOffsets: [Int]? = nil,
        requests: RequestLog) throws -> ProviderPluginRuntime
    {
        let transport = ProviderHTTPTransportHandler { request in
            requests.append(request)
            switch request.url?.path {
            case "/api/v2/me/usages/big_model_credits":
                return try BundledPluginTestSupport.response(request, body: member)
            case "/sash/api/v2/me/usage":
                return try presentation(request)
            case "/api/v1/me/organization-shared-usages/big_model_credits":
                let reply = try #require(shared)
                return try reply(request)
            case "/api/v1/me/userplan":
                let reply = try #require(plan)
                return try reply(request)
            default:
                Issue.record("Unexpected Qoder request: \(request.url?.absoluteString ?? "nil")")
                return try BundledPluginTestSupport.response(request, body: "{}", status: 404)
            }
        }
        guard let clockOffsets else {
            return try BundledPluginTestSupport.runtime(
                "qoder", engine: engine, wallClock: self.now, transport: transport)
        }
        let bundle = try #require(CodexBarCoreResources.bundle)
        let url = try #require(bundle.url(forResource: "qoder", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let clock = "const offsets = \(clockOffsets); Date.now = () => \(self.now.timeIntervalSince1970 * 1000) "
            + "+ (offsets.shift() ?? 17000);\n"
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
        invalidations: Counter) async throws -> UsageSnapshot
    {
        try await runtime.fetchUsage(
            now: self.now,
            timeZone: TimeZone(identifier: "UTC")!,
            cookieInvalidator: { _ in invalidations.increment() },
            cookieResolver: { _, _ in "session=fixture" })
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
    private static let refreshDate = Date(timeIntervalSince1970: 1_800_000_000)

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

    private static let organizationJSON = """
    {
      "displayMode": "qoder",
      "qoderUsage": {
        "userType": "teams",
        "usageType": "credits",
        "isQuotaExceeded": false,
        "expiresAt": 1800000000000,
        "refreshAt": 1800000000000,
        "userQuota": {
          "total": 0,
          "used": 0,
          "remaining": 0,
          "percentage": 0,
          "unit": "credits"
        },
        "orgResourcePackage": {
          "used": 1200,
          "remaining": 3800,
          "percentage": 0.24,
          "unit": "credits",
          "cap": 5000,
          "available": true
        },
        "isPlanQuotaProrated": false
      }
    }
    """

    private static let enterpriseOrganizationJSON = """
    {
      "displayMode": "qoder",
      "qoderUsage": {
        "userType": "enterprise",
        "expiresAt": 1798732800000,
        "userQuota": null,
        "addOnQuota": null,
        "orgResourcePackage": {
          "total": 6000,
          "used": 2500,
          "remaining": 3500,
          "percentage": 42,
          "unit": "credits",
          "available": true,
          "cap": 6000
        }
      }
    }
    """

    private static let exhaustedOrganizationJSON = organizationJSON
        .replacingOccurrences(of: "\"isQuotaExceeded\": false", with: "\"isQuotaExceeded\": true")
        .replacingOccurrences(of: "\"used\": 1200", with: "\"used\": 0")
        .replacingOccurrences(of: "\"remaining\": 3800", with: "\"remaining\": 0")

    private static let positiveBalanceOrganizationJSON = organizationJSON
        .replacingOccurrences(of: "\"isQuotaExceeded\": false", with: "\"isQuotaExceeded\": true")
        .replacingOccurrences(of: "\"used\": 1200", with: "\"used\": 5000")
        .replacingOccurrences(of: "\"remaining\": 3800", with: "\"remaining\": 100")

    private static let flagOnlyExhaustedOrganizationJSON = exhaustedOrganizationJSON
        .replacingOccurrences(of: "\"remaining\": 0,", with: "")

    private static let personalOrganizationJSON = organizationJSON.replacingOccurrences(
        of: "\"userType\": \"teams\"",
        with: "\"userType\": \"personal\"")

    private static let failureJSON = #"{"error":"unauthorized"}"#
}
