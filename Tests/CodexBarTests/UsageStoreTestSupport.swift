import CodexBarCore
import Foundation
@testable import CodexBar

extension UsageStore {
    var codexSessionQuotaBaselineRequired: Bool {
        self.codexSessionQuotaBaselineRequirement != nil
    }

    func enabledFirstPartyProvidersForBackgroundWork() -> [UsageProvider] {
        self.enabledProvidersForBackgroundWork().compactMap(\.firstPartyProvider)
    }

    var deepseekProfileTransitionSnapshot: UsageSnapshot? {
        self.deepseekProfileTransition?.snapshot
    }

    var userFacingLastOpenAIDashboardError: String? {
        CodexUIErrorMapper.userFacingMessage(self.lastOpenAIDashboardError)
    }

    func _setSnapshotForTesting(_ snapshot: UsageSnapshot?, provider: UsageProvider) {
        self.snapshots[provider.instanceID] = snapshot?.scoped(to: provider)
    }

    func _setTokenSnapshotForTesting(_ snapshot: CostUsageTokenSnapshot?, provider: UsageProvider) {
        if let snapshot {
            self.publishTokenSnapshot(snapshot, for: provider)
            if Self.usesSpendDashboardIndependentTokenSnapshot(provider) {
                self._setSpendDashboardTokenSnapshotForTesting(snapshot, for: provider)
            }
        } else {
            self.clearTokenSnapshot(for: provider)
            if Self.usesSpendDashboardIndependentTokenSnapshot(provider) {
                self.clearSpendDashboardTokenSnapshot(for: provider)
            }
        }
    }

    func _setKnownLimitsAvailabilityForTesting(
        _ availability: UsageLimitsAvailability?,
        provider: UsageProvider)
    {
        self.knownLimitsAvailabilityByProvider[provider.instanceID] = availability
    }

    func _setCodexHistoricalDatasetForTesting(_ dataset: CodexHistoricalDataset?, accountKey: String? = nil) {
        self.codexHistoricalDataset = dataset
        self.codexHistoricalDatasetAccountKey = accountKey
        self.historicalPaceRevision += 1
    }

    /// Cancels the one-shot persisted plan-utilization load and treats the
    /// in-memory dictionary as "loaded" so callers can assign state directly
    /// without racing the background decode. Used by test helpers that
    /// intentionally seed history from scratch.
    func _cancelPlanUtilizationHistoryLoadForTesting() {
        self.planUtilizationHistoryLoadTask?.cancel()
        self.planUtilizationHistoryLoadTask = nil
        self.planUtilizationHistoryLoaded = true
    }

    /// Awaits the background plan-utilization load task to completion. Used
    /// by tests that write history files to disk before constructing
    /// `UsageStore` and then expect the dictionary to be populated by the
    /// time assertions run.
    func _waitForPlanUtilizationHistoryLoadForTesting() async {
        await self.planUtilizationHistoryLoadTask?.value
    }
}
