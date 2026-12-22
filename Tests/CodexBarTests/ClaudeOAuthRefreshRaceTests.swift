import Foundation
import Security
import Testing
@testable import CodexBarCore

@Suite(.serialized, ClaudeOAuthDefaultsFixtures())
struct ClaudeOAuthRefreshRaceTests {
    private typealias Store = ClaudeOAuthCredentialsStore
    private typealias Cache = KeychainCacheStore
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let operations = Cache.OperationRecorder()

    private func environment(_ name: String) -> [String: String] {
        ["HOME": self.root.path, "CLAUDE_CONFIG_DIR": self.root.appendingPathComponent(name).path]
    }

    private func seed(_ name: String, replacement: String? = nil) {
        let profile = Store.credentialsProfileIdentifier(environment: self.environment(name))
        let token = replacement ?? name
        let access = replacement == nil ? name : "external"
        let expiry = Date(timeIntervalSinceNow: replacement == nil ? -3600 : 3600).timeIntervalSince1970 * 1000
        let data = Data("""
        {"claudeAiOauth":{"accessToken":"access-\(access)","refreshToken":"\(token)","expiresAt":\(expiry)}}
        """.utf8)
        Cache.store(
            key: Store.cacheKeyForTesting(profileIdentifier: profile),
            entry: Store.CacheEntry(data: data, storedAt: Date(), owner: .codexbar, profileIdentifier: profile))
    }

    private func load(_ name: String = "one") async throws -> String? {
        try await Store.withIsolatedMemoryCacheForTesting {
            try await Store.loadRecordWithAutoRefresh(
                environment: self.environment(name),
                allowKeychainPrompt: false,
                allowClaudeKeychainRepairWithoutPrompt: false).credentials.refreshToken
        }
    }

    private func withCache(_ operation: () async throws -> Void) async throws {
        try await Cache.withServiceOverrideForTesting(UUID().uuidString) {
            Cache.setTestStoreForTesting(true)
            defer { Cache.setTestStoreForTesting(false) }
            try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.onlyOnUserAction) {
                    try await Store.withMutableClaudeKeychainOverrideStoreForTesting(.init()) {
                        try await Store.withEnvironmentCredentialsURLForTesting {
                            let pending = Store.PendingCacheClearMemoryStore()
                            try await Store.withPendingCacheClearStoreOverrideForTesting(pending) {
                                self.seed("one")
                                try await Cache.withOperationRecorderForTesting(self.operations, operation: operation)
                            }
                        }
                    }
                }
            }
        }
    }

    private func response(_ request: URLRequest, status: Int = 200) throws -> (Data, URLResponse) {
        let fields = try FormBodyTestSupport.decode(#require(request.httpBody))
        let token = try #require(fields["refresh_token"])
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        let body = status == 200
            ? #"{"access_token":"new","refresh_token":"rotated-\#(token)","expires_in":3600}"#
            : #"{"error":"invalid_grant"}"#
        return (Data(body.utf8), response)
    }

    private func wait(until ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await !ready() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private actor Requests {
        var count = 0

        func begin() -> Int {
            self.count += 1
            return self.count
        }
    }

    @Test(arguments: [200, 400])
    func `overlapping responses cannot double write or erase the rotation`(secondStatus: Int) async throws {
        try await self.withCache {
            let requests = Requests()
            let transport = ProviderHTTPTransportStub { request in
                if await requests.begin() == 1 {
                    try await self.wait { self.operations.operations.count >= 2 }
                    return try self.response(request)
                }
                try await self.wait { self.operations.operations.contains(.store) }
                return try self.response(request, status: secondStatus)
            }
            try await Store.$refreshTransport.withValue(transport) {
                let first = Task { try await self.load() }
                try await self.wait { await transport.requests().count == 1 }
                let second = Task { try await self.load() }
                let results = await [first.result, second.result]
                for result in results {
                    #expect((try? result.get()) == "rotated-one")
                }
                #expect(await transport.requests().count == 1)
                #expect(self.operations.operations == [.load, .load, .store])
                #expect(try await self.load() == "rotated-one")
                #expect(await transport.requests().count == 1)
            }
        }
    }

    @Test
    func `cancelling the initiating waiter leaves the shared refresh running`() async throws {
        try await self.withCache {
            let transport = ProviderHTTPTransportStub { request in
                try await self.wait { self.operations.operations.count == 2 }
                return try self.response(request)
            }
            try await Store.$refreshTransport.withValue(transport) {
                let first = Task { try await self.load() }
                try await self.wait { await transport.requests().count == 1 }
                first.cancel()
                #expect(try await self.load() == "rotated-one")
                await #expect(throws: CancellationError.self) { try await first.value }
                #expect(await transport.requests().count == 1)
                #expect(self.operations.operations == [.load, .load, .store])
            }
        }
    }

    @Test
    func `a shared failure reaches both callers and allows another attempt`() async throws {
        try await self.withCache {
            let transport = ProviderHTTPTransportStub { request in
                try await self.wait { self.operations.operations.count >= 2 }
                return try self.response(request, status: self.operations.operations.count == 2 ? 500 : 200)
            }
            try await Store.$refreshTransport.withValue(transport) {
                let first = Task { try await self.load() }
                let second = Task { try await self.load() }
                for result in await [first.result, second.result] {
                    guard case let .failure(error) = result,
                          case ClaudeOAuthCredentialsError.refreshFailed("HTTP 500") = error
                    else {
                        Issue.record("Expected shared HTTP 500")
                        continue
                    }
                }
                #expect(await transport.requests().count == 1)
                let retry = try await self.load()
                #expect(retry == "rotated-one")
                #expect(await transport.requests().count == 2)
            }
        }
    }

    @Test
    func `two profiles can exchange tokens concurrently`() async throws {
        try await self.withCache {
            self.seed("two")
            let requests = Requests()
            let transport = ProviderHTTPTransportStub { request in
                _ = await requests.begin()
                try await self.wait { await requests.count == 2 }
                return try self.response(request)
            }
            try await Store.$refreshTransport.withValue(transport) {
                let first = Task { try await self.load() }
                let second = Task { try await self.load("two") }
                let results = try await [first.value, second.value]
                #expect(results == ["rotated-one", "rotated-two"])
            }
        }
    }

    @Test(arguments: ["external", "one"])
    func `late invalid grant uses a rotation saved by another process`(replacement: String) async throws {
        try await self.withCache {
            let transport = ProviderHTTPTransportStub { request in
                self.seed("one", replacement: replacement)
                return try self.response(request, status: 400)
            }
            try await Store.$refreshTransport.withValue(transport) {
                let recovered = try await self.load()
                let restarted = try await self.load()
                #expect(recovered == replacement)
                #expect(restarted == replacement)
                #expect(await transport.requests().count == 1)
                #expect(!self.operations.operations.contains(.clear))
                #expect(ClaudeOAuthRefreshFailureGate.currentBlockStatus(environment: self.environment("one")) == nil)
            }
        }
    }

    @Test
    func `invalid grant still invalidates the rejected credential`() async throws {
        try await self.withCache {
            let transport = ProviderHTTPTransportStub { try self.response($0, status: 400) }
            await Store.$refreshTransport.withValue(transport) {
                await #expect(throws: ClaudeOAuthCredentialsError.self) { try await self.load() }
                #expect(self.operations.operations.contains(.clear))
                #expect(ClaudeOAuthRefreshFailureGate.currentBlockStatus(environment: self.environment("one")) != nil)
            }
        }
    }

    @Test
    func `invalid grant retires a rotation retained only in memory`() async throws {
        try await self.withCache {
            let memory = Store.MemoryCacheStore()
            let environment = self.environment("one")
            let profile = Store.credentialsProfileIdentifier(environment: environment)
            let transport = ProviderHTTPTransportStub { request in
                let fields = try FormBodyTestSupport.decode(#require(request.httpBody))
                return try self.response(request, status: fields["refresh_token"] == "one" ? 200 : 400)
            }
            try await Store.$taskMemoryCacheStoreOverride.withValue(memory) {
                try await Store.$refreshTransport.withValue(transport) {
                    try await Cache.withStoreFailureStatusOverrideForTesting(errSecInteractionNotAllowed) {
                        _ = try await Store.loadRecordWithAutoRefresh(
                            environment: environment,
                            allowKeychainPrompt: false,
                            allowClaudeKeychainRepairWithoutPrompt: false)
                    }
                    let token = try #require(memory.record?.credentials.refreshToken)
                    #expect(token == "rotated-one")
                    #expect(memory.rejectedWrite != nil)
                    await Store.withCredentialsURLOverrideForTesting(self.root.appendingPathComponent("missing")) {
                        await Store.withCredentialsProfileIdentifierOverrideAsyncForTesting(profile) {
                            _ = await #expect(throws: ClaudeOAuthCredentialsError.self) {
                                try await Store.refreshAccessToken(
                                    refreshToken: token, existingScopes: [], existingRateLimitTier: nil)
                            }
                        }
                    }
                    #expect(await transport.requests().count == 2)
                    #expect(memory.record == nil)
                    #expect(memory.rejectedWrite == nil)
                    #expect(ClaudeOAuthRefreshFailureGate.currentBlockStatus(environment: environment) != nil)
                    #expect(!self.operations.operations.contains(.clear))
                }
            }
        }
    }

    @Test(arguments: ["one", "other", nil])
    func `each caller handles a shared invalid grant using its own credential observation`(
        replacement: String?) async throws
    {
        try await self.withCache {
            let profile = Store.credentialsProfileIdentifier(environment: self.environment("one"))
            let transport = ProviderHTTPTransportStub { request in
                try await self.wait { self.operations.operations.contains(.load) }
                if let replacement { self.seed("one", replacement: replacement) }
                return try self.response(request, status: 400)
            }
            try await Store.withCredentialsURLOverrideForTesting(self.root.appendingPathComponent("missing")) {
                try await Store.withCredentialsProfileIdentifierOverrideAsyncForTesting(profile) {
                    let memory = Store.MemoryCacheStore()
                    memory.profileIdentifier = profile
                    memory.record = ClaudeOAuthCredentialRecord(
                        credentials: .init(
                            accessToken: "access-external",
                            refreshToken: "unrelated",
                            expiresAt: nil,
                            scopes: [],
                            rateLimitTier: nil),
                        owner: .codexbar,
                        source: .memoryCache)
                    try await Store.$taskMemoryCacheStoreOverride.withValue(memory) {
                        try await Store.$refreshTransport.withValue(transport) {
                            let raw = Task {
                                try await Store.refreshAccessToken(
                                    refreshToken: "one", existingScopes: [], existingRateLimitTier: nil)
                            }
                            try await self.wait { await transport.requests().count == 1 }
                            if let replacement {
                                let observed = try await self.load()
                                #expect(observed == replacement)
                            } else {
                                await #expect(throws: ClaudeOAuthCredentialsError.self) { try await self.load() }
                                #expect(ClaudeOAuthRefreshFailureGate.currentBlockStatus(
                                    environment: self.environment("one")) != nil)
                            }
                            #expect(await transport.requests().count == 1)
                            do {
                                let result = try await raw.value
                                #expect(replacement == "one")
                                #expect(result.accessToken == "access-external")
                            } catch let ClaudeOAuthCredentialsError.refreshFailed(message) {
                                #expect(replacement != "one")
                                #expect(message.contains("invalid_grant"))
                            }
                            #expect(self.operations.operations.contains(.clear) == (replacement == nil))
                        }
                    }
                }
            }
        }
    }

    @Test
    func `an unavailable lock cannot queue deletion of an unverified rotation`() async throws {
        let domain = UUID().uuidString
        let lock = self.root.appendingPathComponent("cache.lock")
        let pending = ClaudeOAuthPendingCacheClearUserDefaultsStore(domain: domain, key: "pending", lockURL: lock)
        defer {
            UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: self.root)
        }
        try await self.withCache {
            let transport = ProviderHTTPTransportStub { request in
                self.seed("one", replacement: "external")
                try FileManager.default.removeItem(at: lock)
                try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
                return try self.response(request, status: 400)
            }
            try await Store.withPendingCacheClearStoreOverrideForTesting(pending) {
                try await Store.$refreshTransport.withValue(transport) {
                    await #expect(throws: ClaudeOAuthCredentialsError.self) { try await self.load() }
                    try FileManager.default.removeItem(at: lock)
                    #expect(!pending.isPending)
                    let restarted = try await self.load()
                    #expect(restarted == "external")
                }
            }
        }
    }
}
