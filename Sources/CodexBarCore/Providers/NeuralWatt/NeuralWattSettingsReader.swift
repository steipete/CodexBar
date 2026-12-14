import Foundation

public enum NeuralWattSettingsReader {
    public static let apiKeyEnvironmentKey = "NEURALWATT_API_KEY"
    public static let apiKeyEnvironmentKeys = [
        Self.apiKeyEnvironmentKey,
    ]
    public static let apiURLEnvironmentKey = "NEURALWATT_API_URL"

    public static func apiKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        SettingsValue.first(in: environment, keys: self.apiKeyEnvironmentKeys)
    }

    public static func apiURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        SettingsValue.cleaned(environment[self.apiURLEnvironmentKey])
            .flatMap(ProviderEndpointOverrideValidator.normalizedHTTPSURL)
            ?? URL(string: "https://api.neuralwatt.com")!
    }

    public static func validateEndpointOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        if let raw = SettingsValue.cleaned(environment[self.apiURLEnvironmentKey]),
           ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) == nil
        {
            throw NeuralWattSettingsError.invalidEndpointOverride(self.apiURLEnvironmentKey)
        }
    }
}

public enum NeuralWattSettingsError: LocalizedError, Sendable, Equatable {
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidEndpointOverride(key):
            "Neuralwatt endpoint override \(key) must use HTTPS or a bare host."
        }
    }
}
