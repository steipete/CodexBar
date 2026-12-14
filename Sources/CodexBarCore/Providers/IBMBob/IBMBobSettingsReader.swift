import Foundation

public struct IBMBobSettingsReader: Sendable {
    public static let apiKeyEnvironmentKey = "BOBSHELL_API_KEY"

    public static func apiKey(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        SettingsValue.cleaned(environment[self.apiKeyEnvironmentKey])
    }
}
