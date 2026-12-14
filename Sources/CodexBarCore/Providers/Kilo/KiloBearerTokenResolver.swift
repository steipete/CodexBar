import Foundation

public struct KiloResolvedBearerToken: Sendable, Equatable {
    public let token: String
    public let sourceLabel: String

    public init(token: String, sourceLabel: String) {
        self.token = token
        self.sourceLabel = sourceLabel
    }
}

/// Resolves the Kilo bearer token shared by usage fetches and organization discovery.
///
/// Behavior mirrors the per-strategy resolution in `KiloProviderDescriptor`:
/// - `.api`: explicit `apiKey`, falling back to `KILO_API_KEY` env var.
/// - `.cli`: token from `~/.local/share/kilo/auth.json` (`kilo.access`).
/// - `.auto`: API first, falling back to CLI when API credentials are missing.
public enum KiloBearerTokenResolver {
    public static func resolve(
        source: KiloUsageDataSource,
        apiKey: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> KiloResolvedBearerToken
    {
        if source != .cli {
            if let token = SettingsValue.cleaned(apiKey) ?? KiloSettingsReader.apiKey(environment: environment) {
                return KiloResolvedBearerToken(token: token, sourceLabel: "api")
            }
            if source == .api { throw KiloUsageError.missingCredentials }
        }

        let url = self.authFileURL(environment: environment)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KiloUsageError.cliSessionMissing(url.path)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw KiloUsageError.cliSessionUnreadable(url.path)
        }
        guard let token = KiloSettingsReader.parseAuthToken(data: data) else {
            throw KiloUsageError.cliSessionInvalid(url.path)
        }
        return KiloResolvedBearerToken(token: token, sourceLabel: "cli")
    }

    static func authFileURL(environment: [String: String]) -> URL {
        if let home = SettingsValue.cleaned(environment["HOME"]) {
            let expandedHome = NSString(string: home).expandingTildeInPath
            return KiloSettingsReader.defaultAuthFileURL(
                homeDirectory: URL(fileURLWithPath: expandedHome, isDirectory: true))
        }
        return KiloSettingsReader.defaultAuthFileURL(
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }
}
