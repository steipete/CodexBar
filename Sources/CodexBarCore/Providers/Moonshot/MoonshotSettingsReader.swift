import Foundation

public struct MoonshotSettingsReader: Sendable {
    public static let apiKeyEnvironmentKeys = [
        "MOONSHOT_API_KEY",
        "MOONSHOT_KEY",
    ]
    public static let regionEnvironmentKey = "MOONSHOT_REGION"
    static let configRegionEnvironmentKey = "CODEXBAR_MOONSHOT_REGION"
    public static let configAPIKeyEnvironmentKey = "CODEXBAR_MOONSHOT_API_KEY"
    public static let configAPIKeyRegionEnvironmentKey = "CODEXBAR_MOONSHOT_API_KEY_REGION"

    public static func apiKey(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        self.apiKey(for: self.region(environment: environment), environment: environment)
    }

    public static func apiKey(
        for region: MoonshotRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        if let bound = environment[self.configAPIKeyRegionEnvironmentKey],
           MoonshotRegion(rawValue: self.cleaned(bound).lowercased()) == region,
           let key = environment[self.configAPIKeyEnvironmentKey].map(self.cleaned), !key.isEmpty
        {
            return key
        }

        // A region selected in Settings must never rebind a shell key to another host.
        guard self.environmentKeyRegion(environment) == region else { return nil }
        return SettingsValue.first(in: environment, keys: self.apiKeyEnvironmentKeys)
    }

    public static func region(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> MoonshotRegion
    {
        environment[self.configRegionEnvironmentKey].flatMap(MoonshotRegion.init(rawValue:))
            ?? self.environmentKeyRegion(environment)
    }

    private static func environmentKeyRegion(_ environment: [String: String]) -> MoonshotRegion {
        guard let raw = environment[self.regionEnvironmentKey] else {
            return .international
        }
        let cleaned = Self.cleaned(raw).lowercased()
        return MoonshotRegion(rawValue: cleaned) ?? .international
    }

    private static func cleaned(_ raw: String) -> String {
        var value = raw
        if (value.hasPrefix("\"") && value.hasSuffix("\""))
            || (value.hasPrefix("'") && value.hasSuffix("'"))
        {
            value = String(value.dropFirst().dropLast())
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
