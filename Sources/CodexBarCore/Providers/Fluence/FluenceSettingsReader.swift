import Foundation

/// Reads Fluence settings from environment variables
public enum FluenceSettingsReader {
    /// Environment variable key for Fluence API token
    public static let envKey = "FLUENCE_API_KEY"
    public static let apiURLEnvironmentKey = "FLUENCE_API_URL"

    /// Returns the API token from environment if present and non-empty
    public static func apiToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        SettingsValue.cleaned(environment[self.envKey])
    }

    /// Returns the API URL, defaulting to production endpoint
    public static func apiURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let raw = SettingsValue.cleaned(environment[self.apiURLEnvironmentKey]),
           let override = ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw)
        {
            return override
        }
        return URL(string: "https://api.fluence.cloud/v1")!
    }

    public static func validateEndpointOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        guard let raw = SettingsValue.cleaned(environment[self.apiURLEnvironmentKey]) else { return }
        guard ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) == nil else { return }
        throw FluenceSettingsError.invalidEndpointOverride(self.apiURLEnvironmentKey)
    }
}
