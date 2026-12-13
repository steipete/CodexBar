import CodexBarCore
import Foundation

@MainActor
extension UsageStore {
    nonisolated static func codexSessionQuotaOwnerKey(
        for refreshGuard: CodexAccountScopedRefreshGuard?) -> CodexSessionQuotaOwnerKey?
    {
        guard let refreshGuard else { return nil }
        return CodexSessionQuotaOwnerKey(refreshGuard: refreshGuard)
    }

    nonisolated static func codexSessionQuotaOwnersMatch(
        _ lhs: CodexAccountScopedRefreshGuard?,
        _ rhs: CodexAccountScopedRefreshGuard?) -> Bool
    {
        guard let lhsKey = self.codexSessionQuotaOwnerKey(for: lhs),
              let rhsKey = self.codexSessionQuotaOwnerKey(for: rhs)
        else {
            return false
        }
        return lhsKey == rhsKey
    }

    nonisolated static let codexSnapshotWaitTimeoutSeconds: TimeInterval = 6
    nonisolated static let codexRefreshStartGraceSeconds: TimeInterval = 0.25
    nonisolated static let codexSnapshotPollIntervalNanoseconds: UInt64 = 100_000_000

    func preservingCodexCost(
        in snapshot: UsageSnapshot,
        for provider: UsageProvider,
        owner expectedGuard: CodexAccountScopedRefreshGuard?,
        includesCredits: Bool = false) -> UsageSnapshot
    {
        guard !includesCredits,
              provider == .codex,
              let expectedGuard,
              expectedGuard.identity != .unresolved,
              let previousGuard = self.lastCodexUsagePublicationGuard,
              Self.codexScopedRefreshGuardsMatchAccount(previousGuard, expectedGuard),
              let previousCost = self.snapshots[.codex]?.providerCost,
              previousCost.currencyCode == CodexExtraUsageCost.currencyCode
        else { return snapshot }
        // A usage-only refresh may skip credits after a dashboard attached a newer balance observation.
        return snapshot.with(providerCost: CodexExtraUsageCost.resolving(
            liveCost: snapshot.providerCost,
            attached: previousCost))
    }

    func scheduleCreditsRefreshIfNeeded(minimumSnapshotUpdatedAt: Date? = nil) {
        let refreshKey = self.codexCreditsRefreshKey(
            expectedGuard: self.freshCodexAccountScopedRefreshGuard())
        if let existing = self.creditsRefreshTask,
           !existing.isCancelled,
           self.creditsRefreshTaskKey == refreshKey
        {
            return
        }

        self.creditsRefreshTask?.cancel()
        let token = UUID()
        self.creditsRefreshTaskKey = refreshKey
        self.creditsRefreshTaskToken = token
        self.creditsRefreshTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.creditsRefreshTaskToken == token {
                    self.creditsRefreshTask = nil
                    self.creditsRefreshTaskKey = nil
                    self.creditsRefreshTaskToken = nil
                }
            }
            await self.refreshCreditsIfNeeded(minimumSnapshotUpdatedAt: minimumSnapshotUpdatedAt)
            guard !Task.isCancelled else { return }
            self.persistWidgetSnapshot(reason: "credits")
        }
    }

    func cancelScheduledCreditsRefresh() {
        self.creditsRefreshTask?.cancel()
        self.creditsRefreshTask = nil
        self.creditsRefreshTaskKey = nil
        self.creditsRefreshTaskToken = nil
    }

    func refreshCreditsNow(minimumSnapshotUpdatedAt: Date? = nil) async {
        self.cancelScheduledCreditsRefresh()
        await self.refreshCreditsIfNeeded(minimumSnapshotUpdatedAt: minimumSnapshotUpdatedAt)
    }

    func codexCreditsRefreshKey(expectedGuard: CodexAccountScopedRefreshGuard) -> String {
        let sourceKey = switch expectedGuard.source {
        case .liveSystem:
            "live"
        case let .managedAccount(id):
            "managed:\(id.uuidString)"
        case let .profileHome(path):
            "profile:\(path)"
        }

        return [
            sourceKey,
            Self.codexIdentityGuardKey(expectedGuard.identity) ?? "unresolved",
            expectedGuard.accountKey ?? "account:nil",
            "auth:\(expectedGuard.authFingerprint ?? "nil")",
        ].joined(separator: "|")
    }

    func refreshCreditsIfNeeded(minimumSnapshotUpdatedAt: Date? = nil) async {
        guard self.isEnabled(.codex) else { return }
        var expectedGuard = self.freshCodexAccountScopedRefreshGuard()
        if expectedGuard.identity == .unresolved,
           let minimumSnapshotUpdatedAt,
           case .liveSystem = expectedGuard.source
        {
            _ = await self.waitForCodexSnapshot(minimumUpdatedAt: minimumSnapshotUpdatedAt, stopAfterRefresh: true)
            expectedGuard = self.freshCodexAccountScopedRefreshGuard()
        }
        guard expectedGuard.identity != .unresolved,
              expectedGuard.accountKey != nil
        else {
            return
        }
        do {
            let credits = try await self.loadLatestCodexCredits(expectedGuard: expectedGuard)
            guard !Task.isCancelled else { return }
            guard let applyGuard = self.codexScopedNonUsageSuccessApplyGuard(
                expectedGuard: expectedGuard) else { return }
            self.reconcileCodexPublishedUsageOwner(with: applyGuard)
            self.credits = credits
            self.lastCreditsError = nil
            self.lastCreditsSnapshot = credits
            self.lastCreditsSnapshotAccountKey = applyGuard.accountKey
            self.lastCreditsSnapshotOwnerGuard = applyGuard
            self.lastCreditsSource = credits == nil ? .none : .api
            self.creditsFailureStreak = 0
            self.lastCodexAccountScopedRefreshGuard = applyGuard
            self.persistPublishedCodexCreditsIntoAccountSnapshotsIfNeeded()
            let codexSnapshot = self.snapshots[.codex]
            if let minimumSnapshotUpdatedAt,
               codexSnapshot == nil || codexSnapshot?.updatedAt ?? .distantPast < minimumSnapshotUpdatedAt
            {
                self.scheduleCodexPlanHistoryBackfill(
                    minimumSnapshotUpdatedAt: minimumSnapshotUpdatedAt)
                return
            }

            self.cancelCodexPlanHistoryBackfill()
            guard let codexSnapshot else { return }
            await self.recordPlanUtilizationHistorySample(
                provider: .codex,
                snapshot: codexSnapshot,
                now: codexSnapshot.updatedAt)
        } catch {
            guard !Task.isCancelled else { return }
            let message = error.localizedDescription
            let isLoading = message.localizedCaseInsensitiveContains("data not available yet")
            guard self.shouldApplyCodexScopedNonUsageFailure(expectedGuard: expectedGuard) else { return }
            self.reconcileCodexPublishedUsageOwner(with: expectedGuard)
            if !isLoading { self.creditsFailureStreak += 1 }
            if let cached = self.cachedCodexCredits(for: expectedGuard) {
                self.credits = cached
                if isLoading {
                    self.lastCreditsError = nil
                } else {
                    let stamp = cached.updatedAt.formatted(date: .abbreviated, time: .shortened)
                    self.lastCreditsError =
                        "Last Codex credits refresh failed: \(message). Cached values from \(stamp)."
                }
                self.lastCodexAccountScopedRefreshGuard = expectedGuard
            } else {
                self.credits = nil
                self.lastCreditsSource = .none
                self.lastCreditsError = isLoading ? L("Codex credits are still loading; will retry shortly.") : message
            }
        }
    }

    private func cachedCodexCredits(for expectedGuard: CodexAccountScopedRefreshGuard) -> CreditsSnapshot? {
        guard let owner = self.lastCreditsSnapshotOwnerGuard,
              Self.codexScopedRefreshGuardsMatchAccount(owner, expectedGuard) else { return nil }
        return self.lastCreditsSnapshot
    }

    private func loadLatestCodexCredits(
        expectedGuard: CodexAccountScopedRefreshGuard) async throws -> CreditsSnapshot?
    {
        if let override = self._test_codexCreditsLoaderOverride {
            return try await override()
        }
        let descriptor = self.providerSpecs[.codex]?.descriptor ?? ProviderDescriptorRegistry.descriptor(for: .codex)
        let context = self.makeFetchContext(provider: .codex, override: nil, includeCredits: true)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        var lastAvailableError: Error?
        let prior = self.cachedCodexCredits(for: expectedGuard)

        strategyLoop: for strategy in strategies {
            guard await strategy.isAvailable(context) else { continue }
            do {
                let result = try await strategy.fetch(context)
                switch CodexMonthlyCreditPreservation.standaloneRefreshOutcome(
                    incoming: result.credits,
                    prior: prior,
                    enrichmentFailed: result.codexMonthlyLimitEnrichmentFailed)
                {
                case let .published(credits):
                    return credits
                case .notFound:
                    lastAvailableError = UsageError.noRateLimitsFound
                    guard context.sourceMode == .auto else { break strategyLoop }
                }
            } catch {
                lastAvailableError = error
                guard strategy.shouldFallback(on: error, context: context) else { break strategyLoop }
            }
        }
        throw lastAvailableError ?? ProviderFetchError.noAvailableStrategy(.codex)
    }

    private func waitForCodexSnapshot(minimumUpdatedAt: Date, stopAfterRefresh: Bool) async -> UsageSnapshot? {
        let deadline = Date().addingTimeInterval(Self.codexSnapshotWaitTimeoutSeconds)
        let refreshStartDeadline = Date().addingTimeInterval(Self.codexRefreshStartGraceSeconds)

        while Date() < deadline {
            guard !Task.isCancelled else { return nil }
            if let snapshot = self.snapshots[.codex], snapshot.updatedAt >= minimumUpdatedAt {
                return snapshot
            }
            if stopAfterRefresh, !self.refreshingProviders.contains(.codex),
               self.lastFetchAttempts[.codex]?.isEmpty == false || self.errors[.codex] != nil ||
               Date() >= refreshStartDeadline
            {
                return nil
            }
            try? await Task.sleep(nanoseconds: Self.codexSnapshotPollIntervalNanoseconds)
        }

        return nil
    }

    func scheduleCodexPlanHistoryBackfill(
        minimumSnapshotUpdatedAt: Date)
    {
        self.cancelCodexPlanHistoryBackfill()
        let token = UUID()
        self.codexPlanHistoryBackfillTaskToken = token
        self.codexPlanHistoryBackfillTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.codexPlanHistoryBackfillTaskToken == token {
                    self.codexPlanHistoryBackfillTask = nil
                    self.codexPlanHistoryBackfillTaskToken = nil
                }
            }
            guard let snapshot = await self.waitForCodexSnapshot(
                minimumUpdatedAt: minimumSnapshotUpdatedAt, stopAfterRefresh: false)
            else {
                return
            }
            guard !Task.isCancelled else { return }
            #if DEBUG
            self._test_codexPlanHistoryBackfillWillRecord?()
            #endif
            await self.recordPlanUtilizationHistorySample(
                provider: .codex,
                snapshot: snapshot,
                now: snapshot.updatedAt)
        }
    }

    func cancelCodexPlanHistoryBackfill() {
        self.codexPlanHistoryBackfillTask?.cancel()
        self.codexPlanHistoryBackfillTask = nil
        self.codexPlanHistoryBackfillTaskToken = nil
    }

    func publishHydratedCodexCreditsIfNeeded(
        from persistedCredits: CreditsSnapshot?,
        ownerGuard: CodexAccountScopedRefreshGuard)
    {
        guard let credits = CodexMonthlyCreditPreservation.hydrationCredits(
            existingCredits: self.credits,
            persistedCredits: persistedCredits)
        else { return }
        self.credits = credits
        self.lastCreditsError = nil
        self.lastCreditsSnapshot = credits
        self.lastCreditsSnapshotAccountKey = ownerGuard.accountKey
        self.lastCreditsSnapshotOwnerGuard = ownerGuard
        self.lastCreditsSource = .api
    }

    func shouldPublishSelectedCodexCredits(
        _ result: ProviderFetchResult,
        publishedCredits: CreditsSnapshot?,
        publicationGuard: CodexAccountScopedRefreshGuard) -> Bool
    {
        let ownerMatches = self.lastCreditsSnapshotOwnerGuard.map {
            Self.codexScopedRefreshGuardsMatchAccount($0, publicationGuard)
        } ?? false
        return CodexMonthlyCreditPreservation.shouldPublishSelectedCredits(
            enrichmentFailed: result.codexMonthlyLimitEnrichmentFailed,
            publishedCredits: publishedCredits,
            currentCredits: ownerMatches ? self.credits : nil,
            cachedCredits: ownerMatches ? self.lastCreditsSnapshot : nil)
    }

    func persistPublishedCodexCreditsIntoAccountSnapshotsIfNeeded() {
        guard let refreshGuard = self.lastCreditsSnapshotOwnerGuard,
              let accountKey = refreshGuard.accountKey
        else { return }
        var matches = self.codexAccountSnapshots.indices.filter { index in
            Self.codexAccountSnapshot(
                self.codexAccountSnapshots[index],
                matchesPublishedCreditsAccountKey: accountKey,
                refreshGuard: refreshGuard)
        }
        if matches.count > 1,
           let activeID = self.settings.codexVisibleAccountProjection.activeVisibleAccountID
        {
            matches = matches.filter { self.codexAccountSnapshots[$0].id == activeID }
        }
        guard matches.count == 1, let index = matches.first else { return }
        self.codexAccountSnapshots[index].credits = self.credits
        self.codexAccountUsageSnapshotStore?.store(self.codexAccountSnapshots)
    }

    private static func codexAccountSnapshot(
        _ row: CodexAccountUsageSnapshot,
        matchesPublishedCreditsAccountKey accountKey: String,
        refreshGuard: CodexAccountScopedRefreshGuard) -> Bool
    {
        guard CodexIdentityResolver.normalizeEmail(row.account.email) == accountKey else { return false }
        guard row.account.selectionSource == refreshGuard.source else { return false }
        switch refreshGuard.identity {
        case let .providerAccount(id):
            return CodexOpenAIWorkspaceResolver.normalizeWorkspaceAccountID(row.account.workspaceAccountID)
                == CodexOpenAIWorkspaceResolver.normalizeWorkspaceAccountID(id)
        case .emailOnly, .unresolved:
            return true
        }
    }
}
