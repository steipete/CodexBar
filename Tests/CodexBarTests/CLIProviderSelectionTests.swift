import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIProviderSelectionTests {
    @Test
    func `help includes gemini and all`() {
        let usage = CodexBarCLI.usageHelp(version: "0.0.0")
        let root = CodexBarCLI.rootHelp(version: "0.0.0")
        let expectedProviders = [
            "--provider codex|",
            "|claude|",
            "|factory|",
            "|zai|",
            "|cursor|",
            "|gemini|",
            "|antigravity|",
            "|copilot|",
            "|synthetic|",
            "|kiro|",
            "|warp|",
            "|ollama|",
            "|devpass|",
            "|atlascloud|",
            "|vercel|",
            "|llmman|",
            "|aixy|",
            "|raycast|",
            "|xkiro|",
            "|museai|",
            "|lithosai|",
            "|workbuddy|",
            "|tavily|",
            "|linkup|",
            "|tinyapi|",
            "|exa|",
            "|cosmic|",
            "|aerostack|",
            "|sailresearch|",
            "|sofya|",
            "|fal|",
            "|flora|",
            "|parallel|",
            "|siliconflow|",
            "|claudeplatform|",
            "|munito|",
            "|soniox|",
            "|traecn|",
            "|chatbox|",
            "|abliteration|",
            "|tripo|",
            "|googledeveloper|",
            "|trustedrouter|",
            "|morse|",
            "|meshy|",
            "|higgsfield|",
            "|googleaiultra|",
            "|lumo|",
            "|opengateway|",
            "|architectinference|",
            "|both|",
            "|all]",
        ]
        for provider in expectedProviders {
            #expect(usage.contains(provider))
            #expect(root.contains(provider))
        }
        #expect(usage.contains("--json"))
        #expect(root.contains("--json"))
        #expect(usage.contains("--json-only"))
        #expect(root.contains("--json-only"))
        #expect(usage.contains("--json-output"))
        #expect(root.contains("--json-output"))
        #expect(usage.contains("--log-level"))
        #expect(root.contains("--log-level"))
        #expect(usage.contains("--verbose"))
        #expect(root.contains("--verbose"))
        #expect(usage.contains("codexbar usage --provider gemini"))
        #expect(usage.contains("codexbar usage --format json --provider all --pretty"))
        #expect(root.contains("codexbar --provider gemini"))
    }

    @Test
    func `help mentions source flag`() {
        let usage = CodexBarCLI.usageHelp(version: "0.0.0")
        let root = CodexBarCLI.rootHelp(version: "0.0.0")

        func tokens(_ text: String) -> [String] {
            let split = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]|,"))
            return text.components(separatedBy: split).filter { !$0.isEmpty }
        }

        #expect(usage.contains("--source"))
        #expect(root.contains("--source"))
        #expect(usage.contains("--web-timeout"))
        #expect(usage.contains("--web-debug-dump-html"))
        #expect(!tokens(usage).contains("--web"))
        #expect(!tokens(root).contains("--web"))
        #expect(!tokens(usage).contains("--claude-source"))
        #expect(!tokens(root).contains("--claude-source"))
    }

    @Test
    func `help advertises the toon output format`() {
        let usage = CodexBarCLI.usageHelp(version: "0.0.0")
        let root = CodexBarCLI.rootHelp(version: "0.0.0")

        #expect(usage.contains("--format text|json|toon"))
        #expect(root.contains("--format text|json|toon"))
        #expect(usage.contains("codexbar usage --format toon"))
        #expect(root.contains("codexbar --format toon"))
    }

    @Test(arguments: [
        ("gemini", [UsageProvider.codex, .claude], [UsageProvider.gemini]),
        (
            nil,
            [.codex, .claude, .zai, .cursor, .gemini, .antigravity, .factory, .copilot],
            [.codex, .claude, .zai, .cursor, .gemini, .antigravity, .factory, .copilot]),
        (nil, [.codex, .claude, .copilot], [.codex, .claude, .copilot]),
        (nil, [.codex, .claude], [.codex, .claude]),
        (nil, [.codex, .gemini], [.codex, .gemini]),
        ("kiro-cli", [.codex], [.kiro]),
        ("claude-platform", [.claude], [.claudeplatform]),
        (nil, [], []),
    ] as [(String?, [UsageProvider], [UsageProvider])])
    func `provider selection preserves overrides aliases and enabled providers`(
        rawOverride: String?, enabled: [UsageProvider], expected: [UsageProvider]) throws
    {
        let selection = try CodexBarCLI.providerSelection(rawOverride: rawOverride, enabled: enabled)
        #expect(selection.asList == expected)
    }

    @Test
    func `unknown explicit provider is an argument error naming the value`() {
        #expect {
            try CodexBarCLI.providerSelection(rawOverride: "not-a-real-provider", enabled: [.codex])
        } throws: { error in
            guard let error = error as? CLIArgumentError else { return false }
            return error.message == "unknown provider 'not-a-real-provider'"
        }
    }

    @Test
    func `unknown explicit provider does not fall back when nothing is enabled`() {
        #expect(throws: CLIArgumentError.self) {
            try CodexBarCLI.providerSelection(rawOverride: "nope", enabled: [])
        }
    }

    @Test
    func `both and all stay valid explicit selections`() throws {
        #expect(try CodexBarCLI.providerSelection(rawOverride: "both", enabled: []).asList.count >= 1)
        #expect(try CodexBarCLI.providerSelection(rawOverride: "ALL", enabled: [.codex]).asList.count > 1)
    }

    @Test
    func `default selection preserves a single enabled provider`() {
        #expect(CodexBarCLI.defaultProviderSelection(enabled: [.codex]).asList == [.codex])
    }
}
