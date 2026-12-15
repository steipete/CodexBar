import Foundation

public enum SakanaSettingsReader {
    public static let cookieHeaderKey = "SAKANA_COOKIE"
    public static let apiKeyKey = "SAKANA_API_KEY"

    public static func cookieHeader(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        CookieHeaderNormalizer.normalize(SettingsValue.cleaned(environment[self.cookieHeaderKey]))
    }

    public static func apiKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let cleaned = SettingsValue.cleaned(environment[self.apiKeyKey]) else { return nil }
        if cleaned.lowercased().hasPrefix("bearer ") {
            return SettingsValue.cleaned(String(cleaned.dropFirst(7)))
        }
        return cleaned
    }

    /// Reads the credential saved by `sakana login` on Linux and unsigned macOS builds.
    /// Signed macOS builds use `SakanaCLIProbe` so the CLI reads its own Keychain item.
    public static func cliAPIKey(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        credentialsFileURL: URL? = nil) -> String?
    {
        let url = credentialsFileURL ?? self.credentialsFileURL(environment: environment)
        guard let data = try? Data(contentsOf: url),
              let vault = try? JSONDecoder().decode(CredentialVault.self, from: data)
        else { return nil }
        return SettingsValue.cleaned(vault.credentials["system/api_key"])
    }

    static func credentialsFileURL(environment: [String: String]) -> URL {
        if let home = SettingsValue.cleaned(environment["SAKANA_HOME"]) {
            return URL(fileURLWithPath: NSString(string: home).expandingTildeInPath, isDirectory: true)
                .appendingPathComponent("credentials.json")
        }
        let home = SettingsValue.cleaned(environment["HOME"]).map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".sakana/credentials.json")
    }

    private struct CredentialVault: Decodable {
        let credentials: [String: String]
    }
}
