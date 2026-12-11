import CodexBarCore

@MainActor
extension StatusItemController {
    /// - Returns: Whether the caller should run the user-initiated post-login refresh.
    func runCodexLoginFlow() async -> Bool {
        // This menu action still follows the ambient Codex login behavior. Managed-account authentication is
        // implemented separately, but wiring add/switch/re-auth UI through that service needs its own account-aware
        // flow so this entry point does not silently change what "Switch Account" means for existing users.
        self.codexAccountPromotionCoordinator.setLiveReauthenticationInProgress(true)
        defer {
            self.codexAccountPromotionCoordinator.setLiveReauthenticationInProgress(false)
        }
        #if DEBUG
        let result =
            if let override = self._test_codexAmbientLoginRunnerOverride {
                await override(120)
            } else {
                await CodexLoginRunner.run(timeout: 120)
            }
        #else
        let result = await CodexLoginRunner.run(timeout: 120)
        #endif
        guard !Task.isCancelled else { return false }
        self.loginPhase = .idle
        self.presentCodexLoginResult(result)
        let outcome = self.describe(result.outcome)
        let length = result.output.count
        self.loginLogger.info("Codex login", metadata: ["outcome": outcome, "length": "\(length)"])
        guard result.requestsPostLoginRefresh else { return false }
        self.postLoginNotification(for: .codex)
        return true
    }
}

extension CLILoginRunner.Result {
    /// Whether `startLoginFlow` should run its user-initiated post-login refresh for this outcome.
    var requestsPostLoginRefresh: Bool {
        self.outcome == .success
    }
}
