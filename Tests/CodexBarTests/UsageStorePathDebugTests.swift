import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct UsageStorePathDebugTests {
    @Test
    func `path diagnostics stay unloaded until requested`() async {
        let suite = "UsageStorePathDebugTests-path"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        let store = testUsageStore(settings: settings)

        let diagnosticsWereLoaded = store.pathDebugInfo != .empty
        #expect(!diagnosticsWereLoaded)
        var loads = 0
        let snapshot = PathDebugSnapshot(
            codexBinary: "/synthetic/bin/codex",
            claudeBinary: nil,
            geminiBinary: nil,
            effectivePATH: "/synthetic/bin:/usr/bin",
            loginShellPATH: "/synthetic/bin")
        await store.refreshPathDebugInfo {
            loads += 1
            return snapshot
        }
        #expect(loads == 1)
        #expect(store.pathDebugInfo == snapshot)
    }

    @Test
    func `deepseek debug log includes selected token account`() async {
        let suite = "UsageStorePathDebugTests-deepseek-debug-token-account"
        let settings = testSettingsStore(suiteName: suite, userDefaults: InMemoryUserDefaults())
        settings.addTokenAccount(provider: .deepseek, label: "Primary", token: "sk-deepseek-test")
        let store = testUsageStore(settings: settings, environmentBase: [:])

        let debugLog = await store.debugLog(for: UsageProvider.deepseek)

        #expect(debugLog == "DEEPSEEK_API_KEY=present source=settings-token-account")
    }
}
