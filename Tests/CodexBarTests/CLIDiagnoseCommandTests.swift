import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIDiagnoseCommandTests {
    @Test
    func `diagnose uses complete provider credentials and emits only mode names`() throws {
        func check(
            _ provider: UsageProvider,
            _ environment: [String: String],
            _ modes: [String],
            config: ProviderConfig? = nil) throws
        {
            let summary = CodexBarCLI.diagnosticAuthSummary(
                provider: provider, account: nil, config: config, environment: environment, settings: nil)
            #expect(summary.configured == !modes.isEmpty)
            #expect(summary.modes == modes)
            let json = try JSONEncoder().encode(summary)
            let text = try #require(String(data: json, encoding: .utf8))
            #expect(!text.contains("fixture"))
        }

        try check(.doubao, ["VOLC_ACCESSKEY": "fixture", "VOLC_SECRETKEY": "fixture"], ["api"])
        try check(.doubao, [:], [], config: ProviderConfig(id: .doubao, apiKey: "AKLT-fixture"))
        try check(.deepseek, ["DEEPSEEK_USER_TOKEN": "fixture"], ["web"])
        try check(.deepseek, ["DEEPSEEK_API_KEY": "fixture", "DEEPSEEK_PLATFORM_TOKEN": "fixture"], ["api", "web"])
        try check(.longcat, ["longcat_manual_cookie": "session=fixture"], ["web"])
        try check(.alibaba, ["ALIBABA_CODING_PLAN_COOKIE": "session=fixture"], ["web"])
        try check(.stepfun, ["STEPFUN_USERNAME": "fixture", "STEPFUN_PASSWORD": "fixture"], ["web"])
        try check(.stepfun, ["STEPFUN_USERNAME": "fixture"], [])
        try check(.stepfun, [:], ["web"], config: ProviderConfig(id: .stepfun, region: "fixture"))
        try check(.stepfun, [:], [], config: ProviderConfig(id: .stepfun, apiKey: "fixture"))
    }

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

        let summary = CodexBarCLI.diagnosticAuthSummary(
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

        let summary = CodexBarCLI.diagnosticAuthSummary(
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
        let summary = CodexBarCLI.diagnosticAuthSummary(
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
        let summary = CodexBarCLI.diagnosticAuthSummary(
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
        let summary = CodexBarCLI.diagnosticAuthSummary(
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
        let summary = CodexBarCLI.diagnosticAuthSummary(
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
        let partial = CodexBarCLI.diagnosticAuthSummary(
            provider: .bedrock,
            account: nil,
            config: ProviderConfig(id: .bedrock, apiKey: "access-only"),
            environment: [BedrockSettingsReader.accessKeyIDKey: "access-only"],
            settings: nil)
        #expect(!partial.configured)
        #expect(partial.modes.isEmpty)

        let complete = CodexBarCLI.diagnosticAuthSummary(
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
        let summary = CodexBarCLI.diagnosticAuthSummary(
            provider: .codex,
            account: nil,
            config: nil,
            environment: [:],
            settings: nil)

        #expect(!summary.configured)
        #expect(summary.modes.isEmpty)
    }
}
