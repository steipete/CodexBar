import Foundation

public struct CodexResolvedActiveSource: Equatable, Sendable {
    public let persistedSource: CodexActiveSource
    public let resolvedSource: CodexActiveSource

    public init(persistedSource: CodexActiveSource, resolvedSource: CodexActiveSource) {
        self.persistedSource = persistedSource
        self.resolvedSource = resolvedSource
    }

    public var requiresPersistenceCorrection: Bool {
        self.persistedSource != self.resolvedSource
    }
}

public enum CodexActiveSourceResolver {
    public static func resolve(from snapshot: CodexAccountReconciliationSnapshot) -> CodexResolvedActiveSource {
        let persistedSource = snapshot.activeSource
        let resolvedSource: CodexActiveSource = switch persistedSource {
        case .liveSystem:
            .liveSystem
        case let .managedAccount(id):
            if let activeStoredAccount = snapshot.activeStoredAccount {
                self.resolvedSource(for: activeStoredAccount, snapshot: snapshot)
            } else {
                snapshot.liveSystemAccount != nil ? .liveSystem : .managedAccount(id: id)
            }
        case let .profileHome(path):
            if let normalizedPath = snapshot.configuredProfileHomePath(path: path) {
                self.resolvedProfileSource(path: normalizedPath, snapshot: snapshot)
            } else {
                .liveSystem
            }
        }

        return CodexResolvedActiveSource(
            persistedSource: persistedSource,
            resolvedSource: resolvedSource)
    }

    private static func resolvedProfileSource(
        path: String,
        snapshot: CodexAccountReconciliationSnapshot) -> CodexActiveSource
    {
        if let livePath = snapshot.liveSystemAccount.flatMap({
            CodexHomeScope.normalizedHomePath($0.codexHomePath)
        }), livePath == path {
            return .liveSystem
        }

        if let storedAccount = snapshot.storedAccounts.first(where: {
            CodexHomeScope.normalizedHomePath($0.managedHomePath) == path
        }) {
            return self.resolvedSource(for: storedAccount, snapshot: snapshot)
        }

        return .profileHome(path: path)
    }

    private static func resolvedSource(
        for storedAccount: ManagedCodexAccount,
        snapshot: CodexAccountReconciliationSnapshot) -> CodexActiveSource
    {
        let managed = CodexActiveSource.managedAccount(id: storedAccount.id)
        guard let live = snapshot.liveSystemAccount else { return managed }
        // A matching auth file cannot override an explicit workspace selection.
        if storedAccount.effectiveWorkspaceAccountID == nil,
           let fingerprint = storedAccount.authFingerprint, fingerprint == live.authFingerprint
        {
            return .liveSystem
        }
        return CodexIdentityMatcher.matches(
            snapshot.managedRemoteIdentity(for: storedAccount),
            lhsEmail: snapshot.runtimeEmail(for: storedAccount),
            snapshot.runtimeIdentity(for: live),
            rhsEmail: live.email) ? .liveSystem : managed
    }
}

public struct CodexAccountReconciliationSnapshot: Equatable, Sendable {
    public let storedAccounts: [ManagedCodexAccount]
    public let activeStoredAccount: ManagedCodexAccount?
    public let liveSystemAccount: ObservedSystemCodexAccount?
    public let profileHomeAccounts: [ObservedSystemCodexAccount]
    public let profileHomePaths: [String]
    public let matchingStoredAccountForLiveSystemAccount: ManagedCodexAccount?
    public let activeSource: CodexActiveSource
    public let hasUnreadableAddedAccountStore: Bool
    public let storedAccountRuntimeIdentities: [UUID: CodexIdentity]
    public let storedAccountRuntimeEmails: [UUID: String]

    public init(
        storedAccounts: [ManagedCodexAccount],
        activeStoredAccount: ManagedCodexAccount?,
        liveSystemAccount: ObservedSystemCodexAccount?,
        profileHomeAccounts: [ObservedSystemCodexAccount] = [],
        profileHomePaths: [String]? = nil,
        matchingStoredAccountForLiveSystemAccount: ManagedCodexAccount?,
        activeSource: CodexActiveSource,
        hasUnreadableAddedAccountStore: Bool,
        storedAccountRuntimeIdentities: [UUID: CodexIdentity] = [:],
        storedAccountRuntimeEmails: [UUID: String] = [:])
    {
        self.storedAccounts = storedAccounts
        self.activeStoredAccount = activeStoredAccount
        self.liveSystemAccount = liveSystemAccount
        self.profileHomeAccounts = Self.uniqueProfileHomeAccounts(profileHomeAccounts)
        self.profileHomePaths = Self.uniqueNormalizedPaths(
            profileHomePaths ?? profileHomeAccounts.map(\.codexHomePath))
        self.matchingStoredAccountForLiveSystemAccount = matchingStoredAccountForLiveSystemAccount
        self.activeSource = activeSource
        self.hasUnreadableAddedAccountStore = hasUnreadableAddedAccountStore
        self.storedAccountRuntimeIdentities = storedAccountRuntimeIdentities
        self.storedAccountRuntimeEmails = storedAccountRuntimeEmails
    }

    public static func == (lhs: CodexAccountReconciliationSnapshot, rhs: CodexAccountReconciliationSnapshot) -> Bool {
        lhs.storedAccounts.elementsEqual(rhs.storedAccounts, by: { Self.accountsMatch($0, $1) })
            && self.accountsMatch(lhs.activeStoredAccount, rhs.activeStoredAccount)
            && lhs.liveSystemAccount == rhs.liveSystemAccount
            && lhs.profileHomeAccounts == rhs.profileHomeAccounts
            && lhs.profileHomePaths == rhs.profileHomePaths
            && self.accountsMatch(
                lhs.matchingStoredAccountForLiveSystemAccount,
                rhs.matchingStoredAccountForLiveSystemAccount)
            && lhs.activeSource == rhs.activeSource
            && lhs.hasUnreadableAddedAccountStore == rhs.hasUnreadableAddedAccountStore
            && lhs.storedAccountRuntimeIdentities == rhs.storedAccountRuntimeIdentities
            && lhs.storedAccountRuntimeEmails == rhs.storedAccountRuntimeEmails
    }

    private static func accountsMatch(_ lhs: ManagedCodexAccount?, _ rhs: ManagedCodexAccount?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            true
        case let (lhs?, rhs?):
            lhs.id == rhs.id
                && lhs.email == rhs.email
                && lhs.providerAccountID == rhs.providerAccountID
                && lhs.workspaceLabel == rhs.workspaceLabel
                && lhs.workspaceAccountID == rhs.workspaceAccountID
                && lhs.managedHomePath == rhs.managedHomePath
                && lhs.createdAt == rhs.createdAt
                && lhs.updatedAt == rhs.updatedAt
                && lhs.lastAuthenticatedAt == rhs.lastAuthenticatedAt
                && lhs.authFingerprint == rhs.authFingerprint
        default:
            false
        }
    }

    public func runtimeIdentity(for storedAccount: ManagedCodexAccount) -> CodexIdentity {
        self.storedAccountRuntimeIdentities[storedAccount.id]
            ?? CodexIdentityResolver.resolve(accountId: nil, email: storedAccount.email)
    }

    public func managedRemoteIdentity(for storedAccount: ManagedCodexAccount) -> CodexIdentity {
        if let workspaceAccountID = storedAccount.effectiveWorkspaceAccountID {
            return .providerAccount(id: workspaceAccountID)
        }
        return self.runtimeIdentity(for: storedAccount)
    }

    public func runtimeEmail(for storedAccount: ManagedCodexAccount) -> String {
        self.storedAccountRuntimeEmails[storedAccount.id]
            ?? ManagedCodexAccount.normalizeEmail(storedAccount.email)
    }

    public func runtimeIdentity(for liveSystemAccount: ObservedSystemCodexAccount) -> CodexIdentity {
        CodexIdentityMatcher.normalized(liveSystemAccount)
    }

    public func profileHomeAccount(path: String) -> ObservedSystemCodexAccount? {
        guard let normalizedPath = CodexHomeScope.normalizedHomePath(path) else { return nil }
        return self.profileHomeAccounts.first {
            CodexHomeScope.normalizedHomePath($0.codexHomePath) == normalizedPath
        }
    }

    public func configuredProfileHomePath(path: String) -> String? {
        guard let normalizedPath = CodexHomeScope.normalizedHomePath(path),
              self.profileHomePaths.contains(normalizedPath)
        else {
            return nil
        }
        return normalizedPath
    }

    private static func uniqueProfileHomeAccounts(
        _ accounts: [ObservedSystemCodexAccount]) -> [ObservedSystemCodexAccount]
    {
        var seenPaths: Set<String> = []
        return accounts.filter { account in
            let path = CodexHomeScope.normalizedHomePath(account.codexHomePath) ?? account.codexHomePath
            return seenPaths.insert(path).inserted
        }
    }

    static func uniqueNormalizedPaths(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        return paths.compactMap { path in
            guard let normalizedPath = CodexHomeScope.normalizedHomePath(path),
                  seen.insert(normalizedPath).inserted
            else {
                return nil
            }
            return normalizedPath
        }
    }
}

public struct DefaultCodexAccountReconciler: Sendable {
    public let storeLoader: @Sendable () throws -> ManagedCodexAccountSet
    public let systemObserver: any CodexSystemAccountObserving
    public let activeSource: CodexActiveSource
    @ProcessEnvironment public private(set) var baseEnvironment: [String: String]
    public let profileHomePaths: [String]
    public let managedEnvironmentBuilder: @Sendable ([String: String], ManagedCodexAccount) -> [String: String]

    public init(
        storeLoader: @escaping @Sendable () throws -> ManagedCodexAccountSet = {
            try FileManagedCodexAccountStore().loadAccounts()
        },
        systemObserver: any CodexSystemAccountObserving = DefaultCodexSystemAccountObserver(),
        activeSource: CodexActiveSource = .liveSystem,
        baseEnvironment: [String: String],
        profileHomePaths: [String] = [],
        managedEnvironmentBuilder: @escaping @Sendable ([String: String], ManagedCodexAccount)
            -> [String: String] = { baseEnvironment, account in
                CodexHomeScope.scopedEnvironment(base: baseEnvironment, codexHome: account.managedHomePath)
            })
    {
        self.storeLoader = storeLoader
        self.systemObserver = systemObserver
        self.activeSource = activeSource
        self.baseEnvironment = baseEnvironment
        self.profileHomePaths = CodexAccountReconciliationSnapshot.uniqueNormalizedPaths(profileHomePaths)
        self.managedEnvironmentBuilder = managedEnvironmentBuilder
    }

    public func loadSnapshot() -> CodexAccountReconciliationSnapshot {
        let liveSystemAccount = self.loadLiveSystemAccount()
        let profileHomeAccounts = self.loadProfileHomeAccounts(liveSystemAccount: liveSystemAccount)

        do {
            let accounts = try self.storeLoader()
            let runtimeAccounts = Dictionary(uniqueKeysWithValues: accounts.accounts.map {
                ($0.id, self.loadRuntimeAccount(for: $0))
            })
            let activeStoredAccount: ManagedCodexAccount? = switch self.activeSource {
            case let .managedAccount(id):
                accounts.account(id: id)
            case .liveSystem, .profileHome:
                nil
            }
            let matchingStoredAccountForLiveSystemAccount = liveSystemAccount.flatMap { liveAccount in
                let liveIdentity = CodexIdentityMatcher.normalized(liveAccount)
                func matchesLive(_ account: ManagedCodexAccount) -> Bool {
                    guard let runtime = runtimeAccounts[account.id] else { return false }
                    let identity = account.effectiveWorkspaceAccountID.map { CodexIdentity.providerAccount(id: $0) }
                        ?? runtime.identity
                    return CodexIdentityMatcher.matches(
                        identity, lhsEmail: runtime.email, liveIdentity, rhsEmail: liveAccount.email)
                }

                if let fingerprint = liveAccount.authFingerprint {
                    let sameAuth = accounts.accounts.filter { $0.authFingerprint == fingerprint }
                    if let match = sameAuth.first(where: { $0.effectiveWorkspaceAccountID != nil && matchesLive($0) })
                        ?? sameAuth.first(where: { $0.effectiveWorkspaceAccountID == nil })
                    {
                        return match
                    }
                }
                return accounts.accounts.first(where: matchesLive)
            }

            return CodexAccountReconciliationSnapshot(
                storedAccounts: accounts.accounts,
                activeStoredAccount: activeStoredAccount,
                liveSystemAccount: liveSystemAccount,
                profileHomeAccounts: self.profileHomeAccounts(
                    profileHomeAccounts,
                    excludingManagedAccounts: accounts.accounts),
                profileHomePaths: self.profileHomePaths,
                matchingStoredAccountForLiveSystemAccount: matchingStoredAccountForLiveSystemAccount,
                activeSource: self.activeSource,
                hasUnreadableAddedAccountStore: false,
                storedAccountRuntimeIdentities: runtimeAccounts.mapValues(\.identity),
                storedAccountRuntimeEmails: runtimeAccounts.mapValues(\.email))
        } catch {
            return CodexAccountReconciliationSnapshot(
                storedAccounts: [],
                activeStoredAccount: nil,
                liveSystemAccount: liveSystemAccount,
                profileHomeAccounts: profileHomeAccounts,
                profileHomePaths: self.profileHomePaths,
                matchingStoredAccountForLiveSystemAccount: nil,
                activeSource: self.activeSource,
                hasUnreadableAddedAccountStore: true)
        }
    }

    private func loadProfileHomeAccounts(
        liveSystemAccount: ObservedSystemCodexAccount?) -> [ObservedSystemCodexAccount]
    {
        let livePath = liveSystemAccount.flatMap { CodexHomeScope.normalizedHomePath($0.codexHomePath) }
        return self.profileHomePaths.compactMap { path in
            guard path != livePath else { return nil }
            return ObservedSystemCodexAccount.load(
                environment: CodexHomeScope.scopedEnvironment(base: self.baseEnvironment, codexHome: path),
                homePath: path,
                workspaceCache: nil)
        }
    }

    private func loadLiveSystemAccount() -> ObservedSystemCodexAccount? {
        guard let account = try? self.systemObserver.loadSystemAccount(environment: self.baseEnvironment),
              let email = CodexIdentityResolver.normalizeEmail(account.email) else { return nil }
        return ObservedSystemCodexAccount(
            email: email,
            workspaceLabel: account.workspaceLabel,
            workspaceAccountID: account.workspaceAccountID,
            authFingerprint: account.authFingerprint,
            codexHomePath: account.codexHomePath,
            observedAt: account.observedAt,
            identity: CodexIdentityMatcher.normalized(account))
    }

    private func loadRuntimeAccount(for account: ManagedCodexAccount) -> RuntimeManagedCodexAccount {
        let scopedEnvironment = self.managedEnvironmentBuilder(self.baseEnvironment, account)
        let authBackedAccount = UsageFetcher(environment: scopedEnvironment).loadAuthBackedCodexAccount()
        let email = ManagedCodexAccount.normalizeEmail(authBackedAccount.email ?? account.email)
        let identity = CodexIdentityMatcher.normalized(authBackedAccount.identity, fallbackEmail: email)

        return RuntimeManagedCodexAccount(
            email: email,
            identity: identity)
    }

    private func profileHomeAccounts(
        _ profileHomeAccounts: [ObservedSystemCodexAccount],
        excludingManagedAccounts managedAccounts: [ManagedCodexAccount]) -> [ObservedSystemCodexAccount]
    {
        let managedPaths = Set(managedAccounts.compactMap { CodexHomeScope.normalizedHomePath($0.managedHomePath) })
        return profileHomeAccounts.filter { account in
            guard let path = CodexHomeScope.normalizedHomePath(account.codexHomePath) else { return false }
            return !managedPaths.contains(path)
        }
    }
}

extension CodexIdentity {
    var normalizedWorkspaceID: String? {
        guard case let .providerAccount(id) = self else { return nil }
        return ManagedCodexAccount.normalizeWorkspaceAccountID(id)
    }
}

public enum CodexIdentityMatcher {
    public static func normalized(_ liveSystemAccount: ObservedSystemCodexAccount) -> CodexIdentity {
        let normalizedIdentity = self.normalized(
            liveSystemAccount.identity,
            fallbackEmail: liveSystemAccount.email)
        if case .providerAccount = normalizedIdentity {
            return normalizedIdentity
        }
        if let workspaceAccountID = ManagedCodexAccount.normalizeWorkspaceAccountID(
            liveSystemAccount.workspaceAccountID)
        {
            return .providerAccount(id: workspaceAccountID)
        }
        return normalizedIdentity
    }

    public static func matches(_ lhs: CodexIdentity, _ rhs: CodexIdentity) -> Bool {
        switch (lhs, rhs) {
        case (.providerAccount, .providerAccount):
            guard let id = lhs.normalizedWorkspaceID else { return false }
            return id == rhs.normalizedWorkspaceID
        case let (.emailOnly(leftEmail), .emailOnly(rightEmail)):
            return leftEmail == rightEmail
        default:
            return false
        }
    }

    public static func matches(
        _ lhs: CodexIdentity,
        lhsEmail: String?,
        _ rhs: CodexIdentity,
        rhsEmail: String?) -> Bool
    {
        guard self.matches(lhs, rhs) else { return false }
        guard case .providerAccount = lhs, case .providerAccount = rhs else { return true }
        guard let normalizedLeftEmail = CodexIdentityResolver.normalizeEmail(lhsEmail),
              let normalizedRightEmail = CodexIdentityResolver.normalizeEmail(rhsEmail)
        else {
            return true
        }
        return normalizedLeftEmail == normalizedRightEmail
    }

    public static func normalized(_ identity: CodexIdentity, fallbackEmail: String) -> CodexIdentity {
        switch identity {
        case let .providerAccount(id):
            ManagedCodexAccount.normalizeWorkspaceAccountID(id).map { .providerAccount(id: $0) }
                ?? .unresolved
        case let .emailOnly(normalizedEmail):
            CodexIdentityResolver.resolve(accountId: nil, email: normalizedEmail)
        case .unresolved:
            CodexIdentityResolver.resolve(accountId: nil, email: fallbackEmail)
        }
    }

    public static func selectionKey(for identity: CodexIdentity, fallbackEmail: String) -> String {
        switch self.normalized(identity, fallbackEmail: fallbackEmail) {
        case let .providerAccount(id):
            "provider:\(id)"
        case let .emailOnly(normalizedEmail):
            "email:\(normalizedEmail)"
        case .unresolved:
            "unresolved:\(fallbackEmail)"
        }
    }
}

private struct RuntimeManagedCodexAccount {
    let email: String
    let identity: CodexIdentity
}
