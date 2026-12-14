import Foundation

package enum CodexDisplacedLivePreservationNoneReason: Equatable {
    case liveMissing
    case targetMatchesLiveAuthIdentity
}

package enum CodexDisplacedLivePreservationRejectReason: Equatable {
    case liveUnreadable
    case liveAPIKeyOnlyUnsupported
    case liveIdentityMissingForPreservation
    case conflictingReadableManagedHome
}

package enum CodexDisplacedLivePreservationImportReason: Equatable {
    case noExistingManagedDestination
}

package enum CodexDisplacedLivePreservationRefreshReason: Equatable {
    case readableHomeIdentityMatch
    case readableHomeIdentityMatchUsingPersistedEmailFallback
}

package enum CodexDisplacedLivePreservationRepairReason: Equatable {
    case persistedProviderMatchWithMissingHome
    case persistedProviderMatchWithUnreadableHome
    case persistedLegacyEmailMatch
}

package enum CodexDisplacedLivePreservationPlan {
    case none(reason: CodexDisplacedLivePreservationNoneReason)
    case reject(reason: CodexDisplacedLivePreservationRejectReason)
    case importNew(reason: CodexDisplacedLivePreservationImportReason)
    case refreshExisting(
        destination: PreparedStoredManagedAccount,
        reason: CodexDisplacedLivePreservationRefreshReason)
    case repairExisting(
        destination: PreparedStoredManagedAccount,
        reason: CodexDisplacedLivePreservationRepairReason)
}

package struct CodexDisplacedLivePreservationPlanner {
    package func makePlan(context: PreparedPromotionContext) -> CodexDisplacedLivePreservationPlan {
        let liveAuthIdentity: PreparedIdentity
        switch context.live.homeState {
        case .missing:
            return .none(reason: .liveMissing)
        case .unreadable:
            return .reject(reason: .liveUnreadable)
        case .apiKeyOnly:
            return .reject(reason: .liveAPIKeyOnlyUnsupported)
        case let .readable(material):
            liveAuthIdentity = material.authIdentity
        }

        if context.target.remoteIdentity.matches(liveAuthIdentity) {
            return .none(reason: .targetMatchesLiveAuthIdentity)
        }

        let candidates = context.storedManagedAccounts.filter { $0.persisted.id != context.target.persisted.id }
        if let destination = candidates.first(where: {
            $0.authIdentity?.matches(liveAuthIdentity) == true && $0.remoteIdentity.matches(liveAuthIdentity)
        }) {
            return .refreshExisting(
                destination: destination,
                reason: liveAuthIdentity.email == nil
                    ? .readableHomeIdentityMatchUsingPersistedEmailFallback : .readableHomeIdentityMatch)
        }

        let repairCandidates = candidates.filter { candidate in
            let persisted = candidate.persisted
            if case let .providerAccount(id) = liveAuthIdentity.identity,
               persisted.effectiveWorkspaceAccountID == ManagedCodexAccount.normalizeWorkspaceAccountID(id)
            {
                return liveAuthIdentity.email == nil || persisted.email == liveAuthIdentity.email
            }
            return liveAuthIdentity.identity != .unresolved && persisted.effectiveWorkspaceAccountID == nil &&
                persisted.email == liveAuthIdentity.email
        }
        let providerCandidates = repairCandidates.filter { $0.persisted.effectiveWorkspaceAccountID != nil }
        let destinations = providerCandidates.isEmpty ? repairCandidates : providerCandidates
        if destinations.contains(where: { $0.authIdentity?.matches(liveAuthIdentity) == false }) {
            return .reject(reason: .conflictingReadableManagedHome)
        }
        // All candidates here are either provider matches or legacy email matches, never a mixture.
        if let destination = destinations.first {
            if providerCandidates.isEmpty {
                return .repairExisting(destination: destination, reason: .persistedLegacyEmailMatch)
            }
            switch destination.homeState {
            case .missing:
                return .repairExisting(destination: destination, reason: .persistedProviderMatchWithMissingHome)
            case .unreadable:
                return .repairExisting(destination: destination, reason: .persistedProviderMatchWithUnreadableHome)
            case .readable:
                break
            }
        }

        guard liveAuthIdentity.identity != .unresolved, liveAuthIdentity.email != nil else {
            return .reject(reason: .liveIdentityMissingForPreservation)
        }

        return .importNew(reason: .noExistingManagedDestination)
    }
}
