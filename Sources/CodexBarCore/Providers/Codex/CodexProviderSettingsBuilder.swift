import Foundation

public struct CodexProviderSettingsBuilderInput: Sendable {
    public let usageDataSource: CodexUsageDataSource
    public let cookieSource: ProviderCookieSource
    public let manualCookieHeader: String?
    public let reconciliationSnapshot: CodexAccountReconciliationSnapshot
    public let resolvedActiveSource: CodexResolvedActiveSource
    public let allowExternalOAuthSources: Bool

    public init(
        usageDataSource: CodexUsageDataSource,
        cookieSource: ProviderCookieSource,
        manualCookieHeader: String?,
        reconciliationSnapshot: CodexAccountReconciliationSnapshot,
        resolvedActiveSource: CodexResolvedActiveSource,
        allowExternalOAuthSources: Bool = false)
    {
        self.usageDataSource = usageDataSource
        self.cookieSource = cookieSource
        self.manualCookieHeader = manualCookieHeader
        self.reconciliationSnapshot = reconciliationSnapshot
        self.resolvedActiveSource = resolvedActiveSource
        self.allowExternalOAuthSources = allowExternalOAuthSources
    }
}

public enum CodexKnownOwnerCatalog {
    public static func candidates(
        from snapshot: CodexAccountReconciliationSnapshot) -> [CodexDashboardKnownOwnerCandidate]
    {
        var candidates = snapshot.storedAccounts.flatMap { account in
            let normalizedEmail = CodexIdentityResolver.normalizeEmail(snapshot.runtimeEmail(for: account))
            let remoteIdentity = snapshot.managedRemoteIdentity(for: account)
            let runtimeIdentity = snapshot.runtimeIdentity(for: account)
            var managedCandidates = [CodexDashboardKnownOwnerCandidate(
                identity: remoteIdentity,
                normalizedEmail: normalizedEmail)]
            if runtimeIdentity != .unresolved,
               !CodexIdentityMatcher.matches(runtimeIdentity, remoteIdentity)
            {
                managedCandidates.append(CodexDashboardKnownOwnerCandidate(
                    identity: runtimeIdentity,
                    normalizedEmail: normalizedEmail))
            }
            return managedCandidates
        }

        if let liveSystemAccount = snapshot.liveSystemAccount {
            candidates.append(CodexDashboardKnownOwnerCandidate(
                identity: snapshot.runtimeIdentity(for: liveSystemAccount),
                normalizedEmail: CodexIdentityResolver.normalizeEmail(liveSystemAccount.email)))
        }

        for profileAccount in snapshot.profileHomeAccounts {
            candidates.append(CodexDashboardKnownOwnerCandidate(
                identity: snapshot.runtimeIdentity(for: profileAccount),
                normalizedEmail: CodexIdentityResolver.normalizeEmail(profileAccount.email),
                sourceIsolationIdentifier: CookieHeaderCache.Scope.profileHome(profileAccount.codexHomePath)
                    .isolationIdentifier))
        }

        return candidates
    }
}

public enum CodexProviderSettingsBuilder {
    public static func make(input: CodexProviderSettingsBuilderInput) -> ProviderSettingsSnapshot
    .CodexProviderSettings {
        let snapshot = input.reconciliationSnapshot
        let managedSourceSelected = if case .managedAccount = input.resolvedActiveSource.persistedSource {
            true
        } else {
            false
        }
        var openAIWebCacheScope: CookieHeaderCache.Scope?
        var profileAccountTargetUnavailable = false
        var managedWorkspaceAccountID: String?
        switch input.resolvedActiveSource.resolvedSource {
        case .liveSystem: break
        case let .managedAccount(id):
            openAIWebCacheScope = .managedAccount(id)
            managedWorkspaceAccountID = snapshot.activeStoredAccount?.effectiveWorkspaceAccountID
        case let .profileHome(path):
            openAIWebCacheScope = .profileHome(path)
            profileAccountTargetUnavailable = snapshot.profileHomeAccount(path: path) == nil
        }

        return ProviderSettingsSnapshot.CodexProviderSettings(
            usageDataSource: input.usageDataSource,
            cookieSource: input.cookieSource,
            manualCookieHeader: input.manualCookieHeader,
            managedAccountStoreUnreadable: managedSourceSelected && snapshot.hasUnreadableAddedAccountStore,
            managedAccountTargetUnavailable: managedSourceSelected
                && snapshot.hasUnreadableAddedAccountStore == false
                && snapshot.activeStoredAccount == nil,
            profileAccountTargetUnavailable: profileAccountTargetUnavailable,
            openAIWebCacheScope: openAIWebCacheScope,
            dashboardAuthorityKnownOwners: CodexKnownOwnerCatalog.candidates(from: snapshot),
            allowExternalOAuthSources: input.allowExternalOAuthSources,
            managedWorkspaceAccountID: managedWorkspaceAccountID)
    }
}
