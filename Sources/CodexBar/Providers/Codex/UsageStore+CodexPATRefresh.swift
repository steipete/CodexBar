import CodexBarCore
import Foundation

extension UsageStore {
    struct CodexRefreshOutcomeResolution {
        let provider: UsageProvider
        let initialOutcome: ProviderFetchOutcome
        let expectedGuard: CodexAccountScopedRefreshGuard?
        let previousSnapshot: UsageSnapshot?
        let previousSourceLabel: String?
        let missingWindowBackfillSnapshot: UsageSnapshot?
        let pendingWeeklyResetCandidate: CodexWeeklyResetPublicationCandidate?
        let fetchOutcome: @Sendable () async -> ProviderFetchOutcome
        let generation: UInt64
    }

    nonisolated static func isCodexPATOutcome(_ outcome: ProviderFetchOutcome) -> Bool {
        guard case let .success(result) = outcome.result else { return false }
        return self.isCodexPATResult(result)
    }

    nonisolated static func isCodexPATResult(_ result: ProviderFetchResult) -> Bool {
        result.strategyID == "codex.pat" || result.sourceLabel == "pat"
    }

    nonisolated static func codexPublicationRefreshOverrides(
        provider: UsageProvider,
        outcome: ProviderFetchOutcome,
        explicitPAT: Bool,
        expectedGuard: CodexAccountScopedRefreshGuard?,
        limitResetOwnerKey: CodexLimitResetOwnerKey?) -> (
        CodexAccountScopedRefreshGuard?,
        CodexLimitResetOwnerKey?)
    {
        if provider == .codex, self.isCodexPATOutcome(outcome) { return (nil, nil) }
        if explicitPAT, case .failure = outcome.result { return (nil, limitResetOwnerKey) }
        return (expectedGuard, limitResetOwnerKey)
    }

    func resolvedCodexRefreshOutcome(
        _ resolution: CodexRefreshOutcomeResolution) async -> ProviderFetchOutcome?
    {
        guard resolution.provider == .codex else { return resolution.initialOutcome }
        guard !Task.isCancelled,
              self.isCurrentProviderRefreshGeneration(.codex, generation: resolution.generation)
        else { return nil }
        func acceptsOwner(_ outcome: ProviderFetchOutcome) -> Bool {
            guard case let .success(result) = outcome.result, !Self.isCodexPATResult(result),
                  let expectedGuard = resolution.expectedGuard else { return true }
            if self.shouldApplyCodexUsageResult(expectedGuard: expectedGuard, usage: result.usage.scoped(to: .codex)) {
                return true
            }
            self.retireCodexStateIfRefreshOwnerChanged(
                expectedGuard: expectedGuard,
                generation: resolution.generation)
            return false
        }
        guard acceptsOwner(resolution.initialOutcome) else { return nil }
        let admission = await Self.codexOutcomeAdmittedForPublication(
            initialOutcome: resolution.initialOutcome,
            previousSnapshot: resolution.previousSnapshot,
            previousSourceLabel: resolution.previousSourceLabel,
            missingWindowBackfillSnapshot: resolution.missingWindowBackfillSnapshot,
            pendingCandidate: resolution.pendingWeeklyResetCandidate,
            fetchConfirmation: resolution.fetchOutcome)
        guard !Task.isCancelled,
              self.isCurrentProviderRefreshGeneration(.codex, generation: resolution.generation)
        else { return nil }
        self.persistCodexWeeklyResetPublicationCandidate(
            admission.pendingCandidate,
            expectedGuard: resolution.expectedGuard,
            previousSnapshot: resolution.previousSnapshot)
        guard let admittedOutcome = admission.outcome else {
            if let expectedGuard = resolution.expectedGuard {
                self.retireCodexStateIfRefreshOwnerChanged(
                    expectedGuard: expectedGuard,
                    generation: resolution.generation)
            }
            if let success = admission.withheldSuccess, let expectedGuard = resolution.expectedGuard {
                self.clearCodexFetchErrorAfterWithheldPublication(
                    success: success,
                    expectedGuard: expectedGuard,
                    generation: resolution.generation)
            }
            return nil
        }
        return acceptsOwner(admittedOutcome) ? admittedOutcome : nil
    }
}
