import CodexBarCore

typealias AntigravityLoginFlowRunner = (
    _ onPhaseChange: @escaping @Sendable (AntigravityLoginRunner.Phase) -> Void,
    _ onCredentialsCreated: @escaping @Sendable () -> Void) async -> AntigravityLoginRunner.Result

@MainActor
extension StatusItemController {
    /// - Returns: Whether the caller should run the user-initiated post-login refresh.
    func runAntigravityLoginFlow() async -> Bool {
        await self.runAntigravityLoginFlow(loginRunner: { onPhaseChange, onCredentialsCreated in
            await AntigravityLoginRunner.run(
                onPhaseChange: onPhaseChange,
                onCredentialsCreated: onCredentialsCreated)
        })
    }

    func runAntigravityLoginFlow(loginRunner: AntigravityLoginFlowRunner) async -> Bool {
        // Stop older refreshes (started with the previous or missing credentials) from publishing while the
        // interactive login replaces the account. The refresh itself runs afterwards from `startLoginFlow` as a
        // user-initiated request, so it replaces in-flight work instead of coalescing into it.
        self.store.invalidateProviderRefreshRequests(.antigravity)
        let phaseHandler: @Sendable (AntigravityLoginRunner.Phase) -> Void = { [weak self] phase in
            Task { @MainActor in
                switch phase {
                case .waitingBrowser:
                    self?.loginPhase = .waitingBrowser
                }
            }
        }
        let onCredentialsCreated: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if let credentials = try? AntigravityOAuthCredentialsStore().load() {
                    self.store.settings.upsertAntigravityOAuthAccount(credentials)
                }
                self.store.invalidateProviderRefreshRequests(.antigravity)
            }
        }
        let result = await loginRunner(phaseHandler, onCredentialsCreated)
        guard !Task.isCancelled else { return false }
        self.loginPhase = .idle
        self.presentAntigravityLoginResult(result)
        let outcome = self.describe(result.outcome)
        self.loginLogger.info("Antigravity login", metadata: ["outcome": outcome])
        guard result.requestsPostLoginRefresh else { return false }
        self.postLoginNotification(for: .antigravity)
        return true
    }
}

extension AntigravityLoginRunner.Result {
    /// Whether `startLoginFlow` should run its user-initiated post-login refresh for this outcome.
    var requestsPostLoginRefresh: Bool {
        if case .success = self.outcome { return true }
        return false
    }
}
