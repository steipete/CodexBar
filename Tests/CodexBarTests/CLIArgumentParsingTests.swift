import CodexBarCore
import Commander
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIArgumentParsingTests {
    @Test
    func `json shortcut does not enable json logs`() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--json"])

        #expect(parsed.flags.contains("jsonShortcut"))
        #expect(!parsed.flags.contains("jsonOutput"))
        #expect(CLIOutputPreferences.from(values: parsed).format == .json)
    }

    @Test
    func `json output flag enables json logs`() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--json-output"])

        #expect(parsed.flags.contains("jsonOutput"))
        #expect(!parsed.flags.contains("jsonShortcut"))
        #expect(CLIOutputPreferences.from(values: parsed).format == .text)
    }

    @Test
    func `log level and verbose are parsed`() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--log-level", "info", "--verbose"])

        #expect(parsed.flags.contains("verbose"))
        #expect(parsed.options["logLevel"] == ["info"])
    }

    @Test
    func `resolved log level defaults to error`() {
        #expect(CodexBarCLI.resolvedLogLevel(verbose: false, rawLevel: nil) == .error)
        #expect(CodexBarCLI.resolvedLogLevel(verbose: true, rawLevel: nil) == .debug)
        #expect(CodexBarCLI.resolvedLogLevel(verbose: false, rawLevel: "info") == .info)
    }

    @Test
    func `format option overrides json shortcut`() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--json", "--format", "text"])

        #expect(parsed.flags.contains("jsonShortcut"))
        #expect(parsed.options["format"] == ["text"])
        #expect(CLIOutputPreferences.from(values: parsed).format == .text)
    }

    @Test
    func `json only enables json format`() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--json-only"])

        #expect(parsed.flags.contains("jsonOnly"))
        #expect(!parsed.flags.contains("jsonOutput"))
        #expect(CLIOutputPreferences.from(values: parsed).format == .json)
    }

    @Test
    func `app auto verifier flag parses through the usage signature`() throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: ["--app-auto-verifier"])

        #expect(parsed.flags.contains("appAutoVerifier"))
    }

    @Test(arguments: [
        ["--app-auto-verifier", "--account", "Configured"],
        ["--app-auto-verifier", "--account-index", "1"],
        ["--app-auto-verifier", "--all-accounts"],
    ])
    func `app auto verifier rejects account overrides`(arguments: [String]) throws {
        let signature = CommandSignature.describe(UsageOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: arguments)
        let selection = try CodexBarCLI.decodeTokenAccountSelection(from: parsed)

        #expect(parsed.flags.contains("appAutoVerifier"))
        #expect(CodexBarCLI.appAutoVerifierArgumentError(
            enabled: true,
            providers: [.claude],
            sourceMode: .auto,
            tokenSelection: selection) != nil)
    }

    @Test
    func `diagnose accepts json output flag but discards provider logs`() throws {
        let signature = CommandSignature.describe(DiagnoseOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: [
            "--provider", "minimax",
            "--format", "json",
            "--json-output",
        ])

        #expect(parsed.flags.contains("jsonOutput"))
        let config = CodexBarCLI.loggingConfiguration(path: ["diagnose"], values: parsed)
        switch config.destination {
        case .discard:
            break
        case .stderr, .oslog:
            Issue.record("diagnose should not emit provider logs beside the safe JSON export")
        }
    }

    @Test
    func `diagnose accepts explicit redact and output path`() throws {
        let signature = CommandSignature.describe(DiagnoseOptions()).flattened()
        let parser = CommandParser(signature: signature)
        let parsed = try parser.parse(arguments: [
            "--provider", "minimax",
            "--format", "json",
            "--redact",
            "--output", "diagnostic.json",
        ])

        #expect(parsed.flags.contains("redact"))
        #expect(parsed.options["output"] == ["diagnostic.json"])
    }

    @Test
    func `Claude OAuth usage does not detect CLI version`() {
        #expect(!CodexBarCLI.shouldDetectVersion(
            provider: .claude,
            result: self.makeResult(kind: .oauth)))
        #expect(CodexBarCLI.shouldDetectVersion(
            provider: .claude,
            result: self.makeResult(kind: .cli)))
        #expect(CodexBarCLI.shouldDetectVersion(
            provider: .codex,
            result: self.makeResult(kind: .oauth)))
    }

    @Test
    func `cards request no post-fetch CLI version probes`() {
        let result = self.makeResult(kind: .cli)
        let layouts: [CLICardLayout] = [.grid, .brief]
        let probes = layouts.filter {
            CodexBarCLI.shouldDetectVersion(provider: .claude, result: result, cardLayout: $0)
        }
        #expect(probes.isEmpty)
    }

    private func makeResult(kind: ProviderFetchKind) -> ProviderFetchResult {
        ProviderFetchResult(
            usage: UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 0)),
            credits: nil,
            dashboard: nil,
            sourceLabel: "test",
            strategyID: "test",
            strategyKind: kind)
    }
}
