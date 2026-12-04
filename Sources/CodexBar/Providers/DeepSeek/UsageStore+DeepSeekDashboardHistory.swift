import CodexBarCore
import Foundation

struct DeepSeekDashboardRefreshIntent: Sendable, Equatable {
    let period: CostReportingPeriod
    let retryFailedOlderPages: Bool
}

enum DeepSeekDashboardRefreshContext {
    @TaskLocal static var current: DeepSeekDashboardRefreshIntent?
}

@MainActor
extension UsageStore {
    func effectiveSpendDashboardPeriod(fallback: CostReportingPeriod) -> CostReportingPeriod {
        self.deepseekDashboardDemandedPeriod
            ?? self.sharedSpendDashboardControllerStorage?.selectedPeriod
            ?? fallback
    }

    func spendDashboardProviderSnapshotPublicationRevision(for provider: UsageProvider) -> UInt64 {
        let base = self.tokenSnapshotPublicationRevision(for: provider)
        guard provider == .deepseek else { return base }
        return base &+ self.deepseekDashboardTokenPublicationRevision
    }

    func observeSpendDashboardProviderHistoryRevision(for provider: UsageProvider) {
        if provider == .deepseek {
            _ = self.deepseekDashboardTokenPublicationRevision
        }
    }

    func spendDashboardProviderSnapshotRefreshNeeded(
        for provider: UsageProvider,
        period: CostReportingPeriod,
        mode: SpendDashboardRequestBuildMode,
        publication: CurrentProviderConfigTokenPublication?) -> Bool
    {
        if provider == .deepseek {
            return self.spendDashboardDeepSeekRefreshNeeded(
                for: period,
                mode: mode,
                publication: publication)
        }
        if mode == .refreshMissing, Self.usesSpendDashboardIndependentTokenSnapshot(provider) {
            return self.spendDashboardTokenRefreshNeeded(for: provider)
        }
        return mode.shouldRefresh(hasPublication: publication != nil)
    }

    func spendDashboardProviderScopedTokenSnapshot(
        for provider: UsageProvider,
        period: CostReportingPeriod) -> CostUsageTokenSnapshot?
    {
        guard provider == .deepseek else { return nil }
        return self.spendDashboardDeepSeekTokenSnapshot(for: period)
    }

    func refreshSpendDashboardProviderSnapshot(
        for provider: UsageProvider,
        period: CostReportingPeriod,
        mode: SpendDashboardRequestBuildMode) async
    {
        if provider == .deepseek {
            await ProviderInteractionContext.$current.withValue(.background) {
                await DeepSeekDashboardRefreshContext.$current.withValue(
                    DeepSeekDashboardRefreshIntent(
                        period: period,
                        retryFailedOlderPages: mode == .forceRefresh))
                {
                    await self.refreshProvider(.deepseek)
                }
            }
        } else if Self.tokenCostRequiresProviderSnapshot(provider) {
            await self.refreshProvider(provider)
        } else {
            await self.refreshSpendDashboardTokenUsageNow(for: provider, force: true)
        }
    }

    func retireStaleDeepSeekDashboardStateIfNeeded(
        in state: inout DeepSeekHistoryRuntimeState,
        referenceScope: DeepSeekHistoryRequestScope)
    {
        if let activeDash = state.dashboardActiveScope,
           !self.isDeepSeekScopeValidForCurrentDay(activeDash, requireCurrentMenuPeriod: false)
           || activeDash.anchorDayKey != referenceScope.anchorDayKey
           || activeDash.owner != referenceScope.owner
        {
            if state.activeScope == nil, self.deepseekHistoryTask != nil {
                self.cancelDeepSeekHistoryTasks()
            }
            state.clearDashboardActive()
        }
        if let completedDash = state.dashboardCompletedScope,
           !self.isDeepSeekScopeValidForCurrentDay(completedDash, requireCurrentMenuPeriod: false)
           || completedDash.anchorDayKey != referenceScope.anchorDayKey
           || completedDash.owner != referenceScope.owner
        {
            self.deepseekDashboardHeadProjectionTask?.cancel()
            self.deepseekDashboardHeadProjectionTask = nil
            state.clearDashboardCompleted()
            self.clearDeepSeekDashboardPublicationIfNeeded()
        }
    }

    func preservedDeepSeekDashboardChunkWindowsForShortMenu(
        in state: DeepSeekHistoryRuntimeState,
        menuScope: DeepSeekHistoryRequestScope,
        menuPlan: DeepSeekHistoryPlan) -> Set<DeepSeekUsageWindow>
    {
        guard !state.chunksByWindow.isEmpty,
              let dashPeriod = self.deepseekDashboardDemandedPeriod
              ?? self.sharedSpendDashboardControllerStorage?.selectedPeriod
        else { return [] }
        let rawDashPlan = DeepSeekHistoryPlan.make(
            period: dashPeriod,
            now: menuPlan.anchorDate,
            calendar: menuPlan.fixedOffsetCalendar)
        guard rawDashPlan.isWide else { return [] }
        let reusableKeys = self.reusableDeepSeekWindowKeys(in: state, for: menuScope)
        guard !reusableKeys.isEmpty else { return [] }
        let adapted = rawDashPlan.adaptingToReusableWindows(reusableKeys)
        return Set(adapted.chunks).intersection(reusableKeys)
    }

    func validDeepSeekDashboardChunkWindows(
        in state: DeepSeekHistoryRuntimeState) -> Set<DeepSeekUsageWindow>
    {
        var windows = Set<DeepSeekUsageWindow>()
        for (scope, plan) in [
            (state.dashboardActiveScope, state.dashboardActivePlan),
            (state.dashboardCompletedScope, state.dashboardCompletedPlan),
        ] {
            if let scope,
               self.isDeepSeekScopeValidForCurrentDay(scope, requireCurrentMenuPeriod: false),
               let plan
            {
                windows.formUnion(plan.chunks)
            }
        }
        return windows
    }

    func clearDeepSeekDashboardPublicationIfNeeded() {
        guard self.deepseekDashboardTokenSnapshot != nil else { return }
        self.deepseekDashboardTokenSnapshot = nil
        self.deepseekDashboardTokenPublicationRevision &+= 1
    }

    func setSpendDashboardVisible(_ visible: Bool) {
        guard self.isSpendDashboardVisible != visible else { return }
        self.isSpendDashboardVisible = visible
        if !visible {
            self.handleSpendDashboardHidden()
            return
        }
        self.handleSpendDashboardShown()
    }

    private func handleSpendDashboardHidden() {
        var didCancelDashboardHeadProjection = false
        if self.deepseekDashboardHeadProjectionTask != nil {
            self.deepseekDashboardHeadProjectionTask?.cancel()
            self.deepseekDashboardHeadProjectionTask = nil
            didCancelDashboardHeadProjection = true
        }
        guard var state = self.deepseekHistoryState else { return }
        if didCancelDashboardHeadProjection, state.dashboardCompletedScope != nil {
            state.dashboardNeedsHeadProjection = true
        }
        if state.dashboardActiveScope != nil {
            if state.activeScope == nil {
                self.retireActiveDeepSeekHistoryTaskForDrain()
                self.deepseekHistoryGeneration &+= 1
            }
            state.clearDashboardActive()
        }
        self.deepseekHistoryState = state
    }

    private func handleSpendDashboardShown() {
        self.reconcileDeepSeekHistoryScopeIfInvalid()
        if var state = self.deepseekHistoryState,
           let completedScope = state.dashboardCompletedScope,
           state.dashboardNeedsHeadProjection,
           self.isDeepSeekScopeValidForCurrentDay(completedScope, requireCurrentMenuPeriod: false)
        {
            self.scheduleDeepSeekDashboardHeadProjectionIfNeeded(state: &state, scope: completedScope)
        }
        guard let controller = self.sharedSpendDashboardControllerStorage else { return }
        let selectedPeriod = controller.selectedPeriod
        self.deepseekDashboardDemandedPeriod = selectedPeriod
        guard self.spendDashboardDeepSeekRefreshNeeded(
            for: selectedPeriod,
            mode: .refreshMissing,
            publication: self.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek))
        else { return }
        controller.requestPeriodCoverageLoadIfNeeded()
    }

    /// Records a Usage & Spend dashboard range selection and reports whether DeepSeek needs
    /// missing coverage loaded for that period (never auto-retrying already-attempted partials).
    func noteDeepSeekDashboardPeriodSelected(_ period: CostReportingPeriod) -> Bool {
        self.deepseekDashboardDemandedPeriod = period
        self.reconcileDeepSeekHistoryScopeIfInvalid()
        if var state = self.deepseekHistoryState,
           let activeDashboard = state.dashboardActiveScope,
           activeDashboard.period != period
        {
            if state.activeScope == nil {
                self.retireActiveDeepSeekHistoryTaskForDrain()
                self.deepseekHistoryGeneration &+= 1
                self.deepseekDashboardHeadProjectionTask?.cancel()
                self.deepseekDashboardHeadProjectionTask = nil
            }
            state.clearDashboardActive()
            self.deepseekHistoryState = state
        }
        guard self.isSpendDashboardVisible else { return false }
        return self.spendDashboardDeepSeekRefreshNeeded(
            for: period,
            mode: .refreshMissing,
            publication: self.tokenSnapshotPublicationForCurrentProviderConfig(for: .deepseek))
    }

    /// Returns the dashboard-scoped DeepSeek snapshot when it is valid for the current owner,
    /// timezone/offset, and civil day, keeping menu and widget projections isolated.
    func spendDashboardDeepSeekTokenSnapshot(for period: CostReportingPeriod) -> CostUsageTokenSnapshot? {
        self.reconcileDeepSeekHistoryScopeIfInvalid()
        guard self.isEnabled(.deepseek),
              self.settings.showOptionalCreditsAndExtraUsage,
              self.settings.isCostUsageEffectivelyEnabled(for: .deepseek),
              let state = self.deepseekHistoryState,
              let dashboardSnapshot = self.deepseekDashboardTokenSnapshot,
              let completedScope = state.dashboardCompletedScope,
              self.isDeepSeekScopeValidForCurrentDay(completedScope, requireCurrentMenuPeriod: false)
        else { return nil }

        let requestedPlan = self.currentDeepSeekDashboardPlan(for: period)
        if let menuSnapshot = self.snapshots[.deepseek]?.costUsage,
           Self.deepSeekSnapshotCompletelyCovers(menuSnapshot, plan: requestedPlan),
           menuSnapshot.historyDays >= dashboardSnapshot.historyDays
        {
            return menuSnapshot
        }
        return dashboardSnapshot
    }

    func spendDashboardDeepSeekRefreshNeeded(
        for period: CostReportingPeriod,
        mode: SpendDashboardRequestBuildMode,
        publication: CurrentProviderConfigTokenPublication?) -> Bool
    {
        switch mode {
        case .captureOnly: return false
        case .forceRefresh: return true
        case .refreshMissing: break
        }
        guard self.isEnabled(.deepseek),
              self.settings.isCostUsageEffectivelyEnabled(for: .deepseek)
        else { return false }
        guard let publication else { return true }
        // Settled unavailable or confirmed-empty analytics stay settled until config/account changes or force refresh.
        guard self.isSpendDashboardVisible,
              !publication.isUnavailable, publication.snapshot != nil,
              self.settings.showOptionalCreditsAndExtraUsage
        else { return false }

        self.reconcileDeepSeekHistoryScopeIfInvalid()
        let requestedPlan = self.currentDeepSeekDashboardPlan(for: period)
        if let menuSnapshot = self.snapshots[.deepseek]?.costUsage,
           Self.deepSeekSnapshotCompletelyCovers(menuSnapshot, plan: requestedPlan)
        {
            return false
        }
        guard let state = self.deepseekHistoryState else { return true }

        if self.deepseekHistoryTask != nil {
            for (plan, scope, requireMenu) in [
                (state.dashboardActivePlan, state.dashboardActiveScope, false),
                (state.activePlan, state.activeScope, true),
            ] where plan != nil && scope != nil {
                if self.isDeepSeekScopeValidForCurrentDay(scope!, requireCurrentMenuPeriod: requireMenu),
                   Self.deepSeekPlanCovers(plan!, requested: requestedPlan)
                {
                    return false
                }
            }
        }
        if let dashboardSnapshot = self.spendDashboardDeepSeekTokenSnapshot(for: period),
           Self.deepSeekSnapshotCompletelyCovers(dashboardSnapshot, plan: requestedPlan)
        {
            return false
        }
        // Already attempted this exact period today (including terminal partial); never auto-retry.
        for (completed, requireMenu) in [
            (state.dashboardCompletedScope, false),
            (state.completedScope, true),
        ] where completed?.period == period {
            if self.isDeepSeekScopeValidForCurrentDay(completed!, requireCurrentMenuPeriod: requireMenu) {
                return false
            }
        }
        return true
    }

    private func currentDeepSeekDashboardPlan(for period: CostReportingPeriod) -> DeepSeekHistoryPlan {
        let now = self.deepseekHistoryNow()
        let calendar = CostUsageLocalDay.fixedOffsetGregorianCalendar(
            secondsFromGMT: self.currentDeepSeekBucketTimeZoneOffset(at: now))
        return DeepSeekHistoryPlan.make(period: period, now: now, calendar: calendar)
    }

    func isDeepSeekDashboardScopeCurrent(_ scope: DeepSeekHistoryRequestScope, generation: UInt64) -> Bool {
        self.isSpendDashboardVisible
            && self.deepseekHistoryGeneration == generation
            && self.isDeepSeekScopeValidForCurrentDay(scope, requireCurrentMenuPeriod: false)
            && (self.deepseekDashboardDemandedPeriod == nil || self.deepseekDashboardDemandedPeriod == scope.period)
    }

    private func applyDeepSeekDashboardTokenSnapshot(_ snapshot: CostUsageTokenSnapshot) {
        let changed = self.deepseekDashboardTokenSnapshot != snapshot
        self.deepseekDashboardTokenSnapshot = snapshot
        if changed {
            self.deepseekDashboardTokenPublicationRevision &+= 1
            self.synchronizeSharedSpendDashboardAfterTokenPublication(for: .deepseek)
        }
    }

    func publishCompletedDeepSeekDashboardHistory(_ publication: DeepSeekDashboardPublication) {
        let (scope, plan, output) = (publication.scope, publication.plan, publication.output)
        guard self.isDeepSeekDashboardScopeCurrent(scope, generation: publication.generation),
              var state = self.deepseekHistoryState,
              state.owner == scope.owner
        else { return }

        // Keep any fresher head chunk matching the dashboard's head window if a routine tick updated it.
        let headWindow = plan.recentChunk
        let latestHead = state.chunksByWindow[headWindow] ?? output.fetchedFolds[headWindow]
        for (window, fold) in output.fetchedFolds {
            if window == headWindow, let existingHead = state.chunksByWindow[headWindow], existingHead != fold {
                continue
            }
            state.chunksByWindow[window] = fold
        }
        state.chunksBucketTimeZoneIdentifier = scope.bucketTimeZoneIdentifier
        state.chunksTimeZoneSeconds = scope.timeZoneSeconds
        state.clearDashboardActive()
        state.dashboardCompletedScope = scope
        state.dashboardCompletedPlan = plan
        state.dashboardCompletedFailedChunkCount = output.failedChunkCount
        state.dashboardNeedsHeadProjection = false
        self.deepseekHistoryState = state
        guard let snapshot = output.snapshot else { return }
        self.applyDeepSeekDashboardTokenSnapshot(snapshot)

        if let latestHead, let workerHead = output.fetchedFolds[headWindow], latestHead != workerHead {
            self.scheduleDeepSeekDashboardHeadProjection(
                scope: scope,
                plan: plan,
                orderedFolds: plan.chunks.compactMap { state.chunksByWindow[$0] },
                failedChunkCount: output.rawFailedChunkCount,
                generation: publication.generation)
        }
    }

    func scheduleDeepSeekDashboardHeadProjectionIfNeeded(
        state: inout DeepSeekHistoryRuntimeState,
        scope: DeepSeekHistoryRequestScope)
    {
        guard state.dashboardNeedsHeadProjection, let dashPlan = state.dashboardCompletedPlan else { return }
        state.dashboardNeedsHeadProjection = false
        let orderedFolds = dashPlan.chunks.compactMap { state.chunksByWindow[$0] }
        let failedCount = state.dashboardCompletedFailedChunkCount
        self.deepseekHistoryState = state
        self.scheduleDeepSeekDashboardHeadProjection(
            scope: scope,
            plan: dashPlan,
            orderedFolds: orderedFolds,
            failedChunkCount: failedCount,
            generation: self.deepseekHistoryGeneration)
    }

    func scheduleDeepSeekDashboardHeadProjection(
        scope: DeepSeekHistoryRequestScope,
        plan: DeepSeekHistoryPlan,
        orderedFolds: [DeepSeekChunkFoldResult],
        failedChunkCount: Int,
        generation: UInt64)
    {
        guard var state = self.deepseekHistoryState, state.owner == scope.owner else { return }
        self.deepseekDashboardHeadProjectionTask?.cancel()
        state.dashboardHeadRevision &+= 1
        let headRevision = state.dashboardHeadRevision
        self.deepseekHistoryState = state

        let observer = self.deepseekProjectionObserverForTesting
        self.deepseekDashboardHeadProjectionTask = Task(priority: .utility) { @MainActor [weak self] in
            defer {
                if let self,
                   self.deepseekHistoryGeneration == generation,
                   self.deepseekHistoryState?.dashboardHeadRevision == headRevision
                {
                    self.deepseekDashboardHeadProjectionTask = nil
                }
            }
            guard self != nil else { return }
            let result = await Self.buildDeepSeekDashboardSnapshot(
                plan: plan,
                orderedFolds: orderedFolds,
                failedChunkCount: failedChunkCount,
                projectionObserver: observer)
            guard let self,
                  !Task.isCancelled,
                  let result,
                  self.isDeepSeekDashboardScopeCurrent(scope, generation: generation),
                  var state = self.deepseekHistoryState,
                  state.dashboardCompletedScope == scope,
                  state.dashboardHeadRevision == headRevision
            else { return }
            state.dashboardCompletedPlan = plan
            state.dashboardCompletedFailedChunkCount = result.failedChunkCount
            self.deepseekHistoryState = state
            self.deepseekDashboardHeadProjectionTask = nil
            self.applyDeepSeekDashboardTokenSnapshot(result.snapshot)
        }
    }

    nonisolated static func buildDeepSeekDashboardSnapshot(
        plan: DeepSeekHistoryPlan,
        orderedFolds: [DeepSeekChunkFoldResult],
        failedChunkCount: Int,
        projectionObserver: (@Sendable (_ isMainThread: Bool) async -> Void)?) async
        -> (snapshot: CostUsageTokenSnapshot, failedChunkCount: Int)?
    {
        if Task.isCancelled { return nil }
        if let observer = projectionObserver { await observer(self.isExecutingOnMainThread()) }
        if Task.isCancelled { return nil }
        let summary = DeepSeekUsageCostParser.mergeByAPIKeyChunks(
            orderedFolds,
            plan: plan,
            failedChunkCount: failedChunkCount)
        return (summary.toCostUsageTokenSnapshot(), summary.coverage?.failedChunkCount ?? failedChunkCount)
    }

    static func deepSeekSnapshotCompletelyCovers(
        _ snapshot: CostUsageTokenSnapshot,
        plan: DeepSeekHistoryPlan) -> Bool
    {
        guard snapshot.historyCoverageIsEstablished else { return false }
        if let intervals = snapshot.coveredDayIntervals {
            return intervals.contains {
                $0.startDay <= plan.requestedStartDayKey && $0.endDay >= plan.requestedEndDayKey
            }
        }
        return !snapshot.historyScanIsPartial && snapshot.historyDays >= plan.requestedDays
    }

    static func deepSeekPlanCovers(_ candidate: DeepSeekHistoryPlan, requested: DeepSeekHistoryPlan) -> Bool {
        candidate.timeZoneSeconds == requested.timeZoneSeconds
            && candidate.anchorDayKey == requested.anchorDayKey
            && candidate.requestedStart <= requested.requestedStart
            && candidate.requestedEnd == requested.requestedEnd
    }
}
