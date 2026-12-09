#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import CoreFoundation
import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// swiftlint:disable type_body_length file_length
enum CostUsageScanner {
    static let codexProjectMetadataVersion = 1
    typealias CancellationCheck = () throws -> Void
    typealias CodexListingMetadataReader = (URL) -> CodexFileMetadata

    static let log = CodexBarLog.logger(LogCategories.tokenCost)
    static let codexActiveSessionLookbackDays = 30
    static let codexCatchUpScanCandidateLimit = 512
    static let costScale = 1_000_000_000.0
    /// Reserved cache marker. Resolver-produced dependencies use `file|...` or `missing:...`;
    /// this value records that lineage exists but this rollout owns its counter or suffix.
    static let codexForkDependencyNotRequiredKey = "mode:lineage-only:v1"

    static func resetCodexDirectoryCursorsForTesting(under root: URL) {
        self.codexDirectoryCursorRegistry.reset(under: root)
    }

    final class CodexSessionHeadParseObserverStore: @unchecked Sendable {
        let observer: () -> Void

        init(observer: @escaping () -> Void) {
            self.observer = observer
        }
    }

    @TaskLocal private static var codexSessionHeadParseObserverStore: CodexSessionHeadParseObserverStore?

    static func withCodexSessionHeadParseObserverForTesting<T>(
        _ observer: @escaping () -> Void,
        operation: () throws -> T) rethrows -> T
    {
        try self.$codexSessionHeadParseObserverStore.withValue(.init(observer: observer)) {
            try operation()
        }
    }

    enum ClaudeLogProviderFilter {
        case all
        case vertexAIOnly
        case excludeVertexAI
    }

    struct CodexScanWorkMetrics: Equatable, Sendable {
        var usageRowsProcessed: Int
        var usageRowsRepriced: Int
        var tokenTimestampComparisons: Int
        var cacheAliasEntriesIndexed: Int
        var cacheAliasLookups: Int
        var cacheAliasCandidatesVisited: Int
        var activeLookbackCompletionCandidates: Int
        var codexDiscoveryVisits: Int
        var codexCandidateSelectionVisits: Int
        var codexFileScanAttempts: Int
        var codexProgressAccountingVisits: Int
        var codexListingMetadataReads: Int
        var codexListingRootStandardizations: Int
    }

    final class CodexScanWorkRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var processed = 0
        private var repriced = 0
        private var tokenTimestampComparisons = 0
        private var cacheAliasEntriesIndexed = 0
        private var cacheAliasLookups = 0
        private var cacheAliasCandidatesVisited = 0
        private var activeLookbackCompletionCandidates = 0
        private var codexDiscoveryVisits = 0
        private var codexCandidateSelectionVisits = 0
        private var codexFileScanAttempts = 0
        private var codexFileScanAttemptPaths: Set<String> = []
        private var codexProgressAccountingVisits = 0
        private var codexListingMetadataReads = 0
        private var codexListingRootStandardizations = 0

        func record(processed: Int, repriced: Int) {
            self.lock.lock()
            self.processed += max(0, processed)
            self.repriced += max(0, repriced)
            self.lock.unlock()
        }

        func recordTokenTimestampComparison() {
            self.lock.withLock { self.tokenTimestampComparisons += 1 }
        }

        func recordCacheAliasIndex(entries: Int) {
            self.lock.lock()
            self.cacheAliasEntriesIndexed += max(0, entries)
            self.lock.unlock()
        }

        func recordCacheAliasLookup(candidatesVisited: Int) {
            self.lock.lock()
            self.cacheAliasLookups += 1
            self.cacheAliasCandidatesVisited += max(0, candidatesVisited)
            self.lock.unlock()
        }

        func recordActiveLookbackFinalization(completionCandidates: Int) {
            self.lock.lock()
            self.activeLookbackCompletionCandidates += max(0, completionCandidates)
            self.lock.unlock()
        }

        func recordCodexDiscoveryVisit() {
            self.lock.lock()
            self.codexDiscoveryVisits += 1
            self.lock.unlock()
        }

        func recordCodexCandidateSelectionVisit() {
            self.lock.lock()
            self.codexCandidateSelectionVisits += 1
            self.lock.unlock()
        }

        func recordCodexFileScanAttempt(path: String) {
            self.lock.lock()
            self.codexFileScanAttempts += 1
            self.codexFileScanAttemptPaths.insert(path)
            self.lock.unlock()
        }

        func attemptedCodexFilePaths() -> Set<String> {
            self.lock.withLock { self.codexFileScanAttemptPaths }
        }

        func recordCodexProgressAccountingVisit() {
            self.lock.lock()
            self.codexProgressAccountingVisits += 1
            self.lock.unlock()
        }

        func recordCodexListingMetadataRead() {
            self.lock.withLock { self.codexListingMetadataReads += 1 }
        }

        func recordCodexListingRootStandardization() {
            self.lock.withLock { self.codexListingRootStandardizations += 1 }
        }

        func snapshot() -> CodexScanWorkMetrics {
            self.lock.lock()
            defer { self.lock.unlock() }
            return CodexScanWorkMetrics(
                usageRowsProcessed: self.processed,
                usageRowsRepriced: self.repriced,
                tokenTimestampComparisons: self.tokenTimestampComparisons,
                cacheAliasEntriesIndexed: self.cacheAliasEntriesIndexed,
                cacheAliasLookups: self.cacheAliasLookups,
                cacheAliasCandidatesVisited: self.cacheAliasCandidatesVisited,
                activeLookbackCompletionCandidates: self.activeLookbackCompletionCandidates,
                codexDiscoveryVisits: self.codexDiscoveryVisits,
                codexCandidateSelectionVisits: self.codexCandidateSelectionVisits,
                codexFileScanAttempts: self.codexFileScanAttempts,
                codexProgressAccountingVisits: self.codexProgressAccountingVisits,
                codexListingMetadataReads: self.codexListingMetadataReads,
                codexListingRootStandardizations: self.codexListingRootStandardizations)
        }
    }

    struct Options {
        var codexSessionsRoot: URL?
        /// Opt-in (default off): include the machine-local OpenCode database in the Codex
        /// report as a source-recorded contribution (#4752). The scanner's ambient-path
        /// gate in the fetcher decides whether it applies; the store merge keeps it
        /// provenance-labelled regardless.
        var includeOpenCodeLocalHistory = false
        var claudeProjectsRoots: [URL]?
        var cacheRoot: URL?
        var codexTraceDatabaseURL: URL?
        var codexScanBudgetForTesting: CodexScanBudget?
        var calendar: Calendar
        var refreshMinIntervalSeconds: TimeInterval = 60
        var claudeLogProviderFilter: ClaudeLogProviderFilter = .all
        /// Force a full rescan, ignoring per-file cache and incremental offsets.
        var forceRescan: Bool = false
        /// Maximum bounded slice read from one Codex rollout per refresh. Larger files
        /// resume from cached progress on later refreshes. Default 256 MiB.
        var maxCodexSessionFileBytes: Int64 = 256 * 1024 * 1024
        /// Soft budget for newly-read Codex session bytes in one refresh.
        /// Remaining dirty files are deferred to later refreshes. Default 512 MiB.
        var maxCodexScanBytesPerRefresh: Int64 = 512 * 1024 * 1024
        /// Optional wall-clock budget for newly-read Codex bytes in one refresh. The reader
        /// finishes its current 256 KiB chunk, persists resume state, and continues later.
        var maxCodexScanDurationPerRefresh: TimeInterval?
        /// Prefer newest session files first so recent usage lands before catch-up work.
        var preferNewestCodexSessionsFirst: Bool = true
        var codexScanWorkRecorderForTesting: CodexScanWorkRecorder?
        var codexScanDidYieldBeforeFileAttempt: (@Sendable (Bool) -> Void)?

        init(
            codexSessionsRoot: URL? = nil,
            includeOpenCodeLocalHistory: Bool = false,
            claudeProjectsRoots: [URL]? = nil,
            cacheRoot: URL? = nil,
            codexTraceDatabaseURL: URL? = nil,
            calendar: Calendar = .current,
            claudeLogProviderFilter: ClaudeLogProviderFilter = .all,
            forceRescan: Bool = false,
            maxCodexSessionFileBytes: Int64 = 256 * 1024 * 1024,
            maxCodexScanBytesPerRefresh: Int64 = 512 * 1024 * 1024,
            maxCodexScanDurationPerRefresh: TimeInterval? = nil,
            preferNewestCodexSessionsFirst: Bool = true,
            codexScanWorkRecorderForTesting: CodexScanWorkRecorder? = nil)
        {
            self.codexSessionsRoot = codexSessionsRoot
            self.includeOpenCodeLocalHistory = includeOpenCodeLocalHistory
            self.claudeProjectsRoots = claudeProjectsRoots
            self.cacheRoot = cacheRoot
            self.codexTraceDatabaseURL = codexTraceDatabaseURL
            self.calendar = calendar
            self.claudeLogProviderFilter = claudeLogProviderFilter
            self.forceRescan = forceRescan
            self.maxCodexSessionFileBytes = max(0, maxCodexSessionFileBytes)
            self.maxCodexScanBytesPerRefresh = max(0, maxCodexScanBytesPerRefresh)
            self.maxCodexScanDurationPerRefresh = maxCodexScanDurationPerRefresh.map { max(0, $0) }
            self.preferNewestCodexSessionsFirst = preferNewestCodexSessionsFirst
            self.codexScanWorkRecorderForTesting = codexScanWorkRecorderForTesting
        }
    }

    /// Per-refresh work limiter for Codex cost scans. Prevents multi-GB rollout corpora from
    /// monopolizing a core for hours while still allowing progressive catch-up.
    final class CodexScanBudget: @unchecked Sendable {
        let maxFileBytes: Int64
        let maxBytesPerRefresh: Int64
        var fileAttempts = 0
        private(set) var bytesConsumed: Int64 = 0
        private(set) var resumedPartialFileCount = 0
        private(set) var deferredByBudgetFileCount = 0
        private(set) var deferredByTimeBudgetFileCount = 0
        private var bytesReserved: Int64 = 0
        private let deadline: ContinuousClock.Instant?
        private let now: @Sendable () -> ContinuousClock.Instant
        private var recordedTimeDeferral = false

        init(
            maxFileBytes: Int64,
            maxBytesPerRefresh: Int64,
            maxDuration: TimeInterval? = nil,
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now })
        {
            self.maxFileBytes = max(0, maxFileBytes)
            self.maxBytesPerRefresh = max(0, maxBytesPerRefresh)
            self.now = now
            if let maxDuration, maxDuration > 0 {
                self.deadline = now().advanced(by: .seconds(maxDuration))
            } else {
                self.deadline = nil
            }
        }

        var yieldedBeforeFileAttempt: Bool {
            self.fileAttempts == 0 && self.bytesConsumed == 0 && self.deferredByTimeBudgetFileCount > 0
        }

        var hasTimeLimit: Bool {
            self.deadline != nil
        }

        enum Admission {
            case allow(Int64)
            case deferBudget
        }

        func admit(workBytes: Int64) -> Admission {
            let work = max(0, workBytes)
            if work > 0, self.shouldYield(additionalBytes: 0) {
                self.deferredByBudgetFileCount += 1
                return .deferBudget
            }
            let refreshRemaining = self.maxBytesPerRefresh > 0
                ? max(0, self.maxBytesPerRefresh - self.bytesConsumed - self.bytesReserved)
                : Int64.max
            if work > 0, refreshRemaining == 0 {
                self.deferredByBudgetFileCount += 1
                return .deferBudget
            }
            let fileAllowance = self.maxFileBytes > 0 ? self.maxFileBytes : Int64.max
            let allowance = min(work, fileAllowance, refreshRemaining)
            if allowance < work {
                self.resumedPartialFileCount += 1
            }
            self.bytesReserved += allowance
            return .allow(allowance)
        }

        func consume(workBytes: Int64) {
            let work = max(0, workBytes)
            self.bytesReserved = max(0, self.bytesReserved - work)
            self.bytesConsumed += work
        }

        func release(workBytes: Int64) {
            self.bytesReserved = max(0, self.bytesReserved - max(0, workBytes))
        }

        func complete(admittedWorkBytes: Int64, actualWorkBytes: Int64) {
            let admitted = max(0, admittedWorkBytes)
            let actual = min(admitted, max(0, actualWorkBytes))
            self.consume(workBytes: actual)
            self.release(workBytes: admitted - actual)
        }

        func shouldYield(additionalBytes: Int64) -> Bool {
            guard let deadline else { return false }
            guard self.bytesConsumed + self.bytesReserved + max(0, additionalBytes) > 0 else { return false }
            guard self.now() >= deadline else { return false }
            if !self.recordedTimeDeferral {
                self.recordedTimeDeferral = true
                self.deferredByTimeBudgetFileCount += 1
            }
            return true
        }

        func shouldStopBeforeNextFile() -> Bool {
            self.shouldYield(additionalBytes: 1)
        }
    }

    struct CodexParseResult {
        let days: [String: [String: [Int]]]
        var parsedBytes: Int64
        let scanTargetSize: Int64
        let lastModel: String?
        let lastTotals: CostUsageCodexTotals?
        let lastCountedTotals: CostUsageCodexTotals?
        let lastRawTotalsBaseline: CostUsageCodexTotals?
        let lastRawTotalsWatermark: CostUsageCodexTotals?
        let seenRawTotals: [CostUsageCodexTotals]
        let hasDivergentTotals: Bool
        let hasInterleavedTotals: Bool
        let lastCodexTurnID: String?
        let sessionId: String?
        let forkedFromId: String?
        let dependsOnParentTotals: Bool
        let projectPath: String?
        let codexSession: CostUsageCodexSessionMetadata
        let rows: [CodexUsageRow]
        let nextUsageRowIndex: Int
        let tokenSnapshots: [CostUsageCodexTokenSnapshot]
        let jsonlResumeState: CostUsageJsonl.ResumeState?
        let bufferedSubagentLines: [CodexBufferedFastLine]?
        let bufferedUnresolvedForkLines: [CodexBufferedFastLine]?
        var rowSourceEndOffsets: [Int: Int64] = [:]
        var forkAccountingState: CodexForkAccountingState?
        var requestLedgerState: CodexRequestLedgerState?
        var replacedLegacyRowIndices: Set<Int> = []
        /// Source pricing key of the legacy observation that each request-ledger row replaced.
        /// Ledger and token_count events carry different timestamps, so saved pricing must be found by this key.
        var ledgerLegacyPricingKeys: [Int: CodexSourcePricingKey] = [:]
    }

    /// An observation's turn and request size with its time, for pairing a ledger record with its token_count mirror
    /// when their cumulative counters diverge (for example after a resume).
    struct CodexNearMirror: Codable, Equatable {
        /// Codex usually writes both events for one response within a few seconds.
        static let windowMilliseconds: Int64 = 5000

        let key: String?
        let timestampMs: Int64
        /// Both counters advancing by exactly this request proves continuity even after compaction changes their
        /// offset.
        let counterAdvance: CounterAdvance

        enum CounterAdvance: String, Codable {
            case unknown, bounded, exact, intervening
        }

        func matches(_ other: CodexNearMirror?, allowDelayed: Bool = false) -> Bool {
            guard let key = self.key, let other, other.key == key,
                  self.counterAdvance != .intervening else { return false }
            return abs(other.timestampMs - self.timestampMs) <= Self.windowMilliseconds
                || (allowDelayed && self.timestampMs >= other.timestampMs
                    && self.counterAdvance == .exact && other.counterAdvance == .exact)
        }
    }

    enum CodexNativePricingTier: Codable, Equatable {
        case standard, priority, ultrafast, unknown

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(Bool.self) {
                self = value ? .priority : .standard
            } else {
                guard try container.decode(String.self) == "ultrafast" else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown pricing tier")
                }
                self = .ultrafast
            }
        }

        func encode(to encoder: Encoder) throws {
            if self == .ultrafast {
                try "ultrafast".encode(to: encoder)
            } else {
                try (self == .priority).encode(to: encoder)
            }
        }
    }

    struct CodexRequestPricingEvidence {
        var turnID: String?
        var nativeTier: CodexNativePricingTier?
        var hasCreatorAccount: Bool
    }

    struct CodexRequestLedgerState: Codable, Equatable {
        var responseIDs: Set<String> = []
        var mirroredResponses: [String: String]? = [:]
        var legacyRowIndices: [String: Int] = [:]
        var turnModels: [String: String] = [:]
        var activeTurnID: String?
        /// Thread settings persist until replaced, including across resumed turns.
        var threadPriority: Bool?
        var priorityTurnIDs: Set<String>?
        var threadUltrafast: Bool?
        var ultrafastTurnIDs: Set<String>?
        var resumedTurnPriority: Bool?
        var sessionID: String?
        var pendingLedgerMirrors: Set<String>?
        var pendingLedgerResponseID: String?
        var pendingLedgerPricingResponseID: String?
        var pendingLegacyMirrors: Set<String>?
        var pendingLegacyRowIndex: Int?
        var pendingLedgerNearMirror: CodexNearMirror?
        var pendingLegacyNearMirror: CodexNearMirror?
        /// Each side's latest cumulative counter. When the second observation of a near pair advanced its counter by
        /// more than its own usage, that counter saw another request in between, so the pair is two requests.
        var lastLedgerTotal: CostUsageCodexTotals?
        var lastLegacyTotal: CostUsageCodexTotals?
        var countedUsage: CostUsageCodexTotals?
        var turnPerformance: [String: CodexTurnPerformanceState]?

        mutating func clearPendingMirrors(when shouldClear: Bool = true) {
            guard shouldClear else { return }
            self.pendingLedgerMirrors = nil
            self.pendingLedgerResponseID = nil
            self.pendingLedgerPricingResponseID = nil
            self.pendingLegacyMirrors = nil
            self.pendingLegacyRowIndex = nil
            self.pendingLedgerNearMirror = nil
            self.pendingLegacyNearMirror = nil
        }

        mutating func rememberLegacyCounter(_ total: CostUsageCodexTotals?, when accepted: Bool) {
            if let total, accepted { self.lastLegacyTotal = total }
        }

        mutating func beginLegacyObservation(
            keys: Set<String>?,
            snapshot: String?,
            near: CodexNearMirror?) -> String?
        {
            // An already-owned snapshot cannot become a different pending response's mirror.
            if let snapshot, let owner = self.mirroredResponses?[snapshot], owner != self.pendingLedgerResponseID {
                return nil
            }
            defer { self.clearPendingMirrors() }
            guard let keys, let pending = self.pendingLedgerMirrors,
                  let snapshot, let responseID = self.pendingLedgerResponseID else { return nil }
            guard self.mirroredResponses?[snapshot] == responseID
                || !keys.isDisjoint(with: pending)
                || near?.matches(self.pendingLedgerNearMirror, allowDelayed: true) == true else { return nil }
            self.rememberMirrors([snapshot], responseID: responseID)
            return self.pendingLedgerPricingResponseID
        }

        mutating func rememberMirrors(_ keys: [String], responseID: String) {
            if self.mirroredResponses == nil { self.mirroredResponses = [:] }
            for key in keys {
                self.mirroredResponses?[key] = responseID
            }
        }
    }

    struct CodexForkAccountingState: Codable, Equatable {
        let metadata: CodexSessionMetadata
        let inheritedTotals: CostUsageCodexTotals?
        let remainingInheritedTotals: CostUsageCodexTotals?
    }

    struct CodexPricingEvidence: Codable, Equatable {
        let pricingModel: String?
        let pricingMode: String?
        /// Explicit unknown pricing blocks recovery from another observation of the request.
        var isUnpriced: Bool?
    }

    struct CodexUsageRow: Codable, Equatable {
        let day: String
        let model: String
        let rawModel: String?
        var turnID: String?
        let eventIndex: Int?
        let timestampUnixMs: Int64?
        let input: Int
        let cached: Int
        let output: Int
        let reasoning: Int?
        let responseID: String?
        let requestMirrorKeys: [String]?
        /// Set only when the source supplied an authoritative monetary cost.
        /// Estimated model-table pricing is resolved from token classes when reports are read.
        var knownCostNanos: Int64?
        var unpricedTokens: Int?
        var pricingModel: String?
        var pricingMode: String?
        /// Classified on report copies only; never written to the cache.
        var isIncludedInPlan: Bool?

        init(
            day: String,
            model: String,
            rawModel: String? = nil,
            turnID: String?,
            eventIndex: Int?,
            timestampUnixMs: Int64? = nil,
            input: Int,
            cached: Int,
            output: Int,
            reasoning: Int? = nil,
            knownCostNanos: Int64? = nil,
            unpricedTokens: Int? = nil,
            pricingModel: String? = nil,
            pricingMode: String? = nil,
            responseID: String? = nil,
            requestMirrorKeys: [String]? = nil)
        {
            self.day = day
            self.model = model
            self.rawModel = rawModel
            self.turnID = turnID
            self.eventIndex = eventIndex
            self.timestampUnixMs = timestampUnixMs
            self.input = input
            self.cached = cached
            self.output = output
            self.reasoning = reasoning.map { min(max(0, $0), max(0, output)) }
            self.responseID = responseID
            self.requestMirrorKeys = requestMirrorKeys
            self.knownCostNanos = knownCostNanos
            self.unpricedTokens = unpricedTokens
            self.pricingModel = pricingModel
            self.pricingMode = pricingMode
        }
    }

    struct CodexScanState {
        var contributingSessionIds: Set<String> = []
        var seenFileIds: Set<String> = []
        var seenCodexUsageRowKeys: Set<String> = []
        var deferredCachePaths: Set<String> = []
    }

    struct CodexScannedSession {
        let id: String?
        let contributedUsage: Bool

        init(id: String?, days: [String: [String: [Int]]]) {
            self.id = id
            self.contributedUsage = !days.isEmpty
        }
    }

    enum CodexForkBaseline {
        case resolved(CostUsageCodexTotals?)
        case unresolved
    }

    static func codexTotalsEqual(_ lhs: CostUsageCodexTotals?, _ rhs: CostUsageCodexTotals?) -> Bool {
        lhs?.input == rhs?.input && lhs?.cached == rhs?.cached && lhs?.output == rhs?.output
    }

    static func codexTotalsAtLeast(_ lhs: CostUsageCodexTotals, _ rhs: CostUsageCodexTotals) -> Bool {
        lhs.input >= rhs.input && lhs.cached >= rhs.cached && lhs.output >= rhs.output
    }

    private static func codexTotalsAtMost(_ lhs: CostUsageCodexTotals, _ rhs: CostUsageCodexTotals) -> Bool {
        lhs.input <= rhs.input && lhs.cached <= rhs.cached && lhs.output <= rhs.output
    }

    private static func codexLooksLikeStaleRegression(
        current: CostUsageCodexTotals,
        previous: CostUsageCodexTotals,
        last: CostUsageCodexTotals) -> Bool
    {
        // Mirrors tokscale: staleness applies only after an actual field-level
        // regression, including the optional reasoning subset. Compare reasoning
        // only when both snapshots provide it; an omitted field is unknown, not zero.
        let reasoningRegressed: Bool = switch (current.reasoning, previous.reasoning) {
        case let (.some(currentReasoning), .some(previousReasoning)):
            currentReasoning < previousReasoning
        case (.some, .none), (.none, .some), (.none, .none):
            false
        }
        guard current.input < previous.input
            || current.cached < previous.cached
            || current.output < previous.output
            || reasoningRegressed
        else { return false }
        let previousTotal = previous.input + previous.output + previous.cached + (previous.reasoning ?? 0)
        let currentTotal = current.input + current.output + current.cached + (current.reasoning ?? 0)
        let lastTotal = last.input + last.output + last.cached + (last.reasoning ?? 0)
        if previousTotal <= 0 || currentTotal <= 0 || lastTotal <= 0 {
            return false
        }
        return currentTotal * 100 >= previousTotal * 98
            || currentTotal + lastTotal * 2 >= previousTotal
    }

    private static func codexShouldPreferTotalDelta(
        rawBaseline: CostUsageCodexTotals?,
        currentTotal: CostUsageCodexTotals,
        totalDelta: CostUsageCodexTotals,
        lastDelta: CostUsageCodexTotals,
        sawDivergentTotals: Bool) -> Bool
    {
        guard !sawDivergentTotals, let rawBaseline else { return false }
        return Self.codexTotalsAtLeast(currentTotal, rawBaseline)
            && Self.codexTotalsAtMost(totalDelta, lastDelta)
    }

    private static func codexAddTotals(
        _ lhs: CostUsageCodexTotals,
        _ rhs: CostUsageCodexTotals) -> CostUsageCodexTotals
    {
        CostUsageCodexTotals(
            input: lhs.input + rhs.input,
            cached: lhs.cached + rhs.cached,
            output: lhs.output + rhs.output,
            reasoning: self.codexAddOptional(lhs.reasoning, rhs.reasoning))
    }

    private static func codexMinTotals(
        _ lhs: CostUsageCodexTotals,
        _ rhs: CostUsageCodexTotals) -> CostUsageCodexTotals
    {
        CostUsageCodexTotals(
            input: min(lhs.input, rhs.input),
            cached: min(lhs.cached, rhs.cached),
            output: min(lhs.output, rhs.output),
            reasoning: self.codexMinOptional(lhs.reasoning, rhs.reasoning))
    }

    static func codexTotalDelta(
        from baseline: CostUsageCodexTotals?,
        to current: CostUsageCodexTotals) -> CostUsageCodexTotals
    {
        let reasoning = Self.codexOptionalDelta(
            from: baseline?.reasoning,
            to: current.reasoning,
            hasBaseline: baseline != nil)
        let baseline = baseline ?? .init(input: 0, cached: 0, output: 0)
        return CostUsageCodexTotals(
            input: max(0, current.input - baseline.input),
            cached: max(0, current.cached - baseline.cached),
            output: max(0, current.output - baseline.output),
            reasoning: reasoning)
    }

    private static func codexDivergentTotalDelta(
        rawBaseline: CostUsageCodexTotals?,
        countedBaseline: CostUsageCodexTotals?,
        current: CostUsageCodexTotals) -> CostUsageCodexTotals
    {
        let rawBaseline = rawBaseline ?? .init(input: 0, cached: 0, output: 0)
        let countedBaseline = countedBaseline ?? .init(input: 0, cached: 0, output: 0)

        func delta(raw: Int, counted: Int, current: Int) -> Int {
            if current >= raw {
                return max(0, current - raw)
            }
            return max(0, current - counted)
        }

        return CostUsageCodexTotals(
            input: delta(raw: rawBaseline.input, counted: countedBaseline.input, current: current.input),
            cached: delta(raw: rawBaseline.cached, counted: countedBaseline.cached, current: current.cached),
            output: delta(raw: rawBaseline.output, counted: countedBaseline.output, current: current.output),
            reasoning: Self.codexDivergentOptionalDelta(
                raw: rawBaseline.reasoning,
                counted: countedBaseline.reasoning,
                current: current.reasoning))
    }

    private static func codexMaxTotals(
        _ lhs: CostUsageCodexTotals?,
        _ rhs: CostUsageCodexTotals) -> CostUsageCodexTotals
    {
        guard let lhs else { return rhs }
        return CostUsageCodexTotals(
            input: max(lhs.input, rhs.input),
            cached: max(lhs.cached, rhs.cached),
            output: max(lhs.output, rhs.output),
            reasoning: Self.codexMaxOptional(lhs.reasoning, rhs.reasoning))
    }

    /// Post-latch totals containment for interleaved cumulative counters (issue #2037 Phase 1).
    ///
    /// - When `current` is below the watermark, resume from the counted baseline so #968-style
    ///   recovery still works (`current - counted`).
    /// - When `current` is at/above the watermark, advance from `max(watermark, counted)` so a
    ///   high/low lineage flip cannot re-count the gap between lineages.
    private static func codexContainedTotalDelta(
        watermark: CostUsageCodexTotals?,
        counted: CostUsageCodexTotals?,
        current: CostUsageCodexTotals) -> CostUsageCodexTotals
    {
        let watermark = watermark ?? .init(input: 0, cached: 0, output: 0)
        let counted = counted ?? .init(input: 0, cached: 0, output: 0)

        func component(water: Int, counted: Int, current: Int) -> Int {
            if current >= water {
                return max(0, current - max(water, counted))
            }
            return max(0, current - counted)
        }

        return CostUsageCodexTotals(
            input: component(water: watermark.input, counted: counted.input, current: current.input),
            cached: component(water: watermark.cached, counted: counted.cached, current: current.cached),
            output: component(water: watermark.output, counted: counted.output, current: current.output),
            reasoning: Self.codexContainedOptionalDelta(
                water: watermark.reasoning,
                counted: counted.reasoning,
                current: current.reasoning))
    }

    private static func codexAddOptional(_ lhs: Int?, _ rhs: Int?) -> Int? {
        guard let lhs, let rhs else { return nil }
        return lhs + rhs
    }

    private static func codexMinOptional(_ lhs: Int?, _ rhs: Int?) -> Int? {
        guard let lhs, let rhs else { return nil }
        return min(lhs, rhs)
    }

    private static func codexMaxOptional(_ lhs: Int?, _ rhs: Int?) -> Int? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): max(lhs, rhs)
        case let (lhs?, nil): lhs
        case let (nil, rhs?): rhs
        case (nil, nil): nil
        }
    }

    private static func codexSubtractOptional(_ value: Int?, _ baseline: Int?) -> Int? {
        guard let value, let baseline else { return nil }
        return max(0, value - baseline)
    }

    private static func codexOptionalDelta(from baseline: Int?, to current: Int?, hasBaseline: Bool) -> Int? {
        guard let current else { return nil }
        if !hasBaseline {
            return current
        }
        guard let baseline else { return nil }
        return max(0, current - baseline)
    }

    private static func codexDivergentOptionalDelta(raw: Int?, counted: Int?, current: Int?) -> Int? {
        guard let raw, let counted, let current else { return nil }
        if current >= raw {
            return max(0, current - raw)
        }
        return max(0, current - counted)
    }

    private static func codexContainedOptionalDelta(water: Int?, counted: Int?, current: Int?) -> Int? {
        guard let water, let counted, let current else { return nil }
        if current >= water {
            return max(0, current - max(water, counted))
        }
        return max(0, current - counted)
    }

    /// Post-latch event delta: contained totals growth, optionally capped by `last`.
    ///
    /// `last` alone must never increase counted usage when the contained totals delta is zero
    /// (smaller lineage below the watermark is an accepted Phase 1 undercount).
    private static func codexPostLatchEventDelta(
        watermark: CostUsageCodexTotals?,
        counted: CostUsageCodexTotals?,
        current: CostUsageCodexTotals,
        adjustedLast: CostUsageCodexTotals?) -> CostUsageCodexTotals
    {
        let contained = Self.codexContainedTotalDelta(
            watermark: watermark,
            counted: counted,
            current: current)
        guard let adjustedLast else { return contained }
        return Self.codexMinTotals(adjustedLast, contained)
    }

    /// Shared accounting guard for cumulative Codex token counters (issue #2037).
    ///
    /// Ultra-mode sessions interleave cumulative snapshots from several fork lineages inside one
    /// session file. The tracker keeps a monotonic high watermark (never lowered). After a drop
    /// latches interleaved mode, deltas use `codexPostLatchEventDelta` so gap recounting is
    /// impossible. `seenRawTotals` is an optional precision optimization for exact re-emissions;
    /// correctness does not depend on it once post-latch containment is active.
    struct CodexTotalsTracker {
        static let seenRawTotalsLimit = 64

        private(set) var watermark: CostUsageCodexTotals?
        private(set) var seenRawTotals: [CostUsageCodexTotals]
        private(set) var sawInterleavedTotals: Bool

        init(
            watermark: CostUsageCodexTotals? = nil,
            seenRawTotals: [CostUsageCodexTotals] = [],
            sawInterleavedTotals: Bool = false)
        {
            self.watermark = watermark
            self.seenRawTotals = Array(seenRawTotals.suffix(Self.seenRawTotalsLimit))
            self.sawInterleavedTotals = sawInterleavedTotals
        }

        func isSeen(_ totals: CostUsageCodexTotals) -> Bool {
            self.seenRawTotals.contains { CostUsageScanner.codexTotalsEqual($0, totals) }
        }

        /// Latches interleaved mode when any component of an observed cumulative snapshot drops
        /// strictly below the watermark. A monotonic counter cannot decrease, so a drop means either
        /// a second lineage or a reset; both must stop trusting gap-sized totals deltas.
        mutating func latchIfBelowWatermark(_ totals: CostUsageCodexTotals) {
            guard let watermark = self.watermark else { return }
            if totals.input < watermark.input
                || totals.cached < watermark.cached
                || totals.output < watermark.output
            {
                self.sawInterleavedTotals = true
            }
        }

        /// Records an observed cumulative snapshot: raises the watermark and remembers the exact
        /// value for best-effort re-emission suppression. Call after computing the event's delta.
        mutating func commitObserved(_ totals: CostUsageCodexTotals) {
            self.raiseWatermark(to: totals)
            if !self.seenRawTotals.contains(where: { CostUsageScanner.codexTotalsEqual($0, totals) }) {
                self.seenRawTotals.append(totals)
                if self.seenRawTotals.count > Self.seenRawTotalsLimit {
                    self.seenRawTotals.removeFirst(self.seenRawTotals.count - Self.seenRawTotalsLimit)
                }
            }
        }

        /// Raises the watermark for baseline assignments that are not observed raw snapshots
        /// (for example counted totals in last-only streams). Never lowers it.
        mutating func raiseWatermark(to totals: CostUsageCodexTotals) {
            self.watermark = CostUsageScanner.codexMaxTotals(self.watermark, totals)
        }
    }

    /// Cumulative-totals accounting for parent-session snapshot building. Applies the same
    /// containment policy as `parseCodexFileCancellable` so fork children inherit baselines
    /// computed under identical rules.
    struct CodexSnapshotAccumulator {
        var countedTotals: CostUsageCodexTotals?
        var rawTotalsBaseline: CostUsageCodexTotals?
        var sawDivergentTotals = false
        var tracker = CodexTotalsTracker()

        init(state: CostUsageCodexTokenAccumulatorState? = nil) {
            guard let state else { return }
            self.countedTotals = state.countedTotals
            self.rawTotalsBaseline = state.rawTotalsBaseline
            self.sawDivergentTotals = state.sawDivergentTotals
            self.tracker = CodexTotalsTracker(
                watermark: state.rawTotalsWatermark,
                seenRawTotals: state.seenRawTotals,
                sawInterleavedTotals: state.sawInterleavedTotals)
        }

        var state: CostUsageCodexTokenAccumulatorState {
            CostUsageCodexTokenAccumulatorState(
                countedTotals: self.countedTotals,
                rawTotalsBaseline: self.rawTotalsBaseline,
                sawDivergentTotals: self.sawDivergentTotals,
                rawTotalsWatermark: self.tracker.watermark,
                seenRawTotals: self.tracker.seenRawTotals,
                sawInterleavedTotals: self.tracker.sawInterleavedTotals)
        }

        /// Applies one token-count event and returns the counted cumulative totals afterwards.
        mutating func apply(
            last: CostUsageCodexTotals?,
            total: CostUsageCodexTotals?) -> CostUsageCodexTotals
        {
            // Parent snapshots retain the counter's inherited origin; it is not new billed usage.
            if self.countedTotals == nil, let total, let last {
                self.countedTotals = CostUsageScanner.codexTotalDelta(from: last, to: total)
            }
            let hasReasoning = last?.reasoning != nil || total?.reasoning != nil
            let base = self.countedTotals ?? .init(
                input: 0,
                cached: 0,
                output: 0,
                reasoning: hasReasoning ? 0 : nil)
            if let total {
                // Best-effort exact re-emission suppression (precision only; containment is load-bearing).
                if self.tracker.isSeen(total) {
                    return base
                }
                let staleBaseline = self.tracker.watermark ?? self.rawTotalsBaseline
                if let previousTotal = staleBaseline,
                   CostUsageScanner.codexLooksLikeStaleRegression(
                       current: total,
                       previous: previousTotal,
                       last: last ?? .init(input: 0, cached: 0, output: 0))
                {
                    // Mirrors tokscale: a cumulative snapshot that regressed by roughly
                    // one recent increment is stale, not a second lineage or hard reset.
                    return base
                }
                self.tracker.latchIfBelowWatermark(total)
            }
            let watermarkBaseline = self.tracker.watermark ?? self.rawTotalsBaseline
            defer {
                if let total {
                    self.tracker.commitObserved(total)
                }
            }

            if let last {
                var countedDelta = last
                if let total {
                    if self.tracker.sawInterleavedTotals {
                        countedDelta = CostUsageScanner.codexPostLatchEventDelta(
                            watermark: watermarkBaseline,
                            counted: self.countedTotals,
                            current: total,
                            adjustedLast: last)
                    } else {
                        let totalDelta = CostUsageScanner.codexTotalDelta(from: watermarkBaseline, to: total)
                        if CostUsageScanner.codexShouldPreferTotalDelta(
                            rawBaseline: watermarkBaseline,
                            currentTotal: total,
                            totalDelta: totalDelta,
                            lastDelta: last,
                            sawDivergentTotals: self.sawDivergentTotals)
                        {
                            countedDelta = totalDelta
                        }
                    }
                    let next = CostUsageScanner.codexAddTotals(base, countedDelta)
                    self.countedTotals = next
                    self.rawTotalsBaseline = total
                    if !CostUsageScanner.codexTotalsEqual(total, next) {
                        self.sawDivergentTotals = true
                    }
                    return next
                }
                let next = CostUsageScanner.codexAddTotals(base, countedDelta)
                self.countedTotals = next
                self.rawTotalsBaseline = next
                self.tracker.raiseWatermark(to: next)
                return next
            }

            if let total {
                let delta: CostUsageCodexTotals = if self.tracker.sawInterleavedTotals {
                    CostUsageScanner.codexContainedTotalDelta(
                        watermark: watermarkBaseline,
                        counted: self.countedTotals,
                        current: total)
                } else if self.sawDivergentTotals {
                    CostUsageScanner.codexDivergentTotalDelta(
                        rawBaseline: watermarkBaseline,
                        countedBaseline: self.countedTotals,
                        current: total)
                } else {
                    CostUsageScanner.codexTotalDelta(from: watermarkBaseline, to: total)
                }
                let counted = CostUsageScanner.codexAddTotals(base, delta)
                self.countedTotals = counted
                self.rawTotalsBaseline = total
                if !CostUsageScanner.codexTotalsEqual(total, counted) {
                    self.sawDivergentTotals = true
                }
                return counted
            }

            return base
        }
    }

    static let codexTokenCheckpointStride: Int64 = 4 * 1024 * 1024

    static func codexTokenCheckpoints(
        for events: [CostUsageCodexTokenSnapshot]) -> [CostUsageCodexTokenCheckpoint]
    {
        self.appendingCodexTokenCheckpoints(
            events, to: [], startingEventIndex: 0, initialState: CodexSnapshotAccumulator().state)
    }

    /// Extends sparse checkpoints from the persisted terminal accumulator. Only the appended
    /// token events are folded; the already-indexed prefix is never replayed.
    static func appendingCodexTokenCheckpoints(
        _ events: [CostUsageCodexTokenSnapshot],
        to checkpoints: [CostUsageCodexTokenCheckpoint],
        startingEventIndex: Int,
        initialState: CostUsageCodexTokenAccumulatorState) -> [CostUsageCodexTokenCheckpoint]
    {
        guard !events.isEmpty else { return checkpoints }
        var accumulator = CodexSnapshotAccumulator(state: initialState)
        var appended: [CostUsageCodexTokenCheckpoint] = []
        var lastCheckpointOffset = checkpoints.last?.endOffset ?? 0
        for (offset, event) in events.enumerated() {
            _ = accumulator.apply(last: event.last, total: event.total)
            guard let endOffset = event.endOffset else { continue }
            let reachedStride = endOffset - lastCheckpointOffset >= Self.codexTokenCheckpointStride
            let isLastEvent = offset == events.index(before: events.endIndex)
            guard reachedStride || isLastEvent else { continue }
            appended.append(CostUsageCodexTokenCheckpoint(
                eventIndex: startingEventIndex + offset,
                timestamp: event.timestamp,
                endOffset: endOffset,
                state: accumulator.state))
            lastCheckpointOffset = endOffset
        }
        return checkpoints + appended
    }

    struct CodexScanResources {
        let fileIndex: CodexSessionFileIndex
        let inheritedResolver: CodexInheritedTotalsResolver
        let cachePathAliasIndex: CodexCachePathAliasIndex
        let scanHistoryHydrator: CodexScanHistoryHydrator
        let projectPathResolver: CodexCanonicalProjectPathResolver
        let modelsDevCatalog: ModelsDevCatalog?
        let modelsDevCacheRoot: URL?
        let priorityTurns: [String: CodexPriorityTurnMetadata]
    }

    final class CodexCachePathAliasIndex {
        private var pathsByFileID: [String: Set<String>] = [:]
        private var fileIDByPath: [String: String] = [:]
        private let workRecorder: CodexScanWorkRecorder?

        init(files: [String: CostUsageFileUsage], workRecorder: CodexScanWorkRecorder? = nil) {
            self.workRecorder = workRecorder
            var indexedEntries = 0
            for (path, usage) in files {
                guard let fileID = usage.codexScanFileId else { continue }
                self.pathsByFileID[fileID, default: []].insert(path)
                self.fileIDByPath[path] = fileID
                indexedEntries += 1
            }
            workRecorder?.recordCacheAliasIndex(entries: indexedEntries)
        }

        func aliases(fileID: String, excludingPath path: String) -> [String] {
            let candidates = self.pathsByFileID[fileID] ?? []
            self.workRecorder?.recordCacheAliasLookup(candidatesVisited: candidates.count)
            return candidates.filter { $0 != path }.sorted()
        }

        func update(path: String, fileID: String?) {
            if let previousFileID = self.fileIDByPath[path], previousFileID != fileID {
                self.pathsByFileID[previousFileID]?.remove(path)
                if self.pathsByFileID[previousFileID]?.isEmpty == true {
                    self.pathsByFileID.removeValue(forKey: previousFileID)
                }
                self.fileIDByPath.removeValue(forKey: path)
            }
            guard let fileID else { return }
            self.pathsByFileID[fileID, default: []].insert(path)
            self.fileIDByPath[path] = fileID
        }

        func remove(path: String) {
            self.update(path: path, fileID: nil)
        }
    }

    struct CodexFileScanContext {
        let range: CostUsageDayRange
        let forceFullScan: Bool
        let sourceRowRecoveryPathKeys: Set<String>
        let dropDeferredCodexRows: Bool
        let requiresTurnIDCache: Bool
        let changedPriorityTurnIDs: Set<String>
        let resources: CodexScanResources
        let checkCancellation: CancellationCheck?
        let scanBudget: CodexScanBudget?
        let workRecorder: CodexScanWorkRecorder?
    }

    final class CodexCanonicalProjectPathResolver {
        private enum SafePathResolution {
            case resolved(path: String, mode: mode_t)
            case protectedTarget(String)
            case unavailable
        }

        private enum GitDirectoryEntry {
            case regularFile(repoRoot: String, filePath: String)
            case directory(repoRoot: String)
            case protectedMetadata
        }

        private static let protectedHomeRelativePaths = [
            "Desktop",
            "Documents",
            "Downloads",
            "Library/Mobile Documents",
            "Library/CloudStorage",
        ]
        private static let protectedGlobalPaths = [
            "/Volumes",
        ]
        private static let maxSymlinkExpansions = 32
        private static let maxGitPointerBytes = 64 * 1024

        private var cache: [String: String] = [:]
        private let homeDirectoryPath: String
        private let homeCodexWorktreesPrefix: String
        private let protectedRoots: [String]
        private let gitWorktreeListRunner: (String, String?) -> String?
        private let filesystemProbeObserver: ((String) -> Void)?

        init(
            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
            environment: [String: String] = ProcessInfo.processInfo.environment,
            gitWorktreeListRunner: ((String, String?) -> String?)? = nil,
            filesystemProbeObserver: ((String) -> Void)? = nil)
        {
            // Provider-specific by design: Codex worktree sessions canonicalize to their source project path.
            let normalizedHome = Self.lexicalStandardizedPath(homeDirectory.path) ?? homeDirectory.standardizedFileURL
                .path
            self.homeDirectoryPath = normalizedHome
            self.homeCodexWorktreesPrefix = Self.lexicalStandardizedPath("\(normalizedHome)/.codex/worktrees")
                ?? homeDirectory
                .appendingPathComponent(".codex/worktrees", isDirectory: true)
                .standardizedFileURL
                .path
            self.protectedRoots = Self.buildProtectedRoots(
                homeDirectoryPath: normalizedHome,
                environmentHome: environment["HOME"])
            self.gitWorktreeListRunner = gitWorktreeListRunner ?? { projectPath, ceilingDirectory in
                Self.gitWorktreeList(projectPath: projectPath, ceilingDirectory: ceilingDirectory)
            }
            self.filesystemProbeObserver = filesystemProbeObserver
        }

        func canonicalProjectPath(for projectPath: String?) -> String? {
            guard let projectPath else { return nil }
            if let cached = self.cache[projectPath] {
                return cached
            }
            let resolved = self.resolveCanonicalProjectPath(projectPath) ?? projectPath
            self.cache[projectPath] = resolved
            return resolved
        }

        private func resolveCanonicalProjectPath(_ projectPath: String) -> String? {
            guard let lexicalPath = Self.standardizedAbsolutePath(
                projectPath,
                homeDirectoryPath: self.homeDirectoryPath)
            else { return nil }
            // Never stat, read, or spawn git inside macOS-protected folders.
            guard !self.isPrivacyProtected(lexicalPath) else { return nil }

            guard case let .resolved(safeDirectory, mode) = self.safeResolvePath(lexicalPath),
                  mode == S_IFDIR
            else { return nil }

            guard let gitEntry = self.findSafeGitEntry(startingAt: safeDirectory) else { return nil }
            switch gitEntry {
            case .protectedMetadata:
                return nil
            case let .directory(repoRoot):
                if !self.isEphemeralWorktreePath(repoRoot) {
                    return Self.canonicalOutputPath(repoRoot)
                }
                guard !self.gitWorktreeAdminReferencesProtectedPath(gitDir: "\(repoRoot)/.git") else { return nil }
                return self.resolveFromGitWorktreeList(projectPath: safeDirectory, repoRoot: repoRoot)
            case let .regularFile(repoRoot, filePath):
                return self.resolveLinkedWorktree(
                    safeDirectory: safeDirectory,
                    repoRoot: repoRoot,
                    filePath: filePath)
            }
        }

        private func resolveLinkedWorktree(
            safeDirectory: String,
            repoRoot: String,
            filePath: String) -> String?
        {
            guard let gitDirPath = self.gitDirFromGitFile(filePath, relativeTo: repoRoot) else { return nil }
            switch self.safeResolvePath(gitDirPath) {
            case let .protectedTarget(protectedGitDir):
                guard let derived = Self.mainRepositoryPath(fromWorktreeGitDir: protectedGitDir),
                      !self.isEphemeralWorktreePath(derived)
                else { return nil }
                return Self.canonicalOutputPath(derived)
            case .unavailable:
                return nil
            case let .resolved(safeGitDir, gitDirMode):
                guard gitDirMode == S_IFDIR else { return nil }
                if let commonDir = self.commonGitDir(forWorktreeGitDir: safeGitDir) {
                    if let resolvedFromCommon = self.resolveCommonGitDirOrFallback(commonDir) {
                        return resolvedFromCommon.path
                    }
                }
                return self.resolveFromGitWorktreeList(projectPath: safeDirectory, repoRoot: repoRoot)
            }
        }

        private struct CommonGitDirOutcome {
            let path: String?
        }

        /// Returns `nil` when `commonDir` is safe for `git worktree list`, or a terminal outcome
        /// (derived path or `nil` fail-closed) when `git` must not run.
        private func resolveCommonGitDirOrFallback(_ commonDir: String) -> CommonGitDirOutcome? {
            switch self.safeResolvePath(commonDir) {
            case let .protectedTarget(protectedCommonDir):
                guard let derived = Self.mainRepositoryPath(fromCommonGitDir: protectedCommonDir),
                      !self.isEphemeralWorktreePath(derived)
                else { return CommonGitDirOutcome(path: nil) }
                return CommonGitDirOutcome(path: Self.canonicalOutputPath(derived))
            case .unavailable:
                return CommonGitDirOutcome(path: nil)
            case let .resolved(safeCommonDir, commonMode):
                guard commonMode == S_IFDIR else { return CommonGitDirOutcome(path: nil) }
                if self.gitWorktreeAdminReferencesProtectedPath(gitDir: safeCommonDir) {
                    guard let derived = Self.mainRepositoryPath(fromCommonGitDir: safeCommonDir),
                          !self.isEphemeralWorktreePath(derived)
                    else { return CommonGitDirOutcome(path: nil) }
                    return CommonGitDirOutcome(path: Self.canonicalOutputPath(derived))
                }
                return nil
            }
        }

        private func resolveFromGitWorktreeList(projectPath: String, repoRoot: String) -> String? {
            let ceiling = Self.parentDirectoryPath(repoRoot)
            guard let output = self.gitWorktreeListRunner(projectPath, ceiling) else { return nil }
            let worktrees = output
                .split(separator: "\n")
                .compactMap { line -> String? in
                    guard line.hasPrefix("worktree ") else { return nil }
                    let rawPath = line.dropFirst("worktree ".count)
                    return Self.standardizedAbsolutePath(String(rawPath), homeDirectoryPath: self.homeDirectoryPath)
                }
            guard !worktrees.isEmpty else { return nil }
            return worktrees
                .first { !self.isEphemeralWorktreePath($0) }
                .map(Self.canonicalOutputPath)
        }

        private func findSafeGitEntry(startingAt directory: String) -> GitDirectoryEntry? {
            var current = directory
            while true {
                if self.isPrivacyProtected(current) {
                    return .protectedMetadata
                }
                let gitPath = current == "/" ? "/.git" : "\(current)/.git"
                if self.isPrivacyProtected(gitPath) {
                    return .protectedMetadata
                }
                if let entryMode = self.safeLstatMode(gitPath) {
                    if entryMode == S_IFLNK {
                        switch self.safeResolvePath(gitPath) {
                        case .protectedTarget:
                            return .protectedMetadata
                        case .unavailable:
                            return nil
                        case let .resolved(targetPath, targetMode):
                            if targetMode == S_IFREG {
                                return .regularFile(repoRoot: current, filePath: targetPath)
                            }
                            if targetMode == S_IFDIR {
                                return .directory(repoRoot: current)
                            }
                            return nil
                        }
                    }
                    if entryMode == S_IFREG {
                        return .regularFile(repoRoot: current, filePath: gitPath)
                    }
                    if entryMode == S_IFDIR {
                        return .directory(repoRoot: current)
                    }
                    return nil
                }
                guard let parent = Self.parentDirectoryPath(current) else {
                    return nil
                }
                current = parent
            }
        }

        private func safeResolvePath(_ lexicalPath: String) -> SafePathResolution {
            guard !self.isPrivacyProtected(lexicalPath) else {
                return .protectedTarget(lexicalPath)
            }
            var pending = lexicalPath
            var symlinkExpansions = 0

            while true {
                guard let normalized = Self.lexicalStandardizedPath(pending) else { return .unavailable }
                if self.isPrivacyProtected(normalized) {
                    return .protectedTarget(normalized)
                }
                if normalized == "/" {
                    guard let rootMode = self.safeLstatMode("/") else { return .unavailable }
                    return .resolved(path: "/", mode: rootMode)
                }

                let components = normalized.split(separator: "/").map(String.init)
                var current = ""
                var restarted = false

                for (index, component) in components.enumerated() {
                    let candidate = current.isEmpty ? "/\(component)" : "\(current)/\(component)"
                    if self.isPrivacyProtected(candidate) {
                        return .protectedTarget(candidate)
                    }
                    guard let mode = self.safeLstatMode(candidate) else {
                        return .unavailable
                    }
                    if mode == S_IFLNK {
                        symlinkExpansions += 1
                        guard symlinkExpansions <= Self.maxSymlinkExpansions,
                              let linkTarget = self.safeReadLink(candidate)
                        else { return .unavailable }
                        let base = current.isEmpty ? "/" : current
                        let combinedTarget = linkTarget.hasPrefix("/") ? linkTarget : "\(base)/\(linkTarget)"
                        let remaining = components[(index + 1)...].joined(separator: "/")
                        let expandedRaw = remaining.isEmpty ? combinedTarget : "\(combinedTarget)/\(remaining)"
                        guard let expanded = Self.lexicalStandardizedPath(expandedRaw) else { return .unavailable }
                        if self.isPrivacyProtected(expanded) {
                            return .protectedTarget(expanded)
                        }
                        pending = expanded
                        restarted = true
                        break
                    }
                    if index < components.count - 1 {
                        guard mode == S_IFDIR else { return .unavailable }
                        current = candidate
                    } else {
                        return .resolved(path: candidate, mode: mode)
                    }
                }

                if !restarted {
                    return .unavailable
                }
            }
        }

        private func safeLstatMode(_ path: String) -> mode_t? {
            guard !self.isPrivacyProtected(path) else { return nil }
            self.filesystemProbeObserver?(path)
            var status = stat()
            guard lstat(path, &status) == 0 else { return nil }
            return status.st_mode & S_IFMT
        }

        private func safeReadLink(_ path: String) -> String? {
            guard !self.isPrivacyProtected(path) else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let length = readlink(path, &buffer, buffer.count - 1)
            guard length > 0 else { return nil }
            buffer[length] = 0
            let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
            return String(bytes: bytes, encoding: .utf8)
        }

        private func readBoundedSmallFile(_ path: String) -> String? {
            guard !self.isPrivacyProtected(path) else { return nil }
            self.filesystemProbeObserver?(path)
            guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Self.maxGitPointerBytes) else { return nil }
            return String(bytes: data, encoding: .utf8)
        }

        private func gitDirFromGitFile(_ filePath: String, relativeTo repoRoot: String) -> String? {
            guard let content = self.readBoundedSmallFile(filePath) else { return nil }
            for rawLine in content.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.lowercased().hasPrefix("gitdir:") else { continue }
                let rawTarget = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawTarget.isEmpty else { return nil }
                if rawTarget.hasPrefix("/") {
                    return Self.lexicalStandardizedPath(rawTarget)
                }
                return Self.lexicalStandardizedPath("\(repoRoot)/\(rawTarget)")
            }
            return nil
        }

        private func commonGitDir(forWorktreeGitDir worktreeGitDir: String) -> String? {
            let commonDirFile = "\(worktreeGitDir)/commondir"
            if case let .resolved(resolvedFile, mode) = self.safeResolvePath(commonDirFile),
               mode == S_IFREG,
               let content = self.readBoundedSmallFile(resolvedFile)
            {
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let raw = trimmed.hasPrefix("/") ? trimmed : "\(worktreeGitDir)/\(trimmed)"
                    return Self.lexicalStandardizedPath(raw)
                }
            }
            if let range = worktreeGitDir.range(of: "/worktrees/", options: .backwards) {
                let candidate = String(worktreeGitDir[..<range.lowerBound])
                return candidate.isEmpty ? nil : candidate
            }
            return nil
        }

        private func gitWorktreeAdminReferencesProtectedPath(gitDir: String) -> Bool {
            let worktreesDir = "\(gitDir)/worktrees"
            guard case let .resolved(safeWorktreesDir, mode) = self.safeResolvePath(worktreesDir),
                  mode == S_IFDIR
            else { return false }
            self.filesystemProbeObserver?(safeWorktreesDir)
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: safeWorktreesDir) else {
                return false
            }
            for entry in entries {
                let pointerPath = "\(safeWorktreesDir)/\(entry)/gitdir"
                guard case let .resolved(safePointerPath, pointerMode) = self.safeResolvePath(pointerPath),
                      pointerMode == S_IFREG,
                      let content = self.readBoundedSmallFile(safePointerPath)
                else { continue }
                let target = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !target.isEmpty else { continue }
                let normalized = target.hasPrefix("/")
                    ? Self.lexicalStandardizedPath(target)
                    : Self.lexicalStandardizedPath("\(safeWorktreesDir)/\(entry)/\(target)")
                if let normalized {
                    if self.isPrivacyProtected(normalized) {
                        return true
                    }
                    if case .protectedTarget = self.safeResolvePath(normalized) {
                        return true
                    }
                }
            }
            return false
        }

        private static func mainRepositoryPath(fromWorktreeGitDir gitDir: String) -> String? {
            guard let range = gitDir.range(of: "/.git/worktrees/", options: .backwards) else { return nil }
            let repoPath = String(gitDir[..<range.lowerBound])
            return repoPath.isEmpty ? nil : repoPath
        }

        private static func mainRepositoryPath(fromCommonGitDir commonGitDir: String) -> String? {
            guard commonGitDir.hasSuffix("/.git") else { return nil }
            let repoPath = String(commonGitDir.dropLast("/.git".count))
            return repoPath.isEmpty ? nil : repoPath
        }

        private static func gitWorktreeList(projectPath: String, ceilingDirectory: String?) -> String? {
            let process = Process()
            var environment = TTYCommandRunner.enrichedEnvironment()
            if let ceilingDirectory, !ceilingDirectory.isEmpty {
                environment["GIT_CEILING_DIRECTORIES"] = ceilingDirectory
            }
            process.environment = environment
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", projectPath, "worktree", "list", "--porcelain"]

            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = errorPipe
            let outputCapture = ProcessPipeCapture(pipe: outputPipe)
            let errorCapture = ProcessPipeCapture(pipe: errorPipe)

            let semaphore = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in semaphore.signal() }
            do {
                try process.run()
            } catch {
                return nil
            }
            defer { ProcessExitRelease.afterExit(process) }
            outputCapture.start()
            errorCapture.start()

            if semaphore.wait(timeout: .now() + .seconds(1)) == .timedOut {
                process.terminate()
                outputCapture.stop()
                errorCapture.stop()
                return nil
            }
            let data = outputCapture.finishSynchronously(timeout: 0.1)
            errorCapture.stop()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        }

        private func isPrivacyProtected(_ path: String) -> Bool {
            let candidate = Self.comparisonKey(path)
            return self.protectedRoots.contains { root in
                candidate == root || candidate.hasPrefix(root + "/")
            }
        }

        private static func buildProtectedRoots(homeDirectoryPath: String, environmentHome: String?) -> [String] {
            var homeBases = Set<String>()
            func registerHomeBase(_ raw: String?) {
                guard let raw, !raw.isEmpty,
                      let normalized = Self.lexicalStandardizedPath(raw)
                else { return }
                homeBases.insert(normalized)
                if let resolved = Self.posixRealPath(normalized),
                   let resolvedNormalized = Self.lexicalStandardizedPath(resolved)
                {
                    homeBases.insert(resolvedNormalized)
                }
                let urlResolved = URL(fileURLWithPath: normalized, isDirectory: true)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                    .path
                if let urlNormalized = Self.lexicalStandardizedPath(urlResolved) {
                    homeBases.insert(urlNormalized)
                }
            }
            registerHomeBase(homeDirectoryPath)
            registerHomeBase(environmentHome)

            var roots = Set<String>()
            for base in homeBases {
                for relative in Self.protectedHomeRelativePaths {
                    if let full = Self.lexicalStandardizedPath("\(base)/\(relative)") {
                        roots.insert(Self.comparisonKey(full))
                    }
                }
            }
            for globalRoot in Self.protectedGlobalPaths {
                roots.insert(Self.comparisonKey(globalRoot))
            }
            return roots.sorted()
        }

        private static func posixRealPath(_ path: String) -> String? {
            guard let resolvedPointer = realpath(path, nil) else { return nil }
            defer { free(resolvedPointer) }
            return String(cString: resolvedPointer)
        }

        private static func canonicalOutputPath(_ path: String) -> String {
            #if os(macOS)
            if path.hasPrefix("/private/var/") {
                return String(path.dropFirst("/private".count))
            }
            #endif
            return path
        }

        private static func comparisonKey(_ path: String) -> String {
            #if os(macOS)
            return path.lowercased()
            #else
            return path
            #endif
        }

        private static func parentDirectoryPath(_ path: String) -> String? {
            guard path != "/", path.hasPrefix("/") else { return nil }
            guard let slash = path.lastIndex(of: "/") else { return nil }
            if slash == path.startIndex {
                return "/"
            }
            return String(path[..<slash])
        }

        private func isEphemeralWorktreePath(_ path: String) -> Bool {
            path == self.homeCodexWorktreesPrefix
                || path.hasPrefix(self.homeCodexWorktreesPrefix + "/")
                || path.hasSuffix("/.codex/worktrees")
                || path.contains("/.codex/worktrees/")
                || path == "/private/tmp"
                || path.hasPrefix("/private/tmp/")
        }

        private static func standardizedAbsolutePath(_ path: String, homeDirectoryPath: String) -> String? {
            let expanded: String = if path == "~" {
                homeDirectoryPath
            } else if path.hasPrefix("~/") {
                "\(homeDirectoryPath)/\(path.dropFirst(2))"
            } else {
                path
            }
            return Self.lexicalStandardizedPath(expanded)
        }

        private static func lexicalStandardizedPath(_ raw: String) -> String? {
            guard raw.hasPrefix("/") else { return nil }
            var stack: [Substring] = []
            for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
                if part == "." {
                    continue
                }
                if part == ".." {
                    if !stack.isEmpty {
                        stack.removeLast()
                    }
                    continue
                }
                stack.append(part)
            }
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
    }

    struct CodexRefreshPlan {
        let refreshMs: Int64
        let roots: [URL]
        let rootsFingerprint: [String: Int64]
        let rootsChanged: Bool
        let windowExpanded: Bool
        let needsPricingMetadataMigration: Bool
        let needsProjectMetadataMigration: Bool
        let modelsDevCatalog: ModelsDevCatalog?
        let codexPricingKey: String
        let codexPriorityMetadataKey: String
        let hasPriorityMetadata: Bool
        let priorityTurns: [String: CodexPriorityTurnMetadata]
        let priorityTurnKeys: [String: String]
        let priorityTurnIDsByDay: [String: [String]]
        let inspectedPriorityTurns: Bool
        let priorityValidationPending: Bool
        let priorityTurnsCursor: CodexPriorityTurnsPersistedCursor?
        let priorityMetadataChanged: Bool
        let priorityTurnsChanged: Bool
        let needsTurnIDCacheMigration: Bool
        let changedPriorityTurnIDs: Set<String>
        let requiresAllFilesForCacheWideMigration: Bool
        let cacheWideMigrationPendingPathKeys: Set<String>
        let sourceRowRecoveryPathKeys: Set<String>
        let preserveUnavailableHistoryDuringRecovery: Bool
        let requiresCacheWideFileReprocessing: Bool
        let shouldRefresh: Bool
    }

    final class CodexSessionFileIndex {
        enum Lookup {
            case found(URL)
            case missing(dependencyKey: String)
            case deferred
        }

        private enum InventoryValidation {
            case current
            case changed
            case deferred
        }

        private let files: [URL]
        private let roots: [URL]
        private let checkCancellation: CancellationCheck?
        private let scanBudget: CodexScanBudget?
        private let headParseObserver: (() -> Void)?
        private var discovery: CostUsageCodexSessionDiscovery
        private var knownFilePaths: Set<String> = []
        private var knownDirectoryPaths: Set<String> = []

        init(
            files: [URL],
            roots: [URL],
            cachedSessionFiles: [String: URL] = [:],
            cachedDiscovery: CostUsageCodexSessionDiscovery? = nil,
            scanBudget: CodexScanBudget? = nil,
            headParseObserver: (() -> Void)? = nil,
            checkCancellation: CancellationCheck? = nil)
        {
            self.files = files
            self.roots = roots
            self.checkCancellation = checkCancellation
            self.scanBudget = scanBudget
            self.headParseObserver = headParseObserver
            let rootPaths = roots.map(\.standardizedFileURL.path).sorted()
            if var cachedDiscovery, cachedDiscovery.roots == rootPaths {
                for (sessionId, fileURL) in cachedSessionFiles {
                    cachedDiscovery.filePathBySessionId[sessionId] = fileURL.standardizedFileURL.path
                }
                self.discovery = cachedDiscovery
                self.knownFilePaths = Set(cachedDiscovery.filePaths)
                self.knownDirectoryPaths = Set(cachedDiscovery.directoryPaths)
                if !cachedDiscovery.isComplete {
                    self.enqueueCurrentFiles()
                }
            } else {
                self.discovery = Self.makeFreshDiscovery(
                    roots: roots,
                    files: files,
                    cachedSessionFiles: cachedSessionFiles,
                    retaining: nil)
                self.knownFilePaths = Set(self.discovery.filePaths)
                self.knownDirectoryPaths = Set(self.discovery.directoryPaths)
            }
        }

        var persistedState: CostUsageCodexSessionDiscovery {
            self.discovery
        }

        var hasPendingDiscovery: Bool {
            !self.discovery.isComplete
                && (!self.discovery.pendingSessionIds.isEmpty || self.discovery.headScan != nil)
        }

        func resumePendingDiscovery() throws {
            guard !self.discovery.isComplete else { return }
            guard !self.discovery.pendingSessionIds.isEmpty else {
                // A normal file scan may have resolved the last request through remember().
                self.discovery.headScan = nil
                return
            }
            _ = try self.resumeDiscovery()
        }

        func remember(fileURL: URL, sessionId: String?) {
            guard let sessionId, !sessionId.isEmpty else { return }
            let path = fileURL.standardizedFileURL.path
            self.discovery.filePathBySessionId[sessionId] = path
            self.resolveRequest(sessionId: sessionId)
            self.discovery.fileStamps[path] = Self.fileStamp(fileURL: fileURL)
        }

        private func resolveRequest(sessionId: String) {
            self.discovery.missingSessionIds.removeAll { $0 == sessionId }
            self.discovery.pendingSessionIds.removeAll { $0 == sessionId }
        }

        func lookup(sessionId: String) throws -> Lookup {
            if let cached = self.cachedFileURL(for: sessionId) {
                self.resolveRequest(sessionId: sessionId)
                return .found(cached)
            }

            if self.discovery.isComplete {
                switch try self.validateInventory() {
                case .current:
                    if self.discovery.missingSessionIds.contains(sessionId),
                       let generation = self.discovery.generation
                    {
                        return .missing(dependencyKey: Self.missingDependencyKey(
                            sessionId: sessionId,
                            generation: generation))
                    }
                case .changed:
                    self.discovery = Self.makeFreshDiscovery(
                        roots: self.roots,
                        files: self.files,
                        cachedSessionFiles: self.cachedSessionFiles(),
                        retaining: self.discovery)
                    self.knownFilePaths = Set(self.discovery.filePaths)
                    self.knownDirectoryPaths = Set(self.discovery.directoryPaths)
                case .deferred:
                    return .deferred
                }
            }

            // A tiny budget may have classified this ID while finalizing other requests.
            let alreadyClassified = self.hasScannedInventory && self.discovery.missingSessionIds.contains(sessionId)
            if !alreadyClassified, !self.discovery.pendingSessionIds.contains(sessionId) {
                self.discovery.pendingSessionIds.append(sessionId)
                self.discovery.isComplete = false
            }
            guard try self.resumeDiscovery(requestedSessionId: sessionId) else { return .deferred }
            if let cached = self.cachedFileURL(for: sessionId) {
                self.resolveRequest(sessionId: sessionId)
                return .found(cached)
            }
            return .missing(dependencyKey: Self.missingDependencyKey(
                sessionId: sessionId,
                generation: self.discovery.generation ?? "unknown"))
        }

        private func cachedFileURL(for sessionId: String) -> URL? {
            guard let path = self.discovery.filePathBySessionId[sessionId] else { return nil }
            guard FileManager.default.fileExists(atPath: path) || CostUsageScanner.isArchivedCodexRollout(path) else {
                self.discovery.filePathBySessionId.removeValue(forKey: sessionId)
                return nil
            }
            return URL(fileURLWithPath: path)
        }

        private func cachedSessionFiles() -> [String: URL] {
            self.discovery.filePathBySessionId.reduce(into: [:]) { result, entry in
                guard FileManager.default.fileExists(atPath: entry.value) || CostUsageScanner
                    .isArchivedCodexRollout(entry.value) else { return }
                result[entry.key] = URL(fileURLWithPath: entry.value)
            }
        }

        private var hasScannedInventory: Bool {
            self.discovery.headScan == nil
                && self.discovery.nextFileIndex >= self.discovery.filePaths.count
                && self.discovery.nextDirectoryIndex >= self.discovery.directoryPaths.count
        }

        private func resumeDiscovery(requestedSessionId: String? = nil) throws -> Bool {
            while true {
                try self.checkCancellation?()
                if let requestedSessionId, self.cachedFileURL(for: requestedSessionId) != nil {
                    return true
                }

                if self.discovery.nextFileIndex < self.discovery.filePaths.count {
                    guard try self.scanNextFileHead() else { return false }
                    continue
                }

                if self.discovery.nextDirectoryIndex < self.discovery.directoryPaths.count {
                    guard try self.enumerateNextDirectory() else { return false }
                    continue
                }

                return try self.finishDiscovery()
            }
        }

        private func scanNextFileHead() throws -> Bool {
            let path = self.discovery.filePaths[self.discovery.nextFileIndex]
            let fileURL = URL(fileURLWithPath: path)
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
            guard metadata.fileId != nil else {
                if let scanBudget = self.scanBudget {
                    switch scanBudget.admit(workBytes: 1) {
                    case let .allow(allowance):
                        scanBudget.complete(admittedWorkBytes: allowance, actualWorkBytes: allowance)
                    case .deferBudget:
                        return false
                    }
                }
                self.advancePastHead(path: path, stamp: nil)
                return true
            }

            var head = self.discovery.headScan
            if head?.path != path {
                head = CostUsageCodexSessionDiscovery.HeadScan(path: path, offset: 0, resumeState: nil)
            }
            let startOffset = head?.resumeState?.offset ?? head?.offset ?? 0
            let remainingBytes = max(0, metadata.size - startOffset)
            let admittedBytes: Int64
            if let scanBudget = self.scanBudget {
                switch scanBudget.admit(workBytes: max(1, remainingBytes)) {
                case let .allow(allowance): admittedBytes = allowance
                case .deferBudget: return false
                }
            } else {
                admittedBytes = remainingBytes
            }

            self.headParseObserver?()
            let result = try CostUsageScanner.scanCodexSessionIdentifier(
                fileURL: fileURL,
                offset: head?.offset ?? 0,
                maxBytesToRead: admittedBytes,
                resumeState: head?.resumeState,
                checkCancellation: self.checkCancellation)
            self.scanBudget?.complete(
                admittedWorkBytes: admittedBytes,
                actualWorkBytes: max(1, result.bytesRead))

            if let sessionId = result.sessionId, !sessionId.isEmpty {
                self.discovery.filePathBySessionId[sessionId] = path
                self.discovery.missingSessionIds.removeAll { $0 == sessionId }
                self.advancePastHead(path: path, stamp: Self.fileStamp(metadata: metadata))
                return true
            }
            if result.isComplete {
                self.advancePastHead(path: path, stamp: Self.fileStamp(metadata: metadata))
                return true
            }

            self.discovery.headScan = CostUsageCodexSessionDiscovery.HeadScan(
                path: path,
                offset: result.committedOffset,
                resumeState: result.resumeState)
            return false
        }

        private func advancePastHead(
            path: String,
            stamp: CostUsageCodexSessionDiscovery.FileStamp?)
        {
            if let stamp {
                self.discovery.fileStamps[path] = stamp
            } else {
                self.discovery.fileStamps.removeValue(forKey: path)
                self.discovery.filePathBySessionId = self.discovery.filePathBySessionId.filter { $0.value != path }
            }
            self.discovery.headScan = nil
            self.discovery.nextFileIndex += 1
        }

        private func enumerateNextDirectory() throws -> Bool {
            let admittedWork: Int64
            if let scanBudget = self.scanBudget {
                switch scanBudget.admit(workBytes: 1) {
                case let .allow(allowance): admittedWork = allowance
                case .deferBudget: return false
                }
            } else {
                admittedWork = 1
            }
            defer {
                self.scanBudget?.complete(admittedWorkBytes: admittedWork, actualWorkBytes: admittedWork)
            }

            try self.checkCancellation?()
            let path = self.discovery.directoryPaths[self.discovery.nextDirectoryIndex]
            let directoryURL = URL(fileURLWithPath: path, isDirectory: true)
            let items = (try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
            var jsonlFileCount = 0
            for item in items {
                try self.checkCancellation?()
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isDirectory == true {
                    self.enqueueDirectory(item)
                } else if item.pathExtension.lowercased() == "jsonl" {
                    jsonlFileCount += 1
                    self.enqueueFile(item)
                }
            }
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: directoryURL)
            self.discovery.directoryStamps[path] = .init(
                mtimeUnixMs: metadata.mtimeUnixMs,
                jsonlFileCount: jsonlFileCount)
            self.discovery.nextDirectoryIndex += 1
            return !self.scanBudgetExhausted()
        }

        private func enqueueCurrentFiles() {
            for fileURL in self.files {
                self.enqueueFile(fileURL)
            }
        }

        private func enqueueFile(_ fileURL: URL) {
            let path = fileURL.standardizedFileURL.path
            guard self.knownFilePaths.insert(path).inserted else { return }
            self.discovery.filePaths.append(path)
        }

        private func enqueueDirectory(_ directoryURL: URL) {
            let path = directoryURL.standardizedFileURL.path
            guard self.knownDirectoryPaths.insert(path).inserted else { return }
            self.discovery.directoryPaths.append(path)
        }

        private func finishDiscovery() throws -> Bool {
            var processedCount = 0
            defer { self.discovery.pendingSessionIds.removeFirst(processedCount) }
            for sessionId in self.discovery.pendingSessionIds {
                try self.checkCancellation?()
                if let scanBudget = self.scanBudget {
                    switch scanBudget.admit(workBytes: 1) {
                    case let .allow(allowance):
                        scanBudget.complete(admittedWorkBytes: allowance, actualWorkBytes: allowance)
                    case .deferBudget:
                        return false
                    }
                }
                // Cached mappings can outlive files already passed by the discovery cursor.
                if self.cachedFileURL(for: sessionId) == nil,
                   !self.discovery.missingSessionIds.contains(sessionId)
                {
                    self.discovery.missingSessionIds.append(sessionId)
                }
                processedCount += 1
            }
            let generation = Self.discoveryGeneration(
                roots: self.discovery.roots,
                directoryStamps: self.discovery.directoryStamps)
            self.discovery.generation = generation
            self.discovery.missingSessionIds.sort()
            self.discovery.directoryPaths = self.discovery.directoryStamps.keys.sorted()
            self.discovery.nextDirectoryIndex = self.discovery.directoryPaths.count
            self.discovery.validationDirectoryIndex = 0
            self.discovery.isComplete = true
            return true
        }

        private func validateInventory() throws -> InventoryValidation {
            while self.discovery.validationDirectoryIndex < self.discovery.directoryPaths.count {
                let admittedWork: Int64
                if let scanBudget = self.scanBudget {
                    switch scanBudget.admit(workBytes: 1) {
                    case let .allow(allowance): admittedWork = allowance
                    case .deferBudget: return .deferred
                    }
                } else {
                    admittedWork = 1
                }

                try self.checkCancellation?()
                let path = self.discovery.directoryPaths[self.discovery.validationDirectoryIndex]
                let currentMtime = Self.directoryModificationTime(atPath: path)
                self.scanBudget?.complete(admittedWorkBytes: admittedWork, actualWorkBytes: admittedWork)
                guard currentMtime == self.discovery.directoryStamps[path]?.mtimeUnixMs else {
                    self.discovery.validationDirectoryIndex = 0
                    return .changed
                }
                self.discovery.validationDirectoryIndex += 1
                if self.scanBudgetExhausted() {
                    return .deferred
                }
            }
            self.discovery.validationDirectoryIndex = 0
            return .current
        }

        private func scanBudgetExhausted() -> Bool {
            guard let scanBudget = self.scanBudget else { return false }
            switch scanBudget.admit(workBytes: 1) {
            case let .allow(allowance):
                scanBudget.release(workBytes: allowance)
                return false
            case .deferBudget:
                return true
            }
        }

        private static func makeFreshDiscovery(
            roots: [URL],
            files: [URL],
            cachedSessionFiles: [String: URL],
            retaining previous: CostUsageCodexSessionDiscovery?) -> CostUsageCodexSessionDiscovery
        {
            let rootPaths = roots.map(\.standardizedFileURL.path).sorted()
            var retainedStamps: [String: CostUsageCodexSessionDiscovery.FileStamp] = [:]
            if let previous {
                for (path, stamp) in previous.fileStamps {
                    let current = Self.fileStamp(fileURL: URL(fileURLWithPath: path))
                    if current == stamp {
                        retainedStamps[path] = stamp
                    }
                }
            }
            for fileURL in cachedSessionFiles.values {
                let path = fileURL.standardizedFileURL.path
                if let stamp = Self.fileStamp(fileURL: fileURL) {
                    retainedStamps[path] = stamp
                }
            }

            let retainedPaths = retainedStamps.keys.sorted()
            var sessionFiles = previous?.filePathBySessionId.filter {
                retainedStamps[$0.value] != nil
            } ?? [:]
            for (sessionId, fileURL) in cachedSessionFiles {
                sessionFiles[sessionId] = fileURL.standardizedFileURL.path
            }
            var filePaths = retainedPaths
            var knownPaths = Set(filePaths)
            for fileURL in files {
                let path = fileURL.standardizedFileURL.path
                if knownPaths.insert(path).inserted {
                    filePaths.append(path)
                }
            }
            return CostUsageCodexSessionDiscovery(
                roots: rootPaths,
                generation: nil,
                directoryStamps: [:],
                directoryPaths: rootPaths,
                nextDirectoryIndex: 0,
                filePaths: filePaths,
                nextFileIndex: retainedPaths.count,
                fileStamps: retainedStamps,
                headScan: nil,
                filePathBySessionId: sessionFiles,
                missingSessionIds: [],
                pendingSessionIds: [],
                validationDirectoryIndex: 0,
                isComplete: false)
        }

        private static func directoryModificationTime(atPath path: String) -> Int64? {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: url)
            guard metadata.fileId != nil else { return nil }
            return metadata.mtimeUnixMs
        }

        private static func fileStamp(
            fileURL: URL) -> CostUsageCodexSessionDiscovery.FileStamp?
        {
            self.fileStamp(metadata: CostUsageScanner.codexFileMetadata(fileURL: fileURL))
        }

        private static func fileStamp(
            metadata: CodexFileMetadata) -> CostUsageCodexSessionDiscovery.FileStamp?
        {
            guard metadata.fileId != nil else { return nil }
            return .init(mtimeUnixMs: metadata.mtimeUnixMs, size: metadata.size, fileId: metadata.fileId)
        }

        private static func discoveryGeneration(
            roots: [String],
            directoryStamps: [String: CostUsageCodexSessionDiscovery.DirectoryStamp]) -> String
        {
            let directories = directoryStamps.map { path, stamp in
                "\(path)|\(stamp.mtimeUnixMs)|\(stamp.jsonlFileCount)"
            }.sorted()
            return CostUsageScanner.sha256Hex(Data((roots + directories).joined(separator: "\n").utf8))
        }

        private static func missingDependencyKey(sessionId: String, generation: String) -> String {
            "missing|\(sessionId)|discovery|\(generation)"
        }
    }

    private struct CodexSessionIdentifierScanResult {
        let sessionId: String?
        let bytesRead: Int64
        let committedOffset: Int64
        let resumeState: CostUsageJsonl.ResumeState?
        let isComplete: Bool
    }

    private static func scanCodexSessionIdentifier(
        fileURL: URL,
        offset: Int64,
        maxBytesToRead: Int64,
        resumeState: CostUsageJsonl.ResumeState?,
        checkCancellation: CancellationCheck?) throws -> CodexSessionIdentifierScanResult
    {
        var sessionId: String?
        let scanStart = resumeState?.offset ?? max(0, offset)
        let progress = try CostUsageJsonl.scanBounded(
            fileURL: fileURL,
            offset: offset,
            maxLineBytes: Self.codexSessionMetadataMaxLineBytes,
            prefixBytes: Self.codexSessionMetadataMaxLineBytes,
            maxBytesToRead: maxBytesToRead,
            resumeState: resumeState,
            shouldStop: { _ in sessionId != nil },
            checkCancellation: checkCancellation,
            onLine: { line in
                guard !line.wasTruncated else { return }
                if case let .sessionMeta(metadata) = Self.parseCodexFastLine(line.bytes) {
                    sessionId = metadata.sessionId
                }
            })
        let size = Self.codexFileMetadata(fileURL: fileURL).size
        return CodexSessionIdentifierScanResult(
            sessionId: sessionId,
            bytesRead: max(0, progress.readOffset - scanStart),
            committedOffset: progress.committedOffset,
            resumeState: progress.resumeState,
            isComplete: sessionId != nil || progress.readOffset >= size)
    }

    final class CodexInheritedTotalsResolver {
        private struct SnapshotResolution {
            let dependencyKey: String?
            let indexedEvents: [CostUsageCodexTokenSnapshot]?
            let checkpoints: [CostUsageCodexTokenCheckpoint]
            let indexedTimestampsMonotonic: Bool
            let isComplete: Bool
            let isFork: Bool
            let forkOrigin: CodexForkAccountingState?
            let forkOriginDependencyKey: String?

            init(
                dependencyKey: String?,
                indexedEvents: [CostUsageCodexTokenSnapshot]? = nil,
                checkpoints: [CostUsageCodexTokenCheckpoint] = [],
                indexedTimestampsMonotonic: Bool = false,
                isComplete: Bool,
                isFork: Bool = false,
                forkOrigin: CodexForkAccountingState? = nil,
                forkOriginDependencyKey: String? = nil)
            {
                self.dependencyKey = dependencyKey
                self.indexedEvents = indexedEvents
                self.checkpoints = checkpoints
                self.indexedTimestampsMonotonic = indexedTimestampsMonotonic
                self.isComplete = isComplete
                self.isFork = isFork
                self.forkOrigin = forkOrigin
                self.forkOriginDependencyKey = forkOriginDependencyKey
            }

            var lastTimestamp: String? {
                self.indexedEvents?.last?.timestamp
            }

            var hasSnapshotSource: Bool {
                self.indexedEvents != nil
            }
        }

        private let fileIndex: CodexSessionFileIndex
        private let checkCancellation: CancellationCheck?
        private let scanBudget: CodexScanBudget?
        private var cachedFiles: [String: CostUsageFileUsage]
        private var snapshotResolutions: [String: SnapshotResolution] = [:]
        private var resolvedDependencyKeys: [String: String] = [:]
        private var pendingParentFiles: [String: URL] = [:]
        private var resolvingSessionIDs: Set<String> = []

        init(
            fileIndex: CodexSessionFileIndex,
            checkCancellation: CancellationCheck?,
            scanBudget: CodexScanBudget? = nil,
            cachedFiles: [String: CostUsageFileUsage] = [:])
        {
            self.fileIndex = fileIndex
            self.checkCancellation = checkCancellation
            self.scanBudget = scanBudget
            self.cachedFiles = cachedFiles
        }

        func updateCachedUsage(fileURL: URL, usage: CostUsageFileUsage?) {
            let path = fileURL.path
            let standardizedPath = fileURL.standardizedFileURL.path
            let previousSessionId = self.cachedFiles[path]?.sessionId
                ?? self.cachedFiles[standardizedPath]?.sessionId
            if let usage {
                self.cachedFiles[path] = usage
                self.cachedFiles[standardizedPath] = usage
            } else {
                self.cachedFiles.removeValue(forKey: path)
                self.cachedFiles.removeValue(forKey: standardizedPath)
            }
            for sessionId in Set([previousSessionId, usage?.sessionId].compactMap(\.self)) {
                self.snapshotResolutions.removeValue(forKey: sessionId)
                self.resolvedDependencyKeys.removeValue(forKey: sessionId)
            }
        }

        func inheritedTotals(for sessionId: String, atOrBefore cutoffTimestamp: String) throws -> CodexForkBaseline {
            guard self.resolvingSessionIDs.count < 64,
                  self.resolvingSessionIDs.insert(sessionId).inserted else { return .unresolved }
            defer { self.resolvingSessionIDs.remove(sessionId) }
            guard !cutoffTimestamp.isEmpty else {
                CostUsageScanner.log.warning(
                    "Codex cost usage fork timestamp missing; treating parent baseline as unresolved",
                    metadata: ["sessionId": sessionId])
                return .unresolved
            }
            let cutoffDate = CostUsageScanner.dateFromTimestamp(cutoffTimestamp)
            if cutoffDate == nil {
                CostUsageScanner.log.warning(
                    "Codex cost usage could not parse fork timestamp; falling back to lexical comparison",
                    metadata: ["sessionId": sessionId, "timestamp": cutoffTimestamp])
            }
            let resolution = try self.snapshotResolution(for: sessionId)
            let dependencyKey = resolution.dependencyKey.map {
                $0 + (resolution.forkOriginDependencyKey.map { "|inherited|" + $0 } ?? "")
            }
            guard resolution.hasSnapshotSource else {
                self.resolvedDependencyKeys[sessionId] = dependencyKey
                    .flatMap { CostUsageScanner.codexDependencyIsMissing($0) ? $0 : nil }
                return .unresolved
            }
            if !resolution.isComplete {
                guard let lastTimestamp = resolution.lastTimestamp else { return .unresolved }
                let lastDate = CostUsageScanner.dateFromTimestamp(lastTimestamp)
                let coversCutoff: Bool = if let lastDate, let cutoffDate {
                    lastDate >= cutoffDate
                } else {
                    lastTimestamp >= cutoffTimestamp
                }
                guard coversCutoff else { return .unresolved }
            }
            let inherited = self.inheritedTotals(
                from: resolution,
                cutoffTimestamp: cutoffTimestamp,
                cutoffDate: cutoffDate)
            if inherited == nil, resolution.isFork, resolution.forkOrigin == nil { return .unresolved }
            self.resolvedDependencyKeys[sessionId] = dependencyKey
            return .resolved(inherited)
        }

        private func inheritedTotals(
            from resolution: SnapshotResolution,
            cutoffTimestamp: String,
            cutoffDate: Date?) -> CostUsageCodexTotals?
        {
            func isAtOrBefore(_ timestamp: String, date: Date? = nil) -> Bool {
                if let date = date ?? CostUsageScanner.dateFromTimestamp(timestamp), let cutoffDate {
                    return date <= cutoffDate
                }
                return timestamp <= cutoffTimestamp
            }

            if let events = resolution.indexedEvents {
                var selectedCheckpoint: CostUsageCodexTokenCheckpoint?
                let checkpointsAreSearchable = resolution.checkpoints.enumerated().allSatisfy { index, checkpoint in
                    checkpoint.eventIndex >= 0
                        && checkpoint.eventIndex < events.count
                        && checkpoint.timestamp == events[checkpoint.eventIndex].timestamp
                        && (index == 0
                            || resolution.checkpoints[index - 1].eventIndex < checkpoint.eventIndex)
                }
                let checkpoints = checkpointsAreSearchable ? resolution.checkpoints : []
                if resolution.indexedTimestampsMonotonic {
                    var lowerBound = 0
                    var upperBound = checkpoints.count
                    while lowerBound < upperBound {
                        let middle = lowerBound + (upperBound - lowerBound) / 2
                        if isAtOrBefore(checkpoints[middle].timestamp) {
                            lowerBound = middle + 1
                        } else {
                            upperBound = middle
                        }
                    }
                    if lowerBound > 0 {
                        selectedCheckpoint = checkpoints[lowerBound - 1]
                    }
                } else {
                    for checkpoint in checkpoints where isAtOrBefore(checkpoint.timestamp) {
                        selectedCheckpoint = checkpoint
                    }
                }

                var accumulator = CodexSnapshotAccumulator(state: selectedCheckpoint?.state)
                var inherited = selectedCheckpoint?.state.countedTotals
                let startIndex = min(events.count, (selectedCheckpoint?.eventIndex ?? -1) + 1)
                for event in events[startIndex...] {
                    let eventIsAtOrBefore = isAtOrBefore(event.timestamp)
                    if resolution.indexedTimestampsMonotonic, !eventIsAtOrBefore {
                        break
                    }
                    let counted = accumulator.apply(last: event.last, total: event.total)
                    if eventIsAtOrBefore {
                        inherited = counted
                    }
                }
                return inherited ?? resolution.forkOrigin?.inheritedTotals
            }
            return nil
        }

        func currentDependencyKey(for sessionId: String, ancestors: Set<String> = []) throws -> String? {
            guard ancestors.count < 64, !ancestors.contains(sessionId) else { return nil }
            switch try self.fileIndex.lookup(sessionId: sessionId) {
            case let .found(fileURL):
                let key = self.dependencyKey(for: sessionId, fileURL: fileURL)
                let usage = self.cachedFiles[fileURL.path] ?? self.cachedFiles[fileURL.standardizedFileURL.path]
                let missingParentID = usage.flatMap {
                    CostUsageScanner.isUnresolvedMissingParentFork($0) ? $0.forkedFromId : nil
                }
                let parentID = usage?.codexForkAccountingState?.metadata.forkedFromId ?? missingParentID
                    ?? self.snapshotResolutions[sessionId]?.forkOrigin?.metadata.forkedFromId
                guard let parentID else { return key }
                guard let inheritedKey = try self.currentDependencyKey(
                    for: parentID, ancestors: ancestors.union([sessionId])) else { return nil }
                return key + "|inherited|" + inheritedKey
            case let .missing(dependencyKey):
                return dependencyKey
            case .deferred:
                return nil
            }
        }

        func dependencyKeyUsed(for sessionId: String) -> String? {
            self.resolvedDependencyKeys[sessionId]
        }

        func takePendingParentFiles() -> [URL] {
            let files = self.pendingParentFiles.values.sorted(by: { $0.path < $1.path })
            self.pendingParentFiles.removeAll(keepingCapacity: true)
            return files
        }

        private func dependencyKey(for sessionId: String, fileURL: URL) -> String {
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
            return [
                "file",
                sessionId,
                fileURL.standardizedFileURL.path,
                metadata.fileId ?? "unknown",
                String(metadata.mtimeUnixMs),
                String(metadata.size),
            ].joined(separator: "|")
        }

        private func snapshotResolution(for sessionId: String) throws -> SnapshotResolution {
            try self.checkCancellation?()
            let lookup = try self.fileIndex.lookup(sessionId: sessionId)
            let fileURL: URL
            switch lookup {
            case let .found(foundURL):
                fileURL = foundURL
            case let .missing(dependencyKey):
                CostUsageScanner.log.warning(
                    "Codex cost usage parent session file not found",
                    metadata: ["sessionId": sessionId])
                let resolution = SnapshotResolution(
                    dependencyKey: dependencyKey,
                    isComplete: false)
                self.snapshotResolutions[sessionId] = resolution
                return resolution
            case .deferred:
                let resolution = SnapshotResolution(
                    dependencyKey: nil,
                    isComplete: false)
                self.snapshotResolutions[sessionId] = resolution
                return resolution
            }

            if let cached = self.snapshotResolutions[sessionId],
               cached.dependencyKey == self.dependencyKey(for: sessionId, fileURL: fileURL)
            {
                if let parentID = cached.forkOrigin?.metadata.forkedFromId {
                    if try cached.forkOriginDependencyKey == self.currentDependencyKey(for: parentID) {
                        return cached
                    }
                } else {
                    return cached
                }
            }
            let parentMetadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
            if let cachedResolution = try self.cachedSnapshotResolution(
                for: sessionId,
                fileURL: fileURL,
                metadata: parentMetadata)
            {
                if self.scanBudget != nil, !cachedResolution.isComplete {
                    self.pendingParentFiles[fileURL.standardizedFileURL.path] = fileURL
                }
                self.snapshotResolutions[sessionId] = cachedResolution
                return cachedResolution
            }
            if self.scanBudget != nil {
                // A parent discovered while parsing a child must use the same persistent,
                // resumable scan path as ordinary files. Queue it for this refresh instead of
                // opening it here and bypassing the byte or wall-clock budget.
                self.pendingParentFiles[fileURL.standardizedFileURL.path] = fileURL
                let resolution = SnapshotResolution(
                    dependencyKey: self.dependencyKey(for: sessionId, fileURL: fileURL),
                    isComplete: false)
                self.snapshotResolutions[sessionId] = resolution
                return resolution
            }

            // Direct resolver construction without a scan budget is retained for focused parser
            // tests and explicit unbounded callers. Production refreshes always install a budget.
            for _ in 0..<2 {
                let dependencyKeyBeforeParse = self.dependencyKey(for: sessionId, fileURL: fileURL)
                let parsed = try CostUsageScanner.parseCodexFileCancellable(
                    fileURL: fileURL,
                    range: .init(since: Date(), until: Date()),
                    inheritedTotalsResolver: { try self.inheritedTotals(for: $0, atOrBefore: $1) },
                    checkCancellation: self.checkCancellation)
                let dependencyKeyAfterParse = self.dependencyKey(for: sessionId, fileURL: fileURL)
                guard dependencyKeyBeforeParse == dependencyKeyAfterParse else { continue }

                guard let parsedSessionId = parsed.sessionId else {
                    CostUsageScanner.log.warning(
                        "Codex cost usage parent session missing session metadata",
                        metadata: ["sessionId": sessionId, "path": fileURL.path])
                    let resolution = SnapshotResolution(
                        dependencyKey: dependencyKeyAfterParse,
                        isComplete: false)
                    self.snapshotResolutions[sessionId] = resolution
                    self.scanBudget?.consume(workBytes: parentMetadata.size)
                    return resolution
                }
                if parsedSessionId != sessionId {
                    CostUsageScanner.log.warning(
                        "Codex cost usage parent session resolved to mismatched session id",
                        metadata: [
                            "requestedSessionId": sessionId,
                            "resolvedSessionId": parsedSessionId,
                            "path": fileURL.path,
                        ])
                    let resolution = SnapshotResolution(
                        dependencyKey: dependencyKeyAfterParse,
                        isComplete: false)
                    self.snapshotResolutions[sessionId] = resolution
                    self.scanBudget?.consume(workBytes: parentMetadata.size)
                    return resolution
                }
                let resolution = SnapshotResolution(
                    dependencyKey: dependencyKeyAfterParse,
                    indexedEvents: parsed.tokenSnapshots,
                    isComplete: parsed.parsedBytes >= parentMetadata.size
                        && parsed.bufferedUnresolvedForkLines == nil,
                    isFork: parsed.forkedFromId != nil,
                    forkOrigin: parsed.forkAccountingState,
                    forkOriginDependencyKey: parsed.forkAccountingState != nil
                        ? parsed.forkedFromId.flatMap { self.dependencyKeyUsed(for: $0) } : nil)
                self.snapshotResolutions[sessionId] = resolution
                self.scanBudget?.consume(workBytes: parentMetadata.size)
                return resolution
            }

            CostUsageScanner.log.warning(
                "Codex cost usage parent session changed while reading; deferring inherited baseline",
                metadata: ["sessionId": sessionId, "path": fileURL.path])
            let resolution = SnapshotResolution(dependencyKey: nil, isComplete: false)
            self.snapshotResolutions[sessionId] = resolution
            return resolution
        }

        private func cachedSnapshotResolution(
            for sessionId: String,
            fileURL: URL,
            metadata: CodexFileMetadata) throws -> SnapshotResolution?
        {
            let standardizedPath = fileURL.standardizedFileURL.path
            let cachedUsage = self.cachedFiles[fileURL.path] ?? self.cachedFiles[standardizedPath]
            guard let usage = cachedUsage,
                  usage.hasCurrentCodexParser,
                  usage.sessionId == sessionId,
                  usage.codexArchived == true || usage.codexScanFileId == nil || usage.codexScanFileId == metadata
                      .fileId,
                      let cachedSnapshots = usage.codexTokenSnapshots
            else { return nil }

            let metadataMatches = usage.mtimeUnixMs == metadata.mtimeUnixMs
                && usage.size == metadata.size
            let appendSafePrefixMatches = usage.codexScanFileId == metadata.fileId
                && usage.size <= metadata.size
                && usage.codexTokenIndexAnchor.map {
                    CostUsageScanner.codexTokenIndexAnchorMatches(
                        $0,
                        fileURL: fileURL,
                        metadata: metadata)
                } == true
            guard usage.codexArchived == true || metadataMatches || appendSafePrefixMatches else { return nil }
            let missingParent = CostUsageScanner.isUnresolvedMissingParentFork(usage)
            if usage.codexArchived != true,
               let parentID = usage.codexForkAccountingState?.metadata.forkedFromId
               ?? (missingParent ? usage.forkedFromId : nil),
               try usage.forkBaselineDependencyKey != self.currentDependencyKey(for: parentID)
            {
                return nil
            }

            let indexedBytes = usage.codexTokenIndexAnchor?.indexedBytes ?? usage.parsedBytes ?? usage.size
            let coversCurrentFile = usage.codexScanComplete != false
                && indexedBytes >= metadata.size
            return SnapshotResolution(
                dependencyKey: self.dependencyKey(for: sessionId, fileURL: fileURL),
                indexedEvents: missingParent ? nil : cachedSnapshots,
                checkpoints: usage.codexTokenCheckpoints ?? [],
                indexedTimestampsMonotonic: usage.codexTokenTimestampsMonotonic == true,
                isComplete: coversCurrentFile && !usage.hasBufferedCodexForkRetryLines,
                isFork: usage.forkedFromId != nil,
                forkOrigin: usage.codexForkAccountingState,
                forkOriginDependencyKey: usage.codexForkAccountingState != nil || (coversCurrentFile && missingParent)
                    ? usage.forkBaselineDependencyKey : nil)
        }
    }

    struct ClaudeParseResult {
        let rows: [ClaudeUsageRow]
        let parsedBytes: Int64
    }

    enum ClaudePathRole: String, Codable, Equatable {
        case parent
        case subagent
    }

    struct ClaudeUsageRow: Codable, Equatable {
        let dayKey: String
        let model: String
        let sessionId: String?
        let messageId: String?
        let requestId: String?
        let timestampUnixMs: Int64?
        let isSidechain: Bool
        let pathRole: ClaudePathRole
        let input: Int
        let cacheRead: Int
        let cacheCreate: Int
        let cacheCreate1h: Int?
        let output: Int
        let costNanos: Int
        let costPriced: Bool?
        var isIncomplete: Bool?
        var isVertexAI: Bool?
    }

    static func loadDailyReport(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date = Date(),
        options: Options = Options()) -> CostUsageDailyReport
    {
        (
            try? self.loadDailyReportCancellable(
                provider: provider,
                since: since,
                until: until,
                now: now,
                options: options,
                checkCancellation: nil)) ?? CostUsageDailyReport(data: [], summary: nil)
    }

    static func loadDailyReportCancellable(
        provider: UsageProvider,
        since: Date,
        until: Date,
        now: Date = Date(),
        options: Options = Options(),
        checkCancellation: CancellationCheck?) throws -> CostUsageDailyReport
    {
        let range = CostUsageDayRange(since: since, until: until, calendar: options.calendar)
        let emptyReport = CostUsageDailyReport(data: [], summary: nil)
        try checkCancellation?()

        // Provider-specific by design: Codex JSONL and Claude/Vertex transcripts have distinct parsers and caches.
        switch provider {
        case .codex:
            return try self.loadCodexDaily(
                range: range,
                now: now,
                options: options,
                checkCancellation: checkCancellation)
        case .claude:
            return try self.loadClaudeDaily(
                provider: .claude,
                range: range,
                now: now,
                options: options,
                checkCancellation: checkCancellation)
        case .vertexai:
            var filtered = options
            if filtered.claudeLogProviderFilter == .all {
                filtered.claudeLogProviderFilter = .vertexAIOnly
            }
            return try self.loadClaudeDaily(
                provider: .vertexai,
                range: range,
                now: now,
                options: filtered,
                checkCancellation: checkCancellation)
        default:
            return emptyReport
        }
    }

    // MARK: - Day keys

    struct CostUsageDayRange {
        let sinceKey: String
        let untilKey: String
        private(set) var scanSinceKey: String
        private(set) var scanUntilKey: String
        let calendar: Calendar

        init(since: Date, until: Date, calendar: Calendar = .current) {
            let calendar = Self.localGregorianCalendar(matching: calendar)
            self.calendar = calendar
            self.sinceKey = Self.dayKey(from: since, calendar: calendar)
            self.untilKey = Self.dayKey(from: until, calendar: calendar)
            let scanSince = calendar.date(byAdding: .day, value: -1, to: since) ?? since
            let scanUntil = calendar.date(byAdding: .day, value: 1, to: until) ?? until
            self.scanSinceKey = Self.dayKey(from: scanSince, calendar: calendar)
            self.scanUntilKey = Self.dayKey(from: scanUntil, calendar: calendar)
        }

        static func localGregorianCalendar(matching calendar: Calendar = .current) -> Calendar {
            CostUsageLocalDay.gregorianCalendar(matching: calendar)
        }

        func retainingScanWindow(since scanSinceKey: String, until scanUntilKey: String) -> Self {
            var retained = self
            retained.scanSinceKey = min(self.scanSinceKey, scanSinceKey)
            retained.scanUntilKey = max(self.scanUntilKey, scanUntilKey)
            return retained
        }

        static func dayKey(from date: Date, calendar: Calendar = .current) -> String {
            CostUsageLocalDay.key(from: date, calendar: calendar)
        }

        static func isInRange(dayKey: String, since: String, until: String) -> Bool {
            dayKey >= since && dayKey <= until
        }
    }

    // MARK: - Codex

    private static func defaultCodexSessionsRoot(options: Options) -> URL {
        // Provider-specific by design: Codex session discovery honors CODEX_HOME before ~/.codex.
        if let override = options.codexSessionsRoot {
            return override
        }
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let env, !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true).appendingPathComponent("sessions", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    static func codexSessionsRoots(options: Options) -> [URL] {
        let root = self.defaultCodexSessionsRoot(options: options)
        if let archived = self.codexArchivedSessionsRoot(sessionsRoot: root) {
            return [root, archived]
        }
        return [root]
    }

    private static func codexArchivedSessionsRoot(sessionsRoot: URL) -> URL? {
        guard sessionsRoot.lastPathComponent == "sessions" else { return nil }
        return sessionsRoot
            .deletingLastPathComponent()
            .appendingPathComponent("archived_sessions", isDirectory: true)
    }

    static func listCodexSessionFiles(
        root: URL,
        scanSinceKey: String,
        scanUntilKey: String,
        includeRecursive: Bool,
        calendar: Calendar = .current,
        workRecorder: CodexScanWorkRecorder? = nil) -> [URL]
    {
        workRecorder?.recordCodexListingRootStandardization()
        let root = root.standardizedFileURL
        let partitioned = self.listCodexSessionFilesByDatePartition(
            root: root,
            scanSinceKey: scanSinceKey,
            scanUntilKey: scanUntilKey,
            calendar: calendar).files
        let flat = self.listCodexSessionFilesFlat(root: root, scanSinceKey: scanSinceKey, scanUntilKey: scanUntilKey)
        let recursive = includeRecursive ? self.listCodexLegacySessionFilesRecursive(root: root) : []
        var seen: Set<String> = []
        return (partitioned + flat + recursive).filter {
            seen.insert(Self.codexPathKey(standardizedPath: $0.path)).inserted
        }
    }

    static func isArchivedCodexRollout(_ path: String) -> Bool {
        guard path.lowercased().hasSuffix(".jsonl"), !FileManager.default.fileExists(atPath: path) else {
            return false
        }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path + ".zst", isDirectory: &directory) && !directory.boolValue
    }

    private static func cachedCodexSessionFiles(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        roots: [URL],
        excludingPaths: Set<String>) -> [URL]
    {
        cache.files.compactMap { path, usage in
            guard !excludingPaths.contains(path),
                  !excludingPaths.contains(Self.codexPathKey(URL(fileURLWithPath: path, isDirectory: false)))
            else { return nil }
            let hasRelevantDay = usage.days.keys.contains {
                CostUsageDayRange.isInRange(dayKey: $0, since: range.scanSinceKey, until: range.scanUntilKey)
            }
            guard hasRelevantDay || usage.hasBufferedCodexForkRetryLines || usage.hasPendingCodexScanWork
            else { return nil }
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            let fileURL = URL(fileURLWithPath: path)
            guard Self.isWithinCodexRoots(fileURL: fileURL, roots: roots) else { return nil }
            return fileURL
        }
    }

    private static func cachedCodexSessionIndex(
        cache: CostUsageCache,
        roots: [URL],
        knownExistingPaths: Set<String>,
        archivedOnly: Bool) -> [String: URL]
    {
        var out: [String: URL] = [:]
        for (path, usage) in cache.files {
            guard !archivedOnly || usage.codexArchived == true else { continue }
            guard let sessionId = usage.sessionId, !sessionId.isEmpty else { continue }
            if knownExistingPaths.contains(Self.codexPathKey(URL(fileURLWithPath: path))) {
                out[sessionId] = URL(fileURLWithPath: path)
                continue
            }
            guard FileManager.default.fileExists(atPath: path) || usage.codexArchived == true else { continue }
            let fileURL = URL(fileURLWithPath: path)
            guard Self.isWithinCodexRoots(fileURL: fileURL, roots: roots) else { continue }
            out[sessionId] = fileURL
        }
        return out
    }

    private static func codexRootsFingerprint(_ roots: [URL]) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for root in roots {
            // Rediscover inventories that previously skipped a symlinked enumeration root.
            out[Self.codexResolvedPath(root)] = 0
        }
        return out
    }

    static func codexRootsFingerprint(options: Options) -> [String: Int64] {
        self.codexRootsFingerprint(self.codexSessionsRoots(options: options))
    }

    /// Bump when the report pricing formula changes. Rates are resolved when reports are read;
    /// this fingerprint only invalidates downstream presentation caches such as Workspaces snapshots.
    private static let codexCostFormulaVersion = 4

    static func codexPricingKey(modelsDevArtifact: ModelsDevCacheArtifact?) -> String {
        CostUsagePricingKey.codex(
            modelsDevArtifact: modelsDevArtifact,
            formulaVersion: self.codexCostFormulaVersion)
    }

    private static func codexPriorityMetadataKey(databaseURL: URL?) -> String {
        let url = self.resolvedCodexPriorityDatabaseURL(databaseURL)
        let path = url.standardizedFileURL.path
        return FileManager.default.fileExists(atPath: path) ? "sqlite:\(path)" : "missing:\(path)"
    }

    private static func codexPriorityMetadataChanged(old: String?, new: String) -> Bool {
        guard let old, old != new else { return false }
        return new.hasPrefix("sqlite:")
    }

    private static func codexPriorityTurnKeys(
        _ priorityTurns: [String: CodexPriorityTurnMetadata],
        calendar: Calendar) -> [String: String]
    {
        var partsByDay: [String: [String]] = [:]
        for (turnID, turn) in priorityTurns {
            guard let dayKey = self.codexPriorityDayKey(turn, calendar: calendar) else { continue }
            partsByDay[dayKey, default: []].append([
                turnID,
                turn.model ?? "",
                turn.timestamp ?? "",
                turn.threadID ?? "",
            ].joined(separator: "|"))
        }
        var out: [String: String] = [:]
        for (dayKey, parts) in partsByDay {
            out[dayKey] = self.sha256Hex(Data(parts.sorted().joined(separator: "\n").utf8))
        }
        return out
    }

    private static func codexPriorityTurnIDsByDay(
        _ priorityTurns: [String: CodexPriorityTurnMetadata],
        calendar: Calendar) -> [String: [String]]
    {
        var out: [String: Set<String>] = [:]
        for (turnID, turn) in priorityTurns {
            guard let dayKey = self.codexPriorityDayKey(turn, calendar: calendar) else { continue }
            out[dayKey, default: []].insert(turnID)
        }
        return out.mapValues { $0.sorted() }
    }

    private static func codexPriorityDayKey(
        _ turn: CodexPriorityTurnMetadata,
        calendar: Calendar) -> String?
    {
        guard let timestamp = turn.timestamp else { return nil }
        let dayKeyFromEpoch = Int64(timestamp).map {
            CostUsageDayRange.dayKey(
                from: Date(timeIntervalSince1970: TimeInterval($0)),
                calendar: calendar)
        }
        return dayKeyFromEpoch
            ?? self.dayKeyFromTimestamp(timestamp, calendar: calendar)
            ?? self.dayKeyFromParsedISO(timestamp, calendar: calendar)
    }

    static func codexPriorityTurnKeysChanged(
        old: [String: String]?,
        new: [String: String],
        range: CostUsageDayRange) -> Bool
    {
        Set((old ?? [:]).keys).union(new.keys).contains { dayKey in
            CostUsageDayRange.isInRange(dayKey: dayKey, since: range.scanSinceKey, until: range.scanUntilKey)
                && old?[dayKey] != new[dayKey]
        }
    }

    static func changedPriorityTurnIDs(
        old: [String: [String]]?,
        new: [String: [String]],
        oldKeys: [String: String]?,
        newKeys: [String: String],
        range: CostUsageDayRange) -> Set<String>
    {
        var out = Set<String>()
        for dayKey in Set((old ?? [:]).keys).union(new.keys)
            where CostUsageDayRange.isInRange(dayKey: dayKey, since: range.scanSinceKey, until: range.scanUntilKey)
        {
            let oldIDs = Set(old?[dayKey] ?? [])
            let newIDs = Set(new[dayKey] ?? [])
            if oldIDs != newIDs || oldKeys?[dayKey] != newKeys[dayKey] {
                out.formUnion(oldIDs)
                out.formUnion(newIDs)
            }
        }
        return out
    }

    /// Priority metadata is sparse; enumerating empty calendar days makes All history unbounded work.
    static func mergePriorityDayValues<Value>(
        existing: [String: Value]?,
        new: [String: Value],
        range: CostUsageDayRange,
        retainedSinceKey: String,
        retainedUntilKey: String) -> [String: Value]?
    {
        var out = existing ?? [:]
        for dayKey in Set(out.keys).union(new.keys)
            where CostUsageDayRange.isInRange(dayKey: dayKey, since: range.scanSinceKey, until: range.scanUntilKey)
        {
            out[dayKey] = new[dayKey]
        }
        out = out.filter { key, _ in
            CostUsageDayRange.isInRange(dayKey: key, since: retainedSinceKey, until: retainedUntilKey)
        }
        return out.isEmpty ? nil : out
    }

    private static func validatedPriorityTurns(
        cache: CostUsageCache,
        calendar: Calendar) -> [String: CodexPriorityTurnMetadata]
    {
        if let resolved = cache.codexResolvedPriorityTurns {
            return resolved
        }
        // Older caches only have a resume cursor. A historical scan may have superseded its
        // pricing, so adopt only days whose published classification still matches the cursor.
        let turns = cache.codexPriorityTurnsCursor?.turns ?? [:]
        let keys = Self.codexPriorityTurnKeys(turns, calendar: calendar)
        return turns.filter { _, turn in
            guard let day = Self.codexPriorityDayKey(turn, calendar: calendar) else { return false }
            return keys[day] == cache.codexPriorityTurnKeys?[day]
        }
    }

    private static func mergeResolvedPriorityTurns(
        existing: [String: CodexPriorityTurnMetadata],
        new: [String: CodexPriorityTurnMetadata],
        range: CostUsageDayRange,
        retainedSinceKey: String,
        retainedUntilKey: String) -> [String: CodexPriorityTurnMetadata]
    {
        var out = existing.filter { _, turn in
            guard let day = Self.codexPriorityDayKey(turn, calendar: range.calendar) else { return false }
            return CostUsageDayRange.isInRange(dayKey: day, since: retainedSinceKey, until: retainedUntilKey)
                && !CostUsageDayRange.isInRange(dayKey: day, since: range.scanSinceKey, until: range.scanUntilKey)
        }
        out.merge(new) { _, replacement in replacement }
        return out
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func codexTokenIndexAnchor(
        fileURL: URL,
        indexedBytes: Int64) -> CostUsageCodexTokenIndexAnchor?
    {
        let indexedBytes = max(0, indexedBytes)
        guard indexedBytes > 0 else { return nil }
        let windowStart = max(0, indexedBytes - 64 * 1024)
        let byteCount = Int(indexedBytes - windowStart)
        guard byteCount > 0 else { return nil }

        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(windowStart))
            guard let data = try handle.read(upToCount: byteCount), data.count == byteCount else {
                return nil
            }
            return CostUsageCodexTokenIndexAnchor(
                indexedBytes: indexedBytes,
                windowStart: windowStart,
                sha256: Self.sha256Hex(data))
        } catch {
            return nil
        }
    }

    static func codexTokenIndexAnchorMatches(
        _ anchor: CostUsageCodexTokenIndexAnchor,
        fileURL: URL,
        metadata: CodexFileMetadata) -> Bool
    {
        guard anchor.indexedBytes > 0,
              anchor.windowStart >= 0,
              anchor.windowStart < anchor.indexedBytes,
              metadata.size >= anchor.indexedBytes
        else { return false }
        return self.codexTokenIndexAnchor(
            fileURL: fileURL,
            indexedBytes: anchor.indexedBytes) == anchor
    }

    private static func listCodexRecentlyModifiedPartitionFiles(
        root: URL,
        scanSinceKey: String,
        modifiedSince: Date,
        scanBudget: CodexScanBudget,
        resumeDayKey: String?,
        calendar: Calendar = .current) -> CodexDatePartitionListing
    {
        let lookbackSinceKey = self.dayKey(
            scanSinceKey,
            addingDays: -self.codexActiveSessionLookbackDays,
            calendar: calendar)
            ?? scanSinceKey
        let lookbackUntilKey = self.dayKey(scanSinceKey, addingDays: -1, calendar: calendar)
            ?? lookbackSinceKey
        let partitioned = self.listCodexSessionFilesByDatePartition(
            root: root,
            scanSinceKey: lookbackSinceKey,
            scanUntilKey: lookbackUntilKey,
            calendar: calendar,
            scanBudget: scanBudget,
            resumeDayKey: resumeDayKey)
        return CodexDatePartitionListing(
            files: self.filterRecentlyModified(files: partitioned.files, modifiedSince: modifiedSince),
            isComplete: partitioned.isComplete,
            nextDayKey: partitioned.nextDayKey)
    }

    private static func filterRecentlyModified(files: [URL], modifiedSince: Date) -> [URL] {
        files.filter { fileURL in
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { return false }
            guard let modifiedAt = values?.contentModificationDate else { return false }
            return modifiedAt >= modifiedSince
        }
    }

    private static func isDatePartitionComponent(_ value: String, length: Int) -> Bool {
        value.count == length && value.allSatisfy(\.isNumber)
    }

    private static func dayKey(
        _ dayKey: String,
        addingDays days: Int,
        calendar: Calendar = .current) -> String?
    {
        let calendar = CostUsageDayRange.localGregorianCalendar(matching: calendar)
        guard let date = self.parseDayKey(dayKey, calendar: calendar) else { return nil }
        guard let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        return CostUsageDayRange.dayKey(from: shifted, calendar: calendar)
    }

    static func localStartOfDay(_ dayKey: String, calendar: Calendar) -> Date? {
        let calendar = CostUsageDayRange.localGregorianCalendar(matching: calendar)
        return self.parseDayKey(dayKey, calendar: calendar).map { calendar.startOfDay(for: $0) }
    }

    private static func listCodexRecentlyModifiedFilesRecursive(root: URL, modifiedSince: Date) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root.resolvingSymlinksInPath(),
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var out: [URL] = []
        while let fileURL = enumerator.nextObject() as? URL {
            guard fileURL.pathExtension.lowercased() == "jsonl" else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            guard let modifiedAt = values?.contentModificationDate, modifiedAt >= modifiedSince else { continue }
            out.append(fileURL)
        }
        return out
    }

    static func isWithinCodexRoots(fileURL: URL, roots: [URL]) -> Bool {
        let filePath = self.codexResolvedPath(fileURL)
        return roots.contains { root in
            let rootPath = self.codexResolvedPath(root)
            if filePath == rootPath {
                return true
            }
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return filePath.hasPrefix(prefix)
        }
    }

    private static func codexResolvedPath(_ url: URL) -> String {
        self.codexPathKey(standardizedPath: url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    static func codexPathKey(_ url: URL) -> String {
        self.codexPathKey(standardizedPath: url.standardizedFileURL.path)
    }

    static func codexPathKey(standardizedPath path: String) -> String {
        if path.hasPrefix("/private/var/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    private struct CodexDatePartitionListing {
        let files: [URL]
        let isComplete: Bool
        let nextDayKey: String?
    }

    private struct CodexDirectoryPage {
        let files: [URL]
        let nextOffset: Int64?
        let visits: Int
    }

    private struct CodexPartitionPage {
        let files: [URL]
        let nextDayKey: String?
        let nextDirectoryOffset: Int64?
        let visits: Int

        var isComplete: Bool {
            self.nextDayKey == nil && self.nextDirectoryOffset == nil
        }
    }

    #if os(Linux)
    private typealias CodexDirectoryHandle = OpaquePointer
    #else
    private typealias CodexDirectoryHandle = UnsafeMutablePointer<DIR>
    #endif

    private final class CodexDirectoryCursor: @unchecked Sendable {
        let directory: CodexDirectoryHandle
        var logicalOffset: Int64

        init(directory: CodexDirectoryHandle, logicalOffset: Int64 = 0) {
            self.directory = directory
            self.logicalOffset = logicalOffset
        }

        deinit {
            closedir(self.directory)
        }
    }

    private final class CodexDirectoryCursorRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var cursors: [String: CodexDirectoryCursor] = [:]

        func page(
            directoryURL: URL,
            resumeOffset: Int64,
            visitLimit: Int,
            filter: (String) -> Bool,
            workRecorder: CodexScanWorkRecorder?) -> CodexDirectoryPage
        {
            self.lock.lock()
            defer { self.lock.unlock() }

            let path = directoryURL.path
            let resumeOffset = max(0, resumeOffset)
            if resumeOffset == 0 || (self.cursors[path]?.logicalOffset ?? 0) > resumeOffset {
                self.cursors.removeValue(forKey: path)
            }
            if self.cursors[path] == nil {
                guard let directory = opendir(path) else {
                    return CodexDirectoryPage(files: [], nextOffset: nil, visits: 0)
                }
                self.cursors[path] = CodexDirectoryCursor(directory: directory)
            }
            guard let cursor = self.cursors[path] else {
                return CodexDirectoryPage(files: [], nextOffset: nil, visits: 0)
            }

            var files: [URL] = []
            var visits = 0
            while visits < visitLimit {
                guard let entry = readdir(cursor.directory) else {
                    self.cursors.removeValue(forKey: path)
                    return CodexDirectoryPage(files: files, nextOffset: nil, visits: visits)
                }
                let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
                }
                guard name != ".", name != ".." else { continue }
                cursor.logicalOffset += 1
                visits += 1
                workRecorder?.recordCodexDiscoveryVisit()
                guard cursor.logicalOffset > resumeOffset, filter(name) else { continue }
                files.append(directoryURL.appendingPathComponent(name, isDirectory: false))
            }
            return CodexDirectoryPage(
                files: files,
                nextOffset: max(resumeOffset, cursor.logicalOffset),
                visits: visits)
        }

        func reset(under root: URL) {
            let roots = Set([root.standardizedFileURL.path, root.resolvingSymlinksInPath().standardizedFileURL.path])
            self.lock.lock()
            defer { self.lock.unlock() }
            for path in self.cursors.keys where roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                self.cursors.removeValue(forKey: path)
            }
        }
    }

    private static let codexDirectoryCursorRegistry = CodexDirectoryCursorRegistry()

    private static func listCodexDirectoryPage(
        directoryURL: URL,
        resumeOffset: Int64,
        visitLimit: Int,
        filter: (String) -> Bool,
        workRecorder: CodexScanWorkRecorder?) -> CodexDirectoryPage
    {
        guard visitLimit > 0 else {
            return CodexDirectoryPage(files: [], nextOffset: max(0, resumeOffset), visits: 0)
        }
        return self.codexDirectoryCursorRegistry.page(
            directoryURL: directoryURL,
            resumeOffset: resumeOffset,
            visitLimit: visitLimit,
            filter: filter,
            workRecorder: workRecorder)
    }

    /// Skip calendar dates before the first existing partition; all-history scans must not probe empty centuries.
    private static func firstPartitionDate(root: URL, sinceKey: String, calendar: Calendar) -> Date {
        let requested = Self.parseDayKey(sinceKey, calendar: calendar) ?? Date.distantPast
        let years = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard let year = years.filter({ $0.count == 4 }).compactMap(Int.init).min(),
              let first = calendar.date(from: DateComponents(year: year, month: 1, day: 1))
        else { return Date.distantFuture }
        return max(requested, first)
    }

    // swiftlint:disable:next function_parameter_count
    private static func listCodexSessionFilesByDatePartitionPage(
        root: URL,
        scanSinceKey: String,
        scanUntilKey: String,
        resumeDayKey: String?,
        resumeDirectoryOffset: Int64,
        visitLimit: Int,
        preferNewest: Bool,
        calendar: Calendar,
        workRecorder: CodexScanWorkRecorder?) -> CodexPartitionPage
    {
        guard FileManager.default.fileExists(atPath: root.path) else {
            return CodexPartitionPage(files: [], nextDayKey: nil, nextDirectoryOffset: nil, visits: 0)
        }
        let calendar = CostUsageDayRange.localGregorianCalendar(matching: calendar)
        let sinceDate = Self.firstPartitionDate(root: root, sinceKey: scanSinceKey, calendar: calendar)
        let untilDate = Self.parseDayKey(scanUntilKey, calendar: calendar) ?? sinceDate
        let resumedDate = resumeDayKey.flatMap { Self.parseDayKey($0, calendar: calendar) }
        var date = if let resumedDate, resumedDate >= sinceDate, resumedDate <= untilDate {
            resumedDate
        } else {
            preferNewest ? untilDate : sinceDate
        }
        var directoryOffset = max(0, resumeDirectoryOffset)
        var remainingVisits = max(0, visitLimit)
        var totalVisits = 0
        var files: [URL] = []

        while date >= sinceDate, date <= untilDate {
            guard remainingVisits > 0 else {
                return CodexPartitionPage(
                    files: files,
                    nextDayKey: CostUsageDayRange.dayKey(from: date, calendar: calendar),
                    nextDirectoryOffset: directoryOffset,
                    visits: totalVisits)
            }
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let dayDirectory = root
                .appendingPathComponent(String(format: "%04d", comps.year ?? 1970), isDirectory: true)
                .appendingPathComponent(String(format: "%02d", comps.month ?? 1), isDirectory: true)
                .appendingPathComponent(String(format: "%02d", comps.day ?? 1), isDirectory: true)
            let page = Self.listCodexDirectoryPage(
                directoryURL: dayDirectory,
                resumeOffset: directoryOffset,
                visitLimit: remainingVisits,
                filter: { $0.lowercased().hasSuffix(".jsonl") },
                workRecorder: workRecorder)
            files.append(contentsOf: page.files)
            totalVisits += page.visits
            remainingVisits -= page.visits
            if let nextOffset = page.nextOffset {
                return CodexPartitionPage(
                    files: files,
                    nextDayKey: CostUsageDayRange.dayKey(from: date, calendar: calendar),
                    nextDirectoryOffset: nextOffset,
                    visits: totalVisits)
            }
            directoryOffset = 0
            guard let nextDate = calendar.date(byAdding: .day, value: preferNewest ? -1 : 1, to: date) else {
                break
            }
            date = nextDate
        }
        return CodexPartitionPage(files: files, nextDayKey: nil, nextDirectoryOffset: nil, visits: totalVisits)
    }

    private static func listCodexSessionFilesByDatePartition(
        root: URL,
        scanSinceKey: String,
        scanUntilKey: String,
        calendar: Calendar = .current,
        scanBudget: CodexScanBudget? = nil,
        resumeDayKey: String? = nil) -> CodexDatePartitionListing
    {
        guard FileManager.default.fileExists(atPath: root.path) else {
            return CodexDatePartitionListing(files: [], isComplete: true, nextDayKey: nil)
        }
        let calendar = CostUsageDayRange.localGregorianCalendar(matching: calendar)
        var out: [URL] = []
        // Budgeted lookback discovery must retain its daily work accounting before admitting file reads.
        let sinceDate = scanBudget == nil
            ? Self.firstPartitionDate(root: root, sinceKey: scanSinceKey, calendar: calendar)
            : Self.parseDayKey(scanSinceKey, calendar: calendar) ?? Date()
        let untilDate = Self.parseDayKey(scanUntilKey, calendar: calendar) ?? sinceDate
        let resumedDate = resumeDayKey.flatMap { Self.parseDayKey($0, calendar: calendar) }
        var date = if let resumedDate, resumedDate >= sinceDate, resumedDate <= untilDate {
            resumedDate
        } else {
            sinceDate
        }

        while date <= untilDate {
            let admittedWork: Int64
            if let scanBudget {
                switch scanBudget.admit(workBytes: 1) {
                case let .allow(allowance): admittedWork = allowance
                case .deferBudget:
                    return CodexDatePartitionListing(
                        files: out,
                        isComplete: false,
                        nextDayKey: CostUsageDayRange.dayKey(from: date, calendar: calendar))
                }
            } else {
                admittedWork = 0
            }

            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let y = String(format: "%04d", comps.year ?? 1970)
            let m = String(format: "%02d", comps.month ?? 1)
            let d = String(format: "%02d", comps.day ?? 1)

            let dayDir = root.appendingPathComponent(y, isDirectory: true)
                .appendingPathComponent(m, isDirectory: true)
                .appendingPathComponent(d, isDirectory: true)

            if let items = try? FileManager.default.contentsOfDirectory(
                at: dayDir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles])
            {
                for item in items where item.pathExtension.lowercased() == "jsonl" {
                    out.append(item)
                }
            }
            scanBudget?.complete(admittedWorkBytes: admittedWork, actualWorkBytes: admittedWork)

            date = calendar.date(byAdding: .day, value: 1, to: date) ?? untilDate.addingTimeInterval(1)
        }

        return CodexDatePartitionListing(files: out, isComplete: true, nextDayKey: nil)
    }

    private static func codexActiveLookbackState(
        cache: CostUsageCache,
        roots: [URL],
        scanSinceKey: String,
        includeLegacyRecursiveScan: Bool) -> CostUsageCodexActiveLookbackState
    {
        let rootPaths = roots.map(Self.codexResolvedPath).sorted()
        if let cached = cache.codexActiveLookbackState,
           cached.scanSinceKey == scanSinceKey,
           cached.rootPaths == rootPaths
        {
            return cached
        }
        let retainedPendingFilePaths = cache.codexScanCatchUpPending == true
            ? cache.codexActiveLookbackState?.pendingFilePaths ?? []
            : []
        return CostUsageCodexActiveLookbackState(
            scanSinceKey: scanSinceKey,
            rootPaths: rootPaths,
            pendingFilePaths: retainedPendingFilePaths,
            legacyRecursivePendingRootPaths: includeLegacyRecursiveScan ? rootPaths : [])
    }

    private static func codexBoundedDiscoveryIsComplete(
        _ state: CostUsageCodexActiveLookbackState) -> Bool
    {
        let rootPaths = Set(state.rootPaths)
        return Set(state.completedRootPaths) == rootPaths
            && Set(state.completedCurrentWindowRootPaths ?? []) == rootPaths
            && Set(state.completedCurrentWindowFlatRootPaths ?? []) == rootPaths
            && state.pendingFilePaths.isEmpty
    }

    // swiftlint:disable:next function_parameter_count
    private static func advanceCodexCurrentWindow(
        root: URL,
        range: CostUsageDayRange,
        preferNewest: Bool,
        remainingDiscoveryVisits: inout Int,
        excludedPendingPathKeys: Set<String>,
        workRecorder: CodexScanWorkRecorder?,
        listingMetadata: CodexListingMetadataReader,
        state: inout CostUsageCodexActiveLookbackState)
    {
        let rootPath = Self.codexResolvedPath(root)
        state.currentWindowNextDayKeyByRoot = state.currentWindowNextDayKeyByRoot ?? [:]
        state.currentWindowDirectoryOffsetByRoot = state.currentWindowDirectoryOffsetByRoot ?? [:]
        state.currentWindowFlatDirectoryOffsetByRoot = state.currentWindowFlatDirectoryOffsetByRoot ?? [:]
        var completedPartitionRoots = Set(state.completedCurrentWindowRootPaths ?? [])
        var completedFlatRoots = Set(state.completedCurrentWindowFlatRootPaths ?? [])
        var discoveredFilePaths: [String] = []

        if !completedPartitionRoots.contains(rootPath), remainingDiscoveryVisits > 0 {
            let page = Self.listCodexSessionFilesByDatePartitionPage(
                root: root,
                scanSinceKey: range.scanSinceKey,
                scanUntilKey: range.scanUntilKey,
                resumeDayKey: state.currentWindowNextDayKeyByRoot?[rootPath],
                resumeDirectoryOffset: state.currentWindowDirectoryOffsetByRoot?[rootPath] ?? 0,
                visitLimit: remainingDiscoveryVisits,
                preferNewest: preferNewest,
                calendar: range.calendar,
                workRecorder: workRecorder)
            remainingDiscoveryVisits -= page.visits
            discoveredFilePaths.append(contentsOf: page.files.compactMap { fileURL in
                let path = Self.codexResolvedPath(fileURL)
                return excludedPendingPathKeys.contains(Self.codexPathKey(URL(fileURLWithPath: path)))
                    ? nil
                    : path
            })
            if page.isComplete {
                completedPartitionRoots.insert(rootPath)
                state.currentWindowNextDayKeyByRoot?.removeValue(forKey: rootPath)
                state.currentWindowDirectoryOffsetByRoot?.removeValue(forKey: rootPath)
            } else {
                state.currentWindowNextDayKeyByRoot?[rootPath] = page.nextDayKey
                state.currentWindowDirectoryOffsetByRoot?[rootPath] = page.nextDirectoryOffset
            }
        }

        if completedPartitionRoots.contains(rootPath),
           !completedFlatRoots.contains(rootPath),
           remainingDiscoveryVisits > 0
        {
            let page = Self.listCodexDirectoryPage(
                directoryURL: root,
                resumeOffset: state.currentWindowFlatDirectoryOffsetByRoot?[rootPath] ?? 0,
                visitLimit: remainingDiscoveryVisits,
                filter: { name in
                    guard name.lowercased().hasSuffix(".jsonl") else { return false }
                    guard let dayKey = Self.dayKeyFromFilename(name) else { return true }
                    return CostUsageDayRange.isInRange(
                        dayKey: dayKey,
                        since: range.scanSinceKey,
                        until: range.scanUntilKey)
                },
                workRecorder: workRecorder)
            remainingDiscoveryVisits -= page.visits
            discoveredFilePaths.append(contentsOf: page.files.compactMap { fileURL in
                let path = Self.codexResolvedPath(fileURL)
                return excludedPendingPathKeys.contains(Self.codexPathKey(URL(fileURLWithPath: path)))
                    ? nil
                    : path
            })
            if let nextOffset = page.nextOffset {
                state.currentWindowFlatDirectoryOffsetByRoot?[rootPath] = nextOffset
            } else {
                completedFlatRoots.insert(rootPath)
                state.currentWindowFlatDirectoryOffsetByRoot?.removeValue(forKey: rootPath)
            }
        }

        if !discoveredFilePaths.isEmpty {
            let discoveredFiles = discoveredFilePaths.map { URL(fileURLWithPath: $0) }
            Self.appendCodexActiveLookbackPaths(
                preferNewest ? Self
                    .sortedCodexSessionFilesNewestFirst(discoveredFiles, metadata: listingMetadata) : discoveredFiles,
                state: &state)
        }
        state.completedCurrentWindowRootPaths = completedPartitionRoots.sorted()
        state.completedCurrentWindowFlatRootPaths = completedFlatRoots.sorted()
    }

    private static func advanceCodexActiveLookback(
        root: URL,
        range: CostUsageDayRange,
        modifiedSince: Date,
        scanBudget: CodexScanBudget,
        state: inout CostUsageCodexActiveLookbackState)
    {
        let rootPath = Self.codexResolvedPath(root)
        var completedRootPaths = Set(state.completedRootPaths)
        if !completedRootPaths.contains(rootPath) {
            let listing = Self.listCodexRecentlyModifiedPartitionFiles(
                root: root,
                scanSinceKey: range.scanSinceKey,
                modifiedSince: modifiedSince,
                scanBudget: scanBudget,
                resumeDayKey: state.nextDayKeyByRoot[rootPath],
                calendar: range.calendar)
            Self.appendCodexActiveLookbackPaths(listing.files, state: &state)
            if listing.isComplete {
                completedRootPaths.insert(rootPath)
                state.nextDayKeyByRoot.removeValue(forKey: rootPath)
            } else if let nextDayKey = listing.nextDayKey {
                state.nextDayKeyByRoot[rootPath] = nextDayKey
            }
        }

        var legacyPendingRoots = Set(state.legacyRecursivePendingRootPaths)
        if completedRootPaths.contains(rootPath), legacyPendingRoots.remove(rootPath) != nil {
            // This recursive walk belongs only to the cold-start cycle. Later warm cycles
            // retain the bounded partition discovery above.
            let legacy = Self.listCodexRecentlyModifiedFilesRecursive(
                root: root,
                modifiedSince: modifiedSince)
            Self.appendCodexActiveLookbackPaths(legacy, state: &state)
        }
        state.completedRootPaths = completedRootPaths.sorted()
        state.legacyRecursivePendingRootPaths = legacyPendingRoots.sorted()
    }

    // swiftlint:disable:next function_parameter_count
    private static func advanceCodexActiveLookbackPage(
        root: URL,
        range: CostUsageDayRange,
        modifiedSince: Date,
        preferNewest: Bool,
        remainingDiscoveryVisits: inout Int,
        excludedPendingPathKeys: Set<String>,
        workRecorder: CodexScanWorkRecorder?,
        listingMetadata: CodexListingMetadataReader,
        state: inout CostUsageCodexActiveLookbackState)
    {
        let rootPath = Self.codexResolvedPath(root)
        var completedRootPaths = Set(state.completedRootPaths)
        guard !completedRootPaths.contains(rootPath), remainingDiscoveryVisits > 0 else { return }
        state.nextDirectoryOffsetByRoot = state.nextDirectoryOffsetByRoot ?? [:]
        let lookbackSinceKey = Self.dayKey(
            range.scanSinceKey,
            addingDays: -Self.codexActiveSessionLookbackDays,
            calendar: range.calendar) ?? range.scanSinceKey
        let lookbackUntilKey = Self.dayKey(
            range.scanSinceKey,
            addingDays: -1,
            calendar: range.calendar) ?? lookbackSinceKey
        let page = Self.listCodexSessionFilesByDatePartitionPage(
            root: root,
            scanSinceKey: lookbackSinceKey,
            scanUntilKey: lookbackUntilKey,
            resumeDayKey: state.nextDayKeyByRoot[rootPath],
            resumeDirectoryOffset: state.nextDirectoryOffsetByRoot?[rootPath] ?? 0,
            visitLimit: remainingDiscoveryVisits,
            preferNewest: preferNewest,
            calendar: range.calendar,
            workRecorder: workRecorder)
        remainingDiscoveryVisits -= page.visits
        let discoveredFilePaths = Self.filterRecentlyModified(
            files: page.files,
            modifiedSince: modifiedSince).compactMap { fileURL in
            let path = Self.codexResolvedPath(fileURL)
            return excludedPendingPathKeys.contains(Self.codexPathKey(URL(fileURLWithPath: path)))
                ? nil
                : path
        }
        if !discoveredFilePaths.isEmpty {
            let discoveredFiles = discoveredFilePaths.map { URL(fileURLWithPath: $0) }
            Self.appendCodexActiveLookbackPaths(
                preferNewest ? Self
                    .sortedCodexSessionFilesNewestFirst(discoveredFiles, metadata: listingMetadata) : discoveredFiles,
                state: &state)
        }
        if page.isComplete {
            completedRootPaths.insert(rootPath)
            state.nextDayKeyByRoot.removeValue(forKey: rootPath)
            state.nextDirectoryOffsetByRoot?.removeValue(forKey: rootPath)
        } else {
            state.nextDayKeyByRoot[rootPath] = page.nextDayKey
            state.nextDirectoryOffsetByRoot?[rootPath] = page.nextDirectoryOffset
        }
        state.completedRootPaths = completedRootPaths.sorted()
    }

    static func appendCodexActiveLookbackPaths(
        _ files: [URL],
        normalizeExisting: Bool = false,
        state: inout CostUsageCodexActiveLookbackState)
    {
        guard !files.isEmpty else { return }
        var queuedPaths: Set<String>
        if normalizeExisting {
            var normalizedPaths: Set<String> = []
            state.pendingFilePaths = state.pendingFilePaths.compactMap { path in
                let resolvedPath = Self.codexResolvedPath(URL(fileURLWithPath: path, isDirectory: false))
                return normalizedPaths.insert(resolvedPath).inserted ? resolvedPath : nil
            }
            queuedPaths = normalizedPaths
        } else {
            queuedPaths = Set(state.pendingFilePaths)
        }
        for fileURL in files {
            let resolvedPath = Self.codexResolvedPath(fileURL)
            guard queuedPaths.insert(resolvedPath).inserted else { continue }
            state.pendingFilePaths.append(resolvedPath)
        }
    }

    private struct CodexActiveLookbackQueueUpdateContext {
        let seedFiles: [URL]
        let migrationSeedPathKeys: [String]?
        let discoveredFiles: [URL]
        let previousDiscovery: CostUsageCodexSessionDiscovery?
        let shouldBoundCatchUp: Bool
        let shouldSeedBoundedQueue: Bool
        let preferNewest: Bool
        let listingMetadata: CodexListingMetadataReader
    }

    private static func seedOrExtendCodexActiveLookbackQueue(
        context: CodexActiveLookbackQueueUpdateContext,
        state: inout CostUsageCodexActiveLookbackState)
    {
        guard context.shouldBoundCatchUp else { return }
        if context.shouldSeedBoundedQueue {
            if let migrationSeedPathKeys = context.migrationSeedPathKeys {
                self.reseedCodexActiveLookbackPathKeys(migrationSeedPathKeys, state: &state)
            } else {
                self.appendCodexActiveLookbackPaths(
                    context.preferNewest ? self.sortedCodexSessionFilesNewestFirst(
                        context.seedFiles,
                        metadata: context.listingMetadata) : context
                        .seedFiles,
                    normalizeExisting: true,
                    state: &state)
            }
            return
        }
        guard let previousDiscovery = context.previousDiscovery else { return }
        let previousPaths = Set(previousDiscovery.fileStamps.keys.map {
            Self.codexResolvedPath(URL(fileURLWithPath: $0, isDirectory: false))
        })
        let newFiles = context.discoveredFiles.filter { !previousPaths.contains(Self.codexResolvedPath($0)) }
        Self.appendCodexActiveLookbackPaths(
            context.preferNewest ? self
                .sortedCodexSessionFilesNewestFirst(newFiles, metadata: context.listingMetadata) : newFiles,
            state: &state)
    }

    /// Keep waiting paths ahead of revisits when changing pricing or priority metadata reseeds the inventory.
    private static func reseedCodexActiveLookbackPathKeys(
        _ pathKeys: some Sequence<String>,
        state: inout CostUsageCodexActiveLookbackState)
    {
        var queuedPaths: Set<String> = []
        var reseededPaths: [String] = []
        func append(_ path: String) {
            let pathKey = Self.codexPathKey(URL(fileURLWithPath: path))
            guard queuedPaths.insert(pathKey).inserted else { return }
            reseededPaths.append(pathKey)
        }
        for path in state.pendingFilePaths {
            append(path)
        }
        for path in pathKeys {
            append(path)
        }
        state.pendingFilePaths = reseededPaths
    }

    private static func cacheWideMigrationNeedsQueueReseed(
        plan: CodexRefreshPlan,
        inventoryPathKeys: Set<String>,
        state: CostUsageCodexActiveLookbackState) -> Bool
    {
        guard plan.requiresCacheWideFileReprocessing else { return false }
        let queuedPathKeys = Set(state.pendingFilePaths.map {
            Self.codexPathKey(URL(fileURLWithPath: $0))
        })
        let requiredPathKeys = plan.requiresAllFilesForCacheWideMigration
            ? inventoryPathKeys
            : plan.cacheWideMigrationPendingPathKeys.intersection(inventoryPathKeys)
        return !requiredPathKeys.isSubset(of: queuedPathKeys)
    }

    private struct CodexPendingLookbackAppendContext {
        let roots: [URL]
        let maxCount: Int?
        let validateRoots: Bool
    }

    private static func appendPendingCodexActiveLookbackFiles(
        state: inout CostUsageCodexActiveLookbackState,
        context: CodexPendingLookbackAppendContext,
        seenPaths: inout Set<String>,
        fileURLsByPathKey: inout [String: URL],
        files: inout [URL]) -> Int
    {
        if context.validateRoots {
            state.pendingFilePaths = state.pendingFilePaths.filter { path in
                Self.isWithinCodexRoots(fileURL: URL(fileURLWithPath: path, isDirectory: false), roots: context.roots)
            }
        }
        let pendingCount = min(context.maxCount ?? state.pendingFilePaths.count, state.pendingFilePaths.count)
        var normalizedPathSet: Set<String> = []
        let normalizedPrefix = state.pendingFilePaths.prefix(pendingCount).compactMap { path in
            let resolvedPath = Self.codexResolvedPath(URL(fileURLWithPath: path, isDirectory: false))
            return normalizedPathSet.insert(resolvedPath).inserted ? resolvedPath : nil
        }
        state.pendingFilePaths.replaceSubrange(0..<pendingCount, with: normalizedPrefix)
        for path in normalizedPrefix {
            let fileURL = URL(fileURLWithPath: path, isDirectory: false)
            let pathKey = Self.codexPathKey(fileURL)
            guard seenPaths.insert(pathKey).inserted else { continue }
            fileURLsByPathKey[pathKey] = fileURL
            files.append(fileURL)
        }
        return normalizedPrefix.count
    }

    private struct CodexRefreshCandidateSelectionContext {
        let fileURLsByPathKey: [String: URL]
        let shouldBoundCatchUp: Bool
        let boundedQueuePathCount: Int
        let preferNewest: Bool
        let listingMetadata: CodexListingMetadataReader
        let workRecorder: CodexScanWorkRecorder?
    }

    private struct CodexRefreshCandidateSelection {
        let files: [URL]
        let exhaustedVisitBudget: Bool
    }

    private static func codexFilesScheduledForRefresh(
        _ files: [URL],
        activeLookbackState: inout CostUsageCodexActiveLookbackState,
        context: CodexRefreshCandidateSelectionContext) -> CodexRefreshCandidateSelection
    {
        guard context.shouldBoundCatchUp else {
            return CodexRefreshCandidateSelection(
                files: context.preferNewest ? self.sortedCodexSessionFilesNewestFirst(
                    files,
                    metadata: context.listingMetadata) : files,
                exhaustedVisitBudget: false)
        }

        let candidateLimit = Self.codexCatchUpScanCandidateLimit
        var candidates: [URL] = []
        candidates.reserveCapacity(candidateLimit)
        var selectionVisits = 0

        func appendPendingCandidate(path: String) {
            guard selectionVisits < candidateLimit else { return }
            selectionVisits += 1
            context.workRecorder?.recordCodexCandidateSelectionVisit()
            let pendingURL = URL(fileURLWithPath: path)
            let pathKey = Self.codexPathKey(pendingURL)
            candidates.append(context.fileURLsByPathKey[pathKey] ?? pendingURL)
        }

        let pendingPaths = activeLookbackState.pendingFilePaths.prefix(context.boundedQueuePathCount)
        for path in pendingPaths {
            appendPendingCandidate(path: path)
            if selectionVisits == candidateLimit {
                break
            }
        }
        return CodexRefreshCandidateSelection(
            files: candidates,
            exhaustedVisitBudget: activeLookbackState.pendingFilePaths.count > candidates.count)
    }

    // swiftlint:disable:next function_parameter_count
    private static func finalizedCodexActiveLookbackState(
        _ state: CostUsageCodexActiveLookbackState,
        completedFilePaths: Set<String>,
        servicedFilePaths: Set<String>,
        completionCandidateCount: Int,
        requiresBoundedDiscoveryCompletion: Bool,
        retainCompletedStateForExactValidation: Bool,
        workRecorder: CodexScanWorkRecorder?) -> CostUsageCodexActiveLookbackState?
    {
        var state = state
        workRecorder?.recordActiveLookbackFinalization(completionCandidates: completedFilePaths.count)
        let prefixCount = min(completionCandidateCount, state.pendingFilePaths.count)
        let retainedPrefix = state.pendingFilePaths.prefix(prefixCount).filter { path in
            completedFilePaths.contains(path)
                == false
        }
        state.pendingFilePaths.replaceSubrange(0..<prefixCount, with: retainedPrefix)
        // Finalize the selected prefix before moving its unfinished work behind every waiter,
        // including paths beyond this pass's 512-candidate limit.
        let servicedSurvivors = retainedPrefix.filter { servicedFilePaths.contains($0) }
        let servicedPrefixPaths = Set(servicedSurvivors)
        state.pendingFilePaths.removeAll { servicedPrefixPaths.contains($0) }
        state.pendingFilePaths.append(contentsOf: servicedSurvivors)
        let boundedDiscoveryIsComplete = !requiresBoundedDiscoveryCompletion
            || (Set(state.completedCurrentWindowRootPaths ?? []) == Set(state.rootPaths)
                && Set(state.completedCurrentWindowFlatRootPaths ?? []) == Set(state.rootPaths))
        let isComplete = boundedDiscoveryIsComplete
            && Set(state.completedRootPaths) == Set(state.rootPaths)
            && state.pendingFilePaths.isEmpty
            && state.legacyRecursivePendingRootPaths.isEmpty
        return isComplete && !retainCompletedStateForExactValidation ? nil : state
    }

    private static func completedCodexActiveLookbackPaths(
        scheduledFiles: [URL],
        pendingPaths: Set<String>,
        attemptedPaths: Set<String>,
        processedPaths: Set<String>,
        cache: CostUsageCache) -> Set<String>
    {
        Set(scheduledFiles.compactMap { fileURL -> String? in
            guard attemptedPaths.contains(fileURL.path) else { return nil }
            let resolvedPath = Self.codexResolvedPath(fileURL)
            guard pendingPaths.contains(resolvedPath) else { return nil }
            let metadata = Self.codexFileMetadata(fileURL: fileURL)
            if metadata.fileId == nil, !FileManager.default.fileExists(atPath: fileURL.path) {
                return resolvedPath
            }
            if processedPaths.contains(fileURL.path), cache.files[fileURL.path] == nil {
                return resolvedPath
            }
            guard let usage = cache.files[fileURL.path],
                  Self.completedCodexLogicalTargetSize(metadata: metadata, usage: usage) != nil
            else { return nil }
            return resolvedPath
        })
    }

    private static func listCodexSessionFilesFlat(root: URL, scanSinceKey: String, scanUntilKey: String) -> [URL] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root.resolvingSymlinksInPath(),
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var out: [URL] = []
        for item in items where item.pathExtension.lowercased() == "jsonl" {
            if let dayKey = Self.dayKeyFromFilename(item.lastPathComponent) {
                if !CostUsageDayRange.isInRange(dayKey: dayKey, since: scanSinceKey, until: scanUntilKey) {
                    continue
                }
            }
            out.append(item)
        }
        return out
    }

    private static func listCodexLegacySessionFilesRecursive(root: URL) -> [URL] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let resolvedRoot = root.resolvingSymlinksInPath()
        let rootPath = Self.codexPathKey(resolvedRoot)
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var out: [URL] = []
        while let item = enumerator.nextObject() as? URL {
            if Self.isCodexDatePartitionAncestor(item, rootPath: rootPath) {
                enumerator.skipDescendants()
                continue
            }
            guard item.pathExtension.lowercased() == "jsonl" else { continue }
            out.append(item)
        }
        return out
    }

    private static func isCodexDatePartitionAncestor(_ url: URL, rootPath: String) -> Bool {
        let path = Self.codexPathKey(standardizedPath: url.path)
        guard path.hasPrefix(rootPath + "/") else { return false }
        let relative = path.dropFirst(rootPath.count + 1)
        return !relative.contains("/") && Self.isDatePartitionComponent(String(relative), length: 4)
    }

    private static let codexFilenameDateRegex = try? NSRegularExpression(pattern: "(\\d{4}-\\d{2}-\\d{2})")

    private static func dayKeyFromFilename(_ filename: String) -> String? {
        guard let regex = self.codexFilenameDateRegex else { return nil }
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        guard let match = regex.firstMatch(in: filename, range: range) else { return nil }
        guard let matchRange = Range(match.range(at: 1), in: filename) else { return nil }
        return String(filename[matchRange])
    }

    struct CodexSessionMetadata: Codable, Equatable {
        let sessionId: String?
        let forkedFromId: String?
        let forkTimestamp: String?
        let projectPath: String?
        let isSubagentThread: Bool
        let subagentHistoryStartOrdinal: Int?
        var historyBaseThreadId: String?
        var requestSessionID: String?
        /// Codex records the ChatGPT account that created the thread; API-key sign-in has none.
        /// Optional so persisted replay buffers from earlier parsers still decode.
        var hasCreatorAccount: Bool?
    }

    struct CodexTurnContextMetadata: Codable, Equatable {
        let timestamp: String?
        let model: String?
        let cwd: String?
        let title: String?
        var turnID: String?
        var reasoningEffort: String?
    }

    struct CodexTokenCountRecord: Codable, Equatable {
        let timestamp: String
        let model: String?
        let turnID: String?
        let last: CostUsageCodexTotals?
        let total: CostUsageCodexTotals?
    }

    struct CodexRequestUsageRecord: Codable, Equatable {
        let timestamp: String
        let threadID: String
        let sessionID: String?
        let responseID: String
        let turnID: String?
        let model: String?
        let usage: CostUsageCodexTotals
        let threadTotal: CostUsageCodexTotals
        let turnTotal: CostUsageCodexTotals?
    }

    enum CodexFastLine: Codable, Equatable {
        case sessionMeta(CodexSessionMetadata)
        case turnContext(CodexTurnContextMetadata)
        case interAgentCommunication(triggerTurn: Bool)
        case threadSettingsApplied(priority: CodexNativePricingTier)
        case taskStarted(turnID: String?)
        case taskCompleted(CodexTurnPerformanceCompletion)
        case tokenCount(CodexTokenCountRecord)
        case tokenUsageRecord(CodexRequestUsageRecord)
        case invalidRequestUsage(CodexInvalidRequestUsage)
        /// Bare usage is counted immediately; replay only its effect on mirror adjacency.
        case mirrorBoundary

        var boundaryTokenCount: CodexTokenCountRecord? {
            switch self {
            case let .tokenCount(record): record
            case let .tokenUsageRecord(record):
                CodexTokenCountRecord(
                    timestamp: record.timestamp,
                    model: record.model,
                    turnID: record.turnID,
                    last: record.usage,
                    total: record.threadTotal)
            default: nil
            }
        }

        var requiresValidTimestamp: Bool {
            switch self {
            case .sessionMeta, .invalidRequestUsage, .mirrorBoundary:
                false
            case let .taskCompleted(completion):
                completion.completedAtUnixMs != nil
            case .turnContext, .interAgentCommunication, .threadSettingsApplied, .taskStarted, .tokenCount,
                 .tokenUsageRecord:
                true
            }
        }
    }

    struct CodexBufferedFastLine: Codable, Equatable {
        let lineIndex: Int
        let ordinal: Int?
        let endOffset: Int64?
        let line: CodexFastLine
        /// Only the original owned observation carries this evidence into deferred fork resolution.
        var ledgerMirror: CodexNearMirror?

        init(lineIndex: Int, ordinal: Int?, endOffset: Int64? = nil, line: CodexFastLine) {
            self.lineIndex = lineIndex
            self.ordinal = ordinal
            self.endOffset = endOffset
            self.line = line
        }
    }

    private static let codexJSONFieldCachedInputTokens = Array("cached_input_tokens".utf8)
    private static let codexJSONFieldCacheReadInputTokens = Array("cache_read_input_tokens".utf8)
    private static let codexJSONFieldId = Array("id".utf8)
    private static let codexJSONFieldInfo = Array("info".utf8)
    private static let codexJSONFieldInputTokens = Array("input_tokens".utf8)
    private static let codexJSONFieldLastTokenUsage = Array("last_token_usage".utf8)
    private static let codexJSONFieldModel = Array("model".utf8)
    private static let codexJSONFieldEffort = Array("effort".utf8)
    private static let codexJSONFieldModelName = Array("model_name".utf8)
    private static let codexJSONFieldOutputTokens = Array("output_tokens".utf8)
    private static let codexJSONFieldOrdinal = Array("ordinal".utf8)
    private static let codexJSONFieldReasoningOutputTokens = Array("reasoning_output_tokens".utf8)
    private static let codexJSONFieldPayload = Array("payload".utf8)
    private static let codexJSONFieldTimestamp = Array("timestamp".utf8)
    private static let codexJSONFieldTitle = Array("title".utf8)
    private static let codexJSONFieldName = Array("name".utf8)
    private static let codexJSONFieldTotalTokenUsage = Array("total_token_usage".utf8)
    private static let codexJSONFieldTriggerTurn = Array("trigger_turn".utf8)
    private static let codexJSONFieldTurnId = Array("turn_id".utf8)
    private static let codexJSONFieldTurnIdCamel = Array("turnId".utf8)
    private static let codexJSONFieldType = Array("type".utf8)
    private static let codexJSONFieldCwd = Array("cwd".utf8)
    private static let codexJSONFieldCurrentWorkingDirectory = Array("current_working_directory".utf8)
    private static let codexJSONFieldCurrentWorkingDirectoryCamel = Array("currentWorkingDirectory".utf8)

    static func codexModelEvidence(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func codexTurnContextModel(
        payloadModel: String?,
        payloadModelName: String?,
        infoModel: String?,
        infoModelName: String?) -> String?
    {
        var sawCandidate = false
        for candidate in [payloadModel, payloadModelName, infoModel, infoModelName] {
            guard let candidate else { continue }
            sawCandidate = true
            if let model = self.codexModelEvidence(candidate) {
                return model
            }
        }
        // nil means the context omitted every model field; an empty value explicitly clears stale context.
        return sawCandidate ? "" : nil
    }

    private static func codexForkParentId(from payload: [String: Any]?) -> String? {
        ["forked_from_id", "forkedFromId", "parent_session_id", "parentSessionId"].lazy
            .compactMap { Self.codexModelEvidence(payload?[$0] as? String) }.first
    }

    private static func codexHistoryBaseThreadId(from payload: [String: Any]?) -> String? {
        let historyBase = payload?["history_base"] as? [String: Any]
            ?? payload?["historyBase"] as? [String: Any]
        return ["thread_id", "threadId"].lazy.compactMap { Self.codexModelEvidence(historyBase?[$0] as? String) }.first
    }

    private static func codexIsSubagentThread(from payload: [String: Any]?) -> Bool {
        guard let payload else { return false }
        if let source = payload["source"] as? String {
            return source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "subagent"
        }
        if let source = payload["source"] as? [String: Any] {
            return source["subagent"] is String || source["subagent"] is [String: Any]
        }
        return false
    }

    private static func codexTurnID(from bytes: UnsafeBufferPointer<UInt8>, in payloadRange: Range<Int>) -> String? {
        func value(in range: Range<Int>) -> String? {
            for key in [self.codexJSONFieldTurnId, self.codexJSONFieldTurnIdCamel, self.codexJSONFieldId] {
                if let value = extractJSONByteStringField(key, from: bytes, in: range, atDepth: 1), !value.isEmpty {
                    return value
                }
            }
            return nil
        }
        return value(in: payloadRange)
            ?? extractJSONByteObjectField(self.codexJSONFieldInfo, from: bytes, in: payloadRange, atDepth: 1)
            .flatMap(value)
    }

    static func normalizedCodexProjectPath(_ rawPath: String?) -> String? {
        guard let rawPath = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty
        else { return nil }
        let expanded = (rawPath as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.path
    }

    private static func codexTotals(
        from bytes: UnsafeBufferPointer<UInt8>,
        in objectRange: Range<Int>?) -> CostUsageCodexTotals?
    {
        guard let objectRange else { return nil }
        func integer(_ field: [UInt8]) -> Int? {
            Self.extractJSONByteIntField(field, from: bytes, in: objectRange, atDepth: 1)
        }
        let output = max(0, integer(Self.codexJSONFieldOutputTokens) ?? 0)
        return CostUsageCodexTotals(
            input: max(0, integer(Self.codexJSONFieldInputTokens) ?? 0),
            cached: max(0, max(
                integer(Self.codexJSONFieldCachedInputTokens) ?? 0,
                integer(Self.codexJSONFieldCacheReadInputTokens) ?? 0)),
            output: output,
            reasoning: integer(Self.codexJSONFieldReasoningOutputTokens).map { min(max(0, $0), output) })
    }

    private static func parseCodexFastLine(_ bytes: Data) -> CodexFastLine? {
        bytes.withUnsafeBytes { rawBytes in
            let buffer = rawBytes.bindMemory(to: UInt8.self)
            let root = 0..<buffer.count
            func object(_ field: [UInt8], in range: Range<Int>?) -> Range<Int>? {
                range.flatMap { Self.extractJSONByteObjectField(field, from: buffer, in: $0, atDepth: 1) }
            }
            func string(_ field: [UInt8], in range: Range<Int>?, allowingEmpty: Bool = false) -> String? {
                guard let range else { return nil }
                if allowingEmpty {
                    return Self.extractJSONByteStringFieldAllowingEmpty(field, from: buffer, in: range, atDepth: 1)
                }
                return Self.extractJSONByteStringField(field, from: buffer, in: range, atDepth: 1)
            }
            guard let type = string(Self.codexJSONFieldType, in: root) else { return nil }
            let payload = object(Self.codexJSONFieldPayload, in: root)
            let timestamp = string(Self.codexJSONFieldTimestamp, in: root)
            let info = object(Self.codexJSONFieldInfo, in: payload)
            switch type {
            case "session_meta", "token_usage_record":
                // Ownership has one decoder for compact and fallback JSON, including escaped field names.
                guard let decoded = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
                else { return nil }
                return Self.codexLine(from: decoded)
            case "turn_context":
                return .turnContext(CodexTurnContextMetadata(
                    timestamp: timestamp,
                    model: Self.codexTurnContextModel(
                        payloadModel: string(Self.codexJSONFieldModel, in: payload, allowingEmpty: true),
                        payloadModelName: string(Self.codexJSONFieldModelName, in: payload, allowingEmpty: true),
                        infoModel: string(Self.codexJSONFieldModel, in: info, allowingEmpty: true),
                        infoModelName: string(Self.codexJSONFieldModelName, in: info, allowingEmpty: true)),
                    cwd: string(Self.codexJSONFieldCwd, in: payload)
                        ?? string(Self.codexJSONFieldCurrentWorkingDirectory, in: payload)
                        ?? string(Self.codexJSONFieldCurrentWorkingDirectoryCamel, in: payload),
                    title: string(Self.codexJSONFieldTitle, in: payload)
                        ?? string(Self.codexJSONFieldName, in: payload),
                    turnID: payload.flatMap { Self.codexTurnID(from: buffer, in: $0) },
                    reasoningEffort: payload.flatMap {
                        Self.extractJSONByteStringField(
                            Self.codexJSONFieldEffort,
                            from: buffer,
                            in: $0,
                            atDepth: 1,
                            allowingEscapedKeys: true)
                    }))
            case "inter_agent_communication_metadata":
                guard let payload,
                      let triggerTurn = Self.extractJSONByteBoolField(
                          Self.codexJSONFieldTriggerTurn, from: buffer, in: payload, atDepth: 1)
                else { return nil }
                return .interAgentCommunication(triggerTurn: triggerTurn)
            case "event_msg":
                guard let payload, let payloadType = string(Self.codexJSONFieldType, in: payload)
                else { return nil }
                let turnID = Self.codexTurnID(from: buffer, in: payload)
                if payloadType == "thread_settings_applied" || payloadType == "task_complete" {
                    guard let decoded = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
                    else { return nil }
                    return Self.codexLine(from: decoded)
                }
                if payloadType == "task_started" { return .taskStarted(turnID: turnID) }
                guard payloadType == "token_count", let timestamp, let info else { return nil }
                return .tokenCount(CodexTokenCountRecord(
                    timestamp: timestamp,
                    model: Self.codexModelEvidence(string(Self.codexJSONFieldModel, in: info))
                        ?? Self.codexModelEvidence(string(Self.codexJSONFieldModelName, in: info))
                        ?? Self.codexModelEvidence(string(Self.codexJSONFieldModel, in: payload))
                        ?? Self.codexModelEvidence(string(Self.codexJSONFieldModel, in: root)),
                    turnID: turnID,
                    last: Self.codexTotals(from: buffer, in: object(Self.codexJSONFieldLastTokenUsage, in: info)),
                    total: Self.codexTotals(from: buffer, in: object(Self.codexJSONFieldTotalTokenUsage, in: info))))
            default:
                return nil
            }
        }
    }

    private static func codexLine(from object: [String: Any]) -> CodexFastLine? {
        if let metadata = codexSessionMetadata(from: object) { return .sessionMeta(metadata) }
        let payload = object["payload"] as? [String: Any] ?? [:]
        guard let timestamp = object["timestamp"] as? String,
              Self.dayKeyFromTimestamp(timestamp) ?? Self.dayKeyFromParsedISO(timestamp) != nil
        else {
            // Invalid timestamps still prove that a known owned turn has incomplete usage or timing.
            // These markers never enter the billing ledger.
            if object["type"] as? String == "token_usage_record" {
                return Self.codexRejectedRequestUsage(payload, timestamp: object["timestamp"] as? String)
                    .map(CodexFastLine.invalidRequestUsage)
            }
            if object["type"] as? String == "event_msg", payload["type"] as? String == "task_complete" {
                return Self.codexTurnCompletion(
                    payload: payload,
                    timestamp: object["timestamp"] as? String ?? "").map(CodexFastLine.taskCompleted)
            }
            return nil
        }
        let info = payload["info"] as? [String: Any]
        switch object["type"] as? String {
        case "token_usage_record":
            if let record = Self.codexRequestUsageRecord(from: object) { return .tokenUsageRecord(record) }
            return Self.codexRejectedRequestUsage(payload, timestamp: timestamp).map(CodexFastLine.invalidRequestUsage)
        case "inter_agent_communication_metadata":
            return .interAgentCommunication(triggerTurn: payload["trigger_turn"] as? Bool == true)
        case "turn_context":
            return .turnContext(CodexTurnContextMetadata(
                timestamp: timestamp,
                model: Self.codexTurnContextModel(
                    payloadModel: payload["model"] as? String,
                    payloadModelName: payload["model_name"] as? String,
                    infoModel: info?["model"] as? String,
                    infoModelName: info?["model_name"] as? String),
                cwd: payload["cwd"] as? String
                    ?? payload["current_working_directory"] as? String
                    ?? payload["currentWorkingDirectory"] as? String,
                title: payload["title"] as? String ?? payload["name"] as? String,
                turnID: Self.codexTurnID(from: payload),
                reasoningEffort: payload["effort"] as? String))
        case "event_msg":
            if payload["type"] as? String == "thread_settings_applied" {
                let settings = payload["thread_settings"] as? [String: Any]
                let suppliedTier = settings?["service_tier"]
                let tier: CodexNativePricingTier = switch Self.codexModelEvidence(suppliedTier as? String) {
                case "default": .standard
                case "priority": .priority
                case "ultrafast": .ultrafast
                default: settings != nil && suppliedTier == nil ? .standard : .unknown
                }
                return .threadSettingsApplied(priority: tier)
            }
            if payload["type"] as? String == "task_started" {
                return .taskStarted(turnID: Self.codexTurnID(from: payload))
            }
            if payload["type"] as? String == "task_complete" {
                return Self.codexTurnCompletion(payload: payload, timestamp: timestamp).map(CodexFastLine.taskCompleted)
            }
            guard payload["type"] as? String == "token_count" else { return nil }
            func totals(_ usage: [String: Any]) -> CostUsageCodexTotals {
                func integer(_ key: String) -> Int { max(0, (usage[key] as? NSNumber)?.intValue ?? 0) }
                let output = integer("output_tokens")
                return CostUsageCodexTotals(
                    input: integer("input_tokens"),
                    cached: max(integer("cached_input_tokens"), integer("cache_read_input_tokens")),
                    output: output,
                    reasoning: (usage["reasoning_output_tokens"] as? NSNumber)
                        .map { min(max(0, $0.intValue), output) })
            }
            return .tokenCount(CodexTokenCountRecord(
                timestamp: timestamp,
                model: Self.codexModelEvidence(info?["model"] as? String)
                    ?? Self.codexModelEvidence(info?["model_name"] as? String)
                    ?? Self.codexModelEvidence(payload["model"] as? String)
                    ?? Self.codexModelEvidence(object["model"] as? String),
                turnID: Self.codexTurnID(from: payload),
                last: (info?["last_token_usage"] as? [String: Any]).map(totals),
                total: (info?["total_token_usage"] as? [String: Any]).map(totals)))
        default:
            return nil
        }
    }

    /// Extracts usage from non-event rollout lines (one-shot codex exec / headless output).
    /// Only the four canonical response envelopes are inspected so arbitrary prompt text cannot
    /// be misread as token data.
    private static func codexBareUsage(
        from obj: [String: Any]) -> (totals: CostUsageCodexTotals, model: String?)?
    {
        let containers = [
            obj["usage"] as? [String: Any],
            (obj["data"] as? [String: Any]).flatMap { $0["usage"] as? [String: Any] },
            (obj["result"] as? [String: Any]).flatMap { $0["usage"] as? [String: Any] },
            (obj["response"] as? [String: Any]).flatMap { $0["usage"] as? [String: Any] },
        ]

        guard let usage = containers.compactMap(\.self).first,
              let inputTokens = Self.codexBareUsageInt(
                  usage, keys: ["input_tokens", "prompt_tokens", "input"]),
              let outputTokens = Self.codexBareUsageInt(
                  usage, keys: ["output_tokens", "completion_tokens", "output"])
        else { return nil }

        let cachedTokens = Self.codexBareUsageInt(
            usage, keys: ["cached_input_tokens", "cache_read_input_tokens", "cached_tokens"]) ?? 0
        let billedInput = max(0, inputTokens - cachedTokens)
        guard billedInput > 0 || outputTokens > 0 || cachedTokens > 0 else { return nil }

        func modelEvidence(_ container: [String: Any]?) -> String? {
            Self.codexModelEvidence(container?["model"] as? String)
                ?? Self.codexModelEvidence(container?["model_name"] as? String)
        }

        return (
            CostUsageCodexTotals(
                input: billedInput,
                cached: cachedTokens,
                output: outputTokens,
                reasoning: nil),
            modelEvidence(obj) ?? (obj["data"] as? [String: Any]).flatMap(modelEvidence))
    }

    private static func codexRequestUsageRecord(from object: [String: Any]) -> CodexRequestUsageRecord? {
        guard let payload = object["payload"] as? [String: Any],
              let threadID = codexModelEvidence(payload["thread_id"] as? String),
              let responseID = codexModelEvidence(payload["response_id"] as? String),
              let timestamp = object["timestamp"] as? String,
              let usage = (payload["usage"] as? [String: Any]).flatMap(codexRequestUsage),
              let total = (payload["thread_token_usage"] as? [String: Any]).flatMap(codexRequestUsage),
              codexTotalsAtLeast(total, usage)
        else { return nil }
        let sessionID = Self.codexModelEvidence(payload["session_id"] as? String)
        guard payload["session_id"] == nil || sessionID != nil else { return nil }
        let turnTotal = (payload["turn_token_usage"] as? [String: Any]).flatMap(Self.codexRequestUsage)
        return CodexRequestUsageRecord(
            timestamp: timestamp,
            threadID: threadID,
            sessionID: sessionID,
            responseID: responseID,
            turnID: Self.codexTurnID(from: payload),
            model: Self.codexModelEvidence(payload["model"] as? String),
            usage: usage,
            threadTotal: total,
            turnTotal: turnTotal.flatMap { Self.codexTotalsAtLeast($0, usage) ? $0 : nil })
    }

    private static func codexRejectedRequestUsage(
        _ payload: [String: Any],
        timestamp: String?) -> CodexInvalidRequestUsage?
    {
        guard let threadID = codexModelEvidence(payload["thread_id"] as? String) else { return nil }
        let sessionID = Self.codexModelEvidence(payload["session_id"] as? String)
        guard payload["session_id"] == nil || sessionID != nil else { return nil }
        return CodexInvalidRequestUsage(
            threadID: threadID,
            sessionID: sessionID,
            turnID: Self.codexTurnID(from: payload),
            timestamp: timestamp,
            responseID: Self.codexModelEvidence(payload["response_id"] as? String))
    }

    private static func codexRequestUsage(_ usage: [String: Any]) -> CostUsageCodexTotals? {
        func integer(_ key: String, defaultValue: Int? = nil) -> Int? {
            guard let value = usage[key] else { return defaultValue }
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue >= 0,
                  number.doubleValue < Double(Int.max),
                  number.doubleValue.rounded(.towardZero) == number.doubleValue
            else { return nil }
            return number.intValue
        }
        guard let input = integer("input_tokens"), let output = integer("output_tokens"),
              let cached = integer("cached_input_tokens", defaultValue: 0), cached <= input,
              let reasoning = integer("reasoning_output_tokens", defaultValue: 0), reasoning <= output,
              !input.addingReportingOverflow(output).overflow
        else { return nil }
        return CostUsageCodexTotals(input: input, cached: cached, output: output, reasoning: reasoning)
    }

    private static func codexBareUsageInt(_ dict: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let number = dict[key] as? NSNumber {
                return max(0, number.intValue)
            }
        }
        return nil
    }

    private static func codexFastLineTimestampValidity(_ bytes: Data) -> Bool? {
        let timestamp = bytes.withUnsafeBytes { rawBytes in
            let rawBuffer = rawBytes.bindMemory(to: UInt8.self)
            guard !rawBuffer.isEmpty else { return nil as String? }
            return Self.extractJSONByteStringField(
                Self.codexJSONFieldTimestamp,
                from: rawBuffer,
                in: 0..<rawBuffer.count,
                atDepth: 1)
        }
        guard let timestamp else { return nil }
        return (Self.dayKeyFromTimestamp(timestamp) ?? Self.dayKeyFromParsedISO(timestamp)) != nil
    }

    private static func codexLineOrdinal(_ bytes: Data) -> Int? {
        bytes.withUnsafeBytes { rawBytes in
            let rawBuffer = rawBytes.bindMemory(to: UInt8.self)
            guard !rawBuffer.isEmpty else { return nil }
            return Self.extractJSONByteIntField(
                Self.codexJSONFieldOrdinal,
                from: rawBuffer,
                in: 0..<rawBuffer.count,
                atDepth: 1)
        }
    }

    static func parseCodexSessionIdentifier(
        fileURL: URL,
        checkCancellation: CancellationCheck? = nil) throws -> String?
    {
        try self.parseCodexSessionMetadata(fileURL: fileURL, checkCancellation: checkCancellation)?.sessionId
    }

    static let codexSessionMetadataMaxLineBytes = 256 * 1024

    private static func codexSessionMetadata(from obj: [String: Any]) -> CodexSessionMetadata? {
        guard obj["type"] as? String == "session_meta" else { return nil }
        let payload = obj["payload"] as? [String: Any]
        // The shared tree's session_id may differ from the rollout/thread id.
        let sessionId = [
            payload?["id"], obj["id"], payload?["session_id"], payload?["sessionId"],
            obj["session_id"], obj["sessionId"],
        ].compactMap { $0 as? String }.first { !$0.isEmpty }
        return CodexSessionMetadata(
            sessionId: sessionId,
            forkedFromId: Self.codexForkParentId(from: payload),
            forkTimestamp: payload?["timestamp"] as? String ?? obj["timestamp"] as? String,
            projectPath: Self.normalizedCodexProjectPath(payload?["cwd"] as? String),
            isSubagentThread: Self.codexIsSubagentThread(from: payload),
            subagentHistoryStartOrdinal: (payload?["subagent_history_start_ordinal"] as? NSNumber)?.intValue,
            historyBaseThreadId: Self.codexHistoryBaseThreadId(from: payload),
            requestSessionID: payload?["session_id"] as? String,
            hasCreatorAccount: (payload?["creator_account_id"] as? String)
                .map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false)
    }

    private static func parseCodexSessionMetadata(
        fileURL: URL,
        checkCancellation: CancellationCheck? = nil) throws -> CodexSessionMetadata?
    {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            self.log.warning(
                "Codex cost usage failed to open session file for session id parsing",
                metadata: ["path": fileURL.path, "error": error.localizedDescription])
            return nil
        }
        defer { try? handle.close() }

        var buffer = Data()
        var discardingOversizedLine = false

        func parseSessionMetadata(from lineData: Data) -> CodexSessionMetadata? {
            guard !lineData.isEmpty else { return nil }
            return autoreleasepool {
                guard let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any]
                else { return nil }
                return Self.codexSessionMetadata(from: obj)
            }
        }

        do {
            var matchedMetadata: CodexSessionMetadata?
            while true {
                let reachedEOF = try autoreleasepool { () throws -> Bool in
                    guard let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty else {
                        return true
                    }
                    try checkCancellation?()

                    var segmentStart = chunk.startIndex
                    while segmentStart < chunk.endIndex {
                        let newlineIndex = chunk[segmentStart...].firstIndex(of: 0x0A)
                        let segmentEnd = newlineIndex ?? chunk.endIndex

                        if !discardingOversizedLine {
                            let segmentCount = chunk.distance(from: segmentStart, to: segmentEnd)
                            let remainingBytes = Self.codexSessionMetadataMaxLineBytes - buffer.count
                            if segmentCount <= remainingBytes {
                                buffer.append(contentsOf: chunk[segmentStart..<segmentEnd])
                            } else {
                                // Release the retained prefix immediately. The buffer never exceeds the line limit.
                                buffer.removeAll(keepingCapacity: false)
                                discardingOversizedLine = true
                            }
                        }

                        guard let newlineIndex else { break }
                        if !discardingOversizedLine,
                           let metadata = parseSessionMetadata(from: buffer)
                        {
                            matchedMetadata = metadata
                            break
                        }
                        buffer.removeAll(keepingCapacity: true)
                        discardingOversizedLine = false
                        segmentStart = chunk.index(after: newlineIndex)
                    }

                    return false
                }
                if let matchedMetadata {
                    return matchedMetadata
                }
                if reachedEOF {
                    break
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            self.log.warning(
                "Codex cost usage failed while reading session file for session id parsing",
                metadata: ["path": fileURL.path, "error": error.localizedDescription])
            return nil
        }

        if !discardingOversizedLine,
           let metadata = parseSessionMetadata(from: buffer)
        {
            return metadata
        }
        return nil
    }

    static func codexFileIsSubagentThread(
        fileURL: URL,
        checkCancellation: CancellationCheck? = nil) throws -> Bool
    {
        try self.parseCodexSessionMetadata(
            fileURL: fileURL,
            checkCancellation: checkCancellation)?.isSubagentThread == true
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func parseCodexFileCancellable(
        fileURL: URL,
        range: CostUsageDayRange,
        startOffset: Int64 = 0,
        initialModel: String? = nil,
        initialSessionID: String? = nil,
        initialTotals: CostUsageCodexTotals? = nil,
        initialRawTotalsBaseline: CostUsageCodexTotals? = nil,
        initialRawTotalsWatermark: CostUsageCodexTotals? = nil,
        initialSeenRawTotals: [CostUsageCodexTotals] = [],
        initialHasDivergentTotals: Bool = false,
        initialHasInterleavedTotals: Bool = false,
        initialCodexTurnID: String? = nil,
        initialCodexUsageRowIndex: Int = 0,
        initialBufferedSubagentLines: [CodexBufferedFastLine]? = nil,
        initialBufferedUnresolvedForkLines: [CodexBufferedFastLine]? = nil,
        initialJSONLResumeState: CostUsageJsonl.ResumeState? = nil,
        initialForkAccountingState: CodexForkAccountingState? = nil,
        initialRequestLedgerState: CodexRequestLedgerState? = nil,
        initialRequestLedgerRows: [CodexUsageRow] = [],
        scanTargetSize: Int64? = nil,
        maxBytesToRead: Int64? = nil,
        shouldStopReading: ((Int64) -> Bool)? = nil,
        inheritedTotalsResolver: ((String, String) throws -> CodexForkBaseline)? = nil,
        ownedRequestObserver: ((CodexRequestUsageRecord, String, CodexRequestPricingEvidence) -> Void)? = nil,
        rejectedRequestObserver: ((CodexInvalidRequestUsage) -> Void)? = nil,
        scanIssueObserver: (() -> Void)? = nil,
        checkCancellation: CancellationCheck? = nil) throws -> CodexParseResult
    {
        var currentModel = initialModel
        var previousTotals = initialTotals
        var sessionId = initialForkAccountingState?.metadata.sessionId ?? initialSessionID
        var forkedFromId = initialForkAccountingState?.metadata.forkedFromId
        var historyBaseThreadId = initialForkAccountingState?.metadata.historyBaseThreadId
        var projectPath = initialForkAccountingState?.metadata.projectPath
        var isSubagentThread = false
        var didCaptureLeafMetadata = sessionId != nil
        var forkTimestamp = initialForkAccountingState?.metadata.forkTimestamp
        var subagentHistoryStartOrdinal: Int?
        var subagentCounterSemantics: CodexSubagentCounterSemantics?
        var usesLocalSubagentBoundary = false
        var candidateBoundaryDependsOnParentTotals = false
        var parentConfirmedLocalBoundary = false
        var suppressUnownedCopiedPrefix = false
        var codexSession = CostUsageCodexSessionMetadata(
            sessionId: sessionId,
            forkedFromId: forkedFromId,
            cwd: projectPath,
            title: nil,
            startedAtUnixMs: nil,
            latestActivityUnixMs: nil)
        var inheritedTotals = initialForkAccountingState?.inheritedTotals
        var remainingInheritedTotals = initialForkAccountingState?.remainingInheritedTotals
        var forkBaselineResolved = initialForkAccountingState != nil
        var hasUnresolvedForkBaseline = false
        var currentTurnID = initialCodexTurnID
        var codexUsageRowIndex = initialCodexUsageRowIndex
        var rawTotalsBaseline = initialRawTotalsBaseline ?? initialTotals
        var sawDivergentTotals = initialHasDivergentTotals
        var tracker = CodexTotalsTracker(
            watermark: initialRawTotalsWatermark ?? initialRawTotalsBaseline ?? initialTotals,
            seenRawTotals: initialSeenRawTotals,
            sawInterleavedTotals: initialHasInterleavedTotals)
        var deferredError: Error?

        var days: [String: [String: [Int]]] = [:]
        var rows: [CodexUsageRow] = []
        var rowSourceEndOffsets: [Int: Int64] = [:]
        var tokenSnapshots: [CostUsageCodexTokenSnapshot] = []
        var lastAcceptedTokenTimestamp: String?
        var requestLedger = initialRequestLedgerState ?? CodexRequestLedgerState()
        var nativeThreadTier: CodexNativePricingTier?
        // A nil value is a started turn without a record; a missing key is an unobserved turn.
        var nativeTiersByTurn: [String: CodexNativePricingTier?] = [:]
        var pendingTierTurn: String?
        var replacedLegacyRowIndices: Set<Int> = []
        var ledgerLegacyPricingKeys: [Int: CodexSourcePricingKey] = [:]
        let retainedRows = Dictionary(initialRequestLedgerRows.compactMap { row in
            row.eventIndex.map { ($0, row) }
        }, uniquingKeysWith: { first, _ in first })

        func mirrorKey(
            turnID: String?,
            usage: CostUsageCodexTotals?,
            total: CostUsageCodexTotals?,
            timestamp: String?) -> String
        {
            var components: [String] = [
                turnID ?? "",
                usage.map { String($0.input) } ?? "",
                usage.map { String($0.cached) } ?? "",
                usage.map { String($0.output) } ?? "",
                usage.map { String($0.reasoning ?? 0) } ?? "",
            ]
            components.append(total.map { String($0.input) } ?? "")
            components.append(total.map { String($0.cached) } ?? "")
            components.append(total.map { String($0.output) } ?? "")
            components.append(timestamp ?? "")
            return components.joined(separator: "\u{1F}")
        }

        func adjacentMirrorKeys(
            turnID: String?,
            usage: CostUsageCodexTotals,
            total: CostUsageCodexTotals?,
            timestamp: String) -> Set<String>
        {
            var keys: Set<String> = [mirrorKey(turnID: turnID, usage: usage, total: nil, timestamp: timestamp)]
            // The counter alias deliberately omits time; request size alone never establishes a mirror.
            if let total { keys.insert(mirrorKey(turnID: turnID, usage: usage, total: total, timestamp: nil)) }
            return keys
        }

        func nearMirror(
            turnID: String?,
            usage: CostUsageCodexTotals,
            total: CostUsageCodexTotals?,
            previous: CostUsageCodexTotals?,
            timestamp: String) -> CodexNearMirror?
        {
            guard let timestampMs = unixMilliseconds(from: timestamp) else { return nil }
            // Keep counter evidence without a turn, but never match such observations by size and time.
            let key = turnID.flatMap { turn in
                turn.isEmpty ? nil : [turn, String(usage.input), String(usage.cached), String(usage.output)]
                    .joined(separator: "\u{1F}")
            }
            let advance: CodexNearMirror.CounterAdvance
            if let previous, let total {
                let delta = [
                    total.input - previous.input,
                    total.cached - previous.cached,
                    total.output - previous.output,
                ]
                let expected = [usage.input, usage.cached, usage.output]
                advance = delta == expected ? .exact :
                    (zip(delta, expected).contains { $0 > $1 } ? .intervening : .bounded)
            } else {
                advance = .unknown
            }
            return CodexNearMirror(key: key, timestampMs: timestampMs, counterAdvance: advance)
        }

        func observeLegacyMirror(
            usage: CostUsageCodexTotals?,
            turnID: String?,
            total: CostUsageCodexTotals?,
            timestamp: String)
            -> (snapshot: String, adjacent: Set<String>, near: CodexNearMirror?, owningResponseID: String?)?
        {
            guard let usage else { return nil }
            let snapshot = mirrorKey(turnID: turnID, usage: usage, total: total, timestamp: timestamp)
            let adjacent = adjacentMirrorKeys(turnID: turnID, usage: usage, total: total, timestamp: timestamp)
            let near = nearMirror(
                turnID: turnID,
                usage: usage,
                total: total,
                previous: requestLedger.lastLegacyTotal,
                timestamp: timestamp)
            let owningResponseID = requestLedger.beginLegacyObservation(
                keys: adjacent,
                snapshot: snapshot,
                near: near)
            return (snapshot, adjacent, near, owningResponseID)
        }

        func handleRequestLedger(
            _ record: CodexRequestUsageRecord,
            endOffset: Int64?,
            deferredMirror: CodexNearMirror?) -> CodexNearMirror?
        {
            guard !suppressUnownedCopiedPrefix, record.threadID == sessionId,
                  record.sessionID == nil || record.sessionID == (requestLedger.sessionID ?? sessionId),
                  let day = Self.dayKeyFromTimestamp(record.timestamp, calendar: range.calendar)
                  ?? Self.dayKeyFromParsedISO(record.timestamp, calendar: range.calendar)
            else { return nil }
            let usage = record.usage
            let responseID = record.responseID
            let timestamp = record.timestamp
            let turnID = record.turnID ?? currentTurnID ?? requestLedger.activeTurnID
            var keys = [
                mirrorKey(turnID: turnID, usage: usage, total: record.threadTotal, timestamp: timestamp),
                mirrorKey(turnID: turnID, usage: usage, total: nil, timestamp: timestamp),
            ]
            if let turnTotal = record.turnTotal {
                keys.append(mirrorKey(turnID: turnID, usage: usage, total: turnTotal, timestamp: timestamp))
            }
            // Explicit exports retain contradictory owned observations before replay suppression.
            let model = record.model
                ?? turnID.flatMap { requestLedger.turnModels[$0] }
                ?? (turnID == currentTurnID || turnID == requestLedger.activeTurnID
                    ? Self.codexModelEvidence(currentModel) : nil)
                ?? CostUsagePricing.codexUnattributedModel
            if pendingTierTurn == turnID { pendingTierTurn = nil }
            ownedRequestObserver?(record, model, CodexRequestPricingEvidence(
                turnID: turnID,
                nativeTier: turnID.map { nativeTiersByTurn[$0] ?? .unknown } ?? nativeThreadTier,
                hasCreatorAccount: codexSession.hasCreatorAccount == true))
            // Identity, rather than cumulative counters, proves that a reset is a new request.
            // Copied parent records fail the ownership check above even if the parent is unavailable.
            let isReplay = requestLedger.responseIDs.contains(responseID)
            let mirror = keys.first(where: { requestLedger.legacyRowIndices[$0] != nil })
            let adjacentKeys = adjacentMirrorKeys(
                turnID: turnID, usage: usage, total: record.threadTotal, timestamp: timestamp)
            // A verbatim copy cannot discard an original observation still awaiting its mirror.
            let pendingOriginal = requestLedger.pendingLedgerResponseID == responseID
                && requestLedger.pendingLedgerMirrors == adjacentKeys ? requestLedger.pendingLedgerNearMirror : nil
            let near = isReplay ? deferredMirror ?? pendingOriginal : nearMirror(
                turnID: turnID,
                usage: usage,
                total: record.threadTotal,
                previous: requestLedger.lastLedgerTotal,
                timestamp: timestamp)
            // Only original observations advance the ledger counter, including their deferred processing.
            if !isReplay || deferredMirror != nil { requestLedger.lastLedgerTotal = record.threadTotal }
            // A token_count written before its ledger record pairs only inside the window; the distinct-request
            // protection for equal sizes depends on that order.
            // A replay is already counted, so it never claims a different request by size and time alone.
            let matchesAdjacent = requestLedger.pendingLegacyMirrors?.isDisjoint(with: adjacentKeys) == false
                || near?.matches(requestLedger.pendingLegacyNearMirror) == true
            let adjacentIndex = matchesAdjacent ? requestLedger.pendingLegacyRowIndex : nil
            let mirrorIndex = mirror.flatMap { requestLedger.legacyRowIndices[$0] } ?? adjacentIndex
            let hasMirror = mirrorIndex != nil
            requestLedger.clearPendingMirrors()
            requestLedger.pendingLedgerMirrors = hasMirror ? nil : adjacentKeys
            requestLedger.pendingLedgerResponseID = hasMirror ? nil : responseID
            requestLedger.pendingLedgerNearMirror = hasMirror ? nil : near
            // Only the original observation (including a verbatim duplicate) can donate saved legacy pricing.
            let ownsPricing = !isReplay || (rows.last { $0.responseID == responseID }
                ?? retainedRows.values.first { $0.responseID == responseID })?.requestMirrorKeys?.first == keys.first
            requestLedger.pendingLedgerPricingResponseID = !hasMirror && ownsPricing ? responseID : nil
            let legacyRow = mirrorIndex.flatMap { index in
                rows.first(where: { $0.eventIndex == index }) ?? retainedRows[index]
            }
            if let legacyRow {
                keys.append(contentsOf: legacyRow.requestMirrorKeys ?? [])
            }
            let base = requestLedger.countedUsage ?? .init(input: 0, cached: 0, output: 0)
            if !isReplay {
                guard !base.input.addingReportingOverflow(usage.input).overflow,
                      !base.cached.addingReportingOverflow(usage.cached).overflow,
                      !base.output.addingReportingOverflow(usage.output).overflow,
                      !Self.codexAddTotals(base, usage).input.addingReportingOverflow(
                          Self.codexAddTotals(base, usage).output).overflow
                else { return nil }
            }
            if !hasUnresolvedForkBaseline { requestLedger.rememberMirrors(keys, responseID: responseID) }
            requestLedger.responseIDs.insert(responseID)

            if let index = mirrorIndex, let legacy = legacyRow {
                requestLedger.legacyRowIndices = requestLedger.legacyRowIndices.filter { $0.value != index }
                replacedLegacyRowIndices.insert(index)
                if rows.contains(where: { $0.eventIndex == index }) {
                    add(
                        dayKey: legacy.day,
                        model: legacy.model,
                        input: -legacy.input,
                        cached: -legacy.cached,
                        output: -legacy.output)
                    rows.removeAll { $0.eventIndex == index }
                    rowSourceEndOffsets.removeValue(forKey: index)
                }
            }
            defer {
                if let legacyRow {
                    rememberMirroredLegacyPricingKey(
                        responseID: responseID,
                        legacyRow: legacyRow,
                        mirror: (keys[0], ownsPricing ? responseID : nil))
                }
            }
            // Borrowed pending evidence must not become a replay record's own persisted evidence.
            guard !isReplay else { return deferredMirror }
            if let turnID {
                if requestLedger.turnPerformance == nil { requestLedger.turnPerformance = [:] }
                var performance = requestLedger.turnPerformance?[turnID] ?? CodexTurnPerformanceState()
                performance.reportedOutputTokens = record.turnTotal?.output
                requestLedger.turnPerformance?[turnID] = performance
            }
            requestLedger.countedUsage = Self.codexAddTotals(base, usage)
            appendUsage(
                usage,
                day: day,
                model: model,
                timestamp: timestamp,
                turnID: turnID,
                responseID: responseID,
                mirrorKeys: keys,
                retainedPricing: legacyRow,
                endOffset: endOffset)
            observeTimestamp(timestamp)
            lastAcceptedTokenTimestamp = timestamp
            return near
        }

        /// An older parser saved this mirrored token_count observation as its own row. Keep its key on the
        /// ledger row that owns the request so a parser upgrade can recover that row's saved pricing.
        func rememberMirroredLegacyPricingKey(
            responseID: String,
            legacyRow: CodexUsageRow,
            mirror: (snapshot: String, owningResponseID: String?))
        {
            // A bounded slice can end between the ledger row and this mirror; the ledger row is then retained.
            guard let ledger = rows.last(where: { $0.responseID == responseID })
                ?? retainedRows.values.first(where: { $0.responseID == responseID }),
                let ledgerIndex = ledger.eventIndex, ledger.model == legacyRow.model,
                let legacyKey = CodexSourcePricingKey(legacyRow)
            else { return }
            guard mirror.owningResponseID == responseID
                || ledger.requestMirrorKeys?.contains(mirror.snapshot) == true else { return }
            ledgerLegacyPricingKeys[ledgerIndex] = legacyKey
        }

        func add(dayKey: String, model: String, input: Int, cached: Int, output: Int) {
            guard CostUsageDayRange.isInRange(dayKey: dayKey, since: range.scanSinceKey, until: range.scanUntilKey)
            else { return }
            let normModel = CostUsagePricing.normalizeCodexModel(model)

            var dayModels = days[dayKey] ?? [:]
            var packed = dayModels[normModel] ?? [0, 0, 0]
            packed[0] = (packed[safe: 0] ?? 0) + input
            packed[1] = (packed[safe: 1] ?? 0) + cached
            packed[2] = (packed[safe: 2] ?? 0) + output
            dayModels[normModel] = packed
            days[dayKey] = dayModels
        }

        @discardableResult
        func appendUsage(
            _ usage: CostUsageCodexTotals,
            day: String,
            model: String,
            timestamp: String?,
            turnID: String?,
            responseID: String? = nil,
            mirrorKeys: [String]? = nil,
            retainedPricing: CodexUsageRow? = nil,
            endOffset: Int64? = nil) -> Int
        {
            let index = codexUsageRowIndex
            codexUsageRowIndex += 1
            let normalizedModel = CostUsagePricing.normalizeCodexModel(model)
            add(dayKey: day, model: normalizedModel, input: usage.input, cached: usage.cached, output: usage.output)
            guard CostUsageDayRange.isInRange(dayKey: day, since: range.scanSinceKey, until: range.scanUntilKey)
            else { return index }
            // A typed mirror changes request identity, not the matching row's saved billing evidence.
            let pricing = retainedPricing.flatMap { $0.model == normalizedModel ? $0 : nil }
            let isPriority = requestLedger.priorityTurnIDs?.contains(turnID ?? "") == true
            let observedMode: String? = if requestLedger.ultrafastTurnIDs?.contains(turnID ?? "") == true {
                "ultrafast"
            } else if isPriority {
                "priority"
            } else if requestLedger.resumedTurnPriority == false,
                      turnID == (currentTurnID ?? requestLedger.activeTurnID)
            {
                "standard"
            } else {
                nil
            }
            rows.append(CodexUsageRow(
                day: day,
                model: normalizedModel,
                rawModel: model,
                turnID: turnID,
                eventIndex: index,
                timestampUnixMs: unixMilliseconds(from: timestamp),
                input: usage.input,
                cached: usage.cached,
                output: usage.output,
                reasoning: usage.reasoning,
                knownCostNanos: pricing?.knownCostNanos,
                unpricedTokens: pricing?.unpricedTokens,
                pricingModel: pricing?.pricingModel,
                pricingMode: pricing?.pricingMode ?? observedMode,
                responseID: responseID,
                requestMirrorKeys: mirrorKeys))
            rowSourceEndOffsets[index] = endOffset
            return index
        }

        func unixMilliseconds(from timestamp: String?) -> Int64? {
            guard let timestamp,
                  let date = Self.dateFromTimestamp(timestamp)
            else { return nil }
            return Int64((date.timeIntervalSince1970 * 1000).rounded())
        }

        /// Counts one-shot codex exec / headless rollout rows whose usage object is not wrapped in the
        /// interactive event_msg/token_count envelope. Tokscale parity: accept OpenAI and completion-style
        /// aliases, subtract cached input from billed input, and fall back to the last accepted timestamp
        /// so timestamp-less responses remain attributable to the active day.
        func handleBareUsage(
            totals: CostUsageCodexTotals,
            modelEvidence: String?,
            timestamp: String?,
            sourceEndOffset: Int64) -> Bool
        {
            let resolvedTimestamp = timestamp ?? lastAcceptedTokenTimestamp
            guard let dayKey = resolvedTimestamp.flatMap({
                Self.dayKeyFromTimestamp($0) ?? Self.dayKeyFromParsedISO($0)
            }) else { return false }

            // A counted request between two observations means they are not adjacent mirrors.
            requestLedger.clearPendingMirrors()
            observeTimestamp(resolvedTimestamp)
            let model = Self.codexModelEvidence(modelEvidence)
                ?? Self.codexModelEvidence(currentModel)
                ?? CostUsagePricing.codexUnattributedModel
            appendUsage(
                totals,
                day: dayKey,
                model: model,
                timestamp: resolvedTimestamp,
                turnID: currentTurnID,
                endOffset: sourceEndOffset)
            if let resolvedTimestamp {
                lastAcceptedTokenTimestamp = resolvedTimestamp
            }
            return true
        }

        func observeTimestamp(_ timestamp: String?) {
            guard let unixMs = unixMilliseconds(from: timestamp) else { return }
            codexSession.startedAtUnixMs = switch codexSession.startedAtUnixMs {
            case let current?: min(current, unixMs)
            case nil: unixMs
            }
            codexSession.latestActivityUnixMs = switch codexSession.latestActivityUnixMs {
            case let current?: max(current, unixMs)
            case nil: unixMs
            }
        }

        func observeCwd(_ value: String?) {
            guard let value = Self.codexModelEvidence(value) else { return }
            codexSession.cwd = value
        }

        func resolveForkBaseline(parentSessionId: String, forkedAt: String) throws {
            guard !forkBaselineResolved else { return }
            guard let inheritedTotalsResolver else { return }
            forkBaselineResolved = true
            switch try inheritedTotalsResolver(parentSessionId, forkedAt) {
            case let .resolved(totals):
                inheritedTotals = totals
                remainingInheritedTotals = totals
                hasUnresolvedForkBaseline = false
            case .unresolved:
                hasUnresolvedForkBaseline = true
            }
        }

        func configureForkAccountingIfReady() throws {
            guard let forkedFromId else { return }
            if isSubagentThread, subagentCounterSemantics == nil {
                return
            }
            if subagentCounterSemantics == .independent || usesLocalSubagentBoundary {
                forkBaselineResolved = true
                inheritedTotals = nil
                remainingInheritedTotals = nil
                hasUnresolvedForkBaseline = false
                return
            }
            try resolveForkBaseline(
                parentSessionId: forkedFromId,
                forkedAt: forkTimestamp ?? "")
        }

        /// Codex Desktop paginated rollouts keep the original `forked_from_id` while continuing the
        /// same cumulative counter in a new file. The ancestor snapshot is then far below the first
        /// `total - last` gap (the previous page's last total), and totals-only fork accounting bills
        /// the whole thread to the new page. Raise the inherited baseline to that local proof only
        /// when `history_base.thread_id` is not the fork parent already subtracted by #1164.
        func raiseInheritedBaselineIfContinuedCounter(
            total: CostUsageCodexTotals,
            last: CostUsageCodexTotals)
        {
            guard previousTotals == nil, let currentInherited = inheritedTotals else { return }
            guard let historyBaseThreadId,
                  !CodexSubagentRolloutShape.sameConcreteSessionID(historyBaseThreadId, forkedFromId)
            else { return }
            guard Self.codexTotalsAtLeast(total, last) else { return }
            let localInherited = Self.codexTotalDelta(from: last, to: total)
            guard localInherited.input > 0 || localInherited.cached > 0 || localInherited.output > 0 else {
                return
            }
            guard Self.codexTotalsAtLeast(localInherited, currentInherited),
                  !Self.codexTotalsEqual(localInherited, currentInherited)
            else { return }
            self.log.debug(
                "Codex cost usage raised inherited fork baseline from first total-last",
                metadata: [
                    "sessionId": sessionId ?? "unknown",
                    "forkedFromId": forkedFromId ?? "unknown",
                    "historyBaseThreadId": historyBaseThreadId,
                    "ancestorInput": String(currentInherited.input),
                    "localInput": String(localInherited.input),
                ])
            inheritedTotals = localInherited
            remainingInheritedTotals = localInherited
        }

        func handleSessionMetadata(_ metadata: CodexSessionMetadata) throws {
            // The first parsed session_meta is the authoritative leaf. Copied prefixes can
            // contain many embedded ancestor metas; they are shape evidence, never new identity.
            if didCaptureLeafMetadata {
                // A same-leaf restart may add metadata that was absent from the initial record.
                // Enrich missing fork/project fields without allowing an ancestor to replace identity.
                guard CodexSubagentRolloutShape.sameConcreteSessionID(metadata.sessionId, sessionId) else { return }
                // A resumed session starts new requests and may restart its counters.
                requestLedger.clearPendingMirrors()
                requestLedger.lastLedgerTotal = nil
                requestLedger.lastLegacyTotal = nil
                isSubagentThread = isSubagentThread || metadata.isSubagentThread
                if requestLedger.sessionID == nil {
                    requestLedger.sessionID = metadata.requestSessionID ?? metadata.sessionId
                }
                if forkedFromId == nil, let enrichedParentID = metadata.forkedFromId {
                    forkedFromId = enrichedParentID
                    codexSession.forkedFromId = enrichedParentID
                    forkTimestamp = metadata.forkTimestamp ?? forkTimestamp
                    try configureForkAccountingIfReady()
                }
                if projectPath == nil {
                    projectPath = metadata.projectPath
                }
                if subagentHistoryStartOrdinal == nil {
                    subagentHistoryStartOrdinal = metadata.subagentHistoryStartOrdinal
                }
                if historyBaseThreadId == nil {
                    historyBaseThreadId = metadata.historyBaseThreadId
                }
                observeTimestamp(metadata.forkTimestamp)
                if codexSession.cwd == nil {
                    observeCwd(metadata.projectPath)
                }
                return
            }
            didCaptureLeafMetadata = true
            sessionId = metadata.sessionId
            requestLedger.sessionID = metadata.requestSessionID ?? metadata.sessionId
            forkedFromId = metadata.forkedFromId
            historyBaseThreadId = metadata.historyBaseThreadId
            forkTimestamp = metadata.forkTimestamp
            projectPath = metadata.projectPath
            subagentHistoryStartOrdinal = metadata.subagentHistoryStartOrdinal
            codexSession.sessionId = metadata.sessionId
            codexSession.forkedFromId = metadata.forkedFromId
            // Only the leaf decides; Codex never updates the creator account on resume. Incremental parses
            // start past the leaf and leave this nil, so merging keeps the cached leaf value.
            codexSession.hasCreatorAccount = metadata.hasCreatorAccount
            observeTimestamp(metadata.forkTimestamp)
            observeCwd(metadata.projectPath)
            isSubagentThread = metadata.isSubagentThread
            try configureForkAccountingIfReady()
        }

        // swiftlint:disable:next function_body_length
        func handleTokenCount(_ record: CodexTokenCountRecord, sourceEndOffset: Int64?) throws {
            observeTimestamp(record.timestamp)
            guard let dayKey = Self.dayKeyFromTimestamp(record.timestamp, calendar: range.calendar)
                ?? Self.dayKeyFromParsedISO(record.timestamp, calendar: range.calendar)
            else { return }
            guard !suppressUnownedCopiedPrefix else { return }

            let model = Self.codexModelEvidence(currentModel)
                ?? Self.codexModelEvidence(record.model)
                ?? CostUsagePricing.codexUnattributedModel
            let total = record.total
            let last = record.last
            let mirrorTurnID = record.turnID ?? currentTurnID ?? requestLedger.activeTurnID
            // Keep the observed identity even when usage must wait for a verified parent baseline.
            let observationKey = mirrorKey(
                turnID: mirrorTurnID, usage: last, total: total, timestamp: record.timestamp)
            if (total != nil && requestLedger.legacyRowIndices[observationKey] != nil)
                || (last == nil && requestLedger.mirroredResponses?[observationKey] != nil) { return }
            // Parent resolution can reveal a preceding mirror. Do not bind a later observation first.
            guard !hasUnresolvedForkBaseline else {
                requestLedger.clearPendingMirrors()
                return
            }
            let originalResponseID = requestLedger.pendingLedgerNearMirror != nil
                ? requestLedger.pendingLedgerResponseID : nil
            var mirror = observeLegacyMirror(
                usage: last, turnID: mirrorTurnID, total: total, timestamp: record.timestamp)
            defer { requestLedger.clearPendingMirrors(when: mirror == nil) }
            // An owned response proves a new counter origin even if its raw total was seen before.
            let owner = mirror.flatMap { requestLedger.mirroredResponses?[$0.snapshot] }
            requestLedger.rememberLegacyCounter(
                total,
                when: originalResponseID != nil && owner == originalResponseID)
            if let total, let last {
                raiseInheritedBaselineIfContinuedCounter(total: total, last: last)
            }

            var deltaInput = 0
            var deltaCached = 0
            var deltaOutput = 0
            var deltaReasoning: Int?

            func adjustedLastDelta(_ rawDelta: CostUsageCodexTotals) -> CostUsageCodexTotals {
                guard var remaining = remainingInheritedTotals else { return rawDelta }

                let adjusted = CostUsageCodexTotals(
                    input: max(0, rawDelta.input - remaining.input),
                    cached: max(0, rawDelta.cached - remaining.cached),
                    output: max(0, rawDelta.output - remaining.output),
                    reasoning: Self.codexSubtractOptional(rawDelta.reasoning, remaining.reasoning))

                remaining.input = max(0, remaining.input - rawDelta.input)
                remaining.cached = max(0, remaining.cached - rawDelta.cached)
                remaining.output = max(0, remaining.output - rawDelta.output)
                remaining.reasoning = Self.codexSubtractOptional(remaining.reasoning, rawDelta.reasoning)
                remainingInheritedTotals = if remaining.input == 0, remaining.cached == 0,
                                              remaining.output == 0
                {
                    nil
                } else {
                    remaining
                }

                return adjusted
            }

            // Fork totals are normalized against the selected baseline. Classified independent
            // counters and locally delimited suffixes intentionally bypass the parent baseline.
            let adjustedTotal: CostUsageCodexTotals? = total.map { rawTotals in
                guard let inheritedTotals, !hasUnresolvedForkBaseline else { return rawTotals }
                return CostUsageCodexTotals(
                    input: max(0, rawTotals.input - inheritedTotals.input),
                    cached: max(0, rawTotals.cached - inheritedTotals.cached),
                    output: max(0, rawTotals.output - inheritedTotals.output),
                    reasoning: Self.codexSubtractOptional(rawTotals.reasoning, inheritedTotals.reasoning))
            }

            if let adjustedTotal {
                // Only committed observations enter the seen set. Replacing this with a bare
                // watermark-equality check would skip first-time fork baseline bookkeeping.
                // Post-latch containment remains the load-bearing overcount guard.
                if tracker.isSeen(adjustedTotal) {
                    return
                }
                let staleBaseline = tracker.watermark ?? rawTotalsBaseline
                if let previousTotal = staleBaseline,
                   !hasUnresolvedForkBaseline,
                   Self.codexLooksLikeStaleRegression(
                       current: adjustedTotal,
                       previous: previousTotal,
                       last: last ?? .init(input: 0, cached: 0, output: 0))
                {
                    // Keep the cancellable parser aligned with the snapshot accumulator:
                    // stale regressions are skipped before they can reset the baseline or
                    // latch interleaved mode.
                    return
                }
                tracker.latchIfBelowWatermark(adjustedTotal)
            }
            let watermarkBaseline = tracker.watermark ?? rawTotalsBaseline
            defer {
                requestLedger.rememberLegacyCounter(total, when: owner == nil)
                if let adjustedTotal {
                    tracker.commitObserved(adjustedTotal)
                }
            }

            func totalsDerivedDelta(to currentTotals: CostUsageCodexTotals) -> CostUsageCodexTotals {
                if tracker.sawInterleavedTotals {
                    return Self.codexContainedTotalDelta(
                        watermark: watermarkBaseline,
                        counted: previousTotals,
                        current: currentTotals)
                }
                if sawDivergentTotals {
                    return Self.codexDivergentTotalDelta(
                        rawBaseline: watermarkBaseline,
                        countedBaseline: previousTotals,
                        current: currentTotals)
                }
                return Self.codexTotalDelta(from: watermarkBaseline, to: currentTotals)
            }

            func commitDelta(_ delta: CostUsageCodexTotals, rawBaseline: CostUsageCodexTotals) {
                deltaInput = delta.input
                deltaCached = delta.cached
                deltaOutput = delta.output
                deltaReasoning = delta.reasoning
                let prev = previousTotals ?? .init(
                    input: 0,
                    cached: 0,
                    output: 0,
                    reasoning: delta.reasoning == nil ? nil : 0)
                previousTotals = Self.codexAddTotals(prev, delta)
                rawTotalsBaseline = rawBaseline
                if !Self.codexTotalsEqual(rawTotalsBaseline, previousTotals) {
                    sawDivergentTotals = true
                }
            }

            if let currentTotals = adjustedTotal,
               forkedFromId != nil,
               !hasUnresolvedForkBaseline
            {
                // Non-interleaved forks keep totals-only accounting (#1164 / 45b68c34).
                // After latch, use post-latch containment capped by last when present.
                let delta: CostUsageCodexTotals = if tracker.sawInterleavedTotals {
                    Self.codexPostLatchEventDelta(
                        watermark: watermarkBaseline,
                        counted: previousTotals,
                        current: currentTotals,
                        adjustedLast: last.map { adjustedLastDelta($0) })
                } else {
                    totalsDerivedDelta(to: currentTotals)
                }
                commitDelta(delta, rawBaseline: currentTotals)
                remainingInheritedTotals = nil
            } else if let last {
                let rawDelta = last
                let hadRemainingInheritedTotals = remainingInheritedTotals != nil
                var adjustedDelta = adjustedLastDelta(rawDelta)
                let prev = previousTotals ?? .init(
                    input: 0,
                    cached: 0,
                    output: 0,
                    reasoning: adjustedDelta.reasoning == nil ? nil : 0)

                if let currentTotals = adjustedTotal, !hasUnresolvedForkBaseline {
                    if tracker.sawInterleavedTotals {
                        adjustedDelta = Self.codexPostLatchEventDelta(
                            watermark: watermarkBaseline,
                            counted: previousTotals,
                            current: currentTotals,
                            adjustedLast: adjustedDelta)
                        remainingInheritedTotals = nil
                    } else {
                        let totalDelta = Self.codexTotalDelta(from: watermarkBaseline, to: currentTotals)
                        if !hadRemainingInheritedTotals,
                           Self.codexShouldPreferTotalDelta(
                               rawBaseline: watermarkBaseline,
                               currentTotal: currentTotals,
                               totalDelta: totalDelta,
                               lastDelta: rawDelta,
                               sawDivergentTotals: sawDivergentTotals)
                        {
                            adjustedDelta = totalDelta
                            remainingInheritedTotals = nil
                        }
                    }
                    commitDelta(adjustedDelta, rawBaseline: currentTotals)
                } else {
                    let countedTotals = Self.codexAddTotals(prev, adjustedDelta)
                    deltaInput = adjustedDelta.input
                    deltaCached = adjustedDelta.cached
                    deltaOutput = adjustedDelta.output
                    deltaReasoning = adjustedDelta.reasoning
                    previousTotals = countedTotals
                    rawTotalsBaseline = countedTotals
                    tracker.raiseWatermark(to: countedTotals)
                }
            } else if let currentTotals = adjustedTotal {
                commitDelta(totalsDerivedDelta(to: currentTotals), rawBaseline: currentTotals)
                remainingInheritedTotals = nil
            } else {
                return
            }

            let deltaUsage = CostUsageCodexTotals(
                input: deltaInput, cached: deltaCached, output: deltaOutput, reasoning: deltaReasoning)
            mirror = mirror ?? observeLegacyMirror(
                usage: deltaUsage, turnID: mirrorTurnID, total: total, timestamp: record.timestamp)

            // Observe legacy counters even when the ledger owns the row. Later legacy-only events
            // still need their original baseline and replay/containment protection.
            if let key = mirror?.snapshot, let responseID = requestLedger.mirroredResponses?[key] {
                requestLedger.rememberMirrors([observationKey], responseID: responseID)
                rememberMirroredLegacyPricingKey(
                    responseID: responseID,
                    legacyRow: CodexUsageRow(
                        day: dayKey,
                        model: CostUsagePricing.normalizeCodexModel(model),
                        rawModel: model,
                        turnID: record.turnID ?? currentTurnID,
                        eventIndex: nil,
                        timestampUnixMs: unixMilliseconds(from: record.timestamp),
                        input: deltaUsage.input,
                        cached: deltaUsage.cached,
                        output: deltaUsage.output),
                    mirror: (key, mirror?.owningResponseID))
                return
            }
            if deltaInput == 0, deltaCached == 0, deltaOutput == 0 {
                return
            }
            let mirrorKeys = mirror.map { [$0.snapshot] + (last == nil ? [observationKey] : []) }
            let eventIndex = appendUsage(
                deltaUsage,
                day: dayKey,
                model: model,
                timestamp: record.timestamp,
                turnID: record.turnID ?? currentTurnID,
                mirrorKeys: mirrorKeys,
                endOffset: sourceEndOffset)
            for key in mirrorKeys ?? [] {
                requestLedger.legacyRowIndices[key] = eventIndex
            }
            requestLedger.pendingLegacyMirrors = mirror?.adjacent
            requestLedger.pendingLegacyRowIndex = eventIndex
            requestLedger.pendingLegacyNearMirror = mirror?.near
        }

        func observePerformanceEffort(_ metadata: CodexTurnContextMetadata) {
            guard !suppressUnownedCopiedPrefix, let turnID = metadata.turnID else { return }
            if requestLedger.turnPerformance == nil { requestLedger.turnPerformance = [:] }
            var performance = requestLedger.turnPerformance?[turnID] ?? CodexTurnPerformanceState()
            performance.observeReasoningEffort(metadata.reasoningEffort)
            requestLedger.turnPerformance?[turnID] = performance
        }

        func markRejectedPerformanceUsage(_ record: CodexInvalidRequestUsage) {
            guard !suppressUnownedCopiedPrefix, record.threadID == sessionId,
                  record.sessionID == nil || record.sessionID == (requestLedger.sessionID ?? sessionId),
                  let turnID = record.turnID ?? currentTurnID ?? requestLedger.activeTurnID
            else { return }
            if requestLedger.turnPerformance == nil { requestLedger.turnPerformance = [:] }
            var performance = requestLedger.turnPerformance?[turnID] ?? CodexTurnPerformanceState()
            performance.hasRejectedUsage = true
            requestLedger.turnPerformance?[turnID] = performance
        }

        func applyRequestPricingSettings(_ tier: CodexNativePricingTier) {
            guard ownedRequestObserver != nil else { return }
            nativeThreadTier = tier
            guard let turnID = pendingTierTurn else { return }
            let prior = nativeTiersByTurn[turnID].flatMap(\.self)
            nativeTiersByTurn.updateValue(prior.map { $0 == tier ? tier : .unknown } ?? tier, forKey: turnID)
        }

        func startRequestPricingTurn(_ turnID: String?) {
            guard ownedRequestObserver != nil else { return }
            pendingTierTurn = turnID
            if let turnID { nativeTiersByTurn.updateValue(nativeThreadTier, forKey: turnID) }
        }

        func observeThreadPriority(for turnID: String?) {
            if requestLedger.threadUltrafast == true {
                if requestLedger.ultrafastTurnIDs == nil { requestLedger.ultrafastTurnIDs = [] }
                requestLedger.ultrafastTurnIDs?.insert(turnID ?? "")
            } else {
                requestLedger.ultrafastTurnIDs?.remove(turnID ?? "")
            }
            if requestLedger.threadPriority == true {
                if requestLedger.priorityTurnIDs == nil { requestLedger.priorityTurnIDs = [] }
                requestLedger.priorityTurnIDs?.insert(turnID ?? "")
            } else {
                requestLedger.priorityTurnIDs?.remove(turnID ?? "")
            }
        }

        @discardableResult
        func processFastLine(
            _ fastLine: CodexFastLine,
            sourceEndOffset: Int64?,
            deferredMirror: CodexNearMirror? = nil) throws -> CodexNearMirror?
        {
            switch fastLine {
            case let .sessionMeta(metadata):
                try handleSessionMetadata(metadata)
            case let .turnContext(metadata):
                requestLedger.clearPendingMirrors()
                observeTimestamp(metadata.timestamp)
                observeCwd(metadata.cwd)
                if let title = Self.codexModelEvidence(metadata.title) { codexSession.title = title }
                if let turnID = metadata.turnID {
                    requestLedger.activeTurnID = turnID
                    // Resuming a turn can refresh its context without another task_started event.
                    if let priority = requestLedger.threadPriority, currentTurnID == nil || currentTurnID == turnID {
                        // An unchanged default cannot disprove saved request-level Priority evidence.
                        if priority != (requestLedger.priorityTurnIDs?.contains(turnID) == true)
                            || (requestLedger.threadUltrafast == true)
                            != (requestLedger.ultrafastTurnIDs?.contains(turnID) == true)
                        {
                            requestLedger.resumedTurnPriority = priority
                        }
                        observeThreadPriority(for: turnID)
                    }
                }
                if let model = metadata.model {
                    // An explicitly blank context clears stale model evidence; an omitted field preserves it.
                    currentModel = Self.codexModelEvidence(model)
                }
                if let turnID = metadata.turnID, let model = Self.codexModelEvidence(currentModel) {
                    requestLedger.turnModels[turnID] = model
                }
                observePerformanceEffort(metadata)
            case .interAgentCommunication:
                break
            case let .threadSettingsApplied(tier):
                requestLedger.threadPriority = tier == .priority
                requestLedger.threadUltrafast = tier == .ultrafast ? true : nil
                applyRequestPricingSettings(tier)
            case .mirrorBoundary:
                requestLedger.clearPendingMirrors()
            case let .taskStarted(turnID):
                requestLedger.clearPendingMirrors()
                currentTurnID = turnID
                startRequestPricingTurn(turnID)
                requestLedger.resumedTurnPriority = nil
                observeThreadPriority(for: turnID)
                if let turnID { requestLedger.turnPerformance?[turnID]?.completion = nil }
            case let .taskCompleted(completion):
                guard !suppressUnownedCopiedPrefix else { return nil }
                if requestLedger.turnPerformance == nil { requestLedger.turnPerformance = [:] }
                var performance = requestLedger.turnPerformance?[completion.turnID] ?? CodexTurnPerformanceState()
                performance.completion = completion
                requestLedger.turnPerformance?[completion.turnID] = performance
            case let .tokenCount(record):
                try handleTokenCount(record, sourceEndOffset: sourceEndOffset)
            case let .tokenUsageRecord(record):
                return handleRequestLedger(
                    record,
                    endOffset: sourceEndOffset,
                    deferredMirror: deferredMirror)
            case let .invalidRequestUsage(record):
                if !suppressUnownedCopiedPrefix, record.threadID == sessionId,
                   record.sessionID == nil || record.sessionID == (requestLedger.sessionID ?? sessionId)
                {
                    rejectedRequestObserver?(record)
                }
                markRejectedPerformanceUsage(record)
            }
            return nil
        }

        let maxLineBytes = 256 * 1024
        let prefixBytes = maxLineBytes

        var pendingSubagentLines = initialBufferedSubagentLines
        var bufferedUnresolvedForkLines = initialBufferedUnresolvedForkLines

        if let initialBufferedSubagentLines, startOffset > 0 {
            for buffered in initialBufferedSubagentLines {
                guard case let .sessionMeta(metadata) = buffered.line else { continue }
                try handleSessionMetadata(metadata)
            }
        } else if startOffset == 0,
                  let metadata = try Self.parseCodexSessionMetadata(
                      fileURL: fileURL,
                      checkCancellation: checkCancellation)
        {
            try handleSessionMetadata(metadata)
            if metadata.isSubagentThread {
                // Subagent provenance can omit a fork id. Buffer parsed events, not JSON, so
                // classification remains one disk pass and reuses the existing totals reducer.
                pendingSubagentLines = []
            }
        }
        if let initialBufferedUnresolvedForkLines, startOffset > 0 {
            let ledgerBeforeResolution = requestLedger
            for buffered in initialBufferedUnresolvedForkLines {
                guard case let .sessionMeta(metadata) = buffered.line else { continue }
                try handleSessionMetadata(metadata)
            }
            requestLedger = ledgerBeforeResolution
            if !hasUnresolvedForkBaseline {
                for buffered in initialBufferedUnresolvedForkLines {
                    try processFastLine(
                        buffered.line, sourceEndOffset: buffered.endOffset, deferredMirror: buffered.ledgerMirror)
                }
                bufferedUnresolvedForkLines = nil
            }
        }

        func routeFastLine(
            _ fastLine: CodexFastLine,
            lineIndex: Int,
            ordinal: Int?,
            endOffset: Int64) throws
        {
            var bufferedLine = Self.CodexBufferedFastLine(
                lineIndex: lineIndex,
                ordinal: ordinal,
                endOffset: endOffset,
                line: fastLine)
            if case let .tokenCount(record) = fastLine, record.last != nil || record.total != nil {
                tokenSnapshots.append(CostUsageCodexTokenSnapshot(
                    timestamp: record.timestamp,
                    last: record.last,
                    total: record.total,
                    endOffset: endOffset))
            }
            if pendingSubagentLines != nil {
                pendingSubagentLines?.append(bufferedLine)
            } else {
                bufferedLine.ledgerMirror = try processFastLine(fastLine, sourceEndOffset: endOffset)
                if hasUnresolvedForkBaseline {
                    if bufferedUnresolvedForkLines == nil {
                        bufferedUnresolvedForkLines = []
                    }
                    bufferedUnresolvedForkLines?.append(bufferedLine)
                }
            }
        }

        var parsedBytes: Int64
        let currentFileSize = Self.codexFileMetadata(fileURL: fileURL).size
        let requestedTargetSize = max(startOffset, min(scanTargetSize ?? currentFileSize, currentFileSize))
        var effectiveTargetSize = requestedTargetSize
        let bytesToTarget = max(0, requestedTargetSize - startOffset)
        let boundedBytesToRead = maxBytesToRead.map { min(max(0, $0), bytesToTarget) } ?? bytesToTarget
        var physicalLineIndex = (initialBufferedSubagentLines?.last?.lineIndex ?? -1) + 1
        var jsonlResumeState = initialJSONLResumeState
        do {
            let scanProgress = try CostUsageJsonl.scanBounded(
                fileURL: fileURL,
                offset: startOffset,
                maxLineBytes: maxLineBytes,
                prefixBytes: prefixBytes,
                maxBytesToRead: boundedBytesToRead,
                resumeState: initialJSONLResumeState,
                shouldStop: shouldStopReading,
                checkCancellation: checkCancellation,
                onLine: { line in
                    let lineIndex = physicalLineIndex
                    physicalLineIndex += 1
                    if deferredError != nil {
                        return
                    }
                    guard !line.bytes.isEmpty else { return }
                    if line.wasTruncated {
                        scanIssueObserver?()
                        // `turn_context` can carry very large prompts, but its model usually appears near the start.
                        // A truncated line cannot be structurally validated with Foundation, so
                        // only accept the canonical root discriminator to avoid prompt-text hits.
                        let truncatedTurnContext = Self.extractCodexTruncatedTurnContext(from: line.bytes)
                        if truncatedTurnContext.isValid {
                            do {
                                try routeFastLine(
                                    .turnContext(CodexTurnContextMetadata(
                                        timestamp: nil,
                                        model: truncatedTurnContext.model,
                                        cwd: nil,
                                        title: nil)),
                                    lineIndex: lineIndex,
                                    ordinal: nil,
                                    endOffset: line.endOffset)
                            } catch {
                                deferredError = error
                            }
                        }
                        if pendingSubagentLines != nil {
                            let truncatedMetadata = Self.extractCodexTruncatedSessionMetadata(from: line.bytes)
                            if truncatedMetadata.isSessionMetadata {
                                do {
                                    try routeFastLine(
                                        .sessionMeta(CodexSessionMetadata(
                                            sessionId: truncatedMetadata.sessionID,
                                            forkedFromId: nil,
                                            forkTimestamp: nil,
                                            projectPath: nil,
                                            isSubagentThread: false,
                                            subagentHistoryStartOrdinal: nil)),
                                        lineIndex: lineIndex,
                                        ordinal: nil,
                                        endOffset: line.endOffset)
                                } catch {
                                    deferredError = error
                                }
                            }
                        }
                        return
                    }

                    if scanIssueObserver != nil {
                        let malformed = autoreleasepool {
                            (try? JSONSerialization.jsonObject(with: line.bytes)) as? [String: Any] == nil
                        }
                        if malformed { scanIssueObserver?(); return }
                    }

                    if !line.bytes.containsAscii(#""token_usage_record""#), line.bytes.containsAscii(#""usage""#) {
                        autoreleasepool {
                            guard let obj = (try? JSONSerialization.jsonObject(with: line.bytes)) as? [String: Any],
                                  obj["type"] == nil,
                                  let bare = Self.codexBareUsage(from: obj)
                            else { return }
                            if handleBareUsage(
                                totals: bare.totals,
                                modelEvidence: bare.model,
                                timestamp: obj["timestamp"] as? String,
                                sourceEndOffset: line.endOffset)
                            {
                                let boundary = CodexBufferedFastLine(
                                    lineIndex: lineIndex,
                                    ordinal: nil,
                                    endOffset: line.endOffset,
                                    line: .mirrorBoundary)
                                pendingSubagentLines?.append(boundary)
                                bufferedUnresolvedForkLines?.append(boundary)
                            }
                        }
                        return
                    }

                    guard
                        line.bytes.containsAscii(#""event_msg""#)
                        || line.bytes.containsAscii(#""turn_context""#)
                        || line.bytes.containsAscii(#""session_meta""#)
                        || line.bytes.containsAscii(#""inter_agent_communication_metadata""#)
                        || line.bytes.containsAscii(#""token_usage_record""#)
                    else { return }

                    if line.bytes.containsAscii(#""type":"event_msg""#),
                       !line.bytes.containsAscii(#""token_count""#),
                       !line.bytes.containsAscii(#""task_started""#),
                       !line.bytes.containsAscii(#""task_complete""#),
                       !line.bytes.containsAscii(#""thread_settings_applied""#)
                    {
                        return
                    }

                    if let fastLine = Self.parseCodexFastLine(line.bytes) {
                        let ordinal = Self.codexLineOrdinal(line.bytes)
                        let timestampValidity = fastLine.requiresValidTimestamp
                            ? Self.codexFastLineTimestampValidity(line.bytes)
                            : true
                        if timestampValidity == true {
                            do {
                                try routeFastLine(
                                    fastLine,
                                    lineIndex: lineIndex,
                                    ordinal: ordinal,
                                    endOffset: line.endOffset)
                            } catch {
                                deferredError = error
                            }
                            return
                        }
                        if timestampValidity == false {
                            scanIssueObserver?()
                            return
                        }
                    }

                    autoreleasepool {
                        guard let object = (try? JSONSerialization.jsonObject(with: line.bytes)) as? [String: Any]
                        else {
                            scanIssueObserver?()
                            return
                        }
                        guard let parsedLine = Self.codexLine(from: object) else {
                            if object["type"] as? String == "token_usage_record" { scanIssueObserver?() }
                            return
                        }
                        do {
                            try routeFastLine(
                                parsedLine,
                                lineIndex: lineIndex,
                                ordinal: (object["ordinal"] as? NSNumber)?.intValue,
                                endOffset: line.endOffset)
                        } catch {
                            deferredError = error
                        }
                    }
                })
            parsedBytes = scanProgress.readOffset
            jsonlResumeState = scanProgress.resumeState
            if let deferredError {
                throw deferredError
            }

            // A rollout can be observed while Codex is between writes. If the captured target ends
            // inside a JSON record, publish the finite prefix through the last committed boundary and
            // let the next scan reread the unfinished record with the later tail. Keeping the partial
            // resume state here would require bytes beyond the frozen target and could chase EOF again.
            if parsedBytes >= requestedTargetSize, jsonlResumeState != nil {
                parsedBytes = scanProgress.committedOffset
                jsonlResumeState = nil
                effectiveTargetSize = parsedBytes
            }

            // Unlike an ordinary rollout, a subagent prefix is not independently publishable:
            // later lineage metadata can reclassify already-buffered totals as copied history.
            let hasUnconsumedPhysicalTail = effectiveTargetSize < currentFileSize
            if var subagentLines = pendingSubagentLines,
               parsedBytes >= effectiveTargetSize,
               jsonlResumeState == nil,
               !hasUnconsumedPhysicalTail
            {
                // Same-leaf metadata can fill lineage fields after the opening record. Collect it
                // before replay so copied-prefix totals never run once on the wrong baseline, and
                // so an owned-suffix filter cannot discard the only fork identifier.
                for buffered in subagentLines {
                    guard case let .sessionMeta(metadata) = buffered.line,
                          CodexSubagentRolloutShape.sameConcreteSessionID(metadata.sessionId, sessionId)
                    else { continue }
                    if forkedFromId == nil, let enrichedParentID = metadata.forkedFromId {
                        forkedFromId = enrichedParentID
                        codexSession.forkedFromId = enrichedParentID
                        forkTimestamp = metadata.forkTimestamp ?? forkTimestamp
                    }
                    if projectPath == nil {
                        projectPath = metadata.projectPath
                    }
                    if subagentHistoryStartOrdinal == nil {
                        subagentHistoryStartOrdinal = metadata.subagentHistoryStartOrdinal
                    }
                    observeTimestamp(metadata.forkTimestamp)
                    if codexSession.cwd == nil {
                        observeCwd(metadata.projectPath)
                    }
                }
                let observations = subagentLines.compactMap { buffered -> CodexSubagentRolloutShape
                    .Observation? in
                    let kind: CodexSubagentRolloutShape.Observation.Kind
                    switch buffered.line {
                    case let .sessionMeta(metadata):
                        kind = .sessionMetadata(id: metadata.sessionId)
                    case .turnContext:
                        kind = .turnContext
                    case let .interAgentCommunication(triggerTurn):
                        kind = .interAgentCommunication(triggerTurn: triggerTurn)
                    case .tokenCount, .tokenUsageRecord:
                        guard let record = buffered.line.boundaryTokenCount else { return nil }
                        kind = .tokenCount(total: record.total, last: record.last)
                    case .taskStarted, .taskCompleted, .invalidRequestUsage, .threadSettingsApplied, .mirrorBoundary:
                        return nil
                    }
                    return Self.CodexSubagentRolloutShape.Observation(
                        lineIndex: buffered.lineIndex,
                        kind: kind)
                }
                let shape = CodexSubagentRolloutShape.classify(
                    leafSessionID: sessionId,
                    observations: observations,
                    hasExplicitParent: forkedFromId != nil)
                subagentCounterSemantics = shape.counterSemantics
                if forkedFromId == nil {
                    forkedFromId = shape.inferredParentSessionID
                }
                let explicitStartOrdinal = subagentHistoryStartOrdinal.flatMap { $0 >= 0 ? $0 : nil }
                let explicitOwnedSuffix: CodexSubagentRolloutShape.CodexSubagentOwnedSuffix? = {
                    guard let startOrdinal = explicitStartOrdinal,
                          let firstOwnedLine = subagentLines.first(where: {
                              ($0.ordinal ?? Int.min) >= startOrdinal
                          })
                    else { return nil }

                    var inheritedTotal = subagentLines
                        .prefix(while: { ($0.ordinal ?? Int.min) < startOrdinal })
                        .compactMap { buffered -> CostUsageCodexTotals? in
                            buffered.line.boundaryTokenCount?.total
                        }
                        .last
                    let firstOwnedToken = subagentLines.first { buffered in
                        guard (buffered.ordinal ?? Int.min) >= startOrdinal,
                              let record = buffered.line.boundaryTokenCount
                        else { return false }
                        // An owned response identity proves new usage even after a counter reset.
                        if case .tokenUsageRecord = buffered.line { return true }
                        if let total = record.total, let baseline = inheritedTotal,
                           Self.codexTotalsEqual(total, baseline)
                           || (CodexSubagentRolloutShape.totalsContainUsage(baseline)
                               && Self.codexTotalsEqual(total, record.last) && Self.codexTotalsAtLeast(total, baseline))
                        {
                            inheritedTotal = total
                            return false
                        }
                        return record.total != nil || record.last != nil
                    }
                    let inferredTotal = firstOwnedToken.flatMap { buffered -> CostUsageCodexTotals? in
                        guard let record = buffered.line.boundaryTokenCount else { return nil }
                        if let total = record.total, let last = record.last {
                            return Self.codexTotalDelta(from: last, to: total)
                        }
                        if record.total == nil, record.last != nil {
                            return .init(input: 0, cached: 0, output: 0)
                        }
                        return nil
                    }
                    guard let rawTotalsBaseline = inferredTotal ?? inheritedTotal else { return nil }
                    // No owned token means every buffered token snapshot is inherited.
                    return .init(
                        startLineIndex: firstOwnedLine.lineIndex,
                        rawTotalsBaseline: rawTotalsBaseline,
                        firstTokenLineIndex: firstOwnedToken?.lineIndex ?? Int.max)
                }()

                // An explicit ordinal excludes earlier inferred markers even before owned records arrive.
                let hasExplicitBoundary = explicitStartOrdinal != nil
                var ownedSuffix = hasExplicitBoundary ? explicitOwnedSuffix : shape.ownedSuffix
                var locallyConfirmedBoundary = explicitOwnedSuffix != nil
                if hasExplicitBoundary {
                    subagentCounterSemantics = .copiedPrefix
                } else if let candidate = shape.ownedSuffixCandidate {
                    if candidate.isLocallyConfirmed {
                        subagentCounterSemantics = .copiedPrefix
                        ownedSuffix = candidate.ownedSuffix
                        locallyConfirmedBoundary = true
                    } else if let parentSessionID = forkedFromId {
                        candidateBoundaryDependsOnParentTotals = true
                        if let inheritedTotalsResolver {
                            switch try inheritedTotalsResolver(parentSessionID, forkTimestamp ?? "") {
                            case let .resolved(parentTotals):
                                if Self.codexTotalsEqual(parentTotals, candidate.parentTotalsAtBoundary) {
                                    subagentCounterSemantics = .copiedPrefix
                                    ownedSuffix = candidate.ownedSuffix
                                    parentConfirmedLocalBoundary = true
                                }
                            case .unresolved:
                                break
                            }
                        }
                    }
                }
                usesLocalSubagentBoundary = hasExplicitBoundary || ownedSuffix != nil
                suppressUnownedCopiedPrefix = subagentCounterSemantics == .copiedPrefix
                    && ownedSuffix == nil
                    && (hasExplicitBoundary || forkedFromId == nil)
                if let ownedSuffix {
                    previousTotals = nil
                    // Keep totals-derived accounting after the boundary. Real flat-total rows
                    // repeat the previous token payload with a fresh outer timestamp; their
                    // non-zero `last` is replay evidence, not new usage (#2037).
                    rawTotalsBaseline = ownedSuffix.rawTotalsBaseline
                    sawDivergentTotals = false
                    tracker = CodexTotalsTracker(
                        watermark: ownedSuffix.rawTotalsBaseline,
                        seenRawTotals: [],
                        sawInterleavedTotals: false)
                    currentModel = nil
                    currentTurnID = nil
                }
                self.log.debug(
                    "Codex cost usage classified subagent rollout counter semantics",
                    metadata: [
                        "sessionId": sessionId ?? "unknown",
                        "semantics": subagentCounterSemantics == .copiedPrefix ? "copiedPrefix" : "independent",
                        "localBoundary": ownedSuffix == nil ? "false" : "true",
                        "locallyConfirmedBoundary": locallyConfirmedBoundary ? "true" : "false",
                        "parentConfirmedBoundary": parentConfirmedLocalBoundary ? "true" : "false",
                        "suppressedUnownedPrefix": suppressUnownedCopiedPrefix ? "true" : "false",
                        "sessionMetadataCount": String(observations.count(where: {
                            if case .sessionMetadata = $0.kind {
                                true
                            } else {
                                false
                            }
                        })),
                    ])
                try configureForkAccountingIfReady()
                for index in subagentLines.indices
                    where ownedSuffix.map({ subagentLines[index].lineIndex >= $0.startLineIndex }) ?? true
                {
                    let buffered = subagentLines[index]
                    if case .tokenCount = buffered.line,
                       let firstTokenLineIndex = ownedSuffix?.firstTokenLineIndex,
                       buffered.lineIndex < firstTokenLineIndex { continue }
                    subagentLines[index].ledgerMirror = try processFastLine(
                        buffered.line, sourceEndOffset: buffered.endOffset, deferredMirror: buffered.ledgerMirror)
                }
                pendingSubagentLines = subagentLines
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            scanIssueObserver?()
            self.log.warning(
                "Codex cost usage failed while scanning session file",
                metadata: ["path": fileURL.path, "error": error.localizedDescription])
            parsedBytes = startOffset
            jsonlResumeState = initialJSONLResumeState
        }

        let forkAccountingState: CodexForkAccountingState? = if let sessionId, let forkedFromId,
                                                                !isSubagentThread, forkBaselineResolved,
                                                                !hasUnresolvedForkBaseline
        {
            CodexForkAccountingState(
                metadata: CodexSessionMetadata(
                    sessionId: sessionId,
                    forkedFromId: forkedFromId,
                    forkTimestamp: forkTimestamp,
                    projectPath: projectPath,
                    isSubagentThread: false,
                    subagentHistoryStartOrdinal: nil,
                    historyBaseThreadId: historyBaseThreadId),
                inheritedTotals: inheritedTotals,
                remainingInheritedTotals: remainingInheritedTotals)
        } else {
            nil
        }
        return CodexParseResult(
            days: days,
            parsedBytes: parsedBytes,
            scanTargetSize: effectiveTargetSize,
            lastModel: currentModel,
            lastTotals: sawDivergentTotals && !Self.codexTotalsEqual(rawTotalsBaseline, previousTotals)
                ? nil
                : previousTotals,
            lastCountedTotals: previousTotals,
            lastRawTotalsBaseline: rawTotalsBaseline,
            lastRawTotalsWatermark: tracker.watermark,
            seenRawTotals: tracker.seenRawTotals,
            hasDivergentTotals: sawDivergentTotals && !Self.codexTotalsEqual(rawTotalsBaseline, previousTotals),
            hasInterleavedTotals: tracker.sawInterleavedTotals,
            lastCodexTurnID: currentTurnID,
            sessionId: sessionId,
            forkedFromId: forkedFromId,
            dependsOnParentTotals: forkedFromId != nil
                && (candidateBoundaryDependsOnParentTotals
                    || (subagentCounterSemantics != .independent && !usesLocalSubagentBoundary)),
            projectPath: projectPath,
            codexSession: codexSession,
            rows: rows,
            nextUsageRowIndex: codexUsageRowIndex,
            tokenSnapshots: tokenSnapshots,
            jsonlResumeState: jsonlResumeState,
            bufferedSubagentLines: parsedBytes < effectiveTargetSize
                || effectiveTargetSize < currentFileSize
                || jsonlResumeState != nil
                || hasUnresolvedForkBaseline
                ? pendingSubagentLines
                : nil,
            bufferedUnresolvedForkLines: hasUnresolvedForkBaseline
                ? bufferedUnresolvedForkLines
                : nil,
            rowSourceEndOffsets: rowSourceEndOffsets,
            forkAccountingState: forkAccountingState,
            requestLedgerState: requestLedger.responseIDs.isEmpty && requestLedger.legacyRowIndices.isEmpty
                && requestLedger.turnModels.isEmpty && requestLedger.activeTurnID == nil
                && requestLedger.sessionID == sessionId && requestLedger.threadPriority == nil
                && requestLedger.priorityTurnIDs?.isEmpty != false
                && requestLedger.threadUltrafast != true
                && requestLedger.ultrafastTurnIDs?.isEmpty != false
                && requestLedger.lastLedgerTotal == nil && requestLedger.lastLegacyTotal == nil
                && (requestLedger.turnPerformance?.isEmpty ?? true)
                ? nil : requestLedger,
            replacedLegacyRowIndices: replacedLegacyRowIndices,
            ledgerLegacyPricingKeys: ledgerLegacyPricingKeys)
    }

    private static func codexTurnID(from payload: [String: Any]) -> String? {
        let containers: [[String: Any]?] = [payload, payload["info"] as? [String: Any]]
        for container in containers.compactMap(\.self) {
            for key in ["turn_id", "turnId", "id"] {
                if let value = container[key] as? String, !value.isEmpty { return value }
            }
        }
        return nil
    }

    private enum CodexFileScanOutcome {
        case processed
        case deferred
    }

    private static func hydrateCodexScanHistory(
        for fileURL: URL,
        context: CodexFileScanContext,
        cache: inout CostUsageCache) -> Bool
    {
        let hydratedPaths = context.resources.scanHistoryHydrator.hydrate(
            for: [fileURL],
            cache: &cache)
        for path in hydratedPaths {
            context.resources.inheritedResolver.updateCachedUsage(
                fileURL: URL(fileURLWithPath: path),
                usage: cache.files[path])
        }
        return context.resources.scanHistoryHydrator.isHydrated(for: [fileURL], cache: cache)
    }

    private static func scanCodexFile(
        fileURL: URL,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState,
        loadHistoryBeforeFreshness: Bool = false) throws -> CodexFileScanOutcome
    {
        try context.checkCancellation?()
        if cache.files[fileURL.path]?.codexArchived == true { return .processed }
        let metadata = Self.codexFileMetadata(fileURL: fileURL)
        if context.sourceRowRecoveryPathKeys.contains(Self.codexPathKey(fileURL))
            || cache.files[metadata.path]?.codexPendingSourcePricing != nil
        {
            guard metadata.fileId != nil, FileManager.default.isReadableFile(atPath: metadata.path) else {
                state.deferredCachePaths.insert(metadata.path)
                return .deferred
            }
        }
        defer {
            context.resources.cachePathAliasIndex.update(
                path: metadata.path,
                fileID: cache.files[metadata.path]?.codexScanFileId)
            context.resources.scanHistoryHydrator.update(path: metadata.path, usage: cache.files[metadata.path])
        }
        if let fileId = metadata.fileId, state.seenFileIds.contains(fileId) {
            Self.dropCachedCodexFile(path: metadata.path, cached: cache.files[metadata.path], cache: &cache)
            return .processed
        }
        if let deferredAliasPath = Self.reconcileCodexCachePathAliases(
            metadata: metadata,
            cache: &cache,
            aliasIndex: context.resources.cachePathAliasIndex,
            history: context.resources.scanHistoryHydrator,
            inheritedResolver: context.resources.inheritedResolver)
        {
            state.deferredCachePaths.insert(deferredAliasPath)
            return .deferred
        }

        if loadHistoryBeforeFreshness,
           !Self.hydrateCodexScanHistory(for: fileURL, context: context, cache: &cache)
        {
            state.deferredCachePaths.insert(metadata.path)
            return .deferred
        }
        var cached = cache.files[metadata.path]
        var input = CodexFileScanInput(fileURL: fileURL, metadata: metadata, cached: cached)
        if try Self.keepCachedCodexFileIfFresh(input: input, context: context, cache: &cache, state: &state) {
            return .processed
        }
        if !loadHistoryBeforeFreshness {
            guard Self.hydrateCodexScanHistory(for: fileURL, context: context, cache: &cache) else {
                state.deferredCachePaths.insert(metadata.path)
                return .deferred
            }
            cached = cache.files[metadata.path]
            input = CodexFileScanInput(fileURL: fileURL, metadata: metadata, cached: cached)
            if try Self.keepCachedCodexFileIfFresh(
                input: input,
                context: context,
                cache: &cache,
                state: &state)
            {
                return .processed
            }
        }

        let pendingWorkBytes = Self.pendingCodexScanWorkBytes(metadata: metadata, cached: cached)
        let allowedWorkBytes: Int64
        if let budget = context.scanBudget {
            switch budget.admit(workBytes: pendingWorkBytes) {
            case let .allow(allowance):
                allowedWorkBytes = allowance
            case .deferBudget:
                Self.log.debug(
                    "Deferring Codex session cost scan until a later refresh",
                    metadata: [
                        "path": metadata.path,
                        "pendingBytes": "\(pendingWorkBytes)",
                        "consumed": "\(budget.bytesConsumed)",
                        "limit": "\(budget.maxBytesPerRefresh)",
                    ])
                // Preserve stale cache so later refreshes can resume catch-up.
                return .deferred
            }
        } else {
            allowedWorkBytes = pendingWorkBytes
        }

        if try Self.appendCodexFileIncrementIfPossible(
            input: input,
            context: context,
            cache: &cache,
            state: &state,
            maxBytesToRead: allowedWorkBytes)
        {
            context.scanBudget?.consume(workBytes: allowedWorkBytes)
            return .processed
        }
        let fullRescanWorkBytes = max(0, metadata.size)
        let fullRescanAllowedBytes: Int64
        if fullRescanWorkBytes == pendingWorkBytes {
            fullRescanAllowedBytes = allowedWorkBytes
        } else if let budget = context.scanBudget {
            budget.release(workBytes: allowedWorkBytes)
            switch budget.admit(workBytes: fullRescanWorkBytes) {
            case let .allow(allowance):
                fullRescanAllowedBytes = allowance
            case .deferBudget:
                // No work was consumed by the rejected incremental path, so this is only
                // reachable when the refresh budget has no allowance for the full rescan.
                return .deferred
            }
        } else {
            fullRescanAllowedBytes = fullRescanWorkBytes
        }

        try Self.rescanCodexFile(
            input: input,
            context: context,
            cache: &cache,
            state: &state,
            maxBytesToRead: fullRescanAllowedBytes)
        context.scanBudget?.consume(workBytes: fullRescanAllowedBytes)
        return .processed
    }

    static func pendingCodexScanWorkBytes(metadata: CodexFileMetadata, cached: CostUsageFileUsage?) -> Int64 {
        // Called only after keepCachedCodexFileIfFresh failed. Forced rescans, priority invalidation,
        // and other paths that reread JSONL must still charge the file; the sole zero-work exception
        // is a validated same-size buffered replay.
        guard let cached, cached.hasCurrentCodexParser else { return max(0, metadata.size) }
        if Self.isValidatedSameSizeBufferedCodexForkRetry(metadata: metadata, cached: cached) {
            return 0
        }
        if Self.isAppendSafeBufferedCodexForkResume(metadata: metadata, cached: cached) {
            let startOffset = cached.parsedBytes ?? cached.size
            return max(0, metadata.size - startOffset)
        }
        if cached.codexScanComplete == false {
            if let targetSize = Self.codexResumableScanTargetSize(metadata: metadata, cached: cached),
               let parsedBytes = cached.parsedBytes
            {
                return max(0, targetSize - parsedBytes)
            }
            if Self.isValidatedCodexFrozenTargetTail(metadata: metadata, cached: cached),
               cached.forkedFromId == nil || cached.codexBufferedSubagentLines?.isEmpty == false
            {
                let startOffset = cached.parsedBytes ?? cached.size
                return max(0, metadata.size - startOffset)
            }
            return max(0, metadata.size)
        }
        let startOffset = cached.parsedBytes ?? cached.size
        if Self.isValidatedCodexFrozenTargetTail(metadata: metadata, cached: cached),
           cached.forkedFromId == nil || cached.codexBufferedSubagentLines?.isEmpty == false
        {
            return max(0, metadata.size - startOffset)
        }
        if metadata.size > cached.size,
           startOffset > 0,
           startOffset <= metadata.size,
           cached.forkedFromId == nil
        {
            return max(0, metadata.size - startOffset)
        }
        return max(0, metadata.size)
    }

    private static func makeCodexRefreshPlan(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        now: Date,
        nowMs: Int64,
        options: Options) -> CodexRefreshPlan
    {
        let refreshMs = Int64(max(0, options.refreshMinIntervalSeconds) * 1000)
        let roots = self.codexSessionsRoots(options: options)
        let rootsFingerprint = Self.codexRootsFingerprint(roots)
        let rootsChanged = cache.roots != rootsFingerprint
        let windowExpanded = Self.requestedWindowExpandsCache(range: range, cache: cache)
        let sourceRowRecoveryPathKeys: Set<String> = if !options.forceRescan, !rootsChanged {
            Self.codexSourceRowRecoveryPathKeys(cache: cache, range: range, roots: roots)
        } else {
            []
        }
        let preserveUnavailableHistoryDuringRecovery = !options.forceRescan && !rootsChanged
            && (!sourceRowRecoveryPathKeys.isEmpty || cache.files.values.contains {
                $0.codexPendingSourcePricing != nil
            })
        let pricingMetadataMigrationPathKeys = Set(cache.files.compactMap { path, usage in
            usage.codexArchived != true && Self.needsCodexPricingMetadata(usage, range: range)
                ? Self.codexPathKey(URL(fileURLWithPath: path))
                : nil
        })
        let needsPricingMetadataMigration = !pricingMetadataMigrationPathKeys.isEmpty
        let eventWhitespaceMigrationPathKeys = Set(cache.files.compactMap { path, usage in
            usage.hasCurrentCodexParser ? nil : Self.codexPathKey(URL(fileURLWithPath: path))
        })
        let needsProjectMetadataMigration = cache.codexProjectMetadataVersion != Self.codexProjectMetadataVersion
        let modelsDevLoad = ModelsDevCache.load(now: now, cacheRoot: options.cacheRoot)
        let modelsDevCatalog = modelsDevLoad.artifact?.catalog
        let codexPricingKey = Self.codexPricingKey(modelsDevArtifact: modelsDevLoad.artifact)
        let pricingKeyChanged = cache.codexPricingKey != codexPricingKey
        let codexPriorityMetadataKey = Self.codexPriorityMetadataKey(databaseURL: options.codexTraceDatabaseURL)
        let hasPriorityMetadata = codexPriorityMetadataKey.hasPrefix("sqlite:")
        let detectedPriorityMetadataChanged = Self.codexPriorityMetadataChanged(
            old: cache.codexPriorityMetadataKey,
            new: codexPriorityMetadataKey)
        let turnIDCacheMigrationPathKeys = hasPriorityMetadata ? Set(cache.files.compactMap { path, usage in
            usage.codexArchived != true && usage.codexTurnIDs == nil && usage.touchesCodexScanWindow(
                sinceKey: range.scanSinceKey,
                untilKey: range.scanUntilKey,
                calendar: range.calendar)
                ? Self.codexPathKey(URL(fileURLWithPath: path))
                : nil
        }) : []
        let needsTurnIDCacheMigration = !turnIDCacheMigrationPathKeys.isEmpty
        let shouldInspectPriorityTurns = options.forceRescan
            || windowExpanded
            || rootsChanged
            || needsPricingMetadataMigration
            || needsProjectMetadataMigration
            || needsTurnIDCacheMigration
            || detectedPriorityMetadataChanged
            || refreshMs == 0
            || cache.lastScanUnixMs == 0
            || nowMs - cache.lastScanUnixMs > refreshMs
        let resolvedPriorityDatabaseURL = Self.resolvedCodexPriorityDatabaseURL(options.codexTraceDatabaseURL)
        if shouldInspectPriorityTurns {
            if options.forceRescan {
                Self.dropCodexPriorityTurnsMemo(databaseURL: resolvedPriorityDatabaseURL)
            } else {
                Self.seedCodexPriorityTurnsMemoIfEmpty(
                    cache.codexPriorityTurnsCursor,
                    databaseURL: resolvedPriorityDatabaseURL)
            }
        }
        let previouslyObservedDatabase = cache.codexPriorityMetadataKey
            == "sqlite:\(resolvedPriorityDatabaseURL.standardizedFileURL.path)"
        let priorityResolution = shouldInspectPriorityTurns ? Self.resolveCodexPriorityTurns(
            databaseURL: resolvedPriorityDatabaseURL,
            sinceDayKey: range.scanSinceKey,
            untilDayKey: range.scanUntilKey,
            expectExistingDatabase: previouslyObservedDatabase) : nil
        let priorityTurns = priorityResolution?.turns
            ?? Self.validatedPriorityTurns(cache: cache, calendar: range.calendar)
        let priorityValidationPending = priorityResolution?.validationPending ?? false
        let priorityMetadataChanged = detectedPriorityMetadataChanged && !priorityValidationPending
        let priorityTurnsCursor = shouldInspectPriorityTurns && !priorityValidationPending
            ? Self.codexPriorityTurnsPersistedCursor(databaseURL: resolvedPriorityDatabaseURL)
            : nil
        let priorityTurnKeys = Self.codexPriorityTurnKeys(priorityTurns, calendar: range.calendar)
        let priorityTurnIDsByDay = Self.codexPriorityTurnIDsByDay(priorityTurns, calendar: range.calendar)
        let priorityTurnsChanged = shouldInspectPriorityTurns
            && !priorityValidationPending
            && hasPriorityMetadata
            && Self.codexPriorityTurnKeysChanged(
                old: cache.codexPriorityTurnKeys,
                new: priorityTurnKeys,
                range: range)
        let changedPriorityTurnIDs = shouldInspectPriorityTurns && !priorityValidationPending && hasPriorityMetadata
            ? Self.changedPriorityTurnIDs(
                old: cache.codexPriorityTurnIDsByDay,
                new: priorityTurnIDsByDay,
                oldKeys: cache.codexPriorityTurnKeys,
                newKeys: priorityTurnKeys,
                range: range)
            : []
        let requiresAllFilesForCacheWideMigration = !cache.files.isEmpty
            && (pricingKeyChanged
                || needsProjectMetadataMigration
                || priorityMetadataChanged
                || priorityTurnsChanged)
        let cacheWideMigrationPendingPathKeys = pricingMetadataMigrationPathKeys
            .union(turnIDCacheMigrationPathKeys)
            .union(eventWhitespaceMigrationPathKeys)
            .union(sourceRowRecoveryPathKeys)
        let requiresCacheWideFileReprocessing = requiresAllFilesForCacheWideMigration
            || !cacheWideMigrationPendingPathKeys.isEmpty
        let shouldRefresh = options.forceRescan
            || !eventWhitespaceMigrationPathKeys.isEmpty
            || !sourceRowRecoveryPathKeys.isEmpty
            || windowExpanded
            || rootsChanged
            || needsPricingMetadataMigration
            || pricingKeyChanged
            || needsProjectMetadataMigration
            || needsTurnIDCacheMigration
            || priorityMetadataChanged
            || priorityTurnsChanged
            || priorityValidationPending
            || refreshMs == 0
            || cache.lastScanUnixMs == 0
            || nowMs - cache.lastScanUnixMs > refreshMs

        return CodexRefreshPlan(
            refreshMs: refreshMs,
            roots: roots,
            rootsFingerprint: rootsFingerprint,
            rootsChanged: rootsChanged,
            windowExpanded: windowExpanded,
            needsPricingMetadataMigration: needsPricingMetadataMigration,
            needsProjectMetadataMigration: needsProjectMetadataMigration,
            modelsDevCatalog: modelsDevCatalog,
            codexPricingKey: codexPricingKey,
            codexPriorityMetadataKey: codexPriorityMetadataKey,
            hasPriorityMetadata: hasPriorityMetadata,
            priorityTurns: priorityTurns,
            priorityTurnKeys: priorityTurnKeys,
            priorityTurnIDsByDay: priorityTurnIDsByDay,
            inspectedPriorityTurns: shouldInspectPriorityTurns,
            priorityValidationPending: priorityValidationPending,
            priorityTurnsCursor: priorityTurnsCursor,
            priorityMetadataChanged: priorityMetadataChanged,
            priorityTurnsChanged: priorityTurnsChanged,
            needsTurnIDCacheMigration: needsTurnIDCacheMigration,
            changedPriorityTurnIDs: changedPriorityTurnIDs,
            requiresAllFilesForCacheWideMigration: requiresAllFilesForCacheWideMigration,
            cacheWideMigrationPendingPathKeys: cacheWideMigrationPendingPathKeys,
            sourceRowRecoveryPathKeys: sourceRowRecoveryPathKeys,
            preserveUnavailableHistoryDuringRecovery: preserveUnavailableHistoryDuringRecovery,
            requiresCacheWideFileReprocessing: requiresCacheWideFileReprocessing,
            shouldRefresh: shouldRefresh)
    }

    private static func loadCodexCache(
        options: Options,
        range: CostUsageDayRange) -> CostUsageStoreLoad
    {
        CostUsageStoreAccess.load(
            cacheRoot: options.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: options),
            calendar: range.calendar)
    }

    final class CodexScanHistoryHydrator {
        private let store: CostUsageStore
        private let receipt: CostUsageStore.CodexBaselineReceipt
        private(set) var unloadedTokenPaths: Set<String>
        private var pathsByKey: [String: Set<String>] = [:]
        private var pathsBySessionID: [String: Set<String>] = [:]
        private var keyByPath: [String: String] = [:]
        private var sessionIDByPath: [String: String] = [:]

        init(load: CostUsageStoreLoad) {
            self.store = load.store
            self.receipt = load.receipt
            self.unloadedTokenPaths = load.unloadedTokenSnapshotPaths
            for (path, usage) in load.cache.files {
                self.update(path: path, usage: usage)
            }
        }

        func update(path: String, usage: CostUsageFileUsage?) {
            self.removeIndex(path: path)
            guard let usage else {
                self.unloadedTokenPaths.remove(path)
                return
            }
            let key = CostUsageScanner.codexPathKey(URL(fileURLWithPath: path))
            self.keyByPath[path] = key
            self.pathsByKey[key, default: []].insert(path)
            if let sessionID = usage.sessionId, !sessionID.isEmpty {
                self.sessionIDByPath[path] = sessionID
                self.pathsBySessionID[sessionID, default: []].insert(path)
            }
        }

        func removeHistory(path: String) {
            self.unloadedTokenPaths.remove(path)
            self.removeIndex(path: path)
        }

        private func removeIndex(path: String) {
            if let key = self.keyByPath.removeValue(forKey: path) {
                self.pathsByKey[key]?.remove(path)
                if self.pathsByKey[key]?.isEmpty == true {
                    self.pathsByKey.removeValue(forKey: key)
                }
            }
            if let sessionID = self.sessionIDByPath.removeValue(forKey: path) {
                self.pathsBySessionID[sessionID]?.remove(path)
                if self.pathsBySessionID[sessionID]?.isEmpty == true {
                    self.pathsBySessionID.removeValue(forKey: sessionID)
                }
            }
        }

        func isHydrated(for files: [URL], cache: CostUsageCache) -> Bool {
            self.tokenHistoryPaths(for: files, cache: cache).isDisjoint(with: self.unloadedTokenPaths)
        }

        @discardableResult
        func hydrate(for files: [URL], cache: inout CostUsageCache) -> Set<String> {
            guard !self.unloadedTokenPaths.isEmpty else { return [] }
            let paths = self.tokenHistoryPaths(for: files, cache: cache).intersection(self.unloadedTokenPaths)
            guard !paths.isEmpty,
                  let snapshotsByPath = self.store.syncLoadCodexTokenSnapshotsIfAvailable(
                      paths: paths,
                      receipt: self.receipt)
            else { return [] }
            for path in paths {
                guard var usage = cache.files[path], let snapshots = snapshotsByPath[path] else { continue }
                usage.codexTokenSnapshots = snapshots
                usage.codexTokenCheckpoints = CostUsageScanner.codexTokenCheckpoints(for: snapshots)
                cache.files[path] = usage
                self.unloadedTokenPaths.remove(path)
            }
            return paths
        }

        private func tokenHistoryPaths(for files: [URL], cache: CostUsageCache) -> Set<String> {
            var pending = files.flatMap { self.pathsByKey[CostUsageScanner.codexPathKey($0)] ?? [] }
            var visited: Set<String> = []
            while let path = pending.popLast() {
                guard visited.insert(path).inserted,
                      let parentID = cache.files[path]?.forkedFromId,
                      !parentID.isEmpty
                else { continue }
                pending.append(contentsOf: self.pathsBySessionID[parentID] ?? [])
            }
            return visited
        }
    }

    private static func codexPreviousReportCandidate(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        plan: CodexRefreshPlan,
        options: Options) -> CostUsageCodexPreviousReport?
    {
        let currentScanIsPending = cache.codexScanCatchUpPending == true
            || cache.files.values.contains(where: \.hasPendingCodexScanWork)
        if currentScanIsPending,
           let previous = self.codexPreviousReport(
               cache: cache,
               range: range,
               rootsFingerprint: plan.rootsFingerprint)
        {
            return previous
        }

        // A routine bounded refresh can turn an established cache back into pending while it
        // validates a growing active tail. Snapshot the established report before any refresh,
        // not only explicit rescans, so presentation can remain stable until catch-up converges.
        guard plan.shouldRefresh,
              !currentScanIsPending,
              !cache.days.isEmpty,
              CostUsageStoreReadView(cache: cache, purpose: .report).historyCoverageIsEstablished(
                  range: range, rootsFingerprint: plan.rootsFingerprint)
        else { return nil }

        let priorityTurns = if plan.priorityValidationPending {
            Self.validatedPriorityTurns(cache: cache, calendar: range.calendar)
        } else {
            plan.priorityTurns
        }
        let report = self.buildCodexReportFromCache(
            cache: cache,
            range: range,
            modelsDevCatalog: plan.modelsDevCatalog,
            modelsDevCacheRoot: options.cacheRoot,
            priorityTurns: priorityTurns)
        return CostUsageCodexPreviousReport(
            report: report,
            cache: cache,
            reportSinceKey: range.sinceKey,
            reportUntilKey: range.untilKey)
    }

    static func codexPreviousReport(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        rootsFingerprint: [String: Int64]) -> CostUsageCodexPreviousReport?
    {
        guard cache.codexScanCatchUpPending == true,
              let previous = cache.codexPreviousReport,
              previous.matches(
                  scanSinceKey: range.sinceKey,
                  scanUntilKey: range.untilKey,
                  timeZoneIdentifier: range.calendar.timeZone.identifier,
                  roots: rootsFingerprint)
        else { return nil }
        return previous
    }

    // swiftlint:disable:next function_parameter_count
    private static func saveCodexCache(
        _ cache: inout CostUsageCache,
        store: CostUsageStore,
        receipt: CostUsageStore.CodexBaselineReceipt,
        range: CostUsageDayRange,
        history: CodexScanHistoryHydrator,
        previousReport: CostUsageCodexPreviousReport?)
    {
        // The serial scan queue remains the per-process writer boundary. The store actor owns
        // the sole writable connection; app and CLI readers take independent WAL snapshots.
        let saveResult = CostUsageStoreAccess.save(
            store: store,
            cache: cache,
            calendar: range.calendar,
            requestedScanWindow: (sinceKey: range.scanSinceKey, untilKey: range.scanUntilKey),
            reportWindow: (sinceKey: range.sinceKey, untilKey: range.untilKey),
            unloadedTokenSnapshotPaths: history.unloadedTokenPaths,
            skipIdenticalContent: true,
            receipt: receipt)
        if saveResult.catchUpRequired {
            cache.codexScanCatchUpPending = true
            cache.codexPreviousReport = previousReport
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func loadCodexDaily(
        range: CostUsageDayRange,
        now: Date,
        options: Options,
        checkCancellation: CancellationCheck?) throws -> CostUsageDailyReport
    {
        let loadedCache = Self.loadCodexCache(options: options, range: range)
        defer { loadedCache.release() }
        var cache = loadedCache.cache
        let history = CodexScanHistoryHydrator(load: loadedCache)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        // Timed warm refreshes can become catch-up work too. Keep their actual discovery range
        // compatible with retained coverage, so a wider caller can resume instead of reseeding it.
        let roots = Self.codexSessionsRoots(options: options)
        let hasTimeLimit = options.codexScanBudgetForTesting?.hasTimeLimit
            ?? ((options.maxCodexScanDurationPerRefresh ?? 0) > 0)
        // Keep the full window until legacy and partially parsed files finish, even after their marker changes.
        let unfinishedScanStart = cache.roots == Self.codexRootsFingerprint(roots)
            && cache.files.values.contains { !$0.hasCurrentCodexParser || $0.codexScanComplete == false }
            ? cache.scanSinceKey : nil
        var retainedScanStart: String? = if let pending = cache.codexActiveLookbackState,
                                            pending.rootPaths == roots.map(Self.codexResolvedPath).sorted()
        {
            pending.scanSinceKey
        } else if hasTimeLimit, cache.roots == Self.codexRootsFingerprint(roots) {
            cache.scanSinceKey
        } else {
            nil
        }
        if let unfinishedScanStart {
            retainedScanStart = [retainedScanStart, unfinishedScanStart].compactMap(\.self).min()
        }
        let scanRange: CostUsageDayRange = if !options.forceRescan,
                                              cache.timeZoneIdentifier == range.calendar.timeZone.identifier,
                                              cache.scanUntilKey == range.scanUntilKey || unfinishedScanStart != nil,
                                              let retainedScanStart
        {
            range.retainingScanWindow(
                since: retainedScanStart,
                until: cache.scanUntilKey ?? range.scanUntilKey)
        } else {
            range
        }
        let plan = Self.makeCodexRefreshPlan(cache: cache, range: scanRange, now: now, nowMs: nowMs, options: options)
        let previousReport = Self.codexPreviousReportCandidate(
            cache: cache,
            range: range,
            plan: plan,
            options: options)

        // A transient trace-database failure must not make this refresh look complete. Keep the
        // last published cache (including its freshness timestamp and durable priority cursor)
        // untouched so the next refresh retries validation against the same baseline.
        if plan.priorityValidationPending {
            guard cache.roots == plan.rootsFingerprint,
                  cache.timeZoneIdentifier == range.calendar.timeZone.identifier
            else { return CostUsageDailyReport(data: [], summary: nil) }
            return previousReport?.report ?? Self.buildCodexReportFromCache(
                cache: cache,
                range: range,
                modelsDevCatalog: plan.modelsDevCatalog,
                modelsDevCacheRoot: options.cacheRoot,
                priorityTurns: Self.validatedPriorityTurns(cache: cache, calendar: range.calendar))
        }

        if plan.shouldRefresh {
            let range = scanRange
            try checkCancellation?()
            if options.forceRescan {
                let archived = cache.files.filter { $0.value.codexArchived == true }
                for path in cache.files.keys where archived[path] == nil {
                    history.removeHistory(path: path)
                }
                cache = CostUsageCache()
                cache.files = archived
                for usage in archived.values {
                    Self.applyFileDays(cache: &cache, fileDays: usage.days, sign: 1)
                }
            }

            // Bookkeeping shares one snapshot; parsing and completion still revalidate live files.
            var listingMetadataByPath: [String: CodexFileMetadata] = [:]
            func listingMetadata(_ url: URL) -> CodexFileMetadata {
                let path = url.path
                if let cached = listingMetadataByPath[path] { return cached }
                options.codexScanWorkRecorderForTesting?.recordCodexListingMetadataRead()
                let metadata = Self.codexFileMetadata(fileURL: url)
                listingMetadataByPath[path] = metadata
                return metadata
            }
            let cachedSinceKey = cache.scanSinceKey
            let cachedUntilKey = cache.scanUntilKey
            let shouldRunColdCacheLookback = cache.files.isEmpty || plan.rootsChanged
            let coldCacheLookbackStart = Self.localStartOfDay(range.scanSinceKey, calendar: options.calendar)
            let scanBudget = options.codexScanBudgetForTesting ?? CodexScanBudget(
                maxFileBytes: options.maxCodexSessionFileBytes,
                maxBytesPerRefresh: options.maxCodexScanBytesPerRefresh,
                maxDuration: options.maxCodexScanDurationPerRefresh)
            defer { options.codexScanDidYieldBeforeFileAttempt?(scanBudget.yieldedBeforeFileAttempt) }
            var activeLookbackState = Self.codexActiveLookbackState(
                cache: cache,
                roots: plan.roots,
                scanSinceKey: range.scanSinceKey,
                includeLegacyRecursiveScan: shouldRunColdCacheLookback)
            let activeLookbackStateWasReset = cache.codexActiveLookbackState.map {
                $0.scanSinceKey != activeLookbackState.scanSinceKey
                    || $0.rootPaths != activeLookbackState.rootPaths
            } ?? true
            let isExactInventoryProofPass = scanBudget.hasTimeLimit
                && !options.forceRescan
                && cache.codexActiveLookbackState != nil
                && Self.codexBoundedDiscoveryIsComplete(activeLookbackState)
                && !plan.requiresCacheWideFileReprocessing
            let shouldBoundCatchUp = !options.forceRescan
                && (scanBudget.hasTimeLimit || scanBudget.maxFileBytes > 0 || scanBudget.maxBytesPerRefresh > 0)
                && ((scanBudget.hasTimeLimit && cache.files.isEmpty)
                    || cache.codexScanCatchUpPending == true
                    || cache.files.values.contains(where: \.hasPendingCodexScanWork)
                    || cache.codexActiveLookbackState != nil
                    || plan.requiresCacheWideFileReprocessing)
            let shouldPageDiscovery = scanBudget.hasTimeLimit && shouldBoundCatchUp && !isExactInventoryProofPass
            if shouldBoundCatchUp, !scanBudget.hasTimeLimit || activeLookbackStateWasReset {
                Self.appendCodexActiveLookbackPaths(
                    cache.files.keys.sorted().filter { cache.files[$0]?.hasPendingCodexScanWork == true }
                        .map { URL(fileURLWithPath: $0) },
                    state: &activeLookbackState)
            }
            let migrationQueueOwnsCachedPaths = plan.requiresCacheWideFileReprocessing
                || activeLookbackState.cacheWideMigrationQueueActive == true
            let discoveryExcludedPathKeys = migrationQueueOwnsCachedPaths
                ? Set(cache.files.keys.map { Self.codexPathKey(URL(fileURLWithPath: $0)) })
                : []
            var seenPaths: Set<String> = []
            var fileURLsByPathKey: [String: URL] = [:]
            var files: [URL] = []
            var remainingDiscoveryVisits = Self.codexCatchUpScanCandidateLimit
            for root in plan.roots {
                if shouldPageDiscovery {
                    Self.advanceCodexCurrentWindow(
                        root: root,
                        range: range,
                        preferNewest: options.preferNewestCodexSessionsFirst,
                        remainingDiscoveryVisits: &remainingDiscoveryVisits,
                        excludedPendingPathKeys: discoveryExcludedPathKeys,
                        workRecorder: options.codexScanWorkRecorderForTesting,
                        listingMetadata: listingMetadata,
                        state: &activeLookbackState)
                } else {
                    let rootFiles = Self.listCodexSessionFiles(
                        root: root,
                        scanSinceKey: range.scanSinceKey,
                        scanUntilKey: range.scanUntilKey,
                        includeRecursive: options.forceRescan || isExactInventoryProofPass,
                        calendar: options.calendar,
                        workRecorder: options.codexScanWorkRecorderForTesting)
                    for path in rootFiles.map(\.path).sorted() {
                        let pathKey = Self.codexPathKey(standardizedPath: path)
                        guard seenPaths.insert(pathKey).inserted else { continue }
                        let canonicalFileURL = URL(fileURLWithPath: pathKey, isDirectory: false)
                        fileURLsByPathKey[pathKey] = canonicalFileURL
                        files.append(canonicalFileURL)
                    }
                }

                // The lookback runs on every refresh, not just cold ones: a session
                // resumed in an older date partition is appended to in place, so the
                // in-window partition listing never sees it and `cachedCodexSessionFiles`
                // cannot either until it has been scanned once. Without this, such a
                // session's usage stays invisible until a forced rescan.
                //
                // Partition discovery and any discovered candidates persist across bounded
                // passes. That prevents a small budget from restarting at the oldest day or
                // rediscovering a file without ever leaving enough budget to parse it.
                if isExactInventoryProofPass {
                    let rootPath = Self.codexResolvedPath(root)
                    activeLookbackState.completedRootPaths = Array(
                        Set(activeLookbackState.completedRootPaths).union([rootPath])).sorted()
                    activeLookbackState.legacyRecursivePendingRootPaths.removeAll { $0 == rootPath }
                    activeLookbackState.nextDayKeyByRoot.removeValue(forKey: rootPath)
                    activeLookbackState.nextDirectoryOffsetByRoot?.removeValue(forKey: rootPath)
                } else if let coldCacheLookbackStart {
                    if shouldPageDiscovery {
                        Self.advanceCodexActiveLookbackPage(
                            root: root,
                            range: range,
                            modifiedSince: coldCacheLookbackStart,
                            preferNewest: options.preferNewestCodexSessionsFirst,
                            remainingDiscoveryVisits: &remainingDiscoveryVisits,
                            excludedPendingPathKeys: discoveryExcludedPathKeys,
                            workRecorder: options.codexScanWorkRecorderForTesting,
                            listingMetadata: listingMetadata,
                            state: &activeLookbackState)
                    } else {
                        Self.advanceCodexActiveLookback(
                            root: root,
                            range: range,
                            modifiedSince: coldCacheLookbackStart,
                            scanBudget: scanBudget,
                            state: &activeLookbackState)
                    }
                }
            }
            if !shouldBoundCatchUp, !options.forceRescan, scanBudget.hasTimeLimit {
                // Timed warm discovery was exhaustive; preserve it only for this resume path.
                activeLookbackState.completedCurrentWindowRootPaths = activeLookbackState.rootPaths
                activeLookbackState.completedCurrentWindowFlatRootPaths = activeLookbackState.rootPaths
            }
            let discoveredFiles = files

            let materializedPendingPathCount = Self.appendPendingCodexActiveLookbackFiles(
                state: &activeLookbackState,
                context: CodexPendingLookbackAppendContext(
                    roots: plan.roots,
                    maxCount: shouldBoundCatchUp ? Self.codexCatchUpScanCandidateLimit : nil,
                    validateRoots: activeLookbackStateWasReset),
                seenPaths: &seenPaths,
                fileURLsByPathKey: &fileURLsByPathKey,
                files: &files)
            let hasUnmaterializedPendingPaths = activeLookbackState.pendingFilePaths
                .count > materializedPendingPathCount

            if !shouldPageDiscovery {
                for fileURL in Self.cachedCodexSessionFiles(
                    cache: cache,
                    range: range,
                    roots: plan.roots,
                    excludingPaths: seenPaths)
                    .sorted(by: { $0.path < $1.path })
                {
                    let pathKey = Self.codexPathKey(fileURL)
                    seenPaths.insert(pathKey)
                    fileURLsByPathKey[pathKey] = fileURL
                    files.append(fileURL)
                }
            }

            let inventoryPathKeys = shouldPageDiscovery
                ? Set(cache.files.keys.map { Self.codexPathKey(URL(fileURLWithPath: $0)) })
                .union(fileURLsByPathKey.keys)
                : Set(fileURLsByPathKey.keys)
            if shouldBoundCatchUp, !scanBudget.hasTimeLimit {
                // Full byte-only discovery also sees appends to known completed files and
                // files that were discovered but never admitted on an earlier pass.
                let dirtyFiles = files.filter { fileURL in
                    guard let usage = cache.files[fileURL.path], usage.codexScanComplete == true,
                          !usage.hasPendingCodexForkRetry else { return true }
                    let metadata = listingMetadata(fileURL)
                    return Self.codexLogicalTargetHasUnconsumedTail(metadata: metadata, cached: usage)
                        || usage.size != metadata.size || usage.mtimeUnixMs != metadata.mtimeUnixMs
                        || usage.codexScanFileId != metadata.fileId
                }
                Self.appendCodexActiveLookbackPaths(
                    options.preferNewestCodexSessionsFirst
                        ? Self.sortedCodexSessionFilesNewestFirst(dirtyFiles, metadata: listingMetadata) : dirtyFiles,
                    state: &activeLookbackState)
            }
            let cacheWideMigrationNeedsQueueReseed = Self.cacheWideMigrationNeedsQueueReseed(
                plan: plan,
                inventoryPathKeys: inventoryPathKeys,
                state: activeLookbackState)
            let migrationSeedPathKeys = cacheWideMigrationNeedsQueueReseed
                ? (options.preferNewestCodexSessionsFirst
                    ? Self.sortedCodexSessionFilesNewestFirst(
                        inventoryPathKeys.map { URL(fileURLWithPath: $0, isDirectory: false) },
                        metadata: listingMetadata)
                    : inventoryPathKeys.sorted().map { URL(fileURLWithPath: $0) })
                .map(Self.codexPathKey)
                : nil
            if cacheWideMigrationNeedsQueueReseed {
                activeLookbackState.cacheWideMigrationQueueActive = true
            }
            // One-shot metadata keys can advance in this pass because the durable queue now owns
            // every required revisit. Later passes observe the new key and drain the queue without reseeding.
            let shouldSeedBoundedQueue = activeLookbackStateWasReset || cacheWideMigrationNeedsQueueReseed
            var filePathsInScan = seenPaths
            if activeLookbackState.cacheWideMigrationQueueActive == true {
                filePathsInScan.formUnion(inventoryPathKeys)
            }
            Self.seedOrExtendCodexActiveLookbackQueue(
                context: CodexActiveLookbackQueueUpdateContext(
                    seedFiles: files,
                    migrationSeedPathKeys: migrationSeedPathKeys,
                    discoveredFiles: discoveredFiles,
                    previousDiscovery: cache.codexSessionDiscovery,
                    shouldBoundCatchUp: shouldBoundCatchUp,
                    shouldSeedBoundedQueue: shouldSeedBoundedQueue,
                    preferNewest: options.preferNewestCodexSessionsFirst,
                    listingMetadata: listingMetadata),
                state: &activeLookbackState)
            let canExtendSelectedPrefix = shouldSeedBoundedQueue
                || (!isExactInventoryProofPass && !hasUnmaterializedPendingPaths)
            let boundedQueuePathCount = canExtendSelectedPrefix
                ? min(Self.codexCatchUpScanCandidateLimit, activeLookbackState.pendingFilePaths.count)
                : materializedPendingPathCount
            let refreshSelection = Self.codexFilesScheduledForRefresh(
                files,
                activeLookbackState: &activeLookbackState,
                context: CodexRefreshCandidateSelectionContext(
                    fileURLsByPathKey: fileURLsByPathKey,
                    shouldBoundCatchUp: shouldBoundCatchUp,
                    boundedQueuePathCount: boundedQueuePathCount,
                    preferNewest: options.preferNewestCodexSessionsFirst,
                    listingMetadata: listingMetadata,
                    workRecorder: options.codexScanWorkRecorderForTesting))
            let filesScheduledForRefresh = refreshSelection.files
            let completionStatesBeforeScan = Self.codexCompletionStates(
                paths: filesScheduledForRefresh.prefix(Self.codexCatchUpScanCandidateLimit).map(\.path),
                cache: cache,
                includePreviouslyCompletedSnapshots: true)
            let fileIndex = CodexSessionFileIndex(
                files: files,
                roots: plan.roots,
                cachedSessionFiles: Self.cachedCodexSessionIndex(
                    cache: cache,
                    roots: plan.roots,
                    knownExistingPaths: filePathsInScan,
                    archivedOnly: shouldPageDiscovery),
                cachedDiscovery: plan.rootsChanged ? nil : cache.codexSessionDiscovery,
                scanBudget: scanBudget,
                headParseObserver: self.codexSessionHeadParseObserverStore?.observer,
                checkCancellation: checkCancellation)
            let inheritedResolver = CodexInheritedTotalsResolver(
                fileIndex: fileIndex,
                checkCancellation: checkCancellation,
                scanBudget: scanBudget,
                cachedFiles: cache.files)
            let cachePathAliasIndex = CodexCachePathAliasIndex(
                files: cache.files,
                workRecorder: options.codexScanWorkRecorderForTesting)
            let resources = CodexScanResources(
                fileIndex: fileIndex,
                inheritedResolver: inheritedResolver,
                cachePathAliasIndex: cachePathAliasIndex,
                scanHistoryHydrator: history,
                projectPathResolver: CodexCanonicalProjectPathResolver(),
                modelsDevCatalog: plan.modelsDevCatalog,
                modelsDevCacheRoot: options.cacheRoot,
                priorityTurns: plan.priorityTurns)
            let scanContext = Self.codexFileScanContext(
                range: range,
                options: options,
                plan: plan,
                resources: resources,
                checkCancellation: checkCancellation,
                scanBudget: scanBudget)
            let scanResult = try Self.scanCodexFiles(
                filesScheduledForRefresh,
                context: scanContext,
                cache: &cache,
                inheritedResolver: inheritedResolver)
            filePathsInScan.formUnion(scanResult.scannedPaths.map {
                Self.codexPathKey(URL(fileURLWithPath: $0))
            })
            filePathsInScan.formUnion(scanResult.deferredCachePaths.map {
                Self.codexPathKey(URL(fileURLWithPath: $0))
            })
            let processedWithoutCachePathKeys = Set(scanResult.processedPaths.compactMap { path -> String? in
                guard cache.files[path] == nil else { return nil }
                return Self.codexPathKey(URL(fileURLWithPath: path))
            })
            filePathsInScan.subtract(processedWithoutCachePathKeys)
            let hasDeferredWork = scanBudget.resumedPartialFileCount > 0
                || scanBudget.deferredByBudgetFileCount > 0
                || scanBudget.deferredByTimeBudgetFileCount > 0
            if !shouldBoundCatchUp, !options.forceRescan, scanBudget.hasTimeLimit,
               hasDeferredWork || fileIndex.hasPendingDiscovery
            {
                Self.appendCodexActiveLookbackPaths(
                    filesScheduledForRefresh + scanResult.deferredCachePaths.sorted().map { URL(fileURLWithPath: $0) },
                    state: &activeLookbackState)
            }
            let pendingLookbackPathCount = shouldBoundCatchUp
                ? boundedQueuePathCount
                : activeLookbackState.pendingFilePaths.count
            let pendingLookbackPaths = Set(activeLookbackState.pendingFilePaths.prefix(pendingLookbackPathCount))
            let completedScheduledPaths = Self.completedCodexActiveLookbackPaths(
                scheduledFiles: filesScheduledForRefresh,
                pendingPaths: pendingLookbackPaths,
                attemptedPaths: scanResult.attemptedPaths,
                processedPaths: scanResult.processedPaths,
                cache: cache)
            let completedScheduledTailFiles = filesScheduledForRefresh.filter { fileURL in
                let resolvedPath = Self.codexResolvedPath(fileURL)
                guard completedScheduledPaths.contains(resolvedPath),
                      let usage = cache.files[fileURL.path]
                else { return false }
                let metadata = Self.codexFileMetadata(fileURL: fileURL)
                return Self.codexLogicalTargetHasUnconsumedTail(metadata: metadata, cached: usage)
            }
            var finalizedLookbackState = Self.finalizedCodexActiveLookbackState(
                activeLookbackState,
                completedFilePaths: completedScheduledPaths,
                servicedFilePaths: scanResult.processedPaths,
                completionCandidateCount: pendingLookbackPathCount,
                requiresBoundedDiscoveryCompletion: shouldPageDiscovery,
                retainCompletedStateForExactValidation: scanBudget.hasTimeLimit && pendingLookbackPathCount > 0,
                workRecorder: options.codexScanWorkRecorderForTesting)
            if var state = finalizedLookbackState, !state.pendingFilePaths.isEmpty {
                Self.appendCodexActiveLookbackPaths(completedScheduledTailFiles, state: &state)
                finalizedLookbackState = state
            }
            cache.codexActiveLookbackState = finalizedLookbackState
            if scanBudget.resumedPartialFileCount > 0
                || scanBudget.deferredByBudgetFileCount > 0
                || scanBudget.deferredByTimeBudgetFileCount > 0
            {
                Self.log.info(
                    "Codex cost scan applied work limits",
                    metadata: [
                        "partialFiles": "\(scanBudget.resumedPartialFileCount)",
                        "deferredByBudget": "\(scanBudget.deferredByBudgetFileCount)",
                        "deferredByTime": "\(scanBudget.deferredByTimeBudgetFileCount)",
                        "bytesConsumed": "\(scanBudget.bytesConsumed)",
                        "maxFileBytes": "\(scanBudget.maxFileBytes)",
                        "maxBytesPerRefresh": "\(scanBudget.maxBytesPerRefresh)",
                    ])
            }
            try checkCancellation?()

            Self.pruneForceRescanFilesOutsideWindow(
                cache: &cache,
                range: range,
                isForceRescan: options.forceRescan)

            let shouldDropAllUnscannedFiles = options.forceRescan || plan.rootsChanged || cache.files.isEmpty
                || plan.needsProjectMetadataMigration
            if !shouldPageDiscovery {
                for key in cache.files.keys
                    where !filePathsInScan.contains(Self.codexPathKey(URL(fileURLWithPath: key)))
                {
                    guard let old = cache.files[key], old.codexArchived != true else { continue }
                    if plan.preserveUnavailableHistoryDuringRecovery,
                       !FileManager.default.fileExists(atPath: key) { continue }
                    let shouldDrop = shouldDropAllUnscannedFiles ||
                        old.touchesCodexScanWindow(
                            sinceKey: range.scanSinceKey,
                            untilKey: range.scanUntilKey,
                            calendar: range.calendar)
                    guard shouldDrop else { continue }
                    Self.applyFileDays(cache: &cache, fileDays: old.days, sign: -1)
                    cache.files.removeValue(forKey: key)
                }

                for key in cache.files.keys {
                    guard !shouldDropAllUnscannedFiles else { break }
                    guard !scanResult.deferredCachePaths.contains(key) else { continue }
                    guard let old = cache.files[key], old.codexArchived != true else { continue }
                    guard old.touchesCodexScanWindow(
                        sinceKey: range.scanSinceKey,
                        untilKey: range.scanUntilKey,
                        calendar: range.calendar)
                    else { continue }
                    guard FileManager.default.fileExists(atPath: key) else {
                        if plan.preserveUnavailableHistoryDuringRecovery { continue }
                        Self.applyFileDays(cache: &cache, fileDays: old.days, sign: -1)
                        cache.files.removeValue(forKey: key)
                        continue
                    }
                }
            }

            try fileIndex.resumePendingDiscovery()

            let shouldRetainWiderWindow = !options.forceRescan && !plan
                .priorityMetadataChanged && !plan.needsTurnIDCacheMigration && !plan.needsProjectMetadataMigration
            let retainedSinceKey = shouldRetainWiderWindow
                ? [cachedSinceKey, range.scanSinceKey].compactMap(\.self).min() ?? range.scanSinceKey
                : range.scanSinceKey
            let retainedUntilKey = shouldRetainWiderWindow
                ? [cachedUntilKey, range.scanUntilKey].compactMap(\.self).max() ?? range.scanUntilKey
                : range.scanUntilKey
            let canReuseApproximateProgress = !options.forceRescan
                && !plan.rootsChanged
                && !plan.windowExpanded
                && !plan.requiresAllFilesForCacheWideMigration
                && !cacheWideMigrationNeedsQueueReseed
                && cachedSinceKey == retainedSinceKey
                && cachedUntilKey == retainedUntilKey
            Self.pruneDays(cache: &cache, sinceKey: retainedSinceKey, untilKey: retainedUntilKey)
            for usage in cache.files.values where usage.codexArchived == true {
                Self.applyFileDays(
                    cache: &cache,
                    fileDays: usage.days.filter {
                        !CostUsageDayRange.isInRange(dayKey: $0.key, since: retainedSinceKey, until: retainedUntilKey)
                    },
                    sign: 1)
            }
            cache.roots = plan.rootsFingerprint
            cache.scanSinceKey = retainedSinceKey
            cache.scanUntilKey = retainedUntilKey
            cache.codexPricingKey = plan.codexPricingKey
            cache.codexPriorityMetadataKey = plan.codexPriorityMetadataKey
            cache.codexProjectMetadataVersion = Self.codexProjectMetadataVersion
            let hasExhaustedVisitBudget = refreshSelection.exhaustedVisitBudget
            let hasKnownBoundedWork = hasDeferredWork
                || hasExhaustedVisitBudget
                || cache.codexActiveLookbackState != nil
                || fileIndex.hasPendingDiscovery
            let progressUpdate = Self.updateCodexScanProgress(
                cache: &cache,
                context: CodexScanProgressUpdateContext(
                    inventoryPaths: filePathsInScan,
                    hasKnownBoundedWork: hasKnownBoundedWork,
                    hasDeferredWork: hasDeferredWork,
                    hasExhaustedVisitBudget: hasExhaustedVisitBudget,
                    canReuseApproximateProgress: canReuseApproximateProgress,
                    pendingQueuePathCount: cache.codexActiveLookbackState?.pendingFilePaths.count,
                    isDiscoveryComplete: !fileIndex.hasPendingDiscovery,
                    completionStatesBeforeScan: completionStatesBeforeScan,
                    workRecorder: options.codexScanWorkRecorderForTesting))
            let scanProgress = progressUpdate.summary
            let canValidateExactInventory = progressUpdate.isExact
            cache.codexScanProcessedBytes = scanProgress.processedBytes
            cache.codexScanTotalBytes = scanProgress.totalBytes
            cache.codexScanCompletedFiles = scanProgress.completedFiles
            cache.codexScanTotalFiles = scanProgress.totalFiles
            cache.codexSessionDiscovery = fileIndex.persistedState
            let catchUpPending = !canValidateExactInventory
                || scanProgress.completedFiles < scanProgress.totalFiles
                || cache.files.values.contains(where: \.hasPendingCodexScanWork)
            cache.codexScanCatchUpPending = catchUpPending
            cache.codexPreviousReport = catchUpPending ? previousReport : nil
            if plan.inspectedPriorityTurns {
                // Report pricing follows each successful inspected window, including an empty
                // historical result. The independent live cursor remains suitable for resume.
                cache.codexResolvedPriorityTurns = Self.mergeResolvedPriorityTurns(
                    existing: shouldRetainWiderWindow
                        ? Self.validatedPriorityTurns(cache: cache, calendar: range.calendar) : [:],
                    new: plan.priorityTurns,
                    range: range,
                    retainedSinceKey: retainedSinceKey,
                    retainedUntilKey: retainedUntilKey)
            }
            if plan.hasPriorityMetadata {
                cache.codexPriorityTurnKeys = Self.mergePriorityDayValues(
                    existing: shouldRetainWiderWindow ? cache.codexPriorityTurnKeys : nil,
                    new: plan.priorityTurnKeys,
                    range: range,
                    retainedSinceKey: retainedSinceKey,
                    retainedUntilKey: retainedUntilKey)
                cache.codexPriorityTurnIDsByDay = Self.mergePriorityDayValues(
                    existing: shouldRetainWiderWindow ? cache.codexPriorityTurnIDsByDay : nil,
                    new: plan.priorityTurnIDsByDay,
                    range: range,
                    retainedSinceKey: retainedSinceKey,
                    retainedUntilKey: retainedUntilKey)
                if plan.inspectedPriorityTurns {
                    // Only inspected refreshes observe the live memo; skip writing otherwise so
                    // a nil plan cursor cannot clobber a previously persisted one.
                    cache.codexPriorityTurnsCursor = plan.priorityTurnsCursor
                }
            }
            cache.lastScanUnixMs = nowMs
            try checkCancellation?()
            Self.saveCodexCache(
                &cache,
                store: loadedCache.store,
                receipt: loadedCache.receipt,
                range: range,
                history: history,
                previousReport: previousReport)
        }

        if let previous = Self.codexPreviousReport(
            cache: cache,
            range: range,
            rootsFingerprint: plan.rootsFingerprint)
        {
            return previous.report
        }
        return Self.buildCodexReportFromCache(
            cache: cache,
            range: range,
            modelsDevCatalog: plan.modelsDevCatalog,
            modelsDevCacheRoot: options.cacheRoot,
            priorityTurns: plan.priorityTurns)
    }

    private struct CodexScanProgressSummary {
        let processedBytes: Int64
        let totalBytes: Int64
        let completedFiles: Int
        let totalFiles: Int
    }

    private struct CodexScanProgressUpdateContext {
        let inventoryPaths: Set<String>
        let hasKnownBoundedWork: Bool
        let hasDeferredWork: Bool
        let hasExhaustedVisitBudget: Bool
        let canReuseApproximateProgress: Bool
        let pendingQueuePathCount: Int?
        let isDiscoveryComplete: Bool
        let completionStatesBeforeScan: [String: Bool]
        let workRecorder: CodexScanWorkRecorder?
    }

    private static func updateCodexScanProgress(
        cache: inout CostUsageCache,
        context: CodexScanProgressUpdateContext) -> (summary: CodexScanProgressSummary, isExact: Bool)
    {
        if !context.hasKnownBoundedWork {
            let summary = Self.codexScanProgress(
                paths: context.inventoryPaths,
                cache: cache,
                workRecorder: context.workRecorder)
            guard summary.completedFiles == summary.totalFiles else {
                cache.codexScanInventoryPaths = nil
                return (CodexScanProgressSummary(
                    processedBytes: 0,
                    totalBytes: 0,
                    completedFiles: summary.completedFiles,
                    totalFiles: summary.totalFiles), false)
            }
            cache.codexScanInventoryPaths = context.inventoryPaths.sorted()
            return (summary, true)
        }

        let statesBeforeScan = context.canReuseApproximateProgress
            ? context.completionStatesBeforeScan
            : context.completionStatesBeforeScan.mapValues { _ in false }
        let statesAfterScan = Self.codexCompletionStates(
            paths: context.completionStatesBeforeScan.keys,
            cache: cache,
            includePreviouslyCompletedSnapshots: false)
        let completionDelta = statesBeforeScan.reduce(into: 0) { delta, entry in
            let after = statesAfterScan[entry.key] ?? false
            delta += (after ? 1 : 0) - (entry.value ? 1 : 0)
        }
        let previousCompletedFiles = context.canReuseApproximateProgress
            ? max(0, cache.codexScanCompletedFiles ?? 0)
            : 0
        let previousTotalFiles = context.canReuseApproximateProgress
            ? max(0, cache.codexScanTotalFiles ?? 0)
            : 0
        var completedFiles = max(0, previousCompletedFiles + completionDelta)
        let totalFiles = max(previousTotalFiles, context.inventoryPaths.count, 1)
        if let pendingQueuePathCount = context.pendingQueuePathCount {
            completedFiles = max(completedFiles, max(0, totalFiles - pendingQueuePathCount))
        }

        // Bounded work previously kept one slot open until an exact traversal, which stalled
        // 471/472 when only one large file remained. Allow that final file to close only after
        // both the pending queue and file discovery have drained; catch-up still waits for the
        // exact inventory validation below. Keep deferred bounded work below full progress:
        // selection exhaustion or time/budget deferral must not publish 100% prematurely.
        let incompleteSelectedFiles = statesAfterScan.values.count(where: { !$0 })
        let canCloseFinalFile = context.isDiscoveryComplete
            && !context.hasDeferredWork
            && !context.hasExhaustedVisitBudget
            && incompleteSelectedFiles == 0
            && (context.pendingQueuePathCount ?? 0) <= 1
        if canCloseFinalFile {
            completedFiles = min(completedFiles, totalFiles)
        } else {
            completedFiles = min(completedFiles, max(0, totalFiles - max(1, incompleteSelectedFiles)))
        }

        cache.codexScanInventoryPaths = nil
        return (CodexScanProgressSummary(
            processedBytes: 0,
            totalBytes: 0,
            completedFiles: completedFiles,
            totalFiles: totalFiles), false)
    }

    private static func codexCompletionStates(
        paths: some Sequence<String>,
        cache: CostUsageCache,
        includePreviouslyCompletedSnapshots: Bool) -> [String: Bool]
    {
        paths.reduce(into: [String: Bool]()) { result, path in
            let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
            guard let usage = cache.files[path] ?? cache.files[standardizedPath],
                  !usage.hasPendingCodexForkRetry
            else {
                result[path] = false
                return
            }
            let isComplete = usage.codexScanComplete != false
            let wasCompletedSnapshot = includePreviouslyCompletedSnapshots
                && (usage.parsedBytes ?? -1) >= max(0, usage.size)
            result[path] = isComplete || wasCompletedSnapshot
        }
    }

    private static func completedCodexLogicalTargetSize(
        metadata: CodexFileMetadata,
        usage: CostUsageFileUsage) -> Int64?
    {
        let identityMatches = usage.codexArchived == true
            || usage.codexScanFileId == nil || usage.codexScanFileId == metadata.fileId
        guard !usage.hasPendingCodexScanWork,
              usage.codexJSONLResumeState == nil,
              identityMatches
        else { return nil }
        let parsedBytes = max(0, usage.parsedBytes ?? usage.size)
        let targetSize = max(0, usage.codexScanTargetSize ?? usage.size)
        guard targetSize <= usage.size,
              usage.codexArchived == true || targetSize <= metadata.size,
              parsedBytes >= targetSize
        else { return nil }

        if usage.codexArchived == true || (usage.mtimeUnixMs == metadata.mtimeUnixMs && usage.size == metadata.size) {
            return targetSize
        }
        guard usage.codexScanFileId != nil,
              usage.codexScanFileId == metadata.fileId,
              usage.codexScanTargetSize != nil,
              targetSize < metadata.size
        else { return nil }
        if targetSize == 0 {
            return 0
        }
        guard usage.codexTokenIndexAnchor?.indexedBytes == targetSize else { return nil }
        return usage.codexTokenIndexAnchor.map {
            Self.codexTokenIndexAnchorMatches(
                $0,
                fileURL: URL(fileURLWithPath: metadata.path),
                metadata: metadata)
        } == true ? targetSize : nil
    }

    private static func codexScanProgress(
        paths: Set<String>,
        cache: CostUsageCache,
        workRecorder: CodexScanWorkRecorder? = nil) -> CodexScanProgressSummary
    {
        var processedBytes: Int64 = 0
        var totalBytes: Int64 = 0
        var completedFiles = 0
        var totalFiles = 0
        var seenIdentities: Set<String> = []

        for path in paths.sorted() {
            workRecorder?.recordCodexProgressAccountingVisit()
            let fileURL = URL(fileURLWithPath: path)
            let metadata = Self.codexFileMetadata(fileURL: fileURL)
            let identity = metadata.fileId ?? fileURL.standardizedFileURL.path
            guard seenIdentities.insert(identity).inserted else { continue }
            totalFiles += 1

            let usage = cache.files[path] ?? cache.files[fileURL.standardizedFileURL.path]
            guard let usage else {
                totalBytes += max(0, metadata.size)
                continue
            }
            if let logicalTargetSize = Self.completedCodexLogicalTargetSize(
                metadata: metadata,
                usage: usage)
            {
                totalBytes += logicalTargetSize
                processedBytes += logicalTargetSize
                completedFiles += 1
                continue
            }
            if let logicalTargetSize = Self.codexResumableScanTargetSize(
                metadata: metadata,
                cached: usage)
            {
                totalBytes += logicalTargetSize
                processedBytes += min(logicalTargetSize, max(0, usage.parsedBytes ?? 0))
                continue
            }

            totalBytes += max(0, metadata.size)
            let identityMatches = usage.codexScanFileId == nil || usage.codexScanFileId == metadata.fileId
            guard identityMatches,
                  usage.mtimeUnixMs == metadata.mtimeUnixMs,
                  usage.size == metadata.size
            else { continue }
            let parsedBytes = min(
                max(0, metadata.size),
                max(0, usage.parsedBytes ?? (usage.codexScanComplete == false ? 0 : usage.size)))
            processedBytes += parsedBytes
        }

        return CodexScanProgressSummary(
            processedBytes: processedBytes,
            totalBytes: totalBytes,
            completedFiles: completedFiles,
            totalFiles: totalFiles)
    }

    private struct CodexFileScanResult {
        let scannedPaths: Set<String>
        let attemptedPaths: Set<String>
        let processedPaths: Set<String>
        let deferredCachePaths: Set<String>
    }

    private static func scanCodexFiles(
        _ files: [URL],
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        inheritedResolver: CodexInheritedTotalsResolver) throws -> CodexFileScanResult
    {
        var scanState = CodexScanState()
        var bufferedForkRetries: [URL] = []
        var visitedPaths = Set(files.map(\.standardizedFileURL.path))
        var scannedPaths = Set(files.map(\.path))
        var attemptedPaths: Set<String> = []
        var processedPaths: Set<String> = []
        for fileURL in files {
            if context.scanBudget?.shouldStopBeforeNextFile() == true {
                break
            }
            context.scanBudget?.fileAttempts += 1
            context.workRecorder?.recordCodexFileScanAttempt(path: Self.codexPathKey(fileURL))
            attemptedPaths.insert(fileURL.path)
            let outcome = try Self.scanCodexFile(
                fileURL: fileURL,
                context: context,
                cache: &cache,
                state: &scanState)
            if case .processed = outcome {
                processedPaths.insert(fileURL.path)
            }
            let usage = cache.files[fileURL.path]
            inheritedResolver.updateCachedUsage(fileURL: fileURL, usage: usage)
            if Self.shouldRetryBufferedCodexFork(usage) {
                bufferedForkRetries.append(fileURL)
            }
        }

        // Parents outside the requested history window are discovered only after parsing their
        // children. Scan those dependencies through the same budgeted path and retain their cache
        // entries so later passes can resume instead of restarting from byte zero.
        var dependencyState = CodexScanState()
        dependencyScan: while true {
            let pendingParentCandidates = inheritedResolver.takePendingParentFiles()
            for fileURL in pendingParentCandidates {
                _ = Self.hydrateCodexScanHistory(for: fileURL, context: context, cache: &cache)
            }
            let pendingParents = pendingParentCandidates.filter {
                visitedPaths.insert($0.standardizedFileURL.path).inserted
            }
            guard !pendingParents.isEmpty else { break }
            for fileURL in pendingParents {
                if context.scanBudget?.shouldStopBeforeNextFile() == true {
                    break dependencyScan
                }
                context.scanBudget?.fileAttempts += 1
                context.workRecorder?.recordCodexFileScanAttempt(path: Self.codexPathKey(fileURL))
                scannedPaths.insert(fileURL.path)
                attemptedPaths.insert(fileURL.path)
                let outcome = try Self.scanCodexFile(
                    fileURL: fileURL,
                    context: context,
                    cache: &cache,
                    state: &dependencyState,
                    loadHistoryBeforeFreshness: true)
                if case .processed = outcome {
                    processedPaths.insert(fileURL.path)
                }
                let usage = cache.files[fileURL.path]
                inheritedResolver.updateCachedUsage(fileURL: fileURL, usage: usage)
                if Self.shouldRetryBufferedCodexFork(usage) {
                    bufferedForkRetries.append(fileURL)
                }
            }
        }

        // Newest-first ordering commonly encounters a child before its parent. Once this
        // refresh has indexed the parent, replay the child's compact parsed events in memory;
        // do not reread the JSONL or wait for another refresh.
        var retryState = CodexScanState()
        var retriedPaths: Set<String> = []
        for fileURL in bufferedForkRetries where retriedPaths.insert(fileURL.path).inserted {
            guard Self.shouldRetryBufferedCodexFork(cache.files[fileURL.path]) else { continue }
            let outcome = try Self.scanCodexFile(
                fileURL: fileURL,
                context: context,
                cache: &cache,
                state: &retryState)
            if case .processed = outcome {
                processedPaths.insert(fileURL.path)
            }
            inheritedResolver.updateCachedUsage(
                fileURL: fileURL,
                usage: cache.files[fileURL.path])
        }
        Self.reconcileCodexRequestMirrors(cache: &cache, context: context)
        return CodexFileScanResult(
            scannedPaths: scannedPaths,
            attemptedPaths: attemptedPaths,
            processedPaths: processedPaths,
            deferredCachePaths: scanState.deferredCachePaths
                .union(dependencyState.deferredCachePaths)
                .union(retryState.deferredCachePaths))
    }

    private static func shouldRetryBufferedCodexFork(_ usage: CostUsageFileUsage?) -> Bool {
        guard let usage else { return false }
        return usage.forkedFromId != nil
            && usage.forkBaselineDependencyKey == nil
            && usage.hasBufferedCodexForkRetryLines
    }

    private static func codexFileScanContext(
        range: CostUsageDayRange,
        options: Options,
        plan: CodexRefreshPlan,
        resources: CodexScanResources,
        checkCancellation: CancellationCheck?,
        scanBudget: CodexScanBudget? = nil) -> CodexFileScanContext
    {
        CodexFileScanContext(
            range: range,
            forceFullScan: options.forceRescan || plan.windowExpanded
                || plan.priorityMetadataChanged || plan.needsProjectMetadataMigration,
            sourceRowRecoveryPathKeys: plan.sourceRowRecoveryPathKeys,
            dropDeferredCodexRows: options.forceRescan || plan.needsTurnIDCacheMigration,
            requiresTurnIDCache: plan.needsTurnIDCacheMigration,
            changedPriorityTurnIDs: plan.changedPriorityTurnIDs,
            resources: resources,
            checkCancellation: checkCancellation,
            scanBudget: scanBudget,
            workRecorder: options.codexScanWorkRecorderForTesting)
    }

    static func sortedCodexSessionFilesNewestFirst(
        _ files: [URL],
        metadata: CodexListingMetadataReader = { Self.codexFileMetadata(fileURL: $0) }) -> [URL]
    {
        files.map { (url: $0, metadata: metadata($0)) }.sorted { lhs, rhs in
            let left = lhs.metadata
            let right = rhs.metadata
            if left.mtimeUnixMs != right.mtimeUnixMs {
                return left.mtimeUnixMs > right.mtimeUnixMs
            }
            if left.size != right.size {
                return left.size < right.size
            }
            return left.path < right.path
        }.map(\.url)
    }

    private static func reconcileCodexCachePathAliases(
        metadata: CodexFileMetadata,
        cache: inout CostUsageCache,
        aliasIndex: CodexCachePathAliasIndex,
        history: CodexScanHistoryHydrator,
        inheritedResolver: CodexInheritedTotalsResolver) -> String?
    {
        guard let fileID = metadata.fileId else { return nil }
        var aliases = aliasIndex.aliases(fileID: fileID, excludingPath: metadata.path)
        guard !aliases.isEmpty else { return nil }

        if cache.files[metadata.path] == nil, let migratedPath = aliases.first {
            let hydratedPaths = history.hydrate(
                for: [URL(fileURLWithPath: migratedPath)],
                cache: &cache)
            for path in hydratedPaths {
                inheritedResolver.updateCachedUsage(fileURL: URL(fileURLWithPath: path), usage: cache.files[path])
            }
            guard history.isHydrated(
                for: [URL(fileURLWithPath: migratedPath)],
                cache: cache)
            else { return migratedPath }
            cache.files[metadata.path] = cache.files.removeValue(forKey: migratedPath)
            history.removeHistory(path: migratedPath)
            history.update(path: metadata.path, usage: cache.files[metadata.path])
            inheritedResolver.updateCachedUsage(fileURL: URL(fileURLWithPath: migratedPath), usage: nil)
            inheritedResolver.updateCachedUsage(
                fileURL: URL(fileURLWithPath: metadata.path), usage: cache.files[metadata.path])
            aliasIndex.remove(path: migratedPath)
            aliasIndex.update(path: metadata.path, fileID: fileID)
            aliases.removeFirst()
        }
        for alias in aliases {
            if let stale = cache.files[alias] {
                Self.applyFileDays(cache: &cache, fileDays: stale.days, sign: -1)
                cache.files.removeValue(forKey: alias)
            }
            history.removeHistory(path: alias)
            aliasIndex.remove(path: alias)
        }
        return nil
    }
}

// swiftlint:enable type_body_length
