import Foundation

public enum CodexDashboardSourceKind: String, Codable, Sendable {
    case liveWeb
    case cachedDashboard
}

public enum CodexDashboardDisposition: String, Codable, Sendable {
    case attach
    case displayOnly
    case failClosed
}

public enum CodexDashboardAllowedEffect: String, Codable, CaseIterable, Hashable, Sendable {
    /// Allows subscription dates to attach to the active Codex snapshot.
    case subscriptionMetadataAttachment
    case usageBackfill
    case creditsAttachment
    case refreshGuardSeed
    case historicalBackfill
    case cachedDashboardReuse
}

public enum CodexDashboardCleanup: String, Codable, CaseIterable, Hashable, Sendable {
    case dashboardSnapshot
    case dashboardDerivedUsage
    case dashboardDerivedCredits
    case dashboardRefreshGuardSeed
    case dashboardCache
}

public struct CodexDashboardKnownOwnerCandidate: Equatable, Hashable, Sendable {
    public let identity: CodexIdentity
    public let normalizedEmail: String?
    public let sourceIsolationIdentifier: String?

    public init(
        identity: CodexIdentity,
        normalizedEmail: String?,
        sourceIsolationIdentifier: String? = nil)
    {
        self.identity = identity
        self.normalizedEmail = normalizedEmail
        self.sourceIsolationIdentifier = sourceIsolationIdentifier
    }
}

public struct CodexDashboardOwnershipProofContext: Equatable, Sendable {
    public let currentIdentity: CodexIdentity
    public let expectedScopedEmail: String?
    public let trustedCurrentUsageEmail: String?
    public let dashboardSignedInEmail: String?
    public let dashboardAccountID: String?
    public let requiresWorkspaceBalanceScope: Bool
    public let knownOwners: [CodexDashboardKnownOwnerCandidate]

    public init(
        currentIdentity: CodexIdentity,
        expectedScopedEmail: String?,
        trustedCurrentUsageEmail: String?,
        dashboardSignedInEmail: String?,
        dashboardAccountID: String? = nil,
        requiresWorkspaceBalanceScope: Bool = false,
        knownOwners: [CodexDashboardKnownOwnerCandidate])
    {
        self.currentIdentity = currentIdentity
        self.expectedScopedEmail = expectedScopedEmail
        self.trustedCurrentUsageEmail = trustedCurrentUsageEmail
        self.dashboardSignedInEmail = dashboardSignedInEmail
        self.dashboardAccountID = dashboardAccountID
        self.requiresWorkspaceBalanceScope = requiresWorkspaceBalanceScope
        self.knownOwners = knownOwners
    }
}

public struct CodexDashboardRoutingHints: Equatable, Sendable {
    public let targetEmail: String?
    public let lastKnownDashboardRoutingEmail: String?

    public init(targetEmail: String?, lastKnownDashboardRoutingEmail: String?) {
        self.targetEmail = targetEmail
        self.lastKnownDashboardRoutingEmail = lastKnownDashboardRoutingEmail
    }
}

public struct CodexDashboardAuthorityInput: Equatable, Sendable {
    public let sourceKind: CodexDashboardSourceKind
    public let proof: CodexDashboardOwnershipProofContext
    public let routing: CodexDashboardRoutingHints

    public init(
        sourceKind: CodexDashboardSourceKind,
        proof: CodexDashboardOwnershipProofContext,
        routing: CodexDashboardRoutingHints)
    {
        self.sourceKind = sourceKind
        self.proof = proof
        self.routing = routing
    }
}

public enum CodexDashboardDecisionReason: Equatable, Sendable {
    case exactProviderAccountMatch
    case trustedEmailMatchNoCompetingOwner
    case trustedContinuityNoCompetingOwner
    case wrongEmail(expected: String?, actual: String?)
    case sameEmailAmbiguity(email: String)
    case unresolvedWithoutTrustedEvidence
    case providerAccountMissingScopedEmail
    case providerAccountLacksExactOwnershipProof
    case missingDashboardSignedInEmail
}

public struct CodexDashboardAuthorityDecision: Equatable, Sendable {
    public let disposition: CodexDashboardDisposition
    public let reason: CodexDashboardDecisionReason
    public let allowedEffects: Set<CodexDashboardAllowedEffect>
    public let cleanup: Set<CodexDashboardCleanup>

    public init(
        disposition: CodexDashboardDisposition,
        reason: CodexDashboardDecisionReason,
        allowedEffects: Set<CodexDashboardAllowedEffect>,
        cleanup: Set<CodexDashboardCleanup>)
    {
        self.disposition = disposition
        self.reason = reason
        self.allowedEffects = allowedEffects
        self.cleanup = cleanup
    }
}

public enum CodexDashboardPolicyError: LocalizedError, Equatable, Sendable {
    case displayOnly(CodexDashboardAuthorityDecision)

    public var errorDescription: String? {
        switch self {
        case .displayOnly:
            "Codex dashboard may be displayed, but it cannot be attached to the active account."
        }
    }
}

public enum CodexDashboardAuthority {
    /// Evaluates whether a Codex dashboard snapshot may attach to the active account.
    ///
    /// App callers may keep `.displayOnly` dashboard data visible, but must not attach usage,
    /// credits, refresh guards, or historical backfill.
    ///
    /// CLI callers should surface `.displayOnly` as `CodexDashboardPolicyError.displayOnly`
    /// instead of treating it as a generic failure.
    ///
    /// Cached dashboard callers may restore data only when the decision includes
    /// `.cachedDashboardReuse` in `allowedEffects`.
    public static func evaluate(_ input: CodexDashboardAuthorityInput) -> CodexDashboardAuthorityDecision {
        let proof = input.proof
        func decision(_ disposition: CodexDashboardDisposition, _ reason: CodexDashboardDecisionReason)
            -> CodexDashboardAuthorityDecision
        {
            CodexDashboardAuthorityDecision(
                disposition: disposition,
                reason: reason,
                allowedEffects: Self.allowedEffects(disposition: disposition, sourceKind: input.sourceKind),
                cleanup: disposition == .attach ? [] : Set(CodexDashboardCleanup.allCases))
        }

        // Routing hints may select a request target, but never establish ownership.
        guard let signedIn = CodexIdentityResolver.normalizeEmail(proof.dashboardSignedInEmail) else {
            return decision(.failClosed, .missingDashboardSignedInEmail)
        }
        let expected = CodexIdentityResolver.normalizeEmail(proof.expectedScopedEmail)
        if let expected, signedIn != expected {
            return decision(.failClosed, .wrongEmail(expected: expected, actual: signedIn))
        }
        let identity = CodexIdentityMatcher.normalized(proof.currentIdentity, fallbackEmail: "")
        // Workspace balances require response identity even when the email matches.
        if proof.requiresWorkspaceBalanceScope {
            guard case let .providerAccount(id) = identity,
                  ManagedCodexAccount.normalizeWorkspaceAccountID(proof.dashboardAccountID) == id
            else { return decision(.failClosed, .providerAccountLacksExactOwnershipProof) }
        }

        let email: String
        let reason: CodexDashboardDecisionReason
        switch identity {
        case .providerAccount:
            guard expected != nil else { return decision(.failClosed, .providerAccountMissingScopedEmail) }
            email = signedIn
            reason = .exactProviderAccountMatch
        case let .emailOnly(normalizedEmail):
            email = normalizedEmail
            reason = .trustedEmailMatchNoCompetingOwner
        case .unresolved:
            guard let trusted = CodexIdentityResolver.normalizeEmail(proof.trustedCurrentUsageEmail) else {
                return decision(.failClosed, .unresolvedWithoutTrustedEvidence)
            }
            email = trusted
            reason = .trustedContinuityNoCompetingOwner
        }
        guard signedIn == email else {
            return decision(.failClosed, .wrongEmail(expected: email, actual: signedIn))
        }

        var owners = Set<CodexDashboardKnownOwnerCandidate>()
        for candidate in proof.knownOwners
            where CodexIdentityResolver.normalizeEmail(candidate.normalizedEmail) == email
        {
            let owner = CodexIdentityMatcher.normalized(candidate.identity, fallbackEmail: "")
            // Only a provider ID can establish that two profile homes share an owner.
            let scope: String? = if case .providerAccount = owner {
                nil
            } else {
                candidate.sourceIsolationIdentifier
            }
            owners.insert(.init(identity: owner, normalizedEmail: email, sourceIsolationIdentifier: scope))
            if owners.count > 1 {
                return decision(.displayOnly, .sameEmailAmbiguity(email: email))
            }
        }
        if case .providerAccount = identity, owners.first?.identity != identity {
            return decision(.failClosed, .providerAccountLacksExactOwnershipProof)
        }
        return decision(.attach, reason)
    }

    private static func allowedEffects(
        disposition: CodexDashboardDisposition,
        sourceKind: CodexDashboardSourceKind) -> Set<CodexDashboardAllowedEffect>
    {
        guard disposition == .attach else { return [] }

        switch sourceKind {
        case .liveWeb:
            return [
                .subscriptionMetadataAttachment,
                .usageBackfill,
                .creditsAttachment,
                .refreshGuardSeed,
                .historicalBackfill,
            ]
        case .cachedDashboard:
            return [.cachedDashboardReuse]
        }
    }
}
