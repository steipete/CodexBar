import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIDiagnoseCommandTests {
    @Test
    func `diagnose help describes generic JSON export`() {
        let help = CodexBarCLI.diagnoseHelp(version: "0.0.0")

        #expect(help.contains("codexbar diagnose --provider <name|all> --format json"))
        #expect(help.contains("codexbar diagnose --provider all --format json"))
        #expect(help.contains("--redact"))
        #expect(help.contains("--output <path>"))
        #expect(help.contains("safe JSON export"))
        #expect(help.contains("raw API tokens"))
    }

    @Test
    func `diagnose output writer creates parent directories`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexBarDiagnoseTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let output = root.appendingPathComponent("nested/diagnostic.json")
        try CodexBarCLI.writeDiagnosticExport(#"{"provider":"minimax"}"#, to: output.path)

        let contents = try String(contentsOf: output, encoding: .utf8)
        #expect(contents == #"{"provider":"minimax"}"#)
    }

    private func makeSettingsWithMiniMaxCookie(_ manualCookieHeader: String) -> ProviderSettingsSnapshot {
        ProviderSettingsSnapshot.make(
            minimax: ProviderSettingsSnapshot.MiniMaxProviderSettings(
                cookieSource: .manual,
                manualCookieHeader: manualCookieHeader,
                apiRegion: .global))
    }

    @Test
    func `diagnose auth mode uses settings-backed MiniMax manual cookie when env token is absent`() {
        let settings = self.makeSettingsWithMiniMaxCookie("Cookie: session_id=demo-cookie")

        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .minimax,
            account: nil,
            config: nil,
            environment: [:],
            settings: settings)

        #expect(summary.configured)
        #expect(summary.modes == ["cookie"])
    }

    @Test
    func `diagnose auth mode keeps apiToken precedence over settings cookie`() {
        let settings = self.makeSettingsWithMiniMaxCookie("Cookie: session_id=demo-cookie")

        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .minimax,
            account: nil,
            config: nil,
            environment: [MiniMaxAPISettingsReader.apiTokenKey: "sk-api-demo-token"],
            settings: settings)

        #expect(summary.configured)
        #expect(summary.modes == ["apiToken"])
    }

    @Test
    func `generic diagnose auth summary detects provider config`() {
        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .openai,
            account: nil,
            config: ProviderConfig(id: .openai, apiKey: "sk-test"),
            environment: [:],
            settings: nil)

        #expect(summary.configured)
        #expect(summary.modes == ["api"])
    }

    @Test
    func `generic diagnose auth summary detects provider environment credentials`() {
        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .openai,
            account: nil,
            config: nil,
            environment: [OpenAIAPISettingsReader.apiKeyEnvironmentKey: "sk-test"],
            settings: nil)

        #expect(summary.configured)
        #expect(summary.modes == ["api"])
    }

    @Test
    func `generic diagnose auth summary detects Chutes environment credentials`() {
        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .chutes,
            account: nil,
            config: nil,
            environment: [ChutesSettingsReader.apiKeyEnvironmentKey: "chutes-test"],
            settings: nil)

        #expect(summary.configured)
        #expect(summary.modes == ["api"])
    }

    @Test
    func `generic diagnose auth summary detects Neuralwatt environment credentials`() {
        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .neuralwatt,
            account: nil,
            config: nil,
            environment: [NeuralWattSettingsReader.apiKeyEnvironmentKey: "sk-test"],
            settings: nil)

        #expect(summary.configured)
        #expect(summary.modes == ["api"])
    }

    @Test
    func `generic diagnose auth summary requires complete Bedrock credentials`() {
        let partial = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .bedrock,
            account: nil,
            config: ProviderConfig(id: .bedrock, apiKey: "access-only"),
            environment: [BedrockSettingsReader.accessKeyIDKey: "access-only"],
            settings: nil)
        #expect(!partial.configured)
        #expect(partial.modes.isEmpty)

        let complete = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .bedrock,
            account: nil,
            config: nil,
            environment: [
                BedrockSettingsReader.accessKeyIDKey: "access",
                BedrockSettingsReader.secretAccessKeyKey: "secret",
            ],
            settings: nil)
        #expect(complete.configured)
        #expect(complete.modes == ["api"])
    }

    @Test
    func `generic diagnose auth summary does not assume ambient credentials`() {
        let summary = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .codex,
            account: nil,
            config: nil,
            environment: [:],
            settings: nil)

        #expect(!summary.configured)
        #expect(summary.modes.isEmpty)
    }

    @Test
    func `diagnose auth summary reports a stored Raycast sign-in`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexBarDiagnoseRaycast-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let credentialsURL = root.appendingPathComponent("oauth_creds.json")
        let environment = [RaycastOAuthConfig.credentialsPathEnvironmentKey: credentialsURL.path]
        let cookieConfig = ProviderConfig(id: .raycast, cookieHeader: "__raycast_session=fixture")

        let signedOut = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .raycast, account: nil, config: nil, environment: environment, settings: nil)
        #expect(!signedOut.configured)
        #expect(signedOut.modes.isEmpty)
        let cookieOnly = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .raycast, account: nil, config: cookieConfig, environment: environment, settings: nil)
        #expect(cookieOnly.modes == ["web"])

        try RaycastOAuthCredentialsStore(fileURL: credentialsURL).save(RaycastOAuthCredentials(
            accessToken: "fixture-access",
            refreshToken: "fixture-refresh",
            expiresAt: nil,
            scope: nil,
            username: nil,
            email: nil,
            name: nil))
        let signedIn = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .raycast, account: nil, config: nil, environment: environment, settings: nil)
        #expect(signedIn.configured)
        #expect(signedIn.modes == ["oauth"])
        let both = CodexBarCLI._diagnosticAuthSummaryForTesting(
            provider: .raycast, account: nil, config: cookieConfig, environment: environment, settings: nil)
        #expect(both.modes == ["oauth", "web"])
    }
}
