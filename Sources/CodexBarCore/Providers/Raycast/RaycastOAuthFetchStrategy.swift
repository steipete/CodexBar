import Foundation

struct RaycastOAuthFetchStrategy: ProviderFetchStrategy {
    let id = "raycast.oauth"
    let kind: ProviderFetchKind = .oauth

    private let storeOverride: RaycastOAuthCredentialsStore?
    private let tokenClient: RaycastOAuthTokenClient?
    private let transport: any ProviderHTTPTransport
    private let now: @Sendable () -> Date

    init(
        store: RaycastOAuthCredentialsStore? = nil,
        tokenClient: RaycastOAuthTokenClient? = nil,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        now: @escaping @Sendable () -> Date = { Date() })
    {
        self.storeOverride = store
        self.tokenClient = tokenClient
        self.transport = transport
        self.now = now
    }

    /// Always available for an explicit `.oauth` source, so a missing sign-in gets a clear message.
    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        if context.sourceMode == .oauth { return true }
        guard let credentials = try? self.store(for: context).load() else { return false }
        return credentials.hasAccessToken
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try Task.checkCancellation()
        let store = self.store(for: context)
        guard var current = try self.usableCredentials(in: store) else {
            throw ProviderFetchClassifiedError(
                kind: .missingCredential,
                message: RaycastOAuthConfig.missingCredentialMessage)
        }
        if current.needsRefresh(now: self.now(), margin: RaycastOAuthConfig.refreshMargin) {
            do {
                current = try await self.refresh(previous: current, force: false, store: store)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Best effort while the token still works; a later 401 retries it.
                guard let expiresAt = current.expiresAt, expiresAt > self.now() else { throw error }
            }
        }
        try Task.checkCancellation()
        return try await self.fetchCreditsOrRecover(current: current, context: context, store: store)
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto,
              let classified = error as? ProviderFetchClassifiedError
        else { return false }
        return classified.kind == .authenticationExpired || classified.kind == .missingCredential
    }

    private func store(for context: ProviderFetchContext) -> RaycastOAuthCredentialsStore {
        self.storeOverride ?? RaycastOAuthCredentialsStore.store(environment: context.env)
    }

    private func client() -> RaycastOAuthTokenClient {
        self.tokenClient ?? RaycastOAuthTokenClient(transport: self.transport, now: self.now)
    }

    private func usableCredentials(in store: RaycastOAuthCredentialsStore) throws -> RaycastOAuthCredentials? {
        guard let loaded = try store.load(), let accessToken = loaded.accessToken.trimmedNonEmpty else {
            return nil
        }
        var credentials = loaded
        credentials.accessToken = accessToken
        return credentials
    }

    private func fetchCreditsOrRecover(
        current: RaycastOAuthCredentials,
        context: ProviderFetchContext,
        store: RaycastOAuthCredentialsStore) async throws -> ProviderFetchResult
    {
        do {
            return try await self.fetchCredits(token: current.accessToken, context: context)
        } catch let error as ProviderFetchClassifiedError where error.kind == .authenticationExpired {
            try Task.checkCancellation()
            if let replacement = try self.replacementToken(in: store, replacing: current.accessToken) {
                return try await self.fetchCredits(token: replacement, context: context)
            }
            let refreshed = try await self.refresh(previous: current, force: true, store: store)
            try Task.checkCancellation()
            return try await self.fetchCredits(token: refreshed.accessToken, context: context)
        }
    }

    private func replacementToken(
        in store: RaycastOAuthCredentialsStore,
        replacing accessToken: String) throws -> String?
    {
        guard let latest = try store.load(),
              let token = latest.accessToken.trimmedNonEmpty,
              token != accessToken.trimmedNonEmpty
        else { return nil }
        return token
    }

    private func refresh(
        previous: RaycastOAuthCredentials,
        force: Bool,
        store: RaycastOAuthCredentialsStore) async throws -> RaycastOAuthCredentials
    {
        try await store.withRefreshLock {
            try Task.checkCancellation()
            guard let current = try store.load() else {
                // Signed out mid-fetch; refreshing would recreate the file.
                throw ProviderFetchClassifiedError(
                    kind: .missingCredential,
                    message: RaycastOAuthConfig.missingCredentialMessage)
            }
            if let stored = current.accessToken.trimmedNonEmpty, stored != previous.accessToken {
                var rotated = current
                rotated.accessToken = stored
                return rotated
            }
            if let stored = current.accessToken.trimmedNonEmpty,
               !force,
               !current.needsRefresh(now: self.now(), margin: RaycastOAuthConfig.refreshMargin)
            {
                var ready = current
                ready.accessToken = stored
                return ready
            }
            guard let refreshToken = current.refreshToken.trimmedNonEmpty else {
                throw ProviderFetchClassifiedError(
                    kind: .authenticationExpired,
                    message: RaycastOAuthConfig.signInExpiredMessage)
            }
            // Raycast revokes the old pair once it handles the request, so the request and save run in an
            // unstructured task that ignores cancellation. Callers see the cancellation after the save.
            return try await Task {
                let fresh: RaycastOAuthCredentials
                do {
                    fresh = try await self.client().refresh(refreshToken: refreshToken)
                } catch let error as RaycastOAuthTokenError where error == .invalidGrant {
                    throw ProviderFetchClassifiedError(
                        kind: .authenticationExpired,
                        message: RaycastOAuthConfig.signInExpiredMessage)
                }
                let merged = self.merging(fresh, previous: current)
                try store.save(merged)
                return merged
            }.value
        }
    }

    private func merging(
        _ fresh: RaycastOAuthCredentials,
        previous: RaycastOAuthCredentials) -> RaycastOAuthCredentials
    {
        RaycastOAuthCredentials(
            accessToken: fresh.accessToken,
            refreshToken: fresh.refreshToken,
            expiresAt: fresh.expiresAt ?? previous.expiresAt,
            scope: fresh.scope ?? previous.scope,
            username: fresh.username ?? previous.username,
            email: fresh.email ?? previous.email,
            name: fresh.name ?? previous.name)
    }

    private func fetchCredits(token: String, context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try Task.checkCancellation()
        let result = try await self.creditsStrategy(token: token, context: context).fetch(context)
        return self.makeResult(
            usage: result.usage,
            credits: result.credits,
            dashboard: result.dashboard,
            sourceLabel: "oauth",
            diagnostic: result.diagnostic)
    }

    private func creditsStrategy(token: String, context: ProviderFetchContext) -> ScriptFetchStrategy {
        let timeout = RaycastProviderDescriptor.spec.webSource?.timeout.resolve(context)
            ?? ProviderPluginRuntime.defaultTimeout
        return ScriptFetchStrategy(
            id: "raycast-oauth.js",
            provider: .raycast,
            bundledPlugin: "raycast-oauth",
            secretKey: RaycastOAuthConfig.accessTokenSecretKey,
            sourceLabel: "oauth",
            kind: .oauth,
            transport: self.transport,
            timeout: timeout,
            resolveValues: { context in
                ScriptFetchStrategy.Values(
                    settings: ["webTimeoutSeconds": String(context.webTimeout)],
                    secrets: [RaycastOAuthConfig.accessTokenSecretKey: token])
            },
            isEnabled: { _ in true })
    }
}
