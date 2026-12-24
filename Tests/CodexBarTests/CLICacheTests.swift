import Commander
import Testing
@testable import CodexBarCLI

struct CLICacheTests {
    @Test
    func `cache clear parses cookies provider flags`() throws {
        let parser = CommandParser(signature: CommandSignature.describe(CacheOptions()).flattened())
        let parsed = try parser.parse(arguments: ["--cookies", "--provider", "claude", "--json"])

        #expect(parsed.flags.contains("cookies"))
        #expect(parsed.flags.contains("jsonShortcut"))
        #expect(parsed.options["provider"] == ["claude"])
        #expect(CLIOutputPreferences.from(values: parsed).format == .json)
    }

    @Test
    func `provider scope is rejected for cost clearing`() {
        #expect(CodexBarCLI.cacheClearProviderScopeError(rawProvider: nil, clearCost: true) == nil)
        #expect(CodexBarCLI.cacheClearProviderScopeError(rawProvider: "claude", clearCost: false) == nil)
        #expect(CodexBarCLI.cacheClearProviderScopeError(rawProvider: "claude", clearCost: true)?
            .contains("--provider only scopes cookie caches") == true)
    }

    @Test
    func `cache help documents provider as cookie scoped`() {
        let help = CodexBarCLI.cacheHelp(version: "0.0.0")

        #expect(help.contains("Only readable Codex sessions can be reindexed, including compressed rollouts."))
        #expect(help.contains("--provider with --cookies"))
        #expect(help.contains("codexbar cache clear --cookies --provider claude"))
    }
}
