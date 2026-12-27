import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct MistralBudgetFetchStrategy: ProviderFetchStrategy {
    static let environmentKey = MistralVibeCredentialResolver.apiKeyEnvironmentKey
    private static let client = ProviderHTTPClient()
    private static let defaultAPIOrigin = URL(string: "https://api.mistral.ai")!
    private static let budgetPath = "/v1/billing/budget"
    private static let workspacesPath = "/v1/users/me/workspaces"
    private static let workspacesPageSize = 100
    private static let workspacesMaxPages = 10

    let id = "mistral.api"
    let kind: ProviderFetchKind = .apiToken
    var transport: any ProviderHTTPTransport = Self.client
    var credentialResolver: MistralVibeCredentialResolver = .init()
    var now: @Sendable () -> Date = Date.init

    static func apiKey(in environment: [String: String]) -> String? {
        SettingsValue.cleaned(environment[self.environmentKey])
    }

    static func hasCredential(
        in environment: [String: String],
        resolver: MistralVibeCredentialResolver = .init()) -> Bool
    {
        resolver.hasCredential(environment: environment)
    }

    static func canFallback(
        _ context: ProviderFetchContext,
        resolver: MistralVibeCredentialResolver = .init()) -> Bool
    {
        context.sourceMode == .auto && context.selectedTokenAccountID == nil &&
            self.hasCredential(in: context.env, resolver: resolver)
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode == .api || Self.canFallback(context, resolver: self.credentialResolver)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard context.selectedTokenAccountID == nil else { throw MistralBudgetError.cookieAccount }
        switch self.credentialResolver.resolve(environment: context.env) {
        case .missing:
            throw MistralBudgetError.missingKey
        case .invalidAPIKey:
            throw MistralBudgetError.invalidKey
        case let .credential(.apiKey(key)):
            return try await self.fetchWithAPIKey(key, timeout: min(context.webTimeout, 4))
        case let .credential(.oidc(oidc)):
            return try await self.fetchWithOIDC(oidc, timeout: min(context.webTimeout, 4))
        }
    }

    private func fetchWithAPIKey(_ key: String, timeout: TimeInterval) async throws -> ProviderFetchResult {
        guard MistralVibeCredentialResolver.isValidHeaderValue(key) else { throw MistralBudgetError.invalidKey }
        try Task.checkCancellation()

        let url = Self.endpointURL(origin: Self.defaultAPIOrigin, path: Self.budgetPath)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // DashboardContextAuth is the public API key in x-api-key, per Mistral's OpenAPI security scheme.
        request.setValue(key, forHTTPHeaderField: "x-api-key")

        let response = try await self.send(request)
        guard response.statusCode == 200 else {
            if response.statusCode == 401 || response.statusCode == 403 { throw MistralBudgetError.rejectedKey }
            throw MistralBudgetError.http(response.statusCode)
        }
        return try self.buildResult(from: response.data)
    }

    private func fetchWithOIDC(
        _ oidc: MistralVibeCredential.OIDC,
        timeout: TimeInterval) async throws -> ProviderFetchResult
    {
        guard MistralVibeCredentialResolver.isValidHeaderValue(oidc.idToken) else {
            throw MistralBudgetError.invalidOIDCToken
        }
        guard oidc.expiresAt > self.now() else {
            throw MistralBudgetError.expiredOIDCToken
        }
        try Task.checkCancellation()

        let tenant: ResolvedTenant = if let organizationID = oidc.organizationID {
            ResolvedTenant(organizationID: organizationID, workspaceID: oidc.workspaceID)
        } else {
            try await self.discoverOIDCTenant(
                origin: oidc.audience,
                idToken: oidc.idToken,
                workspaceSelection: oidc.workspaceID,
                timeout: timeout)
        }

        guard MistralVibeCredentialResolver.isValidHeaderValue(tenant.organizationID),
              tenant.workspaceID.map(MistralVibeCredentialResolver.isValidHeaderValue) ?? true
        else { throw MistralBudgetError.invalidOIDCToken }

        let url = Self.endpointURL(origin: oidc.audience, path: Self.budgetPath)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(oidc.idToken)", forHTTPHeaderField: "Authorization")
        request.setValue(tenant.organizationID, forHTTPHeaderField: "x-external-organization-id")
        if let workspaceID = tenant.workspaceID {
            request.setValue(workspaceID, forHTTPHeaderField: "x-external-workspace-id")
        }

        let response = try await self.send(request)
        guard response.statusCode == 200 else {
            if response.statusCode == 401 { throw MistralBudgetError.rejectedOIDCToken }
            if response.statusCode == 403 { throw MistralBudgetError.rejectedKey }
            throw MistralBudgetError.http(response.statusCode)
        }
        return try self.buildResult(from: response.data)
    }

    private struct ResolvedTenant {
        let organizationID: String
        let workspaceID: String?
    }

    private struct WorkspacesPage: Decodable {
        struct Workspace: Decodable {
            let id: String
            let organizationID: String

            enum CodingKeys: String, CodingKey {
                case id
                case organizationID = "organization_id"
            }
        }

        let workspaces: [Workspace]
    }

    private func discoverOIDCTenant(
        origin: URL,
        idToken: String,
        workspaceSelection: String?,
        timeout: TimeInterval) async throws -> ResolvedTenant
    {
        for page in 0..<Self.workspacesMaxPages {
            try Task.checkCancellation()
            let offset = page * Self.workspacesPageSize
            let path = "\(Self.workspacesPath)?limit=\(Self.workspacesPageSize)&offset=\(offset)"
            let url = Self.endpointURL(origin: origin, path: path)
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpShouldHandleCookies = false
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(idToken)", forHTTPHeaderField: "Authorization")

            let response = try await self.send(request)
            if response.statusCode == 401 { throw MistralBudgetError.rejectedOIDCToken }
            guard response.statusCode == 200 else { throw MistralBudgetError.http(response.statusCode) }
            guard let decoded = try? JSONDecoder().decode(WorkspacesPage.self, from: response.data) else {
                throw MistralBudgetError.noOIDCWorkspace
            }
            for workspace in decoded.workspaces {
                guard !workspace.id.isEmpty, !workspace.organizationID.isEmpty else { continue }
                if workspaceSelection == nil || workspace.id == workspaceSelection {
                    return ResolvedTenant(organizationID: workspace.organizationID, workspaceID: workspace.id)
                }
            }
            if decoded.workspaces.count < Self.workspacesPageSize { break }
        }
        throw MistralBudgetError.noOIDCWorkspace
    }

    private func send(_ request: URLRequest) async throws -> ProviderHTTPResponse {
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
        return response
    }

    private func buildResult(from data: Data) throws -> ProviderFetchResult {
        guard let budgets = try? MistralSubscriptionBudgetParser.parseAPIResponse(data) else {
            throw MistralBudgetError.noBudget
        }
        let usage = MistralWebFetchStrategy.attachSubscriptionBudgets(
            to: UsageSnapshot(primary: nil, secondary: nil, updatedAt: self.now()),
            budgets: budgets)
        return self.makeResult(usage: usage, sourceLabel: "api")
    }

    private static func endpointURL(origin: URL, path: String) -> URL {
        let base = origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)\(path)") ?? origin
    }
}

enum MistralBudgetError: LocalizedError, Equatable {
    case cookieAccount
    case missingKey
    case invalidKey
    case rejectedKey
    case invalidOIDCToken
    case expiredOIDCToken
    case rejectedOIDCToken
    case noOIDCWorkspace
    case noBudget
    case network
    case http(Int)

    var supersedesWebFallback: Bool {
        switch self {
        case .rejectedKey, .expiredOIDCToken, .rejectedOIDCToken:
            true
        default:
            false
        }
    }

    var errorDescription: String? {
        switch self {
        case .cookieAccount:
            "Mistral API mode cannot use a saved cookie account. Remove the account selection."
        case .missingKey:
            "Set MISTRAL_API_KEY, configure the Mistral API key, or sign in with Mistral Vibe CLI to read allowances."
        case .invalidKey:
            "The Mistral API key is malformed."
        case .rejectedKey:
            "Mistral rejected the API key. Check that it grants see_org_inference_usage."
        case .invalidOIDCToken:
            "The Mistral Vibe CLI OIDC session token is invalid. Run `vibe` to sign in again."
        case .expiredOIDCToken:
            "The Mistral Vibe CLI session expired. Run `vibe` to refresh it."
        case .rejectedOIDCToken:
            "Mistral rejected the Vibe CLI session. Run `vibe` to sign in again."
        case .noOIDCWorkspace:
            "No accessible Mistral workspace was found for the Vibe CLI account."
        case .noBudget:
            "Mistral's billing API did not return usable allowances."
        case .network:
            "Could not reach the Mistral billing API."
        case .http:
            "Mistral billing budget request failed."
        }
    }
}
