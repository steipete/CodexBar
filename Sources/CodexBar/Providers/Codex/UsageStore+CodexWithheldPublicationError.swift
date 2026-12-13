import CodexBarCore
import Foundation

extension UsageStore {
    func clearCodexFetchErrorAfterWithheldPublication(
        success: ProviderFetchResult,
        expectedGuard: CodexAccountScopedRefreshGuard,
        generation: UInt64)
    {
        guard !Task.isCancelled,
              !Self.isCodexPATResult(success),
              self.isCurrentProviderRefreshGeneration(.codex, generation: generation),
              self.shouldApplyCodexUsageResult(expectedGuard: expectedGuard, usage: success.usage.scoped(to: .codex))
        else { return }
        let visibleAccounts = self.freshCodexVisibleAccountsForSnapshotHydration()
        let matches = visibleAccounts.filter {
            $0.isActive && Self.codexScopedRefreshGuardsMatchAccount(
                expectedGuard, Self.codexScopedRefreshGuard(for: $0))
        }
        guard matches.count == 1, let account = matches.first else { return }

        self.recordCodexWithheldFetchSuccess()
        func matchesOwner(_ row: CodexAccountUsageSnapshot) -> Bool {
            row.id == account.id && Self.codexScopedRefreshGuardsMatchAccount(
                expectedGuard, Self.codexScopedRefreshGuard(for: row.account))
        }
        if let index = self.codexAccountSnapshots.firstIndex(where: matchesOwner) {
            self.codexAccountSnapshots[index] = Self.clearingCodexConnectivityError(self.codexAccountSnapshots[index])
        }
        // Single-account refresh empties the in-memory rows; amend disk without losing preserved data or siblings.
        guard let snapshotStore = self.codexAccountUsageSnapshotStore else { return }
        var persisted = snapshotStore.load(for: visibleAccounts)
        guard let index = persisted.firstIndex(where: matchesOwner), let error = persisted[index].error,
              Self.shouldPreserveCodexAccountSnapshotOnFailure(error)
        else { return }
        persisted[index].error = nil
        snapshotStore.store(persisted)
    }

    func recordCodexWithheldFetchSuccess() {
        // Failure suppression tracks successful fetches, even when quota publication is withheld.
        self.failureGates[.codex]?.recordSuccess()
        if let error = self.errors[.codex], Self.shouldPreserveCodexAccountSnapshotOnFailure(error) {
            self.errors[.codex] = nil
        }
    }

    static func clearingCodexConnectivityError(_ record: CodexAccountUsageSnapshot) -> CodexAccountUsageSnapshot {
        guard let error = record.error, shouldPreserveCodexAccountSnapshotOnFailure(error) else { return record }
        var updated = record
        updated.error = nil
        return updated
    }
}
