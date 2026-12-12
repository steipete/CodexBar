import Foundation
import Testing
@testable import CodexBarCore

private func antigravityBlockingSleep(_ interval: TimeInterval) {
    Thread.sleep(forTimeInterval: interval)
}

private final class AntigravityCLICounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        self.lock.lock()
        self.count += 1
        let value = self.count
        self.lock.unlock()
        return value
    }

    var value: Int {
        self.lock.lock()
        let value = self.count
        self.lock.unlock()
        return value
    }
}

private final class AntigravityCLIPortRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var ports: [[Int]] = []

    func append(_ value: [Int]) {
        self.lock.lock()
        self.ports.append(value)
        self.lock.unlock()
    }

    func snapshot() -> [[Int]] {
        self.lock.lock()
        let value = self.ports
        self.lock.unlock()
        return value
    }
}

private final class AntigravityCLITimeoutRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var timeouts: [TimeInterval] = []

    func append(_ value: TimeInterval) {
        self.lock.lock()
        self.timeouts.append(value)
        self.lock.unlock()
    }

    func snapshot() -> [TimeInterval] {
        self.lock.lock()
        let value = self.timeouts
        self.lock.unlock()
        return value
    }
}

private final class AntigravityCLITestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(date: Date) {
        self.date = date
    }

    func now() -> Date {
        self.lock.lock()
        let value = self.date
        self.date = self.date.addingTimeInterval(1)
        self.lock.unlock()
        return value
    }
}

private final class AntigravityCLIOutputSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Data]

    init(_ values: [Data]) {
        self.values = values
    }

    func next() -> Data {
        self.lock.lock()
        let value = self.values.isEmpty ? Data() : self.values.removeFirst()
        self.lock.unlock()
        return value
    }
}

struct AntigravityCLIHTTPSFetchStrategyTests {
    @Test
    func `local strategy falls back to cli HTTPS in cli source mode`() {
        let strategy = AntigravityStatusFetchStrategy()
        let context = self.makeFetchContext(sourceMode: .cli)

        #expect(strategy.shouldFallback(on: AntigravityStatusProbeError.notRunning, context: context))
    }

    @Test
    func `local strategy falls back to cli HTTPS in auto source mode`() {
        let strategy = AntigravityStatusFetchStrategy()
        let context = self.makeFetchContext(sourceMode: .auto)

        #expect(strategy.shouldFallback(on: AntigravityStatusProbeError.notRunning, context: context))
    }

    @Test
    func `local strategy does not fallback for unrelated source modes`() {
        let strategy = AntigravityStatusFetchStrategy()

        #expect(!strategy.shouldFallback(
            on: AntigravityStatusProbeError.notRunning,
            context: self.makeFetchContext(sourceMode: .oauth)))
        #expect(!strategy.shouldFallback(
            on: AntigravityStatusProbeError.notRunning,
            context: self.makeFetchContext(sourceMode: .web)))
        #expect(!strategy.shouldFallback(
            on: AntigravityStatusProbeError.notRunning,
            context: self.makeFetchContext(sourceMode: .api)))
    }

    @Test
    func `strategy pipeline includes cli HTTPS fallback in cli and auto modes`() async {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .antigravity)

        let cliStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(sourceMode: .cli))
        #expect(cliStrategies.map(\.id) == [
            "antigravity.app-local",
            "antigravity.cli-https",
            "antigravity.ide-local",
            "antigravity.offline",
        ])

        let autoStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(sourceMode: .auto))
        #expect(autoStrategies.map(\.id) == [
            "antigravity.app-local",
            "antigravity.cli-https",
            "antigravity.ide-local",
            "antigravity.offline",
        ])
    }

    @Test
    func `strategy pipeline keeps source mode authoritative with selected token account`() async {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .antigravity)

        let accountID = UUID()
        let autoStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(sourceMode: .auto, selectedTokenAccountID: accountID))
        let cliStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(sourceMode: .cli, selectedTokenAccountID: accountID))
        let oauthStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(sourceMode: .oauth, selectedTokenAccountID: accountID))

        #expect(autoStrategies.map(\.id) == [
            "antigravity.app-local",
            "antigravity.cli-https",
            "antigravity.ide-local",
            "antigravity.oauth",
            "antigravity.offline",
        ])
        #expect(cliStrategies.map(\.id) == [
            "antigravity.app-local",
            "antigravity.cli-https",
            "antigravity.ide-local",
            "antigravity.offline",
        ])
        #expect(oauthStrategies.map(\.id) == ["antigravity.oauth"])
    }

    @Test
    func `auto strategy pipeline includes oauth when credentials are injected`() async {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .antigravity)

        let autoStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(
                sourceMode: .auto,
                env: self.accountEnv(email: "selected@example.com")))

        #expect(autoStrategies.map(\.id) == [
            "antigravity.app-local",
            "antigravity.cli-https",
            "antigravity.ide-local",
            "antigravity.oauth",
            "antigravity.offline",
        ])
    }

    @Test
    func `auto strategy pipeline preserves oauth fallback for shared credentials file`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-shared-auto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AntigravityOAuthCredentialsStore(
            fileURL: AntigravityOAuthCredentialsStore.defaultURL(home: root))
        try store.save(AntigravityOAuthCredentials(
            accessToken: "access",
            refreshToken: "refresh",
            expiryDate: Date().addingTimeInterval(3600),
            email: "legacy@example.com"))

        let descriptor = ProviderDescriptorRegistry.descriptor(for: .antigravity)
        let autoStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            self.makeFetchContext(sourceMode: .auto, env: ["HOME": root.path]))

        #expect(autoStrategies.map(\.id) == [
            "antigravity.app-local",
            "antigravity.cli-https",
            "antigravity.ide-local",
            "antigravity.oauth",
            "antigravity.offline",
        ])
    }

    // MARK: - Selected-account guard

    @Test
    func `account guard ignores fetches without a selected account`() throws {
        let usage = self.makeUsage(accountEmail: "ambient@example.com")
        let context = self.makeFetchContext(
            sourceMode: .auto,
            env: self.accountEnv(email: "selected@example.com"))

        try AntigravitySelectedAccountGuard.validate(usage, context: context)
    }

    @Test
    func `account guard accepts matching ambient snapshot in auto mode`() throws {
        let usage = self.makeUsage(accountEmail: "Selected@Example.com")
        let context = self.makeFetchContext(
            sourceMode: .auto,
            selectedTokenAccountID: UUID(),
            env: self.accountEnv(email: "selected@example.com"))

        try AntigravitySelectedAccountGuard.validate(usage, context: context)
    }

    @Test
    func `account guard rejects mismatched ambient snapshot in auto mode`() {
        let usage = self.makeUsage(accountEmail: "ambient@example.com")
        let context = self.makeFetchContext(
            sourceMode: .auto,
            selectedTokenAccountID: UUID(),
            env: self.accountEnv(email: "selected@example.com"))

        #expect(throws: AntigravityStatusProbeError.accountMismatch(
            expected: "selected@example.com",
            found: "ambient@example.com"))
        {
            try AntigravitySelectedAccountGuard.validate(usage, context: context)
        }
    }

    @Test
    func `account guard rejects snapshot without an identity email`() {
        let usage = self.makeUsage(accountEmail: nil)
        let context = self.makeFetchContext(
            sourceMode: .auto,
            selectedTokenAccountID: UUID(),
            env: self.accountEnv(email: "selected@example.com"))

        #expect(throws: AntigravityStatusProbeError.accountMismatch(
            expected: "selected@example.com",
            found: nil))
        {
            try AntigravitySelectedAccountGuard.validate(usage, context: context)
        }
    }

    @Test
    func `account guard rejects when selected account email cannot be resolved`() {
        let usage = self.makeUsage(accountEmail: "ambient@example.com")
        let context = self.makeFetchContext(
            sourceMode: .auto,
            selectedTokenAccountID: UUID())

        #expect(throws: AntigravityStatusProbeError.accountMismatch(
            expected: nil,
            found: "ambient@example.com"))
        {
            try AntigravitySelectedAccountGuard.validate(usage, context: context)
        }
    }

    @Test
    func `account guard leaves explicit cli source mode authoritative`() throws {
        let usage = self.makeUsage(accountEmail: "ambient@example.com")
        let context = self.makeFetchContext(
            sourceMode: .cli,
            selectedTokenAccountID: UUID(),
            env: self.accountEnv(email: "selected@example.com"))

        try AntigravitySelectedAccountGuard.validate(usage, context: context)
    }

    @Test
    func `selected account email resolves from id_token when email field missing`() {
        let idToken = Self.makeIDToken(email: "jwt@example.com")
        let context = self.makeFetchContext(
            sourceMode: .auto,
            selectedTokenAccountID: UUID(),
            env: self.accountEnv(email: nil, idToken: idToken))

        #expect(AntigravitySelectedAccountGuard.selectedAccountEmail(context: context) == "jwt@example.com")
    }

    @Test
    func `selected account email prefers id_token over stored email field`() {
        let idToken = Self.makeIDToken(email: "jwt@example.com")
        let context = self.makeFetchContext(
            sourceMode: .auto,
            selectedTokenAccountID: UUID(),
            env: self.accountEnv(email: "stored@example.com", idToken: idToken))

        #expect(AntigravitySelectedAccountGuard.selectedAccountEmail(context: context) == "jwt@example.com")
    }

    @Test
    func `cli HTTPS resets session only for one-shot CLI runtime`() {
        // One-shot CLI invocation: reset after fetch.
        #expect(AntigravityCLIHTTPSFetchStrategy.shouldResetSessionAfterFetch(self.makeFetchContext(runtime: .cli)))
        // App runtime keeps the warm session.
        #expect(!AntigravityCLIHTTPSFetchStrategy.shouldResetSessionAfterFetch(self.makeFetchContext(runtime: .app)))
        // Long-lived CLI host (codexbar serve) keeps the warm session even at .cli runtime.
        #expect(!AntigravityCLIHTTPSFetchStrategy.shouldResetSessionAfterFetch(
            self.makeFetchContext(runtime: .cli, persistsCLISessions: true)))
    }

    @Test
    func `cli HTTPS reports public source as cli`() {
        #expect(AntigravityCLIHTTPSFetchStrategy.sourceLabel == "cli")
    }

    @Test
    func `cli local strategy availability requires binary`() async throws {
        let binaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-antigravity-\(UUID().uuidString)")
        try Data("#!/bin/sh\n".utf8).write(to: binaryURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: binaryURL.path)
        defer { try? FileManager.default.removeItem(at: binaryURL) }

        let strategy = AntigravityCLIHTTPSFetchStrategy()
        let context = self.makeFetchContext(env: ["ANTIGRAVITY_CLI_PATH": binaryURL.path])
        let isAvailable = await strategy.isAvailable(context)

        #expect(isAvailable)
    }

    @Test
    func `cli local endpoints remain HTTPS only on macOS`() {
        #expect(
            AntigravityStatusProbe.cliEndpoints(ports: [55624]) == [
                AntigravityStatusProbe.AntigravityConnectionEndpoint(
                    scheme: "https",
                    port: 55624,
                    csrfToken: "",
                    source: .cliHTTPS),
            ])
    }

    @Test
    func `cli HTTPS falls back to command model configs when quota summary and user status fail`() async throws {
        let endpoints = [
            AntigravityStatusProbe.AntigravityConnectionEndpoint(
                scheme: "https",
                port: 50080,
                csrfToken: "",
                source: .cliHTTPS),
        ]
        let attempts = AntigravityCLICounter()

        let snapshot = try await AntigravityStatusProbe.fetchSnapshot(
            context: AntigravityStatusProbe.RequestContext(
                endpoints: endpoints,
                timeout: 1,
                deadline: Date().addingTimeInterval(2)),
            send: { payload, _, _ in
                let attempt = attempts.increment()
                if attempt == 1 {
                    #expect(payload.path == "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")
                    throw AntigravityStatusProbeError.apiError("quota summary unavailable")
                }
                if attempt == 2 {
                    #expect(payload.path == "/exa.language_server_pb.LanguageServerService/GetUserStatus")
                    throw AntigravityStatusProbeError.apiError("user status unavailable")
                }
                #expect(payload.path == "/exa.language_server_pb.LanguageServerService/GetCommandModelConfigs")
                return Data("""
                {
                  "clientModelConfigs": [
                    {
                      "label": "Claude Sonnet",
                      "modelOrAlias": { "model": "claude-sonnet" },
                      "quotaInfo": { "remainingFraction": 0.5 }
                    }
                  ]
                }
                """.utf8)
            })

        #expect(snapshot.modelQuotas.first?.label == "Claude Sonnet")
        #expect(attempts.value == 3)
    }

    @Test
    func `cli HTTPS waits for user status after ports appear`() async throws {
        let fetchAttempts = AntigravityCLICounter()
        let drainAttempts = AntigravityCLICounter()
        let fetchedPorts = AntigravityCLIPortRecorder()
        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 123,
            deadline: Date().addingTimeInterval(5),
            dependencies: makeAntigravitySnapshotDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, _ in [50080, 50081] },
                drainOutput: {
                    drainAttempts.increment()
                    return Data()
                },
                fetchSnapshot: { ports in
                    fetchedPorts.append(ports)
                    if fetchAttempts.increment() == 1 {
                        throw AntigravityStatusProbeError.apiError("HTTP 500: GetCascadeModelConfigData() is nil")
                    }
                    return AntigravityStatusSnapshot(
                        modelQuotas: [
                            AntigravityModelQuota(
                                label: "Claude Opus 4.6 (Thinking)",
                                modelId: "claude-opus-4.6-thinking",
                                remainingFraction: 1,
                                resetTime: nil,
                                resetDescription: nil),
                        ],
                        accountEmail: "user@example.com",
                        accountPlan: "Pro",
                        source: .local)
                }))

        #expect(snapshot.accountEmail == "user@example.com")
        #expect(fetchAttempts.value == 2)
        #expect(fetchedPorts.snapshot() == [[50080, 50081], [50080, 50081]])
        #expect(drainAttempts.value == 4)
    }

    @Test
    func `cli HTTPS retries empty quota snapshots until usage is parseable`() async throws {
        let fetchAttempts = AntigravityCLICounter()

        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 123,
            deadline: Date().addingTimeInterval(5),
            dependencies: makeAntigravitySnapshotDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, _ in [50080] },
                drainOutput: { Data() },
                fetchSnapshot: { _ in
                    if fetchAttempts.increment() == 1 {
                        return AntigravityStatusSnapshot(
                            modelQuotas: [],
                            accountEmail: nil,
                            accountPlan: nil,
                            source: .local)
                    }
                    return AntigravityStatusSnapshot(
                        modelQuotas: [
                            AntigravityModelQuota(
                                label: "Claude Sonnet",
                                modelId: "claude-sonnet",
                                remainingFraction: 0.5,
                                resetTime: nil,
                                resetDescription: nil),
                        ],
                        accountEmail: "user@example.com",
                        accountPlan: "Pro",
                        source: .local)
                }))

        #expect(fetchAttempts.value == 2)
        #expect(snapshot.modelQuotas.first?.modelId == "claude-sonnet")
    }

    @Test
    func `cli HTTPS keeps waiting while snapshot account is not ready yet`() async throws {
        let fetchAttempts = AntigravityCLICounter()

        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 123,
            deadline: Date().addingTimeInterval(5),
            expectedAccountEmail: "user@example.com",
            dependencies: makeAntigravitySnapshotDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, _ in [50080] },
                drainOutput: { Data() },
                fetchSnapshot: { _ in
                    if fetchAttempts.increment() == 1 {
                        return AntigravityStatusSnapshot(
                            modelQuotas: [
                                AntigravityModelQuota(
                                    label: "Claude Sonnet",
                                    modelId: "claude-sonnet",
                                    remainingFraction: 0.5,
                                    resetTime: nil,
                                    resetDescription: nil),
                            ],
                            accountEmail: nil,
                            accountPlan: "Pro",
                            source: .local)
                    }
                    return AntigravityStatusSnapshot(
                        modelQuotas: [
                            AntigravityModelQuota(
                                label: "Claude Sonnet",
                                modelId: "claude-sonnet",
                                remainingFraction: 0.5,
                                resetTime: nil,
                                resetDescription: nil),
                        ],
                        accountEmail: "user@example.com",
                        accountPlan: "Pro",
                        source: .local)
                }))

        #expect(fetchAttempts.value == 2)
        #expect(snapshot.accountEmail == "user@example.com")
    }

    @Test
    func `cli HTTPS drains output before ports appear`() async throws {
        let portPolls = AntigravityCLICounter()
        let drainAttempts = AntigravityCLICounter()
        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 123,
            deadline: Date().addingTimeInterval(5),
            dependencies: makeAntigravitySnapshotDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, _ in
                    portPolls.increment() == 1 ? [] : [50080]
                },
                drainOutput: {
                    drainAttempts.increment()
                    return Data()
                },
                fetchSnapshot: { _ in
                    AntigravityStatusSnapshot(
                        modelQuotas: [
                            AntigravityModelQuota(
                                label: "Claude Sonnet",
                                modelId: "claude-sonnet",
                                remainingFraction: 1,
                                resetTime: nil,
                                resetDescription: nil),
                        ],
                        accountEmail: "user@example.com",
                        accountPlan: "Pro",
                        source: .local)
                }))

        #expect(snapshot.accountEmail == "user@example.com")
        #expect(portPolls.value == 2)
        #expect(drainAttempts.value == 3)
    }

    @Test
    func `cli HTTPS stops before probing when signed out prompt spans output chunks`() async {
        let output = AntigravityCLIOutputSequence([
            Data("Welcome. You are currently ".utf8),
            Data("Welcome. You are currently not signed in.\nSelect login method:".utf8),
        ])
        let portPolls = AntigravityCLICounter()

        do {
            _ = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: Date().addingTimeInterval(2),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in
                        portPolls.increment()
                        return []
                    },
                    drainOutput: {
                        output.next()
                    },
                    fetchSnapshot: { _ in
                        Issue.record("Signed-out helper should not fetch a snapshot")
                        return AntigravityStatusSnapshot(
                            modelQuotas: [],
                            accountEmail: nil,
                            accountPlan: nil,
                            source: .local)
                    }))
            Issue.record("Expected authentication failure")
        } catch AntigravityStatusProbeError.authenticationRequired {
            #expect(portPolls.value == 1)
        } catch {
            Issue.record("Expected authenticationRequired, got \(error)")
        }
    }

    @Test
    func `cli HTTPS allows transient automatic sign in banner`() async throws {
        let output = AntigravityCLIOutputSequence([
            Data("Welcome. You are currently not signed in.\nSigning in...".utf8),
            Data("user@example.com\nGemini 3.1 Pro (High)".utf8),
        ])

        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 123,
            deadline: Date().addingTimeInterval(2),
            dependencies: makeAntigravitySnapshotDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, _ in [50080] },
                drainOutput: {
                    output.next()
                },
                fetchSnapshot: { _ in
                    AntigravityStatusSnapshot(
                        modelQuotas: [
                            AntigravityModelQuota(
                                label: "Claude Sonnet",
                                modelId: "claude-sonnet",
                                remainingFraction: 1,
                                resetTime: nil,
                                resetDescription: nil),
                        ],
                        accountEmail: "user@example.com",
                        accountPlan: "Pro",
                        source: .local)
                }))

        #expect(snapshot.accountEmail == "user@example.com")
    }

    @Test
    func `cli HTTPS stops when managed agy reports exhausted keyring authentication`() async {
        let output = AntigravityCLIOutputSequence([
            Data("You are currently not signed in.\nSigning in...".utf8),
            Data("keyringAuth: timed out after 10s, skipping keyring auth".utf8),
        ])
        let portPolls = AntigravityCLICounter()

        do {
            _ = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: Date().addingTimeInterval(2),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in
                        portPolls.increment()
                        return []
                    },
                    drainOutput: { output.next() },
                    fetchSnapshot: { _ in
                        Issue.record("An unauthenticated helper must not fetch a snapshot")
                        throw AntigravityStatusProbeError.notRunning
                    }))
            Issue.record("Expected authentication failure")
        } catch AntigravityStatusProbeError.authenticationRequired {
            #expect(portPolls.value == 1)
        } catch {
            Issue.record("Expected authenticationRequired, got \(error)")
        }
    }

    @Test
    func `cli HTTPS rechecks signed out prompt after snapshot readiness`() async {
        let output = AntigravityCLIOutputSequence([
            Data(),
            Data("You are currently not signed in.\nSelect login method:".utf8),
        ])

        do {
            _ = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: Date().addingTimeInterval(2),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in [50080] },
                    drainOutput: {
                        output.next()
                    },
                    fetchSnapshot: { _ in
                        AntigravityStatusSnapshot(
                            modelQuotas: [
                                AntigravityModelQuota(
                                    label: "Claude Sonnet",
                                    modelId: "claude-sonnet",
                                    remainingFraction: 1,
                                    resetTime: nil,
                                    resetDescription: nil),
                            ],
                            accountEmail: "user@example.com",
                            accountPlan: "Pro",
                            source: .local)
                    }))
            Issue.record("Expected authentication failure")
        } catch AntigravityStatusProbeError.authenticationRequired {
            // Expected: the late prompt wins over the apparently ready API.
        } catch {
            Issue.record("Expected authenticationRequired, got \(error)")
        }
    }

    @Test
    func `cli HTTPS treats empty lsof exit as ports not ready`() async throws {
        let portPolls = AntigravityCLICounter()
        let snapshot = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
            pid: 123,
            deadline: Date().addingTimeInterval(5),
            dependencies: makeAntigravitySnapshotDependencies(
                pollIntervalNanoseconds: 0,
                listeningPorts: { _, _ in
                    if portPolls.increment() == 1 {
                        throw SubprocessRunnerError.nonZeroExit(code: 1, stderr: "")
                    }
                    return [50080]
                },
                drainOutput: { Data() },
                fetchSnapshot: { _ in
                    AntigravityStatusSnapshot(
                        modelQuotas: [
                            AntigravityModelQuota(
                                label: "Claude Sonnet",
                                modelId: "claude-sonnet",
                                remainingFraction: 0.5,
                                resetTime: nil,
                                resetDescription: nil),
                        ],
                        accountEmail: "user@example.com",
                        accountPlan: "Pro",
                        source: .local)
                }))

        #expect(snapshot.accountEmail == "user@example.com")
        #expect(portPolls.value == 2)
    }

    @Test
    func `parsed requests recompute timeout from shared deadline between endpoints`() async throws {
        let timeoutRecorder = AntigravityCLITimeoutRecorder()
        let attempts = AntigravityCLICounter()
        let endpoints = [
            AntigravityStatusProbe.AntigravityConnectionEndpoint(
                scheme: "https",
                port: 50080,
                csrfToken: "",
                source: .cliHTTPS),
            AntigravityStatusProbe.AntigravityConnectionEndpoint(
                scheme: "https",
                port: 50081,
                csrfToken: "",
                source: .cliHTTPS),
        ]

        let result = try await AntigravityStatusProbe.makeParsedRequest(
            payload: AntigravityStatusProbe.RequestPayload(path: "/status", body: [:]),
            context: AntigravityStatusProbe.RequestContext(
                endpoints: endpoints,
                timeout: 10,
                deadline: Date().addingTimeInterval(10)),
            send: { _, _, timeout in
                timeoutRecorder.append(timeout)
                if attempts.increment() == 1 {
                    antigravityBlockingSleep(0.1)
                    throw AntigravityStatusProbeError.apiError("first endpoint failed")
                }
                return Data("ok".utf8)
            },
            parse: { data in
                guard let value = String(bytes: data, encoding: .utf8) else {
                    throw AntigravityStatusProbeError.apiError("invalid test data")
                }
                return value
            })

        let timeouts = timeoutRecorder.snapshot()
        #expect(result == "ok")
        #expect(timeouts.count == 2)
        #expect(timeouts.allSatisfy { $0 <= 10 })
        #expect((timeouts.last ?? 10) < (timeouts.first ?? 0))
    }

    @Test
    func `parsed request reports timeout when shared deadline is already expired`() async {
        do {
            _ = try await AntigravityStatusProbe.makeParsedRequest(
                payload: AntigravityStatusProbe.RequestPayload(path: "/status", body: [:]),
                context: AntigravityStatusProbe.RequestContext(
                    endpoints: [
                        AntigravityStatusProbe.AntigravityConnectionEndpoint(
                            scheme: "https",
                            port: 50080,
                            csrfToken: "",
                            source: .cliHTTPS),
                    ],
                    timeout: 10,
                    deadline: Date().addingTimeInterval(-1)),
                send: { _, _, _ in
                    Issue.record("Expired deadline should not send a request")
                    return Data()
                },
                parse: { _ in "ok" })
            Issue.record("Expected timeout")
        } catch AntigravityStatusProbeError.timedOut {
        } catch {
            Issue.record("Expected timedOut, got \(error)")
        }
    }

    @Test
    func `cli HTTPS reports last readiness error when ports never become usable`() async {
        let fetchAttempts = AntigravityCLICounter()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let clock = AntigravityCLITestClock(date: start)

        do {
            _ = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: start.addingTimeInterval(5),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in [50080] },
                    drainOutput: { Data() },
                    fetchSnapshot: { _ in
                        let attempt = fetchAttempts.increment()
                        throw AntigravityStatusProbeError.apiError("HTTP 500: warming attempt \(attempt)")
                    },
                    now: { clock.now() }))
            Issue.record("Expected readiness polling to throw")
        } catch let AntigravityStatusProbeError.apiError(message) {
            #expect(fetchAttempts.value == 2)
            #expect(message == "HTTP 500: warming attempt 2")
        } catch {
            Issue.record("Expected apiError, got \(error)")
        }
    }

    @Test
    func `cli HTTPS preserves non transient port detection errors`() async {
        do {
            _ = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: Date().addingTimeInterval(2),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in
                        throw AntigravityStatusProbeError.portDetectionFailed("lsof not available")
                    },
                    drainOutput: { Data() },
                    fetchSnapshot: { _ in
                        Issue.record("Port detection failure should not fetch a snapshot")
                        return AntigravityStatusSnapshot(
                            modelQuotas: [],
                            accountEmail: nil,
                            accountPlan: nil,
                            source: .local)
                    }))
            Issue.record("Expected port detection failure")
        } catch let AntigravityStatusProbeError.portDetectionFailed(message) {
            #expect(message == "lsof not available")
        } catch {
            Issue.record("Expected portDetectionFailed, got \(error)")
        }
    }

    @Test
    func `cli HTTPS endpoint does not require CSRF token`() {
        let endpoint = AntigravityStatusProbe.AntigravityConnectionEndpoint(
            scheme: "https",
            port: 55624,
            csrfToken: "ignored-by-cli",
            source: .cliHTTPS)
        #expect(!endpoint.requiresCSRFToken)
    }

    @Test
    func `languageServer endpoint requires CSRF token`() {
        let endpoint = AntigravityStatusProbe.AntigravityConnectionEndpoint(
            scheme: "https",
            port: 64440,
            csrfToken: "",
            source: .languageServer)
        #expect(endpoint.requiresCSRFToken)
    }

    @Test
    func `extensionServer endpoint requires CSRF token`() {
        let endpoint = AntigravityStatusProbe.AntigravityConnectionEndpoint(
            scheme: "http",
            port: 64432,
            csrfToken: "",
            source: .extensionServer)
        #expect(endpoint.requiresCSRFToken)
    }

    func makeFetchContext(
        runtime: ProviderRuntime = .app,
        sourceMode: ProviderSourceMode = .auto,
        selectedTokenAccountID: UUID? = nil,
        persistsCLISessions: Bool = false,
        env: [String: String] = [:]) -> ProviderFetchContext
    {
        var effectiveEnv = env
        effectiveEnv["HOME"] = effectiveEnv["HOME"] ??
            FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-antigravity-empty-home-\(UUID().uuidString)", isDirectory: true)
            .path
        return ProviderFetchContext(
            runtime: runtime,
            sourceMode: sourceMode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: effectiveEnv,
            settings: nil,
            fetcher: UsageFetcher(environment: effectiveEnv),
            claudeFetcher: StubClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            selectedTokenAccountID: selectedTokenAccountID,
            persistsCLISessions: persistsCLISessions)
    }

    func makeUsage(accountEmail: String?) -> UsageSnapshot {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: Date(),
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: accountEmail,
                accountOrganization: nil,
                loginMethod: nil))
    }

    func accountEnv(email: String?, idToken: String? = nil) -> [String: String] {
        let credentials = AntigravityOAuthCredentials(
            accessToken: "access",
            refreshToken: "refresh",
            expiryDate: Date().addingTimeInterval(3600),
            idToken: idToken,
            email: email)
        guard let value = try? AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials) else {
            return [:]
        }
        return [AntigravityOAuthCredentialsStore.environmentCredentialsKey: value]
    }

    private static func makeIDToken(email: String) -> String {
        let payload = Data("{\"email\":\"\(email)\"}".utf8)
        let encodedPayload = payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "header.\(encodedPayload).signature"
    }

    private struct StubClaudeFetcher: ClaudeUsageFetching {
        func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
            throw ClaudeUsageError.parseFailed("stub")
        }

        func debugRawProbe(model _: String) async -> String {
            "stub"
        }

        func detectVersion() -> String? {
            nil
        }
    }
}

extension AntigravityCLIHTTPSFetchStrategyTests {
    @Test(arguments: [AntigravityStatusProbeError.notRunning, .missingCSRFToken], [
        AntigravityStatusProbeError.authenticationRequired,
        .apiError("quota request rejected"),
        .timedOut,
        .parseFailed("missing quota fields"),
        .cliReportFailed(.exited(code: 1, reason: .unspecified)),
        .portDetectionFailed("no listening ports found"),
        .accountMismatch(expected: "selected@example.com", found: "other@example.com"),
    ])
    func `unavailable IDE cannot replace an attempted source failure`(
        ideError: AntigravityStatusProbeError,
        cliError: AntigravityStatusProbeError) async
    {
        for allowsFallback in [true, false] {
            let pipeline = ProviderFetchPipeline(
                resolveStrategies: { _ in
                    [
                        AntigravityFallbackFixtureStrategy(id: "antigravity.app-local", error: .notRunning),
                        AntigravityFallbackFixtureStrategy(
                            id: "antigravity.cli-https",
                            error: cliError),
                        AntigravityFallbackFixtureStrategy(
                            id: "antigravity.ide-local",
                            error: ideError,
                            allowsFallback: allowsFallback),
                    ]
                },
                resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

            let outcome = await pipeline.fetch(context: self.makeFetchContext(), provider: .antigravity)

            #expect(outcome.attempts.map(\.strategyID) == [
                "antigravity.app-local",
                "antigravity.cli-https",
                "antigravity.ide-local",
            ])
            do {
                _ = try outcome.result.get()
                Issue.record("Expected the attempted CLI failure")
            } catch {
                #expect((error as? AntigravityStatusProbeError) == cliError)
            }
        }
    }

    @Test(arguments: [AntigravityStatusProbeError.notRunning, .missingCSRFToken])
    func `unavailable fallback preserves transport errors`(current: AntigravityStatusProbeError) {
        let error = URLError(.cannotConnectToHost)
        let result = AntigravityProviderDescriptor.resolveFallbackError(error, current)
        #expect((result as? URLError)?.code == error.code)
    }

    @Test(arguments: [AntigravityStatusProbeError.notRunning, .missingCSRFToken, .timedOut])
    func `first error and newly detected fallback remain authoritative`(current: AntigravityStatusProbeError) {
        let first = AntigravityProviderDescriptor.resolveFallbackError(nil, current)
        let detected = AntigravityProviderDescriptor.resolveFallbackError(
            AntigravityStatusProbeError.notRunning,
            current)
        #expect((first as? AntigravityStatusProbeError) == current)
        #expect((detected as? AntigravityStatusProbeError) == current)
    }

    @Test
    func `signed out CLI still allows a usable IDE fallback`() async throws {
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.cli-https",
                        error: .authenticationRequired),
                    AntigravityFallbackFixtureStrategy(id: "antigravity.ide-local", error: nil),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(context: self.makeFetchContext(), provider: .antigravity)

        #expect(try outcome.result.get().sourceLabel == "ide")
        #expect(outcome.attempts.count == 2)
    }

    @Test(arguments: [
        AntigravityStatusProbeError.authenticationRequired,
        .apiError("OAuth credentials expired"),
        .parseFailed("empty quota payload"),
    ])
    func `later substantive fallback retains its existing precedence`(oauthError: AntigravityStatusProbeError) {
        let appError = AntigravityStatusProbeError.apiError("quota request rejected")
        let result = AntigravityProviderDescriptor.resolveFallbackError(appError, oauthError)

        #expect((result as? AntigravityStatusProbeError) == oauthError)
    }

    @Test
    func `auto keeps later substantive error and every source outcome`() async {
        let appError = AntigravityStatusProbeError.apiError("quota request rejected")
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.app-local",
                        error: appError),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.cli-https",
                        error: .timedOut,
                        available: false),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.ide-local",
                        error: .notRunning),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.oauth",
                        error: .authenticationRequired),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(context: self.makeFetchContext(), provider: .antigravity)

        #expect(outcome.attempts.map(\.strategyID) == [
            "antigravity.app-local", "antigravity.cli-https", "antigravity.ide-local", "antigravity.oauth",
        ])
        #expect(outcome.attempts.map(\.outcome) == [.failed, .skipped, .failed, .failed])
        do {
            _ = try outcome.result.get()
            Issue.record("Expected the later OAuth failure to surface")
        } catch {
            #expect((error as? AntigravityStatusProbeError) == .authenticationRequired)
        }
    }

    @Test(arguments: [false, true])
    func `mismatch followed by OAuth failure never claims successful fallback`(allowsFallback: Bool) async {
        let mismatch = AntigravityStatusProbeError.accountMismatch(
            expected: "selected@example.com", found: "other@example.com")
        let oauthError = AntigravityStatusProbeError.apiError("OAuth credentials expired")
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(id: "antigravity.app-local", error: mismatch),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.oauth", error: oauthError, allowsFallback: allowsFallback),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)
        let outcome = await pipeline.fetch(context: self.makeFetchContext(), provider: .antigravity)
        #expect(outcome.attempts.first?.errorDescription?.contains("local usage cannot be used") == true)
        #expect(outcome.attempts.first?.errorDescription?.contains("OAuth data instead") == false)
        do {
            _ = try outcome.result.get()
            Issue.record("Expected the later OAuth failure")
        } catch {
            #expect(error as? AntigravityStatusProbeError == oauthError)
        }
        #expect(!AntigravityStatusProbeError.accountMismatch(expected: nil, found: nil)
            .localizedDescription.contains("OAuth data instead"))
    }

    @Test
    func `a successful later source suppresses error surfacing entirely`() async throws {
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.app-local",
                        error: .apiError("quota request rejected")),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.cli-https",
                        error: nil),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(context: self.makeFetchContext(), provider: .antigravity)

        let result = try outcome.result.get()
        #expect(result.sourceLabel == "ide")
        #expect(result.diagnostic == nil)
        #expect(outcome.attempts.map(\.outcome) == [.failed, .succeeded])
    }

    @Test
    func `offline fallback explains the masked live failure`() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let conversations = AntigravityOfflineStore.conversationsDirectory(home: tmp, env: [:])
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: conversations.appendingPathComponent("a.db").path, contents: Data())

        // Mirror the production chain: earlier probes fail as `.notRunning`,
        // so the diagnostic must survive `resolveFallbackError` precedence.
        let cliError = AntigravityStatusProbeError.cliReportFailed(
            .exited(code: 1, reason: .eligibilityNetwork))
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(id: "antigravity.app-local", error: .notRunning),
                    AntigravityFallbackFixtureStrategy(id: "antigravity.cli-https", error: cliError),
                    AntigravityFallbackFixtureStrategy(id: "antigravity.ide-local", error: .notRunning),
                    AntigravityOfflineFetchStrategy(),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(
            context: self.makeFetchContext(sourceMode: .cli, env: ["HOME": tmp.path]),
            provider: .antigravity)

        let result = try outcome.result.get()
        #expect(result.sourceLabel == "offline")
        #expect(result.diagnostic == "Live Antigravity usage is unavailable; showing offline data. "
            + "Antigravity CLI usage report failed: agy exited 1; "
            + "the eligibility check failed on a network request (check network or proxy settings)")
    }

    @Test
    func `offline diagnostic never leaks raw process output`() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let conversations = AntigravityOfflineStore.conversationsDirectory(home: tmp, env: [:])
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: conversations.appendingPathComponent("a.db").path, contents: Data())

        // `apiError` can embed a raw response body; the sink must keep only
        // the safe HTTP status, not the payload.
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(id: "antigravity.app-local", error: .notRunning),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.cli-https",
                        error: AntigravityStatusProbeError.apiError("HTTP 500: {\"secret\":\"token-value\"}")),
                    AntigravityOfflineFetchStrategy(),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(
            context: self.makeFetchContext(sourceMode: .cli, env: ["HOME": tmp.path]),
            provider: .antigravity)

        let result = try outcome.result.get()
        #expect(result.sourceLabel == "offline")
        #expect(result.diagnostic?.contains("token-value") == false)
        #expect(result.diagnostic?.contains("HTTP 500") == true)
    }

    @Test
    func `a winner's own diagnostic outranks the prior failure note`() async throws {
        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(id: "antigravity.app-local", error: .notRunning),
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.ide-local",
                        error: nil,
                        diagnostic: "winner-note",
                        priorFailureDiagnostic: "competing-fallback-note"),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(context: self.makeFetchContext(), provider: .antigravity)

        let result = try outcome.result.get()
        #expect(result.diagnostic == "winner-note")
    }

    @Test
    func `clean offline fallback stays silent about earlier sources`() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let conversations = AntigravityOfflineStore.conversationsDirectory(home: tmp, env: [:])
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: conversations.appendingPathComponent("a.db").path, contents: Data())

        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    AntigravityFallbackFixtureStrategy(
                        id: "antigravity.cli-https",
                        error: .notRunning,
                        available: false),
                    AntigravityOfflineFetchStrategy(),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let outcome = await pipeline.fetch(
            context: self.makeFetchContext(sourceMode: .cli, env: ["HOME": tmp.path]),
            provider: .antigravity)

        let result = try outcome.result.get()
        #expect(result.sourceLabel == "offline")
        #expect(result.diagnostic == nil)
        #expect(outcome.attempts.map(\.outcome) == [.skipped, .succeeded])
    }
}

extension AntigravityCLIHTTPSFetchStrategyTests {
    @Test
    func `cli HTTPS retains the last pending port diagnostic until the readiness deadline`() async {
        let attempts = AntigravityCLICounter()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let clock = AntigravityCLITestClock(date: start)
        do {
            _ = try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: start.addingTimeInterval(5),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in
                        let attempt = attempts.increment()
                        throw AntigravityPortDiscoveryPendingError(underlyingError:
                            SubprocessRunnerError.nonZeroExit(code: 1, stderr: "namespace warning \(attempt)"))
                    },
                    drainOutput: { Data() },
                    fetchSnapshot: { _ in
                        Issue.record("Missing listeners must not fetch usage")
                        throw AntigravityStatusProbeError.timedOut
                    },
                    now: { clock.now() }))
            Issue.record("Expected the final port discovery diagnostic")
        } catch let SubprocessRunnerError.nonZeroExit(code, stderr) {
            #expect(attempts.value == 2)
            #expect(code == 1)
            #expect(stderr == "namespace warning 2")
        } catch {
            Issue.record("Expected the original diagnostic, got \(error)")
        }
    }

    @Test
    func `cli HTTPS retains endpoint readiness failure over a later port warning`() async {
        let attempts = AntigravityCLICounter()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let clock = AntigravityCLITestClock(date: start)
        await #expect(throws: AntigravityStatusProbeError.apiError("quota service warming")) {
            try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: start.addingTimeInterval(5),
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in
                        if attempts.increment() == 1 { return [50080] }
                        throw AntigravityPortDiscoveryPendingError(underlyingError:
                            SubprocessRunnerError.nonZeroExit(code: 1, stderr: "namespace warning"))
                    },
                    drainOutput: { Data() },
                    fetchSnapshot: { _ in
                        throw AntigravityStatusProbeError.apiError("quota service warming")
                    },
                    now: { clock.now() }))
        }
        #expect(attempts.value == 2)
    }
}

private struct AntigravityFallbackFixtureStrategy: ProviderFetchStrategy {
    let id: String
    let error: AntigravityStatusProbeError?
    let available: Bool
    var allowsFallback = true
    let diagnostic: String?
    let priorFailureDiagnostic: String?
    let kind: ProviderFetchKind = .localProbe

    init(
        id: String,
        error: AntigravityStatusProbeError?,
        available: Bool = true,
        allowsFallback: Bool = true,
        diagnostic: String? = nil,
        priorFailureDiagnostic: String? = nil)
    {
        self.id = id
        self.error = error
        self.available = available
        self.allowsFallback = allowsFallback
        self.diagnostic = diagnostic
        self.priorFailureDiagnostic = priorFailureDiagnostic
    }

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        self.available
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        if let error {
            throw error
        }
        return self.makeResult(
            usage: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            sourceLabel: "ide",
            diagnostic: self.diagnostic)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        self.allowsFallback
    }

    func diagnostic(forPriorFailure _: Error) -> String? {
        self.priorFailureDiagnostic
    }
}

extension AntigravityCLIHTTPSFetchStrategyTests {
    @Test
    func `identified account mismatch skips the readiness wait`() async {
        let attempts = AntigravityCLICounter()
        let start = Date(timeIntervalSince1970: 100)
        let clock = AntigravityCLITestClock(date: start)
        await #expect(throws: AntigravityStatusProbeError.accountMismatch(
            expected: "selected@example.com", found: "ambient@example.com"))
        {
            try await AntigravityCLIHTTPSFetchStrategy.waitForSnapshot(
                pid: 123,
                deadline: start.addingTimeInterval(30),
                expectedAccountEmail: "selected@example.com",
                dependencies: makeAntigravitySnapshotDependencies(
                    pollIntervalNanoseconds: 0,
                    listeningPorts: { _, _ in [50080] },
                    drainOutput: { Data() },
                    fetchSnapshot: { _ in
                        attempts.increment()
                        return AntigravityStatusSnapshot(
                            modelQuotas: [AntigravityModelQuota(
                                label: "Claude Sonnet",
                                modelId: "claude-sonnet",
                                remainingFraction: 0.5,
                                resetTime: nil,
                                resetDescription: nil)],
                            accountEmail: "ambient@example.com",
                            accountPlan: "Pro",
                            source: .local)
                    },
                    now: { clock.now() }))
        }
        #expect(attempts.value == 1)
    }
}

extension AntigravityCLIHTTPSFetchStrategyTests {
    @Test(arguments: [ProviderRuntime.app, .cli])
    func `statusLine only reads the local snapshot even with an injected Google account`(
        runtime: ProviderRuntime) async throws
    {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let context = self.makeFetchContext(
            runtime: runtime,
            sourceMode: .statusline,
            selectedTokenAccountID: UUID(),
            env: ["HOME": env.homeURL.path, AntigravityOAuthCredentialsStore.environmentCredentialsKey: "{}"])
        let pipeline = AntigravityProviderDescriptor.descriptor.fetchPlan.pipeline
        let strategies = await pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["antigravity.statusline"])
        let strategy = try #require(strategies.first)
        await #expect(throws: AntigravityStatusLine.StatusLineError.self) { try await strategy.fetch(context) }
        #expect(!strategy.shouldFallback(on: AntigravityStatusLine.StatusLineError.noSnapshot, context: context))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try AntigravityStatusLine.capture(
            Data(#"{"quota":{"gemini-weekly":{"remaining_fraction":0.75}}}"#.utf8),
            at: now,
            to: AntigravityStatusLine.fileURL(home: env.homeURL))
        let result = try await strategy.fetch(context)
        #expect(result.sourceLabel == "statusline")
        #expect(result.usage.primary?.remainingPercent == 75)
        #expect(result.usage.details.last?.rows.first?.value == now.formatted())
    }
}
