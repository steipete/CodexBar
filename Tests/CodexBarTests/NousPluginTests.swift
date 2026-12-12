import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct NousPluginTests {
    static let account = #"""
    {
      "user": {"email": "dev@example.com"},
      "organisation": {"name": "Example account"},
      "subscription": {
        "plan": "Ultra", "monthly_credits": 220, "credits_remaining": 55,
        "rollover_credits": 0, "current_period_end": "2026-10-12T04:29:00.000Z"
      },
      "purchased_credits_remaining": 19.25,
      "paid_service_access": {"has_active_subscription": true, "total_usable_credits": 74.25}
    }
    """#

    @Test(arguments: BundledPluginTestSupport.engines)
    func `subscription and purchased credits remain separate`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await Self.fetch(Self.account, engine: engine)
        #expect(snapshot.primary?.usedPercent == 75)
        #expect(snapshot.primary?.windowMinutes == nil)
        #expect(snapshot.primary?.resetsAt == NousSettingsReader.parseISODate("2026-10-12T04:29:00.000Z"))
        #expect(snapshot.subscriptionRenewsAt == snapshot.primary?.resetsAt)
        #expect(snapshot.identity?.providerID == .nous)
        #expect(snapshot.identity?.accountEmail == "dev@example.com")
        #expect(snapshot.identity?.accountOrganization == "Example account")
        #expect(snapshot.identity?.loginMethod == "Ultra")
        #expect(snapshot.details.map(\.title) == ["Subscription", "Credits"])
        #expect(snapshot.details[0].rows[0].value == "$55.00 of $220.00 left")
        #expect(snapshot.details[1].rows.map(\.value) == ["$19.25", "$74.25"])
        #expect(snapshot.providerCost == nil)
        #expect(snapshot.dataConfidence == .exact)
    }

    /// Shape of a live Hermes Plus/Ultra response (#5126): usage windows plus a zero legacy credit grant.
    static let windowAccount = #"""
    {
      "user": {"email": "dev@example.com"},
      "organisation": {"name": "Example account"},
      "subscription": {
        "plan": "Ultra", "tier": 9, "monthly_credits": 0, "credits_remaining": 0,
        "rollover_credits": 0, "current_period_end": "2026-12-31T23:57:39.000Z"
      },
      "purchased_credits_remaining": 2.5,
      "paid_service_access": {"has_active_subscription": true, "total_usable_credits": 2.5},
      "usage_window": {
        "gauges": [
          {"id": "day", "scope": "all", "label": "Today", "used_bp": 8, "resets_at_ms": 1796267319208},
          {"id": "week", "scope": "all", "label": "This week", "used_bp": 3915, "resets_at_ms": 1796485692221},
          {"id": "month", "scope": "all", "label": "This month", "used_bp": 4041, "resets_at_ms": 1798761459000}
        ],
        "day_used_bp": 8, "week_used_bp": 3915, "month_used_bp": 4041, "keep_going_on_credits": false
      }
    }
    """#

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage windows map to daily weekly and monthly meters`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await Self.fetch(Self.windowAccount, engine: engine)
        let windows = try [#require(snapshot.primary), #require(snapshot.secondary), #require(snapshot.tertiary)]
        #expect(windows.map(\.usedPercent) == [0.08, 39.15, 40.41])
        #expect(windows.map(\.windowMinutes) == [1440, 10080, 43200])
        #expect(windows.compactMap(\.resetsAt) == [1_796_267_319_208, 1_796_485_692_221, 1_798_761_459_000].map {
            Date(timeIntervalSince1970: TimeInterval($0) / 1000)
        })
        #expect(snapshot.extraRateWindows == nil)
        #expect(snapshot.subscriptionRenewsAt == NousSettingsReader.parseISODate("2026-12-31T23:57:39.000Z"))
        #expect(snapshot.identity?.loginMethod == "Ultra")
        // The zero legacy grant is not shown as "$0.00 left"; top-up credits stay separate.
        #expect(snapshot.details.map(\.title) == ["Subscription", "Credits"])
        #expect(snapshot.details[0].rows.map(\.label) == ["Renews"])
        #expect(snapshot.details[1].rows.map(\.value) == ["$2.50", "$2.50"])
        #expect(snapshot.dataConfidence == .exact)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage window gauges follow Hermes parsing rules`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await Self.fetch(#"""
        {"subscription":{"plan":"Plus","monthly_credits":0,"credits_remaining":0},
         "usage_window":{"gauges":[
           {"id":"day","scope":"all","used_bp":10000},
           {"id":"day","scope":"all","used_bp":5},
           {"id":"week","scope":"all","used_bp":12.5},
           {"id":"month","scope":"workspace","used_bp":10},
           {"id":"month","scope":"all","used_bp":10001},
           {"id":"top_tier","scope":"top_tier","label":"Large models","used_bp":2500,"resets_at_ms":1798761459000},
           "bad"
         ]}}
        """#, engine: engine)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetsAt == nil)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.tertiary == nil)
        let extra = try #require(snapshot.extraRateWindows)
        #expect(extra.map(\.id) == ["nous-top_tier"])
        #expect(extra.map(\.title) == ["Large models (monthly)"])
        #expect(extra.map(\.window.usedPercent) == [25])
        #expect(snapshot.details.flatMap(\.rows).isEmpty)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unusable usage windows fall back to legacy credits`(engine: ProviderPluginEngineKind) async throws {
        for window in [#"null"#, #"{"gauges":[]}"#, #"{"gauges":[{"id":"day","scope":"all","used_bp":-1}]}"#] {
            let snapshot = try await Self.fetch(#"""
            {"subscription":{"monthly_credits":220,"credits_remaining":55},"usage_window":\#(window)}
            """#, engine: engine)
            #expect(snapshot.primary?.usedPercent == 75)
            #expect(snapshot.primary?.windowMinutes == nil)
            #expect(snapshot.secondary == nil)
            #expect(snapshot.details[0].rows[0].value == "$55.00 of $220.00 left")
        }
        do {
            _ = try await Self.fetch(#"{"usage_window":{"gauges":"day"}}"#, engine: engine)
            Issue.record("Account without credits or usable windows was accepted")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .parseFailure)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `decimal amounts and exhausted balances are preserved`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await Self.fetch(#"""
        {"subscription":{"monthly_credits":"22","credits_remaining":"0","rollover_credits":"1.5"},
         "purchased_credits_remaining":"3.25"}
        """#, engine: engine)
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.details[0].rows[1].value == "$1.50")
        #expect(snapshot.details[1].rows[0].value == "$3.25")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `free and partial accounts do not invent quota or money`(engine: ProviderPluginEngineKind) async throws {
        let free = try await Self.fetch(#"{"subscription":null,"purchased_credits_remaining":0}"#, engine: engine)
        #expect(free.primary == nil)
        #expect(free.details.flatMap(\.rows).map(\.value) == ["$0.00"])
        let partial = try await Self.fetch(
            #"{"subscription":{"plan":"Ultra","monthly_credits":220}}"#,
            engine: engine)
        #expect(partial.primary == nil)
        #expect(partial.details.flatMap(\.rows).map(\.label) == ["Monthly grant"])
        #expect(partial.details.flatMap(\.rows).map(\.value) == ["$220.00"])
    }

    @Test(
        arguments: ["true", "false", "\"NaN\"", "\"Infinity\"", "\"\"", "[]", "{}", "1e400"],
        BundledPluginTestSupport.engines)
    func `invalid amounts fail instead of publishing exact zero`(
        value: String,
        engine: ProviderPluginEngineKind) async throws
    {
        do {
            _ = try await Self.fetch("{\"purchased_credits_remaining\":\(value)}", engine: engine)
            Issue.record("Malformed amount was accepted")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .parseFailure)
        }
    }

    @Test(arguments: ["null", "[]", "{}", "{\"subscription\":{}}"], BundledPluginTestSupport.engines)
    func `empty account responses stay unavailable`(body: String, engine: ProviderPluginEngineKind) async throws {
        do {
            _ = try await Self.fetch(body, engine: engine)
            Issue.record("Empty account was accepted")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .parseFailure)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `requests use the declared origin token and deadline`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try BundledPluginTestSupport.runtime(
            "nous",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.absoluteString == "https://preview.nousresearch.com/api/oauth/account")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
                #expect(request.timeoutInterval == 15)
                return try Self.response(request, body: Self.account)
            })
        _ = try await runtime.fetchUsage(
            settings: ["PORTAL_URL": "https://preview.nousresearch.com"],
            secrets: ["NOUS_PORTAL_ACCESS_TOKEN": "fixture-token"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `expired server sessions defer renewal to Hermes`(engine: ProviderPluginEngineKind) async throws {
        do {
            _ = try await Self.fetch("{}", engine: engine, status: 401)
            Issue.record("Unauthorized request succeeded")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .authenticationExpired)
            #expect(error.message.contains("Run `hermes`"))
        }
    }

    @Test
    func `daily and large model allowances reach presentation consumers`() {
        let daily = RateWindow(usedPercent: 25, windowMinutes: 1440, resetsAt: nil, resetDescription: nil)
        let weekly = RateWindow(usedPercent: 50, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)
        let extra = NamedRateWindow(id: "nous-top_tier", title: "Large models (monthly)", window: weekly)
        let snapshot = UsageSnapshot(
            primary: daily, secondary: weekly, extraRateWindows: [extra], updatedAt: Date())
        let presentation = NousProviderDescriptor.descriptor.presentation
        #expect(presentation.semanticWindows(snapshot: snapshot).session == daily)
        #expect(presentation.semanticWindows(snapshot: snapshot).weekly == weekly)
        #expect(presentation.extraRateWindows(snapshot: snapshot) == [extra])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unknown gauge IDs and implausible resets keep valid usage`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await Self.fetch(#"""
        {"usage_window":{"gauges":[
          {"id":"day","scope":"all","used_bp":2500,"resets_at_ms":999999999999999},
          {"id":"constructor","scope":"top_tier","label":"Special allowance","used_bp":5000}]}}
        """#, engine: engine)
        #expect(snapshot.primary?.usedPercent == 25)
        #expect(snapshot.primary?.resetsAt == nil)
        #expect(snapshot.extraRateWindows?.first?.window.windowMinutes == nil)
        #expect(snapshot.extraRateWindows?.first?.title == "Special allowance")
    }

    @Test(arguments: [false, true])
    func `CLI keeps the Nous connection diagnostic in verbose mode`(verbose: Bool) async throws {
        let result = try await Self.fetchWithStoredCredential(runtime: .cli, verbose: verbose)
        #expect(result.diagnostic == (verbose ? "portal=portal.nousresearch.com credential=hermes" : nil))
    }

    static func fetchWithStoredCredential(
        runtime: ProviderRuntime,
        verbose: Bool,
        storedHost: String = "portal.nousresearch.com") async throws -> ProviderFetchResult
    {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("nous-fetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let auth = """
        {"providers":{"nous":{"access_token":"fixture-token","portal_base_url":"https://\(storedHost)"}}}
        """
        try Data(auth.utf8).write(to: home.appendingPathComponent("auth.json"))
        let env = ["HOME": home.path, NousSettingsReader.hermesHomeEnvironmentKey: home.path]
        let browser = BrowserDetection(cacheTTL: 0)
        let strategy = NousAPIFetchStrategy(transport: ProviderHTTPTransportHandler { request in
            #expect(request.url?.absoluteString == "https://portal.nousresearch.com/api/oauth/account")
            return try Self.response(request, body: Self.account)
        })
        return try await strategy.fetch(ProviderFetchContext(
            runtime: runtime,
            sourceMode: .api,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: verbose,
            env: env,
            settings: nil,
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browser, environment: env),
            browserDetection: browser))
    }

    static func fetch(
        _ body: String,
        engine: ProviderPluginEngineKind,
        status: Int = 200) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "nous",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                try Self.response(request, body: body, status: status)
            })
        return try await runtime.fetchUsage(
            settings: ["PORTAL_URL": "https://portal.nousresearch.com"],
            secrets: ["NOUS_PORTAL_ACCESS_TOKEN": "fixture-token"])
    }

    private static func response(
        _ request: URLRequest,
        body: String,
        status: Int = 200) throws -> (Data, URLResponse)
    {
        let response = try #require(HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }
}
