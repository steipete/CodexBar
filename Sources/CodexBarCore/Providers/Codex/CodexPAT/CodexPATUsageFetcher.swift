import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct CodexPATWhoami: Equatable, Sendable {
    public let accountId: String?
    public let email: String?
    public let planType: String?
}

public struct CodexPATUsageFetch: Sendable {
    public let usage: CodexUsageResponse
    public let whoami: CodexPATWhoami?
}

enum CodexPATUsageFetcher {
    private static let whoamiURL = URL(
        string: "https://auth.openai.com/api/accounts/v1/user-auth-credential/whoami")!

    static func fetchUsage(
        credentials: CodexPATCredentials,
        cliVersion: String?,
        env: [String: String] = ProcessInfo.processInfo.environment,
        session transport: (any ProviderHTTPTransport)? = nil) async throws -> CodexPATUsageFetch
    {
        let transport = transport ?? CodexAuthenticatedHTTPTransport.current
        let userAgent = CodexCLIUserAgent.make(cliVersion: cliVersion)
        func request(_ url: URL, accountId: String? = nil) -> URLRequest {
            var request = CodexOAuthUsageFetcher.request(
                url: url, accessToken: credentials.token, accountId: accountId, timeout: 30, userAgent: userAgent)
            request.setValue(CodexCLIUserAgent.originator, forHTTPHeaderField: "originator")
            return request
        }

        // Only whoami can supply the PAT workspace. A managed OAuth selection may belong to another account.
        let response: WhoamiResponse = try await CodexAuthenticatedHTTPTransport.decode(
            request: request(Self.whoamiURL), transport: transport)
        let whoami = response.model
        let usage: CodexUsageResponse = try await CodexAuthenticatedHTTPTransport.decode(
            request: request(CodexOAuthUsageFetcher.resolveUsageURL(env: env), accountId: whoami.accountId),
            transport: transport)
        return CodexPATUsageFetch(usage: usage, whoami: whoami)
    }

    private struct WhoamiResponse: Decodable {
        let chatgptAccountId: String?
        let chatgptPlanType: String?
        let email: String?

        private enum CodingKeys: String, CodingKey {
            case chatgptAccountId = "chatgpt_account_id"
            case chatgptPlanType = "chatgpt_plan_type"
            case email
        }

        var model: CodexPATWhoami {
            CodexPATWhoami(
                accountId: Self.nonEmpty(self.chatgptAccountId),
                email: Self.nonEmpty(self.email),
                planType: Self.nonEmpty(self.chatgptPlanType))
        }

        private static func nonEmpty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
    }
}
