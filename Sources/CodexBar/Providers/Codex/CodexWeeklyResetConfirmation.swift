import CodexBarCore
import Foundation

struct CodexWeeklyResetPublicationCandidate: Codable, Sendable {
    static let currentEvidenceVersion = 1

    let evidenceVersion: Int
    let firstObservedAt: Date
    let createdAt: Date
    let snapshot: UsageSnapshot

    init(firstObservedAt: Date, createdAt: Date? = nil, snapshot: UsageSnapshot) {
        self.evidenceVersion = Self.currentEvidenceVersion
        self.firstObservedAt = firstObservedAt
        self.createdAt = createdAt ?? firstObservedAt
        self.snapshot = snapshot
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.evidenceVersion = try container.decode(Int.self, forKey: .evidenceVersion)
        self.firstObservedAt = try container.decode(Date.self, forKey: .firstObservedAt)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? self.firstObservedAt
        self.snapshot = try container.decode(UsageSnapshot.self, forKey: .snapshot)
    }
}

struct CodexWeeklyResetConfirmation: Sendable {
    @TaskLocal static var followUpAccount: CodexVisibleAccount?
    #if DEBUG
    @TaskLocal static var observationDateOverride: Date?
    @TaskLocal static var observationDateProviderOverride: (@Sendable () -> Date)?
    @TaskLocal static var followUpSleepOverride: (@Sendable (Duration) async throws -> Void)?
    #endif

    static var observationDate: Date {
        #if DEBUG
        self.observationDateProviderOverride?() ?? self.observationDateOverride ?? Date()
        #else
        Date()
        #endif
    }

    enum InitialDecision: Equatable, Sendable {
        case publishInitial
        case requiresConfirmation
        case preservePrevious
    }

    enum ConfirmationDecision: Equatable, Sendable {
        case publishConfirmation
        case preservePrevious
    }

    enum DelayedCandidateDecision: Equatable, Sendable {
        case publishCurrent
        case retainCandidate
        case discardCandidate
    }

    struct SourceEvidence: Equatable, Sendable {
        static let allExactOAuth = Self(
            previousIsExactOAuth: true,
            initialIsExactOAuth: true,
            confirmationIsExactOAuth: true)

        let previousIsExactOAuth: Bool
        let initialIsExactOAuth: Bool
        let confirmationIsExactOAuth: Bool
    }

    private struct AvailableCreditIdentity: Hashable {
        let id: String
        let resetType: String
        let expiresAt: Date?
    }

    private enum ResetCreditEvidence: Equatable {
        case none
        case consumed
        case noInventoryToPreserve
    }

    private static let resetEquivalenceToleranceSeconds: TimeInterval = 2 * 60
    private static let stableUnchangedBoundaryToleranceSeconds: TimeInterval = 1
    static let delayedCandidateMinimumAge: TimeInterval = 60
    private static let delayedCandidateMaximumAge: TimeInterval = 30 * 60
    private static let resetThreshold = 1.0

    static func initialDecision(
        previous: UsageSnapshot?,
        initial: UsageSnapshot) -> InitialDecision
    {
        guard self.isFinite(initial.updatedAt) else { return .preservePrevious }
        if let previous {
            guard self.isFinite(previous.updatedAt), initial.updatedAt > previous.updatedAt else {
                return .preservePrevious
            }
        }

        guard let previousWeekly = CodexConsumerProjection.sourceRateWindow(
            for: .weekly,
            snapshot: previous)
        else {
            guard let initialWeekly = CodexConsumerProjection.sourceRateWindow(
                for: .weekly,
                snapshot: initial)
            else {
                return .publishInitial
            }
            guard initialWeekly.usedPercent.isFinite else { return .preservePrevious }
            let boundary = Self.validResetBoundary(initialWeekly, capturedAt: initial.updatedAt)
            if initialWeekly.resetsAt != nil, boundary == nil {
                return .preservePrevious
            }
            guard initialWeekly.usedPercent <= Self.resetThreshold else { return .publishInitial }
            return boundary == nil ? .preservePrevious : .requiresConfirmation
        }
        guard previousWeekly.usedPercent.isFinite else {
            return .preservePrevious
        }
        // A source can legitimately omit the weekly lane and rely on the existing
        // reset-window backfill path. Only gate an explicit weekly observation.
        guard let initialWeekly = CodexConsumerProjection.sourceRateWindow(
            for: .weekly,
            snapshot: initial)
        else {
            return .preservePrevious
        }
        guard initialWeekly.usedPercent.isFinite else { return .preservePrevious }
        let previousBoundary = Self.finiteResetBoundary(previousWeekly)
        let initialBoundary = Self.finiteResetBoundary(initialWeekly)
        if initialWeekly.resetsAt != nil,
           Self.validResetBoundary(initialWeekly, capturedAt: initial.updatedAt) == nil
        {
            return .preservePrevious
        }
        if let previousBoundary, let initialBoundary,
           initialBoundary.timeIntervalSince(previousBoundary) < -Self.resetEquivalenceToleranceSeconds
        {
            return .preservePrevious
        }

        guard previousWeekly.usedPercent > Self.resetThreshold,
              initialWeekly.usedPercent <= Self.resetThreshold
        else {
            return .publishInitial
        }
        guard Self.validResetBoundary(initialWeekly, capturedAt: initial.updatedAt) != nil else {
            return .preservePrevious
        }
        return .requiresConfirmation
    }

    static func confirmationDecision(
        previous: UsageSnapshot?,
        previousEvidence: UsageSnapshot? = nil,
        initial: UsageSnapshot,
        confirmation: UsageSnapshot) -> ConfirmationDecision
    {
        guard previous.map({ self.isFinite($0.updatedAt) }) ?? true,
              self.isFinite(initial.updatedAt),
              self.isFinite(confirmation.updatedAt),
              confirmation.updatedAt > initial.updatedAt,
              let initialWeekly = CodexConsumerProjection.sourceRateWindow(
                  for: .weekly,
                  snapshot: initial),
              let confirmationWeekly = CodexConsumerProjection.sourceRateWindow(
                  for: .weekly,
                  snapshot: confirmation),
              initialWeekly.usedPercent.isFinite,
              confirmationWeekly.usedPercent.isFinite
        else {
            return .preservePrevious
        }
        let previousWeekly = CodexConsumerProjection.sourceRateWindow(
            for: .weekly,
            snapshot: previous)
        guard previousWeekly?.usedPercent.isFinite ?? true else { return .preservePrevious }
        let previousBoundary = previousWeekly.flatMap(Self.finiteResetBoundary)
        let confirmationBoundary = Self.finiteResetBoundary(confirmationWeekly)
        if confirmationWeekly.resetsAt != nil,
           Self.validResetBoundary(confirmationWeekly, capturedAt: confirmation.updatedAt) == nil
        {
            return .preservePrevious
        }
        if let previousBoundary, let confirmationBoundary,
           confirmationBoundary.timeIntervalSince(previousBoundary) < -Self.resetEquivalenceToleranceSeconds
        {
            return .preservePrevious
        }

        if confirmationWeekly.usedPercent > Self.resetThreshold {
            return .publishConfirmation
        }

        guard Self.normalizedPlan(initial) == Self.normalizedPlan(confirmation),
              initialWeekly.usedPercent <= Self.resetThreshold,
              let initialBoundary = Self.validResetBoundary(initialWeekly, capturedAt: initial.updatedAt),
              let confirmationBoundary = Self.validResetBoundary(
                  confirmationWeekly,
                  capturedAt: confirmation.updatedAt),
              abs(initialBoundary.timeIntervalSince(confirmationBoundary))
              < Self.resetEquivalenceToleranceSeconds
        else {
            return .preservePrevious
        }
        if let previous,
           let previousWeekly,
           let previousBoundary = Self.validResetBoundary(
               previousWeekly,
               capturedAt: previous.updatedAt)
        {
            let evidencePrevious = previousEvidence ?? previous
            let resetCreditEvidence = Self.resetCreditEvidence(
                previous: evidencePrevious,
                initial: initial,
                confirmation: confirmation)
            let permitsEarlyReset = resetCreditEvidence != .none
            if confirmation.updatedAt < previousBoundary.addingTimeInterval(-2 * 60),
               !permitsEarlyReset
            {
                return .preservePrevious
            }
            guard initialBoundary.timeIntervalSince(previousBoundary) >= Self.resetEquivalenceToleranceSeconds,
                  confirmationBoundary.timeIntervalSince(previousBoundary) >= Self.resetEquivalenceToleranceSeconds
            else {
                return resetCreditEvidence == .consumed ? .publishConfirmation : .preservePrevious
            }
        }
        return .publishConfirmation
    }

    static func evaluateDelayedCandidateCreation(
        previous: UsageSnapshot?,
        initial: UsageSnapshot,
        confirmation: UsageSnapshot,
        sourceEvidence: SourceEvidence,
        observedAt: Date? = nil) -> CandidateCreation
    {
        let observedAt = observedAt ?? self.observationDate
        guard sourceEvidence.previousIsExactOAuth,
              sourceEvidence.initialIsExactOAuth,
              sourceEvidence.confirmationIsExactOAuth
        else { return .rejected(.sourceNotExactOAuth) }
        guard let previous else { return .rejected(.missingPreviousSnapshot) }
        guard previous.dataConfidence == .exact,
              initial.dataConfidence == .exact,
              confirmation.dataConfidence == .exact
        else { return .rejected(.confidenceNotExact) }
        guard self.isFinite(previous.updatedAt),
              self.isFinite(initial.updatedAt),
              self.isFinite(confirmation.updatedAt),
              self.isFinite(observedAt)
        else { return .rejected(.invalidObservationTime) }
        guard initial.updatedAt > previous.updatedAt,
              confirmation.updatedAt > initial.updatedAt
        else { return .rejected(.nonMonotonicObservationTime) }
        guard let previousWeekly = CodexConsumerProjection.sourceRateWindow(for: .weekly, snapshot: previous),
              let initialWeekly = CodexConsumerProjection.sourceRateWindow(for: .weekly, snapshot: initial),
              let confirmationWeekly = CodexConsumerProjection.sourceRateWindow(for: .weekly, snapshot: confirmation)
        else { return .rejected(.missingWeeklyWindow) }
        guard previousWeekly.usedPercent.isFinite else { return .rejected(.invalidWeeklyUsage) }
        guard previousWeekly.usedPercent > Self.resetThreshold else { return .rejected(.resetThresholdMismatch) }
        guard initialWeekly.usedPercent.isFinite else { return .rejected(.invalidWeeklyUsage) }
        guard initialWeekly.usedPercent <= Self.resetThreshold else { return .rejected(.resetThresholdMismatch) }
        guard confirmationWeekly.usedPercent.isFinite else { return .rejected(.invalidWeeklyUsage) }
        guard confirmationWeekly.usedPercent <= Self.resetThreshold else { return .rejected(.resetThresholdMismatch) }
        guard let previousBoundary = validResetBoundary(previousWeekly, capturedAt: previous.updatedAt),
              let initialBoundary = validResetBoundary(initialWeekly, capturedAt: initial.updatedAt),
              let confirmationBoundary = validResetBoundary(
                  confirmationWeekly,
                  capturedAt: confirmation.updatedAt)
        else { return .rejected(.invalidResetBoundary) }
        guard abs(initialBoundary.timeIntervalSince(confirmationBoundary)) < self.resetEquivalenceToleranceSeconds
        else {
            return .rejected(.inconsistentResetBoundary)
        }
        guard self.isSupportedDelayedBoundary(previous: previousBoundary, current: initialBoundary),
              self.isSupportedDelayedBoundary(previous: previousBoundary, current: confirmationBoundary)
        else { return .rejected(.unsupportedResetBoundary) }
        guard self.haveCompatibleAccountIdentities(previous, initial, confirmation) else {
            return .rejected(.accountMismatch)
        }
        guard self.haveCompatiblePlans(previous, initial, confirmation) else { return .rejected(.planMismatch) }
        if let reason = positiveCreditInventoryRejection(previous, initial, confirmation) {
            return .rejected(reason)
        }
        return .created(CodexWeeklyResetPublicationCandidate(
            firstObservedAt: initial.updatedAt,
            createdAt: observedAt,
            snapshot: confirmation))
    }

    static func evaluateDelayedCandidate(
        previous: UsageSnapshot?,
        candidate: CodexWeeklyResetPublicationCandidate,
        current: UsageSnapshot,
        currentIsExactOAuth: Bool,
        observedAt: Date? = nil) -> DelayedEvaluation
    {
        let observedAt = observedAt ?? self.observationDate
        if let reason = self.delayedCandidateRejection(
            candidate, observedAt: observedAt, currentUpdatedAt: current.updatedAt)
        {
            return DelayedEvaluation(decision: .discardCandidate, reason: reason)
        }
        let age = observedAt.timeIntervalSince(candidate.createdAt)
        guard currentIsExactOAuth else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .sourceNotExactOAuth)
        }
        guard let previous else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .missingPreviousSnapshot)
        }
        guard previous.dataConfidence == .exact,
              candidate.snapshot.dataConfidence == .exact,
              current.dataConfidence == .exact
        else { return DelayedEvaluation(decision: .discardCandidate, reason: .confidenceNotExact) }
        guard let previousWeekly = CodexConsumerProjection.sourceRateWindow(for: .weekly, snapshot: previous),
              let candidateWeekly = CodexConsumerProjection.sourceRateWindow(
                  for: .weekly,
                  snapshot: candidate.snapshot),
              let currentWeekly = CodexConsumerProjection.sourceRateWindow(for: .weekly, snapshot: current)
        else { return DelayedEvaluation(decision: .discardCandidate, reason: .missingWeeklyWindow) }
        guard previousWeekly.usedPercent.isFinite else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .invalidWeeklyUsage)
        }
        guard previousWeekly.usedPercent > Self.resetThreshold else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .resetThresholdMismatch)
        }
        guard candidateWeekly.usedPercent.isFinite else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .invalidWeeklyUsage)
        }
        guard candidateWeekly.usedPercent <= Self.resetThreshold else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .resetThresholdMismatch)
        }
        guard currentWeekly.usedPercent.isFinite else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .invalidWeeklyUsage)
        }
        guard currentWeekly.usedPercent <= Self.resetThreshold else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .resetThresholdMismatch)
        }
        guard let previousBoundary = Self.validResetBoundary(previousWeekly, capturedAt: previous.updatedAt),
              let candidateBoundary = Self.validResetBoundary(
                  candidateWeekly,
                  capturedAt: candidate.snapshot.updatedAt),
              let currentBoundary = Self.validResetBoundary(currentWeekly, capturedAt: current.updatedAt)
        else { return DelayedEvaluation(decision: .discardCandidate, reason: .invalidResetBoundary) }
        // Unused weekly windows roll forward with each observation, including across normal refresh intervals.
        let unusedWeeklyWindows = zip(
            [candidateWeekly, currentWeekly],
            [candidate.snapshot.updatedAt, current.updatedAt]).allSatisfy { window, capturedAt in
            guard window.usedPercent == 0, window.windowMinutes == 7 * 24 * 60,
                  let boundary = window.resetsAt else { return false }
            return abs(boundary.timeIntervalSince(capturedAt) - 604_800) < Self.resetEquivalenceToleranceSeconds
        }
        guard abs(candidateBoundary.timeIntervalSince(currentBoundary)) < Self.resetEquivalenceToleranceSeconds ||
            (unusedWeeklyWindows && currentBoundary >= candidateBoundary)
        else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .inconsistentResetBoundary)
        }
        guard Self.isSupportedDelayedBoundary(previous: previousBoundary, current: candidateBoundary),
              Self.isSupportedDelayedBoundary(previous: previousBoundary, current: currentBoundary)
        else { return DelayedEvaluation(decision: .discardCandidate, reason: .unsupportedResetBoundary) }
        guard Self.haveCompatibleAccountIdentities(previous, candidate.snapshot, current) else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .accountMismatch)
        }
        guard Self.haveCompatiblePlans(previous, candidate.snapshot, current) else {
            return DelayedEvaluation(decision: .discardCandidate, reason: .planMismatch)
        }
        if let reason = Self.positiveCreditInventoryRejection(previous, candidate.snapshot, current) {
            return DelayedEvaluation(decision: .discardCandidate, reason: reason)
        }
        guard current.updatedAt > candidate.snapshot.updatedAt else {
            return DelayedEvaluation(decision: .retainCandidate, reason: .staleObservation)
        }
        return age >= Self.delayedCandidateMinimumAge
            ? DelayedEvaluation(decision: .publishCurrent, reason: .confirmedObservation)
            : DelayedEvaluation(decision: .retainCandidate, reason: .minimumDelay)
    }

    static func delayedCandidateRejection(
        _ candidate: CodexWeeklyResetPublicationCandidate,
        observedAt: Date,
        currentUpdatedAt: Date? = nil) -> Reason?
    {
        guard candidate.evidenceVersion == CodexWeeklyResetPublicationCandidate.currentEvidenceVersion else {
            return .evidenceVersionMismatch
        }
        guard self.isFinite(candidate.firstObservedAt),
              self.isFinite(candidate.createdAt),
              self.isFinite(candidate.snapshot.updatedAt),
              currentUpdatedAt.map(self.isFinite) ?? true,
              self.isFinite(observedAt)
        else {
            return .invalidObservationTime
        }
        let age = observedAt.timeIntervalSince(candidate.createdAt)
        guard age >= 0 else { return .futureCandidate }
        guard age <= self.delayedCandidateMaximumAge else { return .expiredCandidate }
        return nil
    }

    private static func haveCompatibleAccountIdentities(_ snapshots: UsageSnapshot...) -> Bool {
        let identities = snapshots.map { CodexIdentityResolver.normalizeEmail($0.accountEmail(for: .codex)) }
        guard let first = identities.compactMap(\.self).first else { return false }
        return identities.allSatisfy { $0 == first }
    }

    static func normalizedPlan(_ snapshot: UsageSnapshot?) -> String? {
        let plan = snapshot?.loginMethod(for: .codex)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plan?.isEmpty == false ? plan : nil
    }

    private static func haveCompatiblePlans(_ snapshots: UsageSnapshot...) -> Bool {
        // Codex exposes the subscription tier through loginMethod, so it is the plan identity here.
        let plans = snapshots.map { Self.normalizedPlan($0) }
        guard let first = plans.compactMap(\.self).first else { return false }
        return plans.allSatisfy { $0 == first }
    }

    private static func positiveCreditInventoryRejection(
        _ previous: UsageSnapshot,
        _ initial: UsageSnapshot,
        _ confirmation: UsageSnapshot) -> Reason?
    {
        let snapshots = previous.codexResetCredits == nil ? [initial, confirmation] : [previous, initial, confirmation]
        let creditSnapshots = snapshots.compactMap(\.codexResetCredits)
        guard creditSnapshots.count == snapshots.count else { return .missingCreditInventory }
        guard creditSnapshots.allSatisfy({ Self.isFinite($0.updatedAt) }) else { return .invalidCreditObservationTime }
        guard previous.codexResetCredits != nil ||
            creditSnapshots.allSatisfy({ $0.updatedAt > previous.updatedAt })
        else {
            return .nonMonotonicCreditObservationTime
        }
        guard zip(creditSnapshots, creditSnapshots.dropFirst()).allSatisfy({ pair in
            pair.1.updatedAt >= pair.0.updatedAt
        }) else {
            return .nonMonotonicCreditObservationTime
        }
        let inventories = creditSnapshots.compactMap { credits -> [AvailableCreditIdentity: Int]? in
            let available = credits.availableCredits(at: credits.updatedAt)
            guard available.count == credits.availableCount else { return nil }
            return available.reduce(into: [:]) { inventory, credit in
                let identity = AvailableCreditIdentity(
                    id: credit.id, resetType: credit.resetType, expiresAt: credit.expiresAt)
                inventory[identity, default: 0] += 1
            }
        }
        guard inventories.count == creditSnapshots.count,
              let first = inventories.first, !first.isEmpty
        else { return .inconsistentAvailableCreditCount }

        // With no historical inventory, matching fresh reads can confirm an early reset immediately.
        // Keep that path strict because it does not require a later independent observation.
        if previous.codexResetCredits == nil {
            guard !inventories.contains(where: \.isEmpty) else { return .inconsistentAvailableCreditCount }
            return inventories.allSatisfy { $0 == first } ? nil : .changedCreditInventory
        }

        for index in inventories.indices.dropFirst() {
            // Compare what was still valid at the next read. An expired credit can disappear
            // without having been redeemed, so expiry alone still requires delayed confirmation.
            let observedAt = creditSnapshots[index].updatedAt
            let expected = inventories[index - 1].filter { credit, _ in
                credit.expiresAt.map { $0 > observedAt } ?? true
            }
            guard expected == inventories[index] else { return .changedCreditInventory }
        }
        return nil
    }

    private static func isSupportedDelayedBoundary(previous: Date, current: Date) -> Bool {
        abs(current.timeIntervalSince(previous)) < self.stableUnchangedBoundaryToleranceSeconds
            || current.timeIntervalSince(previous) >= self.resetEquivalenceToleranceSeconds
    }

    private static func resetCreditEvidence(
        previous: UsageSnapshot,
        initial: UsageSnapshot,
        confirmation: UsageSnapshot) -> ResetCreditEvidence
    {
        // Missing history cannot prove consumption, but matching fresh inventories can corroborate an advanced reset.
        if previous.codexResetCredits == nil,
           initial.dataConfidence == .exact, confirmation.dataConfidence == .exact,
           self.haveCompatibleAccountIdentities(previous, initial, confirmation),
           self.haveCompatiblePlans(previous, initial, confirmation),
           self.positiveCreditInventoryRejection(previous, initial, confirmation) == nil
        {
            return .noInventoryToPreserve
        }
        guard let previousCredits = previous.codexResetCredits,
              let initialCredits = initial.codexResetCredits,
              let confirmationCredits = confirmation.codexResetCredits,
              self.isFinite(previousCredits.updatedAt),
              self.isFinite(initialCredits.updatedAt),
              self.isFinite(confirmationCredits.updatedAt),
              initialCredits.updatedAt >= previousCredits.updatedAt,
              confirmationCredits.updatedAt >= initialCredits.updatedAt
        else {
            return .none
        }
        let previouslyAvailableCredits = previousCredits.availableCredits(at: previousCredits.updatedAt)
        // An explicitly observed zero-credit inventory means there was no manual reset credit to
        // consume. Requiring consumption proof here would deadlock: the two consistent observations
        // (initial + confirmation) are the only signal a server-side early reset has, so trust them.
        guard !previouslyAvailableCredits.isEmpty else {
            return previousCredits.availableCount == 0 ? .noInventoryToPreserve : .none
        }
        let consumed = previouslyAvailableCredits.contains { previousCredit in
            Self.inventoryConfirmsConsumption(
                previousCredit: previousCredit,
                current: initialCredits,
                previousAvailableCount: previousCredits.availableCount) &&
                Self.inventoryConfirmsConsumption(
                    previousCredit: previousCredit,
                    current: confirmationCredits,
                    previousAvailableCount: previousCredits.availableCount)
        }
        return consumed ? .consumed : .none
    }

    private static func inventoryConfirmsConsumption(
        previousCredit: CodexRateLimitResetCredit,
        current: CodexRateLimitResetCreditsSnapshot,
        previousAvailableCount: Int) -> Bool
    {
        if let credit = current.credits.first(where: { $0.id == previousCredit.id }) {
            return credit.status == .redeeming || credit.status == .redeemed
        }
        // A credit can disappear because it expired. Only treat omission as consumption while
        // the previously available credit would still be valid at this inventory timestamp.
        guard previousCredit.expiresAt.map({ $0 > current.updatedAt }) ?? true else { return false }
        // The live provider omits a consumed credit instead of retaining a redeemed row, so the
        // successful inventory's aggregate count must also corroborate the disappearance.
        return current.availableCount < previousAvailableCount
    }

    private static func finiteResetBoundary(_ window: RateWindow) -> Date? {
        guard let boundary = window.resetsAt, isFinite(boundary) else { return nil }
        return boundary
    }

    private static func validResetBoundary(_ window: RateWindow, capturedAt: Date) -> Date? {
        guard let boundary = self.finiteResetBoundary(window), boundary > capturedAt else { return nil }
        return boundary
    }

    private static func isFinite(_ date: Date) -> Bool {
        date.timeIntervalSinceReferenceDate.isFinite
    }
}
