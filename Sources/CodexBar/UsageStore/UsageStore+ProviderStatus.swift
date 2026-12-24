import CodexBarCore
import Foundation

extension UsageStore {
    func clearProviderStatus(_ id: ProviderInstanceID) {
        if self.statuses[id] != nil { self.statuses[id] = nil }
        if self.statusComponents[id] != nil { self.statusComponents[id] = nil }
    }

    func refreshProviderStatus(_ provider: UsageProvider, refresh: ProviderStatusRefresh = .init()) async {
        guard !Task.isCancelled, self.settings.statusChecksEnabled else { return }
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
            } else {
                guard let request = refresh.request(for: meta) else { return }
                (status, components) = try await refresh.value(for: request)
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
        !Task.isCancelled && self.providerPublicationRevisionIsCurrent(publicationRevision, for: provider) &&
            requestGeneration >= self.providerStatusPublishedGenerations[provider.instanceID, default: 0] &&
            self.settings.statusChecksEnabled &&
            // Provider-specific by design: an older Antigravity status request cannot publish in statusLine mode.
            !(provider == .antigravity && self.settings.antigravityUsageDataSource == .statusline) &&
            self.settings.isProviderEnabledCached(
                provider: provider,
                metadataByProvider: self.providerMetadata)
    }
}

/// One refresh owns the requests, so a late sibling can reuse a completed response.
@MainActor
final class ProviderStatusRefresh {
    typealias Request = Task<(status: ProviderStatus, components: [ProviderStatusComponent]?), Error>
    private enum Feed: Hashable {
        case page(URL)
        case workspace(String)
    }

    private var requests: [Feed: Request] = [:]

    private var waiters: [Request: Set<UUID>] = [:]

    func value(for request: Request) async throws -> (status: ProviderStatus, components: [ProviderStatusComponent]?) {
        let id = UUID()
        self.waiters[request, default: []].insert(id)
        defer { self.waiters[request]?.remove(id) }
        return try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            Task { @MainActor in
                // A sibling may still need the same status page.
                if self.waiters[request]?.remove(id) != nil, self.waiters[request]?.isEmpty == true {
                    request.cancel()
                }
            }
        }
    }

    func request(
        for metadata: ProviderMetadata,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) -> Request?
    {
        let key: Feed
        if let page = metadata.statusPageURL, let url = URL(string: page) {
            key = .page(url.appendingPathComponent(""))
        } else if let id = metadata.statusWorkspaceProductID {
            key = .workspace(id)
        } else {
            return nil
        }
        if let request = self.requests[key], !request.isCancelled { return request }
        let request: Request = switch key {
        case let .page(url):
            Task { try await ProviderStatusFetcher.fetchStatusSummary(from: url, transport: transport) }
        case let .workspace(id):
            Task {
                try await (
                    status: ProviderStatusFetcher.fetchWorkspaceStatus(productID: id, transport: transport),
                    components: nil)
            }
        }
        self.requests[key] = request
        return request
    }
}
