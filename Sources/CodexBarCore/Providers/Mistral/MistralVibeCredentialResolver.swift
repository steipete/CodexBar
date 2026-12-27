import Foundation
#if os(macOS)
import Security
#endif

enum MistralVibeCredential: Equatable, Sendable {
    case apiKey(String)
    case oidc(OIDC)

    struct OIDC: Equatable, Sendable {
        let idToken: String
        let audience: URL
        let expiresAt: Date
        let organizationID: String?
        let workspaceID: String?
    }
}

enum MistralVibeCredentialResolution: Equatable, Sendable {
    case credential(MistralVibeCredential)
    case invalidAPIKey
    case missing
}

/// Resolves Mistral credentials from CodexBar's configured/environment `MISTRAL_API_KEY` or a local
/// Mistral Vibe CLI login (OIDC tokens or `$VIBE_HOME/.env` / Keychain), mirroring Vibe 3.2.7+
/// precedence without spawning the `vibe` binary or prompting the macOS Keychain.
struct MistralVibeCredentialResolver: Sendable {
    static let apiKeyEnvironmentKey = "MISTRAL_API_KEY"
    static let configuredAPIKeyEnvironmentKey = "CODEXBAR_MISTRAL_CONFIGURED_API_KEY"
    // Never read the legacy `vibe` service on macOS: Python keyring pinned it to a Python binary ACL.
    static let apiKeyKeyringService = "ai.mistral.vibe"
    static let oidcKeyringService = "ai.mistral.vibe.oidc"
    static let oidcTokenEntry = "cli-oidc:v1:tokens"
    static let oidcFallbackEntry = "cli-oidc:v1:tokens:fallback"
    static let oidcOverflowEntry = "cli-oidc:v1:tokens:overflow"

    private static let defaultOIDCIssuer = "https://auth.mistral.ai"
    private static let maxMechanismFileBytes = 65536
    private static let maxDotEnvFileBytes = 65536
    private static let maxOIDCFileBytes = 1_000_000

    private static let builtinOIDCRegistrations: [String: (clientID: String, audience: String)] = [
        "https://auth.mistral.ai": (
            clientID: "829da7e7-628f-4795-829a-8cca609c76d4",
            audience: "https://api.mistral.ai"),
        "https://auth.globalaegis.net": (
            clientID: "3484b11e-2029-4a52-b289-dc826fc03c00",
            audience: "https://api.globalaegis.net"),
    ]

    private static let oidcDisabledValues: Set<String> = ["0", "false", "no", "off"]
    private static let falsyEnvValues: Set<String> = ["", "0", "false"]
    private static let ciEnvVars = [
        "CI",
        "GITHUB_ACTIONS",
        "BUILDKITE",
        "GITLAB_CI",
        "JENKINS_URL",
        "CIRCLECI",
        "TF_BUILD",
    ]

    enum Platform: Sendable {
        case macOS
        case linux
        case other

        static var current: Self {
            #if os(macOS)
            .macOS
            #elseif os(Linux)
            .linux
            #else
            .other
            #endif
        }
    }

    struct Dependencies: Sendable {
        var platform: Platform
        var readFile: @Sendable (_ path: String, _ maxBytes: Int, _ allowSymlink: Bool) -> String?
        var readKeyring: @Sendable (_ service: String, _ account: String) -> String?

        static let live = Self(
            platform: .current,
            readFile: MistralVibeCredentialResolver.readRegularFileText,
            readKeyring: MistralVibeCredentialResolver.readSystemKeyring)
    }

    var dependencies: Dependencies = .live

    static func isValidHeaderValue(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    func resolve(environment: [String: String]) -> MistralVibeCredentialResolution {
        if let rawConfigured = environment[Self.configuredAPIKeyEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawConfigured.isEmpty
        {
            return Self.isValidHeaderValue(rawConfigured) ? .credential(.apiKey(rawConfigured)) : .invalidAPIKey
        }

        let rawEnvKey = environment[Self.apiKeyEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyEnvKey = rawEnvKey?.isEmpty == false ? rawEnvKey : nil
        let vibeHome = Self.resolveVibeHome(environment: environment)

        guard let vibeHome else {
            guard let nonEmptyEnvKey else { return .missing }
            return Self.isValidHeaderValue(nonEmptyEnvKey) ? .credential(.apiKey(nonEmptyEnvKey)) : .invalidAPIKey
        }

        let authMode = self.resolveEffectiveAuthMode(
            environment: environment,
            vibeHome: vibeHome,
            hasEnvKey: nonEmptyEnvKey != nil)

        switch authMode {
        case .apiKey:
            return self.resolveAPIKey(envKey: nonEmptyEnvKey, vibeHome: vibeHome, environment: environment)
        case .oidc:
            if let oidc = self.resolveOIDC(vibeHome: vibeHome, environment: environment) {
                return .credential(.oidc(oidc))
            }
            return .missing
        case .auto:
            if Self.isOIDCEnabled(environment: environment),
               let oidc = self.resolveOIDC(vibeHome: vibeHome, environment: environment)
            {
                return .credential(.oidc(oidc))
            }
            return self.resolveAPIKey(envKey: nonEmptyEnvKey, vibeHome: vibeHome, environment: environment)
        }
    }

    func hasCredential(environment: [String: String]) -> Bool {
        if case .credential = self.resolve(environment: environment) {
            return true
        }
        return false
    }

    // MARK: - Auth Mode Precedence

    private enum EffectiveAuthMode {
        case oidc
        case apiKey
        case auto
    }

    private struct PersistedAuthMechanism: Decodable {
        let mechanism: String
        let source: String?
        let ignoreShellAPIKey: Bool?

        enum CodingKeys: String, CodingKey {
            case mechanism
            case source
            case ignoreShellAPIKey = "ignore_shell_api_key"
        }
    }

    private func readAuthMechanism(vibeHome: String) -> PersistedAuthMechanism? {
        let path = URL(fileURLWithPath: vibeHome, isDirectory: true)
            .appendingPathComponent("auth_mechanism.json", isDirectory: false).path
        guard let raw = self.dependencies.readFile(path, Self.maxMechanismFileBytes, false),
              let parsed = try? JSONDecoder().decode(PersistedAuthMechanism.self, from: Data(raw.utf8)),
              parsed.mechanism == "oidc" || parsed.mechanism == "api_key"
        else { return nil }
        return parsed
    }

    private func resolveEffectiveAuthMode(
        environment: [String: String],
        vibeHome: String,
        hasEnvKey: Bool) -> EffectiveAuthMode
    {
        if environment["VIBE_AUTH_MECHANISM"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == "api_key"
        {
            return .apiKey
        }
        let persisted = self.readAuthMechanism(vibeHome: vibeHome)
        if hasEnvKey {
            if !Self.isCIEnvironment(environment: environment),
               persisted?.mechanism == "oidc",
               persisted?.source == "explicit",
               persisted?.ignoreShellAPIKey == true,
               Self.isOIDCEnabled(environment: environment)
            {
                return .oidc
            }
            return .apiKey
        }
        if persisted?.mechanism == "oidc" { return .oidc }
        if persisted?.mechanism == "api_key" { return .apiKey }
        return .auto
    }

    // MARK: - API Key Discovery

    private func resolveAPIKey(
        envKey: String?,
        vibeHome: String,
        environment: [String: String]) -> MistralVibeCredentialResolution
    {
        if let envKey {
            return Self.isValidHeaderValue(envKey) ? .credential(.apiKey(envKey)) : .invalidAPIKey
        }

        let dotEnvPath = URL(fileURLWithPath: vibeHome, isDirectory: true)
            .appendingPathComponent(".env", isDirectory: false).path
        if let content = self.dependencies.readFile(dotEnvPath, Self.maxDotEnvFileBytes, true),
           let dotEnvKey = Self.parseDotEnvValue(content: content, name: Self.apiKeyEnvironmentKey)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
               !dotEnvKey.isEmpty
        {
            return Self.isValidHeaderValue(dotEnvKey) ? .credential(.apiKey(dotEnvKey)) : .invalidAPIKey
        }

        if let keyringKey = self.readKeyring(
            service: Self.apiKeyKeyringService,
            account: Self.apiKeyEnvironmentKey,
            environment: environment)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !keyringKey.isEmpty
        {
            return Self.isValidHeaderValue(keyringKey) ? .credential(.apiKey(keyringKey)) : .invalidAPIKey
        }

        return .missing
    }

    // MARK: - OIDC Discovery

    private enum TokenStoreMode {
        case keyring
        case file
        case memory
        case invalid
    }

    private struct OIDCLookup {
        let vibeHome: String
        let tokenStore: TokenStoreMode?
        let issuer: String
        let clientID: String
        let audience: String
        let audienceURL: URL
        let organizationID: String?
        let workspaceID: String?
    }

    private struct OIDCTenant: Decodable {
        let selection: String?
        let organizationID: String
        let workspaceID: String?

        enum CodingKeys: String, CodingKey {
            case selection
            case organizationID = "organization_id"
            case workspaceID = "workspace_id"
        }
    }

    private struct OIDCTokens: Decodable {
        let version: Int
        let issuer: String
        let clientID: String
        let audience: String
        let subject: String
        let accessToken: String
        let idToken: String
        let expiresAt: Double
        let idTokenExpiresAt: Double?
        let tenant: OIDCTenant?

        enum CodingKeys: String, CodingKey {
            case version
            case issuer
            case clientID = "client_id"
            case audience
            case subject
            case accessToken = "access_token"
            case idToken = "id_token"
            case expiresAt = "expires_at"
            case idTokenExpiresAt = "id_token_expires_at"
            case tenant
        }
    }

    private struct TokenStoreFile: Decodable {
        let version: Int
        let entries: [String: String]
    }

    private func resolveOIDC(
        vibeHome: String,
        environment: [String: String]) -> MistralVibeCredential.OIDC?
    {
        guard let lookup = Self.resolveOIDCLookup(vibeHome: vibeHome, environment: environment),
              let tokens = self.readOIDCTokens(lookup: lookup, environment: environment)
        else { return nil }

        let tenant = Self.selectKnownTenant(tokens: tokens, lookup: lookup)
        let expSeconds = tokens.idTokenExpiresAt
            ?? Self.jwtNumericClaim(token: tokens.idToken, name: "exp")
            ?? tokens.expiresAt
        return MistralVibeCredential.OIDC(
            idToken: tokens.idToken,
            audience: lookup.audienceURL,
            expiresAt: Date(timeIntervalSince1970: expSeconds),
            organizationID: tenant?.organizationID,
            workspaceID: tenant?.workspaceID ?? lookup.workspaceID)
    }

    private static func resolveOIDCLookup(
        vibeHome: String,
        environment: [String: String]) -> OIDCLookup?
    {
        let tokenStore = Self.configuredTokenStore(environment: environment)
        if tokenStore == .memory || tokenStore == .invalid { return nil }
        let issuer = Self.trimmedVar(environment, "VIBE_CLI_OIDC_ISSUER") ?? Self.defaultOIDCIssuer
        let registration = Self.builtinOIDCRegistrations[issuer]
        guard let clientID = Self.trimmedVar(environment, "VIBE_CLI_OIDC_CLIENT_ID") ?? registration?.clientID,
              let audience = Self.trimmedVar(environment, "VIBE_CLI_OIDC_AUDIENCE") ?? registration?.audience,
              Self.isValidHTTPSOrigin(issuer),
              Self.isValidHTTPSOrigin(audience),
              let audienceURL = URL(string: audience)
        else { return nil }

        return OIDCLookup(
            vibeHome: vibeHome,
            tokenStore: tokenStore,
            issuer: issuer,
            clientID: clientID,
            audience: audience,
            audienceURL: audienceURL,
            organizationID: Self.trimmedVar(environment, "VIBE_CLI_OIDC_ORGANIZATION_ID"),
            workspaceID: Self.trimmedVar(environment, "VIBE_CLI_OIDC_WORKSPACE_ID"))
    }

    private func readOIDCTokens(
        lookup: OIDCLookup,
        environment: [String: String]) -> OIDCTokens?
    {
        if lookup.tokenStore == .file {
            let entries = self.readOIDCFileEntries(vibeHome: lookup.vibeHome)
            return Self.parseMatchingOIDCTokens(raw: entries?[Self.oidcTokenEntry], lookup: lookup)
        }
        if lookup.tokenStore == .keyring {
            let raw = self.readKeyring(
                service: Self.oidcKeyringService,
                account: Self.oidcTokenEntry,
                environment: environment)
            return Self.parseMatchingOIDCTokens(raw: raw, lookup: lookup)
        }

        let rawKeyring = self.readKeyring(
            service: Self.oidcKeyringService,
            account: Self.oidcTokenEntry,
            environment: environment)
        let keyringTokens = Self.parseMatchingOIDCTokens(raw: rawKeyring, lookup: lookup)
        let entries = self.readOIDCFileEntries(vibeHome: lookup.vibeHome)
        let fallbackTokens = Self.parseMatchingOIDCTokens(raw: entries?[Self.oidcFallbackEntry], lookup: lookup)
        let plainTokens = Self.parseMatchingOIDCTokens(raw: entries?[Self.oidcTokenEntry], lookup: lookup)
        let overflowTokens = Self.parseMatchingOIDCTokens(raw: entries?[Self.oidcOverflowEntry], lookup: lookup)

        switch self.dependencies.platform {
        case .macOS:
            return Self.pickFresher(keyringTokens, fallbackTokens) ?? plainTokens
        case .linux:
            if keyringTokens != nil {
                return Self.pickFresher(keyringTokens, fallbackTokens)
            }
            return Self.pickFresher(fallbackTokens, plainTokens)
        case .other:
            return Self.pickFresher(keyringTokens, Self.pickFresher(overflowTokens, plainTokens)) ?? fallbackTokens
        }
    }

    private func readOIDCFileEntries(vibeHome: String) -> [String: String]? {
        let path = URL(fileURLWithPath: vibeHome, isDirectory: true)
            .appendingPathComponent("oidc_tokens.json", isDirectory: false).path
        guard let raw = self.dependencies.readFile(path, Self.maxOIDCFileBytes, false),
              let parsed = try? JSONDecoder().decode(TokenStoreFile.self, from: Data(raw.utf8)),
              parsed.version == 1
        else { return nil }
        return parsed.entries
    }

    private static func parseMatchingOIDCTokens(raw: String?, lookup: OIDCLookup) -> OIDCTokens? {
        guard let raw else { return nil }
        let decoded = Self.decodeStoredJSON(raw)
        guard let parsed = try? JSONDecoder().decode(OIDCTokens.self, from: Data(decoded.utf8)),
              parsed.version == 1,
              !parsed.subject.isEmpty,
              !parsed.accessToken.isEmpty,
              !parsed.idToken.isEmpty,
              parsed.expiresAt.isFinite,
              parsed.idTokenExpiresAt?.isFinite ?? true,
              parsed.issuer == lookup.issuer,
              parsed.clientID == lookup.clientID,
              parsed.audience == lookup.audience
        else { return nil }
        return parsed
    }

    private static func selectKnownTenant(
        tokens: OIDCTokens,
        lookup: OIDCLookup) -> (organizationID: String, workspaceID: String?)?
    {
        if let organizationID = lookup.organizationID {
            return (organizationID, lookup.workspaceID)
        }
        let selection = lookup.workspaceID ?? ""
        if let tenant = tokens.tenant,
           !tenant.organizationID.isEmpty,
           (tenant.selection ?? "") == selection
        {
            let workspaceID = tenant.workspaceID?.isEmpty == false ? tenant.workspaceID : nil
            return (tenant.organizationID, workspaceID)
        }
        return nil
    }

    private static func pickFresher(_ primary: OIDCTokens?, _ challenger: OIDCTokens?) -> OIDCTokens? {
        guard let primary else { return challenger }
        guard let challenger else { return primary }
        return Self.tokensSupersede(candidate: challenger, baseline: primary) ? challenger : primary
    }

    private static func tokensSupersede(candidate: OIDCTokens, baseline: OIDCTokens) -> Bool {
        let candidateIAT = Self.jwtNumericClaim(token: candidate.idToken, name: "iat")
        let baselineIAT = Self.jwtNumericClaim(token: baseline.idToken, name: "iat")
        if let candidateIAT, let baselineIAT, candidateIAT != baselineIAT {
            return candidateIAT > baselineIAT
        }
        if candidate.expiresAt != baseline.expiresAt {
            return candidate.expiresAt > baseline.expiresAt
        }
        return candidate.tenant != nil && baseline.tenant == nil
    }

    // MARK: - Helpers (Dotenv, JWT, Keychain, Files)

    static func parseDotEnvValue(content: String, name: String) -> String? {
        var found: String?
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") || line.hasPrefix("export\t") {
                line = String(line.dropFirst("export".count)).trimmingCharacters(in: .whitespaces)
            }
            guard let eqIndex = line.firstIndex(of: "=") else { continue }
            var key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            if key.count >= 2, key.hasPrefix("'"), key.hasSuffix("'") {
                key = String(key.dropFirst().dropLast())
            }
            guard key == name else { continue }
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            found = Self.parseDotEnvRawValue(rawValue)
        }
        return found?.isEmpty == false ? found : nil
    }

    private static func parseDotEnvRawValue(_ rawValue: String) -> String {
        if rawValue.hasPrefix("'") || rawValue.hasPrefix("\"") {
            let quote = rawValue.first!
            var result = ""
            var escaped = false
            var index = rawValue.index(after: rawValue.startIndex)
            while index < rawValue.endIndex {
                let char = rawValue[index]
                if escaped {
                    if char == quote || char == "\\" || char == "\"" || char == "'" {
                        result.append(char)
                    } else {
                        result.append("\\")
                        result.append(char)
                    }
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == quote {
                    return result
                } else {
                    result.append(char)
                }
                index = rawValue.index(after: index)
            }
            if escaped { result.append("\\") }
            return result
        }

        // Unquoted value: strip trailing inline comment (` #...`) and trailing whitespace.
        var value = rawValue
        if let commentRange = value.range(of: #"\s+#.*$"#, options: .regularExpression) {
            value.removeSubrange(commentRange)
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    static func decodeStoredJSON(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return trimmed }
        guard trimmed.count >= 2, trimmed.count.isMultiple(of: 2) else { return trimmed }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(trimmed.count / 2)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return trimmed }
            bytes.append(byte)
            index = next
        }
        guard let decoded = String(bytes: bytes, encoding: .utf8), decoded.hasPrefix("{") else {
            return trimmed
        }
        return decoded
    }

    private struct JWTNumericClaims: Decodable {
        let iat: Double?
        let exp: Double?
    }

    static func jwtNumericClaim(token: String, name: String) -> Double? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[1].isEmpty else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: base64),
              let claims = try? JSONDecoder().decode(JWTNumericClaims.self, from: data)
        else { return nil }
        let value: Double? = switch name {
        case "iat": claims.iat
        case "exp": claims.exp
        default: nil
        }
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func resolveVibeHome(environment: [String: String]) -> String? {
        let envHome = Self.trimmedVar(environment, "HOME")
        if let configured = Self.trimmedVar(environment, "VIBE_HOME") {
            if configured == "~" {
                return envHome
            }
            if configured.hasPrefix("~/") {
                guard let envHome else { return nil }
                return URL(fileURLWithPath: envHome, isDirectory: true)
                    .appendingPathComponent(String(configured.dropFirst(2)), isDirectory: true).path
            }
            return URL(fileURLWithPath: configured, isDirectory: true).path
        }
        guard let envHome else { return nil }
        return URL(fileURLWithPath: envHome, isDirectory: true)
            .appendingPathComponent(".vibe", isDirectory: true).path
    }

    private static func isOIDCEnabled(environment: [String: String]) -> Bool {
        let value = environment["VIBE_CLI_OIDC_ENABLED"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return !Self.oidcDisabledValues.contains(value)
    }

    private static func isCIEnvironment(environment: [String: String]) -> Bool {
        self.ciEnvVars.contains { key in
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                return false
            }
            return !Self.falsyEnvValues.contains(raw)
        }
    }

    private static func configuredTokenStore(environment: [String: String]) -> TokenStoreMode? {
        guard let raw = environment["VIBE_TOKEN_STORE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !raw.isEmpty
        else { return nil }
        switch raw {
        case "keyring": return .keyring
        case "file": return .file
        case "memory": return .memory
        default: return .invalid
        }
    }

    private static func isValidHTTPSOrigin(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }),
              let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil,
              components.fragment == nil
        else { return false }
        return true
    }

    private static func trimmedVar(_ environment: [String: String], _ key: String) -> String? {
        guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private func readKeyring(service: String, account: String, environment: [String: String]) -> String? {
        if environment["VIBE_TEST_DISABLE_KEYRING"] == "1" { return nil }
        return self.dependencies.readKeyring(service, account)
    }

    private static func readRegularFileText(path: String, maxBytes: Int, allowSymlink: Bool) -> String? {
        let fileManager = FileManager.default
        let resolvedPath: String = if allowSymlink {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        } else {
            path
        }
        guard let attrs = try? fileManager.attributesOfItem(atPath: resolvedPath),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = attrs[.size] as? NSNumber,
              size.intValue <= maxBytes,
              let data = try? Data(contentsOf: URL(fileURLWithPath: resolvedPath))
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func readSystemKeyring(service: String, account: String) -> String? {
        #if os(macOS)
        guard !KeychainAccessGate.isDisabled else { return nil }
        guard KeychainAccessPreflight.checkGenericPassword(service: service, account: account) == .allowed else {
            return nil
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        KeychainNoUIQuery.apply(to: &query)
        var result: CFTypeRef?
        let status = KeychainSecurity.copyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
        #else
        return nil
        #endif
    }
}
