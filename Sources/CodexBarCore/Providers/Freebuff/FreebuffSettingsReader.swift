import Foundation
#if os(macOS)
import Security
#endif

/// Reads Freebuff settings from the environment or the local credentials file
/// that the `freebuff` CLI writes when the user logs in.
///
/// Freebuff and Codebuff write the same file (`~/.config/manicode/credentials.json`)
/// and use the same `default` profile. One login applies to both cards.
public enum FreebuffSettingsReader {
    /// Environment variable key for the Freebuff API token.
    public static let apiTokenKey = "FREEBUFF_API_KEY"

    /// Environment variable key for the Freebuff API base URL override.
    public static let apiURLEnvironmentKey = "FREEBUFF_API_URL"

    /// Environment variable key for an absolute config directory override.
    public static let configDirectoryEnvironmentKey = "FREEBUFF_CONFIG_DIR"

    /// Keychain service name that the Freebuff CLI uses (`Bun.secrets`).
    public static let keychainService = "freebuff-cli"

    private static let defaultBaseURL = URL(string: "https://www.codebuff.com")!

    private struct CachedKeychainToken {
        let token: String
        let profileSignature: String
    }

    private static let keychainTokenCacheLock = NSLock()
    private nonisolated(unsafe) static var keychainTokenCache: [String: CachedKeychainToken] = [:]

    /// Returns the API token from environment if present and non-empty.
    public static func apiKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        SettingsValue.cleaned(environment[self.apiTokenKey])
    }

    /// Returns the API base URL, defaulting to the production endpoint.
    public static func apiURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        SettingsValue.cleaned(environment[self.apiURLEnvironmentKey])
            .flatMap { ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: $0) }
            ?? self.defaultBaseURL
    }

    public static func validateEndpointOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        guard let raw = SettingsValue.cleaned(environment[self.apiURLEnvironmentKey]),
              ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) == nil else { return }
        throw FreebuffSettingsError.invalidEndpointOverride(self.apiURLEnvironmentKey)
    }

    /// Returns the auth token from the local credentials file if present.
    ///
    /// When the profile points at the Keychain (`"tokenStore": "keychain"`), reads the
    /// `freebuff-cli` Keychain item for this credentials file. Throws
    /// `FreebuffUsageError.keychainTokenUnsupported` when that read fails.
    public static func authToken(
        authFileURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> String?
    {
        guard let payload = self.readCredentials(
            authFileURL: authFileURL,
            environment: environment,
            homeDirectory: homeDirectory)
        else { return nil }
        if let token = SettingsValue.cleaned(payload.default?.authToken) ?? SettingsValue.cleaned(payload.authToken) {
            return token
        }
        if let token = SettingsValue.cleaned(payload.default?.accessToken)
            ?? SettingsValue.cleaned(payload.accessToken)
        {
            return token
        }
        if self.isKeychainProfile(payload) {
            let fileURL = authFileURL ?? self.credentialsFileURL(
                environment: environment,
                homeDirectory: homeDirectory)
            let account = fileURL.path
            let profileSignature = Self.profileSignature(payload: payload, fileURL: fileURL)
            if let cached = Self.cachedKeychainToken(account: account, profileSignature: profileSignature) {
                return cached
            }
            let token = try Self.readKeychainTokenForProfile(account: account)
            Self.cacheKeychainToken(
                token,
                account: account,
                profileSignature: profileSignature)
            return token
        }
        return nil
    }

    /// Reads the CLI token from the login Keychain. The CLI stores one generic password per
    /// credentials file: service `freebuff-cli`, account = absolute path of credentials.json.
    ///
    /// Uses the shared foreign-Keychain policy: a no-UI preflight inspects the item first.
    /// Trusted items are read without UI. Untrusted items are read interactively only for a
    /// user-initiated refresh in the app, with an explanation alert and one shared allowance.
    /// A denied prompt records a cooldown. Background refreshes never prompt.
    private static func readKeychainTokenForProfile(account: String) throws -> String {
        #if os(macOS)
        guard !KeychainAccessGate.isDisabled else {
            throw FreebuffUsageError.keychainTokenUnsupported
        }
        switch KeychainAccessPreflight.checkGenericPassword(
            service: Self.keychainService,
            account: account,
            requirePartition: true)
        {
        case .notFound:
            throw FreebuffUsageError.keychainTokenUnsupported
        case .allowed:
            return try Self.readKeychainItem(account: account, allowPrompt: false)
        case .interactionRequired:
            guard KeychainPromptHandler.isInstalled,
                  BrowserCookieAccessGate.claimCredentialRead(service: Self.keychainService),
                  KeychainPromptHandler.notifyIfHandled(
                      KeychainPromptContext(
                          kind: .freebuffToken,
                          service: Self.keychainService,
                          account: account))
            else {
                throw FreebuffUsageError.keychainTokenUnsupported
            }
            return try Self.readKeychainItem(account: account, allowPrompt: true)
        case .temporarilyUnavailable, .failure:
            throw FreebuffUsageError.keychainTokenUnsupported
        }
        #else
        throw FreebuffUsageError.keychainTokenUnsupported
        #endif
    }

    #if os(macOS) && DEBUG
    @TaskLocal static var keychainReadOverrideForTesting: (@Sendable ([String: Any]) -> (OSStatus, Data?))?
    #endif

    private static func readKeychainItem(account: String, allowPrompt: Bool) throws -> String {
        #if os(macOS)
        let query = Self.keychainQuery(account: account, allowInteraction: allowPrompt)
        let status: OSStatus
        let data: Data?
        #if DEBUG
        if let override = self.keychainReadOverrideForTesting {
            (status, data) = override(query)
        } else {
            var result: CFTypeRef?
            status = KeychainSecurity.copyMatching(query as CFDictionary, &result)
            data = result as? Data
        }
        #else
        var result: CFTypeRef?
        status = KeychainSecurity.copyMatching(query as CFDictionary, &result)
        data = result as? Data
        #endif
        switch status {
        case errSecSuccess:
            guard let data,
                  let token = SettingsValue.cleaned(String(data: data, encoding: .utf8))
            else { throw FreebuffUsageError.keychainTokenUnsupported }
            return token
        case errSecUserCanceled, errSecAuthFailed, errSecNoAccessForItem:
            if allowPrompt {
                BrowserCookieAccessGate.recordCredentialDenial(service: Self.keychainService)
            }
            throw FreebuffUsageError.keychainTokenUnsupported
        default:
            throw FreebuffUsageError.keychainTokenUnsupported
        }
        #else
        throw FreebuffUsageError.keychainTokenUnsupported
        #endif
    }

    #if os(macOS)
    static func keychainQuery(account: String, allowInteraction: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        if !allowInteraction {
            KeychainNoUIQuery.apply(to: &query)
        }
        return query
    }
    #endif

    private static func cachedKeychainToken(account: String, profileSignature: String) -> String? {
        self.keychainTokenCacheLock.withLock {
            guard let cached = self.keychainTokenCache[account],
                  cached.profileSignature == profileSignature
            else { return nil }
            return cached.token
        }
    }

    private static func cacheKeychainToken(
        _ token: String,
        account: String,
        profileSignature: String)
    {
        self.keychainTokenCacheLock.withLock {
            self.keychainTokenCache[account] = CachedKeychainToken(
                token: token,
                profileSignature: profileSignature)
        }
    }

    /// Identifies the credentials profile and file state so a cached Keychain token is
    /// read again after the profile changes account or the file is rewritten.
    private static func profileSignature(payload: CredentialsFile, fileURL: URL) -> String {
        let fields: [String?] = [
            payload.default?.tokenStore,
            payload.default?.fingerprintId,
            payload.default?.email,
            payload.default?.name,
            payload.tokenStore,
        ]
        let profile = fields
            .map { $0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            .joined(separator: "\u{1F}")
        let modifiedAt = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(profile)\u{1F}\(modifiedAt)"
    }

    /// Clears the remembered Keychain token, for example after the API rejects it.
    public static func clearCachedKeychainToken(
        authFileURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser)
    {
        let fileURL = authFileURL ?? self.credentialsFileURL(
            environment: environment,
            homeDirectory: homeDirectory)
        let account = fileURL.path
        self.keychainTokenCacheLock.withLock { _ = self.keychainTokenCache.removeValue(forKey: account) }
    }

    /// True when the credentials file has a Keychain token pointer and no plain token.
    public static func isKeychainTokenStored(
        authFileURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool
    {
        guard let payload = self.readCredentials(
            authFileURL: authFileURL,
            environment: environment,
            homeDirectory: homeDirectory)
        else { return false }
        let hasToken = SettingsValue.cleaned(payload.default?.authToken) != nil
            || SettingsValue.cleaned(payload.authToken) != nil
            || SettingsValue.cleaned(payload.default?.accessToken) != nil
            || SettingsValue.cleaned(payload.accessToken) != nil
        return !hasToken && self.isKeychainProfile(payload)
    }

    /// Default on-disk credentials path: `<FREEBUFF_CONFIG_DIR>/credentials.json` when
    /// the override is absolute, else `~/.config/manicode/credentials.json`.
    public static func credentialsFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL
    {
        if let override = SettingsValue.cleaned(environment[self.configDirectoryEnvironmentKey]),
           (override as NSString).isAbsolutePath
        {
            return URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("credentials.json", isDirectory: false)
        }
        return homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("manicode", isDirectory: true)
            .appendingPathComponent("credentials.json", isDirectory: false)
    }

    private static func readCredentials(
        authFileURL: URL?,
        environment: [String: String],
        homeDirectory: URL) -> CredentialsFile?
    {
        let fileURL = authFileURL ?? self.credentialsFileURL(
            environment: environment,
            homeDirectory: homeDirectory)
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(CredentialsFile.self, from: data)
        else { return nil }
        return payload
    }

    private static func isKeychainProfile(_ payload: CredentialsFile) -> Bool {
        let defaultStore = payload.default?.tokenStore?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let topLevelStore = payload.tokenStore?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return defaultStore == "keychain" || topLevelStore == "keychain"
    }
}

/// Errors related to Freebuff settings.
public enum FreebuffSettingsError: LocalizedError, Sendable, Equatable {
    case missingToken
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            FreebuffUsageError.missingCredentials.errorDescription
        case let .invalidEndpointOverride(key):
            "Freebuff endpoint override \(key) must use HTTPS or a bare host."
        }
    }
}

private struct CredentialsFile: Decodable {
    let `default`: CredentialsProfile?
    let authToken: String?
    let accessToken: String?
    let tokenStore: String?
}

private struct CredentialsProfile: Decodable {
    let authToken: String?
    let accessToken: String?
    let tokenStore: String?
    let fingerprintId: String?
    let email: String?
    let name: String?
}
