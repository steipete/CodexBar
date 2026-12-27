import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MistralBudgetAPITests {
    private static let key = "synthetic-key"

    @Test(arguments: [ProviderSourceMode.auto, .web, .api])
    func `Auto prefers web then allows the key without browser support`(mode: ProviderSourceMode) async {
        let context = Self.context(mode: mode, cookieSource: .auto)
        let plan = MistralProviderDescriptor.descriptor.fetchPlan
        let strategies = await plan.pipeline.resolveStrategies(context)
        let expected = mode == .auto ? ["mistral.web", "mistral.api"] : [mode == .api ? "mistral.api" : "mistral.web"]
        #expect(strategies.map(\.id) == expected)
        let requiresWeb = await CodexBarCLI.sourceModeRequiresWebSupport(provider: .mistral, context: context)
        #expect(requiresWeb == (mode == .web))
        #expect(MistralProviderDescriptor.descriptor.cli.isBrowserSupportExempt(
            sourceMode: mode, environment: context.env, settings: nil) == (mode == .auto))
    }

    #if os(Linux)
    @Test
    func `Auto without browser import reaches the key on Linux`() async throws {
        let outcome = await Self.auto(Self.context(mode: .auto, cookieSource: .auto))
        #expect(try outcome.result.get().sourceLabel == "api")
        let failed = await Self.auto(Self.context(mode: .auto, cookieSource: .auto), keyStatus: 500)
        #expect(throws: MistralBudgetError.http(500)) { try failed.result.get() }
    }
    #endif

    @Test(arguments: [ProviderCookieSource.manual, .off])
    func `Auto reads allowances with no usable session or cookies off`(source: ProviderCookieSource) async throws {
        let outcome = await Self.auto(Self.context(mode: .auto, cookieSource: source))
        let result = try outcome.result.get()
        #expect(result.sourceLabel == "api")
        #expect(result.usage.primary?.usedPercent == 20)
        #expect(result.usage.mistralUsage == nil)
        #expect(MistralProviderDescriptor.descriptor.tokenCost.isUsageUnavailable(result.usage))
        #expect(outcome.attempts.map(\.wasAvailable) == [source == .manual, true])
    }

    @Test
    func `Auto keeps a working billing session ahead of a key`() async throws {
        let outcome = await Self.auto(Self.context(mode: .auto), webStatus: 200)
        let result = try outcome.result.get()
        #expect(result.sourceLabel == "web")
        #expect(result.usage.mistralUsage != nil)
        #expect(outcome.attempts.map(\.strategyID) == ["mistral.web"])
    }

    @Test
    func `Auto stops at the browser error without a key or with a selected cookie account`() async {
        for context in [Self.context(mode: .auto, key: nil), Self.context(mode: .auto, selectedAccount: UUID())] {
            let outcome = await Self.auto(context)
            #expect(outcome.attempts.map(\.strategyID) == ["mistral.web"])
            #expect(throws: MistralUsageError.self) { try outcome.result.get() }
        }
    }

    @Test
    func `only a rejected key supersedes browser guidance`() async {
        let rejected = await Self.auto(Self.context(mode: .auto), keyStatus: 403)
        #expect(throws: MistralBudgetError.rejectedKey) { try rejected.result.get() }
        let unavailable = await Self.auto(Self.context(mode: .auto), keyStatus: 500)
        #expect(unavailable.attempts.map(\.strategyID) == ["mistral.web", "mistral.api"])
        #expect(throws: MistralUsageError.self) { try unavailable.result.get() }
    }

    @Test
    func `Auto never tries a key after cancellation`() async {
        let errors: [any Error] = [CancellationError(), URLError(.cancelled)]
        for error in errors {
            let outcome = await Self.auto(Self.context(mode: .auto), webError: error)
            #expect(outcome.attempts.map(\.strategyID) == ["mistral.web"])
            if case let .failure(failure) = outcome.result {
                #expect(failure is CancellationError || (failure as? URLError)?.code == .cancelled)
            } else {
                Issue.record("Expected cancellation")
            }
        }
    }

    private static func auto(
        _ context: ProviderFetchContext,
        webStatus: Int = 401,
        keyStatus: Int = 200,
        webError: (any Error)? = nil) async -> ProviderFetchOutcome
    {
        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.host == "api.mistral.ai" {
                let body = #"{"api_budget":{"initial_budget":30,"usage_percentage":20,"currency":"EUR"}}"#
                return try Self.response(request, status: keyStatus, body: body)
            }
            if let webError { throw webError }
            return try Self.response(
                request,
                status: webStatus,
                body: #"{"completion":{"models":{}},"currency":"EUR"}"#)
        }
        let descriptor = MistralProviderDescriptor.makeDescriptor(
            web: .init(transport: transport), budget: .init(transport: transport))
        return await descriptor.fetchPlan.fetchOutcome(context: context, provider: .mistral)
    }

    @Test
    func `budget request uses the documented header and reports allowances without spend`() async throws {
        let strategy = MistralBudgetFetchStrategy(transport: ProviderHTTPTransportHandler { request in
            #expect(request.url?.absoluteString == "https://api.mistral.ai/v1/billing/budget")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == Self.key)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(!request.httpShouldHandleCookies)
            let body = """
            {"api_budget":{"initial_budget":30,"usage_percentage":20,"currency":"EUR",\
            "reset_at":"2026-12-01T00:00:00Z"},\
            "vibe_budget":{"initial_budget":300,"usage_percentage":45,"currency":"EUR"}}
            """
            return try Self.response(request, status: 200, body: body)
        })
        let result = try await strategy.fetch(Self.context())
        #expect(result.usage.primary?.usedPercent == 20)
        #expect(result.usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_796_083_200))
        #expect(result.usage.extraRateWindows?.first?.id == "mistral-monthly-plan")
        #expect(result.usage.extraRateWindows?.first?.window.usedPercent == 45)
        #expect(result.usage.mistralUsage == nil)
        #expect(result.usage.providerCost == nil)
        #expect(result.usage.costUsage == nil)
    }

    @Test
    func `unavailable API allowance does not discard a valid Vibe allowance`() throws {
        let payload = """
        {"api_budget":{"currency":null},
         "vibe_budget":{"initial_budget":300,"usage_percentage":0,"currency":"EUR"}}
        """
        let budgets = try MistralSubscriptionBudgetParser.parseAPIResponse(Data(payload.utf8))
        #expect(budgets.api == nil)
        #expect(budgets.vibe?.usagePercentage == 0)
        #expect(throws: MistralSubscriptionBudgetParser.ParseError.budgetNotFound) {
            try MistralSubscriptionBudgetParser.parseAPIResponse(Data("{}".utf8))
        }
    }

    @Test
    func `missing and malformed keys and selected cookie accounts never send a request`() async {
        let strategy = MistralBudgetFetchStrategy(transport: ProviderHTTPTransportHandler { _ in
            Issue.record("Expected rejection before transport")
            throw URLError(.unsupportedURL)
        })
        await #expect(throws: MistralBudgetError.missingKey) { try await strategy.fetch(Self.context(key: nil)) }
        await #expect(throws: MistralBudgetError.invalidKey) {
            try await strategy.fetch(Self.context(key: "bad\r\nkey"))
        }
        await #expect(throws: MistralBudgetError.cookieAccount) {
            try await strategy.fetch(Self.context(selectedAccount: UUID()))
        }
    }

    @Test(arguments: [401, 403, 429, 500])
    func `HTTP failure reports status or key rejection without leaking the response`(status: Int) async {
        let strategy = MistralBudgetFetchStrategy(transport: ProviderHTTPTransportHandler { request in
            try Self.response(request, status: status, body: "synthetic-secret-response")
        })
        let expected = status == 401 || status == 403 ? MistralBudgetError.rejectedKey : .http(status)
        await #expect(throws: expected) { try await strategy.fetch(Self.context()) }
    }

    @Test
    func `parses percentage only API budget without deprecated initial budget or currency`() throws {
        let payload = """
        {"vibe_budget":{"usage_percentage":37.5,"included":true,"reset_at":"2027-02-01T00:00:00Z"},
         "api_budget":{"usage_percentage":10,"included":false}}
        """
        let budgets = try MistralSubscriptionBudgetParser.parseAPIResponse(Data(payload.utf8))
        #expect(budgets.api == nil)
        let vibe = try #require(budgets.vibe)
        #expect(vibe.usagePercentage == 37.5)
        #expect(vibe.limit == nil)
        #expect(vibe.currencyCode == nil)
        let snapshot = MistralWebFetchStrategy.attachSubscriptionBudgets(
            to: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            budgets: budgets)
        let plan = try #require(snapshot.extraRateWindows?.first { $0.id == "mistral-monthly-plan" })
        #expect(plan.window.usedPercent == 37.5)
        #expect(plan.window.resetDescription == nil)
        #expect(plan.window.resetsAt != nil)
    }

    @Test
    func `OIDC Vibe CLI session discovers workspace and fetches billing budget`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_790_000_000)
        let idToken = Self.makeOIDCToken(exp: 1_790_003_600)
        let vibeHome = "/tmp/vibe-oidc-fetch"
        let tokenJSON = """
        {"version":1,"issuer":"https://auth.mistral.ai","client_id":"829da7e7-628f-4795-829a-8cca609c76d4",\
        "audience":"https://api.mistral.ai","subject":"sub-1","access_token":"acc-1","id_token":"\(idToken)",\
        "expires_at":1790003600}
        """
        let storeData = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "entries": [MistralVibeCredentialResolver.oidcTokenEntry: tokenJSON],
        ])
        let storeJSON = try #require(String(bytes: storeData, encoding: .utf8))
        let resolver = MistralVibeCredentialResolver(dependencies: .init(
            platform: .linux,
            readFile: { path, _, _ in path == "\(vibeHome)/oidc_tokens.json" ? storeJSON : nil },
            readKeyring: { _, _ in nil }))

        let strategy = MistralBudgetFetchStrategy(
            transport: ProviderHTTPTransportHandler { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(idToken)")
                #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
                #expect(!request.httpShouldHandleCookies)
                if request.url?.path == "/v1/users/me/workspaces" {
                    let body = """
                    {"workspaces":[\
                    {"id":"ws-other","organization_id":"org-other"},\
                    {"id":"ws-42","organization_id":"org-99"}]}
                    """
                    return try Self.response(request, status: 200, body: body)
                }
                #expect(request.url?.path == "/v1/billing/budget")
                #expect(request.value(forHTTPHeaderField: "x-external-organization-id") == "org-99")
                #expect(request.value(forHTTPHeaderField: "x-external-workspace-id") == "ws-42")
                let body = #"{"vibe_budget":{"usage_percentage":62,"included":true}}"#
                return try Self.response(request, status: 200, body: body)
            },
            credentialResolver: resolver,
            now: { fixedNow })

        let env = ["VIBE_HOME": vibeHome, "VIBE_CLI_OIDC_WORKSPACE_ID": "ws-42"]
        let context = Self.context(mode: .api, key: nil, extraEnv: env)
        let result = try await strategy.fetch(context)
        #expect(result.sourceLabel == "api")
        let plan = try #require(result.usage.extraRateWindows?.first { $0.id == "mistral-monthly-plan" })
        #expect(plan.window.usedPercent == 62)
        #expect(plan.window.resetDescription == nil)
    }

    @Test
    func `Auto falls back to Vibe CLI OIDC session when cookies are off or fail`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_790_000_000)
        let idToken = Self.makeOIDCToken(exp: 1_790_003_600)
        let vibeHome = "/tmp/vibe-auto-oidc"
        let tokenJSON = """
        {"version":1,"issuer":"https://auth.mistral.ai","client_id":"829da7e7-628f-4795-829a-8cca609c76d4",\
        "audience":"https://api.mistral.ai","subject":"sub-1","access_token":"acc-1","id_token":"\(idToken)",\
        "expires_at":1790003600,\
        "tenant":{"selection":"","organization_id":"org-7","workspace_id":"ws-7"}}
        """
        let storeData = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "entries": [MistralVibeCredentialResolver.oidcTokenEntry: tokenJSON],
        ])
        let storeJSON = try #require(String(bytes: storeData, encoding: .utf8))
        let resolver = MistralVibeCredentialResolver(dependencies: .init(
            platform: .linux,
            readFile: { path, _, _ in path == "\(vibeHome)/oidc_tokens.json" ? storeJSON : nil },
            readKeyring: { _, _ in nil }))

        let transport = ProviderHTTPTransportHandler { request in
            if request.url?.host == "api.mistral.ai" {
                let body = #"{"vibe_budget":{"usage_percentage":30,"included":true}}"#
                return try Self.response(request, status: 200, body: body)
            }
            return try Self.response(request, status: 401, body: "{}")
        }
        let descriptor = MistralProviderDescriptor.makeDescriptor(
            web: .init(transport: transport),
            budget: .init(transport: transport, credentialResolver: resolver, now: { fixedNow }))

        let context = Self.context(mode: .auto, key: nil, cookieSource: .off, extraEnv: ["VIBE_HOME": vibeHome])
        let outcome = await descriptor.fetchPlan.fetchOutcome(context: context, provider: .mistral)
        let result = try outcome.result.get()
        #expect(result.sourceLabel == "api")
        #expect(result.usage.extraRateWindows?.first?.window.usedPercent == 30)
        #expect(outcome.attempts.map(\.wasAvailable) == [false, true])

        let expiredBudget = MistralBudgetFetchStrategy(
            transport: transport,
            credentialResolver: resolver,
            now: { Date(timeIntervalSince1970: 1_790_009_000) })
        let expiredDescriptor = MistralProviderDescriptor.makeDescriptor(
            web: .init(transport: transport),
            budget: expiredBudget)
        let manualContext = Self.context(
            mode: .auto,
            key: nil,
            cookieSource: .manual,
            extraEnv: ["VIBE_HOME": vibeHome])
        let expiredOutcome = await expiredDescriptor.fetchPlan.fetchOutcome(context: manualContext, provider: .mistral)
        #expect(throws: MistralBudgetError.expiredOIDCToken) { try expiredOutcome.result.get() }
    }

    private static func makeOIDCToken(exp: Double) -> String {
        let header = Data(#"{"alg":"RS256"}"#.utf8).base64EncodedString()
        let payload = Data(#"{"exp":\#(Int(exp))}"#.utf8).base64EncodedString()
        return "\(header).\(payload).sig"
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func context(
        mode: ProviderSourceMode = .api,
        key: String? = key,
        selectedAccount: UUID? = nil,
        cookieSource: ProviderCookieSource = .manual,
        extraEnv: [String: String] = [:]) -> ProviderFetchContext
    {
        var env = extraEnv
        if let key {
            env[MistralBudgetFetchStrategy.environmentKey] = key
        }
        let browser = BrowserDetection(cacheTTL: 0)
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: mode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: .make(mistral: .init(cookieSource: cookieSource, manualCookieHeader: "ory_session_test=test")),
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browser),
            browserDetection: browser,
            selectedTokenAccountID: selectedAccount)
    }

    private static func response(_ request: URLRequest, status: Int, body: String) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}
