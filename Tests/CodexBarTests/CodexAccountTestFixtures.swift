import CodexBarCore
import Foundation

/// Synthetic account records shared by reconciliation and refresh tests.
enum CodexAccountTestFixtures {
    static func managed(
        id: UUID = UUID(),
        email: String,
        providerAccountID: String? = nil,
        workspaceLabel: String? = nil,
        workspaceAccountID: String? = nil,
        authFingerprint: String? = nil,
        managedHomePath: String,
        createdAt: TimeInterval = 1,
        updatedAt: TimeInterval = 2,
        lastAuthenticatedAt: TimeInterval? = 2) -> ManagedCodexAccount
    {
        ManagedCodexAccount(
            id: id,
            email: email,
            providerAccountID: providerAccountID,
            workspaceLabel: workspaceLabel,
            workspaceAccountID: workspaceAccountID,
            authFingerprint: authFingerprint,
            managedHomePath: managedHomePath,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastAuthenticatedAt: lastAuthenticatedAt)
    }

    static func live(
        email: String,
        workspaceLabel: String? = nil,
        workspaceAccountID: String? = nil,
        authFingerprint: String? = nil,
        codexHomePath: String = "/Users/test/.codex",
        observedAt: Date = Date(),
        identity: CodexIdentity = .unresolved) -> ObservedSystemCodexAccount
    {
        ObservedSystemCodexAccount(
            email: email,
            workspaceLabel: workspaceLabel,
            workspaceAccountID: workspaceAccountID,
            authFingerprint: authFingerprint,
            codexHomePath: codexHomePath,
            observedAt: observedAt,
            identity: identity)
    }

    static func reconciliation(
        storedAccounts: [ManagedCodexAccount] = [],
        activeStoredAccount: ManagedCodexAccount? = nil,
        liveSystemAccount: ObservedSystemCodexAccount? = nil,
        profileHomeAccounts: [ObservedSystemCodexAccount] = [],
        profileHomePaths: [String]? = nil,
        matchingStoredAccountForLiveSystemAccount: ManagedCodexAccount? = nil,
        activeSource: CodexActiveSource = .liveSystem,
        hasUnreadableAddedAccountStore: Bool = false,
        storedAccountRuntimeIdentities: [UUID: CodexIdentity] = [:],
        storedAccountRuntimeEmails: [UUID: String] = [:]) -> CodexAccountReconciliationSnapshot
    {
        CodexAccountReconciliationSnapshot(
            storedAccounts: storedAccounts,
            activeStoredAccount: activeStoredAccount,
            liveSystemAccount: liveSystemAccount,
            profileHomeAccounts: profileHomeAccounts,
            profileHomePaths: profileHomePaths,
            matchingStoredAccountForLiveSystemAccount: matchingStoredAccountForLiveSystemAccount,
            activeSource: activeSource,
            hasUnreadableAddedAccountStore: hasUnreadableAddedAccountStore,
            storedAccountRuntimeIdentities: storedAccountRuntimeIdentities,
            storedAccountRuntimeEmails: storedAccountRuntimeEmails)
    }

    static func identity(
        email: String?, loginMethod: String? = nil, accountID: String? = nil) -> ProviderIdentitySnapshot
    {
        ProviderIdentitySnapshot(
            providerID: .codex,
            accountEmail: email,
            accountOrganization: nil,
            loginMethod: loginMethod,
            accountID: accountID)
    }

    static func usage(
        usedPercent: Double? = nil,
        windowMinutes: Int? = 300,
        resetsAt: Date? = nil,
        resetDescription: String? = nil,
        secondary: RateWindow? = nil,
        tertiary: RateWindow? = nil,
        codexResetCredits: CodexRateLimitResetCreditsSnapshot? = nil,
        updatedAt: Date = Date(),
        identity: ProviderIdentitySnapshot? = nil,
        planObservation: ProviderPlanObservation? = nil,
        dataConfidence: UsageDataConfidence = .unknown) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: usedPercent.map {
                RateWindow(
                    usedPercent: $0,
                    windowMinutes: windowMinutes,
                    resetsAt: resetsAt,
                    resetDescription: resetDescription)
            },
            secondary: secondary,
            tertiary: tertiary,
            codexResetCredits: codexResetCredits,
            updatedAt: updatedAt,
            identity: identity,
            planObservation: planObservation,
            dataConfidence: dataConfidence)
    }
}
