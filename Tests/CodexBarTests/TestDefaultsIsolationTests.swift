import Foundation
import Testing

struct TestDefaultsIsolationTests {
    @Test
    func `only preferences integration tests create real defaults suites`() throws {
        let directory = URL(filePath: #filePath).deletingLastPathComponent()
        let integrationTests: Set = [
            // Independent readers of the same temporary OAuth invalidation domain.
            "ClaudeOAuthCredentialsStoreNeverPromptCacheTests.swift",
            "ClaudeOAuthCredentialsStoreTests.swift",
            "ClaudeOAuthPendingCacheClearStoreTests.swift",
            // Sparkle reads preferences using its host bundle identifier.
            "UpdaterPreferenceSyncTests.swift",
        ]
        let files = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        let constructor = /\bUserDefaults\s*(?:\.init\s*)?\(\s*suiteName\s*:/
        for file in files where file.hasSuffix(".swift") && !integrationTests.contains(file) {
            let source = try String(contentsOf: directory.appending(path: file), encoding: .utf8)
            if source.contains("UserDefaults"), source.contains(constructor) {
                Issue.record("Use InMemoryUserDefaults or testSettingsStore in \(file)")
            }
        }
    }
}
