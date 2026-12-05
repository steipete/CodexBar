import CodexBarCore
import Foundation

@MainActor
extension StatusItemController {
    func runRaycastLoginFlow(session: RaycastAccountSession) async {
        let store = self.store
        let phaseHandler: @Sendable (RaycastLoginRunner.Phase) -> Void = { [weak self] phase in
            Task { @MainActor in
                switch phase {
                case .waitingBrowser:
                    self?.loginPhase = .waitingBrowser
                }
            }
        }
        let result = await RaycastLoginRunner.run(
            credentialsStore: session.store,
            onPhaseChange: phaseHandler)
        {
            Task { @MainActor in
                session.reload()
                await store.refresh()
                CodexBarLog.logger(LogCategories.login).info("Auto-refreshed after Raycast auth")
            }
        }
        guard !Task.isCancelled else { return }
        self.loginPhase = .idle
        self.presentRaycastLoginResult(result)
        let outcome = self.describe(result.outcome, accountLabel: "identity")
        self.loginLogger.info("Raycast login", metadata: ["outcome": outcome])
        if case .success = result.outcome {
            self.postLoginNotification(for: .raycast)
        }
    }
}
