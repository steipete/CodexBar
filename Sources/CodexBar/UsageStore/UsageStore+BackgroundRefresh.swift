import CodexBarCore
import Foundation

@MainActor
extension UsageStore {
    struct ProviderPublicationRevision: Equatable {
        let cleanupRevision: UInt64
        let enablementRevision: UInt64
    }

    /// Invalidates in-flight provider work and clears its transient runtime/UI state.
    /// Settings, token-account configuration, historical datasets, credits/dashboard caches,
    /// and disk-backed Codex account snapshots intentionally remain owned by their existing lifetimes.
    func clearProviderState(_ provider: UsageProvider) {
        self.invalidateProviderRefreshRequests(provider)
        self.clearProviderRuntimeState(provider)
    }

    /// Cancels and retires in-flight work without clearing the provider's current presentation state.
    func invalidateProviderRefreshRequests(_ provider: UsageProvider) {
        self.providerRefreshCoordinator.invalidateRequests(for: provider.instanceID)
    }

    /// The active refresh uses this when it discovers its own provider is disabled. Its replacing
    /// request already invalidated predecessors, so canceling the current coordinator state here
    /// would make it cancel itself before its waiters can drain.
    func clearProviderRuntimeState(_ provider: UsageProvider) {
        let id = provider.instanceID
        self.invalidateGenericWidgetUsage(for: provider)
        self.providerCleanupRevisions[id, default: 0] &+= 1
        // Even removing a missing key from an observable collection wakes menu and icon observers.
        if self.refreshingProviders.contains(id) { self.refreshingProviders.remove(id) }
        if self.snapshots[id] != nil { self.snapshots[id] = nil }
        self.lastKnownResetSnapshots[id] = nil
        if self.errors[id] != nil { self.errors[id] = nil }
        if self.diagnostics[id] != nil { self.diagnostics[id] = nil }
        // Provider-specific by design: disabling clears each provider's app-owned transient account/session state.
        if provider == .deepseek {
            self.clearDeepSeekProfileTransition()
        }
        if provider == .gemini {
            self.clearGeminiConsumerTierDeprecationObservation()
        }
        if self.knownLimitsAvailabilityByProvider[id] != nil { self.knownLimitsAvailabilityByProvider[id] = nil }
        if self.lastSourceLabels[id] != nil { self.lastSourceLabels[id] = nil }
        if self.lastFetchAttempts[id] != nil { self.lastFetchAttempts[id] = nil }
        if self.accountSnapshots[id] != nil { self.accountSnapshots[id] = nil }
        if self.widgetVerifiedTokenSnapshots.removeValue(forKey: provider) != nil {
            self.widgetAccountSnapshotStore?.save(self.widgetVerifiedTokenSnapshots)
        }
        if self.tokenAccountLiveStateProviders.contains(id) { self.tokenAccountLiveStateProviders.remove(id) }
        if provider == .codex {
            self.codexWeeklyResetFollowUps.values.forEach { $0.task.cancel() }
            self.codexWeeklyResetFollowUps.removeAll()
            if !self.codexAccountSnapshots.isEmpty { self.codexAccountSnapshots = [] }
            self.lastCodexUsagePublicationGuard = nil
        }
        if provider == .kilo, !self.kiloScopeSnapshots.isEmpty {
            self.kiloScopeSnapshots = []
        }
        if provider == .claude {
            self.widgetUsagePreservationBlockedProviders.insert(id)
            self.clearClaudeSwapAccountState()
        }
        if self.tokenSnapshotPublications[id] != nil { self.clearTokenSnapshot(for: provider) }
        if self.spendDashboardTokenPublications[id] != nil {
            self.clearSpendDashboardTokenSnapshot(for: provider)
        }
        if self.tokenErrors[id] != nil { self.tokenErrors[id] = nil }
        if self.providerStorageFootprints[id] != nil { self.providerStorageFootprints[id] = nil }
        self.failureGates[id]?.reset()
        self.tokenFailureGates[id]?.reset()
        self.clearProviderStatus(id)
        self.clearSessionQuotaTransitionState(provider: provider)
        self.predictivePaceWarningNotifiedKeys = self.predictivePaceWarningNotifiedKeys
            .filter { $0.provider != provider }
        self.quotaWarningState = self.quotaWarningState.filter { $0.key.provider != id }
        self.lastTokenFetchAt.removeValue(forKey: id)
        self.lastTokenFetchScope.removeValue(forKey: id)
        self.tokenFetchFailureCooldowns.removeValue(forKey: id)
    }

    func providerPublicationRevision(for provider: UsageProvider) -> ProviderPublicationRevision {
        ProviderPublicationRevision(
            cleanupRevision: self.providerCleanupRevisions[provider.instanceID, default: 0],
            enablementRevision: self.settings.providerEnablementRevision(for: provider))
    }

    func providerPublicationRevisionIsCurrent(
        _ revision: ProviderPublicationRevision,
        for provider: UsageProvider) -> Bool
    {
        self.providerPublicationRevision(for: provider) == revision
    }

    func clearDisabledProviderState(enabledProviders: Set<ProviderInstanceID>) {
        for provider in UsageProvider.allCases where !enabledProviders.contains(provider.instanceID) {
            self.retireCredentialNotifications(provider: provider)
            if self.currentProviderRefreshAllowsDisabledPublication(provider) {
                self.clearProviderRuntimeState(provider)
            } else {
                self.clearProviderState(provider)
            }
        }
        let dynamicIDs = Set(self.snapshots.keys)
            .union(self.errors.keys)
            .union(self.lastSourceLabels.keys)
            .union(self.refreshingProviders)
            .filter { $0.activeFirstPartyProvider == nil }
        for instanceID in dynamicIDs where !enabledProviders.contains(instanceID) {
            self.clearUserPluginState(instanceID)
        }
    }

    func clearUnavailableProviderState(
        displayEnabledProviders: Set<ProviderInstanceID>,
        availableProviders: Set<ProviderInstanceID>)
    {
        for instanceID in displayEnabledProviders where !availableProviders.contains(instanceID) {
            guard let provider = instanceID.activeFirstPartyProvider else { continue }
            self.clearProviderState(provider)
        }
    }
}
