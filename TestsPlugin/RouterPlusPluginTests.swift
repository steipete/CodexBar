import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct RouterPlusPluginTests {
    private static let usageURL = "https://api.routerplus.com/v1/usage"
    private static let consolePassURL = "https://app.routerplus.com/console/pass"
    private static let now = Date(timeIntervalSince1970: 1_798_452_000)

    private static let activityBody = """
    {"data":[{"date":"2026-12-27","input_tokens":1000000,"cached_input_tokens":500000,\
    "output_tokens":100000}],"from":"2026-12-26","to":"2026-12-28","group_by":"day"}
    """

    private static let passPage = """
    <!doctype html><html data-auth="in"><h2>RouterPlus Pass Plus</h2>
    <div class="ps-used">$14.06 <small>of $312 used</small></div>
    <div class="ps-facts"><span>Renews January 26 for $10</span><span>Card ending 5881</span></div></html>
    """

    private static let passResponse = """
    {"balance_usd":0.98971,"credited_usd":1.0,"spent_usd":0.01029,"recent_attempts":[
    {"request_id":"pass-1","model":"deepseek/deepseek-v4.1-flash-1214","outcome":"completed",
    "cost_usd":0,"billing_source":"house","inference_cost_usd":0.0125,
    "inference_price_source":"platform_list","price_snapshot_id":"pass:deepseek-peak-2026-12"},
    {"request_id":"pass-2","model":"deepseek/deepseek-v4.1-flash-1214","outcome":"failed",
    "cost_usd":0,"billing_source":"house","inference_cost_usd":0.0075,
    "price_snapshot_id":"pass:deepseek-peak-2026-12"},
    {"request_id":"credit","model":"claude-sonnet-4-5","outcome":"completed","cost_usd":0.01,
    "billing_source":"house","inference_cost_usd":0.01,"price_snapshot_id":"5d2c"},
    {"request_id":"byok","model":"claude-sonnet-4-5","outcome":"completed","cost_usd":0,
    "billing_source":"byok","inference_cost_usd":null,"price_snapshot_id":null}]}
    """

    /// Redacted `GET /v1/usage` response in the documented shape.
    private static let usageResponse = """
    {"balance_usd":0.98971,"credited_usd":1.0,"spent_usd":0.01029,"recent_attempts":[{"request_id":"0b6f6a4e",\
    "deployment":"provider-b","model":"claude-sonnet-4-5","outcome":"completed","usage_provenance":"observed",\
    "input_tokens":1200,"output_tokens":350,"cost_usd":0.00669,"billing_source":"house",\
    "inference_cost_usd":0.00669,"inference_price_source":"platform_list","price_snapshot_id":"5d2c",\
    "fee_policy_version":"house-pass-through-v1","at":"2026-09-04T09:12:33.104Z"}]}
    """

    @Test(arguments: BundledPluginTestSupport.engines)
    func `documented response yields USD amounts without a quota window`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine)
        // Lifetime spend over lifetime credit is not a quota, so it must never reach session alerts.
        #expect(usage.primary == nil)
        #expect(usage.detailRow(label: "Balance")?.value == "$0.99")
        #expect(usage.detailRow(label: "Spent")?.value == "$0.01")
        #expect(usage.detailRow(label: "Credited")?.value == "$1.00")
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `zero credited and overspent balances preserve honest amounts`(
        engine: ProviderPluginEngineKind) async throws
    {
        let unused = try await Self.fetch(
            engine, body: #"{"balance_usd":0,"credited_usd":0,"spent_usd":0,"recent_attempts":[]}"#)
        #expect(unused.primary == nil)
        #expect(unused.detailRow(label: "Balance")?.value == "$0.00")
        #expect(unused.detailRow(label: "Spent")?.value == "$0.00")
        #expect(unused.detailRow(label: "Credited")?.value == "$0.00")
        let overspent = try await Self.fetch(
            engine, body: #"{"balance_usd":-10,"credited_usd":50,"spent_usd":60,"recent_attempts":[]}"#)
        #expect(overspent.primary == nil)
        #expect(overspent.detailRow(label: "Balance")?.value == "-$10.00")
        #expect(overspent.detailRow(label: "Spent")?.value == "$60.00")
        #expect(overspent.detailRow(label: "Credited")?.value == "$50.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass attempts fall back to the last 20 attempts without a ledger source`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine, body: Self.passResponse)
        #expect(usage.primary == nil)
        #expect(usage.detailRow(label: "Balance")?.value == "$0.99")
        let pass = try #require(usage.details.first { $0.title == "RouterPlus Pass (last 20)" })
        #expect(pass.rows.map(\.label) == ["Usage", "Attempts"])
        #expect(pass.rows.map(\.value) == ["$0.02", "2"])
        #expect(usage.details.map(\.title) == ["Credits", "RouterPlus Pass (last 20)"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass attempts remain visible when the key has no balance fields`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            body: #"{"balance_usd":null,"credited_usd":null,"spent_usd":null,"recent_attempts":["# +
                #"{"cost_usd":0,"billing_source":"house","inference_cost_usd":0.5,"price_snapshot_id":"pass:deepseek-peak-2026-12"}]}"#)
        #expect(usage.details.map(\.title) == ["RouterPlus Pass (last 20)"])
        #expect(usage.detailRow(label: "Usage")?.value == "$0.50")
        #expect(usage.detailRow(label: "Attempts")?.value == "1")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass section stays hidden without Pass attempts or a Pass plan`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine)
        #expect(usage.details.map(\.title) == ["Credits"])
        #expect(usage.detailRow(label: "Attempts") == nil)
        let empty = try await Self.fetch(
            engine, body: #"{"balance_usd":0,"credited_usd":0,"spent_usd":0,"recent_attempts":[]}"#)
        #expect(empty.details.map(\.title) == ["Credits"])
    }

    @Test
    func `management key reads the monthly Pass draw from the activity ledger`() async throws {
        let engine = BundledPluginTestSupport.engines[0]
        let activityURL = "https://api.routerplus.com/v1/activity?group_by=day&from=2026-12-26&to=2026-12-28" +
            "&model=deepseek%2Fdeepseek-v4.1-flash-1214"
        let usage = try await Self.fetch(
            engine,
            body: Self.passResponse,
            settings: ["ROUTERPLUS_PASS_PLAN": "plus", "ROUTERPLUS_PASS_RENEWAL_DAY": "26"],
            secrets: ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture"],
            routes: [activityURL: (Self.activityBody, 200)],
            expectedCalls: 2)
        #expect(abs((usage.primary?.usedPercent ?? -1) - (0.273 / 260 * 100)) < 0.000001)
        #expect(usage.primary?.title == "RouterPlus Pass")
        #expect(usage.primary?.windowMinutes == 43200)
        #expect(usage.primary?.resetDescription == "$0.27 / $260.00")
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_800_921_600))
        let pass = try #require(usage.details.first { $0.title == "RouterPlus Pass" })
        #expect(pass.rows.map(\.label) == ["Usage", "Limit", "Remaining", "Plan"])
        #expect(pass.rows.map(\.value) == ["$0.27", "$260.00", "$259.73", "Pass Plus"])
        #expect(usage.details.map(\.title) == ["Credits", "RouterPlus Pass"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `console cookie reads the exact Pass page and overrides the configured plan`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            body: Self.passResponse,
            settings: ["ROUTERPLUS_PASS_PLAN": "max", "ROUTERPLUS_PASS_RENEWAL_DAY": "26"],
            secrets: ["ROUTERPLUS_SESSION_COOKIE": "Cookie: session=fixture"],
            routes: [Self.consolePassURL: (Self.passPage, 200)],
            expectedCalls: 2)
        #expect(abs((usage.primary?.usedPercent ?? -1) - (14.06 / 312 * 100)) < 0.000001)
        #expect(usage.primary?.resetDescription == "$14.06 / $312.00")
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_800_921_600))
        let pass = try #require(usage.details.first { $0.title == "RouterPlus Pass" })
        #expect(pass.rows.map(\.value) == ["$14.06", "$312.00", "$297.94", "Pass Plus"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `console page handles grouped amounts sub-cent usage and ending plans`(
        engine: ProviderPluginEngineKind) async throws
    {
        let pages = [
            (
                """
                <!doctype html><html data-auth="in"><h2>RouterPlus Pass Max</h2>
                <div class="ps-used">$1,234.56 <small>of $1,500 used</small></div>
                <div class="ps-facts"><span>Renews January 29 for $10</span></div></html>
                """,
                ["ROUTERPLUS_PASS_RENEWAL_DAY": "26"],
                ["$1,234.56 / $1,500.00", "Pass Max"]),
            (
                """
                <!doctype html><html data-auth="in"><h2>RouterPlus Pass</h2>
                <div class="ps-used">Under $0.01 <small>of $125 used</small></div>
                <div class="ps-facts"><span>Renews January 29 for $10</span></div></html>
                """,
                ["ROUTERPLUS_PASS_RENEWAL_DAY": "26"],
                ["$0.01 / $125.00", "Pass"]),
            (
                """
                <!doctype html><html data-auth="in"><h2>RouterPlus Pass Plus</h2>
                <div class="ps-used">$14.06 <small>of $260 used</small></div>
                <div class="ps-facts"><span>Ends January 29</span></div></html>
                """,
                ["ROUTERPLUS_PASS_RENEWAL_DAY": "26"],
                ["$14.06 / $260.00", "Pass Plus"]),
        ]
        for (page, settings, expected) in pages {
            let usage = try await Self.fetch(
                engine,
                settings: settings,
                secrets: ["ROUTERPLUS_SESSION_COOKIE": "session=fixture"],
                routes: [Self.consolePassURL: (page, 200)],
                expectedCalls: 2)
            #expect(usage.primary?.resetDescription == expected[0])
            #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_801_180_800))
            #expect(usage.detailRow(label: "Plan")?.value == expected[1])
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `failed management lookup falls back to the console cookie`(
        engine: ProviderPluginEngineKind) async throws
    {
        let activityURL = "https://api.routerplus.com/v1/activity?group_by=day&from=2026-12-26&to=2026-12-28" +
            "&model=deepseek%2Fdeepseek-v4.1-flash-1214"
        let usage = try await Self.fetch(
            engine,
            body: Self.passResponse,
            settings: ["ROUTERPLUS_PASS_RENEWAL_DAY": "26"],
            secrets: ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture", "ROUTERPLUS_SESSION_COOKIE": "session=fixture"],
            routes: [
                activityURL: (#"{"error":"private-marker"}"#, 404),
                Self.consolePassURL: (Self.passPage, 200),
            ],
            expectedCalls: 3)
        #expect(usage.primary?.resetDescription == "$14.06 / $312.00")
        #expect(usage.detailRow(label: "Plan")?.value == "Pass Plus")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `configured Pass credentials probe the ledger without recent Pass attempts`(
        engine: ProviderPluginEngineKind) async throws
    {
        let activityURL = "https://api.routerplus.com/v1/activity?group_by=day&from=2026-12-01&to=2026-12-28" +
            "&model=deepseek%2Fdeepseek-v4.1-flash-1214"
        let managed = try await Self.fetch(
            engine,
            secrets: ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture"],
            routes: [activityURL: (Self.activityBody, 200)],
            expectedCalls: 2)
        #expect(managed.primary?.resetDescription == "$0.27 / $125.00")
        #expect(managed.detailRow(label: "Plan")?.value == "Pass")
        let cookie = try await Self.fetch(
            engine,
            secrets: ["ROUTERPLUS_SESSION_COOKIE": "session=fixture"],
            routes: [Self.consolePassURL: (Self.passPage, 200)],
            expectedCalls: 2)
        #expect(cookie.primary?.resetDescription == "$14.06 / $312.00")
        #expect(cookie.detailRow(label: "Plan")?.value == "Pass Plus")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Pass allowance override and renewal day set the monthly window`(
        engine: ProviderPluginEngineKind) async throws
    {
        let activityURL = "https://api.routerplus.com/v1/activity?group_by=day&from=2026-12-01&to=2026-12-28" +
            "&model=deepseek%2Fdeepseek-v4.1-flash-1214"
        let usage = try await Self.fetch(
            engine,
            body: Self.passResponse,
            settings: ["ROUTERPLUS_PASS_PLAN": "max", "ROUTERPLUS_PASS_ALLOWANCE_USD": "1500.50"],
            secrets: ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture"],
            routes: [activityURL: (Self.activityBody, 200)],
            expectedCalls: 2)
        #expect(usage.primary?.resetDescription == "$0.27 / $1,500.50")
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(usage.detailRow(label: "Plan")?.value == "Pass Max")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid Pass settings fail before fetching`(engine: ProviderPluginEngineKind) async {
        for settings in [
            ["ROUTERPLUS_PASS_PLAN": "pro"],
            ["ROUTERPLUS_PASS_RENEWAL_DAY": "0"],
            ["ROUTERPLUS_PASS_RENEWAL_DAY": "32"],
            ["ROUTERPLUS_PASS_RENEWAL_DAY": "x"],
            ["ROUTERPLUS_PASS_ALLOWANCE_USD": "0"],
            ["ROUTERPLUS_PASS_ALLOWANCE_USD": "-1"],
            ["ROUTERPLUS_PASS_ALLOWANCE_USD": "abc"],
        ] {
            await #expect {
                try await Self.fetch(engine, settings: settings, expectedCalls: 0)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed counters fail closed without disclosing the response`(engine: ProviderPluginEngineKind) async {
        for body in [
            "not-json", "[]", "{}",
            #"{"balance_usd":1,"credited_usd":1,"recent_attempts":[]}"#,
            #"{"balance_usd":null,"credited_usd":1,"spent_usd":0,"recent_attempts":[]}"#,
            #"{"balance_usd":1,"credited_usd":null,"spent_usd":0,"recent_attempts":[]}"#,
            #"{"balance_usd":"1","credited_usd":1,"spent_usd":0,"recent_attempts":[]}"#,
            #"{"balance_usd":1,"credited_usd":-1,"spent_usd":0,"recent_attempts":[]}"#,
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":-1,"recent_attempts":[]}"#,
            #"{"balance_usd":true,"credited_usd":1,"spent_usd":0,"recent_attempts":[]}"#,
            #"{"balance_usd":1e309,"credited_usd":1,"spent_usd":0,"recent_attempts":[]}"#,
            #"{"balance_usd":1,"credited_usd":1e309,"spent_usd":0,"recent_attempts":[]}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, body: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed Pass attempts fail closed`(engine: ProviderPluginEngineKind) async {
        let pass = #"{"cost_usd":0,"billing_source":"house","inference_cost_usd":INVALID,"price_snapshot_id":SNAPSHOT}"#
        func body(_ invalid: String, snapshot: String = "\"pass:deepseek-peak-2026-12\"") -> String {
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0,"recent_attempts":["# +
                pass.replacingOccurrences(of: "INVALID", with: invalid)
                    .replacingOccurrences(of: "SNAPSHOT", with: snapshot) +
                "]}"
        }
        for invalid in ["null", "\"0.01\"", "-0.01", "1e309", "true"] {
            await #expect {
                try await Self.fetch(engine, body: body(invalid))
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
        for recent in [
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0}"#,
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0,"recent_attempts":{}}"#,
            #"{"balance_usd":1,"credited_usd":1,"spent_usd":0,"recent_attempts":[null]}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, body: recent)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `workspace bound keys without a balance fail with actionable guidance`(
        engine: ProviderPluginEngineKind) async throws
    {
        await #expect {
            try await Self.fetch(
                engine, body: #"{"balance_usd":null,"credited_usd":null,"spent_usd":null,"recent_attempts":[]}"#)
        } throws: { error in
            let classified = error as? ProviderFetchClassifiedError
            return classified?.kind == .parseFailure &&
                classified?.message.contains("did not report an account balance") == true
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP errors use classified recovery and never retry within a refresh`(
        engine: ProviderPluginEngineKind) async
    {
        for status in [401, 403, 429, 500, 404] {
            let kind: ProviderFetchClassifiedError.Kind = switch status {
            case 401: .authenticationExpired
            case 403: .permissionDenied
            case 429: .rateLimited
            case 500: .providerUnavailable
            default: .apiFailure
            }
            await #expect {
                try await Self.fetch(engine, body: "private-response-marker", status: status)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-response-marker") &&
                    (status != 401 ||
                        error.localizedDescription.contains("Check your RouterPlus API key in the console"))
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `forbidden responses separate another region from key and account restrictions`(
        engine: ProviderPluginEngineKind) async
    {
        let region = "from another region that CodexBar does not support yet."
        let denied = "Check the key and account restrictions in the RouterPlus console."
        for (body, expected) in [
            (#"{"error":{"code":"wrong_region","message":"private-marker"}}"#, region),
            (#"{"error":{"message":"private-marker","metadata":{"error_type":"wrong_region"}}}"#, region),
            (#"{"error":{"code":"ip_not_allowed","message":"private-marker"}}"#, denied),
            (#"{"error":{"code":"email_not_verified","message":"wrong_region private-marker"}}"#, denied),
            (#"{"error":null}"#, denied), ("null", denied), ("<html>private-marker</html>", denied), ("", denied),
        ] {
            await #expect {
                try await Self.fetch(engine, body: body, status: 403)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .permissionDenied &&
                    error.localizedDescription.contains(expected) &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String = Self.usageResponse,
        status: Int = 200,
        settings: [String: String] = [:],
        secrets: [String: String] = [:],
        routes: [String: (body: String, status: Int)] = [:],
        expectedCalls: Int = 1) async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "routerplus", engine: engine, wallClock: Self.now, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                let url = try #require(request.url)
                #expect(request.httpMethod == "GET")
                let route: (body: String, status: Int)
                if url.absoluteString == Self.usageURL {
                    #expect(request.value(forHTTPHeaderField: "x-api-key") == "tm_vk_fixture")
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                    route = (body, status)
                } else if url.absoluteString.contains("/v1/activity?") {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tm_mk_fixture")
                    #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
                    route = try #require(routes[url.absoluteString])
                } else if url.absoluteString == Self.consolePassURL {
                    #expect(request.value(forHTTPHeaderField: "Cookie") == "session=fixture")
                    #expect(request.value(forHTTPHeaderField: "Accept") == "text/html")
                    #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
                    route = try #require(routes[url.absoluteString])
                } else {
                    Issue.record("unexpected URL \(url.absoluteString)")
                    route = (body, status)
                }
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: route.status, httpVersion: nil, headerFields: nil))
                return (Data(route.body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [
            .fixed("https://api.routerplus.com"), .fixed("https://app.routerplus.com"),
        ])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        var allSecrets = ["ROUTERPLUS_API_KEY": "tm_vk_fixture"]
        allSecrets.merge(secrets) { _, new in new }
        do {
            let usage = try await runtime.fetchUsage(settings: settings, secrets: allSecrets, now: Self.now)
            #expect(await calls.value == expectedCalls)
            return usage
        } catch {
            #expect(await calls.value == expectedCalls)
            throw error
        }
    }

    private actor RequestCount {
        var value = 0
        func increment() { self.value += 1 }
    }
}
