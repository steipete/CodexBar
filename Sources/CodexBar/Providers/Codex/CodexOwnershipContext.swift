import CodexBarCore
import CryptoKit
import Foundation

struct CodexOwnershipContext {
    let canonicalKey: String?
    let canonicalEmailHashKey: String?
    let historicalLegacyEmailHash: String?
    let planUtilizationLegacyEmailHash: String?
    let currentWeeklyResetAt: Date?
    let hasAdjacentMultiAccountVeto: Bool
    let hasAdjacentEmailScopeAmbiguity: Bool
}

extension UsageStore {
    func codexOwnershipContext(
        preferredEmail: String? = nil,
        snapshot: UsageSnapshot? = nil,
        includeDashboardFallback: Bool = false) -> CodexOwnershipContext
    {
        let resolvedIdentity = self.currentCodexRuntimeIdentity(
            source: self.settings.codexResolvedActiveSource,
            preferCurrentSnapshot: true,
            allowLastKnownLiveFallback: true)
        let activeSourceEmail = self.codexAccountScopedRefreshEmail(
            preferCurrentSnapshot: true,
            allowLastKnownLiveFallback: true)
        let normalizedEmail = CodexIdentityResolver.normalizeEmail(
            preferredEmail ??
                activeSourceEmail ??
                snapshot?.accountEmail(for: .codex) ??
                self.snapshots[.codex]?.accountEmail(for: .codex) ??
                (includeDashboardFallback ? self.codexAccountEmailForOpenAIDashboard() : nil))
        let attachedDashboardSnapshot = includeDashboardFallback
            ? self.attachedOpenAIDashboardSnapshot
            : nil
        let normalizedDashboardSnapshot = attachedDashboardSnapshot?
            .toUsageSnapshot(provider: .codex, accountEmail: normalizedEmail)
        let currentWeeklyResetAt = snapshot?.secondary?.resetsAt
            ?? self.snapshots[.codex]?.secondary?.resetsAt
            ?? normalizedDashboardSnapshot?.secondary?.resetsAt

        return self.codexOwnershipContext(
            identity: resolvedIdentity,
            normalizedEmail: normalizedEmail,
            currentWeeklyResetAt: currentWeeklyResetAt,
            includeVisibleAccountVeto: false)
    }

    func codexOwnershipContext(
        forVisibleAccount account: CodexVisibleAccount,
        currentWeeklyResetAt: Date? = nil) -> CodexOwnershipContext
    {
        let workspaceAccountID = CodexOpenAIWorkspaceResolver.normalizeWorkspaceAccountID(account.workspaceAccountID)
        return self.codexOwnershipContext(
            identity: workspaceAccountID.map { .providerAccount(id: $0) } ?? .unresolved,
            normalizedEmail: CodexIdentityResolver.normalizeEmail(account.email),
            currentWeeklyResetAt: currentWeeklyResetAt,
            includeVisibleAccountVeto: true)
    }

    private func codexOwnershipContext(
        identity: CodexIdentity,
        normalizedEmail: String?,
        currentWeeklyResetAt: Date?,
        includeVisibleAccountVeto: Bool) -> CodexOwnershipContext
    {
        let canonicalIdentity: CodexIdentity = if identity == .unresolved, let normalizedEmail {
            .emailOnly(normalizedEmail: normalizedEmail)
        } else {
            identity
        }
        let legacyEmailSource: String? = switch canonicalIdentity {
        case let .emailOnly(email): email
        case .providerAccount, .unresolved: normalizedEmail
        }

        return CodexOwnershipContext(
            canonicalKey: CodexHistoryOwnership.canonicalKey(for: canonicalIdentity),
            canonicalEmailHashKey: normalizedEmail.map { CodexHistoryOwnership.canonicalEmailHashKey(for: $0) },
            historicalLegacyEmailHash: legacyEmailSource.map {
                CodexHistoryOwnership.legacyEmailHash(normalizedEmail: $0)
            },
            planUtilizationLegacyEmailHash: legacyEmailSource.map {
                Self.codexLegacyPlanUtilizationEmailHashKey(for: $0)
            },
            currentWeeklyResetAt: currentWeeklyResetAt,
            hasAdjacentMultiAccountVeto: self.codexHasAdjacentMultiAccountVeto() ||
                (includeVisibleAccountVeto && self.codexVisibleAccountsHaveAdjacentMultiAccountVeto()),
            hasAdjacentEmailScopeAmbiguity: normalizedEmail.map {
                self.codexHasAdjacentMultiAccountVeto(normalizedEmail: $0) ||
                    self.codexVisibleAccountsHaveAdjacentMultiAccountVeto(normalizedEmail: $0)
            } ?? false)
    }

    private func codexHasAdjacentMultiAccountVeto(normalizedEmail: String? = nil) -> Bool {
        let snapshot = self.settings.codexAccountReconciliationSnapshot
        var distinctAccounts: Set<String> = []

        if let activeOwner = snapshot.activeStoredAccount ?? snapshot.matchingStoredAccountForLiveSystemAccount,
           normalizedEmail == nil ||
           CodexIdentityResolver.normalizeEmail(snapshot.runtimeEmail(for: activeOwner)) == normalizedEmail
        {
            distinctAccounts.formUnion(self.codexManagedOwnerKeys(
                account: activeOwner,
                snapshot: snapshot))
        }

        if let liveSystemAccount = snapshot.liveSystemAccount,
           normalizedEmail == nil || CodexIdentityResolver.normalizeEmail(liveSystemAccount.email) == normalizedEmail
        {
            distinctAccounts.insert(CodexIdentityMatcher.selectionKey(
                for: snapshot.runtimeIdentity(for: liveSystemAccount),
                fallbackEmail: liveSystemAccount.email))
        }

        return distinctAccounts.count > 1
    }

    private func codexManagedOwnerKeys(
        account: ManagedCodexAccount,
        snapshot: CodexAccountReconciliationSnapshot) -> Set<String>
    {
        let email = snapshot.runtimeEmail(for: account)
        let remoteIdentity = snapshot.managedRemoteIdentity(for: account)
        var keys = [CodexIdentityMatcher.selectionKey(
            for: remoteIdentity,
            fallbackEmail: email)]
        let runtimeIdentity = snapshot.runtimeIdentity(for: account)
        if runtimeIdentity != .unresolved,
           !CodexIdentityMatcher.matches(runtimeIdentity, remoteIdentity)
        {
            keys.append(CodexIdentityMatcher.selectionKey(
                for: runtimeIdentity,
                fallbackEmail: email))
        }
        return Set(keys)
    }

    private func codexVisibleAccountsHaveAdjacentMultiAccountVeto(normalizedEmail: String? = nil) -> Bool {
        let snapshot = normalizedEmail == nil ? nil : self.settings.codexAccountReconciliationSnapshot
        let accounts = self.settings.codexVisibleAccountProjection.visibleAccounts
        var distinctAccounts: Set<String> = []
        for account in accounts {
            let email = CodexIdentityResolver.normalizeEmail(account.email)
            if let normalizedEmail, email != normalizedEmail { continue }
            if let workspaceAccountID = CodexOpenAIWorkspaceResolver.normalizeWorkspaceAccountID(
                account.workspaceAccountID)
            {
                distinctAccounts.insert("provider:\(workspaceAccountID)")
            } else if let email {
                distinctAccounts.insert("email:\(email)")
            }
            if let snapshot, let storedAccountID = account.storedAccountID,
               let storedAccount = snapshot.storedAccounts.first(where: { $0.id == storedAccountID }),
               CodexIdentityResolver.normalizeEmail(snapshot.runtimeEmail(for: storedAccount)) == normalizedEmail
            {
                distinctAccounts.formUnion(self.codexManagedOwnerKeys(
                    account: storedAccount,
                    snapshot: snapshot))
            }
            if distinctAccounts.count > 1 { return true }
        }
        return false
    }

    nonisolated static func codexLegacyPlanUtilizationEmailHashKey(for normalizedEmail: String) -> String {
        self.sha256Hex("\(UsageProvider.codex.rawValue):email:\(normalizedEmail)")
    }

    nonisolated static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
