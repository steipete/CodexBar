import Foundation
import Testing
@testable import CodexBarCore

struct AntigravitySupportedCLIMigrationTests {
    @Test
    func `documented agy subprocess inherits caller proxy settings`() {
        let proxies = [
            "HTTP_PROXY": "http://proxy.fixture:8080",
            "HTTPS_PROXY": "http://proxy.fixture:8080",
            "NO_PROXY": "localhost,127.0.0.1",
        ]
        let environment = AntigravityCLIUsageFetchStrategy.childEnvironment(proxies)
        for (key, value) in proxies {
            #expect(environment[key] == value)
        }
    }

    @Test
    func `retirement never recursively removes a directory at the credential path`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = home.appendingPathComponent(".codexbar/antigravity/oauth_creds.json")
        try FileManager.default.createDirectory(at: credentials, withIntermediateDirectories: true)
        let unrelated = credentials.appendingPathComponent("unrelated.txt")
        try Data("synthetic-unrelated-data".utf8).write(to: unrelated)

        #expect(throws: POSIXError.self) {
            try AntigravityCredentialRetirement.run(
                home: home, legacyAccountsURL: home.appendingPathComponent("token-accounts.json"))
        }
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test
    func `retirement deletes only CodexBar copies and preserves other providers and agy`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let retired = home.appendingPathComponent(".codexbar/antigravity/oauth_creds.json")
        let agy = home.appendingPathComponent(".gemini/antigravity-cli/oauth_creds.json")
        let statusline = AntigravityStatusLine.fileURL(home: home)
        let legacy = home.appendingPathComponent("CodexBar/token-accounts.json")
        for url in [retired, agy, statusline] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try Data("synthetic-unchanged".utf8).write(to: url)
        }
        try FileManager.default.createDirectory(
            at: legacy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let other: [String: Any] = ["accounts": [["token": "synthetic-other-provider"]], "future": true]
        try JSONSerialization.data(withJSONObject: [
            "version": 1, "future": "preserved", "providers": [
                "antigravity": ["accounts": [["token": "synthetic-retired"]]], "claude": other,
            ],
        ]).write(to: legacy)

        try AntigravityCredentialRetirement.run(home: home, legacyAccountsURL: legacy)
        let first = try Data(contentsOf: legacy)
        try AntigravityCredentialRetirement.run(home: home, legacyAccountsURL: legacy)
        #expect(try Data(contentsOf: legacy) == first)
        #expect(!FileManager.default.fileExists(atPath: retired.path))
        #expect(try Data(contentsOf: agy) == Data("synthetic-unchanged".utf8))
        #expect(try Data(contentsOf: statusline) == Data("synthetic-unchanged".utf8))
        let root = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        let providers = try #require(root["providers"] as? [String: Any])
        #expect(providers["antigravity"] == nil)
        #expect(try NSDictionary(dictionary: #require(providers["claude"] as? [String: Any])) ==
            NSDictionary(dictionary: other))
        #expect(root["future"] as? String == "preserved")
    }

    @Test
    func `retirement leaves redirected agy credentials dormant`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let agy = home.appendingPathComponent(".gemini/antigravity-cli")
        let codexbar = home.appendingPathComponent(".codexbar")
        try FileManager.default.createDirectory(at: agy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexbar, withIntermediateDirectories: true)
        let credentials = agy.appendingPathComponent("oauth_creds.json")
        try Data("synthetic-agy-owned".utf8).write(to: credentials)
        try FileManager.default.createSymbolicLink(
            at: codexbar.appendingPathComponent("antigravity"),
            withDestinationURL: agy)
        #expect(throws: CocoaError.self) {
            try AntigravityCredentialRetirement.run(home: home, legacyAccountsURL: home.appendingPathComponent("none"))
        }
        #expect(try Data(contentsOf: credentials) == Data("synthetic-agy-owned".utf8))
    }

    @Test
    func `auto falls through an old CLI to captured quota before offline history`() async throws {
        let home = try Self.homeWithOldCLI()
        defer { try? FileManager.default.removeItem(at: home) }
        let capturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try AntigravityStatusLine.capture(
            Data(#"{"quota":{"gemini-5h":{"remaining_fraction":0.6}}}"#.utf8),
            at: capturedAt,
            to: AntigravityStatusLine.fileURL(home: home))
        let outcome = await AntigravityProviderDescriptor.descriptor.fetchOutcome(context: Self.context(home: home))
        let result = try outcome.result.get()
        #expect(outcome.attempts.map(\.strategyID) == ["antigravity.cli-usage", "antigravity.statusline"])
        #expect(result.sourceLabel == "statusline")
        #expect(result.observedAt == capturedAt)
        #expect(result.usage.identity?.accountEmail == nil)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("unexpected-command").path))
    }

    @Test
    func `offline fallback keeps the CLI update guidance without saved account identity`() async throws {
        let home = try Self.homeWithOldCLI()
        defer { try? FileManager.default.removeItem(at: home) }
        let conversations = AntigravityOfflineStore.conversationsDirectory(home: home, env: [:])
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        try Data().write(to: conversations.appendingPathComponent("synthetic.db"))
        let outcome = await AntigravityProviderDescriptor.descriptor.fetchOutcome(context: Self.context(home: home))
        let result = try outcome.result.get()
        #expect(outcome.attempts.map(\.strategyID) == [
            "antigravity.cli-usage", "antigravity.statusline", "antigravity.offline",
        ])
        #expect(result.sourceLabel == "offline")
        #expect(result.diagnostic?.contains("Update agy to v1.5.22 or later") == true)
        #expect(result.usage.primary == nil)
        #expect(result.usage.identity?.accountEmail == nil)
        #expect(result.usage.extraRateWindows?.first?.usageKnown == false)

        let statusline = AntigravityStatusLine.fileURL(home: home)
        try FileManager.default.createDirectory(
            at: statusline.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("synthetic-invalid-snapshot".utf8).write(to: statusline)
        let retried = await AntigravityProviderDescriptor.descriptor.fetchOutcome(context: Self.context(home: home))
        #expect(try retried.result.get().diagnostic?.contains("Update agy to v1.5.22 or later") == true)
    }

    private static func homeWithOldCLI() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let binary = home.appendingPathComponent("agy")
        let script = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.5.21; exit 0; fi\n" +
            "touch \"$HOME/unexpected-command\"\nexit 9\n"
        try script
            .write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        return home
    }

    private static func context(home: URL) -> ProviderFetchContext {
        ProviderFetchContext(
            runtime: .cli,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: [
                "HOME": home.path,
                "ANTIGRAVITY_CLI_PATH": home.appendingPathComponent("agy").path,
                "ANTIGRAVITY_OAUTH_CREDENTIALS_JSON": "synthetic-retired-value",
            ],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: BrowserDetection(cacheTTL: 0)),
            browserDetection: BrowserDetection(cacheTTL: 0),
            selectedTokenAccountID: UUID())
    }
}
