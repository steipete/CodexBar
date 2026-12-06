import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct ClaudeWebRefreshResilienceTests {
    @Test(arguments: [false, true])
    func `web access failures respect the failure gate while keeping prior Claude snapshot`(
        challenge: Bool) async throws
    {
        let strategy: any ProviderFetchStrategy = challenge
            ? ClaudeCloudflareChallengeFetchStrategy()
            : ClaudeWebUnauthorizedFetchStrategy()
        let expectedError = challenge
            ? ClaudeCloudflareChallengeStubError().localizedDescription
            : ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription
        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                let prior = Self.makePriorSnapshot()
                let store = try await MainActor.run {
                    try Self.makeStore(
                        suite: "ClaudeWebRefreshResilienceTests-web-challenge",
                        prior: prior,
                        strategy: strategy)
                }

                await store.refreshProvider(.claude)
                let firstResult = await MainActor.run {
                    (
                        updatedAt: store.snapshot(for: .claude)?.updatedAt,
                        hasError: store.error(for: .claude) != nil)
                }
                #expect(firstResult.updatedAt == prior.updatedAt)
                #expect(!firstResult.hasError)

                await store.refreshProvider(.claude)
                let secondResult = await MainActor.run {
                    (
                        updatedAt: store.snapshot(for: .claude)?.updatedAt,
                        error: store.error(for: .claude))
                }
                #expect(secondResult.updatedAt == prior.updatedAt)
                #expect(secondResult.error == expectedError)
            }
        }
    }

    @Test
    func `web unauthorized without prior Claude snapshot still surfaces failure`() async throws {
        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                let store = try await MainActor.run {
                    try Self.makeStore(
                        suite: "ClaudeWebRefreshResilienceTests-web-unauthorized-no-prior",
                        prior: nil)
                }

                await store.refreshProvider(.claude)
                let result = await MainActor.run {
                    (
                        hasSnapshot: store.snapshot(for: .claude) != nil,
                        error: store.error(for: .claude))
                }

                #expect(!result.hasSnapshot)
                #expect(result.error == ClaudeWebAPIFetcher.FetchError.unauthorized.localizedDescription)
            }
        }
    }

    @Test
    func `web parse failure clears prior Claude snapshot when surfaced`() async throws {
        try await ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let fileURL = tempDir.appendingPathComponent("missing-credentials.json")

            try await ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(fileURL) {
                let prior = Self.makePriorSnapshot()
                let store = try await MainActor.run {
                    try Self.makeStore(
                        suite: "ClaudeWebRefreshResilienceTests-web-parse",
                        prior: prior,
                        strategy: ClaudeWebParseFailureFetchStrategy(message: "Missing Current session."))
                }

                await store.refreshProvider(.claude)
                let firstResult = await MainActor.run {
                    (
                        updatedAt: store.snapshot(for: .claude)?.updatedAt,
                        hasError: store.error(for: .claude) != nil)
                }

                #expect(firstResult.updatedAt == prior.updatedAt)
                #expect(!firstResult.hasError)

                await store.refreshProvider(.claude)
                let secondResult = await MainActor.run {
                    (
                        hasSnapshot: store.snapshot(for: .claude) != nil,
                        error: store.error(for: .claude))
                }

                #expect(!secondResult.hasSnapshot)
                #expect(secondResult.error?.localizedCaseInsensitiveContains("Missing Current session") == true)
            }
        }
    }

    @MainActor
    private static func makeStore(
        suite: String,
        prior: UsageSnapshot?,
        strategy: any ProviderFetchStrategy = ClaudeWebUnauthorizedFetchStrategy()) throws -> UsageStore
    {
        let store = try ClaudeResilienceTestFixture.makeStore(suite: suite, source: .web)
        if let prior {
            store._setSnapshotForTesting(prior, provider: .claude)
        }
        try ClaudeResilienceTestFixture.install(strategy, in: store, source: .web)
        return store
    }

    private static func makePriorSnapshot() -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 34,
                windowMinutes: 10080,
                resetsAt: nil,
                resetDescription: nil),
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            identity: ProviderIdentitySnapshot(
                providerID: .claude,
                accountEmail: "claude@example.com",
                accountOrganization: nil,
                loginMethod: "Pro"))
    }
}

private struct ClaudeWebUnauthorizedFetchStrategy: ProviderFetchStrategy {
    let id = "test.claude-web-unauthorized"
    let kind: ProviderFetchKind = .web

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw ClaudeWebAPIFetcher.FetchError.unauthorized
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

private struct ClaudeWebParseFailureFetchStrategy: ProviderFetchStrategy {
    let id = "test.claude-web-parse-failure"
    let kind: ProviderFetchKind = .web
    let message: String

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw ClaudeStatusProbeError.parseFailed(self.message)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

private struct ClaudeCloudflareChallengeFetchStrategy: ProviderFetchStrategy {
    let id = "test.claude-web-cloudflare-challenge"
    let kind: ProviderFetchKind = .web

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw ClaudeCloudflareChallengeStubError()
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}

private struct ClaudeCloudflareChallengeStubError: LocalizedError {
    var errorDescription: String? {
        "claude.ai is behind a Cloudflare challenge, often caused by VPN or datacenter networks. " +
            "Re-authenticating will not help. Switch Claude Usage source to OAuth in Settings " +
            "(Usage credits balance will be unavailable), or try a different network."
    }
}
