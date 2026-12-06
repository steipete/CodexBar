import Foundation

public struct GrokCredentials: Sendable {
    public let accessToken: String
    public let authMode: String?
    public let email: String?
    public let teamId: String?
    /// The principal scope reported by Grok's cached OIDC credential, when available.
    /// Keep this optional because older auth.json entries do not include it.
    public let principalType: String?
    public let expiresAt: Date?

    public init(
        accessToken: String,
        authMode: String?,
        email: String?,
        teamId: String?,
        principalType: String? = nil,
        expiresAt: Date?)
    {
        self.accessToken = accessToken
        self.authMode = authMode
        self.email = email
        self.teamId = teamId
        self.principalType = principalType
        self.expiresAt = expiresAt
    }

    public static func pasted(accessToken: String) -> GrokCredentials {
        GrokCredentials(
            accessToken: accessToken,
            authMode: "oidc",
            email: nil,
            teamId: nil,
            principalType: nil,
            expiresAt: nil)
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return Date() >= expiresAt
    }

    public var isTeamPrincipal: Bool {
        self.principalType?.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("team") == .orderedSame
    }

    public var loginMethod: String? {
        switch self.authMode?.lowercased() {
        case "oidc": "SuperGrok"
        case "session": "session"
        case nil: nil
        default: self.authMode
        }
    }
}

public enum GrokCredentialsError: LocalizedError, Sendable {
    case notFound
    case decodeFailed(String)
    case missingTokens

    public var errorDescription: String? {
        switch self {
        case .notFound:
            "Grok auth.json not found. Run `grok login` to authenticate."
        case let .decodeFailed(message):
            "Failed to decode Grok credentials: \(message)"
        case .missingTokens:
            "Grok auth.json exists but contains no access tokens."
        }
    }
}

public enum GrokCredentialsStore {
    /// Top-level OIDC scope used by `grok login` for SuperGrok subscribers.
    public static let oidcScopePrefix = "https://auth.x.ai::"
    /// Legacy/session scope used by older `grok login` flows.
    public static let legacySessionScope = "https://accounts.x.ai/sign-in"

    public static func grokHomeURL(
        env: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default) -> URL
    {
        if let custom = env["GROK_HOME"]?.nilIfEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        let home = fileManager.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".grok", isDirectory: true)
    }

    public static func authFileURL(
        env: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default) -> URL
    {
        self.grokHomeURL(env: env, fileManager: fileManager).appendingPathComponent("auth.json")
    }

    /// Prefer the Grok Build token file. If `grok login` has not created it yet, open `~/.grok`
    /// instead of inventing an empty auth.json.
    public static func tokenFileURLToOpen(
        env: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default) -> URL
    {
        let url = self.authFileURL(env: env, fileManager: fileManager)
        if fileManager.fileExists(atPath: url.path) {
            return url
        }
        return self.grokHomeURL(env: env, fileManager: fileManager)
    }

    public static func load(env: [String: String] = ProcessInfo.processInfo.environment) throws
        -> GrokCredentials
    {
        let url = self.authFileURL(env: env)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw GrokCredentialsError.notFound
        }
        let data = try Data(contentsOf: url)
        return try self.parse(data: data)
    }

    public static func parse(data: Data) throws -> GrokCredentials {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw GrokCredentialsError.decodeFailed(error.localizedDescription)
        }
        guard let root = raw as? [String: Any] else {
            throw GrokCredentialsError.decodeFailed("Invalid JSON (expected object at root)")
        }

        // `auth.json` is a map keyed by scope URL. Prefer the OIDC scope (SuperGrok),
        // fall back to the legacy session scope.
        guard let entry = Self.selectPreferredEntry(in: root), let key = entry["key"] as? String, !key.isEmpty else {
            throw GrokCredentialsError.missingTokens
        }

        return GrokCredentials(
            accessToken: key,
            authMode: (entry["auth_mode"] as? String)?.nilIfEmpty,
            email: (entry["email"] as? String)?.nilIfEmpty,
            teamId: (entry["team_id"] as? String)?.nilIfEmpty,
            principalType: (entry["principal_type"] as? String)?.nilIfEmpty,
            expiresAt: Self.parseDate(entry["expires_at"]))
    }

    private static func selectPreferredEntry(in root: [String: Any]) -> [String: Any]? {
        var oidcCandidate: [String: Any]?
        var legacyCandidate: [String: Any]?
        for (scope, value) in root {
            guard let entry = value as? [String: Any] else { continue }
            // Only accept entries that actually carry a usable bearer token. A
            // stale/partial OIDC record (key missing or empty) must not shadow a
            // healthy legacy session entry.
            guard let key = entry["key"] as? String, !key.isEmpty else { continue }
            if scope.hasPrefix(self.oidcScopePrefix) {
                oidcCandidate = entry
            } else if scope == self.legacySessionScope || scope.contains("/sign-in") {
                legacyCandidate = entry
            }
        }
        return oidcCandidate ?? legacyCandidate
    }

    private static func parseDate(_ raw: Any?) -> Date? {
        guard let value = raw as? String, !value.isEmpty else { return nil }
        return ISO8601DateParser.parse(value)
    }
}

extension String {
    fileprivate var nilIfEmpty: String? {
        self.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
