#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Resolves the Google access token CodexBar uses to read the Google AI Ultra allowance for coding agents.
///
/// Google issues tokens for this allowance (scope `generative-language.peruserquota`) only to approved apps.
/// Hermes Agent renews them with a refresh token that is bound to a signing key and that Google may rotate on
/// use. CodexBar therefore never exchanges tokens itself and never touches those secrets, wherever Hermes keeps
/// them (system credential vault or its account file): it reads only the short-lived access token Hermes already
/// stored in `credentials/google_accounts.json`, or an explicit environment override. It never starts Hermes
/// Agent either: once that token expires, the provider says how to renew it, as the Nous provider does.
public enum GoogleAIUltraSettingsReader: Sendable {
    public static let accessTokenEnvironmentKey = "GOOGLE_AI_ULTRA_ACCESS_TOKEN"
    public static let hermesHomeEnvironmentKey = "HERMES_HOME"
    public static let accountStoreRelativePath = "credentials/google_accounts.json"
    /// Where Hermes keeps the account file of a home it will not store credentials in, under the user's home.
    public static let protectedStoreRelativePath = ".config/hermes/credentials"
    /// Tokens closer to expiry than this are treated as expired so a fetch never races Google's clock.
    public static let expirySkew: TimeInterval = 60

    public enum CredentialSource: Sendable, Equatable {
        case environment
        case accountStore(String)

        public var label: String {
            switch self {
            case .environment: "env"
            case .accountStore: "hermes"
            }
        }
    }

    public struct Credential: Sendable, Equatable {
        public let token: String
        public let email: String?
        public let expiresAt: Date?
        /// End of the sign-in itself; after it only a new sign-in with Hermes Agent helps.
        public let signInExpiresAt: Date?
        public let source: CredentialSource

        public init(
            token: String,
            email: String?,
            expiresAt: Date?,
            signInExpiresAt: Date? = nil,
            source: CredentialSource)
        {
            self.token = token
            self.email = email
            self.expiresAt = expiresAt
            self.signInExpiresAt = signInExpiresAt
            self.source = source
        }

        public func isExpired(
            now: Date = Date(),
            skew: TimeInterval = GoogleAIUltraSettingsReader.expirySkew) -> Bool
        {
            guard let expiresAt else { return false }
            return expiresAt.timeIntervalSince(now) <= skew
        }
    }

    /// Returns a usable (non-expired) credential, or nil when none is configured.
    public static func credential(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date()) -> Credential?
    {
        try? self.resolveCredential(environment: environment, now: now)
    }

    /// Resolves the credential, throwing a typed error that explains what is missing or expired.
    public static func resolveCredential(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date()) throws -> Credential
    {
        // Google access tokens are opaque, so an environment override carries no expiry to check.
        if let token = self.cleaned(environment[self.accessTokenEnvironmentKey]) {
            return Credential(token: token, email: nil, expiresAt: nil, source: .environment)
        }

        let candidates = self.accountStoreCandidates(environment: environment)
        var invalidPath: String?
        for url in candidates {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let data = try? Data(contentsOf: url), let store = self.parseAccountStore(data: data) else {
                invalidPath = invalidPath ?? url.path
                continue
            }
            // Hermes uses a profile's own store only when it holds accounts, else the root profile's store.
            guard store.hasAccounts else { continue }
            guard let account = store.active else { throw GoogleAIUltraUsageError.accountStoreInvalid(url.path) }
            if let signInExpiresAt = account.signInExpiresAt, signInExpiresAt <= now {
                throw GoogleAIUltraUsageError.signInExpired(url.path)
            }
            guard let token = account.accessToken else {
                throw GoogleAIUltraUsageError.accountStoreInvalid(url.path)
            }
            let credential = Credential(
                token: token,
                email: account.email,
                expiresAt: account.expiresAt,
                signInExpiresAt: account.signInExpiresAt,
                source: .accountStore(url.path))
            if credential.isExpired(now: now) {
                throw GoogleAIUltraUsageError.accessTokenExpired(url.path)
            }
            return credential
        }
        if let invalidPath { throw GoogleAIUltraUsageError.accountStoreInvalid(invalidPath) }
        throw GoogleAIUltraUsageError.missingCredentials
    }

    /// Where the sign-in stands, without handing out a token.
    public enum SignInStatus: Sendable, Equatable {
        case ready(email: String?, signInExpiresAt: Date?)
        /// The sign-in is valid but its access token has expired. Hermes Agent renews it; CodexBar does not.
        case needsRenewal(path: String)
        case unavailable(GoogleAIUltraUsageError)
    }

    public static func signInStatus(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date()) -> SignInStatus
    {
        do {
            let credential = try self.resolveCredential(environment: environment, now: now)
            return .ready(email: credential.email, signInExpiresAt: credential.signInExpiresAt)
        } catch let GoogleAIUltraUsageError.accessTokenExpired(path) {
            return .needsRenewal(path: path)
        } catch let error as GoogleAIUltraUsageError {
            return .unavailable(error)
        } catch {
            return .unavailable(.missingCredentials)
        }
    }

    /// True while a sign-in exists: usable now, or again once Hermes Agent has renewed its access token.
    public static func isSignedIn(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date()) -> Bool
    {
        switch self.signInStatus(environment: environment, now: now) {
        case .ready, .needsRenewal: true
        case .unavailable: false
        }
    }

    public static func unavailableMessage(environment: [String: String]) -> String? {
        do {
            _ = try self.resolveCredential(environment: environment)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: - Hermes account store

    struct StoredAccount: Equatable {
        let accessToken: String?
        let email: String?
        let expiresAt: Date?
        /// End of the sign-in itself (Google limits it to 7 days); after it Hermes cannot refresh any more.
        let signInExpiresAt: Date?
    }

    struct AccountStore: Equatable {
        let hasAccounts: Bool
        let active: StoredAccount?
    }

    /// Hermes keeps the Google accounts of a profile in `credentials/google_accounts.json` under its home.
    ///
    /// An explicit `HERMES_HOME` is the exclusive credential root: when it is set, the default `~/.hermes` root is
    /// never consulted. A named profile (`<root>/profiles/<name>`) inherits the root profile's sign-in, as in
    /// Hermes, so that root's locations follow the profile's own.
    static func accountStoreCandidates(
        environment: [String: String],
        fileManager: FileManager = .default) -> [URL]
    {
        let userHome = self.userHome(environment: environment)
        let home: URL = if let override = self.cleaned(environment[self.hermesHomeEnvironmentKey]) {
            URL(fileURLWithPath: NSString(string: override).expandingTildeInPath, isDirectory: true)
        } else {
            userHome.appendingPathComponent(".hermes", isDirectory: true)
        }
        var homes = [home.standardizedFileURL]
        let parent = homes[0].deletingLastPathComponent()
        let name = homes[0].lastPathComponent
        if parent.lastPathComponent == "profiles", !name.isEmpty, !name.hasPrefix(".") {
            homes.append(parent.deletingLastPathComponent())
        }
        return homes.flatMap { self.storeLocations(hermesHome: $0, userHome: userHome, fileManager: fileManager) }
    }

    /// Hermes refuses to keep credentials inside a Git repository, or inside the project folder it was started
    /// from, and writes the account file to `~/.config/hermes/credentials/<home hash>/` instead. A home inside a
    /// repository is therefore read only from that protected location; for any other home it comes second.
    static func storeLocations(hermesHome: URL, userHome: URL, fileManager: FileManager = .default) -> [URL] {
        let standard = hermesHome.appendingPathComponent(self.accountStoreRelativePath)
        let resolvedHome = self.resolvingSymlinks(hermesHome.path, fileManager: fileManager)
        let protected = userHome
            .appendingPathComponent(self.protectedStoreRelativePath, isDirectory: true)
            .appendingPathComponent(self.protectedStoreDirectoryName(resolvedHome: resolvedHome), isDirectory: true)
            .appendingPathComponent(standard.lastPathComponent)
        let insideRepository = self.isInsideGitRepository(
            self.resolvingSymlinks(standard.path, fileManager: fileManager),
            fileManager: fileManager)
        return insideRepository ? [protected] : [standard, protected]
    }

    /// Hermes names the protected folder after the first 16 hex digits of the SHA-256 of the resolved home path.
    static func protectedStoreDirectoryName(resolvedHome: String) -> String {
        String(SHA256.hash(data: Data(resolvedHome.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// True when the path or one of its parents holds a `.git` entry, the test Hermes applies.
    static func isInsideGitRepository(_ path: String, fileManager: FileManager = .default) -> Bool {
        var current = path
        while true {
            if fileManager.fileExists(atPath: (current as NSString).appendingPathComponent(".git")) { return true }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty { return false }
            current = parent
        }
    }

    /// Follows every symbolic link on the way and keeps parts that do not exist as written, without changing
    /// letter case, so the result matches the path Hermes hashes (Python's `Path.resolve(strict=False)`).
    static func resolvingSymlinks(_ path: String, fileManager: FileManager = .default) -> String {
        var pending = (path as NSString).pathComponents.filter { $0 != "/" }
        var resolved = "/"
        var followed = 0
        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                resolved = (resolved as NSString).deletingLastPathComponent
                continue
            }
            let next = (resolved as NSString).appendingPathComponent(component)
            if followed < 40, let target = try? fileManager.destinationOfSymbolicLink(atPath: next) {
                followed += 1
                if target.hasPrefix("/") { resolved = "/" }
                pending = (target as NSString).pathComponents.filter { $0 != "/" } + pending
                continue
            }
            resolved = next
        }
        return resolved
    }

    static func userHome(environment: [String: String]) -> URL {
        if let raw = self.cleaned(environment["HOME"]) {
            URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath, isDirectory: true)
        } else {
            FileManager.default.homeDirectoryForCurrentUser
        }
    }

    /// Reads the active account from Hermes' store: `{"active_sub": "<id>", "accounts": {"<id>": {...}}}`.
    static func parseAccountStore(data: Data) -> AccountStore? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let accounts = (root["accounts"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }
        let activeID = self.cleaned(root["active_sub"] as? String)
            ?? self.cleaned(root["active_account_sub"] as? String)
        let active = activeID.flatMap { accounts[$0] }.map { entry in
            StoredAccount(
                accessToken: self.cleaned(entry["access_token"] as? String),
                email: self.cleaned(entry["email"] as? String),
                expiresAt: self.unixSeconds(entry["expires_at"]),
                signInExpiresAt: self.unixSeconds(entry["refresh_token_expires_at"]))
        }
        return AccountStore(hasAccounts: !accounts.isEmpty, active: active)
    }

    // MARK: - Helpers

    /// Hermes writes expiry times as whole Unix seconds; a numeric string is accepted as well.
    static func unixSeconds(_ raw: Any?) -> Date? {
        let seconds: Double? = switch raw {
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.doubleValue
        case let string as String: Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default: nil
        }
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func cleaned(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.isEmpty ? nil : value
    }
}
