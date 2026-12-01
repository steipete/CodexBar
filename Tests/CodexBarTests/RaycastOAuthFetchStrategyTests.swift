import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct RaycastOAuthFetchStrategyTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let credits = #"""
    {
      "remaining_balance_credits": "125",
      "total_balance_credits": "500",
      "next_credits_at": "2026-10-18T00:00:00.000Z",
      "funding_subscription": {"tier": "pro"}
    }
    """#

    @Test
    func `a fresh access token fetches credits without refreshing`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let expiresAt = Self.now.addingTimeInterval(RaycastOAuthConfig.refreshMargin)
        try store.save(Self.credentials(access: "access-old", expiresAt: expiresAt))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            #expect(request.url?.path != "/oauth/token")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-old")
            return try Self.http(request, status: 200, body: Self.credits)
        })
        let result = try await strategy.fetch(self.context(source: .oauth))
        #expect(result.strategyID == "raycast.oauth")
        #expect(result.strategyKind == .oauth)
        #expect(result.sourceLabel == "oauth")
        #expect(result.usage.primary?.usedPercent == 75)
        #expect(result.usage.identity?.loginMethod == "Pro")
        #expect(recorder.paths == ["/api/v1/ai/credits"])
        #expect(try store.load()?.accessToken == "access-old")
    }

    @Test
    func `a near expiry token refreshes once and stores the rotated pair`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let expiresAt = Self.now.addingTimeInterval(RaycastOAuthConfig.refreshMargin - 1)
        try store.save(Self.credentials(access: "access-old", expiresAt: expiresAt))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            if request.url?.path == "/oauth/token" {
                return try Self.http(
                    request,
                    status: 200,
                    body: Self.tokenBody(access: "access-new", refresh: "refresh-new"))
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-new")
            return try Self.http(request, status: 200, body: Self.credits)
        })
        let result = try await strategy.fetch(self.context(source: .auto))
        #expect(result.usage.primary?.usedPercent == 75)
        #expect(recorder.paths == ["/oauth/token", "/api/v1/ai/credits"])
        let saved = try #require(try store.load())
        #expect(saved.accessToken == "access-new")
        #expect(saved.refreshToken == "refresh-new")
        #expect(saved.username == "ada")
        #expect(saved.scope == "read write")
        #expect(saved.expiresAt == Self.now.addingTimeInterval(2_592_000))
    }

    @Test
    func `a replaced access token retries once without refreshing`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "access-old", expiresAt: Self.freshExpiry))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            #expect(request.url?.path != "/oauth/token")
            let authorization = request.value(forHTTPHeaderField: "Authorization")
            if authorization == "Bearer access-old" {
                try store.save(Self.credentials(access: "access-peer", expiresAt: Self.freshExpiry))
                return try Self.http(request, status: 401, body: "", type: "text/html")
            }
            #expect(authorization == "Bearer access-peer")
            return try Self.http(request, status: 200, body: Self.credits)
        })
        let result = try await strategy.fetch(self.context(source: .oauth))
        #expect(result.usage.identity?.loginMethod == "Pro")
        #expect(recorder.paths == ["/api/v1/ai/credits", "/api/v1/ai/credits"])
        #expect(try store.load()?.accessToken == "access-peer")
    }

    @Test
    func `an unauthorized token forces one refresh and one retry`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "access-old", expiresAt: Self.freshExpiry))
        let recorder = Recorder()
        let credits = CreditsCounter()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            if request.url?.path == "/oauth/token" {
                return try Self.http(
                    request,
                    status: 200,
                    body: Self.tokenBody(access: "access-new", refresh: "refresh-new"))
            }
            let attempt = credits.next()
            if attempt == 1 {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-old")
                return try Self.http(request, status: 401, body: "", type: "text/html")
            }
            #expect(attempt == 2)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-new")
            return try Self.http(request, status: 200, body: Self.credits)
        })
        let result = try await strategy.fetch(self.context(source: .oauth))
        #expect(result.usage.primary?.usedPercent == 75)
        #expect(recorder.paths == ["/api/v1/ai/credits", "/oauth/token", "/api/v1/ai/credits"])
        #expect(try store.load()?.refreshToken == "refresh-new")
    }

    @Test
    func `invalid grant becomes sign-in expiry and falls back only in auto`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let expiresAt = Self.now.addingTimeInterval(-1)
        try store.save(Self.credentials(access: "access-old", expiresAt: expiresAt))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            #expect(request.url?.path == "/oauth/token")
            return try Self.http(request, status: 400, body: #"{"error":"invalid_grant"}"#)
        })
        let error = await Self.expectClassified(strategy: strategy, source: .auto)
        #expect(error.kind == .authenticationExpired)
        #expect(error.message == RaycastOAuthConfig.signInExpiredMessage)
        #expect(strategy.shouldFallback(on: error, context: self.context(source: .auto)))
        #expect(strategy.shouldFallback(on: error, context: self.context(source: .oauth)) == false)
        #expect(try store.load()?.accessToken == "access-old")
        #expect(recorder.paths == ["/oauth/token"])
    }

    @Test
    func `token server errors do not fall back or delete credentials`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let expiresAt = Self.now.addingTimeInterval(-1)
        try store.save(Self.credentials(access: "access-old", expiresAt: expiresAt))
        let strategy = self.strategy(store: store, transport: self.transport { request in
            #expect(request.url?.path == "/oauth/token")
            return try Self.http(request, status: 500, body: #"{"error":"server_error"}"#)
        })
        do {
            _ = try await strategy.fetch(self.context(source: .auto))
            Issue.record("Expected HTTP 500")
        } catch let error as RaycastOAuthTokenError {
            #expect(error == .http(status: 500))
            #expect(strategy.shouldFallback(on: error, context: self.context(source: .auto)) == false)
            #expect(strategy.shouldFallback(on: error, context: self.context(source: .oauth)) == false)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(try store.load()?.accessToken == "access-old")
    }

    @Test
    func `an empty refresh token is sign-in expiry`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let expiresAt = Self.now.addingTimeInterval(-1)
        try store.save(Self.credentials(access: "access-old", refresh: "  ", expiresAt: expiresAt))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            Issue.record("Unexpected request \(request.url?.path ?? "")")
            return try Self.http(request, status: 500, body: "")
        })
        let error = await Self.expectClassified(strategy: strategy, source: .auto)
        #expect(error.kind == .authenticationExpired)
        #expect(error.message == RaycastOAuthConfig.signInExpiredMessage)
        #expect(recorder.paths.isEmpty)
        #expect(try store.load()?.accessToken == "access-old")
    }

    @Test
    func `a failed proactive refresh keeps using a still valid token`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let expiresAt = Self.now.addingTimeInterval(RaycastOAuthConfig.refreshMargin - 1)
        try store.save(Self.credentials(access: "access-old", expiresAt: expiresAt))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            if request.url?.path == "/oauth/token" {
                return try Self.http(request, status: 503, body: "")
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-old")
            return try Self.http(request, status: 200, body: Self.credits)
        })
        let result = try await strategy.fetch(self.context(source: .oauth))
        #expect(result.usage.primary?.usedPercent == 75)
        #expect(recorder.paths == ["/oauth/token", "/api/v1/ai/credits"])
        #expect(try store.load()?.accessToken == "access-old")
    }

    @Test
    func `signing out during a fetch does not recreate the credentials file`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "access-old", expiresAt: Self.freshExpiry))
        let recorder = Recorder()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            #expect(request.url?.path != "/oauth/token")
            try store.deleteIfPresent()
            return try Self.http(request, status: 401, body: "", type: "text/html")
        })
        let error = await Self.expectClassified(strategy: strategy, source: .auto)
        #expect(error.kind == .missingCredential)
        #expect(strategy.shouldFallback(on: error, context: self.context(source: .auto)))
        #expect(recorder.paths == ["/api/v1/ai/credits"])
        #expect(try store.load() == nil)
    }

    @Test
    func `a sign out during the token call waits for the refresh and stays signed out`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "access-old", expiresAt: Self.now.addingTimeInterval(-1)))
        let other = RaycastOAuthCredentialsStore(fileURL: store.fileURL)
        let pending = PendingTask()
        let strategy = self.strategy(store: store, transport: self.transport { request in
            if request.url?.path == "/oauth/token" {
                pending.set(Task { try await other.lockedDeleteIfPresent() })
                try await Task.sleep(nanoseconds: 150_000_000)
                // The refresh still holds the lock, so the sign-out has not removed the file yet.
                #expect(try other.load()?.accessToken == "access-old")
                return try Self.http(
                    request,
                    status: 200,
                    body: Self.tokenBody(access: "access-new", refresh: "refresh-new"))
            }
            return try Self.http(request, status: 200, body: Self.credits)
        })
        _ = try await strategy.fetch(self.context(source: .oauth))
        try await pending.value()
        #expect(try store.load() == nil)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path) == false)
    }

    @Test
    func `a cancel during the token call still saves the rotated pair`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "access-old", expiresAt: Self.now.addingTimeInterval(-1)))
        let recorder = Recorder()
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let strategy = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            #expect(request.url?.path == "/oauth/token")
            signal.yield()
            // Cancellation-aware like URLSession: throws if the refresh task itself is cancelled.
            try await Task.sleep(nanoseconds: 150_000_000)
            return try Self.http(
                request,
                status: 200,
                body: Self.tokenBody(access: "access-new", refresh: "refresh-new"))
        })
        let context = self.context(source: .oauth)
        let fetch = Task { try await strategy.fetch(context) }
        for await _ in reached {
            break
        }
        fetch.cancel()
        do {
            _ = try await fetch.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(recorder.paths == ["/oauth/token"])
        let saved = try #require(try store.load())
        #expect(saved.accessToken == "access-new")
        #expect(saved.refreshToken == "refresh-new")
    }

    @Test
    func `a sign in during the token call keeps the new account`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "access-old", expiresAt: Self.now.addingTimeInterval(-1)))
        let other = RaycastOAuthCredentialsStore(fileURL: store.fileURL)
        let signedIn = RaycastOAuthCredentials(
            accessToken: "access-grace",
            refreshToken: "refresh-grace",
            expiresAt: Self.freshExpiry,
            scope: "read write",
            username: "grace",
            email: "grace@example.com",
            name: "Grace")
        let pending = PendingTask()
        let strategy = self.strategy(store: store, transport: self.transport { request in
            if request.url?.path == "/oauth/token" {
                pending.set(Task { try await other.lockedSave(signedIn) })
                try await Task.sleep(nanoseconds: 150_000_000)
                #expect(try other.load()?.accessToken == "access-old")
                return try Self.http(
                    request,
                    status: 200,
                    body: Self.tokenBody(access: "access-new", refresh: "refresh-new"))
            }
            return try Self.http(request, status: 200, body: Self.credits)
        })
        _ = try await strategy.fetch(self.context(source: .oauth))
        try await pending.value()
        #expect(try store.load() == signedIn)

        let recorder = Recorder()
        let next = self.strategy(store: store, transport: self.transport(recorder: recorder) { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-grace")
            return try Self.http(request, status: 200, body: Self.credits)
        })
        _ = try await next.fetch(self.context(source: .oauth))
        #expect(recorder.paths == ["/api/v1/ai/credits"])
        #expect(try store.load() == signedIn)
    }

    @Test
    func `missing credentials are unavailable only in auto and fall back only in auto`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let strategy = self.strategy(store: store, transport: self.transport { _ in
            Issue.record("Unexpected request")
            throw URLError(.badServerResponse)
        })
        let auto = self.context(source: .auto)
        #expect(await strategy.isAvailable(auto) == false)
        // An explicit source runs fetch, so the sign-in message surfaces.
        #expect(await strategy.isAvailable(self.context(source: .oauth)))
        let explicit = await Self.expectClassified(strategy: strategy, source: .oauth)
        #expect(explicit.kind == .missingCredential)
        #expect(explicit.message == RaycastOAuthConfig.missingCredentialMessage)
        let error = await Self.expectClassified(strategy: strategy, source: .auto)
        #expect(error.kind == .missingCredential)
        #expect(error.message == RaycastOAuthConfig.missingCredentialMessage)
        #expect(strategy.shouldFallback(on: error, context: auto))
        #expect(strategy.shouldFallback(on: error, context: self.context(source: .oauth)) == false)
    }

    @Test
    func `auto lists oauth ahead of the cookie script when no credentials exist`() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-missing-\(UUID().uuidString)")
            .appendingPathComponent("oauth_creds.json")
        let context = self.context(
            source: .auto,
            environment: [RaycastOAuthConfig.credentialsPathEnvironmentKey: missing.path])
        let strategies = await RaycastProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["raycast.oauth", "raycast.js"])
        #expect(strategies.map(\.kind) == [.oauth, .web])
        #expect(await strategies[0].isAvailable(context) == false)

        let oauthOnly = self.context(
            source: .oauth,
            environment: [RaycastOAuthConfig.credentialsPathEnvironmentKey: missing.path])
        let oauth = await RaycastProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(oauthOnly)
        #expect(oauth.map(\.id) == ["raycast.oauth"])

        let webOnly = self.context(source: .web)
        let web = await RaycastProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(webOnly)
        #expect(web.map(\.id) == ["raycast.js"])
        #expect(web.map(\.kind) == [.web])
    }

    @Test
    func `the credentials path override selects the default store`() async throws {
        let (store, root) = try Self.makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.save(Self.credentials(access: "from-env", expiresAt: Self.freshExpiry))
        let strategy = RaycastOAuthFetchStrategy(now: { Self.now })
        let present = self.context(
            source: .auto,
            environment: [RaycastOAuthConfig.credentialsPathEnvironmentKey: store.fileURL.path])
        #expect(await strategy.isAvailable(present))
        let missing = store.fileURL.deletingLastPathComponent().appendingPathComponent("absent.json")
        let absent = self.context(
            source: .auto,
            environment: [RaycastOAuthConfig.credentialsPathEnvironmentKey: missing.path])
        #expect(await strategy.isAvailable(absent) == false)

        let injected = RaycastOAuthFetchStrategy(store: store, now: { Self.now })
        #expect(await injected.isAvailable(absent))
    }

    private static var freshExpiry: Date {
        self.now.addingTimeInterval(RaycastOAuthConfig.refreshMargin + 3600)
    }

    private func strategy(
        store: RaycastOAuthCredentialsStore,
        transport: any ProviderHTTPTransport) -> RaycastOAuthFetchStrategy
    {
        RaycastOAuthFetchStrategy(store: store, transport: transport, now: { Self.now })
    }

    private func transport(
        recorder: Recorder = Recorder(),
        _ handler: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            recorder.append(request)
            return try await handler(request)
        }
    }

    private func context(
        source: ProviderSourceMode,
        environment: [String: String] = [:]) -> ProviderFetchContext
    {
        ProviderFetchContext(
            runtime: .cli,
            sourceMode: source,
            includeCredits: false,
            webTimeout: 22,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: nil,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: UnusedClaudeFetcher(),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent/raycast-oauth-fixture",
                fileExists: { _ in false },
                directoryContents: { _ in nil }))
    }

    private static func expectClassified(
        strategy: RaycastOAuthFetchStrategy,
        source: ProviderSourceMode) async -> ProviderFetchClassifiedError
    {
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: source,
            includeCredits: false,
            webTimeout: 22,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: UnusedClaudeFetcher(),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent/raycast-oauth-fixture",
                fileExists: { _ in false },
                directoryContents: { _ in nil }))
        do {
            _ = try await strategy.fetch(context)
            Issue.record("Expected classified failure")
            return ProviderFetchClassifiedError(kind: .apiFailure, message: "missing")
        } catch let error as ProviderFetchClassifiedError {
            return error
        } catch {
            Issue.record("Unexpected error: \(error)")
            return ProviderFetchClassifiedError(kind: .apiFailure, message: "unexpected")
        }
    }

    private static func credentials(
        access: String,
        refresh: String = "refresh-old",
        expiresAt: Date?) -> RaycastOAuthCredentials
    {
        RaycastOAuthCredentials(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: expiresAt,
            scope: "read write",
            username: "ada",
            email: "ada@example.com",
            name: "Ada")
    }

    private static func tokenBody(access: String, refresh: String) -> String {
        """
        {"access_token":"\(access)","refresh_token":"\(refresh)","token_type":"Bearer","expires_in":2592000}
        """
    }

    private static func http(
        _ request: URLRequest,
        status: Int,
        body: String,
        type: String = "application/json") throws -> (Data, URLResponse)
    {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": type]))
        return (Data(body.utf8), response)
    }

    private static func makeStore() throws -> (RaycastOAuthCredentialsStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-oauth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (RaycastOAuthCredentialsStore(fileURL: root.appendingPathComponent("oauth_creds.json")), root)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []

        func append(_ request: URLRequest) {
            self.lock.withLock { self.requests.append(request) }
        }

        var paths: [String] {
            self.lock.withLock { self.requests.compactMap(\.url?.path) }
        }
    }

    private final class PendingTask: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, any Error>?

        func set(_ task: Task<Void, any Error>) {
            self.lock.withLock { self.task = task }
        }

        func value() async throws {
            let task = self.lock.withLock { self.task }
            #expect(task != nil)
            try await task?.value
        }
    }

    private final class CreditsCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func next() -> Int {
            self.lock.withLock {
                self.count += 1
                return self.count
            }
        }
    }
}

private struct UnusedClaudeFetcher: ClaudeUsageFetching {
    func detectVersion() -> String? { nil }
    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
        throw CancellationError()
    }

    func debugRawProbe(model _: String) async -> String { "unused" }
}
