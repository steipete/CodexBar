import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MistralBudgetFetchStrategy: ProviderFetchStrategy {
    static let environmentKey = "MISTRAL_API_KEY"
    private static let client = ProviderHTTPClient()
    private static let endpoint = URL(string: "https://api.mistral.ai/v1/billing/budget")!
    let id = "mistral.api"
    let kind: ProviderFetchKind = .apiToken
    var transport: any ProviderHTTPTransport = Self.client

    static func apiKey(in environment: [String: String]) -> String? {
        SettingsValue.cleaned(environment[self.environmentKey])
    }

    static func canFallback(_ context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto && context.selectedTokenAccountID == nil && self.apiKey(in: context.env) != nil
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode == .api || Self.canFallback(context)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard context.selectedTokenAccountID == nil else { throw MistralBudgetError.cookieAccount }
        let key = context.env[Self.environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { throw MistralBudgetError.missingKey }
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw MistralBudgetError.invalidKey }
        try Task.checkCancellation()

        var request = URLRequest(url: Self.endpoint, timeoutInterval: min(context.webTimeout, 4))
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // DashboardContextAuth is the public API key in x-api-key, per Mistral's OpenAPI security scheme.
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        let response: ProviderHTTPResponse
        do {
            response = try await self.transport.response(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            throw MistralBudgetError.network
        }
        try Task.checkCancellation()
        guard response.statusCode == 200 else {
            if response.statusCode == 401 || response.statusCode == 403 { throw MistralBudgetError.rejectedKey }
            throw MistralBudgetError.http(response.statusCode)
        }
        guard let budgets = try? MistralSubscriptionBudgetParser.parseAPIResponse(response.data) else {
            throw MistralBudgetError.noBudget
        }
        let usage = MistralWebFetchStrategy.attachSubscriptionBudgets(
            to: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            budgets: budgets)
        return self.makeResult(usage: usage, sourceLabel: "api")
    }
}

enum MistralBudgetError: LocalizedError, Equatable {
    case cookieAccount
    case missingKey
    case invalidKey
    case rejectedKey
    case noBudget
    case network
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .cookieAccount: "Mistral API mode cannot use a saved cookie account. Remove the account selection."
        case .missingKey: "Set MISTRAL_API_KEY or the Mistral provider's apiKey to read allowances."
        case .invalidKey: "The Mistral API key is malformed."
        case .rejectedKey: "Mistral rejected the API key. Check that it grants see_org_inference_usage."
        case .noBudget: "Mistral's billing API did not return usable allowances."
        case .network: "Could not reach the Mistral billing API."
        case .http: "Mistral billing budget request failed."
        }
    }
}
