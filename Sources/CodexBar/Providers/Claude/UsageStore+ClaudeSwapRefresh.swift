import CodexBarCore
import Foundation

enum ClaudeSwapSwitchPhase: Equatable, Sendable {
    case activating
    case reconciling
}

/// External credential transactions must run to completion; configuration changes hide their state but do not
/// cancel the subprocess halfway through a claude-swap transaction.
struct ClaudeSwapTransientState {
    var lastError: String?
    var lastErrorAccountID: ProviderAccountIdentity?
    var switchingAccountID: ProviderAccountIdentity?
    var switchPhase: ClaudeSwapSwitchPhase?
    var task: Task<Void, Never>?
    var configurationGeneration: UInt64 = 0
    var versionProbedPath: String?
    var versionProbeGeneration: UInt64 = 0
}

extension UsageStore {
    /// True when the opt-in claude-swap adapter should run alongside the
    /// ambient Claude refresh. Listing is read-only; explicit account activation
    /// stays external-process-owned and never exposes credentials to CodexBar.
    func shouldFetchClaudeSwapAccounts() -> Bool {
        self.isEnabled(.claude) && self.settings.claudeSwapEnabled &&
            !self.settings.claudeSwapExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The active claude-swap account's usage snapshot when the adapter owns Claude
    /// account presentation (issue #2731: with two accounts the menu shows adapter
    /// cards while the bar rendered the ambient snapshot, which can have no usable
    /// windows). Returns nil — keep the ambient snapshot — when the adapter is below
    /// its presentation threshold or the active account reports no usable usage.
    ///
    /// A last-known measurement is deliberately not eligible here. Account cards
    /// state a snapshot's age, but the bar icon has no such affordance and
    /// `isStale` tracks provider errors rather than measurement age, so serving
    /// last-known numbers on the bar would present them as current.
    func claudeSwapMenuBarSnapshotOverride(for instanceID: ProviderInstanceID) -> UsageSnapshot? {
        guard instanceID == UsageProvider.claude.instanceID,
              let display = self.claudeSwapMenuDisplay(for: .claude, inspectedAccountID: nil),
              let active = display.accounts.first(where: \.isActive),
              !active.usesLastKnownUsage
        else { return nil }
        return active.snapshot
    }

    func clearClaudeSwapAccountState() {
        let hadState = !self.claudeSwapAccountSnapshots.isEmpty ||
            self.claudeSwapLastRefreshAt != nil || self.claudeSwapLastError != nil ||
            self.claudeSwapTransientState.lastError != nil ||
            self.claudeSwapTransientState.lastErrorAccountID != nil ||
            self.claudeSwapTransientState.switchingAccountID != nil ||
            self.claudeSwapTransientState.switchPhase != nil ||
            self.claudeSwapTransientState.versionProbedPath != nil ||
            self.claudeSwapDetectedVersion != nil
        self.claudeSwapRefreshTask?.cancel()
        self.claudeSwapRefreshTask = nil
        self.claudeSwapAccountSnapshots = []
        self.claudeSwapLastRefreshAt = nil
        self.claudeSwapLastError = nil
        self.claudeSwapTransientState = ClaudeSwapTransientState(
            task: self.claudeSwapTransientState.task,
            configurationGeneration: self.claudeSwapTransientState.configurationGeneration &+ 1,
            versionProbeGeneration: self.claudeSwapTransientState.versionProbeGeneration &+ 1)
        self.claudeSwapDetectedVersion = nil
        if hadState {
            self.claudeSwapRevision &+= 1
            self.persistWidgetSnapshot(reason: "claude-swap-accounts")
        }
    }

    /// Runs the optional adapter independently so it cannot delay the ambient Claude card.
    func scheduleClaudeSwapAccountRefresh(generation: UInt64? = nil) {
        self.claudeSwapRefreshTask?.cancel()
        guard self.shouldFetchClaudeSwapAccounts() else {
            self.clearClaudeSwapAccountState()
            return
        }

        self.claudeSwapRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshClaudeSwapAccounts(generation: generation)
        }
    }

    func refreshClaudeSwapAccounts(generation: UInt64? = nil) async {
        let executablePath = self.settings.claudeSwapExecutablePath
        let source = self.settings.claudeSwapSource
        await self.probeClaudeSwapVersionIfNeeded(executablePath: executablePath, source: source)
        guard self.isCurrentClaudeSwapRefresh(executablePath: executablePath, source: source, generation: generation)
        else { return }

        do {
            let list = try await ClaudeSwapAccountReader.readAccountList(
                executablePath: executablePath,
                source: source)
            self._test_claudeSwapAccountListDidLoad?()
            // Finish the pending history load before validating and publishing this source's response.
            if !self.planUtilizationHistoryLoaded {
                _ = await self.planUtilizationHistoryLoadTask?.result
            }
            guard self.isCurrentClaudeSwapRefresh(
                executablePath: executablePath, source: source, generation: generation)
            else { return }
            let snapshots = ClaudeSwapAccountProjection.accountSnapshots(
                from: list,
                source: source,
                previousAccounts: ClaudeSwapRetainedUsageStore.previousAccounts(
                    inMemory: self.claudeSwapAccountSnapshots))
            ClaudeSwapRetainedUsageStore.save(snapshots)
            self.claudeSwapAccountSnapshots = snapshots
            self.claudeSwapLastRefreshAt = Date()
            self.claudeSwapLastError = nil
            self.claudeSwapRevision &+= 1
            self.persistWidgetSnapshot(reason: "claude-swap-accounts")
            await self.recordClaudeSwapPlanUtilizationHistory(snapshots)
        } catch is CancellationError {
            return
        } catch {
            guard self.isCurrentClaudeSwapRefresh(
                executablePath: executablePath,
                source: source,
                generation: generation)
            else {
                return
            }
            // Retain the last successful snapshots as stale data; the settings
            // pane surfaces the adapter error and last refresh time.
            let message = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            let now = Date()
            var expired = false
            for index in self.claudeSwapAccountSnapshots.indices
                where self.claudeSwapAccountSnapshots[index].discardExpiredUsage(at: now)
            {
                expired = true
            }
            if expired { self.persistWidgetSnapshot(reason: "claude-swap-accounts") }
            if expired || self.claudeSwapLastError != message {
                self.claudeSwapLastError = message
                self.claudeSwapRevision &+= 1
            }
        }
    }

    func recordClaudeSwapPlanUtilizationHistory(_ accounts: [ProviderAccountUsageSnapshot]) async {
        guard self.planUtilizationHistoryLoaded, self.shouldRecordPlanUtilizationHistory(for: .claude) else { return }
        let instanceID = UsageProvider.claude.instanceID
        let originalBuckets = self.planUtilizationHistory[instanceID] ?? PlanUtilizationHistoryBuckets()
        var buckets = originalBuckets
        for account in accounts {
            guard account.provider == .claude,
                  ClaudeSwapAccountSource(identitySource: account.id.source) != nil,
                  account.error == nil, !account.usesLastKnownUsage,
                  let snapshot = account.snapshot, let accountKey = account.historyAccountKey,
                  let histories = Self.updatedPlanUtilizationHistories(
                      existingHistories: buckets.histories(for: accountKey),
                      samples: self.planUtilizationSeriesSamples(
                          provider: .claude, snapshot: snapshot, capturedAt: snapshot.updatedAt))
            else { continue }
            buckets.setHistories(histories, for: accountKey)
        }
        guard buckets != originalBuckets else { return }
        self.planUtilizationHistory[instanceID] = buckets
        self.planUtilizationHistoryRevision &+= 1
        await self.planUtilizationPersistenceCoordinator.enqueue(self.planUtilizationHistory)
    }

    /// The claude-swap presentation that owns the Claude menu, or nil when ambient Claude usage is shown.
    func claudeSwapMenuDisplay(
        for provider: UsageProvider,
        inspectedAccountID: ProviderAccountIdentity?) -> ClaudeSwapAccountMenuDisplay?
    {
        guard ClaudeSwapMenuPrecedence.prefersClaudeSwap(
            provider: provider,
            accountCount: self.claudeSwapAccountSnapshots.count,
            showSingleAccount: self.settings.claudeSwapShowSingleAccount)
        else {
            return nil
        }
        return ClaudeSwapAccountMenuDisplay(
            accounts: self.claudeSwapAccountSnapshots,
            layout: self.settings.multiAccountMenuLayout,
            switchingAccountID: self.claudeSwapTransientState.switchingAccountID,
            errorAccountID: self.claudeSwapTransientState.lastErrorAccountID,
            inspectedAccountID: inspectedAccountID)
    }

    func claudeSwapPlanUtilizationHistorySelection(
        for account: ProviderAccountUsageSnapshot) -> PlanUtilizationHistorySelection
    {
        guard self.planUtilizationHistoryLoaded,
              account.provider == .claude, ClaudeSwapAccountSource(identitySource: account.id.source) != nil,
              let accountKey = account.historyAccountKey
        else { return .unavailable }
        let buckets = self.planUtilizationHistory[UsageProvider.claude.instanceID] ?? PlanUtilizationHistoryBuckets()
        return buckets.selection(for: accountKey)
    }

    /// Activates one account through the configured claude-swap executable.
    /// The numeric slot comes from the already validated list payload; requests
    /// are serialized so two credential transactions can never overlap.
    func switchClaudeSwapAccount(
        _ accountID: ProviderAccountIdentity,
        progressDidChange: (@MainActor () -> Void)? = nil)
    {
        guard self.claudeSwapTransientState.task == nil,
              self.shouldFetchClaudeSwapAccounts(),
              self.settings.claudeSwapSource == .claudeSwap,
              accountID.source == ClaudeSwapAccountProjection.sourceName,
              let account = self.claudeSwapAccountSnapshots.first(where: { $0.id == accountID }),
              account.canActivate,
              let accountNumber = Int(accountID.opaqueID),
              accountNumber > 0
        else {
            return
        }

        let executablePath = self.settings.claudeSwapExecutablePath
        let configurationGeneration = self.claudeSwapTransientState.configurationGeneration
        self.claudeSwapTransientState.switchingAccountID = accountID
        self.claudeSwapTransientState.switchPhase = .activating
        self.claudeSwapTransientState.lastError = nil
        self.claudeSwapTransientState.lastErrorAccountID = nil
        self.claudeSwapRevision &+= 1

        self.claudeSwapTransientState.task = Task { @MainActor [weak self] in
            var switchError: String?
            do {
                _ = try await ClaudeSwapAccountReader.switchAccount(
                    executablePath: executablePath,
                    accountNumber: accountNumber)
            } catch {
                switchError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }

            guard let self else { return }
            if self.isCurrentClaudeSwapConfiguration(
                executablePath: executablePath,
                source: .claudeSwap,
                configurationGeneration: configurationGeneration)
            {
                self.claudeSwapTransientState.lastError = switchError
                self.claudeSwapTransientState.lastErrorAccountID = switchError == nil ? nil : accountID
                self.claudeSwapTransientState.switchPhase = .reconciling
                self.claudeSwapRevision &+= 1
                progressDidChange?()
                // Claude Code owns the ambient credential, so reconcile both
                // the provider snapshot and the adapter's active-row marker.
                let previousAdapterTask = self.claudeSwapRefreshTask
                let ambient = Task { await self.refreshProvider(.claude) }
                // Cancel only the waiter: cancelling refreshProvider would cancel its provider request too.
                let waiter = Task<Void, Error> { await ambient.value }
                if case .timedOut = await BoundedTaskJoin(sourceTask: waiter).value(joinGrace: .seconds(5)),
                   self.isCurrentClaudeSwapConfiguration(
                       executablePath: executablePath,
                       source: .claudeSwap,
                       configurationGeneration: configurationGeneration),
                   self.claudeSwapRefreshTask == previousAdapterTask
                {
                    // A stalled predecessor can prevent the ambient refresh from scheduling its adapter read.
                    self.scheduleClaudeSwapAccountRefresh()
                }
                // The ambient refresh schedules this independent read; a replacement read still owns reconciliation.
                while self.isCurrentClaudeSwapConfiguration(
                    executablePath: executablePath,
                    source: .claudeSwap,
                    configurationGeneration: configurationGeneration),
                    let adapterTask = self.claudeSwapRefreshTask
                {
                    await adapterTask.value
                    if self.claudeSwapRefreshTask == adapterTask { break }
                }
            }
            let isCurrent = self.isCurrentClaudeSwapConfiguration(
                executablePath: executablePath,
                source: .claudeSwap,
                configurationGeneration: configurationGeneration)
            let currentError = isCurrent ? switchError : nil
            self.claudeSwapTransientState.task = nil
            self.claudeSwapTransientState.switchingAccountID = nil
            self.claudeSwapTransientState.switchPhase = nil
            self.claudeSwapTransientState.lastError = currentError
            self.claudeSwapTransientState.lastErrorAccountID = currentError == nil ? nil : accountID
            self.claudeSwapRevision &+= 1
            if isCurrent { progressDidChange?() }
        }
        progressDidChange?()
    }

    private func probeClaudeSwapVersionIfNeeded(executablePath: String, source: ClaudeSwapAccountSource) async {
        guard self.claudeSwapTransientState.versionProbedPath != executablePath else { return }
        self.claudeSwapTransientState.versionProbeGeneration &+= 1
        let generation = self.claudeSwapTransientState.versionProbeGeneration
        guard let version = await ClaudeSwapAccountReader.readVersion(executablePath: executablePath, source: source),
              self.claudeSwapTransientState.versionProbeGeneration == generation,
              self.isCurrentClaudeSwapRefresh(executablePath: executablePath, source: source, generation: nil)
        else { return }
        self.claudeSwapTransientState.versionProbedPath = executablePath
        self.claudeSwapDetectedVersion = version
    }

    func isCurrentClaudeSwapRefresh(
        executablePath: String,
        source: ClaudeSwapAccountSource,
        generation: UInt64?) -> Bool
    {
        !Task.isCancelled &&
            self.isCurrentProviderRefreshGeneration(.claude, generation: generation) &&
            self.isCurrentClaudeSwapConfiguration(executablePath: executablePath, source: source)
    }

    func isCurrentClaudeSwapConfiguration(
        executablePath: String,
        source: ClaudeSwapAccountSource,
        configurationGeneration: UInt64? = nil) -> Bool
    {
        self.isEnabled(.claude) && self.settings.claudeSwapEnabled &&
            self.settings.claudeSwapExecutablePath == executablePath &&
            self.settings.claudeSwapSource == source &&
            (configurationGeneration == nil ||
                self.claudeSwapTransientState.configurationGeneration == configurationGeneration)
    }
}
