import Foundation
import Testing
@testable import CodexBarCore

@Suite(CodexCredentialFixtures())
struct CodexOAuthConfigTests {
    @Test(arguments: ["#", "# ", "  # ", "\t# "])
    func `ignores commented chat GPT base URL`(prefix: String) {
        let config = "\(prefix)chatgpt_base_url = \"http://127.0.0.1:8788/backend-api/\"\n"
        let home = CodexCredentialFixtures.root.appendingPathComponent("commented-base-url-\(UUID().uuidString)")
        let url = CodexOAuthUsageFetcher.resolveUsageURL(
            env: ["CODEX_HOME": home.path],
            configContents: config)
        #expect(url.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
    }

    @Test
    func `uses active chat GPT base URL after commented override`() {
        let config = """
        # chatgpt_base_url = "http://127.0.0.1:8788/backend-api/"
        chatgpt_base_url = "https://proxy.example/backend-api/" # Active override
        """
        let url = CodexOAuthUsageFetcher.resolveUsageURL(configContents: config)
        #expect(url.absoluteString == "https://proxy.example/backend-api/wham/usage")
    }

    @Test
    func `uses only the root chat GPT base URL`() {
        let home = CodexCredentialFixtures.root.appendingPathComponent("table-base-url-\(UUID().uuidString)")
        let profileOnly = """
        model_provider = "openai"

        [profiles.proxy]
        chatgpt_base_url = "https://proxy.example/backend-api/"
        """
        let profileURL = CodexOAuthUsageFetcher.resolveUsageURL(
            env: ["CODEX_HOME": home.path],
            configContents: profileOnly)
        #expect(profileURL.absoluteString == "https://chatgpt.com/backend-api/wham/usage")

        let rootAndProfile = """
        chatgpt_base_url = "https://proxy.example/backend-api/"

        [profiles.local]
        chatgpt_base_url = "http://127.0.0.1:8788/backend-api/"
        """
        let rootURL = CodexOAuthUsageFetcher.resolveUsageURL(
            env: ["CODEX_HOME": home.path],
            configContents: rootAndProfile)
        #expect(rootURL.absoluteString == "https://proxy.example/backend-api/wham/usage")
    }

    @Test
    func `reads the base URL after instructions that look like a table`() {
        let config = """
        developer_instructions = \"""
        [not_a_table]
        chatgpt_base_url = "http://127.0.0.1:8788/backend-api/"
        \"""
        chatgpt_base_url = "https://proxy.example/backend-api/"
        """
        let url = CodexOAuthUsageFetcher.resolveUsageURL(configContents: config)
        #expect(url.absoluteString == "https://proxy.example/backend-api/wham/usage")
    }

    @Test(arguments: [false, true])
    func `loads only active base URL overrides from config file`(hasOverride: Bool) throws {
        let home = CodexCredentialFixtures.root
        var config = "# chatgpt_base_url = \"http://127.0.0.1:8788/backend-api/\"\n"
        if hasOverride {
            config += "chatgpt_base_url = 'https://proxy.example/backend-api/' # Active override\n"
        }
        try config.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let url = CodexOAuthUsageFetcher.resolveUsageURL(env: ["CODEX_HOME": home.path])
        let base = hasOverride ? "https://proxy.example" : "https://chatgpt.com"
        #expect(url.absoluteString == "\(base)/backend-api/wham/usage")
    }
}
