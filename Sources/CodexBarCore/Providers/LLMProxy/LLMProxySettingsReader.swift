import Foundation

public enum LLMProxySettingsReader {
    public static let apiKeyEnvironmentKey = "LLM_PROXY_API_KEY"
    public static let baseURLEnvironmentKey = "LLM_PROXY_BASE_URL"

    public static func apiKey(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        SettingsValue.cleaned(environment[self.apiKeyEnvironmentKey])
    }

    public static func baseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL?
    {
        // The API key is sent to this URL as a bearer token, so validate it like every other
        // provider override. HTTP stays allowed for loopback and private-network proxies; public
        // hosts must use HTTPS, and no endpoint may carry embedded credentials.
        ProviderEndpointOverrideValidator().validatedURLAllowingPrivateNetworkHTTP(
            SettingsValue.cleaned(environment[self.baseURLEnvironmentKey]))
    }
}

public enum LLMProxyUsageError: LocalizedError, Sendable {
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidEndpointOverride(key):
            "LLM Proxy base URL override \(key) is invalid. Use an HTTPS URL, or plain HTTP for " +
                "loopback or private-network addresses and .local hosts, without embedded credentials."
        }
    }
}
