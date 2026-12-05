import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MARK: - Config

public enum RaycastOAuthConfig {
    public static let clientID = "KqAdcGhNfBKiUpfjD3nU3VNgh1t0iMPoX2hYEkN9d4I"
    public static let authorizeURL = Self.url("https://www.raycast.com/oauth/authorize")
    public static let tokenURL = Self.url("https://www.raycast.com/oauth/token")
    public static let creditsURL = Self.url("https://backend.raycast.com/api/v1/ai/credits")
    public static let accessTokenSecretKey = "RAYCAST_OAUTH_ACCESS_TOKEN"
    /// Raycast access tokens last 30 days.
    public static let refreshMargin: TimeInterval = 24 * 60 * 60
    public static let credentialsPathEnvironmentKey = "CODEXBAR_RAYCAST_OAUTH_CREDENTIALS_PATH"
    public static let signInExpiredMessage =
        "Raycast sign-in expired. Sign in again in Settings → Providers → Raycast."
    public static let missingCredentialMessage =
        "Raycast is not signed in. Sign in with Raycast in Settings → Providers → Raycast, or use browser cookies."

    private static func url(_ string: String) -> URL {
        guard let url = URL(string: string) else {
            preconditionFailure("Invalid Raycast OAuth URL")
        }
        return url
    }
}

// MARK: - PKCE

public enum RaycastPKCE {
    public static func verifier() -> String {
        var generator = SystemRandomNumberGenerator()
        return self.verifier(using: &generator)
    }

    public static func verifier(using generator: inout some RandomNumberGenerator) -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: .min ... .max, using: &generator)
        }
        return Data(bytes).base64URLEncodedString()
    }

    public static func challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64URLEncodedString()
    }
}

// MARK: - Credentials

public struct RaycastOAuthCredentials: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date?
    public var scope: String?
    public var username: String?
    public var email: String?
    public var name: String?

    public init(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date?,
        scope: String?,
        username: String?,
        email: String?,
        name: String?)
    {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.username = username
        self.email = email
        self.name = name
    }

    public func needsRefresh(now: Date, margin: TimeInterval) -> Bool {
        guard let expiresAt = self.expiresAt else { return true }
        return expiresAt < now.addingTimeInterval(margin)
    }

    public var hasAccessToken: Bool {
        self.accessToken.trimmedNonEmpty != nil
    }

    public var displayIdentity: String? {
        self.username?.trimmedNonEmpty ?? self.email?.trimmedNonEmpty
    }
}

// MARK: - Store

public struct RaycastOAuthCredentialsStore: @unchecked Sendable {
    private static let fileLock = NSLock()
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Not `.iso8601`: it drops subseconds.
        return encoder
    }()

    public let fileURL: URL
    public let lockURL: URL
    private let fileManager: FileManager

    /// The lock is a sibling file because writes replace the credentials file by atomic rename.
    public init(
        fileURL: URL = RaycastOAuthCredentialsStore.defaultURL(),
        lockURL: URL? = nil,
        fileManager: FileManager = .default)
    {
        self.fileURL = fileURL
        self.lockURL = lockURL ?? fileURL.deletingPathExtension().appendingPathExtension("lock")
        self.fileManager = fileManager
    }

    public static func store(environment: [String: String]) -> RaycastOAuthCredentialsStore {
        guard let override = environment[RaycastOAuthConfig.credentialsPathEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !override.isEmpty
        else {
            return RaycastOAuthCredentialsStore()
        }
        let expanded = (override as NSString).expandingTildeInPath
        return RaycastOAuthCredentialsStore(fileURL: URL(fileURLWithPath: expanded))
    }

    public static func defaultDirectoryURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent(".codexbar", isDirectory: true)
            .appendingPathComponent("raycast", isDirectory: true)
    }

    public static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        self.defaultDirectoryURL(home: home).appendingPathComponent("oauth_creds.json")
    }

    public static func defaultLockURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        self.defaultURL(home: home).deletingPathExtension().appendingPathExtension("lock")
    }

    public func load() throws -> RaycastOAuthCredentials? {
        try Self.fileLock.withLock {
            guard self.fileManager.fileExists(atPath: self.fileURL.path) else { return nil }
            let data = try Data(contentsOf: self.fileURL)
            return try JSONDecoder().decode(RaycastOAuthCredentials.self, from: data)
        }
    }

    public func save(_ credentials: RaycastOAuthCredentials) throws {
        try Self.fileLock.withLock {
            let data = try Self.encoder.encode(credentials)
            try CredentialFileWriter.writePrivate(data, to: self.fileURL)
        }
    }

    /// The lock file stays: removing it would break a lock another process holds.
    public func deleteIfPresent() throws {
        try Self.fileLock.withLock {
            guard self.fileManager.fileExists(atPath: self.fileURL.path) else { return }
            try self.fileManager.removeItem(at: self.fileURL)
        }
    }

    /// Waits for an in-flight refresh instead of racing its save.
    public func lockedSave(_ credentials: RaycastOAuthCredentials) async throws {
        try await self.withRefreshLock {
            try self.save(credentials)
        }
    }

    /// Waits for an in-flight refresh, so a refresh can't recreate the file.
    public func lockedDeleteIfPresent() async throws {
        try await self.withRefreshLock {
            try self.deleteIfPresent()
        }
    }

    /// Cross-process flock held across `body`. Polls instead of blocking, so it's safe on the main actor. Not
    /// reentrant: don't call it again from `body`.
    public func withRefreshLock<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let descriptor = try PrivateLockFile.openDescriptor(at: self.lockURL, fileManager: self.fileManager)
        var locked = false
        defer {
            if locked {
                _ = flock(descriptor, LOCK_UN)
            }
            _ = close(descriptor)
        }
        while true {
            try Task.checkCancellation()
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                locked = true
                break
            }
            if errno == EINTR { continue }
            guard errno == EWOULDBLOCK || errno == EAGAIN else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try Task.checkCancellation()
        return try await body()
    }
}

// MARK: - Token client

public enum RaycastOAuthTokenError: Error, Equatable, LocalizedError, Sendable {
    case invalidGrant
    case http(status: Int)
    case decoding

    public var errorDescription: String? {
        switch self {
        case .invalidGrant:
            "Raycast rejected the sign-in grant."
        case let .http(status):
            "Raycast token endpoint returned HTTP \(status)."
        case .decoding:
            "Raycast token response could not be read."
        }
    }
}

public struct RaycastOAuthTokenClient: Sendable {
    private let transport: any ProviderHTTPTransport
    private let now: @Sendable () -> Date

    public init(
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        now: @escaping @Sendable () -> Date = { Date() })
    {
        self.transport = transport
        self.now = now
    }

    public func exchange(
        code: String,
        verifier: String,
        redirectURI: String) async throws -> RaycastOAuthCredentials
    {
        let data = try await self.post(fields: [
            ("grant_type", "authorization_code"),
            ("client_id", RaycastOAuthConfig.clientID),
            ("code_verifier", verifier),
            ("code", code),
            ("redirect_uri", redirectURI),
        ])
        return try self.credentials(from: data, fallbackRefreshToken: nil)
    }

    public func refresh(refreshToken: String) async throws -> RaycastOAuthCredentials {
        let data = try await self.post(fields: [
            ("grant_type", "refresh_token"),
            ("client_id", RaycastOAuthConfig.clientID),
            ("refresh_token", refreshToken),
        ])
        return try self.credentials(from: data, fallbackRefreshToken: refreshToken)
    }

    private func post(fields: [(String, String)]) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: RaycastOAuthConfig.tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormURLEncoding.body(fields)
        let (data, response) = try await self.transport.data(for: request)
        // No cancellation check here: a refresh response carries rotated tokens that must be saved.
        guard let http = response as? HTTPURLResponse else {
            throw RaycastOAuthTokenError.decoding
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 400 || http.statusCode == 401 || Self.isInvalidGrant(data) {
                throw RaycastOAuthTokenError.invalidGrant
            }
            throw RaycastOAuthTokenError.http(status: http.statusCode)
        }
        return data
    }

    private func credentials(from data: Data, fallbackRefreshToken: String?) throws -> RaycastOAuthCredentials {
        let payload: TokenPayload
        do {
            payload = try JSONDecoder().decode(TokenPayload.self, from: data)
        } catch {
            throw RaycastOAuthTokenError.decoding
        }
        guard let accessToken = payload.accessToken.trimmedNonEmpty else {
            throw RaycastOAuthTokenError.decoding
        }
        guard let refreshToken = payload.refreshToken?.trimmedNonEmpty ?? fallbackRefreshToken?.trimmedNonEmpty else {
            throw RaycastOAuthTokenError.decoding
        }
        return RaycastOAuthCredentials(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: self.expiry(payload: payload),
            scope: payload.scope?.trimmedNonEmpty,
            username: payload.data?.username?.trimmedNonEmpty,
            email: payload.data?.email?.trimmedNonEmpty,
            name: payload.data?.name?.trimmedNonEmpty)
    }

    private func expiry(payload: TokenPayload) -> Date? {
        if let raw = payload.expiresAt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let parsed = Self.parseISO8601(raw)
        {
            return parsed
        }
        if let createdAt = payload.createdAt, let expiresIn = payload.expiresIn {
            return Date(timeIntervalSince1970: createdAt + expiresIn)
        }
        if let expiresIn = payload.expiresIn {
            return self.now().addingTimeInterval(expiresIn)
        }
        return nil
    }

    private static func parseISO8601(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func isInvalidGrant(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (object["error"] as? String) == "invalid_grant"
    }
}

extension Data {
    fileprivate func base64URLEncodedString() -> String {
        self.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension RaycastOAuthTokenClient {
    fileprivate struct TokenPayload: Decodable {
        fileprivate struct Identity: Decodable {
            let username: String?
            let email: String?
            let name: String?
        }

        let accessToken: String
        let refreshToken: String?
        let scope: String?
        let expiresIn: Double?
        let expiresAt: String?
        let createdAt: Double?
        let data: Identity?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case scope
            case expiresIn = "expires_in"
            case expiresAt = "expires_at"
            case createdAt = "created_at"
            case data
        }
    }
}
