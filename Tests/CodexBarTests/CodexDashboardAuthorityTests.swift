import CodexBarCore
import Testing

struct CodexDashboardAuthorityTests {
    struct AuthorityCase: Sendable {
        let name: String
        let input: CodexDashboardAuthorityInput
        let disposition: CodexDashboardDisposition
        let reason: CodexDashboardDecisionReason
        var checksEmptyEffects = false
    }

    @Test(arguments: Self.authorityCases)
    func `dashboard ownership decisions`(testCase: AuthorityCase) {
        let decision = CodexDashboardAuthority.evaluate(testCase.input)
        #expect(decision.disposition == testCase.disposition, Comment(rawValue: testCase.name))
        #expect(decision.reason == testCase.reason, Comment(rawValue: testCase.name))
        if testCase.checksEmptyEffects { #expect(decision.allowedEffects.isEmpty) }
    }

    private static let authorityCases: [AuthorityCase] = [
        .init(
            name: "email only wrong email returns fail closed",
            input: Self.input(
                currentIdentity: .emailOnly(normalizedEmail: "owner@example.com"),
                dashboardSignedInEmail: "other@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .emailOnly(normalizedEmail: "owner@example.com"),
                        normalizedEmail: "owner@example.com"),
                ],
                targetEmail: "owner@example.com"),
            disposition: .failClosed,
            reason: .wrongEmail(
                expected: "owner@example.com",
                actual: "other@example.com")),
        .init(
            name: "provider account wrong email returns fail closed",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-owner"),
                expectedScopedEmail: "owner@example.com",
                dashboardSignedInEmail: "other@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-owner"),
                        normalizedEmail: "owner@example.com"),
                ],
                targetEmail: "owner@example.com",
                lastKnownDashboardRoutingEmail: "stale@example.com"),
            disposition: .failClosed,
            reason: .wrongEmail(
                expected: "owner@example.com",
                actual: "other@example.com")),
        .init(
            name: "email only same email ambiguity returns display only",
            input: Self.input(
                currentIdentity: .emailOnly(normalizedEmail: "shared@example.com"),
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-alpha"),
                        normalizedEmail: "shared@example.com"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-beta"),
                        normalizedEmail: "shared@example.com"),
                ],
                targetEmail: "shared@example.com",
                lastKnownDashboardRoutingEmail: "shared@example.com"),
            disposition: .displayOnly,
            reason: .sameEmailAmbiguity(email: "shared@example.com"),
            checksEmptyEffects: true),
        .init(
            name: "provider account exact owner match returns attach",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-owner"),
                expectedScopedEmail: "OWNER@example.com",
                dashboardSignedInEmail: "owner@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-owner"),
                        normalizedEmail: "OWNER@example.com"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-other"),
                        normalizedEmail: "other@example.com"),
                ],
                targetEmail: "route@example.com",
                lastKnownDashboardRoutingEmail: "stale@example.com"),
            disposition: .attach,
            reason: .exactProviderAccountMatch),
        .init(
            name: "provider account exact owner ignores duplicate profile isolation",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-owner"),
                expectedScopedEmail: "owner@example.com",
                dashboardSignedInEmail: "owner@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-owner"),
                        normalizedEmail: "owner@example.com",
                        sourceIsolationIdentifier: "profile-a"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-owner"),
                        normalizedEmail: "owner@example.com",
                        sourceIsolationIdentifier: "profile-b"),
                ],
                targetEmail: "owner@example.com"),
            disposition: .attach,
            reason: .exactProviderAccountMatch),
        .init(
            name: "email only owners retain profile isolation ambiguity",
            input: Self.input(
                currentIdentity: .emailOnly(normalizedEmail: "shared@example.com"),
                expectedScopedEmail: "shared@example.com",
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .emailOnly(normalizedEmail: "shared@example.com"),
                        normalizedEmail: "shared@example.com",
                        sourceIsolationIdentifier: "profile-a"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .emailOnly(normalizedEmail: "shared@example.com"),
                        normalizedEmail: "shared@example.com",
                        sourceIsolationIdentifier: "profile-b"),
                ],
                targetEmail: "shared@example.com"),
            disposition: .displayOnly,
            reason: .sameEmailAmbiguity(email: "shared@example.com")),
        .init(
            name: "provider account exact owner stays display only when email has another owner",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-current"),
                expectedScopedEmail: "shared@example.com",
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-current"),
                        normalizedEmail: "shared@example.com"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-other"),
                        normalizedEmail: "shared@example.com"),
                ],
                targetEmail: "shared@example.com"),
            disposition: .displayOnly,
            reason: .sameEmailAmbiguity(email: "shared@example.com")),
        .init(
            name: "provider account same email ambiguity without exact match returns display only",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-current"),
                expectedScopedEmail: "shared@example.com",
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-alpha"),
                        normalizedEmail: "shared@example.com"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-beta"),
                        normalizedEmail: "shared@example.com"),
                ],
                targetEmail: "shared@example.com"),
            disposition: .displayOnly,
            reason: .sameEmailAmbiguity(email: "shared@example.com")),
        .init(
            name: "provider account nil scoped email with dashboard collision returns fail closed",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-current"),
                trustedCurrentUsageEmail: "shared@example.com",
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-alpha"),
                        normalizedEmail: "shared@example.com"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-beta"),
                        normalizedEmail: "shared@example.com"),
                ],
                targetEmail: "shared@example.com"),
            disposition: .failClosed,
            reason: .providerAccountMissingScopedEmail),
        .init(
            name: "unresolved trusted continuity without competing owner returns attach",
            input: Self.input(
                currentIdentity: .unresolved,
                trustedCurrentUsageEmail: "owner@example.com",
                dashboardSignedInEmail: "owner@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-owner"),
                        normalizedEmail: "owner@example.com"),
                ],
                targetEmail: "owner@example.com",
                lastKnownDashboardRoutingEmail: "route@example.com"),
            disposition: .attach,
            reason: .trustedContinuityNoCompetingOwner),
        .init(
            name: "unresolved trusted continuity with competing owner returns display only",
            input: Self.input(
                currentIdentity: .unresolved,
                trustedCurrentUsageEmail: "shared@example.com",
                dashboardSignedInEmail: "shared@example.com",
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-alpha"),
                        normalizedEmail: "shared@example.com"),
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-beta"),
                        normalizedEmail: "shared@example.com"),
                ],
                targetEmail: "shared@example.com",
                lastKnownDashboardRoutingEmail: "route@example.com"),
            disposition: .displayOnly,
            reason: .sameEmailAmbiguity(email: "shared@example.com")),
        .init(
            name: "unresolved without trusted evidence returns fail closed",
            input: Self.input(
                currentIdentity: .unresolved,
                dashboardSignedInEmail: "owner@example.com",
                targetEmail: "owner@example.com"),
            disposition: .failClosed,
            reason: .unresolvedWithoutTrustedEvidence),
        .init(
            name: "missing dashboard signed in email returns fail closed",
            input: Self.input(
                currentIdentity: .providerAccount(id: "acct-owner"),
                expectedScopedEmail: "owner@example.com",
                trustedCurrentUsageEmail: "owner@example.com",
                dashboardSignedInEmail: nil,
                knownOwners: [
                    CodexDashboardKnownOwnerCandidate(
                        identity: .providerAccount(id: "acct-owner"),
                        normalizedEmail: "owner@example.com"),
                ],
                targetEmail: "owner@example.com"),
            disposition: .failClosed,
            reason: .missingDashboardSignedInEmail),
    ]

    @Test
    func `live web attach exposes usage credits guard and history effects`() {
        let input = Self.input(
            currentIdentity: .providerAccount(id: "acct-owner"),
            expectedScopedEmail: "owner@example.com",
            dashboardSignedInEmail: "owner@example.com",
            knownOwners: [
                CodexDashboardKnownOwnerCandidate(
                    identity: .providerAccount(id: "acct-owner"),
                    normalizedEmail: "owner@example.com"),
            ])

        let decision = CodexDashboardAuthority.evaluate(input)

        #expect(decision.disposition == .attach)
        #expect(decision.allowedEffects == Set([
            .subscriptionMetadataAttachment,
            .usageBackfill,
            .creditsAttachment,
            .refreshGuardSeed,
            .historicalBackfill,
        ]))
        #expect(decision.cleanup.isEmpty)
    }

    @Test
    func `cached dashboard attach exposes cached reuse only`() {
        let input = Self.input(
            sourceKind: .cachedDashboard,
            currentIdentity: .emailOnly(normalizedEmail: "owner@example.com"),
            dashboardSignedInEmail: "owner@example.com",
            knownOwners: [
                CodexDashboardKnownOwnerCandidate(
                    identity: .providerAccount(id: "acct-owner"),
                    normalizedEmail: "owner@example.com"),
            ],
            targetEmail: "owner@example.com")

        let decision = CodexDashboardAuthority.evaluate(input)

        #expect(decision.disposition == .attach)
        #expect(decision.allowedEffects == Set([.cachedDashboardReuse]))
        #expect(decision.cleanup.isEmpty)
    }

    @Test
    func `display only emits full cleanup set`() {
        let input = Self.input(
            currentIdentity: .emailOnly(normalizedEmail: "shared@example.com"),
            dashboardSignedInEmail: "shared@example.com",
            knownOwners: [
                CodexDashboardKnownOwnerCandidate(
                    identity: .providerAccount(id: "acct-alpha"),
                    normalizedEmail: "shared@example.com"),
                CodexDashboardKnownOwnerCandidate(
                    identity: .providerAccount(id: "acct-beta"),
                    normalizedEmail: "shared@example.com"),
            ])

        let decision = CodexDashboardAuthority.evaluate(input)

        #expect(decision.disposition == .displayOnly)
        #expect(decision.allowedEffects.isEmpty)
        #expect(decision.cleanup == Set(CodexDashboardCleanup.allCases))
    }

    @Test
    func `fail closed emits full cleanup set`() {
        let input = Self.input(
            currentIdentity: .unresolved,
            dashboardSignedInEmail: "owner@example.com")

        let decision = CodexDashboardAuthority.evaluate(input)

        #expect(decision.disposition == .failClosed)
        #expect(decision.allowedEffects.isEmpty)
        #expect(decision.cleanup == Set(CodexDashboardCleanup.allCases))
    }

    @Test
    func `routing hints do not change evaluation result`() {
        let proof = CodexDashboardOwnershipProofContext(
            currentIdentity: .providerAccount(id: "acct-owner"),
            expectedScopedEmail: "owner@example.com",
            trustedCurrentUsageEmail: nil,
            dashboardSignedInEmail: "owner@example.com",
            knownOwners: [
                CodexDashboardKnownOwnerCandidate(
                    identity: .providerAccount(id: "acct-owner"),
                    normalizedEmail: "owner@example.com"),
            ])
        let baseInput = CodexDashboardAuthorityInput(
            sourceKind: .liveWeb,
            proof: proof,
            routing: CodexDashboardRoutingHints(
                targetEmail: "owner@example.com",
                lastKnownDashboardRoutingEmail: "owner@example.com"))
        let conflictingRoutingInput = CodexDashboardAuthorityInput(
            sourceKind: .liveWeb,
            proof: proof,
            routing: CodexDashboardRoutingHints(
                targetEmail: "wrong@example.com",
                lastKnownDashboardRoutingEmail: "stale@example.com"))

        let baseDecision = CodexDashboardAuthority.evaluate(baseInput)
        let conflictingDecision = CodexDashboardAuthority.evaluate(conflictingRoutingInput)

        #expect(baseDecision == conflictingDecision)
    }

    private static func input(
        sourceKind: CodexDashboardSourceKind = .liveWeb,
        currentIdentity: CodexIdentity,
        expectedScopedEmail: String? = nil,
        trustedCurrentUsageEmail: String? = nil,
        dashboardSignedInEmail: String?,
        knownOwners: [CodexDashboardKnownOwnerCandidate] = [],
        targetEmail: String? = nil,
        lastKnownDashboardRoutingEmail: String? = nil) -> CodexDashboardAuthorityInput
    {
        CodexDashboardAuthorityInput(
            sourceKind: sourceKind,
            proof: CodexDashboardOwnershipProofContext(
                currentIdentity: currentIdentity,
                expectedScopedEmail: expectedScopedEmail,
                trustedCurrentUsageEmail: trustedCurrentUsageEmail,
                dashboardSignedInEmail: dashboardSignedInEmail,
                knownOwners: knownOwners),
            routing: CodexDashboardRoutingHints(
                targetEmail: targetEmail, lastKnownDashboardRoutingEmail: lastKnownDashboardRoutingEmail))
    }
}
