import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

#if os(macOS)
import Security
#endif

@MainActor
@Suite(.serialized, ClaudeOAuthDefaultsFixtures())
// swiftlint:disable:next type_body_length
struct ClaudeOAuthUpgradeCompatibilityTests {
    private struct WrongCacheEntry: Codable {
        let value: String
    }

    private final class CallLog: @unchecked Sendable {
        private let lock = NSLock()
        private var oauthTokens: [String] = []
        private var webCalls: [String] = []
        private var foreignKeychainReads: Int = 0
        private var delegatedRefreshes: Int = 0

        func recordOAuthToken(_ token: String) {
            self.lock.withLock { self.oauthTokens.append(token) }
        }

        func recordWebCall(_ call: String) {
            self.lock.withLock { self.webCalls.append(call) }
        }

        func recordForeignKeychainRead() {
            self.lock.withLock { self.foreignKeychainReads += 1 }
        }

        func recordDelegatedRefresh() {
            self.lock.withLock { self.delegatedRefreshes += 1 }
        }

        var recordedOAuthTokens: [String] {
            self.lock.withLock { self.oauthTokens }
        }

        var recordedWebCalls: [String] {
            self.lock.withLock { self.webCalls }
        }

        var recordedForeignKeychainReads: Int {
            self.lock.withLock { self.foreignKeychainReads }
        }

        var recordedDelegatedRefreshes: Int {
            self.lock.withLock { self.delegatedRefreshes }
        }
    }

    private struct UnexpectedClaudeFetcher: ClaudeUsageFetching {
        func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
            Issue.record("Persisted OAuth must not invoke the Claude CLI fetcher")
            throw ClaudeUsageError.parseFailed("unexpected CLI fetch")
        }

        func debugRawProbe(model _: String) async -> String {
            Issue.record("Persisted OAuth must not invoke the Claude CLI debug probe")
            return "unexpected CLI debug probe"
        }

        func detectVersion() -> String? {
            nil
        }
    }

    @Test
    func `persisted OAuth uses environment credentials only`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let expectedToken = "environment-oauth-token"
        let environment = [
            ClaudeOAuthCredentialsStore.environmentTokenKey: expectedToken,
            ClaudeOAuthCredentialsStore.environmentScopesKey: "user:profile",
            "CLAUDE_CLI_PATH": cli.executable.path,
        ]

        try await self.verifyPersistedOAuthFetch(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-environment",
            environment: environment,
            credentialsURLOverride: missingCredentials,
            expectedToken: expectedToken,
            cliInvocationLog: cli.invocationLog)
    }

    @Test
    func `persisted OAuth uses profile file credentials only`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let expectedToken = "profile-file-oauth-token"
        let credentialsURL = root.appendingPathComponent(".credentials.json")
        try Self.makeCredentialsData(accessToken: expectedToken).write(to: credentialsURL)
        let environment = [
            ClaudeConfigPaths.configDirectoryEnvironmentKey: root.path,
            "CLAUDE_CLI_PATH": cli.executable.path,
        ]

        try await self.verifyPersistedOAuthFetch(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-file",
            environment: environment,
            credentialsURLOverride: nil,
            expectedToken: expectedToken,
            cliInvocationLog: cli.invocationLog)
    }

    @Test
    func `app Auto preserves environment OAuth before CLI and Web`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let expectedToken = "auto-environment-oauth-token"
        let environment = [
            ClaudeOAuthCredentialsStore.environmentTokenKey: expectedToken,
            ClaudeOAuthCredentialsStore.environmentScopesKey: "user:profile",
            "CLAUDE_CLI_PATH": cli.executable.path,
        ]

        try await self.verifyPersistedOAuthFetch(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-environment",
            environment: environment,
            credentialsURLOverride: missingCredentials,
            expectedToken: expectedToken,
            cliInvocationLog: cli.invocationLog,
            sourceMode: .auto)
    }

    @Test
    func `app Auto preserves profile file OAuth before CLI and Web`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let expectedToken = "auto-profile-file-oauth-token"
        let credentialsURL = root.appendingPathComponent(".credentials.json")
        try Self.makeCredentialsData(accessToken: expectedToken).write(to: credentialsURL)
        let environment = [
            ClaudeConfigPaths.configDirectoryEnvironmentKey: root.path,
            "CLAUDE_CLI_PATH": cli.executable.path,
        ]

        try await self.verifyPersistedOAuthFetch(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-file",
            environment: environment,
            credentialsURLOverride: nil,
            expectedToken: expectedToken,
            cliInvocationLog: cli.invocationLog,
            sourceMode: .auto)
    }

    @Test
    func `persisted OAuth uses CodexBar owned cache credentials only`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let expectedToken = "codexbar-cache-oauth-token"
        let environment = ["CLAUDE_CLI_PATH": cli.executable.path]
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-cache",
            environment: environment)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.oauth", "claude.cli"])

        let calls = CallLog()
        let response = try Self.makeOAuthUsageResponse()
        let fetchOAuthUsage: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { token, _ in
            calls.recordOAuthToken(token)
            return response
        }
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.onlyOnUserAction) {
                let profileIdentifier = ClaudeOAuthCredentialsStore.credentialsProfileIdentifier(
                    environment: environment)
                let cacheKey = KeychainCacheStore.Key.oauth(provider: .claude)
                KeychainCacheStore.store(
                    key: cacheKey,
                    entry: ClaudeOAuthCredentialsStore.CacheEntry(
                        data: Self.makeCredentialsData(accessToken: expectedToken),
                        storedAt: Date(),
                        owner: .codexbar,
                        profileIdentifier: profileIdentifier))
                defer { KeychainCacheStore.clear(key: cacheKey) }

                return try await Self.withForeignKeychainTripwires(calls: calls) {
                    await Self.withWebTripwires(calls: calls) {
                        await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(fetchOAuthUsage) {
                            await descriptor.fetchOutcome(context: context)
                        }
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        switch outcome.result {
        case let .success(result):
            #expect(result.strategyID == "claude.oauth")
            #expect(result.sourceLabel == "oauth")
        case let .failure(error):
            Issue.record("Expected CodexBar cache OAuth fetch to succeed, got \(error)")
        }
        #expect(calls.recordedOAuthTokens == [expectedToken])
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `app Auto preserves CodexBar owned cache OAuth before CLI and Web`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let expectedToken = "auto-codexbar-cache-oauth-token"
        let environment = ["CLAUDE_CLI_PATH": cli.executable.path]
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-cache",
            environment: environment,
            sourceMode: .auto)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.oauth", "claude.cli", "claude.web"])

        let calls = CallLog()
        let response = try Self.makeOAuthUsageResponse()
        let fetchOAuthUsage: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { token, _ in
            calls.recordOAuthToken(token)
            return response
        }
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            let profileIdentifier = ClaudeOAuthCredentialsStore.credentialsProfileIdentifier(
                environment: environment)
            let cacheKey = KeychainCacheStore.Key.oauth(provider: .claude)
            KeychainCacheStore.store(
                key: cacheKey,
                entry: ClaudeOAuthCredentialsStore.CacheEntry(
                    data: Self.makeCredentialsData(accessToken: expectedToken),
                    storedAt: Date(),
                    owner: .codexbar,
                    profileIdentifier: profileIdentifier))
            defer { KeychainCacheStore.clear(key: cacheKey) }

            return try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(fetchOAuthUsage) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        switch outcome.result {
        case let .success(result):
            #expect(result.strategyID == "claude.oauth")
            #expect(result.sourceLabel == "oauth")
        case let .failure(error):
            Issue.record("Expected Auto CodexBar cache OAuth fetch to succeed, got \(error)")
        }
        #expect(calls.recordedOAuthTokens == [expectedToken])
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test(arguments: [ProviderSourceMode.oauth, .auto])
    func `manual refresh recovers from MCP-only Keychain through owner CLI`(
        sourceMode: ProviderSourceMode) async throws
    {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let environment = ["CLAUDE_CLI_PATH": cli.executable.path, "CLAUDE_CONFIG_DIR": root.path]
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-mcp-only",
            environment: environment,
            sourceMode: sourceMode)
        let payload = Data(#"{"mcpOAuth":{"plugin:test":{"accessToken":"synthetic-mcp-token"}}}"#.utf8)
        let calls = CallLog()
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { _, _, _ in
            Self.makeCLIUsageSnapshot()
        }
        let outcome = try await Self.withIsolatedCredentialState(
            credentialsURLOverride: root.appendingPathComponent("missing-credentials.json"))
        {
            await ClaudeOAuthDirectKeychainReadConsent.withTaskOverrideForTesting(true) {
                await KeychainAccessGate.withTaskOverrideForTesting(false) {
                    await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.onlyOnUserAction) {
                        await ClaudeOAuthKeychainReadStrategyPreference.withTaskOverrideForTesting(
                            .securityFramework)
                        {
                            await ClaudeOAuthCredentialsStore.withClaudeKeychainOverridesForTesting(
                                data: payload, fingerprint: nil)
                            {
                                await ClaudeOAuthCredentialsStore
                                    .withInteractiveClaudeKeychainReadOverridesForTesting(
                                        read: {
                                            calls.recordForeignKeychainRead()
                                            return payload
                                        },
                                        operation: {
                                            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                                                await ProviderRefreshRequestContext.withNewRequest {
                                                    await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                                                        await Self.withWebTripwires(calls: calls) {
                                                            let outcome = await ClaudeProviderDescriptor
                                                                .makeDescriptor()
                                                                .fetchOutcome(context: context)
                                                            #expect(ClaudeOAuthFetchStrategy()
                                                                .directCredentialIsMissing(
                                                                    environment: environment))
                                                            return outcome
                                                        }
                                                    }
                                                }
                                            }
                                        })
                            }
                        }
                    }
                }
            }
        }
        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli"])
        let result = try outcome.result.get()
        #expect(result.strategyID == "claude.cli")
        #expect(result.usage.primary?.usedPercent == 12)
        #expect(calls.recordedForeignKeychainReads == 1)
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)

        let settings = testSettingsStore(
            suiteName: "ClaudeOAuthUpgradeCompatibilityTests-mcp-recovery",
            userDefaults: InMemoryUserDefaults())
        settings.claudeUsageDataSource = sourceMode == .oauth ? .oauth : .auto
        settings.statusChecksEnabled = false
        let store = UsageStore(
            fetcher: UsageFetcher(environment: environment),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: environment)
        store.snapshots[.claude] = UsageSnapshot(
            primary: result.usage.primary,
            secondary: result.usage.secondary,
            updatedAt: Date(timeIntervalSinceNow: -6 * 86400))
        store.errors[.claude] = ClaudeOAuthCredentialsError.mcpOAuthOnlyKeychain.localizedDescription
        #expect(store.menuCardModel(for: .claude).lastKnownUsageText != nil)
        store._test_providerFetchOutcomeOverride = { _ in outcome }
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshProvider(.claude, allowDisabled: true)
        }
        #expect(store.snapshot(for: .claude)?.updatedAt == result.usage.updatedAt)
        #expect(store.userFacingError(for: .claude) == nil)
        #expect(store.menuCardModel(for: .claude).lastKnownUsageText == nil)
    }

    @Test
    func `explicit app OAuth uses owner mediated CLI without auth preflight`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-foreign-only",
            environment: ["CLAUDE_CLI_PATH": cli.executable.path])
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)

        #expect(context.sourceMode == .oauth)
        #expect(context.settings?.claude?.usageDataSource == .oauth)
        #expect(strategies.map(\.id) == ["claude.oauth", "claude.cli"])
        guard strategies.map(\.id) == ["claude.oauth", "claude.cli"] else { return }

        let calls = CallLog()
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { binary, _, _ in
            #expect(binary == cli.executable.path)
            return Self.makeCLIUsageSnapshot()
        }
        let outcome = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            try await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
                    try await Self.withForeignKeychainTripwires(calls: calls) {
                        await Self.withWebTripwires(calls: calls) {
                            await descriptor.fetchOutcome(context: context)
                        }
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, true])
        #expect(outcome.attempts.first?.errorDescription?.contains("credentials not found") == true)
        switch outcome.result {
        case let .success(result):
            #expect(result.strategyID == "claude.cli")
            #expect(result.sourceLabel == "claude")
            #expect(result.usage.primary?.usedPercent == 12)
            #expect(result.usage.secondary?.usedPercent == 40)
        case let .failure(error):
            Issue.record("Expected owner-mediated Claude CLI fetch to succeed, got \(error)")
        }
        #expect(calls.recordedOAuthTokens.isEmpty)
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `expired Claude owned cache hands explicit OAuth usage to owner CLI`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let environment = ["CLAUDE_CLI_PATH": cli.executable.path]
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-expired-owner-cache",
            environment: environment)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { binary, _, _ in
            #expect(binary == cli.executable.path)
            return Self.makeCLIUsageSnapshot()
        }
        let delegatedRefresh: @Sendable (
            Date,
            TimeInterval,
            [String: String]) async -> ClaudeOAuthDelegatedRefreshCoordinator.Outcome = { _, _, _ in
            calls.recordDelegatedRefresh()
            return .attemptedSucceeded
        }

        let outcome = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            try await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                try await ClaudeUsageFetcher.$delegatedRefreshAttemptOverride.withValue(delegatedRefresh) {
                    try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
                        let profileIdentifier = ClaudeOAuthCredentialsStore.credentialsProfileIdentifier(
                            environment: environment)
                        let cacheKey = KeychainCacheStore.Key.oauth(provider: .claude)
                        KeychainCacheStore.store(
                            key: cacheKey,
                            entry: ClaudeOAuthCredentialsStore.CacheEntry(
                                data: Self.makeCredentialsData(
                                    accessToken: "expired-owner-token",
                                    expiresAt: Date(timeIntervalSinceNow: -3600)),
                                storedAt: Date(),
                                owner: .claudeCLI,
                                profileIdentifier: profileIdentifier))
                        defer { KeychainCacheStore.clear(key: cacheKey) }

                        return try await Self.withForeignKeychainTripwires(calls: calls) {
                            await Self.withWebTripwires(calls: calls) {
                                await descriptor.fetchOutcome(context: context)
                            }
                        }
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, true])
        #expect(outcome.attempts.first?.errorDescription?.contains("delegated to Claude CLI") == true)
        switch outcome.result {
        case let .success(result):
            #expect(result.strategyID == "claude.cli")
            #expect(result.sourceLabel == "claude")
            #expect(result.usage.primary?.usedPercent == 12)
            #expect(result.usage.secondary?.usedPercent == 40)
        case let .failure(error):
            Issue.record("Expected expired Claude-owned cache to route through the owner CLI, got \(error)")
        }
        #expect(calls.recordedDelegatedRefreshes == 1)
        #expect(calls.recordedOAuthTokens.isEmpty)
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test(arguments: ClaudeOAuthKeychainPromptMode.allCases)
    func `background explicit OAuth never launches owner CLI`(promptMode: ClaudeOAuthKeychainPromptMode) async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-background-oauth-\(promptMode.rawValue)",
            environment: ["CLAUDE_CLI_PATH": cli.executable.path])
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.oauth", "claude.cli"])

        let calls = CallLog()
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { _, _, _ in
            Issue.record("Background explicit OAuth must not invoke the interactive owner CLI")
            return Self.makeCLIUsageSnapshot()
        }
        let outcome = try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(promptMode) {
            try await ProviderInteractionContext.$current.withValue(.background) {
                try await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                    try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
                        try await Self.withForeignKeychainTripwires(calls: calls) {
                            await Self.withWebTripwires(calls: calls) {
                                await descriptor.fetchOutcome(context: context)
                            }
                        }
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, false])
        switch outcome.result {
        case let .failure(error as ClaudeOAuthCredentialsError):
            guard case .notFound = error else {
                Issue.record("Expected missing OAuth credentials, got \(error)")
                return
            }
        case let .failure(error):
            Issue.record("Expected missing OAuth credentials, got \(error)")
        case let .success(result):
            Issue.record("Background explicit OAuth unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedOAuthTokens.isEmpty)
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `background Auto launches owner CLI once OAuth credentials are confirmed absent`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        // The deadlock-breaker only fires for a profile CodexBar can identify. Pin an isolated identified
        // profile via CLAUDE_CONFIG_DIR so this does not depend on the host's real ~/.claude.json
        // (signed in on dev machines, absent on CI).
        try Data(#"{"oauthAccount":{"accountUuid":"upgrade-compat-account"}}"#.utf8)
            .write(to: root.appendingPathComponent(".config.json"), options: .atomic)
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-foreign-only",
            environment: [
                "CLAUDE_CLI_PATH": cli.executable.path,
                "CLAUDE_CONFIG_DIR": root.path,
            ],
            sourceMode: .auto)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.oauth", "claude.cli", "claude.web"])

        let calls = CallLog()
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { binary, _, _ in
            #expect(binary == cli.executable.path)
            return Self.makeCLIUsageSnapshot()
        }
        // No direct-Keychain-read consent (#2634) is the real production gate here — model it explicitly
        // instead of relying on the ambient test-shortcut that `hasTaskKeychainTestingOverride` grants once
        // any Keychain fixture is installed. Without consent, the non-interactive absence probe used by the
        // background-Auto deadlock-breaker resolves to `.notFound` from the missing local cache/file alone,
        // and never reaches the foreign Keychain tripwires below.
        let outcome = try await ClaudeOAuthDirectKeychainReadConsent.withTaskOverrideForTesting(false) {
            try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                    try await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                        try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
                            try await Self.withForeignKeychainTripwires(calls: calls) {
                                await Self.withWebTripwires(calls: calls) {
                                    await descriptor.fetchOutcome(context: context)
                                }
                            }
                        }
                    }
                }
            }
        }

        // Without a prior foreground-established marker, background Auto now starts the owner CLI once a
        // direct, non-interactive, no-prompt read confirms OAuth credentials are absent (not merely
        // unreadable/denied) — the same deadlock-breaker documented on `ClaudeCLIFetchStrategy.isAvailable`.
        // The fixture's owner CLI is logged in and returns real usage, so web is never consulted.
        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, true])
        let result = try outcome.result.get()
        #expect(result.strategyID == "claude.cli")
        #expect(calls.recordedOAuthTokens.isEmpty)
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        // `ClaudeCLIFetchStrategy.fetch()` calls `loadViaCLI` directly (PTY `/usage`), not the auth-status
        // preflight `loadViaAutoCLI` uses — `cliUsage` intercepts at the `ClaudeStatusProbe.fetch()` level,
        // so the fixture binary is never actually spawned here and its invocation log stays empty.
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `missing app OAuth keeps actionable error when owner CLI is unavailable`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appendingPathComponent("missing-claude")
        let cliInvocationLog = root.appendingPathComponent("claude-invocations.log")
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-no-owner-cli",
            environment: ["CLAUDE_CLI_PATH": cli.path])
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let fetchOutcome: @Sendable () async throws -> ProviderFetchOutcome = {
            try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
                try await Self.withForeignKeychainTripwires(calls: calls) {
                    await Self.withWebTripwires(calls: calls) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }
        let outcome = try await ClaudeCLIResolver.withResolvedBinaryPathOverrideForTesting(
            cli.path,
            operation: fetchOutcome)

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, false])
        switch outcome.result {
        case let .failure(error as ClaudeOAuthCredentialsError):
            guard case .notFound = error else {
                Issue.record("Expected missing OAuth credentials, got \(error)")
                return
            }
            #expect(error.localizedDescription.contains("credentials not found"))
        case let .failure(error):
            Issue.record("Expected actionable OAuth error, got \(error)")
        case let .success(result):
            Issue.record("Missing OAuth and CLI unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cliInvocationLog).isEmpty)
    }

    @Test
    func `malformed profile OAuth remains terminal and does not switch authorities`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        try Data("{ malformed".utf8).write(to: root.appendingPathComponent(".credentials.json"))
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-malformed-file",
            environment: [
                ClaudeConfigPaths.configDirectoryEnvironmentKey: root.path,
                "CLAUDE_CLI_PATH": cli.executable.path,
            ])
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: nil) {
            try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await descriptor.fetchOutcome(context: context)
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        if case let .success(result) = outcome.result {
            Issue.record("Malformed explicit OAuth unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedOAuthTokens.isEmpty)
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `background Auto malformed OAuth does not launch owner CLI before establishment`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        try Data("{ malformed".utf8).write(to: root.appendingPathComponent(".credentials.json"))
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-malformed-file",
            environment: [
                ClaudeConfigPaths.configDirectoryEnvironmentKey: root.path,
                "CLAUDE_CLI_PATH": cli.executable.path,
            ],
            sourceMode: .auto)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { _, _, _ in
            Self.makeCLIUsageSnapshot()
        }
        let outcome = try await KeychainAccessGate.withTaskOverrideForTesting(false) {
            try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                try await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                    try await Self.withIsolatedCredentialState(credentialsURLOverride: nil) {
                        try await Self.withForeignKeychainTripwires(calls: calls) {
                            await Self.withWebTripwires(calls: calls) {
                                await descriptor.fetchOutcome(context: context)
                            }
                        }
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli", "claude.web"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, false, false])
        #expect(outcome.attempts.first?.errorDescription?.contains("credentials are invalid") == true)
        switch outcome.result {
        case let .failure(error):
            #expect(error.localizedDescription.contains("credentials are invalid"))
        case let .success(result):
            Issue.record("Malformed background Auto unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `invalid CodexBar OAuth cache remains terminal and does not switch authorities`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-invalid-cache",
            environment: ["CLAUDE_CLI_PATH": cli.executable.path])
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let outcomes = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            KeychainCacheStore.store(
                key: .oauth(provider: .claude),
                entry: WrongCacheEntry(value: "invalid-cache-shape"))
            return try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await (
                        descriptor.fetchOutcome(context: context),
                        descriptor.fetchOutcome(context: context))
                }
            }
        }

        for outcome in [outcomes.0, outcomes.1] {
            #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
            #expect(outcome.attempts.map(\.wasAvailable) == [true])
            switch outcome.result {
            case let .failure(error):
                #expect(error.localizedDescription.contains("credentials are invalid"))
            case let .success(result):
                Issue.record("Invalid direct OAuth cache unexpectedly produced \(result.strategyID)")
            }
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    #if os(macOS)
    @Test
    func `unavailable CodexBar OAuth cache remains terminal and does not switch authorities`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-unavailable-cache",
            environment: ["CLAUDE_CLI_PATH": cli.executable.path])
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            try await KeychainCacheStore.withLoadFailureStatusOverrideForTesting(errSecInteractionNotAllowed) {
                try await Self.withForeignKeychainTripwires(calls: calls) {
                    await Self.withWebTripwires(calls: calls) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        switch outcome.result {
        case let .failure(error):
            #expect(error.localizedDescription.contains("temporarily unavailable"))
            #expect(error.localizedDescription.contains("Keychain Access"))
        case let .success(result):
            Issue.record("Unavailable direct OAuth cache unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }
    #endif

    @Test
    func `direct OAuth service errors remain terminal and do not switch authorities`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let environment = [
            ClaudeOAuthCredentialsStore.environmentTokenKey: "rate-limited-oauth-token",
            ClaudeOAuthCredentialsStore.environmentScopesKey: "user:profile",
            "CLAUDE_CLI_PATH": cli.executable.path,
        ]
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-service-error",
            environment: environment)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let failingOAuth: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { _, _ in
            throw ClaudeOAuthFetchError.rateLimited(retryAfter: nil)
        }
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(failingOAuth) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        if case let .success(result) = outcome.result {
            Issue.record("Rate-limited explicit OAuth unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `failed CodexBar cache OAuth remains terminal across refreshes`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let expectedToken = "cached-oauth-token-that-failed"
        let environment = ["CLAUDE_CLI_PATH": cli.executable.path]
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-cache-service-error",
            environment: environment)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let failingOAuth: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { token, _ in
            calls.recordOAuthToken(token)
            throw ClaudeOAuthFetchError.unauthorized
        }

        let outcomes = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            let profileIdentifier = ClaudeOAuthCredentialsStore.credentialsProfileIdentifier(environment: environment)
            let cacheKey = ClaudeOAuthCredentialsStore.cacheKeyForTesting(profileIdentifier: profileIdentifier)
            KeychainCacheStore.store(
                key: cacheKey,
                entry: ClaudeOAuthCredentialsStore.CacheEntry(
                    data: Self.makeCredentialsData(accessToken: expectedToken),
                    storedAt: Date(),
                    owner: .codexbar,
                    profileIdentifier: profileIdentifier))
            defer { KeychainCacheStore.clear(key: cacheKey) }

            return try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(failingOAuth) {
                        await (
                            descriptor.fetchOutcome(context: context),
                            descriptor.fetchOutcome(context: context))
                    }
                }
            }
        }

        for outcome in [outcomes.0, outcomes.1] {
            #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
            #expect(outcome.attempts.map(\.wasAvailable) == [true])
            if case let .success(result) = outcome.result {
                Issue.record("Failed cached OAuth unexpectedly produced \(result.strategyID)")
            }
        }
        #expect(calls.recordedOAuthTokens == [expectedToken, expectedToken])
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `background Auto OAuth service error does not launch owner CLI before establishment`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-service-error",
            environment: [
                ClaudeOAuthCredentialsStore.environmentTokenKey: "auto-rate-limited-oauth-token",
                ClaudeOAuthCredentialsStore.environmentScopesKey: "user:profile",
                "CLAUDE_CLI_PATH": cli.executable.path,
            ],
            sourceMode: .auto)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let failingOAuth: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { _, _ in
            throw ClaudeOAuthFetchError.rateLimited(retryAfter: nil)
        }
        let cliUsage: @Sendable (String, TimeInterval, Bool) async throws -> ClaudeStatusSnapshot = { _, _, _ in
            Self.makeCLIUsageSnapshot()
        }
        let outcome = try await KeychainAccessGate.withTaskOverrideForTesting(false) {
            try await ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                try await ClaudeStatusProbe.$fetchOverride.withValue(cliUsage) {
                    try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
                        try await Self.withForeignKeychainTripwires(calls: calls) {
                            await Self.withWebTripwires(calls: calls) {
                                await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(failingOAuth) {
                                    await descriptor.fetchOutcome(context: context)
                                }
                            }
                        }
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth", "claude.cli", "claude.web"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true, false, false])
        switch outcome.result {
        case let .failure(error):
            #expect(error.localizedDescription.contains("rate limited"))
        case let .success(result):
            Issue.record("Background Auto OAuth failure unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test(arguments: [false, true])
    func `app Auto OAuth cancellation never changes authorities`(wrappedTransportCancellation: Bool) async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let context = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-auto-cancellation",
            environment: [
                ClaudeOAuthCredentialsStore.environmentTokenKey: "auto-cancelled-oauth-token",
                ClaudeOAuthCredentialsStore.environmentScopesKey: "user:profile",
                "CLAUDE_CLI_PATH": cli.executable.path,
            ],
            sourceMode: .auto)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let calls = CallLog()
        let cancelledOAuth: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { _, _ in
            if wrappedTransportCancellation {
                throw ClaudeOAuthFetchError.networkError(URLError(.cancelled))
            }
            throw CancellationError()
        }
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(cancelledOAuth) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        switch outcome.result {
        case let .success(result):
            Issue.record("Cancelled Auto OAuth unexpectedly produced \(result.strategyID)")
        case let .failure(error):
            #expect(ClaudeOAuthFetchError.isCancellation(error))
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `selected OAuth account failure never reaches ambient authorities`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let baseContext = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-selected-account",
            environment: [
                ClaudeOAuthCredentialsStore.environmentTokenKey: "selected-oauth-token",
                ClaudeOAuthCredentialsStore.environmentScopesKey: "user:profile",
                "CLAUDE_CLI_PATH": cli.executable.path,
            ])
        let context = ProviderFetchContext(
            runtime: baseContext.runtime,
            sourceMode: baseContext.sourceMode,
            includeCredits: baseContext.includeCredits,
            webTimeout: baseContext.webTimeout,
            webDebugDumpHTML: baseContext.webDebugDumpHTML,
            verbose: baseContext.verbose,
            env: baseContext.env,
            settings: baseContext.settings,
            fetcher: baseContext.fetcher,
            claudeFetcher: baseContext.claudeFetcher,
            browserDetection: baseContext.browserDetection,
            selectedTokenAccountID: UUID())
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.oauth"])

        let calls = CallLog()
        let failingOAuth: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { _, _ in
            throw ClaudeOAuthFetchError.unauthorized
        }
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(failingOAuth) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        if case let .success(result) = outcome.result {
            Issue.record("Failed selected OAuth account unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    @Test
    func `CLI runtime missing OAuth remains direct and actionable`() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = try Self.makeFakeClaudeCLI(in: root)
        let missingCredentials = root.appendingPathComponent("missing-credentials.json")
        let appContext = try self.makePersistedOAuthContext(
            suite: "ClaudeOAuthUpgradeCompatibilityTests-cli-runtime",
            environment: ["CLAUDE_CLI_PATH": cli.executable.path])
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .oauth,
            includeCredits: appContext.includeCredits,
            webTimeout: appContext.webTimeout,
            webDebugDumpHTML: appContext.webDebugDumpHTML,
            verbose: appContext.verbose,
            env: appContext.env,
            settings: appContext.settings,
            fetcher: appContext.fetcher,
            claudeFetcher: appContext.claudeFetcher,
            browserDetection: appContext.browserDetection)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        #expect(strategies.map(\.id) == ["claude.oauth"])

        let calls = CallLog()
        let outcome = try await Self.withIsolatedCredentialState(credentialsURLOverride: missingCredentials) {
            try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await descriptor.fetchOutcome(context: context)
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        switch outcome.result {
        case let .failure(error):
            #expect(error.localizedDescription.contains("credentials not found"))
        case let .success(result):
            Issue.record("Missing CLI-runtime OAuth unexpectedly produced \(result.strategyID)")
        }
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cli.invocationLog).isEmpty)
    }

    private func verifyPersistedOAuthFetch(
        suite: String,
        environment: [String: String],
        credentialsURLOverride: URL?,
        expectedToken: String,
        cliInvocationLog: URL,
        sourceMode: ProviderSourceMode = .oauth) async throws
    {
        #expect(ClaudeOAuthCredentialsStore.directClaudeCodeKeychainAccessAllowedForTesting == false)

        let context = try self.makePersistedOAuthContext(
            suite: suite,
            environment: environment,
            sourceMode: sourceMode)
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .claude)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)

        let expectedStrategies = sourceMode == .auto
            ? ["claude.oauth", "claude.cli", "claude.web"]
            : ["claude.oauth", "claude.cli"]
        #expect(context.sourceMode == sourceMode)
        #expect(context.settings?.claude?.usageDataSource.rawValue == sourceMode.rawValue)
        #expect(strategies.map(\.id) == expectedStrategies)
        guard strategies.map(\.id) == expectedStrategies else { return }

        let calls = CallLog()
        let response = try Self.makeOAuthUsageResponse()
        let fetchOAuthUsage: @Sendable (String, Bool) async throws -> OAuthUsageResponse = { token, _ in
            calls.recordOAuthToken(token)
            return response
        }
        let outcome = try await Self.withIsolatedCredentialState(
            credentialsURLOverride: credentialsURLOverride)
        {
            try await Self.withForeignKeychainTripwires(calls: calls) {
                await Self.withWebTripwires(calls: calls) {
                    await ClaudeUsageFetcher.$fetchOAuthUsageOverride.withValue(fetchOAuthUsage) {
                        await descriptor.fetchOutcome(context: context)
                    }
                }
            }
        }

        #expect(outcome.attempts.map(\.strategyID) == ["claude.oauth"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        switch outcome.result {
        case let .success(result):
            #expect(result.strategyID == "claude.oauth")
            #expect(result.sourceLabel == "oauth")
            #expect(result.usage.primary?.usedPercent == 7)
            #expect(result.usage.secondary?.usedPercent == 21)
        case let .failure(error):
            Issue.record("Expected persisted OAuth fetch to succeed, got \(error)")
        }
        #expect(calls.recordedOAuthTokens == [expectedToken])
        #expect(calls.recordedWebCalls.isEmpty)
        #expect(calls.recordedForeignKeychainReads == 0)
        #expect(Self.cliInvocations(at: cliInvocationLog).isEmpty)
    }

    private func makePersistedOAuthContext(
        suite: String,
        environment: [String: String],
        sourceMode: ProviderSourceMode = .oauth) throws -> ProviderFetchContext
    {
        let config = CodexBarConfig(providers: [
            ProviderConfig(
                id: .claude,
                source: sourceMode,
                cookieHeader: "sessionKey=synthetic-web-session",
                cookieSource: .manual),
        ])
        let settings = testSettingsStore(suiteName: suite, config: config)

        #expect(settings.providerConfig(for: .claude)?.source == sourceMode)
        #expect(settings.claudeUsageDataSource.rawValue == sourceMode.rawValue)
        #expect(settings.claudeSettingsSnapshot(tokenOverride: nil).usageDataSource.rawValue == sourceMode.rawValue)

        let browserDetection = BrowserDetection(cacheTTL: 0)
        let specs = ProviderRegistry.shared.specs(
            settings: settings,
            metadata: ProviderRegistry.shared.metadata,
            codexFetcher: UsageFetcher(environment: environment),
            claudeFetcher: UnexpectedClaudeFetcher(),
            browserDetection: browserDetection,
            environmentBase: environment)
        return try #require(specs[.claude]).makeFetchContext()
    }

    private nonisolated static func withIsolatedCredentialState<T: Sendable>(
        credentialsURLOverride: URL?,
        operation: @escaping @Sendable () async throws -> T) async throws -> T
    {
        let service = "com.steipete.codexbar.oauth-upgrade-tests.\(UUID().uuidString)"
        return try await KeychainCacheStore.withServiceOverrideForTesting(service) {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }
            return try await ClaudeOAuthCredentialsStore.withIsolatedMemoryCacheForTesting {
                try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
                    try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(
                        credentialsURLOverride)
                    {
                        try await ClaudeOAuthCredentialsStore.withEnvironmentCredentialsURLForTesting {
                            try await operation()
                        }
                    }
                }
            }
        }
    }

    private nonisolated static func withForeignKeychainTripwires<T: Sendable>(
        calls: CallLog,
        operation: @escaping @Sendable () async throws -> T) async throws -> T
    {
        let foreignCredentials = Self.makeCredentialsData(accessToken: "foreign-keychain-token")
        return try await ClaudeOAuthCredentialsStore.withKeychainAccessOverrideForTesting(true) {
            try await ClaudeOAuthCredentialsStore.withClaudeKeychainOverridesForTesting(
                data: foreignCredentials,
                fingerprint: .init(modifiedAt: 1, createdAt: 1, persistentRefHash: "foreign-ref"))
            {
                try await ClaudeOAuthCredentialsStore.withSecurityCLIReadOverrideForTesting(
                    .dynamic { _ in
                        calls.recordForeignKeychainRead()
                        return foreignCredentials
                    }) {
                        try await ClaudeOAuthCredentialsStore.withInteractiveClaudeKeychainReadOverridesForTesting(
                            read: {
                                calls.recordForeignKeychainRead()
                                return foreignCredentials
                            },
                            operation: {
                                #expect(
                                    ClaudeOAuthCredentialsStore
                                        .directClaudeCodeKeychainAccessAllowedForTesting == false)
                                return try await operation()
                            })
                    }
            }
        }
    }

    private nonisolated static func withWebTripwires<T: Sendable>(
        calls: CallLog,
        operation: @escaping @Sendable () async throws -> T) async rethrows -> T
    {
        let availability: @Sendable (ProviderFetchContext, BrowserDetection) -> Bool = { _, _ in
            calls.recordWebCall("availability")
            return true
        }
        let loader: ClaudeWebFetchStrategy.UsageLoader = { _ in
            calls.recordWebCall("fetch")
            throw ClaudeUsageError.parseFailed("unexpected web fetch")
        }
        return try await ClaudeWebFetchStrategy.$availabilityProbeOverrideForTesting.withValue(availability) {
            try await ClaudeWebFetchStrategy.$usageLoaderOverrideForTesting.withValue(loader) {
                try await operation()
            }
        }
    }

    private nonisolated static func makeCredentialsData(
        accessToken: String,
        expiresAt: Date = Date(timeIntervalSinceNow: 3600)) -> Data
    {
        let expiresAt = Int(expiresAt.timeIntervalSince1970 * 1000)
        return Data("""
        {
          "claudeAiOauth": {
            "accessToken": "\(accessToken)",
            "expiresAt": \(expiresAt),
            "scopes": ["user:profile"]
          }
        }
        """.utf8)
    }

    private static func makeOAuthUsageResponse() throws -> OAuthUsageResponse {
        try ClaudeOAuthUsageFetcher._decodeUsageResponseForTesting(Data("""
        {
          "five_hour": { "utilization": 7, "resets_at": "2025-12-23T16:00:00.000Z" },
          "seven_day": { "utilization": 21, "resets_at": "2025-12-29T23:00:00.000Z" }
        }
        """.utf8))
    }

    private nonisolated static func makeCLIUsageSnapshot() -> ClaudeStatusSnapshot {
        ClaudeStatusSnapshot(
            sessionPercentLeft: 88,
            weeklyPercentLeft: 60,
            opusPercentLeft: 95,
            accountEmail: "synthetic@example.invalid",
            accountOrganization: "Synthetic Org",
            loginMethod: "claude.ai",
            primaryResetDescription: "Resets 11am",
            secondaryResetDescription: "Resets Friday",
            opusResetDescription: "Resets Friday",
            rawText: "synthetic")
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-oauth-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeFakeClaudeCLI(
        in directory: URL,
        loggedIn: Bool = true) throws -> (executable: URL, invocationLog: URL)
    {
        let executable = directory.appendingPathComponent("claude")
        let invocationLog = directory.appendingPathComponent("claude-invocations.log")
        let loggedInJSON = loggedIn ? "true" : "false"
        try Data("""
        #!/bin/sh
        printf '%s\\n' "$*" >> "\(invocationLog.path)"
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          printf '%s\\n' '{"loggedIn":\(loggedInJSON),"authMethod":"claude.ai"}'
          exit 0
        fi
        exit 88
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, invocationLog)
    }

    private static func cliInvocations(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}
