import Foundation

public enum ElevenLabsSettingsReader {
    public static let apiKeyEnvironmentKey = "ELEVENLABS_API_KEY"
    public static let apiKeyEnvironmentKeys = [
        Self.apiKeyEnvironmentKey,
        "XI_API_KEY",
    ]
    public static let apiURLEnvironmentKey = "ELEVENLABS_API_URL"

    public static func apiKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        SettingsValue.first(in: environment, keys: self.apiKeyEnvironmentKeys)
    }

    public static func apiURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        SettingsValue.cleaned(environment[self.apiURLEnvironmentKey])
            .flatMap(ProviderEndpointOverrideValidator.normalizedHTTPSURL)
            ?? URL(string: "https://api.elevenlabs.io")!
    }

    public static func validateEndpointOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        if let raw = SettingsValue.cleaned(environment[self.apiURLEnvironmentKey]),
           ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) == nil
        {
            throw ElevenLabsSettingsError.invalidEndpointOverride(self.apiURLEnvironmentKey)
        }
    }
}

public enum ElevenLabsSettingsError: LocalizedError, Sendable, Equatable {
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidEndpointOverride(key):
            "ElevenLabs endpoint override \(key) must use HTTPS or a bare host."
        }
    }
}
