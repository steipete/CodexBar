import CodexBarCore
import Foundation

extension UsageStore {
    enum LaunchHistories {
        case waiting, reading, read
    }

    /// Cost comes from local histories, which can hold thousands of files. A launch shows usage and the saved cost
    /// first and leaves the histories alone until it is over.
    private func startHistoriesAfterLaunch() {
        guard self.launchHistoriesTask == nil else { return }
        let delay = self.launchHistoriesDelay
        self.launchHistoriesTask = Task(priority: .utility) { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.startHistories()
        }
    }

    /// Ends the wait early when someone looks at the numbers.
    func startHistories() {
        guard self.launchHistories == .waiting else { return }
        self.launchHistories = .reading
        self.launchHistoriesTask?.cancel()
        self.launchHistoriesTask = nil
        self.startSharedSpendDashboardPublication()
        self.scheduleStorageFootprintRefreshForOverview()
        self.scheduleTokenRefresh()
    }

    func scheduleTokenRefresh() {
        guard self.launchHistories != .waiting else { return self.startHistoriesAfterLaunch() }
        guard self.tokenRefreshSequenceTask == nil, !self.hasForcedRefreshEnrichmentInFlight else { return }
        guard !self.startPendingForcedTokenRefreshIfPossible(), !self.startPendingTokenRefreshRetryIfPossible()
        else { return }
        self.startTokenRefreshSequence(force: false)
    }

    /// Minimum spacing between forced all-provider cost scans. Menu open may bypass the fetch TTL,
    /// but rapid open/close cycles must not hammer the scanner more than once a minute.
    static let forcedTokenRefreshMinInterval: TimeInterval = 60

    /// Menu-open parity with the manual Refresh action: cost must rescan past the fetch TTL, but
    /// without awaiting (AppKit menu tracking is modal) and without preempting an in-flight
    /// sequence or forced-refresh enrichment tail. The enrichment tail and a forced all-provider
    /// pass already end in fresh cost data, so re-requests coalesce into them. Any other active
    /// sequence may skip TTL-fresh providers, so the request stays pending and one forced pass
    /// runs once that sequence completes. The TTL bypass is floored: a forced pass that started
    /// less than `forcedTokenRefreshMinInterval` ago already delivered fresh cost data, so the
    /// request is dropped instead of queued.
    func scheduleForcedTokenRefresh(now: Date = Date()) {
        if let last = self.lastForcedTokenRefreshStartedAt,
           now.timeIntervalSince(last) >= 0,
           now.timeIntervalSince(last) < Self.forcedTokenRefreshMinInterval
        {
            return
        }
        guard !self.hasForcedRefreshEnrichmentInFlight else { return }
        if self.tokenRefreshSequenceTask != nil {
            if !self.tokenRefreshSequenceIsForcedAllPass {
                self.pendingForcedTokenRefresh = true
            }
            return
        }
        self.startTokenRefreshSequence(force: true)
    }

    func refreshTokenUsageNow(for provider: UsageProvider? = nil, force: Bool) async {
        if let provider, force,
           self.tokenRefreshSequenceTask != nil,
           let activeProvider = self.tokenRefreshSequenceProvider,
           activeProvider != provider.instanceID
        {
            // A scoped user refresh can run beside unrelated scheduled work. The scheduled
            // sequence still owns the shared slot, so provider refreshes cannot introduce a third pass.
            await self.refreshTokenUsage(provider, force: true)
            return
        }
        guard let task = await self.serializedTokenRefreshTask(force: force, provider: provider) else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func serializedTokenRefreshTask(
        force: Bool,
        provider: UsageProvider?) async -> Task<Void, Never>?
    {
        if force {
            while let existing = self.tokenRefreshSequenceTask {
                existing.cancel()
                await existing.value
                guard !Task.isCancelled else { return nil }
            }
        } else if let existing = self.tokenRefreshSequenceTask {
            return existing
        }
        return self.startTokenRefreshSequence(force: force, only: provider.map { [$0.instanceID] })
    }

    @discardableResult
    private func startTokenRefreshSequence(
        force: Bool,
        only requestedProviders: [ProviderInstanceID]? = nil) -> Task<Void, Never>
    {
        let providers = requestedProviders ?? self.enabledProvidersForBackgroundWork()
        let token = UUID()
        self.tokenRefreshSequenceToken = token
        // Publish the first owner before installing the task. A scoped forced refresh can arrive
        // before the task gets its first MainActor turn and must not mistake this slot for unknown work.
        self.tokenRefreshSequenceProvider = providers.first
        self.tokenRefreshSequenceIsForcedAllPass = force && requestedProviders == nil
        if self.tokenRefreshSequenceIsForcedAllPass {
            // A forced all-provider pass delivers everything a coalesced menu-open request wants.
            self.pendingForcedTokenRefresh = false
            // Manual Refresh lands here too, so a menu open right after it also honors the floor.
            self.lastForcedTokenRefreshStartedAt = Date()
        }
        let task = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshTokenUsageSequence(providers: providers, force: force)
            self.completeTokenRefreshSequence(token: token, allProviders: requestedProviders == nil)
        }
        self.tokenRefreshSequenceTask = task
        return task
    }

    private func completeTokenRefreshSequence(token: UUID, allProviders: Bool) {
        guard self.tokenRefreshSequenceToken == token else { return }
        self.tokenRefreshSequenceTask = nil
        self.tokenRefreshSequenceToken = nil
        self.tokenRefreshSequenceProvider = nil
        self.tokenRefreshSequenceIsForcedAllPass = false
        guard !self.startPendingForcedTokenRefreshIfPossible() else { return }
        self.startPendingTokenRefreshRetryIfPossible()
        guard self.launchHistories == .reading, !Task.isCancelled else { return }
        if allProviders {
            self.launchHistories = .read
            // An empty history publishes nothing, and the widget still shows the cost of the last launch.
            self.persistWidgetSnapshot(reason: "launch-histories")
        } else {
            // The launch ended while a single provider was refreshing; the others are still unread.
            self.scheduleTokenRefresh()
        }
    }

    /// A cancelled sequence lost the slot to a serialized replacement pass, so the request stays
    /// pending until a sequence completes normally; a forced all-provider replacement clears it
    /// on start instead.
    @discardableResult
    private func startPendingForcedTokenRefreshIfPossible() -> Bool {
        guard self.pendingForcedTokenRefresh, !Task.isCancelled else { return false }
        self.pendingForcedTokenRefresh = false
        guard !self.hasForcedRefreshEnrichmentInFlight else { return false }
        // The forced all-provider pass rescans every enabled lane, so stale-retry lanes fold into it.
        self.tokenRefreshRetryProviders.subtract(self.enabledProvidersForBackgroundWork())
        self.startTokenRefreshSequence(force: true)
        return true
    }

    func requestTokenRefreshAfterStaleCompletion(for provider: UsageProvider) {
        self.tokenRefreshRetryProviders.insert(provider.instanceID)
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.startPendingTokenRefreshRetryIfPossible()
        }
    }

    @discardableResult
    private func startPendingTokenRefreshRetryIfPossible() -> Bool {
        guard !self.tokenRefreshRetryProviders.isEmpty,
              self.tokenRefreshSequenceTask == nil,
              self.settings.costUsageEnabled || self.settings.codexLocalSessionCostLedgerEnabled
        else {
            return false
        }
        let providers = self.enabledProvidersForBackgroundWork().filter(self.tokenRefreshRetryProviders.contains)
        guard !providers.isEmpty else { return false }
        self.tokenRefreshRetryProviders.subtract(providers)
        // Retry only lanes whose prior completion was rejected. Disabled lanes remain pending
        // until re-enabled, while unrelated providers keep their valid TTL and avoid a second scan.
        self.startTokenRefreshSequence(force: true, only: providers)
        return true
    }

    private func refreshTokenUsageSequence(providers: [ProviderInstanceID], force: Bool) async {
        for instanceID in providers {
            if Task.isCancelled {
                break
            }
            guard let provider = instanceID.activeFirstPartyProvider else { continue }
            self.tokenRefreshSequenceProvider = instanceID
            await self.refreshTokenUsage(provider, force: force)
            self.tokenRefreshSequenceProvider = nil
        }
    }
}
