import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct MistralBudgetAPITests {
    private static let key = "synthetic-key"

    @Test(arguments: [ProviderSourceMode.auto, .web, .api])
    func `only API mode selects the key strategy even with a configured key`(mode: ProviderSourceMode) async {
        let context = Self.context(mode: mode)
        let plan = MistralProviderDescriptor.descriptor.fetchPlan
        let strategies = await plan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == [mode == .api ? "mistral.api" : "mistral.web"])
        let requiresWeb = await CodexBarCLI.sourceModeRequiresWebSupport(provider: .mistral, context: context)
        #expect(requiresWeb == (mode != .api))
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

    private static func context(
        mode: ProviderSourceMode = .api,
        key: String? = key,
        selectedAccount: UUID? = nil) -> ProviderFetchContext
    {
        let env = key.map { [MistralBudgetFetchStrategy.environmentKey: $0] } ?? [:]
        let browser = BrowserDetection(cacheTTL: 0)
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: mode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: nil,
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
