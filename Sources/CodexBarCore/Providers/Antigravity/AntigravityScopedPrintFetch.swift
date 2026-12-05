import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - agy file token storage payload

/// JSON payload of the `fileTokenStorage` fallback file that `agy` maintains at
/// `<home>/.gemini/antigravity-cli/antigravity-oauth-token`. `agy`'s composite token
/// storage reads this file whenever the OS keyring is unavailable, so a staged `HOME`
/// scopes the account without touching the user's Keychain item.
struct AntigravityAgyFileTokenPayload: Codable, Equatable, Sendable {
    struct Token: Codable, Equatable, Sendable {
        let accessToken: String
        let tokenType: String
        let refreshToken: String
        let expiry: String

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case tokenType = "token_type"
            case refreshToken = "refresh_token"
            case expiry
        }
    }

    let token: Token
    let authMethod: String
    let idToken: String?

    enum CodingKeys: String, CodingKey {
        case token
        case authMethod = "auth_method"
        case idToken = "id_token"
    }
}

extension AntigravityAgyFileTokenPayload {
    init?(credentials: AntigravityOAuthCredentials) {
        guard let accessToken = credentials.accessToken?.trimmedNonEmpty,
              let refreshToken = credentials.refreshToken?.trimmedNonEmpty,
              let expiryDate = credentials.expiryDate
        else {
            return nil
        }

        self.init(
            token: .init(
                accessToken: accessToken,
                tokenType: "Bearer",
                refreshToken: refreshToken,
                expiry: expiryDate.ISO8601Format()),
            authMethod: "consumer",
            idToken: credentials.idToken)
    }
}

// MARK: - Scoped staging

enum AntigravityScopedStagingError: LocalizedError, Sendable, Equatable {
    case credentialsMissingRequiredFields
    case identityUnverifiable

    var errorDescription: String? {
        switch self {
        case .credentialsMissingRequiredFields:
            "Antigravity account credentials lack required token or expiry fields."
        case .identityUnverifiable:
            "Antigravity scoped credentials could not be verified against the selected account."
        }
    }
}

/// Stages the selected account's credentials into a fresh private `HOME` for a
/// single `agy` print invocation. The directory is deleted by the caller's `defer`,
/// so no account lifecycle tracking, locking, or persistent credential copies exist.
enum AntigravityScopedAgyStaging {
    /// Provider-specific by design: agy's file token storage path is a fixed external contract.
    static let tokenRelativePath = ".gemini/antigravity-cli/antigravity-oauth-token"

    /// Allowlist environment for the scoped child. Nothing else is inherited:
    /// injected credentials, other providers' tokens, and ambient tool settings
    /// cannot leak into the `agy` process. A non-empty `SSH_TTY` makes `agy`
    /// select file-based token storage outright, so it never consults the OS keyring.
    static func childEnvironment(
        from environment: [String: String],
        home: URL) -> [String: String]
    {
        var child: [String: String] = [:]
        for key in [
            "PATH",
            "TMPDIR",
            "LANG",
            "LC_ALL",
            "HTTP_PROXY",
            "HTTPS_PROXY",
            "ALL_PROXY",
            "NO_PROXY",
            "http_proxy",
            "https_proxy",
            "all_proxy",
            "no_proxy",
        ] {
            if let value = environment[key]?.trimmedNonEmpty {
                child[key] = value
            }
        }
        child["HOME"] = home.path
        child["PWD"] = home.path
        child["SSH_TTY"] = "codexbar-scoped"
        return AntigravityCLIHTTPSFetchStrategy.childEnvironment(child)
    }

    /// ID tokens are optional: CodexBar's OAuth scopes do not request `openid`.
    /// The post-run userinfo check, rather than this claim, proves the effective account.
    static func stage(
        credentials: AntigravityOAuthCredentials,
        expectedAccountEmail: String,
        fileManager: FileManager = .default) throws -> (stagingRoot: URL, home: URL)
    {
        guard let payload = AntigravityAgyFileTokenPayload(credentials: credentials) else {
            throw AntigravityScopedStagingError.credentialsMissingRequiredFields
        }
        try Self.validateClaim(credentials.idToken, expectedAccountEmail: expectedAccountEmail)
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("codexbar-agy-scoped-" + UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let tokenURL = root.appendingPathComponent(Self.tokenRelativePath)
            try fileManager.createDirectory(
                at: tokenURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try CredentialFileWriter.writePrivate(JSONEncoder().encode(payload), to: tokenURL)
            return (root, root)
        } catch {
            try? fileManager.removeItem(at: root)
            throw error
        }
    }

    static func validateClaim(_ idToken: String?, expectedAccountEmail: String) throws {
        if let email = self.normalizedEmail(AntigravityOAuthCredentials.email(fromIDToken: idToken)),
           email != self.normalizedEmail(expectedAccountEmail)
        {
            throw AntigravityScopedStagingError.identityUnverifiable
        }
    }

    static func normalizedEmail(_ email: String?) -> String? {
        email?.trimmedNonEmpty?.lowercased()
    }

    /// Reads the staged token file as `agy` left it after a run. `agy` rewrites
    /// this file when it refreshes an expired grant, so the payload may carry a
    /// newer access token, refresh token, expiry, and `id_token` than what was
    /// staged.
    static func stagedTokenPayload(
        home: URL,
        fileManager: FileManager = .default) -> AntigravityAgyFileTokenPayload?
    {
        let tokenURL = home.appendingPathComponent(Self.tokenRelativePath)
        guard let data = fileManager.contents(atPath: tokenURL.path) else { return nil }
        return try? JSONDecoder().decode(AntigravityAgyFileTokenPayload.self, from: data)
    }

    /// Returns the saved-account form of the staged payload when `agy` changed
    /// it (typically a token refresh), or nil when the file is unchanged. The
    /// caller must only persist the result after the effective account has been
    /// verified — the payload alone does not prove which account it belongs to.
    static func refreshedCredentials(
        payload: AntigravityAgyFileTokenPayload,
        original: AntigravityOAuthCredentials) -> AntigravityOAuthCredentials?
    {
        guard let originalPayload = AntigravityAgyFileTokenPayload(credentials: original),
              payload != originalPayload
        else {
            return nil
        }
        var updated = original
        if let accessToken = payload.token.accessToken.trimmedNonEmpty {
            updated.accessToken = accessToken
        }
        if let refreshToken = payload.token.refreshToken.trimmedNonEmpty {
            updated.refreshToken = refreshToken
        }
        if let expiry = ISO8601DateParser.parse(payload.token.expiry) {
            updated.expiryDateMilliseconds = expiry.timeIntervalSince1970 * 1000
        }
        if let idToken = payload.idToken?.trimmedNonEmpty {
            updated.idToken = idToken
        }
        return updated
    }

    private static let fullBudgetIdentitySession = Self.makeIdentitySession(timeout: 15)

    static func identitySession(timeout: TimeInterval) -> URLSession {
        // Shorter budgets need their own resource deadline.
        timeout == 15 ? self.fullBudgetIdentitySession : self.makeIdentitySession(timeout: timeout)
    }

    private static func makeIdentitySession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return ProviderHTTPClient.redirectGuardedSession(configuration: configuration)
    }

    /// Resolve Google ownership using the same bearer as the quota request.
    static func effectiveAccount(
        accessToken: String,
        timeout: TimeInterval,
        dataLoader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))?) async throws -> GoogleAccount?
    {
        guard let accessToken = accessToken.trimmedNonEmpty else { return nil }
        var request = URLRequest(url: AntigravityOAuthConfig.userInfoURL)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = min(timeout, 15)
        let session = Self.identitySession(timeout: request.timeoutInterval)
        defer {
            if request.timeoutInterval != 15 { session.invalidateAndCancel() }
        }
        do {
            try Task.checkCancellation()
            let (data, response) = try await (dataLoader ?? { try await session.data(for: $0) })(request)
            try Task.checkCancellation()
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                throw AntigravityStatusProbeError.authenticationRequired
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(GoogleAccount.self, from: data)
        } catch AntigravityStatusProbeError.authenticationRequired {
            throw AntigravityStatusProbeError.authenticationRequired
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            return nil
        }
    }

    struct GoogleAccount: Decodable {
        let id: String?
        let email: String?
        let emailVerified: Bool?

        private enum CodingKeys: String, CodingKey {
            case id, email
            case emailVerified = "verified_email"
        }

        var verifiedEmail: String? {
            self.emailVerified == false ? nil : AntigravityScopedAgyStaging.normalizedEmail(self.email)
        }

        func identify(_ usage: UsageSnapshot) -> UsageSnapshot {
            usage.withIdentity(ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: self.verifiedEmail ?? usage.identity?.accountEmail,
                accountOrganization: nil,
                loginMethod: usage.identity?.loginMethod,
                widgetAccountOwnerID: self.verifiedEmail == nil ? nil : self.id?.trimmedNonEmpty))
        }
    }
}

// MARK: - Scoped print fetch

#if os(macOS)
extension AntigravityCLIHTTPSFetchStrategy {
    private static let scopedPrintLog = CodexBarLog.logger(LogCategories.provider(.antigravity))

    /// A private file-token session selects the account; userinfo proves its identity before publication or writeback.
    func fetchScopedPrintUsage(
        binary: String,
        environment: [String: String],
        timeout: TimeInterval = 90,
        versionResolver: AgyVersionResolver = AgyVersionResolver(),
        dataLoader: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil,
        credentialsUpdateHandler: (@Sendable (AntigravityOAuthCredentials) async throws -> Void)? = nil)
        async throws
        -> ProviderFetchResult
    {
        try Task.checkCancellation()
        guard let value = environment[AntigravityOAuthCredentialsStore.environmentCredentialsKey],
              let credentials = AntigravityOAuthCredentialsStore.credentials(fromTokenAccountValue: value),
              let expectedAccountEmail = credentials.resolvedAccountEmail
        else {
            throw AntigravityScopedStagingError.credentialsMissingRequiredFields
        }

        let staged = try AntigravityScopedAgyStaging.stage(
            credentials: credentials,
            expectedAccountEmail: expectedAccountEmail)
        defer { try? FileManager.default.removeItem(at: staged.stagingRoot) }
        let scopedEnvironment = AntigravityScopedAgyStaging.childEnvironment(
            from: environment, home: staged.home)

        let parsed = try await Self.runPrintUsage(
            binary: binary,
            environment: scopedEnvironment,
            directory: staged.home,
            timeout: timeout,
            versionResolver: versionResolver)
        if let reportedEmail = AntigravityScopedAgyStaging.normalizedEmail(parsed.accountEmail),
           reportedEmail != AntigravityScopedAgyStaging.normalizedEmail(expectedAccountEmail)
        {
            Self.scopedPrintLog.info(
                "Scoped agy usage report rejected: report identity does not match the selected account")
            throw AntigravityStatusProbeError.accountMismatch(
                expected: expectedAccountEmail, found: parsed.accountEmail)
        }
        guard let payload = AntigravityScopedAgyStaging.stagedTokenPayload(home: staged.home) else {
            throw AntigravityScopedStagingError.identityUnverifiable
        }
        try AntigravityScopedAgyStaging.validateClaim(payload.idToken, expectedAccountEmail: expectedAccountEmail)
        let effectiveAccount = try await AntigravityScopedAgyStaging.effectiveAccount(
            accessToken: payload.token.accessToken,
            timeout: timeout,
            dataLoader: dataLoader)
        guard let effectiveAccount, let effectiveEmail = effectiveAccount.verifiedEmail else {
            Self.scopedPrintLog.info(
                "Scoped agy usage report rejected: CLI effective account could not be verified")
            throw AntigravityScopedStagingError.identityUnverifiable
        }
        guard effectiveEmail == AntigravityScopedAgyStaging.normalizedEmail(expectedAccountEmail) else {
            Self.scopedPrintLog.info(
                "Scoped agy usage report rejected: CLI effective account does not match the selected account")
            throw AntigravityStatusProbeError.accountMismatch(
                expected: expectedAccountEmail, found: effectiveEmail)
        }
        // `agy` may have refreshed the staged grant in place; persist the verified
        // refreshed credential so the next run does not start from the expired token.
        if let credentialsUpdateHandler,
           let refreshed = AntigravityScopedAgyStaging.refreshedCredentials(
               payload: payload, original: credentials)
        {
            do {
                try await credentialsUpdateHandler(refreshed)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                Self.scopedPrintLog.warning("Scoped agy usage: could not persist refreshed credentials")
            }
        }
        try Task.checkCancellation()
        let snapshot = parsed.withIdentity(from: AntigravityStatusSnapshot(
            modelQuotas: [], accountEmail: expectedAccountEmail, accountPlan: nil, source: parsed.source))
        return try self.makeResult(
            usage: effectiveAccount.identify(snapshot.toUsageSnapshot()),
            sourceLabel: Self.sourceLabel)
    }
}
#endif
