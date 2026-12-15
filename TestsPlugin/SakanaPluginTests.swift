import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SakanaPluginTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage API maps subscription quotas balance identity and bearer auth`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = SakanaScriptedTransport(statusCode: 200, body: Self.subscriptionJSON)
        let now = Date(timeIntervalSince1970: 1_782_222_000)
        let usage = try await Self.fetchAPI(transport, engine: engine, now: now)
        #expect(usage.primary?.usedPercent == 10.5)
        #expect(usage.primary?.windowMinutes == 300)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_795_171_412))
        #expect(usage.secondary?.usedPercent == 32.25)
        #expect(usage.secondary?.windowMinutes == 10080)
        #expect(usage.secondary?.resetsAt == Date(timeIntervalSince1970: 1_795_392_000))
        #expect(usage.identity?.providerID == .sakana)
        #expect(usage.identity?.loginMethod == "Subscription, then pay-as-you-go")
        #expect(usage.detailRow(label: "Balance")?.value == "$12.35")
        #expect(usage.detailRow(label: "Balance")?.usageValue == 12.345678)
        #expect(usage.updatedAt == now)
        let requests = await transport.capturedRequestsSnapshot()
        #expect(requests.count == 1)
        #expect(requests.first?.url == "https://api.sakana.ai/v1/usage")
        #expect(requests.first?.method == "GET")
        #expect(requests.first?.authorization == "Bearer fixture-api-key")
        #expect(requests.first?.cookie == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage API follows CLI billing and optional balance rules`(
        engine: ProviderPluginEngineKind) async throws
    {
        let payg = """
        {
          "billing_mode": "payasyougo",
          "window_usage": {"usage_percent": 90, "reset_at": "2026-11-20T10:43:32Z"},
          "weekly_usage": {"usage_percent": 80, "reset_at": "2026-11-23T00:00:00Z"},
          "pay_as_you_go": {"available_amount_micro_usd": 0}
        }
        """
        let transport = SakanaScriptedTransport(statusCode: 200, body: payg)
        let usage = try await Self.fetchAPI(transport, engine: engine)
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.identity?.loginMethod == "Pay-as-you-go")
        #expect(usage.detailRow(label: "Balance")?.value == "$0.00")

        let withoutOptional = try await Self.fetchAPI(transport, engine: engine, optional: false)
        #expect(withoutOptional.details.isEmpty)
        #expect(withoutOptional.identity?.loginMethod == "Pay-as-you-go")

        let unknown = SakanaScriptedTransport(
            statusCode: 200,
            body: #"{"window_usage":null,"weekly_usage":null}"#)
        let empty = try await Self.fetchAPI(unknown, engine: engine)
        #expect(empty.primary == nil)
        #expect(empty.secondary == nil)
        #expect(empty.identity == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines, [401, 403])
    func `usage API authentication failures never expose response body`(
        engine: ProviderPluginEngineKind,
        status: Int) async
    {
        await Self.expectFailure(.authenticationExpired) {
            try await Self.fetchAPI(SakanaScriptedTransport(statusCode: status, body: "private body"), engine: engine)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage API authentication remedy follows the credential source`(engine: ProviderPluginEngineKind) async {
        for (source, expected, absent) in [
            ("api", "CodexBar Settings", "sakana login"),
            ("cli", "sakana login", "CodexBar Settings"),
        ] {
            let cases: [(any ProviderHTTPTransport, String?, ProviderFetchClassifiedError.Kind)] = [
                (
                    SakanaScriptedTransport(statusCode: 401, body: "private body"),
                    "fixture-api-key",
                    .authenticationExpired),
                (SakanaScriptedTransport(statusCode: 200, body: "{}"), nil, .missingCredential),
            ]
            for (transport, key, kind) in cases {
                do {
                    _ = try await Self.fetchAPI(transport, engine: engine, key: key, sourceMode: source)
                    Issue.record("Expected classified failure")
                } catch let error as ProviderFetchClassifiedError {
                    #expect(error.kind == kind)
                    #expect(error.localizedDescription.contains(expected))
                    #expect(!error.localizedDescription.contains(absent))
                    #expect(!error.localizedDescription.contains("private body"))
                } catch {
                    Issue.record("Unexpected error: \(error)")
                }
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage API rejects malformed quotas without exposing response body`(
        engine: ProviderPluginEngineKind) async
    {
        for body in [
            "private body",
            "[]",
            #"{"billing_mode":"subscription","window_usage":{"usage_percent":-1}}"#,
            #"{"pay_as_you_go":{"available_amount_micro_usd":-1}}"#,
        ] {
            await Self.expectFailure(.parseFailure) {
                try await Self.fetchAPI(SakanaScriptedTransport(statusCode: 200, body: body), engine: engine)
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `oversized optional period text cannot discard primary quotas`(engine: ProviderPluginEngineKind) async throws {
        let payg = Self.payAsYouGoHTML.replacing(
            "Jun 02, 2026<!-- --> -<!-- --> <!-- -->Jul 01, 2026",
            with: String(repeating: "x", count: 200))
        let transport = SakanaScriptedTransport(
            statusCode: 200,
            body: Self.billingHTML,
            overridesByURL: ["https://console.sakana.ai/billing?tab=payAsYouGo": (200, payg)],
            billingWaitsForPayAsYouGo: true)
        let usage = try await Self.fetch(transport, engine: engine)
        #expect(usage.primary?.usedPercent == 92)
        #expect(usage.detailRow(label: "Usage")?.secondaryValue == String(repeating: "x", count: 120))
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `billing HTML keeps quota windows UTC resets plan and request headers`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = SakanaScriptedTransport(statusCode: 200, body: Self.billingHTML)
        let now = Date(timeIntervalSince1970: 1_782_222_000)
        let usage = try await Self.fetch(transport, engine: engine, optional: false, now: now)
        #expect(usage.primary?.usedPercent == 92)
        #expect(usage.primary?.windowMinutes == 300)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_782_226_380))
        #expect(usage.primary?.resetDescription == nil)
        #expect(usage.secondary?.usedPercent == 32)
        #expect(usage.secondary?.windowMinutes == 10080)
        #expect(usage.secondary?.resetsAt == Date(timeIntervalSince1970: 1_782_691_200))
        #expect(usage.identity?.providerID == .sakana)
        #expect(usage.identity?.loginMethod == "Standard $20/mo")
        #expect(usage.updatedAt == now)
        let requests = await transport.capturedRequestsSnapshot()
        #expect(requests.count == 1)
        #expect(requests.first?.url == "https://console.sakana.ai/billing")
        #expect(requests.first?.method == "GET")
        #expect(requests.first?.cookie == "session=fixture")
        #expect(requests.first?.acceptLanguage == "en-US,en;q=0.9")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `optional GET overlaps primary and produces generic balance details`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = SakanaScriptedTransport(
            statusCode: 200,
            body: Self.billingHTML,
            overridesByURL: ["https://console.sakana.ai/billing?tab=payAsYouGo": (200, Self.payAsYouGoHTML)],
            billingWaitsForPayAsYouGo: true)
        let usage = try await Self.fetch(transport, engine: engine)
        #expect(usage.primary?.usedPercent == 92)
        #expect(usage.detailRow(label: "Balance")?.value == "$12.34")
        #expect(usage.detailRow(label: "Usage")?.value == "$5.67")
        #expect(usage.detailRow(label: "Usage")?.secondaryValue == "Jun 02, 2026 - Jul 01, 2026")
        #expect(await transport.capturedRequestsSnapshot().count == 2)
    }

    @Test(.timeLimit(.minutes(1)), arguments: BundledPluginTestSupport.engines)
    func `quick optional response can arrive after primary within shared budget`(
        engine: ProviderPluginEngineKind) async throws
    {
        let (primary, primaryCollected) = AsyncStream<Void>.makeStream()
        let (pending, release) = AsyncStream<Void>.makeStream()
        defer {
            primaryCollected.finish()
            release.finish()
        }
        let transport = SakanaScriptedTransport(
            statusCode: 200,
            body: Self.billingHTML,
            overridesByURL: ["https://console.sakana.ai/billing?tab=payAsYouGo": (200, Self.payAsYouGoHTML)])
        let options = ProviderPluginContextOptions(
            optionalRequestTimeoutSeconds: nil,
            waitForOptionalDeadline: { _, budget in
                #expect(budget == .milliseconds(200))
                for await _ in pending {}
                try Task.checkCancellation()
            },
            beforeHTTPAttempt: { request in
                if request.url?.query == "tab=payAsYouGo" {
                    var iterator = primary.makeAsyncIterator()
                    #expect(await iterator.next() != nil)
                }
            },
            didCollectHTTPCompletion: { completion in
                if case .primary = completion { primaryCollected.yield() }
            })
        let usage = try await Self.fetch(transport, engine: engine, contextOptions: options)
        #expect(usage.detailRow(label: "Balance")?.value == "$12.34")
        #expect(await transport.capturedRequestsSnapshot().map(\.url) == [
            "https://console.sakana.ai/billing",
            "https://console.sakana.ai/billing?tab=payAsYouGo",
        ])
    }

    @Test(.timeLimit(.minutes(1)), arguments: BundledPluginTestSupport.engines, [false, true])
    func `slow optional request is cancelled without waiting for its timeout`(
        engine: ProviderPluginEngineKind, waitingForAdmission: Bool) async throws
    {
        try await Self.checkOptionalCancellation(engine, waitingForAdmission: waitingForAdmission, failsPrimary: false)
    }

    @Test(.timeLimit(.minutes(1)), arguments: BundledPluginTestSupport.engines, [false, true])
    func `required HTTP failure cancels optional work and preserves login diagnosis`(
        engine: ProviderPluginEngineKind, waitingForAdmission: Bool) async throws
    {
        try await Self.checkOptionalCancellation(engine, waitingForAdmission: waitingForAdmission, failsPrimary: true)
    }

    private static func checkOptionalCancellation(
        _ engine: ProviderPluginEngineKind,
        waitingForAdmission: Bool,
        failsPrimary: Bool) async throws
    {
        let (starts, started) = AsyncStream<Void>.makeStream()
        let (cancellations, cancelled) = AsyncStream<Bool>.makeStream()
        defer {
            started.finish()
            cancelled.finish()
        }
        let holdOptional: @Sendable () async throws -> Void = {
            let (pending, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            started.yield()
            for await _ in pending {}
            cancelled.yield(Task.isCancelled)
            try Task.checkCancellation()
        }
        let runtime = try BundledPluginTestSupport.runtime(
            "sakana",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                if request.url?.query == "tab=payAsYouGo" {
                    #expect(!waitingForAdmission)
                    try await holdOptional()
                } else if failsPrimary {
                    var iterator = starts.makeAsyncIterator()
                    #expect(await iterator.next() != nil)
                }
                return (Data(Self.billingHTML.utf8), HTTPURLResponse(
                    url: request.url!, statusCode: failsPrimary ? 401 : 200, httpVersion: nil, headerFields: nil)!)
            },
            contextOptions: ProviderPluginContextOptions(
                optionalRequestTimeoutSeconds: nil,
                waitForOptionalDeadline: { _, budget in
                    #expect(budget == .milliseconds(200))
                    if failsPrimary {
                        // Only the required failure may cancel optional work in this case.
                        let (pending, release) = AsyncStream<Void>.makeStream()
                        defer { release.finish() }
                        for await _ in pending {}
                        try Task.checkCancellation()
                    } else {
                        var iterator = starts.makeAsyncIterator()
                        #expect(await iterator.next() != nil)
                    }
                },
                beforeHTTPAttempt: { request in
                    // Keep the independent request timer out of the admission case.
                    if waitingForAdmission, request.url?.query == "tab=payAsYouGo" { try await holdOptional() }
                }))
        let fetch: @Sendable () async throws -> UsageSnapshot = {
            try await runtime.fetchUsage(
                settings: ["SOURCE_MODE": "web", "OPTIONAL_USAGE": "true"],
                secrets: ["SAKANA_COOKIE": "session=fixture"])
        }
        let task = Task<UsageSnapshot?, Error> {
            let usage: UsageSnapshot?
            if failsPrimary {
                await Self.expectFailure(.authenticationExpired, operation: fetch)
                usage = nil
            } else {
                usage = try await fetch()
            }
            var iterator = cancellations.makeAsyncIterator()
            #expect(await iterator.next() == true)
            return usage
        }
        defer { task.cancel() }
        switch await BoundedTaskJoin(sourceTask: task).value(joinGrace: .seconds(10)) {
        case let .value(usage):
            if !failsPrimary {
                #expect(usage?.primary?.usedPercent == 92)
                #expect(usage?.details.isEmpty == true)
            }
        case .failure, .timedOut:
            Issue.record("Optional request held the primary result or failure")
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines, [401, 403, 302])
    func `unauthorized and redirected primary responses require login`(
        engine: ProviderPluginEngineKind,
        status: Int) async
    {
        await Self.expectFailure(.authenticationExpired) {
            try await Self.fetch(SakanaScriptedTransport(statusCode: status, body: "private body"), engine: engine)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `cross origin response is rejected even if transport reports success`(
        engine: ProviderPluginEngineKind) async
    {
        await Self.expectFailure(.authenticationExpired) {
            try await Self.fetch(
                SakanaScriptedTransport(
                    statusCode: 200,
                    body: Self.billingHTML,
                    responseURL: URL(string: "https://auth.sakana.ai/login")),
                engine: engine)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `server error never exposes response body`(engine: ProviderPluginEngineKind) async {
        await Self.expectFailure(.apiFailure) {
            try await Self.fetch(SakanaScriptedTransport(statusCode: 500, body: "private body"), engine: engine)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines, ["", "<main>Billing</main>", "invalid", "missing"])
    func `empty absent invalid and missing percentages fail parsing`(
        engine: ProviderPluginEngineKind,
        shape: String) async
    {
        let html = switch shape {
        case "invalid": Self.billingHTML.replacing("92% used", with: "101% used")
        case "missing": Self.billingHTML.replacing("<p class=\"text-muted-foreground text-sm\">92% used</p>", with: "")
        default: shape
        }
        await Self.expectFailure(.parseFailure) {
            try await Self.fetch(SakanaScriptedTransport(statusCode: 200, body: html), engine: engine, optional: false)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines, ["soon-ish", "February 31, 2026 at 2:53 PM", ""])
    func `unparseable reset dates preserve percentages without invented reset descriptions`(
        engine: ProviderPluginEngineKind,
        reset: String) async throws
    {
        let html = Self.billingHTML.replacing("June 23, 2026 at 2:53 PM", with: reset)
        let usage = try await Self.fetch(
            SakanaScriptedTransport(statusCode: 200, body: html),
            engine: engine,
            optional: false)
        #expect(usage.primary?.usedPercent == 92)
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.primary?.resetDescription == nil)
        #expect(usage.secondary?.usedPercent == 32)
    }

    @Test(arguments: BundledPluginTestSupport.engines, [500, 401, 200])
    func `optional HTTP and markup failures preserve required quotas`(
        engine: ProviderPluginEngineKind,
        status: Int) async throws
    {
        let transport = SakanaScriptedTransport(
            statusCode: status,
            body: "optional failure",
            overridesByURL: ["https://console.sakana.ai/billing": (200, Self.billingHTML)])
        let usage = try await Self.fetch(transport, engine: engine)
        #expect(usage.primary?.usedPercent == 92)
        #expect(usage.details.isEmpty)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `balance survives absent usage total and zero remains a measured balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let payg = Self.payAsYouGoHTML.replacing("$12.34", with: "$0.00")
            .replacing("<span class=\"text-muted-foreground text-sm\">Total<!-- -->: <!-- -->$5.67</span>", with: "")
        let transport = SakanaScriptedTransport(
            statusCode: 200,
            body: Self.billingHTML,
            overridesByURL: ["https://console.sakana.ai/billing?tab=payAsYouGo": (200, payg)],
            billingWaitsForPayAsYouGo: true)
        let usage = try await Self.fetch(transport, engine: engine)
        #expect(usage.detailRow(label: "Balance")?.value == "$0.00")
        #expect(usage.detailRow(label: "Usage") == nil)
    }

    private static func fetch(
        _ transport: any ProviderHTTPTransport,
        engine: ProviderPluginEngineKind,
        optional: Bool = true,
        now: Date = Date(),
        contextOptions: ProviderPluginContextOptions = BundledPluginTestSupport.contextOptions) async throws
        -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "sakana",
            engine: engine,
            transport: transport,
            contextOptions: contextOptions)
        return try await runtime.fetchUsage(
            settings: ["SOURCE_MODE": "web", "OPTIONAL_USAGE": String(optional)],
            secrets: ["SAKANA_COOKIE": "session=fixture"],
            now: now,
            timeZone: TimeZone(secondsFromGMT: 14 * 3600)!)
    }

    private static func fetchAPI(
        _ transport: any ProviderHTTPTransport,
        engine: ProviderPluginEngineKind,
        optional: Bool = true,
        key: String? = "fixture-api-key",
        sourceMode: String = "api",
        now: Date = Date()) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime("sakana", engine: engine, transport: transport)
        return try await runtime.fetchUsage(
            settings: ["SOURCE_MODE": sourceMode, "OPTIONAL_USAGE": String(optional)],
            secrets: key.map { ["SAKANA_API_KEY": $0] } ?? [:],
            now: now)
    }

    private static func expectFailure(
        _ kind: ProviderFetchClassifiedError.Kind,
        operation: () async throws -> UsageSnapshot) async
    {
        do {
            _ = try await operation()
            Issue.record("Expected classified failure")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == kind)
            #expect(!error.localizedDescription.contains("private body"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    /// Raw server response values are UTC; browser hydration localizes them afterward.
    private static let billingHTML = """
    <main>
      <div data-slot="card-title"><span>Standard</span><span>$20/mo</span></div>
      <div data-slot="card-title">Usage limit</div>
      <p class="font-medium text-sm">5-hour</p>
      <p class="text-muted-foreground text-xs tabular-nums">Resets on June 23, 2026 at 2:53 PM</p>
      <button aria-label="The 5-hour window starts with your first request."></button>
      <p class="text-muted-foreground text-sm">92% used</p>
      <p class="font-medium text-sm">Weekly</p>
      <p class="text-muted-foreground text-xs tabular-nums">Resets on June 29, 2026 at 12:00 AM</p>
      <button aria-label="Weekly usage resets every Monday at 00:00 UTC."></button>
      <p class="text-muted-foreground text-sm">32% used</p>
    </main>
    """

    /// Minimal reproduction of the "Pay as you go" tab, which the live console only server-renders
    /// when the request includes `?tab=payAsYouGo`. The `<!-- -->` markers reproduce React's
    /// hydration-boundary comments between separately interpolated JSX text nodes.
    private static let payAsYouGoHTML = """
    <main>
      <h2 class="font-semibold text-base">Credit balance</h2>
      <button aria-label="Credit updates may be delayed."></button>
      <p class="font-semibold text-3xl tabular-nums">$12.34</p>
      <button aria-label="Usage date range">Jun 02, 2026<!-- --> -<!-- --> <!-- -->Jul 01, 2026</button>
      <h2 class="font-semibold">Usage</h2>
      <span class="text-muted-foreground text-sm">Total<!-- -->: <!-- -->$5.67</span>
    </main>
    """

    private static let subscriptionJSON = """
    {
      "billing_mode": "subscription_then_payasyougo",
      "plan": null,
      "window_seconds": 18000,
      "window_usage": {"usage_percent": 10.5, "reset_at": "2026-11-20T10:43:32Z"},
      "weekly_usage": {"usage_percent": 32.25, "reset_at": "2026-11-23T00:00:00Z"},
      "pay_as_you_go": {"available_amount_micro_usd": 12345678}
    }
    """
}

private actor SakanaScriptedTransport: ProviderHTTPTransport {
    struct CapturedRequest {
        let url: String?
        let method: String?
        let authorization: String?
        let cookie: String?
        let acceptLanguage: String?
    }

    private let statusCode: Int
    private let body: String
    private let responseURL: URL?
    private let headers: [String: String]
    /// Per-URL response overrides (keyed by the full request URL string), used to stub the
    /// subscription-tab and pay-as-you-go-tab requests independently. Falls back to
    /// `(statusCode, body)` for any URL not present here.
    private let overridesByURL: [String: (statusCode: Int, body: String)]
    private let billingWaitsForPayAsYouGo: Bool
    private var capturedRequests: [CapturedRequest] = []
    private var payAsYouGoStarted = false
    private var payAsYouGoCompleted = false
    private var payAsYouGoStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var payAsYouGoCompletionWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        statusCode: Int,
        body: String,
        responseURL: URL? = nil,
        headers: [String: String] = [:],
        overridesByURL: [String: (statusCode: Int, body: String)] = [:],
        billingWaitsForPayAsYouGo: Bool = false)
    {
        self.statusCode = statusCode
        self.body = body
        self.responseURL = responseURL
        self.headers = headers
        self.overridesByURL = overridesByURL
        self.billingWaitsForPayAsYouGo = billingWaitsForPayAsYouGo
    }

    func lastCapturedRequest() -> CapturedRequest? {
        self.capturedRequests.last
    }

    func capturedRequestsSnapshot() -> [CapturedRequest] {
        self.capturedRequests
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let isPayAsYouGo = request.url?.query == "tab=payAsYouGo"
        if isPayAsYouGo {
            self.markPayAsYouGoStarted()
        } else if self.billingWaitsForPayAsYouGo {
            await self.waitForPayAsYouGoStart()
            await self.waitForPayAsYouGoCompletion()
        }

        self.capturedRequests.append(CapturedRequest(
            url: request.url?.absoluteString,
            method: request.httpMethod,
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            cookie: request.value(forHTTPHeaderField: "Cookie"),
            acceptLanguage: request.value(forHTTPHeaderField: "Accept-Language")))

        let override = request.url.flatMap { self.overridesByURL[$0.absoluteString] }
        let (responseStatusCode, responseBody) = override ?? (self.statusCode, self.body)
        let response = HTTPURLResponse(
            url: self.responseURL ?? request.url!,
            statusCode: responseStatusCode,
            httpVersion: "HTTP/1.1",
            headerFields: self.headers)!
        if isPayAsYouGo {
            self.markPayAsYouGoCompleted()
        }
        return (Data(responseBody.utf8), response)
    }

    private func waitForPayAsYouGoStart() async {
        guard !self.payAsYouGoStarted else { return }
        await withCheckedContinuation { continuation in
            self.payAsYouGoStartWaiters.append(continuation)
        }
    }

    private func waitForPayAsYouGoCompletion() async {
        guard !self.payAsYouGoCompleted else { return }
        await withCheckedContinuation { continuation in
            self.payAsYouGoCompletionWaiters.append(continuation)
        }
    }

    private func markPayAsYouGoStarted() {
        self.payAsYouGoStarted = true
        let waiters = self.payAsYouGoStartWaiters
        self.payAsYouGoStartWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func markPayAsYouGoCompleted() {
        self.payAsYouGoCompleted = true
        let waiters = self.payAsYouGoCompletionWaiters
        self.payAsYouGoCompletionWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}
