import CodexBarCore
import Foundation

extension UsageStore {
    func clearProviderStatus(_ id: ProviderInstanceID) {
        if self.statuses[id] != nil { self.statuses[id] = nil }
        if self.statusComponents[id] != nil { self.statusComponents[id] = nil }
    }

    func refreshProviderStatus(_ provider: UsageProvider) async {
        guard self.settings.statusChecksEnabled else { return }
        // Provider-specific by design: Antigravity statusLine reads suppress public status polling.
        if provider == .antigravity, self.settings.antigravityUsageDataSource == .statusline {
            self.clearProviderStatus(provider.instanceID)
            return
        }
        guard let meta = self.providerMetadata[provider] else { return }
        let publicationRevision = self.providerPublicationRevision(for: provider)
        self.providerStatusRequestGeneration &+= 1
        let requestGeneration = self.providerStatusRequestGeneration

        do {
            let status: ProviderStatus
            var components: [ProviderStatusComponent]?
            if let override = self._test_providerStatusFetchOverride {
                status = try await override(provider)
            } else if let urlString = meta.statusPageURL, let baseURL = URL(string: urlString) {
                let summary = try await ProviderStatusFetcher.fetchStatusSummary(from: baseURL)
                status = summary.status
                components = summary.components
            } else if let productID = meta.statusWorkspaceProductID {
                status = try await ProviderStatusFetcher.fetchWorkspaceStatus(productID: productID)
            } else {
                return
            }
            guard self.statusRefreshPublicationIsCurrent(
                publicationRevision, requestGeneration: requestGeneration, for: provider) else { return }
            // A failed newer request provides no status evidence, so only a successful
            // publication retires earlier requests for this provider.
            self.providerStatusPublishedGenerations[provider.instanceID] = requestGeneration
            let prior = self.statuses[provider.instanceID]
            if prior?.indicator != status.indicator || prior?.description != status.description ||
                prior?.updatedAt != status.updatedAt
            {
                self.statuses[provider.instanceID] = status
            }
            // A component endpoint is best-effort. Preserve the last good list when the
            // overall status succeeds but the component request or decoding fails.
            if let components, self.statusComponents[provider.instanceID] != components {
                self.statusComponents[provider.instanceID] = components
            }
            self.emitProviderStatusHooks(provider: provider, indicator: status.indicator)
        } catch {
            guard self.statusRefreshPublicationIsCurrent(
                publicationRevision, requestGeneration: requestGeneration, for: provider) else { return }
            self.recordStartupConnectivityRetryableFailure(error)
            // A failed fetch provides no new status information. Preserve a last good status
            // to avoid flapping, or leave it unset until the first successful fetch.
        }
    }

    private func statusRefreshPublicationIsCurrent(
        _ publicationRevision: ProviderPublicationRevision,
        requestGeneration: UInt64,
        for provider: UsageProvider) -> Bool
    {
        self.providerPublicationRevisionIsCurrent(publicationRevision, for: provider) &&
            requestGeneration >= self.providerStatusPublishedGenerations[provider.instanceID, default: 0] &&
            self.settings.statusChecksEnabled &&
            // Provider-specific by design: an older Antigravity status request cannot publish in statusLine mode.
            !(provider == .antigravity && self.settings.antigravityUsageDataSource == .statusline) &&
            self.settings.isProviderEnabledCached(
                provider: provider,
                metadataByProvider: self.providerMetadata)
    }
}
