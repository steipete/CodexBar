import CodexBarCore
import Foundation

enum CodexAccountScopedRefreshPhase {
    case invalidated
    case usage
    case credits
    case dashboard
    case completed
}

struct CodexAccountScopedRefreshGuard: Equatable {
    let source: CodexActiveSource
    let identity: CodexIdentity
    let accountKey: String?
    let authFingerprint: String?

    init(
        source: CodexActiveSource,
        identity: CodexIdentity,
        accountKey: String?,
        authFingerprint: String? = nil)
    {
        self.source = source
        self.identity = identity
        self.accountKey = CodexIdentityResolver.normalizeEmail(accountKey)
        self.authFingerprint = CodexAuthFingerprint.normalize(authFingerprint)
    }
}

@MainActor
extension UsageStore {
    func accountScopedTokenSnapshot(for provider: UsageProvider) -> CostUsageTokenSnapshot? {
        guard provider == .codex, !self.settings.codexLocalSessionCostLedgerEnabled else {
            return self.tokenSnapshotPublications[provider.instanceID]?.snapshot
        }
        return self.tokenSnapshotForCurrentProviderConfig(for: provider)?.snapshot
    }

    func refreshCodexAccountScopedState(
        allowDisabled: Bool = false,
        phaseDidChange: (@MainActor (CodexAccountScopedRefreshPhase) -> Void)? = nil)
        async
    {
        let refreshStartedAt = Date()
        self.prepareRefreshState(for: .codex, allowDisabled: allowDisabled)
        if self.prepareCodexAccountScopedRefreshIfNeeded() {
            phaseDidChange?(.invalidated)
        }

        await self.refreshProvider(.codex, allowDisabled: allowDisabled)
        phaseDidChange?(.usage)
        await self.refreshCreditsIfNeeded(minimumSnapshotUpdatedAt: refreshStartedAt)
        phaseDidChange?(.credits)

        if self.settings.codexCookieSource.isEnabled {
            let expectedGuard = self.freshCodexOpenAIWebRefreshGuard()
            await self.refreshOpenAIDashboardIfNeeded(
                force: true,
                expectedGuard: expectedGuard,
                bypassCoalescing: true,
                allowCodexUsageBackfill: true)
            phaseDidChange?(.dashboard)
        }

        if self.openAIDashboardRequiresLogin {
            await self.refreshProvider(.codex, allowDisabled: allowDisabled)
            phaseDidChange?(.usage)
            await self.refreshCreditsIfNeeded(minimumSnapshotUpdatedAt: refreshStartedAt)
            phaseDidChange?(.credits)
        }

        self.persistWidgetSnapshot(reason: "codex-account-refresh")
        phaseDidChange?(.completed)
        #if DEBUG
        self._test_codexAccountScopedRefreshDidComplete?()
        #endif
    }

    @discardableResult
    func prepareCodexAccountScopedRefreshIfNeeded(
        forceInvalidation: Bool = false,
        currentGuardOverride: CodexAccountScopedRefreshGuard? = nil) -> Bool
    {
        let currentGuard = currentGuardOverride ?? self.freshCodexAccountScopedRefreshGuard(
            preferCurrentSnapshot: false,
            allowLastKnownLiveFallback: false)
        let previousGuard = self.lastCodexAccountScopedRefreshGuard
        self.lastCodexAccountScopedRefreshGuard = currentGuard

        let accountChanged = previousGuard.map {
            !Self.codexScopedRefreshGuardsMatchAccount($0, currentGuard)
        } ?? false
        let tokenCostScopeChanged = self.invalidateCodexTokenSnapshotIfScopeChanged()
        guard forceInvalidation || accountChanged || tokenCostScopeChanged else { return false }

        let preserveSessionQuotaTransitionState = !forceInvalidation &&
            Self.codexSessionQuotaOwnersMatch(previousGuard, currentGuard)
        self.clearCodexPublishedUsageState(
            preserveSessionQuotaTransitionState: preserveSessionQuotaTransitionState)

        self.clearCodexPublishedCredits()
        self.clearCodexOpenAIWebStateForAccountTransition(targetEmail: self.codexAccountEmailForOpenAIDashboard())

        self.persistWidgetSnapshot(reason: "codex-account-invalidate")
        return true
    }

    private func invalidateCodexTokenSnapshotIfScopeChanged() -> Bool {
        guard !self.settings.codexLocalSessionCostLedgerEnabled,
              let publication = self.tokenSnapshotPublications[.codex],
              publication.scopeSignature != self.tokenSnapshotScopeSignature(for: .codex)
        else {
            return false
        }

        self.clearTokenSnapshot(for: .codex)
        self.tokenErrors[.codex] = nil
        self.tokenFailureGates[.codex]?.reset()
        self.lastTokenFetchAt.removeValue(forKey: .codex)
        self.lastTokenFetchScope.removeValue(forKey: .codex)
        self.cancelCodexCostCatchUp()
        self.synchronizeSharedSpendDashboardAfterTokenPublication(for: .codex)
        return true
    }

    func publishCodexCredits(
        _ credits: CreditsSnapshot?,
        owner: CodexAccountScopedRefreshGuard?,
        source: CodexCreditsSource)
    {
        self.credits = credits
        self.lastCreditsError = nil
        self.lastCreditsSnapshot = credits
        self.lastCreditsSnapshotAccountKey = owner?.accountKey
        self.lastCreditsSnapshotOwnerGuard = owner
        self.lastCreditsSource = source
    }

    func clearCodexPublishedCredits() {
        self.publishCodexCredits(nil, owner: nil, source: .none)
        self.creditsFailureStreak = 0
    }

    func clearCodexPublishedUsageState(preserveSessionQuotaTransitionState: Bool = false) {
        self.invalidateGenericWidgetUsage(for: .codex)
        self.snapshots.removeValue(forKey: .codex)
        self.errors[.codex] = nil
        self.lastSourceLabels.removeValue(forKey: .codex)
        self.lastFetchAttempts.removeValue(forKey: .codex)
        self.accountSnapshots.removeValue(forKey: .codex)
        // Visible-account rows carry their own owner and are reconciled against the current projection.
        // Clearing selected-account state must not discard valid sibling rows.
        self.failureGates[.codex]?.reset()
        if !preserveSessionQuotaTransitionState {
            self.requireFreshCodexSessionQuotaBaseline()
        }
        self.lastKnownResetSnapshots.removeValue(forKey: .codex)
        self.lastCodexUsagePublicationGuard = nil
    }

    @discardableResult
    func reconcileCodexPublishedUsageOwner(
        with currentGuard: CodexAccountScopedRefreshGuard,
        persistWidgetSnapshot: Bool = true) -> Bool
    {
        let hasPublishedUsageState = self.snapshots[.codex] != nil ||
            self.lastKnownResetSnapshots[.codex] != nil ||
            self.errors[.codex] != nil ||
            self.lastSourceLabels[.codex] != nil ||
            self.lastFetchAttempts[.codex] != nil
        guard hasPublishedUsageState else { return false }
        guard self.lastCodexUsagePublicationGuard.map({
            Self.codexScopedRefreshGuardsMatchAccount($0, currentGuard)
        }) == true
        else {
            let preserveSessionQuotaTransitionState = Self.codexSessionQuotaOwnersMatch(
                self.lastCodexUsagePublicationGuard,
                currentGuard)
            self.clearCodexPublishedUsageState(
                preserveSessionQuotaTransitionState: preserveSessionQuotaTransitionState)
            if persistWidgetSnapshot {
                self.persistWidgetSnapshot(reason: "codex-account-invalidate")
            }
            return true
        }
        return false
    }

    func reconcileCodexAccountStateForUsageOwner(_ currentGuard: CodexAccountScopedRefreshGuard) {
        let clearedUsage = self.reconcileCodexPublishedUsageOwner(
            with: currentGuard,
            persistWidgetSnapshot: false)
        let invalidatedAccountState = self.prepareCodexAccountScopedRefreshIfNeeded(
            currentGuardOverride: currentGuard)
        if clearedUsage, !invalidatedAccountState {
            self.persistWidgetSnapshot(reason: "codex-account-invalidate")
        }
    }

    func seedCodexAccountScopedRefreshGuard(
        source: CodexActiveSource? = nil,
        accountEmail: String?)
    {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        let resolvedSource = source ?? snapshot.resolvedSource
        let resolvedEmail = Self.normalizeCodexAccountScopedEmail(accountEmail)
        let currentIdentity = snapshot.scopedAccount(for: resolvedSource).identity
        let resolvedIdentity = CodexIdentityMatcher.normalized(
            currentIdentity == .unresolved ? CodexIdentityResolver.resolve(accountId: nil, email: resolvedEmail) :
                currentIdentity,
            fallbackEmail: resolvedEmail ?? "")
        let accountKey = CodexIdentityResolver.normalizeEmail(resolvedEmail ?? Self.email(for: resolvedIdentity))
        guard resolvedIdentity != .unresolved || accountKey != nil else { return }
        self.lastCodexAccountScopedRefreshGuard = CodexAccountScopedRefreshGuard(
            source: resolvedSource,
            identity: resolvedIdentity,
            accountKey: accountKey,
            authFingerprint: snapshot.authFingerprint(for: resolvedSource))
    }

    func currentCodexAccountScopedRefreshGuard(
        preferCurrentSnapshot: Bool = true,
        allowLastKnownLiveFallback: Bool = true) -> CodexAccountScopedRefreshGuard
    {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        let source = snapshot.resolvedSource
        let account = self.codexRefreshAccount(
            from: snapshot,
            source: source,
            preferCurrentSnapshot: preferCurrentSnapshot,
            allowLastKnownLiveFallback: allowLastKnownLiveFallback)
        return CodexAccountScopedRefreshGuard(
            source: source,
            identity: account.identity,
            accountKey: account.email,
            authFingerprint: snapshot.authFingerprint(for: source))
    }

    func currentCodexOpenAIWebRefreshGuard() -> CodexAccountScopedRefreshGuard {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        let source = snapshot.resolvedSource
        let account = snapshot.scopedAccount(for: source)
        return CodexAccountScopedRefreshGuard(
            source: source,
            identity: account.identity,
            accountKey: account.email,
            authFingerprint: snapshot.authFingerprint(for: source))
    }

    func freshCodexAccountScopedRefreshGuard(
        preferCurrentSnapshot: Bool = true,
        allowLastKnownLiveFallback: Bool = true) -> CodexAccountScopedRefreshGuard
    {
        self.settings.invalidateCodexAccountReconciliationSnapshotCache()
        return self.currentCodexAccountScopedRefreshGuard(
            preferCurrentSnapshot: preferCurrentSnapshot,
            allowLastKnownLiveFallback: allowLastKnownLiveFallback)
    }

    func freshCodexOpenAIWebRefreshGuard() -> CodexAccountScopedRefreshGuard {
        self.settings.invalidateCodexAccountReconciliationSnapshotCache()
        return self.currentCodexOpenAIWebRefreshGuard()
    }

    func shouldApplyCodexUsageResult(
        expectedGuard: CodexAccountScopedRefreshGuard,
        usage: UsageSnapshot) -> Bool
    {
        let currentGuard = self.freshCodexAccountScopedRefreshGuard()
        guard currentGuard.source == expectedGuard.source else { return false }
        let fingerprintsAllowApply = Self.codexGuardAuthFingerprintAllowsUsageApply(
            currentGuard,
            expectedGuard)
        let canProveNilToCurrentAuth = expectedGuard.authFingerprint == nil && currentGuard.authFingerprint != nil
        let resultEmail = usage.accountEmail(for: .codex)
        let resultIdentity = CodexIdentityResolver.resolve(accountId: nil, email: resultEmail)
        let resultAccountKey = CodexIdentityResolver.normalizeEmail(resultEmail)

        if expectedGuard.identity != .unresolved {
            guard Self.codexGuardIdentityAndEmailMatch(currentGuard, expectedGuard) else { return false }
            if let currentKey = currentGuard.accountKey, let resultKey = resultAccountKey ?? expectedGuard.accountKey,
               currentKey != resultKey { return false }
            if fingerprintsAllowApply {
                return true
            }
            guard canProveNilToCurrentAuth else { return false }
            return resultIdentity == currentGuard.identity ||
                (resultAccountKey != nil && resultAccountKey == currentGuard.accountKey)
        }

        if currentGuard.identity != .unresolved {
            guard resultIdentity == currentGuard.identity else { return false }
            return fingerprintsAllowApply || canProveNilToCurrentAuth
        }

        switch currentGuard.source {
        case .liveSystem:
            guard resultIdentity != .unresolved else { return false }
            if fingerprintsAllowApply {
                return true
            }
            guard canProveNilToCurrentAuth else { return false }
            guard let currentAccountKey = currentGuard.accountKey else { return true }
            return resultAccountKey == currentAccountKey
        case .managedAccount, .profileHome:
            return false
        }
    }

    func shouldApplyCodexScopedFailure(expectedGuard: CodexAccountScopedRefreshGuard) -> Bool {
        let currentGuard = self.freshCodexAccountScopedRefreshGuard()
        guard currentGuard.source == expectedGuard.source,
              currentGuard.authFingerprint == expectedGuard.authFingerprint else { return false }

        if expectedGuard.identity != .unresolved {
            return Self.codexGuardIdentityAndEmailMatch(currentGuard, expectedGuard)
        }

        return currentGuard.identity == .unresolved
    }

    func codexScopedNonUsageSuccessApplyGuard(
        expectedGuard: CodexAccountScopedRefreshGuard) -> CodexAccountScopedRefreshGuard?
    {
        let currentGuard = self.freshCodexAccountScopedRefreshGuard()
        guard currentGuard.source == expectedGuard.source, Self.codexGuardAuthFingerprintAllowsUsageApply(
            currentGuard,
            expectedGuard), expectedGuard.identity != .unresolved, Self.codexGuardIdentityAndEmailMatch(
            currentGuard,
            expectedGuard) else { return nil }
        return currentGuard
    }

    func shouldApplyCodexScopedNonUsageFailure(expectedGuard: CodexAccountScopedRefreshGuard) -> Bool {
        self.shouldApplyCodexScopedFailure(expectedGuard: expectedGuard) && expectedGuard.identity != .unresolved
    }

    func shouldApplyOpenAIDashboardRefreshGuard(
        expectedGuard: CodexAccountScopedRefreshGuard,
        routingTargetEmail: String?) -> Bool
    {
        let currentGuard = self.freshCodexOpenAIWebRefreshGuard()
        guard currentGuard.source == expectedGuard.source, Self.codexGuardAuthFingerprintAllowsUsageApply(
            currentGuard,
            expectedGuard) else { return false }
        return self.matchesOpenAIWebTarget(currentGuard, expectedGuard, routingTargetEmail: routingTargetEmail)
    }

    func shouldApplyOpenAIWebNonSuccessResult(
        expectedGuard: CodexAccountScopedRefreshGuard,
        routingTargetEmail: String?) -> Bool
    {
        let currentGuard = self.freshCodexOpenAIWebRefreshGuard()
        guard currentGuard.source == expectedGuard.source,
              currentGuard.authFingerprint == expectedGuard.authFingerprint else { return false }
        return self.matchesOpenAIWebTarget(currentGuard, expectedGuard, routingTargetEmail: routingTargetEmail)
    }

    private func matchesOpenAIWebTarget(
        _ currentGuard: CodexAccountScopedRefreshGuard,
        _ expectedGuard: CodexAccountScopedRefreshGuard,
        routingTargetEmail: String?) -> Bool
    {
        if expectedGuard.identity != .unresolved {
            return Self.codexGuardIdentityAndEmailMatch(currentGuard, expectedGuard)
        }

        guard case .liveSystem = expectedGuard.source, currentGuard.identity == .unresolved else { return false }
        return CodexIdentityResolver.normalizeEmail(
            self.codexAccountScopedRefreshEmail(allowLastKnownLiveFallback: false)) == CodexIdentityResolver
            .normalizeEmail(routingTargetEmail)
    }

    func shouldApplyOpenAIDashboardPolicyResult(
        expectedGuard: CodexAccountScopedRefreshGuard,
        routingTargetEmail: String?) -> Bool
    {
        let currentGuard = self.freshCodexOpenAIWebRefreshGuard()
        guard currentGuard.source == expectedGuard.source else { return false }

        if expectedGuard.identity != .unresolved {
            if Self.codexGuardIdentityAndEmailMatch(currentGuard, expectedGuard) {
                return Self.codexGuardAuthFingerprintAllowsUsageApply(currentGuard, expectedGuard)
            }
            return Self.codexGuardAuthFingerprintAllowsProviderTransitionCleanup(currentGuard, expectedGuard)
        }

        guard currentGuard.authFingerprint == expectedGuard.authFingerprint else { return false }
        return self.matchesOpenAIWebTarget(currentGuard, expectedGuard, routingTargetEmail: routingTargetEmail)
    }

    func codexDashboardKnownOwnerCandidates(
        from snapshot: CodexAccountReconciliationSnapshot? = nil) -> [CodexDashboardKnownOwnerCandidate]
    {
        CodexKnownOwnerCatalog.candidates(from: snapshot ?? self.settings.codexAccountReconciliationSnapshot)
    }

    func trustedCurrentCodexUsageEmailForDashboardAuthority() -> String? {
        guard let sourceLabel = self.lastSourceLabels[.codex], sourceLabel != "openai-web" else {
            return nil
        }
        return CodexIdentityResolver.normalizeEmail(self.snapshots[.codex]?.accountEmail(for: .codex))
    }

    func makeCodexDashboardAuthorityInput(
        dashboard: OpenAIDashboardSnapshot,
        sourceKind: CodexDashboardSourceKind,
        routingTargetEmail: String?) -> CodexDashboardAuthorityInput
    {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        let account = snapshot.scopedAccount(for: snapshot.resolvedSource)
        return CodexDashboardAuthorityInput(
            sourceKind: sourceKind,
            proof: CodexDashboardOwnershipProofContext(
                currentIdentity: account.identity,
                expectedScopedEmail: CodexIdentityResolver.normalizeEmail(account.email),
                trustedCurrentUsageEmail: self.trustedCurrentCodexUsageEmailForDashboardAuthority(),
                dashboardSignedInEmail: dashboard.signedInEmail,
                dashboardAccountID: dashboard.accountID,
                requiresWorkspaceBalanceScope: dashboard.requiresWorkspaceBalanceScope,
                knownOwners: self.codexDashboardKnownOwnerCandidates(from: snapshot)),
            routing: CodexDashboardRoutingHints(
                targetEmail: CodexIdentityResolver.normalizeEmail(routingTargetEmail),
                lastKnownDashboardRoutingEmail: CodexIdentityResolver.normalizeEmail(
                    self.lastKnownLiveSystemCodexEmail)))
    }

    func evaluateCodexDashboardAuthority(
        dashboard: OpenAIDashboardSnapshot,
        sourceKind: CodexDashboardSourceKind,
        routingTargetEmail: String?) -> (input: CodexDashboardAuthorityInput, decision: CodexDashboardAuthorityDecision)
    {
        let input = self.makeCodexDashboardAuthorityInput(
            dashboard: dashboard,
            sourceKind: sourceKind,
            routingTargetEmail: routingTargetEmail)
        return (input, CodexDashboardAuthority.evaluate(input))
    }

    func codexDashboardAttachmentEmail(from input: CodexDashboardAuthorityInput) -> String? {
        CodexIdentityResolver.normalizeEmail(
            input.proof.expectedScopedEmail ??
                input.proof.trustedCurrentUsageEmail ??
                input.proof.dashboardSignedInEmail)
    }

    func rememberLiveSystemCodexEmailIfNeeded(_ email: String?) {
        guard case .liveSystem = self.settings.codexResolvedActiveSource,
              let normalized = Self.normalizeCodexAccountScopedEmail(email) else { return }
        self.lastKnownLiveSystemCodexEmail = normalized
    }

    nonisolated static func codexGuardAuthFingerprintAllowsUsageApply(
        _ lhs: CodexAccountScopedRefreshGuard,
        _ rhs: CodexAccountScopedRefreshGuard) -> Bool
    {
        if lhs.authFingerprint == rhs.authFingerprint {
            return true
        }
        guard lhs.authFingerprint != nil, rhs.authFingerprint != nil,
              case .providerAccount = rhs.identity else { return false }
        return self.codexGuardIdentityAndEmailMatch(lhs, rhs)
    }

    private nonisolated static func codexGuardAuthFingerprintAllowsProviderTransitionCleanup(
        _ lhs: CodexAccountScopedRefreshGuard,
        _ rhs: CodexAccountScopedRefreshGuard) -> Bool
    {
        guard let lhsFingerprint = lhs.authFingerprint, let rhsFingerprint = rhs.authFingerprint,
              lhsFingerprint != rhsFingerprint,
              case .providerAccount = rhs.identity,
              lhs.identity == rhs.identity,
              let lhsEmail = lhs.accountKey,
              let rhsEmail = rhs.accountKey
        else { return false }
        return lhsEmail != rhsEmail
    }

    nonisolated static func codexScopedRefreshGuardsMatchAccount(
        _ lhs: CodexAccountScopedRefreshGuard,
        _ rhs: CodexAccountScopedRefreshGuard) -> Bool
    {
        lhs.source == rhs.source && lhs.accountKey == rhs.accountKey &&
            self.codexGuardIdentityAndEmailMatch(lhs, rhs) &&
            self.codexGuardAuthFingerprintAllowsUsageApply(lhs, rhs)
    }

    private nonisolated static func codexGuardIdentityAndEmailMatch(
        _ lhs: CodexAccountScopedRefreshGuard,
        _ rhs: CodexAccountScopedRefreshGuard) -> Bool
    {
        guard lhs.identity == rhs.identity else { return false }
        guard case .providerAccount = lhs.identity else { return true }
        return lhs.accountKey != nil && lhs.accountKey == rhs.accountKey
    }

    func codexAccountScopedRefreshEmail(
        preferCurrentSnapshot: Bool = true,
        allowLastKnownLiveFallback: Bool = true) -> String?
    {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        return self.codexRefreshAccount(
            from: snapshot,
            source: snapshot.resolvedSource,
            preferCurrentSnapshot: preferCurrentSnapshot,
            allowLastKnownLiveFallback: allowLastKnownLiveFallback).email
    }

    /// Only usage refreshes may fall back to an earlier live email. Web ownership uses scopedAccount directly.
    func codexRefreshAccount(
        from snapshot: CodexAccountReconciliationSnapshot,
        source: CodexActiveSource,
        preferCurrentSnapshot: Bool = true,
        allowLastKnownLiveFallback: Bool = true) -> (identity: CodexIdentity, email: String?)
    {
        let account = snapshot.scopedAccount(for: source)
        guard case .liveSystem = source else { return account }
        var email = account.email
        if email == nil, preferCurrentSnapshot {
            email = Self.normalizeCodexAccountScopedEmail(self.snapshots[.codex]?.accountEmail(for: .codex))
        }
        if let email {
            self.lastKnownLiveSystemCodexEmail = email
        } else if allowLastKnownLiveFallback {
            email = Self.normalizeCodexAccountScopedEmail(self.lastKnownLiveSystemCodexEmail)
        }
        let identity = snapshot.liveSystemAccount == nil
            ? CodexIdentityResolver.resolve(accountId: nil, email: email)
            : account.identity
        return (identity, email)
    }

    private func clearCodexOpenAIWebStateForAccountTransition(targetEmail: String?) {
        self.invalidateOpenAIDashboardRefreshTask()
        if self.settings.codexCookieSource.isEnabled,
           let normalizedTarget = Self.normalizeCodexAccountScopedEmail(targetEmail)
        {
            let scope = self.codexCookieCacheScopeForOpenAIWeb()
            let isolationKey = Self.openAIWebTargetIsolationKey(email: normalizedTarget, scope: scope)
            let previousIsolationKey = self.lastOpenAIDashboardTargetIsolationKey
            self.lastOpenAIDashboardTargetEmail = normalizedTarget
            self.lastOpenAIDashboardTargetIsolationKey = isolationKey
            if let previousIsolationKey, previousIsolationKey != isolationKey {
                self.openAIWebAccountDidChange = true
                self.openAIDashboardCookieImportStatus = L("Codex account changed; importing browser cookies…")
            } else {
                self.openAIDashboardCookieImportStatus = nil
            }
            self.openAIDashboardRequiresLogin = true
        } else {
            self.lastOpenAIDashboardTargetEmail = Self.normalizeCodexAccountScopedEmail(targetEmail)
            self.lastOpenAIDashboardTargetIsolationKey = nil
            self.openAIWebAccountDidChange = false
            self.openAIDashboardRequiresLogin = false
            self.openAIDashboardCookieImportStatus = nil
        }

        self.clearOpenAIDashboardSnapshots()
        self.lastOpenAIDashboardError = nil
        self.openAIDashboardCookieImportDebugLog = nil
    }

    static func normalizeCodexAccountScopedEmail(_ email: String?) -> String? {
        guard let trimmed = email?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func codexIdentityGuardKey(_ identity: CodexIdentity) -> String? {
        switch identity {
        case let .providerAccount(id):
            "provider:\(id)"
        case let .emailOnly(normalizedEmail):
            "email:\(normalizedEmail)"
        case .unresolved:
            nil
        }
    }

    private static func email(for identity: CodexIdentity) -> String? {
        switch identity {
        case .providerAccount, .unresolved:
            nil
        case let .emailOnly(normalizedEmail):
            normalizedEmail
        }
    }
}

extension CodexAccountReconciliationSnapshot {
    var resolvedSource: CodexActiveSource {
        CodexActiveSourceResolver.resolve(from: self).resolvedSource
    }

    var managedStoreUnreadable: Bool {
        guard case .managedAccount = self.activeSource else { return false }
        return self.hasUnreadableAddedAccountStore
    }

    @MainActor
    fileprivate func scopedAccount(for source: CodexActiveSource) -> (identity: CodexIdentity, email: String?) {
        let observed: ObservedSystemCodexAccount?
        switch source {
        case .liveSystem:
            observed = self.liveSystemAccount
        case let .profileHome(path):
            observed = self.profileHomeAccount(path: path)
        case .managedAccount:
            guard !self.managedStoreUnreadable, let account = self.activeStoredAccount else {
                return (.unresolved, nil)
            }
            return (
                self.managedRemoteIdentity(for: account),
                UsageStore.normalizeCodexAccountScopedEmail(self.runtimeEmail(for: account)))
        }
        guard let observed else { return (.unresolved, nil) }
        return (self.runtimeIdentity(for: observed), UsageStore.normalizeCodexAccountScopedEmail(observed.email))
    }

    fileprivate func authFingerprint(for source: CodexActiveSource) -> String? {
        switch source {
        case .liveSystem:
            return CodexAuthFingerprint.normalize(self.liveSystemAccount?.authFingerprint)
        case let .managedAccount(id):
            guard let account = self.storedAccounts.first(where: { $0.id == id }) else { return nil }
            return CodexAuthFingerprint.fingerprint(homePath: account.managedHomePath)
        case let .profileHome(path):
            guard let profileAccount = self.profileHomeAccount(path: path) else {
                guard let normalizedPath = CodexHomeScope.normalizedHomePath(path) else { return nil }
                return CodexAuthFingerprint.fingerprint(homePath: normalizedPath)
            }
            return CodexAuthFingerprint.normalize(profileAccount.authFingerprint)
        }
    }
}
