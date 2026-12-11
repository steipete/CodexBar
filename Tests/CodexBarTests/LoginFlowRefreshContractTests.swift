import CodexBarCore
import Testing
@testable import CodexBar

/// `startLoginFlow` runs the post-login refresh as a user-initiated request only when the provider flow
/// returns `true`. A user-initiated request replaces in-flight refreshes; a background one coalesces into
/// them and can republish data fetched with the previous credentials.
@MainActor
@Suite(.serialized)
struct LoginFlowRefreshContractTests {
    private func makeStore(suite: String) -> (SettingsStore, UsageFetcher, UsageStore) {
        let settings = testSettingsStore(suiteName: "LoginFlowRefreshContractTests-\(suite)")
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.providerDetectionCompleted = true
        let fetcher = UsageFetcher()
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        return (settings, fetcher, store)
    }

    @Test
    func `successful Antigravity login asks for the user initiated refresh`() async {
        let (settings, fetcher, store) = self.makeStore(suite: "antigravity-success")
        await withStatusItemControllerForTesting(store: store, settings: settings, fetcher: fetcher) { controller in
            let didLogin = await controller.runAntigravityLoginFlow { onPhaseChange, onCredentialsCreated in
                onPhaseChange(.waitingBrowser)
                onCredentialsCreated()
                await Task.yield()
                return AntigravityLoginRunner.Result(outcome: .success("person@example.com"))
            }
            #expect(didLogin)
            #expect(controller.loginPhase == .idle)
        }
    }

    @Test
    func `cancelled Antigravity login does not request a refresh`() async {
        let (settings, fetcher, store) = self.makeStore(suite: "antigravity-cancel")
        await withStatusItemControllerForTesting(store: store, settings: settings, fetcher: fetcher) { controller in
            let didLogin = await controller.runAntigravityLoginFlow { _, _ in
                AntigravityLoginRunner.Result(outcome: .cancelled)
            }
            #expect(!didLogin)
        }
    }

    #if DEBUG
    @Test
    func `Codex login requests a refresh only on success`() async {
        let (settings, fetcher, store) = self.makeStore(suite: "codex")
        await withStatusItemControllerForTesting(store: store, settings: settings, fetcher: fetcher) { controller in
            controller._test_codexAmbientLoginRunnerOverride = { _ in
                CLILoginRunner.Result(outcome: .cancelled, output: "")
            }
            #expect(await controller.runCodexLoginFlow() == false)

            controller._test_codexAmbientLoginRunnerOverride = { _ in
                CLILoginRunner.Result(outcome: .success, output: "Successfully logged in")
            }
            #expect(await controller.runCodexLoginFlow())
        }
    }
    #endif
}
