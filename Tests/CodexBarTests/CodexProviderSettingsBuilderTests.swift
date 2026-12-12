import CodexBarCore
import Foundation
import Testing

struct CodexProviderSettingsBuilderTests {
    @Test
    func `builder keeps managed store unreadable fail closed when selection resolves back to live system`() {
        let selectedManagedID = UUID()
        let snapshot = CodexAccountTestFixtures.reconciliation(
            liveSystemAccount: CodexAccountTestFixtures.live(
                email: "live@example.com",
                codexHomePath: "/tmp/live",
                identity: .providerAccount(id: "acct-live")),
            activeSource: .managedAccount(id: selectedManagedID),
            hasUnreadableAddedAccountStore: true)

        let settings = CodexProviderSettingsBuilder.make(input: CodexProviderSettingsBuilderInput(
            usageDataSource: .auto,
            cookieSource: .auto,
            manualCookieHeader: nil,
            reconciliationSnapshot: snapshot,
            resolvedActiveSource: CodexActiveSourceResolver.resolve(from: snapshot)))

        #expect(settings.managedAccountStoreUnreadable == true)
        #expect(settings.managedAccountTargetUnavailable == false)
    }

    @Test
    func `builder marks missing selected managed account as unavailable`() {
        let selectedManagedID = UUID()
        let otherStoredAccount = CodexAccountTestFixtures.managed(
            email: "other@example.com",
            managedHomePath: "/tmp/other",
            lastAuthenticatedAt: 3)
        let snapshot = CodexAccountTestFixtures.reconciliation(
            storedAccounts: [otherStoredAccount],
            activeSource: .managedAccount(id: selectedManagedID))

        let settings = CodexProviderSettingsBuilder.make(input: CodexProviderSettingsBuilderInput(
            usageDataSource: .auto,
            cookieSource: .auto,
            manualCookieHeader: nil,
            reconciliationSnapshot: snapshot,
            resolvedActiveSource: CodexActiveSourceResolver.resolve(from: snapshot)))

        #expect(settings.managedAccountStoreUnreadable == false)
        #expect(settings.managedAccountTargetUnavailable == true)
    }

    @Test
    func `builder keeps missing managed target fail closed when selection resolves back to live system`() {
        let selectedManagedID = UUID()
        let otherStoredAccount = CodexAccountTestFixtures.managed(
            email: "other@example.com",
            managedHomePath: "/tmp/other",
            lastAuthenticatedAt: 3)
        let snapshot = CodexAccountTestFixtures.reconciliation(
            storedAccounts: [otherStoredAccount],
            liveSystemAccount: CodexAccountTestFixtures.live(
                email: "live@example.com",
                codexHomePath: "/tmp/live",
                identity: .providerAccount(id: "acct-live")),
            activeSource: .managedAccount(id: selectedManagedID))

        let settings = CodexProviderSettingsBuilder.make(input: CodexProviderSettingsBuilderInput(
            usageDataSource: .auto,
            cookieSource: .auto,
            manualCookieHeader: nil,
            reconciliationSnapshot: snapshot,
            resolvedActiveSource: CodexActiveSourceResolver.resolve(from: snapshot)))

        #expect(settings.managedAccountStoreUnreadable == false)
        #expect(settings.managedAccountTargetUnavailable == true)
    }

    @Test
    func `builder marks profile without observed account as unavailable`() {
        let profilePath = "/tmp/codex-profile-missing-auth"
        let snapshot = CodexAccountTestFixtures.reconciliation(
            profileHomeAccounts: [],
            profileHomePaths: [profilePath],
            activeSource: .profileHome(path: profilePath))

        let settings = CodexProviderSettingsBuilder.make(input: CodexProviderSettingsBuilderInput(
            usageDataSource: .auto,
            cookieSource: .auto,
            manualCookieHeader: nil,
            reconciliationSnapshot: snapshot,
            resolvedActiveSource: CodexActiveSourceResolver.resolve(from: snapshot)))

        #expect(settings.profileAccountTargetUnavailable)
        #expect(settings.openAIWebCacheScope == .profileHome(profilePath))
    }

    @Test
    func `known owner catalog includes runtime managed and live identities`() {
        let storedAccount = CodexAccountTestFixtures.managed(
            email: "managed@example.com",
            managedHomePath: "/tmp/managed",
            lastAuthenticatedAt: 3)
        let liveSystemAccount = CodexAccountTestFixtures.live(
            email: "live@example.com",
            codexHomePath: "/tmp/live",
            identity: .providerAccount(id: "acct-live"))
        let snapshot = CodexAccountTestFixtures.reconciliation(
            storedAccounts: [storedAccount],
            activeStoredAccount: storedAccount,
            liveSystemAccount: liveSystemAccount,
            activeSource: .managedAccount(id: storedAccount.id),
            storedAccountRuntimeIdentities: [storedAccount.id: .providerAccount(id: "acct-managed")],
            storedAccountRuntimeEmails: [storedAccount.id: "managed-runtime@example.com"])

        let candidates = CodexKnownOwnerCatalog.candidates(from: snapshot)

        #expect(candidates.count == 2)
        #expect(candidates.contains(CodexDashboardKnownOwnerCandidate(
            identity: .providerAccount(id: "acct-managed"),
            normalizedEmail: "managed-runtime@example.com")))
        #expect(candidates.contains(CodexDashboardKnownOwnerCandidate(
            identity: .providerAccount(id: "acct-live"),
            normalizedEmail: "live@example.com")))
    }

    @Test
    func `builder preserves same email profile owners and scopes web cache`() {
        let profileA = CodexAccountTestFixtures.live(
            email: "shared@example.com",
            codexHomePath: "/tmp/codex-profile-a",
            identity: .emailOnly(normalizedEmail: "shared@example.com"))
        let profileB = CodexAccountTestFixtures.live(
            email: "shared@example.com",
            codexHomePath: "/tmp/codex-profile-b",
            identity: .emailOnly(normalizedEmail: "shared@example.com"))
        let snapshot = CodexAccountTestFixtures.reconciliation(
            profileHomeAccounts: [profileA, profileB],
            activeSource: .profileHome(path: profileA.codexHomePath))

        let settings = CodexProviderSettingsBuilder.make(input: CodexProviderSettingsBuilderInput(
            usageDataSource: .auto,
            cookieSource: .auto,
            manualCookieHeader: nil,
            reconciliationSnapshot: snapshot,
            resolvedActiveSource: CodexActiveSourceResolver.resolve(from: snapshot)))

        #expect(settings.openAIWebCacheScope == .profileHome(profileA.codexHomePath))
        #expect(!settings.profileAccountTargetUnavailable)
        #expect(settings.dashboardAuthorityKnownOwners.count == 2)
        #expect(Set(settings.dashboardAuthorityKnownOwners.map(\.sourceIsolationIdentifier)).count == 2)

        let decision = CodexDashboardAuthority.evaluate(CodexDashboardAuthorityInput(
            sourceKind: .liveWeb,
            proof: CodexDashboardOwnershipProofContext(
                currentIdentity: .emailOnly(normalizedEmail: "shared@example.com"),
                expectedScopedEmail: "shared@example.com",
                trustedCurrentUsageEmail: nil,
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: settings.dashboardAuthorityKnownOwners),
            routing: CodexDashboardRoutingHints(
                targetEmail: "shared@example.com",
                lastKnownDashboardRoutingEmail: nil)))
        #expect(decision.disposition == .displayOnly)
        #expect(decision.reason == .sameEmailAmbiguity(email: "shared@example.com"))
    }
}
