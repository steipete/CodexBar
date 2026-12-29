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
        self.codexLiveDirectoryCursors.reset(under: root)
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
        var usageRowsProcessed = 0
        var usageRowsRepriced = 0
        var tokenTimestampComparisons = 0
        var cacheAliasEntriesIndexed = 0
        var cacheAliasLookups = 0
        var cacheAliasCandidatesVisited = 0
        var activeLookbackCompletionCandidates = 0
        var codexDiscoveryVisits = 0
        var codexCandidateSelectionVisits = 0
        var codexFileScanAttempts = 0
        var codexProgressAccountingVisits = 0
        var codexListingMetadataReads = 0
        var codexListingRootStandardizations = 0
    }

    final class CodexScanWorkRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var metrics = CodexScanWorkMetrics()
        private var codexFileScanAttemptPaths: Set<String> = []

        func record(_ counter: WritableKeyPath<CodexScanWorkMetrics, Int>, count: Int = 1) {
            self.lock.withLock { self.metrics[keyPath: counter] += count }
        }

        func record(processed: Int, repriced: Int) {
            self.lock.withLock {
                self.metrics.usageRowsProcessed += processed
                self.metrics.usageRowsRepriced += repriced
            }
        }

        func recordTokenTimestampComparison() {
            self.record(\.tokenTimestampComparisons)
        }

        func recordCacheAliasLookup(candidatesVisited: Int) {
            self.lock.withLock {
                self.metrics.cacheAliasLookups += 1
                self.metrics.cacheAliasCandidatesVisited += candidatesVisited
            }
        }

        func recordCodexFileScanAttempt(path: String) {
            self.lock.withLock {
                self.metrics.codexFileScanAttempts += 1
                self.codexFileScanAttemptPaths.insert(path)
            }
        }

        func attemptedCodexFilePaths() -> Set<String> {
            self.lock.withLock { self.codexFileScanAttemptPaths }
        }

        func snapshot() -> CodexScanWorkMetrics {
            self.lock.withLock { self.metrics }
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
        var claudeCostDeclarations: [ClaudeCostDeclaration] = []
        var cacheRoot: URL?
        var codexTraceDatabaseURL: URL?
        var readCodexArchives = false
        /// Request times for quota windows. Building them holds every request in memory.
        var includeQuotaSlices = true
        var codexArchivePause = CodexArchives.Pause.shared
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
        /// What this scan is about to read, for the ledger to remember.
        var codexHistorySources: CodexHistorySources?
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
        private(set) var maxBytesPerRefresh: Int64
        var fileAttempts = 0
        private(set) var bytesConsumed: Int64 = 0
        private(set) var resumedPartialFileCount = 0
        private(set) var deferredByBudgetFileCount = 0
        private(set) var deferredByTimeBudgetFileCount = 0
        private var bytesReserved: Int64 = 0
        private var deadline: ContinuousClock.Instant?
        private let now: @Sendable () -> ContinuousClock.Instant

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

        /// Leave most of the remaining time for parsing both queues.
        func liveDiscoveryLimit() -> () -> Bool {
            guard let deadline else { return { false } }
            let start = self.now()
            let limit = start + start.duration(to: deadline) / 4
            return { self.now() >= limit }
        }

        /// Even a continuously growing rollout must leave a turn for the durable queue.
        func withLiveScanBudget(_ scan: () throws -> Void) rethrows {
            let bytes = self.maxBytesPerRefresh
            let end = self.deadline
            defer {
                self.maxBytesPerRefresh = bytes
                self.deadline = end
            }
            self.maxBytesPerRefresh -= bytes / 4
            if let end {
                self.deadline = end - max(.zero, self.now().duration(to: end)) / 4
            }
            try scan()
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

        var archiveAllowance: Int64 {
            let remaining = self.maxBytesPerRefresh > 0 ? max(0, self.maxBytesPerRefresh - self.bytesConsumed) : .max
            return self.maxFileBytes > 0 ? min(remaining, self.maxFileBytes) : remaining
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
            guard let deadline, self.bytesConsumed + self.bytesReserved + max(0, additionalBytes) > 0,
                  self.now() >= deadline else { return false }
            self.deferredByTimeBudgetFileCount = 1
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
        var projectPath: String?
        var codexSession: CostUsageCodexSessionMetadata
        var rows: [CodexUsageRow]
        let nextUsageRowIndex: Int
        var tokenSnapshots: [CostUsageCodexTokenSnapshot]
        let jsonlResumeState: CostUsageJsonl.ResumeState?
        let bufferedSubagentLines: [CodexBufferedFastLine]?
        let bufferedUnresolvedForkLines: [CodexBufferedFastLine]?
        var rowSourceEndOffsets: [Int: Int64] = [:]
        var archiveForkDependencyKey: String?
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

        mutating func updatePerformance(_ turnID: String, _ update: (inout CodexTurnPerformanceState) -> Void) {
            if self.turnPerformance == nil { self.turnPerformance = [:] }
            var performance = self.turnPerformance?[turnID] ?? CodexTurnPerformanceState()
            update(&performance)
            self.turnPerformance?[turnID] = performance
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
                  let snapshot, let responseID = self.pendingLedgerResponseID,
                  self.mirroredResponses?[snapshot] == responseID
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
        struct AppendContext: Codable, Equatable {
            let lastAcceptedTokenTimestamp: String?
        }

        let metadata: CodexSessionMetadata
        let inheritedTotals: CostUsageCodexTotals?
        let remainingInheritedTotals: CostUsageCodexTotals?
        /// An older checkpoint cannot distinguish no accepted timestamp from an unsaved one.
        var appendContext: AppendContext?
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
        var eventIndex: Int?
        let timestampUnixMs: Int64?
        let input: Int
        let cached: Int
        let output: Int
        let reasoning: Int?
        /// Compact identities; see `CostUsageIdentity`.
        var responseID: String?
        /// Bare usage stores one reserved pricing key here, never a mirror of a typed response.
        var requestMirrorKeys: [String]?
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
        var deferredRowPaths: Set<String> = []
        var seenFileIds: Set<String> = []
        var seenCodexUsageRowKeys: Set<String> = []
        var deferredCachePaths: Set<String> = []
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
        let reasoning: Int? = if let baseline {
            current.reasoning.flatMap { value in baseline.reasoning.map { max(0, value - $0) } }
        } else {
            current.reasoning
        }
        let baseline = baseline ?? .init(input: 0, cached: 0, output: 0)
        return CostUsageCodexTotals(
            input: max(0, current.input - baseline.input),
            cached: max(0, current.cached - baseline.cached),
            output: max(0, current.output - baseline.output),
            reasoning: reasoning)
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

    /// Divergent counters below their watermark resume from counted usage. Once interleaving is
    /// latched, use the higher baseline on advances too, so a lineage switch cannot recount the gap.
    private static func codexRecoveryDelta(
        watermark: CostUsageCodexTotals?,
        counted: CostUsageCodexTotals?,
        current: CostUsageCodexTotals,
        interleaved: Bool) -> CostUsageCodexTotals
    {
        let watermark = watermark ?? .init(input: 0, cached: 0, output: 0)
        let counted = counted ?? .init(input: 0, cached: 0, output: 0)
        func component(_ water: Int, _ counted: Int, _ current: Int) -> Int {
            if current < water { return max(0, current - counted) }
            return max(0, current - (interleaved ? max(water, counted) : water))
        }
        let reasoning: Int? = if let water = watermark.reasoning, let base = counted.reasoning,
                                 let value = current.reasoning
        {
            component(water, base, value)
        } else {
            nil
        }
        return CostUsageCodexTotals(
            input: component(watermark.input, counted.input, current.input),
            cached: component(watermark.cached, counted.cached, current.cached),
            output: component(watermark.output, counted.output, current.output),
            reasoning: reasoning)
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

    /// Shared accounting guard for cumulative Codex token counters (issue #2037).
    ///
    /// Ultra-mode sessions interleave cumulative snapshots from several fork lineages inside one
    /// session file. The tracker keeps a monotonic high watermark (never lowered). After a drop
    /// latches interleaved mode, deltas use `codexRecoveryDelta` so gap recounting is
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
            if !CostUsageScanner.codexTotalsAtLeast(totals, watermark) {
                self.sawInterleavedTotals = true
            }
        }

        /// Records an observed cumulative snapshot: raises the watermark and remembers the exact
        /// value for best-effort re-emission suppression. Call after computing the event's delta.
        mutating func commitObserved(_ totals: CostUsageCodexTotals) {
            self.raiseWatermark(to: totals)
            self.seenRawTotals.append(totals)
            if self.seenRawTotals.count > Self.seenRawTotalsLimit {
                self.seenRawTotals.removeFirst(self.seenRawTotals.count - Self.seenRawTotalsLimit)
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
            var remaining: CostUsageCodexTotals?
            _ = self.count(last: last, total: total, forked: false, remainingInherited: &remaining)
            return self.countedTotals ?? .init(
                input: 0,
                cached: 0,
                output: 0,
                reasoning: last?.reasoning != nil || total?.reasoning != nil ? 0 : nil)
        }

        /// Update both the replay checkpoints and live billing with the same counter rules.
        /// A rejected observation must not advance either the inherited prefix or the watermark.
        mutating func count(
            last: CostUsageCodexTotals?,
            total: CostUsageCodexTotals?,
            forked: Bool,
            remainingInherited: inout CostUsageCodexTotals?) -> CostUsageCodexTotals?
        {
            let baseline = self.tracker.watermark ?? self.rawTotalsBaseline
            if let total {
                guard !self.tracker.isSeen(total) else { return nil }
                if let baseline, CostUsageScanner.codexLooksLikeStaleRegression(
                    current: total,
                    previous: baseline,
                    last: last ?? .init(input: 0, cached: 0, output: 0))
                {
                    return nil
                }
                self.tracker.latchIfBelowWatermark(total)
            }

            let hadInherited = remainingInherited != nil
            var adjustedLast = last
            if let last, let remaining = remainingInherited,
               total == nil || !forked || self.tracker.sawInterleavedTotals
            {
                adjustedLast = CostUsageScanner.codexTotalDelta(from: remaining, to: last)
                let rest = CostUsageScanner.codexTotalDelta(from: last, to: remaining)
                remainingInherited = rest.input == 0 && rest.cached == 0 && rest.output == 0 ? nil : rest
            }

            let delta: CostUsageCodexTotals
            if let total {
                // Ordinary forks bill only cumulative growth. Interleaved counters also cap
                // growth at the latest increment, even when the counter changes lineage.
                if self.tracker.sawInterleavedTotals {
                    let growth = CostUsageScanner.codexRecoveryDelta(
                        watermark: baseline, counted: self.countedTotals, current: total, interleaved: true)
                    delta = adjustedLast.map { CostUsageScanner.codexMinTotals($0, growth) } ?? growth
                    remainingInherited = nil
                } else if !forked, let adjustedLast {
                    let growth = CostUsageScanner.codexTotalDelta(from: baseline, to: total)
                    let preferGrowth = !hadInherited && !self.sawDivergentTotals
                        && baseline.map { CostUsageScanner.codexTotalsAtLeast(total, $0) } == true
                        && CostUsageScanner.codexTotalsAtLeast(adjustedLast, growth)
                    delta = preferGrowth ? growth : adjustedLast
                } else {
                    delta = self.sawDivergentTotals
                        ? CostUsageScanner.codexRecoveryDelta(
                            watermark: baseline, counted: self.countedTotals, current: total, interleaved: false)
                        : CostUsageScanner.codexTotalDelta(from: baseline, to: total)
                    remainingInherited = nil
                }
                self.tracker.commitObserved(total)
            } else if let adjustedLast {
                delta = adjustedLast
            } else {
                return nil
            }

            let base = self.countedTotals ?? .init(
                input: 0, cached: 0, output: 0, reasoning: delta.reasoning == nil ? nil : 0)
            let counted = CostUsageScanner.codexAddTotals(base, delta)
            self.countedTotals = counted
            self.rawTotalsBaseline = total ?? counted
            if let total {
                if !CostUsageScanner.codexTotalsEqual(total, counted) { self.sawDivergentTotals = true }
            } else {
                self.tracker.raiseWatermark(to: counted)
            }
            return delta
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
        let priorityTurns: [String: CodexPriorityTurnMetadata]
    }

    final class CodexCachePathAliasIndex {
        private var pathsByFileID: [String: Set<String>] = [:]
        private var fileIDByPath: [String: String] = [:]
        private let workRecorder: CodexScanWorkRecorder?

        init(files: [String: CostUsageFileUsage], workRecorder: CodexScanWorkRecorder? = nil) {
            self.workRecorder = workRecorder
            for (path, usage) in files {
                // A compressed rollout no longer owns its old inode, which another Mac may reuse.
                guard usage.codexArchived != true, let fileID = usage.codexScanFileId else { continue }
                self.pathsByFileID[fileID, default: []].insert(path)
                self.fileIDByPath[path] = fileID
            }
            workRecorder?.record(\.cacheAliasEntriesIndexed, count: self.fileIDByPath.count)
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
        let requestedRange: CostUsageDayRange
        var range: CostUsageDayRange
        let forceFullScan: Bool
        let sourceRowRecoveryPathKeys: Set<String>
        let listedRolloutPaths: Set<String>
        var preserveUnavailableHistory = false
        let dropDeferredCodexRows: Bool
        let requiresTurnIDCache: Bool
        let changedPriorityTurnIDs: Set<String>
        let resources: CodexScanResources
        let checkCancellation: CancellationCheck?
        let scanBudget: CodexScanBudget?
        let workRecorder: CodexScanWorkRecorder?
    }

    final class CodexCanonicalProjectPathResolver {
        private var cache: [String: String] = [:]
        private let homeDirectory: String
        private let fileManager: FileManager

        init(
            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
            fileManager: FileManager = .default)
        {
            self.homeDirectory = homeDirectory.path
            self.fileManager = fileManager
        }

        func canonicalProjectPath(for projectPath: String?) -> String? {
            guard let projectPath else { return nil }
            if let cached = self.cache[projectPath] { return cached }
            let resolved = self.resolveCanonicalProjectPath(projectPath) ?? projectPath
            self.cache[projectPath] = resolved
            return resolved
        }

        private func resolveCanonicalProjectPath(_ projectPath: String) -> String? {
            guard let path = self.safePath(projectPath),
                  path.type == .typeDirectory
            else { return nil }
            var directory = path.path
            while directory != "/" {
                let gitFile = directory + "/.git"
                if let attributes = try? self.fileManager.attributesOfItem(atPath: gitFile),
                   let type = attributes[.type] as? FileAttributeType
                {
                    if type == .typeDirectory { return self.projectRoot(directory) }
                    // Do not follow .git symlinks or read their targets.
                    guard type == .typeRegular, (attributes[.size] as? NSNumber)?.intValue ?? 65537 <= 65536,
                          let data = self.fileManager.contents(atPath: gitFile), data.count <= 65536,
                          let text = String(data: data, encoding: .utf8), text.hasPrefix("gitdir: ")
                    else { return nil }
                    let target = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
                    let gitDir = Self.lexicalPath(target.hasPrefix("/") ? target : directory + "/" + target)
                    // The pointer is sufficient; neither git nor a stat may follow it into a protected folder.
                    guard let range = gitDir.range(of: "/.git/worktrees/", options: .backwards) else { return nil }
                    return self.projectRoot(String(gitDir[..<range.lowerBound]))
                }
                directory = (directory as NSString).deletingLastPathComponent
            }
            return nil
        }

        private func safePath(_ rawPath: String, remainingLinks: Int = 32) -> (path: String, type: FileAttributeType)? {
            guard rawPath.hasPrefix("/"), remainingLinks > 0 else { return nil }
            let path = Self.lexicalPath(rawPath)
            guard !self.isPrivacyProtected(path) else { return nil }
            let components = path.split(separator: "/")
            var current = ""
            var type = FileAttributeType.typeDirectory
            for (index, component) in components.enumerated() {
                current += "/" + component
                guard !self.isPrivacyProtected(current),
                      let attributes = try? self.fileManager.attributesOfItem(atPath: current),
                      let entryType = attributes[.type] as? FileAttributeType
                else { return nil }
                type = entryType
                if type == .typeSymbolicLink {
                    guard let target = try? self.fileManager.destinationOfSymbolicLink(atPath: current)
                    else { return nil }
                    let parent = (current as NSString).deletingLastPathComponent
                    let absolute = target.hasPrefix("/") ? target : parent + "/" + target
                    let suffix = components.dropFirst(index + 1).joined(separator: "/")
                    return self.safePath(absolute + "/" + suffix, remainingLinks: remainingLinks - 1)
                }
                if index < components.count - 1, type != .typeDirectory { return nil }
            }
            return (path, type)
        }

        private func isPrivacyProtected(_ path: String) -> Bool {
            let roots = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]
                .map { self.homeDirectory + "/" + $0 } + ["/Volumes"]
            // macOS commonly uses case-insensitive volumes. Comparing strings must not probe those volumes.
            func comparisonPath(_ value: String) -> String {
                let value = value.lowercased()
                let dataVolume = "/system/volumes/data"
                return value.hasPrefix(dataVolume + "/") ? String(value.dropFirst(dataVolume.count)) : value
            }
            let candidate = comparisonPath(path)
            return roots.contains { candidate == comparisonPath($0) || candidate.hasPrefix(comparisonPath($0) + "/") }
        }

        private func projectRoot(_ path: String) -> String? {
            guard !path.contains("/.codex/worktrees/"), !path.hasSuffix("/.codex/worktrees"),
                  path != "/private/tmp", !path.hasPrefix("/private/tmp/")
            else { return nil }
            return path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
        }

        private static func lexicalPath(_ path: String) -> String {
            var parts: [Substring] = []
            for part in path.split(separator: "/") {
                if part == ".." {
                    if !parts.isEmpty { parts.removeLast() }
                } else if part != "." {
                    parts.append(part)
                }
            }
            return "/" + parts.joined(separator: "/")
        }
    }

    struct CodexRefreshPlan {
        let roots: [URL]
        let rootsFingerprint: [String: Int64]
        let rootsChanged: Bool
        let windowExpanded: Bool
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
        private var archivedPaths: [String: String] = [:]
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

        func rememberArchive(path: String, sessionId: String) {
            self.archivedPaths[sessionId] = path
            self.resolveRequest(sessionId: sessionId)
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
            let archive = self.archivedPaths[sessionId]
            if let path = self.discovery.filePathBySessionId[sessionId], path != archive {
                if FileManager.default.fileExists(atPath: path)
                    || (archive == nil && CostUsageScanner.isArchivedCodexRollout(path))
                {
                    return URL(fileURLWithPath: path, isDirectory: false)
                }
                self.discovery.filePathBySessionId.removeValue(forKey: sessionId)
            }
            return archive.map { URL(fileURLWithPath: $0, isDirectory: false) }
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

        private func admitDiscoveryStep() -> Bool {
            guard let scanBudget else { return true }
            // A one-byte request is either admitted in full or deferred.
            if case .allow = scanBudget.admit(workBytes: 1) { return true }
            return false
        }

        private func scanNextFileHead() throws -> Bool {
            let path = self.discovery.filePaths[self.discovery.nextFileIndex]
            let fileURL = URL(fileURLWithPath: path)
            let metadata = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
            guard metadata.fileId != nil else {
                guard self.admitDiscoveryStep() else { return false }
                self.scanBudget?.consume(workBytes: 1)
                self.advancePastHead(path: path, stamp: nil)
                return true
            }

            let head = self.discovery.headScan.flatMap { $0.path == path ? $0 : nil }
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
            guard self.admitDiscoveryStep() else { return false }
            defer { self.scanBudget?.consume(workBytes: 1) }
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
                guard self.admitDiscoveryStep() else { return false }
                self.scanBudget?.consume(workBytes: 1)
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
                guard self.admitDiscoveryStep() else { return .deferred }
                try self.checkCancellation?()
                let path = self.discovery.directoryPaths[self.discovery.validationDirectoryIndex]
                let currentMtime = Self.directoryModificationTime(atPath: path)
                self.scanBudget?.consume(workBytes: 1)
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
            guard self.admitDiscoveryStep() else { return true }
            self.scanBudget?.release(workBytes: 1)
            return false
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
            var indexedEvents: [CostUsageCodexTokenSnapshot]?
            var checkpoints: [CostUsageCodexTokenCheckpoint] = []
            var indexedTimestampsMonotonic = false
            let isComplete: Bool
            var isFork = false
            var forkOrigin: CodexForkAccountingState?
            var forkOriginDependencyKey: String?
        }

        private let fileIndex: CodexSessionFileIndex
        private let checkCancellation: CancellationCheck?
        private let scanBudget: CodexScanBudget?
        private var cachedFiles: [String: CostUsageFileUsage]
        private var snapshotResolutions: [String: SnapshotResolution] = [:]
        private var resolvedDependencyKeys: [String: String] = [:]
        private var pendingParentFiles: [String: URL] = [:]
        private var resolvingSessionIDs: Set<String> = []

        private struct SavedFork: Hashable {
            let parentID: String
            let childID: String
            let cutoff: String
        }

        private lazy var savedForks: Set<SavedFork> = {
            var forks: Set<SavedFork> = []
            for usage in self.cachedFiles.values {
                guard let fork = usage.codexForkAccountingState?.metadata,
                      let parentID = fork.forkedFromId, let childID = fork.sessionId,
                      let cutoff = fork.forkTimestamp else { continue }
                forks.insert(SavedFork(parentID: parentID, childID: childID, cutoff: cutoff))
            }
            return forks
        }()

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
            self.cachedFiles[path] = usage
            self.cachedFiles[standardizedPath] = usage
            for sessionId in Set([previousSessionId, usage?.sessionId].compactMap(\.self)) {
                self.snapshotResolutions.removeValue(forKey: sessionId)
                self.resolvedDependencyKeys.removeValue(forKey: sessionId)
            }
        }

        func inheritedTotals(
            for sessionId: String,
            atOrBefore cutoffTimestamp: String,
            childSessionID: String? = nil,
            requireCompleteParent: Bool = false) throws
            -> CodexForkBaseline
        {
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
            guard resolution.indexedEvents != nil else {
                self.resolvedDependencyKeys[sessionId] = dependencyKey
                    .flatMap { CostUsageScanner.codexDependencyIsMissing($0) ? $0 : nil }
                return .unresolved
            }
            if !resolution.isComplete {
                // An indexed archive cannot be reopened to correct a provisional baseline.
                // Keep its parsed events for replay, even when the prefix covers the cutoff.
                self.resolvedDependencyKeys[sessionId] = nil
                guard !requireCompleteParent else { return .unresolved }
                // Independent live children can still use a covered parent prefix.
                if let childSessionID, self.savedForks.contains(SavedFork(
                    parentID: sessionId, childID: childSessionID, cutoff: cutoffTimestamp))
                {
                    return .unresolved
                }
                guard let lastTimestamp = resolution.indexedEvents?.last?.timestamp else { return .unresolved }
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
            // The physical file stamp already covers the unread tail. Recheck the
            // cutoff when indexing catches up, even if the parent never grows again.
            self.resolvedDependencyKeys[sessionId] = resolution.isComplete ? dependencyKey :
                dependencyKey.map { $0 + CostUsageFileUsage.partialParentSuffix }
            return .resolved(inherited)
        }

        private func inheritedTotals(
            from resolution: SnapshotResolution,
            cutoffTimestamp: String,
            cutoffDate: Date?) -> CostUsageCodexTotals?
        {
            func isAtOrBefore(_ timestamp: String) -> Bool {
                if let date = CostUsageScanner.dateFromTimestamp(timestamp), let cutoffDate {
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

        enum ForkRefresh {
            case useExistingChecks
            case waitForParent
            case validated(String)
        }

        /// The file path can contain separators. Strip the known identity before reading the stamp.
        private func canRenewDependency(
            _ key: String, prefix: String, metadata: CodexFileMetadata, nested: Bool) -> Bool
        {
            guard key.hasPrefix(prefix) else { return false }
            if key.hasSuffix(CostUsageFileUsage.partialParentSuffix) { return true }
            let stamp = key.dropFirst(prefix.count).split(
                separator: "|",
                maxSplits: 2,
                omittingEmptySubsequences: false)
            guard stamp.count == (nested ? 3 : 2), let mtime = Int64(stamp[0]), let size = Int64(stamp[1]),
                  size >= 0, !nested || stamp[2].hasPrefix("inherited|file|") else { return false }
            // A nested fork's own file can be unchanged while its ancestor grows.
            return size < metadata.size || (nested && size == metadata.size && mtime == metadata.mtimeUnixMs)
        }

        /// Recheck the cutoff only after the parent's index covers the file and its own
        /// inherited counters have been validated against the current ancestor chain.
        func refreshForkDependency(_ child: CostUsageFileUsage) throws -> ForkRefresh {
            guard let parentID = child.forkedFromId, let childID = child.sessionId,
                  let saved = child.codexForkAccountingState, !saved.metadata.isSubagentThread,
                  saved.metadata.sessionId == childID, saved.metadata.forkedFromId == parentID,
                  let cutoff = saved.metadata.forkTimestamp,
                  let date = CostUsageScanner.dateFromTimestamp(cutoff),
                  let oldKey = child.forkBaselineDependencyKey, oldKey.hasPrefix("file|"),
                  case let .found(url) = try self.fileIndex.lookup(sessionId: parentID),
                  let parent = self.cachedFiles[url.path] ?? self.cachedFiles[url.standardizedFileURL.path],
                  parent.sessionId == parentID, parent.hasCurrentCodexParser, parent.codexArchived != true
            else { return .useExistingChecks }

            let metadata = self.parentMetadata(url)
            guard let id = metadata.fileId, parent.codexScanFileId == id else { return .useExistingChecks }
            let prefix = self.dependencyPrefix(for: parentID, fileURL: url, fileID: id)
            guard self.canRenewDependency(
                oldKey,
                prefix: prefix,
                metadata: metadata,
                nested: parent.forkedFromId != nil),
                let current = try self.currentDependencyKey(for: parentID), current != oldKey,
                !CostUsageScanner.codexDependencyIsMissing(current) else { return .useExistingChecks }

            func waitForParent() -> ForkRefresh {
                self.pendingParentFiles[url.standardizedFileURL.path] = url
                return .waitForParent
            }
            let direct = self.dependencyKey(for: parentID, fileURL: url, metadata: metadata)
            if let ancestorID = parent.forkedFromId {
                guard let origin = parent.codexForkAccountingState, !origin.metadata.isSubagentThread,
                      origin.metadata.sessionId == parentID, origin.metadata.forkedFromId == ancestorID,
                      let inherited = parent.forkBaselineDependencyKey, inherited.hasPrefix("file|")
                else { return .useExistingChecks }
                // The child may be visited first. Let the normal budgeted pass renew or reparse
                // the intermediate fork before consulting its snapshots.
                guard current == direct + "|inherited|" + inherited else { return waitForParent() }
            }
            guard let index = try self.cachedSnapshotResolution(for: parentID, fileURL: url, metadata: metadata),
                  index.indexedEvents != nil else { return .useExistingChecks }
            guard index.isComplete, parent.mtimeUnixMs == metadata.mtimeUnixMs, parent.size == metadata.size,
                  index.dependencyKey == direct else { return waitForParent() }
            guard self.inheritedTotals(from: index, cutoffTimestamp: cutoff, cutoffDate: date) == saved.inheritedTotals
            else { return .useExistingChecks }
            guard try self.currentDependencyKey(for: parentID) == current else { return waitForParent() }
            return .validated(current)
        }

        func dependencyKeyUsed(for sessionId: String) -> String? {
            self.resolvedDependencyKeys[sessionId]
        }

        func takePendingParentFiles() -> [URL] {
            let files = self.pendingParentFiles.values.sorted(by: { $0.path < $1.path })
            self.pendingParentFiles.removeAll(keepingCapacity: true)
            return files
        }

        private func parentMetadata(_ file: URL) -> CodexFileMetadata {
            if self.cachedFiles[file.path]?.codexArchived == true {
                return CodexFileMetadata(path: file.path, mtimeUnixMs: 0, size: 0, fileId: nil)
            }
            return CostUsageScanner.codexFileMetadata(fileURL: file)
        }

        private func dependencyPrefix(for sessionId: String, fileURL: URL, fileID: String) -> String {
            ["file", sessionId, fileURL.standardizedFileURL.path, fileID, ""].joined(separator: "|")
        }

        private func dependencyKey(
            for sessionId: String, fileURL: URL, metadata: CodexFileMetadata? = nil) -> String
        {
            let file = metadata ?? self.parentMetadata(fileURL)
            return self.dependencyPrefix(for: sessionId, fileURL: fileURL, fileID: file.fileId ?? "unknown")
                + String(file.mtimeUnixMs) + "|" + String(file.size)
        }

        private func snapshotResolution(for sessionId: String) throws -> SnapshotResolution {
            try self.checkCancellation?()
            func remember(_ resolution: SnapshotResolution) -> SnapshotResolution {
                self.snapshotResolutions[sessionId] = resolution
                return resolution
            }

            let fileURL: URL
            switch try self.fileIndex.lookup(sessionId: sessionId) {
            case let .found(foundURL):
                fileURL = foundURL
            case let .missing(dependencyKey):
                CostUsageScanner.log.warning(
                    "Codex cost usage parent session file not found",
                    metadata: ["sessionId": sessionId])
                return remember(SnapshotResolution(dependencyKey: dependencyKey, isComplete: false))
            case .deferred:
                return remember(SnapshotResolution(dependencyKey: nil, isComplete: false))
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
            let parentMetadata = self.parentMetadata(fileURL)
            if let cachedResolution = try self.cachedSnapshotResolution(
                for: sessionId,
                fileURL: fileURL,
                metadata: parentMetadata)
            {
                if self.scanBudget != nil, !cachedResolution.isComplete {
                    self.pendingParentFiles[fileURL.standardizedFileURL.path] = fileURL
                }
                return remember(cachedResolution)
            }
            if self.scanBudget != nil {
                // A parent discovered while parsing a child must use the same persistent,
                // resumable scan path as ordinary files. Queue it for this refresh instead of
                // opening it here and bypassing the byte or wall-clock budget.
                self.pendingParentFiles[fileURL.standardizedFileURL.path] = fileURL
                return remember(SnapshotResolution(
                    dependencyKey: self.dependencyKey(for: sessionId, fileURL: fileURL),
                    isComplete: false))
            }

            // Direct resolver construction without a scan budget is retained for focused parser
            // tests and explicit unbounded callers. Production refreshes always install a budget.
            for _ in 0..<2 {
                let dependencyKeyBeforeParse = self.dependencyKey(for: sessionId, fileURL: fileURL)
                let parsed = try CostUsageScanner.parseCodexFileCancellable(
                    fileURL: fileURL,
                    range: .init(since: Date(), until: Date()),
                    inheritedResolver: self,
                    checkCancellation: self.checkCancellation)
                let dependencyKeyAfterParse = self.dependencyKey(for: sessionId, fileURL: fileURL)
                guard dependencyKeyBeforeParse == dependencyKeyAfterParse else { continue }

                guard let parsedSessionId = parsed.sessionId else {
                    CostUsageScanner.log.warning(
                        "Codex cost usage parent session missing session metadata",
                        metadata: ["sessionId": sessionId, "path": fileURL.path])
                    return remember(SnapshotResolution(dependencyKey: dependencyKeyAfterParse, isComplete: false))
                }
                if parsedSessionId != sessionId {
                    CostUsageScanner.log.warning(
                        "Codex cost usage parent session resolved to mismatched session id",
                        metadata: [
                            "requestedSessionId": sessionId,
                            "resolvedSessionId": parsedSessionId,
                            "path": fileURL.path,
                        ])
                    return remember(SnapshotResolution(dependencyKey: dependencyKeyAfterParse, isComplete: false))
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
                return remember(resolution)
            }

            CostUsageScanner.log.warning(
                "Codex cost usage parent session changed while reading; deferring inherited baseline",
                metadata: ["sessionId": sessionId, "path": fileURL.path])
            return remember(SnapshotResolution(dependencyKey: nil, isComplete: false))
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
        var cacheCreateUnknown: Int?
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
        reportContext: CostUsageReportContext? = nil,
        buildCodexReport: Bool = true,
        checkCancellation: CancellationCheck?) throws -> CostUsageDailyReport
    {
        let range = CostUsageDayRange(since: since, until: until, calendar: options.calendar)
        let emptyReport = CostUsageDailyReport(data: [], summary: nil)
        try checkCancellation?()

        // Provider-specific by design: Codex scans publish to SQLite before streaming a daily report.
        switch provider {
        case .codex:
            var unsaved: CostUsageCache?
            do {
                guard try self.refreshCodexHistory(
                    range: range,
                    now: now,
                    options: options,
                    unsaved: &unsaved,
                    checkCancellation: checkCancellation)
                else { return emptyReport }
            } catch CostUsageStore.StoreError.invalidData {
                // Requests could not be loaded. Leave that scan unpublished and read the committed ledger.
            }
            guard buildCodexReport else { return emptyReport }
            let roots = Self.codexSessionsRoots(options: options)
            let rootsFingerprint = Self.codexRootsFingerprint(roots)
            var view = CostUsageStoreAccess.reportView(
                cacheRoot: options.cacheRoot,
                home: CodexHomeCostStoreScope.key(options: options),
                request: CodexReportViewRequest(
                    calendar: range.calendar,
                    cacheRoot: options.cacheRoot,
                    roots: roots,
                    range: range,
                    rootsFingerprint: rootsFingerprint,
                    sourceScope: nil,
                    requireCompleteHistory: false,
                    includesQuotaSlices: true))
            // A failed first write has no committed report to stream. Never replace a concurrent publication.
            if let unsaved, !view.hasHistory, view.lastScanUnixMs == 0 {
                view = CostUsageStoreReadView(cache: unsaved, purpose: .report)
            }
            return view.previousReport(range: range, rootsFingerprint: rootsFingerprint)?.report(in: range)
                ?? view.reports(range: range, cacheRoot: options.cacheRoot, roots: roots, includeBreakdowns: false)
                .daily
        // Provider-specific by design: Claude and Vertex share a transcript parser with separate log filters.
        case .claude, .vertexai:
            var filtered = options
            if provider == .vertexai, filtered.claudeLogProviderFilter == .all {
                filtered.claudeLogProviderFilter = .vertexAIOnly
            }
            return try self.loadClaudeReport(
                provider: provider,
                range: range,
                now: now,
                options: filtered,
                reportContext: reportContext,
                checkCancellation: checkCancellation).daily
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
        /// Quota weeks need exact request times. Hourly sums cover the days before this one.
        let quotaSlicesSinceKey: String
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
            let quotaSince = calendar.date(byAdding: .day, value: -CostUsageTokenSnapshot.quotaWeekReachDays, to: until)
            self.quotaSlicesSinceKey = Self.dayKey(from: quotaSince ?? since, calendar: calendar)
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

        func contains(_ day: String) -> Bool {
            Self.isInRange(dayKey: day, since: self.sinceKey, until: self.untilKey)
        }

        func scans(_ day: String) -> Bool {
            Self.isInRange(dayKey: day, since: self.scanSinceKey, until: self.scanUntilKey)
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
        workRecorder?.record(\.codexListingRootStandardizations)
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

    private static func canAwaitRolloutMove(_ path: String, usage: CostUsageFileUsage) -> Bool {
        !usage.days.isEmpty && usage.codexScanFileId?.hasPrefix("zstd") != true
            && URL(fileURLWithPath: path, isDirectory: false).lastPathComponent.hasPrefix("rollout-")
    }

    private static func cachedCodexSessionFiles(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        roots: [URL],
        excludingPaths: Set<String>) -> [URL]
    {
        cache.files.compactMap { path, usage in
            guard usage.codexArchived != true, !excludingPaths.contains(path),
                  !excludingPaths.contains(Self.codexPathKey(URL(fileURLWithPath: path, isDirectory: false)))
            else { return nil }
            let hasRelevantDay = usage.days.keys.contains {
                range.scans($0)
            }
            guard hasRelevantDay || usage.hasBufferedCodexForkRetryLines || usage.hasPendingCodexScanWork
                || !usage.hasCurrentCodexParser,
                FileManager.default.fileExists(atPath: path) else { return nil }
            let fileURL = URL(fileURLWithPath: path)
            guard Self.isWithinCodexRoots(fileURL: fileURL, roots: roots) else { return nil }
            return fileURL
        }
    }

    private static func cachedCodexSessionIndex(
        cache: CostUsageCache,
        roots: [URL],
        knownExistingPaths: Set<String>) -> [String: URL]
    {
        var out: [String: URL] = [:]
        for (path, usage) in cache.files {
            guard usage.codexArchived != true, let sessionId = usage.sessionId,
                  !sessionId.isEmpty else { continue }
            if knownExistingPaths.contains(Self.codexPathKey(URL(fileURLWithPath: path))) {
                out[sessionId] = URL(fileURLWithPath: path)
                continue
            }
            guard FileManager.default.fileExists(atPath: path) else { continue }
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
            range.scans(dayKey)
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
            where range.scans(dayKey)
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
            where range.scans(dayKey)
        {
            out[dayKey] = new[dayKey]
        }
        out = out.filter { key, _ in
            CostUsageDayRange.isInRange(dayKey: key, since: retainedSinceKey, until: retainedUntilKey)
        }
        return out.isEmpty ? nil : out
    }

    static func validatedPriorityTurns(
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
                && !range.scans(day)
        }
        out.merge(new) { _, replacement in replacement }
        return out
    }

    /// The existing packed key slot accepts compact strings. "!" is outside the mirror
    /// alphabet, so bare usage never pairs with a typed response. Bind the original line
    /// and the exact inherited timestamp without retaining any source text.
    static let bareUsagePricingPrefix = "!"

    private static func bareUsagePricingKey(line: Data, timestamp: String?) -> String {
        var hash = SHA256()
        hash.update(data: line)
        hash.update(data: Data([0]))
        hash.update(data: Data((timestamp ?? "").utf8))
        let digest = Data(hash.finalize()).base64EncodedString()
        return Self.bareUsagePricingPrefix + digest.prefix(CostUsageIdentity.inlineLength - 1)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func codexTokenIndexAnchor(
        fileURL: URL,
        indexedBytes: Int64) -> CostUsageCodexTokenIndexAnchor?
    {
        guard indexedBytes > 0 else { return nil }
        let windowStart = max(0, indexedBytes - 64 * 1024)
        let byteCount = Int(indexedBytes - windowStart)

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

    private static func codexLookbackKeys(_ range: CostUsageDayRange) -> (since: String, until: String) {
        let since = self.dayKey(
            range.scanSinceKey, addingDays: -self.codexActiveSessionLookbackDays, calendar: range.calendar)
            ?? range.scanSinceKey
        let until = self.dayKey(range.scanSinceKey, addingDays: -1, calendar: range.calendar) ?? since
        return (since, until)
    }

    static func codexPartitionDirectory(root: URL, date: Date, calendar: Calendar) -> URL {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return root
            .appendingPathComponent(String(format: "%04d", components.year ?? 1970), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", components.month ?? 1), isDirectory: true)
            .appendingPathComponent(String(format: "%02d", components.day ?? 1), isDirectory: true)
    }

    private static func filterRecentlyModified(files: [URL], modifiedSince: Date) -> [URL] {
        files.filter { fileURL in
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true, let modifiedAt = values?.contentModificationDate else { return false }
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
        guard let date = self.parseDayKey(dayKey, calendar: calendar), let shifted = calendar.date(
            byAdding: .day,
            value: days,
            to: date) else { return nil }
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
            guard values?.isRegularFile == true, let modifiedAt = values?.contentModificationDate,
                  modifiedAt >= modifiedSince else { continue }
            out.append(fileURL)
        }
        return out
    }

    /// Tells which sessions the roots contain. Resolving a folder takes several system calls, and sessions share
    /// folders.
    struct CodexSessionFolders {
        private let roots: [String]
        private var known: [String: Bool] = [:]

        init(roots: [URL]) {
            self.roots = roots.map { root in
                let path = CostUsageScanner.codexResolvedPath(root)
                return path.hasSuffix("/") ? path : path + "/"
            }
        }

        mutating func contain(session path: String) -> Bool {
            let folder = (path as NSString).deletingLastPathComponent
            if let isInside = self.known[folder] { return isInside }
            let resolved = CostUsageScanner.codexResolvedPath(URL(fileURLWithPath: folder, isDirectory: true)) + "/"
            let isInside = self.roots.contains { resolved.hasPrefix($0) }
            self.known[folder] = isInside
            return isInside
        }
    }

    static func isWithinCodexRoots(fileURL: URL, roots: [URL]) -> Bool {
        var folders = CodexSessionFolders(roots: roots)
        return folders.contain(session: fileURL.path)
    }

    /// A session belongs to the folder that lists it, even when the file itself is a link to another disk. Every
    /// listing must use this name: the ledger drops and rereads files whose name changes between rounds.
    private static func codexSessionPath(_ url: URL) -> String {
        let folder = self.codexResolvedPath(url.deletingLastPathComponent())
        return (folder.hasSuffix("/") ? folder : folder + "/") + url.lastPathComponent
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
            guard visitLimit > 0 else {
                return CodexDirectoryPage(files: [], nextOffset: max(0, resumeOffset), visits: 0)
            }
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
                workRecorder?.record(\.codexDiscoveryVisits)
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

    /// Skip calendar dates before the first existing partition; all-history scans must not probe empty centuries.
    static func firstPartitionDate(root: URL, sinceKey: String, calendar: Calendar) -> Date {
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
            let dayDirectory = Self.codexPartitionDirectory(root: root, date: date, calendar: calendar)
            let page = Self.codexDirectoryCursorRegistry.page(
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
            if let scanBudget, case .deferBudget = scanBudget.admit(workBytes: 1) {
                return CodexDatePartitionListing(
                    files: out,
                    isComplete: false,
                    nextDayKey: CostUsageDayRange.dayKey(from: date, calendar: calendar))
            }
            let dayDir = Self.codexPartitionDirectory(root: root, date: date, calendar: calendar)
            if let items = try? FileManager.default.contentsOfDirectory(
                at: dayDir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles])
            {
                for item in items where item.pathExtension.lowercased() == "jsonl" {
                    out.append(item)
                }
            }
            scanBudget?.consume(workBytes: 1)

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

    private struct CodexPageDiscovery {
        let range: CostUsageDayRange
        let preferNewest: Bool
        let excludedPendingPathKeys: Set<String>
        let workRecorder: CodexScanWorkRecorder?
        let listingMetadata: CodexListingMetadataReader
        let noteListed: ([URL]) -> Void

        func hasTail(_ url: URL, usage: CostUsageFileUsage) -> Bool {
            guard usage.codexArchived != true, !usage.hasPendingCodexForkRetry else { return false }
            let metadata = self.listingMetadata(url)
            if metadata.fileId != nil { self.noteListed([url]) }
            return usage.codexScanFileId == metadata.fileId &&
                CostUsageScanner.codexLogicalTargetHasUnconsumedTail(metadata: metadata, cached: usage)
        }

        func candidates(_ files: [URL]) -> [URL] {
            self.noteListed(files)
            return files.compactMap { file in
                let url = URL(fileURLWithPath: CostUsageScanner.codexSessionPath(file))
                return self.excludedPendingPathKeys.contains(CostUsageScanner.codexPathKey(url)) ? nil : url
            }
        }

        func enqueue(_ files: [URL], state: inout CostUsageCodexActiveLookbackState) {
            guard !files.isEmpty else { return }
            let ordered = self.preferNewest
                ? CostUsageScanner.sortedCodexSessionFilesNewestFirst(files, metadata: self.listingMetadata) : files
            CostUsageScanner.appendCodexActiveLookbackPaths(ordered, state: &state)
        }
    }

    private static let codexLiveDirectoryCursors = CodexDirectoryCursorRegistry()

    /// The main cursor can spend hours in older partitions. Check only directory mtimes for
    /// earlier visible days, and always revisit today and yesterday across midnight.
    private static func refreshCodexLiveDays(
        state: inout CostUsageCodexActiveLookbackState,
        cache: CostUsageCache,
        discovery: CodexPageDiscovery,
        listed: [URL]?,
        shouldStop: () throws -> Bool) throws -> [String: Int]
    {
        let range = discovery.range
        let calendar = range.calendar
        guard let today = Self.parseDayKey(range.untilKey, calendar: calendar),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return [:] }
        var directories: [String: Int] = [:]
        var cursor = state.liveDiscovery ?? CostUsageCodexLiveDiscovery()
        let waiting = Set(cursor.directories.map(\.path))
        let since = Self.parseDayKey(range.sinceKey, calendar: calendar)
        // A later pass must check each waiting folder against its original scan timestamp.
        for path in state.rootPaths {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let first = if let since, since.timeIntervalSince1970 >= 0 {
                since
            } else {
                Self.firstPartitionDate(root: root, sinceKey: range.sinceKey, calendar: calendar)
            }
            var date = today
            var age = 0
            while date >= min(first, yesterday) {
                let directory = Self.codexPartitionDirectory(root: root, date: date, calendar: calendar)
                let key = directory.path
                directories[key] = age
                if listed == nil, !waiting.contains(key) {
                    cursor.directories.append(.init(path: key, modifiedSince: cache.lastScanUnixMs))
                }
                guard let prior = calendar.date(byAdding: .day, value: -1, to: date) else { break }
                date = prior
                age += 1
            }
        }
        if try shouldStop() {
            state.liveDiscovery = cursor
            return [:]
        }
        var queued = Set(state.pendingFilePaths)
        func enqueue(_ url: URL, age: Int) {
            guard !queued.contains(url.path) else { return }
            // A session may append again just after its turn in the rotating metadata scan.
            if let usage = cache.files[url.path], age >= 2 || !discovery.hasTail(url, usage: usage) { return }
            let file = Self.codexSessionPath(url)
            guard file == url.path || cache.files[file] == nil,
                  state.rootPaths.contains(where: { file.hasPrefix($0 + "/") }),
                  queued.insert(file).inserted else { return }
            state.pendingFilePaths.append(file)
        }
        if let listed {
            for file in listed {
                if let age = Self.codexLiveAge(file.path, directories: directories) {
                    enqueue(file, age: age)
                }
            }
            state.liveDiscovery = nil
            return directories
        }

        // Resume the entire round, including other roots, before revisiting a busy day.
        var remaining = cursor.directories[...]
        while let folder = remaining.first {
            if try shouldStop() { break }
            let directory = URL(fileURLWithPath: folder.path, isDirectory: true)
            if let age = directories[folder.path], age < 2 || cursor.offset > 0 ||
                Self.codexFileMetadata(fileURL: directory).mtimeUnixMs >= folder.modifiedSince
            {
                let page = Self.codexLiveDirectoryCursors.page(
                    directoryURL: directory,
                    resumeOffset: cursor.offset,
                    visitLimit: 64,
                    filter: { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".jsonl") },
                    workRecorder: discovery.workRecorder)
                discovery.noteListed(page.files)
                for url in page.files {
                    enqueue(url, age: age)
                }
                if let offset = page.nextOffset {
                    cursor.offset = offset
                    continue
                }
            }
            cursor.offset = 0
            remaining = remaining.dropFirst()
        }
        cursor.directories = Array(remaining)
        state.liveDiscovery = remaining.isEmpty ? nil : cursor
        return directories
    }

    private static func codexLiveAge(_ path: String, directories: [String: Int]) -> Int? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        return directories[String(path[..<slash])]
    }

    private static func promoteCodexLiveFiles(
        _ appends: [String],
        directories: [String: Int],
        state: inout CostUsageCodexActiveLookbackState) -> [Int]
    {
        guard !appends.isEmpty || !directories.isEmpty else { return [] }
        if !appends.isEmpty {
            let queued = Set(state.pendingFilePaths)
            state.pendingFilePaths.append(contentsOf: appends.filter { !queued.contains($0) })
        }

        // Keep FIFO within each queue so that new arrivals cannot displace waiting files.
        let tails = Set(appends)
        var visible: [(path: String, age: Int)] = []
        var history: [String] = []
        for path in state.pendingFilePaths {
            if let age = Self.codexLiveAge(path, directories: directories) {
                visible.append((path, age))
            } else if tails.contains(path) {
                visible.append((path, 0))
            } else {
                history.append(path)
            }
        }
        guard let newest = visible.map(\.age).min() else { return [] }
        let recent = visible.compactMap { $0.age == newest ? $0.path : nil }
        let older = visible.compactMap { $0.age == newest ? nil : $0.path }
        let limit = Self.codexCatchUpScanCandidateLimit / (history.isEmpty ? 1 : 2)
        let first = min(recent.count, limit - min(older.count, limit / 4))
        let second = min(older.count, limit - first)
        var ordered = Array(recent.prefix(first))
        ordered.append(contentsOf: older.prefix(second))
        ordered.append(contentsOf: history)
        ordered.append(contentsOf: recent.dropFirst(first))
        ordered.append(contentsOf: older.dropFirst(second))
        state.pendingFilePaths = ordered

        // Only split the budget where another group is actually waiting.
        var boundaries: [Int] = []
        if second > 0 { boundaries.append(first) }
        if !history.isEmpty { boundaries.append(first + second) }
        return boundaries
    }

    private static func advanceCodexCurrentWindow(
        root: URL,
        discovery: CodexPageDiscovery,
        remainingDiscoveryVisits: inout Int,
        state: inout CostUsageCodexActiveLookbackState)
    {
        let range = discovery.range
        let rootPath = Self.codexResolvedPath(root)
        state.currentWindowNextDayKeyByRoot = state.currentWindowNextDayKeyByRoot ?? [:]
        state.currentWindowDirectoryOffsetByRoot = state.currentWindowDirectoryOffsetByRoot ?? [:]
        state.currentWindowFlatDirectoryOffsetByRoot = state.currentWindowFlatDirectoryOffsetByRoot ?? [:]
        var completedPartitionRoots = Set(state.completedCurrentWindowRootPaths ?? [])
        var completedFlatRoots = Set(state.completedCurrentWindowFlatRootPaths ?? [])
        var discoveredFiles: [URL] = []

        if !completedPartitionRoots.contains(rootPath), remainingDiscoveryVisits > 0 {
            let page = Self.listCodexSessionFilesByDatePartitionPage(
                root: root,
                scanSinceKey: range.scanSinceKey,
                scanUntilKey: range.scanUntilKey,
                resumeDayKey: state.currentWindowNextDayKeyByRoot?[rootPath],
                resumeDirectoryOffset: state.currentWindowDirectoryOffsetByRoot?[rootPath] ?? 0,
                visitLimit: remainingDiscoveryVisits,
                preferNewest: discovery.preferNewest,
                calendar: range.calendar,
                workRecorder: discovery.workRecorder)
            remainingDiscoveryVisits -= page.visits
            discoveredFiles.append(contentsOf: discovery.candidates(page.files))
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
            let page = Self.codexDirectoryCursorRegistry.page(
                directoryURL: root,
                resumeOffset: state.currentWindowFlatDirectoryOffsetByRoot?[rootPath] ?? 0,
                visitLimit: remainingDiscoveryVisits,
                filter: { name in
                    guard name.lowercased().hasSuffix(".jsonl") else { return false }
                    guard let dayKey = Self.dayKeyFromFilename(name) else { return true }
                    return range.scans(dayKey)
                },
                workRecorder: discovery.workRecorder)
            remainingDiscoveryVisits -= page.visits
            discoveredFiles.append(contentsOf: discovery.candidates(page.files))
            if let nextOffset = page.nextOffset {
                state.currentWindowFlatDirectoryOffsetByRoot?[rootPath] = nextOffset
            } else {
                completedFlatRoots.insert(rootPath)
                state.currentWindowFlatDirectoryOffsetByRoot?.removeValue(forKey: rootPath)
            }
        }

        discovery.enqueue(discoveredFiles, state: &state)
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
            let keys = Self.codexLookbackKeys(range)
            let listing = Self.listCodexSessionFilesByDatePartition(
                root: root,
                scanSinceKey: keys.since,
                scanUntilKey: keys.until,
                calendar: range.calendar,
                scanBudget: scanBudget,
                resumeDayKey: state.nextDayKeyByRoot[rootPath])
            let recent = Self.filterRecentlyModified(files: listing.files, modifiedSince: modifiedSince)
            Self.appendCodexActiveLookbackPaths(recent, state: &state)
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

    private static func advanceCodexActiveLookbackPage(
        root: URL,
        discovery: CodexPageDiscovery,
        modifiedSince: Date,
        remainingDiscoveryVisits: inout Int,
        state: inout CostUsageCodexActiveLookbackState)
    {
        let range = discovery.range
        let rootPath = Self.codexResolvedPath(root)
        var completedRootPaths = Set(state.completedRootPaths)
        guard !completedRootPaths.contains(rootPath), remainingDiscoveryVisits > 0 else { return }
        state.nextDirectoryOffsetByRoot = state.nextDirectoryOffsetByRoot ?? [:]
        let keys = Self.codexLookbackKeys(range)
        let page = Self.listCodexSessionFilesByDatePartitionPage(
            root: root,
            scanSinceKey: keys.since,
            scanUntilKey: keys.until,
            resumeDayKey: state.nextDayKeyByRoot[rootPath],
            resumeDirectoryOffset: state.nextDirectoryOffsetByRoot?[rootPath] ?? 0,
            visitLimit: remainingDiscoveryVisits,
            preferNewest: discovery.preferNewest,
            calendar: range.calendar,
            workRecorder: discovery.workRecorder)
        remainingDiscoveryVisits -= page.visits
        let recent = Self.filterRecentlyModified(files: page.files, modifiedSince: modifiedSince)
        discovery.enqueue(discovery.candidates(recent), state: &state)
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
                let resolvedPath = Self.codexSessionPath(URL(fileURLWithPath: path, isDirectory: false))
                return normalizedPaths.insert(resolvedPath).inserted ? resolvedPath : nil
            }
            queuedPaths = normalizedPaths
        } else {
            queuedPaths = Set(state.pendingFilePaths)
        }
        for fileURL in files {
            let resolvedPath = Self.codexSessionPath(fileURL)
            guard queuedPaths.insert(resolvedPath).inserted else { continue }
            state.pendingFilePaths.append(resolvedPath)
        }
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
            let resolvedPath = Self.codexSessionPath(URL(fileURLWithPath: path, isDirectory: false))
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
        workRecorder?.record(\.activeLookbackCompletionCandidates, count: completedFilePaths.count)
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
            let resolvedPath = Self.codexSessionPath(fileURL)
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
            // A deferred append still owns its turn even when its old target was complete.
            if !processedPaths.contains(fileURL.path),
               Self.codexLogicalTargetHasUnconsumedTail(metadata: metadata, cached: usage) { return nil }
            return resolvedPath
        })
    }

    private static func listCodexSessionFilesFlat(root: URL, scanSinceKey: String, scanUntilKey: String) -> [URL] {
        guard FileManager.default.fileExists(atPath: root.path),
              let items = try? FileManager.default.contentsOfDirectory(
                  at: root.resolvingSymlinksInPath(),
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }

        var out: [URL] = []
        for item in items where item.pathExtension.lowercased() == "jsonl" {
            if let dayKey = Self.dayKeyFromFilename(item.lastPathComponent), !CostUsageDayRange.isInRange(
                dayKey: dayKey,
                since: scanSinceKey,
                until: scanUntilKey)
            {
                continue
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

    static func dayKeyFromFilename(_ filename: String) -> String? {
        guard let regex = self.codexFilenameDateRegex else { return nil }
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        guard let match = regex.firstMatch(in: filename, range: range), let matchRange = Range(
            match.range(at: 1),
            in: filename) else { return nil }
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
        /// A request already counted while the archive waited for its parent.
        var archiveRowIndex: Int?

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
        let candidates = [payloadModel, payloadModelName, infoModel, infoModelName]
        // Missing fields preserve context, while blank fields explicitly clear it.
        for candidate in candidates {
            if let model = self.codexModelEvidence(candidate) { return model }
        }
        return candidates.contains { $0 != nil } ? "" : nil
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
        // Same contract as token_count events: Codex packs store input INCLUDING cached reads, and pricing/total
        // math treats cached as a subset. Subtracting here double-discounted cached input (#3120 regression).
        let totalInput = max(0, inputTokens)
        let cached = min(max(0, cachedTokens), totalInput)
        guard totalInput > 0 || outputTokens > 0 else { return nil }

        func modelEvidence(_ container: [String: Any]?) -> String? {
            Self.codexModelEvidence(container?["model"] as? String)
                ?? Self.codexModelEvidence(container?["model_name"] as? String)
        }

        return (
            CostUsageCodexTotals(
                input: totalInput,
                cached: cached,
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

    static func parseCodexSessionMetadata(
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
        archive: CodexArchiveReader? = nil,
        replayingArchive: Bool = false,
        scanTargetSize: Int64? = nil,
        maxBytesToRead: Int64? = nil,
        shouldStopReading: ((Int64) -> Bool)? = nil,
        inheritedResolver: CodexInheritedTotalsResolver? = nil,
        inheritedTotalsResolver: ((String, String) throws -> CodexForkBaseline)? = nil,
        ownedRequestObserver: ((CodexRequestUsageRecord, String, CodexRequestPricingEvidence) -> Void)? = nil,
        rejectedRequestObserver: ((CodexInvalidRequestUsage) -> Void)? = nil,
        scanIssueObserver: (() -> Void)? = nil,
        checkCancellation: CancellationCheck? = nil) throws -> CodexParseResult
    {
        var currentModel = initialModel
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
        var accumulator = CodexSnapshotAccumulator(state: .init(
            countedTotals: initialTotals,
            rawTotalsBaseline: initialRawTotalsBaseline ?? initialTotals,
            sawDivergentTotals: initialHasDivergentTotals,
            rawTotalsWatermark: initialRawTotalsWatermark ?? initialRawTotalsBaseline ?? initialTotals,
            seenRawTotals: initialSeenRawTotals,
            sawInterleavedTotals: initialHasInterleavedTotals))
        var deferredError: Error?

        var days: [String: [String: [Int]]] = [:]
        var rows: [CodexUsageRow] = []
        var rowSourceEndOffsets: [Int: Int64] = [:]
        var tokenSnapshots: [CostUsageCodexTokenSnapshot] = []
        var lastAcceptedTokenTimestamp = initialForkAccountingState?.appendContext?.lastAcceptedTokenTimestamp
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

        func adjacentMirrorKeys(
            turnID: String?,
            usage: CostUsageCodexTotals,
            total: CostUsageCodexTotals?,
            timestamp: String) -> Set<String>
        {
            var keys: Set<String> = [Self.codexMirrorKey(
                turnID: turnID,
                usage: usage,
                total: nil,
                timestamp: timestamp)]
            // The counter alias deliberately omits time; request size alone never establishes a mirror.
            if let total {
                keys.insert(Self.codexMirrorKey(turnID: turnID, usage: usage, total: total, timestamp: nil))
            }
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
            let snapshot = Self.codexMirrorKey(turnID: turnID, usage: usage, total: total, timestamp: timestamp)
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

        func ownsRequest(thread: String, session: String?) -> Bool {
            !suppressUnownedCopiedPrefix && thread == sessionId
                && (session == nil || session == (requestLedger.sessionID ?? sessionId))
        }

        func handleRequestLedger(
            _ record: CodexRequestUsageRecord,
            endOffset: Int64?,
            deferredMirror: CodexNearMirror?) -> CodexNearMirror?
        {
            guard ownsRequest(thread: record.threadID, session: record.sessionID),
                  let day = Self.dayKeyFromTimestamp(record.timestamp, calendar: range.calendar)
                  ?? Self.dayKeyFromParsedISO(record.timestamp, calendar: range.calendar)
            else { return nil }
            let usage = record.usage
            let responseID = CostUsageIdentity.compact(record.responseID)
            let timestamp = record.timestamp
            let turnID = record.turnID ?? currentTurnID ?? requestLedger.activeTurnID
            var keys = [
                Self.codexMirrorKey(turnID: turnID, usage: usage, total: record.threadTotal, timestamp: timestamp),
                Self.codexMirrorKey(turnID: turnID, usage: usage, total: nil, timestamp: timestamp),
            ]
            if let turnTotal = record.turnTotal {
                keys.append(Self.codexMirrorKey(turnID: turnID, usage: usage, total: turnTotal, timestamp: timestamp))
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
                    // A mirror removes the row but still occupies its original ordinal on replay.
                    if archive == nil, !replayingArchive { rowSourceEndOffsets.removeValue(forKey: index) }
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
                requestLedger.updatePerformance(turnID) { $0.reportedOutputTokens = record.turnTotal?.output }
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

        // An older parser saved this mirrored token_count observation as its own row. Keep its key on the
        // ledger row that owns the request so a parser upgrade can recover that row's saved pricing.
        func rememberMirroredLegacyPricingKey(
            responseID: String,
            legacyRow: CodexUsageRow,
            mirror: (snapshot: String, owningResponseID: String?))
        {
            // A bounded slice can end between the ledger row and this mirror; the ledger row is then retained.
            guard let ledger = rows.last(where: { $0.responseID == responseID })
                ?? retainedRows.values.first(where: { $0.responseID == responseID }),
                let ledgerIndex = ledger.eventIndex, ledger.model == legacyRow.model,
                let legacyKey = CodexSourcePricingKey(legacyRow),
                mirror.owningResponseID == responseID
                || ledger.requestMirrorKeys?.contains(mirror.snapshot) == true else { return }
            ledgerLegacyPricingKeys[ledgerIndex] = legacyKey
        }

        func add(dayKey: String, model: String, input: Int, cached: Int, output: Int) {
            guard range.scans(dayKey)
            else { return }
            let normModel = CostUsagePricing.normalizeCodexModel(model)

            var dayModels = days[dayKey] ?? [:]
            var packed = dayModels[normModel] ?? [0, 0, 0]
            packed[0] += input
            packed[1] += cached
            packed[2] += output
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
            guard range.scans(day)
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

        // Counts one-shot codex exec / headless rollout rows whose usage object is not wrapped in the
        // interactive event_msg/token_count envelope. Tokscale parity: accept OpenAI and completion-style
        // aliases, keep cached input as a subset of input, and fall back to the last accepted timestamp
        // so timestamp-less responses remain attributable to the active day.
        func handleBareUsage(
            line: Data,
            totals: CostUsageCodexTotals,
            modelEvidence: String?,
            timestamp: String?,
            sourceEndOffset: Int64) -> Bool
        {
            let resolvedTimestamp = timestamp ?? lastAcceptedTokenTimestamp
            guard let dayKey = resolvedTimestamp.flatMap({
                Self.dayKeyFromTimestamp($0, calendar: range.calendar)
                    ?? Self.dayKeyFromParsedISO($0, calendar: range.calendar)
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
                mirrorKeys: [Self.bareUsagePricingKey(line: line, timestamp: resolvedTimestamp)],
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

        func forkBaseline(parentID: String, cutoff: String) throws -> CodexForkBaseline? {
            if let inheritedResolver {
                return try inheritedResolver.inheritedTotals(
                    for: parentID,
                    atOrBefore: cutoff,
                    childSessionID: sessionId,
                    requireCompleteParent: archive != nil || replayingArchive)
            }
            return try inheritedTotalsResolver?(parentID, cutoff)
        }

        func resolveForkBaseline(parentSessionId: String, forkedAt: String) throws {
            guard !forkBaselineResolved,
                  let baseline = try forkBaseline(parentID: parentSessionId, cutoff: forkedAt) else { return }
            forkBaselineResolved = true
            switch baseline {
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

        // Codex Desktop paginated rollouts keep the original `forked_from_id` while continuing the
        // same cumulative counter in a new file. The ancestor snapshot is then far below the first
        // `total - last` gap (the previous page's last total), and totals-only fork accounting bills
        // the whole thread to the new page. Raise the inherited baseline to that local proof only
        // when `history_base.thread_id` is not the fork parent already subtracted by #1164.
        func raiseInheritedBaselineIfContinuedCounter(
            total: CostUsageCodexTotals,
            last: CostUsageCodexTotals)
        {
            guard accumulator.countedTotals == nil, let currentInherited = inheritedTotals,
                  let historyBaseThreadId,
                  !CodexSubagentRolloutShape.sameConcreteSessionID(historyBaseThreadId, forkedFromId),
                  Self.codexTotalsAtLeast(total, last) else { return }
            let localInherited = Self.codexTotalDelta(from: last, to: total)
            guard localInherited.input > 0 || localInherited.cached > 0 || localInherited.output > 0,
                  Self.codexTotalsAtLeast(localInherited, currentInherited),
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

        func enrichLeaf(_ metadata: CodexSessionMetadata, restarting: Bool) throws {
            if forkedFromId == nil, let enrichedParentID = metadata.forkedFromId {
                forkedFromId = enrichedParentID
                codexSession.forkedFromId = enrichedParentID
                forkTimestamp = metadata.forkTimestamp ?? forkTimestamp
                if restarting { try configureForkAccountingIfReady() }
            }
            projectPath = projectPath ?? metadata.projectPath
            subagentHistoryStartOrdinal = subagentHistoryStartOrdinal ?? metadata.subagentHistoryStartOrdinal
            if restarting { historyBaseThreadId = historyBaseThreadId ?? metadata.historyBaseThreadId }
            observeTimestamp(metadata.forkTimestamp)
            if codexSession.cwd == nil { observeCwd(metadata.projectPath) }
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
                try enrichLeaf(metadata, restarting: true)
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

        func handleTokenCount(_ record: CodexTokenCountRecord, sourceEndOffset: Int64?) {
            observeTimestamp(record.timestamp)
            guard let dayKey = Self.dayKeyFromTimestamp(record.timestamp, calendar: range.calendar)
                ?? Self.dayKeyFromParsedISO(record.timestamp, calendar: range.calendar),
                !suppressUnownedCopiedPrefix else { return }

            let model = Self.codexModelEvidence(currentModel)
                ?? Self.codexModelEvidence(record.model)
                ?? CostUsagePricing.codexUnattributedModel
            let total = record.total
            let last = record.last
            let mirrorTurnID = record.turnID ?? currentTurnID ?? requestLedger.activeTurnID
            // Keep the observed identity even when usage must wait for a verified parent baseline.
            let observationKey = Self.codexMirrorKey(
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

            let adjustedTotal = total.map { raw in
                guard let inheritedTotals else { return raw }
                return Self.codexTotalDelta(from: inheritedTotals, to: raw)
            }
            guard let deltaUsage = accumulator.count(
                last: last,
                total: adjustedTotal,
                forked: forkedFromId != nil,
                remainingInherited: &remainingInheritedTotals)
            else { return }
            defer { requestLedger.rememberLegacyCounter(total, when: owner == nil) }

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
            if deltaUsage.input == 0, deltaUsage.cached == 0, deltaUsage.output == 0 {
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
            requestLedger.updatePerformance(turnID) { $0.observeReasoningEffort(metadata.reasoningEffort) }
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
                requestLedger.updatePerformance(completion.turnID) { $0.completion = completion }
            case let .tokenCount(record):
                handleTokenCount(record, sourceEndOffset: sourceEndOffset)
            case let .tokenUsageRecord(record):
                return handleRequestLedger(
                    record,
                    endOffset: sourceEndOffset,
                    deferredMirror: deferredMirror)
            case let .invalidRequestUsage(record):
                guard ownsRequest(thread: record.threadID, session: record.sessionID) else { return nil }
                rejectedRequestObserver?(record)
                if let turnID = record.turnID ?? currentTurnID ?? requestLedger.activeTurnID {
                    requestLedger.updatePerformance(turnID) { $0.hasRejectedUsage = true }
                }
            }
            return nil
        }

        let maxLineBytes = Self.codexSessionMetadataMaxLineBytes

        var pendingSubagentLines = initialBufferedSubagentLines
        var bufferedUnresolvedForkLines = initialBufferedUnresolvedForkLines

        if let initialBufferedSubagentLines, startOffset > 0 {
            for buffered in initialBufferedSubagentLines {
                guard case let .sessionMeta(metadata) = buffered.line else { continue }
                try handleSessionMetadata(metadata)
            }
        } else if startOffset == 0, archive == nil,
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
            endOffset: Int64)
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
            if archive != nil, !didCaptureLeafMetadata, case let .sessionMeta(metadata) = fastLine,
               metadata.isSubagentThread
            {
                do {
                    try handleSessionMetadata(metadata)
                    pendingSubagentLines = []
                } catch {
                    deferredError = error
                    return
                }
            }
            if pendingSubagentLines != nil {
                pendingSubagentLines?.append(bufferedLine)
            } else {
                let previousIndex = codexUsageRowIndex
                do {
                    bufferedLine.ledgerMirror = try processFastLine(fastLine, sourceEndOffset: endOffset)
                } catch {
                    deferredError = error
                    return
                }
                if hasUnresolvedForkBaseline {
                    if bufferedUnresolvedForkLines == nil {
                        bufferedUnresolvedForkLines = []
                    }
                    if archive != nil, codexUsageRowIndex > previousIndex {
                        bufferedLine.archiveRowIndex = previousIndex
                    }
                    bufferedUnresolvedForkLines?.append(bufferedLine)
                }
            }
        }

        var parsedBytes: Int64
        // A buffered fork replay already has its complete input. Its logical path may now be archived.
        let replayOnly = maxBytesToRead == 0 && startOffset > 0 && initialJSONLResumeState == nil
            && (initialBufferedSubagentLines != nil || initialBufferedUnresolvedForkLines != nil)
        let replay = replayOnly
            ? CostUsageJsonl.ScanProgress(committedOffset: startOffset, readOffset: startOffset, resumeState: nil)
            : nil
        var currentFileSize = replay?
            .readOffset ?? (archive == nil ? Self.codexFileMetadata(fileURL: fileURL).size : .max)
        var requestedTargetSize = max(startOffset, min(scanTargetSize ?? currentFileSize, currentFileSize))
        var effectiveTargetSize = requestedTargetSize
        let bytesToTarget = max(0, requestedTargetSize - startOffset)
        let boundedBytesToRead = maxBytesToRead.map { min(max(0, $0), bytesToTarget) } ?? bytesToTarget
        var physicalLineIndex = (initialBufferedSubagentLines?.last?.lineIndex ?? -1) + 1
        var jsonlResumeState = initialJSONLResumeState
        do {
            let scanProgress = try replay ?? CostUsageJsonl.scanBounded(
                fileURL: fileURL,
                offset: startOffset,
                maxLineBytes: maxLineBytes,
                prefixBytes: maxLineBytes,
                maxBytesToRead: boundedBytesToRead,
                resumeState: initialJSONLResumeState,
                archive: archive,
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
                            routeFastLine(
                                .turnContext(CodexTurnContextMetadata(
                                    timestamp: nil,
                                    model: truncatedTurnContext.model,
                                    cwd: nil,
                                    title: nil)),
                                lineIndex: lineIndex,
                                ordinal: nil,
                                endOffset: line.endOffset)
                        }
                        if pendingSubagentLines != nil {
                            let truncatedMetadata = Self.extractCodexTruncatedSessionMetadata(from: line.bytes)
                            if truncatedMetadata.isSessionMetadata {
                                routeFastLine(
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
                                line: line.bytes,
                                totals: bare.totals,
                                modelEvidence: bare.model,
                                timestamp: obj["timestamp"] as? String,
                                sourceEndOffset: line.endOffset)
                            {
                                var boundary = CodexBufferedFastLine(
                                    lineIndex: lineIndex,
                                    ordinal: nil,
                                    endOffset: line.endOffset,
                                    line: .mirrorBoundary)
                                if archive != nil, hasUnresolvedForkBaseline {
                                    boundary.archiveRowIndex = codexUsageRowIndex - 1
                                }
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
                            routeFastLine(
                                fastLine,
                                lineIndex: lineIndex,
                                ordinal: ordinal,
                                endOffset: line.endOffset)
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
                        routeFastLine(
                            parsedLine,
                            lineIndex: lineIndex,
                            ordinal: (object["ordinal"] as? NSNumber)?.intValue,
                            endOffset: line.endOffset)
                    }
                })
            parsedBytes = scanProgress.readOffset
            if archive?.finished == true {
                currentFileSize = parsedBytes
                requestedTargetSize = parsedBytes
                effectiveTargetSize = parsedBytes
            }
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
                    try enrichLeaf(metadata, restarting: false)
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
                        if let baseline = try forkBaseline(parentID: parentSessionID, cutoff: forkTimestamp ?? "") {
                            switch baseline {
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
                    accumulator = CodexSnapshotAccumulator()
                    // Keep totals-derived accounting after the boundary. Real flat-total rows
                    // repeat the previous token payload with a fresh outer timestamp; their
                    // non-zero `last` is replay evidence, not new usage (#2037).
                    accumulator.rawTotalsBaseline = ownedSuffix.rawTotalsBaseline
                    accumulator.tracker = CodexTotalsTracker(watermark: ownedSuffix.rawTotalsBaseline)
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
            if archive != nil { throw error }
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
                remainingInheritedTotals: remainingInheritedTotals,
                appendContext: .init(lastAcceptedTokenTimestamp: lastAcceptedTokenTimestamp))
        } else {
            nil
        }
        let divergent = accumulator.sawDivergentTotals
            && !Self.codexTotalsEqual(accumulator.rawTotalsBaseline, accumulator.countedTotals)
        return CodexParseResult(
            days: days,
            parsedBytes: parsedBytes,
            scanTargetSize: effectiveTargetSize,
            lastModel: currentModel,
            lastTotals: divergent ? nil : accumulator.countedTotals,
            lastCountedTotals: accumulator.countedTotals,
            lastRawTotalsBaseline: accumulator.rawTotalsBaseline,
            lastRawTotalsWatermark: accumulator.tracker.watermark,
            seenRawTotals: accumulator.tracker.seenRawTotals,
            hasDivergentTotals: divergent,
            hasInterleavedTotals: accumulator.tracker.sawInterleavedTotals,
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
        case waitForParent
        case deferred
    }

    static func hydrateCodexScanHistory(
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

    /// The retry pass runs only once. Visit waiting parents first even when the newest
    /// file is the deepest descendant and the root grows on every pass.
    private static func parentFirstRetries<Item>(
        _ waiting: [Item], cache: CostUsageCache, fileURL: (Item) -> URL) -> [Item]
    {
        guard waiting.count > 1 else { return waiting }
        var parents: [String: String] = [:]
        for item in waiting {
            guard let file = cache.files[fileURL(item).path], let id = file.sessionId else { continue }
            parents[id] = file.forkedFromId
        }
        let depths = waiting.map { item in
            var depth = 0
            var id = cache.files[fileURL(item).path]?.forkedFromId
            while let session = id, let parent = parents[session], depth < 64 {
                depth += 1
                id = parent
            }
            return depth
        }
        return waiting.indices.sorted { depths[$0] < depths[$1] }.map { waiting[$0] }
    }

    /// Only a reusable child can wait for a parent. A different rollout may now
    /// occupy the path and must be parsed before assigning it any dependency.
    private static func canReuseForkCheckpoint(
        _ child: CostUsageFileUsage, input: CodexFileScanInput, context: CodexFileScanContext) throws -> Bool
    {
        guard child.codexForkAccountingState != nil, child.hasCurrentCodexParser,
              !context.forceFullScan, let id = input.metadata.fileId, child.codexScanFileId == id,
              !context.sourceRowRecoveryPathKeys.contains(Self.codexPathKey(input.fileURL)),
              !Self.cachedCodexFileNeedsPriorityRescan(child, context: context) else { return false }
        if child.codexScanComplete == false {
            return Self.codexResumableScanTargetSize(metadata: input.metadata, cached: child) != nil
        }
        if Self.canExtendCodexFork(child), Self.isValidatedCodexFrozenTargetTail(
            metadata: input.metadata,
            cached: child)
        {
            return try Self.matchesCodexForkPrefix(
                child, fileURL: input.fileURL, checkCancellation: context.checkCancellation)
        }
        return child.size == input.metadata.size && child.mtimeUnixMs == input.metadata.mtimeUnixMs
            && (child.parsedBytes ?? child.size) == child.size && child.codexJSONLResumeState == nil
    }

    private static func prepareCodexScan(
        input: CodexFileScanInput,
        context: CodexFileScanContext,
        cache: inout CostUsageCache,
        state: inout CodexScanState,
        loadHistoryBeforeFreshness: Bool) throws -> CodexFileScanOutcome?
    {
        let history = context.resources.scanHistoryHydrator
        let lostCopy = if input.metadata.fileId != nil, input.cached?.codexForkAccountingState != nil,
                          let session = input.cached?.sessionId
        {
            !history.pruneDeletedForkCopies(
                of: session, excluding: input.metadata.path, cache: &cache, context: context).isEmpty
        } else {
            false
        }
        if !loadHistoryBeforeFreshness, !lostCopy,
           try Self.keepCachedCodexFileIfFresh(input: input, context: context, cache: &cache, state: &state)
        {
            return .processed
        }
        guard self.hydrateCodexScanHistory(for: input.fileURL, context: context, cache: &cache) else {
            state.deferredCachePaths.insert(input.metadata.path)
            return .deferred
        }
        if !lostCopy, let child = cache.files[input.metadata.path],
           try Self.canReuseForkCheckpoint(child, input: input, context: context)
        {
            switch try context.resources.inheritedResolver.refreshForkDependency(child) {
            case .useExistingChecks: break
            case .waitForParent: return .waitForParent
            case let .validated(key): cache.files[input.metadata.path]?.forkBaselineDependencyKey = key
            }
        }
        return nil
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
        if metadata.fileId == nil, fileURL.lastPathComponent.hasPrefix("rollout-") {
            // A queued plain path may disappear between enumeration and compression.
            return .processed
        }
        if context.sourceRowRecoveryPathKeys.contains(Self.codexPathKey(fileURL))
            || cache.files[metadata.path]?.codexPendingSourcePricing != nil
            || cache.files[metadata.path]?.hasCurrentCodexParser == false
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
            metadata: metadata, cache: &cache, context: context)
        {
            state.deferredCachePaths.insert(deferredAliasPath)
            return .deferred
        }

        if let outcome = try Self.prepareCodexScan(
            input: CodexFileScanInput(fileURL: fileURL, metadata: metadata, cached: cache.files[metadata.path]),
            context: context,
            cache: &cache,
            state: &state,
            loadHistoryBeforeFreshness: loadHistoryBeforeFreshness)
        {
            return outcome
        }
        let cached = cache.files[metadata.path]
        let input = CodexFileScanInput(fileURL: fileURL, metadata: metadata, cached: cached)
        if try Self.keepCachedCodexFileIfFresh(input: input, context: context, cache: &cache, state: &state) {
            return .processed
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

        let recovery = context.resources.scanHistoryHydrator.recoveryContext(
            for: input.cached?.sessionId, context: context, cache: cache)
        if try Self.appendCodexFileIncrementIfPossible(
            input: input,
            context: recovery,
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
            context: recovery,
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
        if cached.codexScanComplete == false,
           let targetSize = Self.codexResumableScanTargetSize(metadata: metadata, cached: cached),
           let parsedBytes = cached.parsedBytes
        {
            return max(0, targetSize - parsedBytes)
        }
        let startOffset = cached.parsedBytes ?? cached.size
        if Self.isValidatedCodexFrozenTargetTail(metadata: metadata, cached: cached),
           cached.forkedFromId == nil || Self.canExtendCodexFork(cached) || cached.codexBufferedSubagentLines?
               .isEmpty == false
        {
            return max(0, metadata.size - startOffset)
        }
        guard cached.codexScanComplete != false else { return max(0, metadata.size) }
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
        let eventWhitespaceMigrationPathKeys = Set(cache.files.compactMap { path, usage -> String? in
            // Retained history can outlive the rollout. It still needs migration if the source
            // comes back, but cannot make every warm refresh bypass the debounce while missing.
            guard !usage.hasCurrentCodexParser,
                  options.forceRescan || rootsChanged || FileManager.default.isReadableFile(atPath: path)
            else { return nil }
            return Self.codexPathKey(URL(fileURLWithPath: path))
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
        let comparePriorityTurns = shouldInspectPriorityTurns && !priorityValidationPending && hasPriorityMetadata
        let priorityTurnsChanged = comparePriorityTurns
            && Self.codexPriorityTurnKeysChanged(
                old: cache.codexPriorityTurnKeys,
                new: priorityTurnKeys,
                range: range)
        let changedPriorityTurnIDs = comparePriorityTurns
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
        let shouldRefresh = shouldInspectPriorityTurns || pricingKeyChanged
            || !eventWhitespaceMigrationPathKeys.isEmpty || !sourceRowRecoveryPathKeys.isEmpty

        return CodexRefreshPlan(
            roots: roots,
            rootsFingerprint: rootsFingerprint,
            rootsChanged: rootsChanged,
            windowExpanded: windowExpanded,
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
            needsTurnIDCacheMigration: needsTurnIDCacheMigration,
            changedPriorityTurnIDs: changedPriorityTurnIDs,
            requiresAllFilesForCacheWideMigration: requiresAllFilesForCacheWideMigration,
            cacheWideMigrationPendingPathKeys: cacheWideMigrationPendingPathKeys,
            sourceRowRecoveryPathKeys: sourceRowRecoveryPathKeys,
            preserveUnavailableHistoryDuringRecovery: preserveUnavailableHistoryDuringRecovery,
            requiresCacheWideFileReprocessing: requiresCacheWideFileReprocessing,
            shouldRefresh: shouldRefresh)
    }

    /// A duplicate prefix says nothing about the unparsed suffix. The logical
    /// scan target can also end before physical EOF when the file has grown.
    static func canRetireCodexCopy(_ usage: CostUsageFileUsage) -> Bool {
        usage.codexScanComplete == true && (usage.parsedBytes ?? usage.size) >= usage.size
            && usage.codexJSONLResumeState == nil && !usage.hasBufferedCodexForkRetryLines
    }

    /// A final slice of padding can leave nil or empty rows if a previous
    /// pass already assigned the entire prefix to a sibling. Preserve genuine
    /// empty fragments, archives and any progress that can still be resumed.
    static func isCompletedRowlessForkCopy(_ usage: CostUsageFileUsage) -> Bool {
        usage.codexArchived != true && self.canRetireCodexCopy(usage)
            && usage.codexForkAccountingState != nil
            && (usage.codexNextUsageRowIndex ?? 0) > 0 && usage.days.isEmpty
            && self.retainedCodexRowCount(usage) == 0
    }

    private static func retainedCodexRowCount(_ usage: CostUsageFileUsage) -> Int {
        switch usage.codexRequests {
        case let .loaded(rows): rows.count
        case let .stored(_, count): count
        case nil: 0
        }
    }

    final class CodexScanHistoryHydrator {
        private let store: CostUsageStore
        let cacheRoot: URL?
        private let receipt: CostUsageStore.CodexBaselineReceipt
        private(set) var unloadedTokenPaths: Set<String>
        private var pathsByKey: [String: Set<String>] = [:]
        private var pathsBySessionID: [String: Set<String>] = [:]
        private var displacedCopies: [String: String] = [:]
        private var recoverySessions: Set<String> = []
        private(set) var needsArchiveReplay = false
        private(set) var awaitingRolloutMovePaths: Set<String> = []
        private var indexedForkOwners: [String: String] = [:]
        private var keyByPath: [String: String] = [:]
        private var sessionIDByPath: [String: String] = [:]

        init(load: CostUsageStoreLoad, cacheRoot: URL? = nil) {
            self.cacheRoot = cacheRoot
            self.store = load.store
            self.receipt = load.receipt
            self.unloadedTokenPaths = load.unloadedTokenSnapshotPaths
            for (path, usage) in load.cache.files {
                // A displaced copy can reopen mid-file or at EOF with a buffered fork. The old
                // owner may already be gone. Keep the retained days through replay and deduplication.
                if usage.codexArchived != true, usage.forkedFromId != nil,
                   usage.codexScanComplete == false || usage.hasBufferedCodexForkRetryLines,
                   let session = usage.sessionId
                {
                    self.recoverySessions.insert(session)
                }
                if usage.codexForkAccountingState != nil, !usage.days.isEmpty,
                   CostUsageScanner.canRetireCodexCopy(usage)
                {
                    self.indexedForkOwners[path] = usage.sessionId
                }
                self.update(path: path, usage: usage)
            }
        }

        func isIndexedForkOwner(path: String, session: String?) -> Bool {
            guard let session else { return false }
            return self.indexedForkOwners[path] == session
        }

        /// A removed owner may already have seeded this pass's request keys.
        func shouldReconcileForkRows(path: String, session: String?) -> Bool {
            guard let session else { return false }
            return self.isIndexedForkOwner(path: path, session: session) || self.displacedCopies[path] == session
        }

        func update(path: String, usage: CostUsageFileUsage?) {
            self.removeIndex(path: path)
            guard let usage else {
                self.unloadedTokenPaths.remove(path)
                return
            }
            let key = CostUsageScanner.codexPathKey(URL(fileURLWithPath: path, isDirectory: false))
            self.keyByPath[path] = key
            self.pathsByKey[key, default: []].insert(path)
            if let sessionID = usage.sessionId, !sessionID.isEmpty {
                self.sessionIDByPath[path] = sessionID
                self.pathsBySessionID[sessionID, default: []].insert(path)
            }
        }

        /// Archived rollouts skip scanCodexFile. Seed only this session's keys before accepting
        /// newly parsed requests, leaving the active file's partial-scan checkpoints intact.
        func rememberCopies(
            for sessionID: String?,
            cache: inout CostUsageCache,
            state: inout CodexScanState,
            includePlain: Bool = false) throws
        {
            guard let sessionID, let paths = self.pathsBySessionID[sessionID] else { return }
            try self.loadRows(paths, cache: &cache)
            for path in paths {
                guard let usage = cache.files[path],
                      includePlain || usage.codexArchived == true || state.deferredRowPaths.remove(path) != nil,
                      let rows = usage.codexRequests?.requiredRows else { continue }
                CostUsageScanner.rememberCodexRows(rows, sessionId: sessionID, fileIdentity: path, state: &state)
            }
        }

        /// A rewrite can preserve both the inode and the byte count. Compare ownership
        /// against the parsed prefix before deduplication can filter out sibling requests.
        func lostForkRows(
            _ cached: CostUsageFileUsage,
            session: String,
            path: String,
            parsed: [CodexUsageRow],
            range: CostUsageDayRange) -> Bool
        {
            guard let copies = self.pathsBySessionID[session], copies.count > 1 else { return false }
            guard let rows = cached.codexRequests?.requiredRows else { return true }
            var seen = CodexScanState()
            CostUsageScanner.rememberCodexRows(parsed, sessionId: session, fileIdentity: path, state: &seen)
            let missing = CostUsageScanner.uniqueCodexRows(
                rows: rows.filter { range.scans($0.day) }, sessionId: session, fileIdentity: path, state: &seen)
            return !missing.isEmpty
        }

        /// When an owner disappears or changes session, surviving copies
        /// may have ceded their entire prefix to it in a prior pass.
        func invalidateForkCopies(of session: String, replacing path: String? = nil, cache: inout CostUsageCache) {
            guard let copies = self.pathsBySessionID[session] else { return }
            for copy in copies where copy != path {
                guard let usage = cache.files[copy], usage.codexForkAccountingState != nil else { continue }
                if usage.codexArchived == true || !FileManager.default.fileExists(atPath: copy) {
                    // The archive can own a unique tail but still lack its shared prefix.
                    // Keep that tail until the archive reader publishes the verified frame.
                    if CostUsageScanner.isArchivedCodexRollout(copy),
                       CostUsageScanner.canRetireCodexCopy(usage),
                       (usage.codexNextUsageRowIndex ?? 0) > CostUsageScanner.retainedCodexRowCount(usage)
                    {
                        cache.files[copy]?.codexArchived = true
                        cache.files[copy]?.codexScanComplete = false
                        self.needsArchiveReplay = true
                    }
                    continue
                }
                cache.files[copy]?.forkBaselineDependencyKey = nil
                cache.files[copy]?.codexScanComplete = false
                self.displacedCopies[copy] = session
                self.recoverySessions.insert(session)
            }
        }

        /// Removing an owner also removes its earlier days. Recover and deduplicate
        /// those requests over the retained window, even for a narrower report.
        func recoveryContext(
            for session: String?,
            context: CodexFileScanContext,
            cache: CostUsageCache) -> CodexFileScanContext
        {
            guard let session, self.recoverySessions.contains(session),
                  let since = cache.scanSinceKey, let until = cache.scanUntilKey else { return context }
            var result = context
            result.range = context.range.retainingScanWindow(since: since, until: until)
            return result
        }

        func pendingForkCopies(in cache: CostUsageCache) -> [URL] {
            self.displacedCopies.keys.sorted().compactMap { path in
                guard let usage = cache.files[path], usage.codexScanComplete == false,
                      usage.codexArchived != true, self.displacedCopies[path] == usage.sessionId,
                      usage.forkBaselineDependencyKey == nil else { return nil }
                return URL(fileURLWithPath: path)
            }
        }

        /// During paged discovery a deleted owner can outlive many passes. Remove it once,
        /// invalidating all surviving copies together so they can recover any filtered prefix.
        func pruneDeletedForkCopies(
            of session: String,
            excluding livePath: String? = nil,
            cache: inout CostUsageCache,
            context: CodexFileScanContext) -> Set<String>
        {
            guard !context.preserveUnavailableHistory,
                  let copies = self.pathsBySessionID[session], copies.count > 1 else { return [] }
            let deleted = copies.filter { path in
                guard path != livePath, let file = cache.files[path], file.hasCurrentCodexParser,
                      file.codexArchived != true else { return false }
                // Match ordinary missing-file cleanup. An unfinished, rowless checkpoint
                // has no history to protect and cannot make progress after deletion.
                let emptyCheckpoint = file.days.isEmpty && file.codexForkAccountingState != nil
                    && file.codexScanComplete == false
                guard emptyCheckpoint || file.touchesCodexScanWindow(
                    sinceKey: context.range.scanSinceKey,
                    untilKey: context.range.scanUntilKey,
                    calendar: context.range.calendar) else { return false }
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: path)
                    return false
                } catch {
                    // Leave the one-pass handoff for a listed rollout to ordinary cleanup.
                    if context.listedRolloutPaths.contains(CostUsageScanner.codexPathKey(standardizedPath: path)),
                       CostUsageScanner.canAwaitRolloutMove(path, usage: file)
                    {
                        self.awaitingRolloutMovePaths.insert(path)
                        return false
                    }
                    return (error as? CocoaError)?.code == .fileReadNoSuchFile
                        && !CostUsageScanner.isArchivedCodexRollout(path)
                }
            }
            guard !deleted.isEmpty else { return [] }
            let lostOwner = deleted.contains { cache.files[$0]?.days.isEmpty == false }
            for path in deleted {
                CostUsageScanner.dropCachedCodexFile(path: path, cached: cache.files[path], cache: &cache)
                self.removeHistory(path: path)
                context.resources.cachePathAliasIndex.remove(path: path)
                context.resources.inheritedResolver.updateCachedUsage(fileURL: URL(fileURLWithPath: path), usage: nil)
            }
            if lostOwner { self.invalidateForkCopies(of: session, cache: &cache) }
            return deleted
        }

        /// Copies can finish in different passes or be replayed in separate batches.
        /// Include siblings outside this pass when a resolved fork makes progress.
        func reconcileForkCopies(
            _ paths: Set<String>, cache: inout CostUsageCache, context: CodexFileScanContext) throws -> Set<String>
        {
            var checked: Set<String> = []
            var removed: Set<String> = []
            for path in paths {
                guard let file = cache.files[path], file.codexForkAccountingState != nil,
                      let session = file.sessionId, checked.insert(session).inserted,
                      let siblings = self.pathsBySessionID[session], siblings.count > 1 else { continue }
                // Even an attempted path can disappear before this batch finishes.
                // Keep any displaced prefix on the queue until it has been replayed.
                let deleted = self.pruneDeletedForkCopies(of: session, cache: &cache, context: context)
                removed.formUnion(deleted)
                let copies = siblings.subtracting(deleted)
                guard copies.count > 1 else { continue }
                try self.loadRows(copies, cache: &cache)
                let recovery = self.recoveryContext(for: session, context: context, cache: cache)
                // Ordinals also advance outside the scan window. Without a contributing
                // sibling, rowless files have no duplicate owner and keep their checkpoints.
                guard copies.contains(where: { cache.files[$0]?.days.isEmpty == false }) else { continue }
                // A previously indexed plain rollout can already have moved to .zst.
                // Resolve ownership once, before cleanup records the archive handoff.
                let archived = copies.filter {
                    cache.files[$0]?.codexArchived == true || CostUsageScanner.isArchivedCodexRollout($0)
                }
                var seen = CodexScanState()
                // An indexed owner can move to .zst even after this pass. Keep its
                // requests there, then prefer the longest prefix among new copies.
                for copy in copies.sorted(by: { lhs, rhs in
                    let retained = cache.files[lhs]?.isRetainedCodexHistory == true
                    if retained != (cache.files[rhs]?.isRetainedCodexHistory == true) { return retained }
                    let fixed = cache.files[lhs]?.codexArchived == true
                    if fixed != (cache.files[rhs]?.codexArchived == true) { return fixed }
                    if archived.contains(lhs) != archived.contains(rhs) { return archived.contains(lhs) }
                    let owner = self.isIndexedForkOwner(path: lhs, session: session)
                    if owner != self.isIndexedForkOwner(path: rhs, session: session) { return owner }
                    let left = cache.files[lhs]?.parsedBytes ?? 0
                    let right = cache.files[rhs]?.parsedBytes ?? 0
                    return left == right ? lhs < rhs : left > right
                }) {
                    guard let usage = cache.files[copy], usage.hasCurrentCodexParser else { continue }
                    let rows = usage.codexRequests?.requiredRows ?? []
                    let unique = CostUsageScanner.uniqueCodexRows(
                        rows: rows, sessionId: session, fileIdentity: copy, within: recovery.range, state: &seen)
                    // Two plain copies may both compress during this pass. Their
                    // overlapping rows still need a single owner.
                    guard usage.codexArchived != true else { continue }
                    guard unique.count < rows.count || CostUsageScanner.isCompletedRowlessForkCopy(usage)
                    else { continue }
                    let filtered = CostUsageScanner.codexFileUsageByFilteringRows(
                        usage,
                        rows: unique,
                        context: recovery)
                    if unique.isEmpty, filtered.days.isEmpty, CostUsageScanner.canRetireCodexCopy(usage) {
                        // An empty, complete cache would hide this copy if its sibling disappeared.
                        CostUsageScanner.dropCachedCodexFile(path: copy, cached: usage, cache: &cache)
                        self.removeHistory(path: copy)
                        removed.insert(copy)
                    } else {
                        CostUsageScanner.applyFileDays(cache: &cache, fileDays: usage.days, sign: -1)
                        cache.files[copy] = filtered
                        CostUsageScanner.applyFileDays(cache: &cache, fileDays: filtered.days, sign: 1)
                    }
                }
            }
            return removed
        }

        func loadRows(_ paths: Set<String>, cache: inout CostUsageCache) throws {
            let stored = paths.filter { cache.files[$0]?.storedAggregates != nil }
            guard !stored.isEmpty else { return }
            guard let rows = self.store.syncLoadCodexRows(paths: stored, receipt: self.receipt)
            else { throw CostUsageStore.StoreError.invalidData }
            for (path, requests) in rows {
                cache.files[path]?.loadRequests(requests)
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
            files.allSatisfy { cache.files[$0.path]?.storedAggregates == nil }
                && self.tokenHistoryPaths(for: files, cache: cache).isDisjoint(with: self.unloadedTokenPaths)
                && self.storedLedgerPaths(for: files, cache: cache).isEmpty
        }

        /// The request ledgers of `files`, or nil if the store has changed since it was loaded.
        func requestLedgers(of files: [String: CostUsageFileUsage]) -> [String: CodexRequestLedgerState]? {
            let stored = Set(files.lazy.filter { $0.value.codexRequestLedger == .stored }.map(\.key))
            guard !stored.isEmpty else { return files.compactMapValues(\.codexRequestLedgerState) }
            return self.store.syncLoadCodexRequestLedgers(paths: stored, receipt: self.receipt)?
                .merging(files.compactMapValues(\.codexRequestLedgerState)) { _, loaded in loaded }
        }

        private func hydrateLedgers(for files: [URL], cache: inout CostUsageCache) -> Set<String> {
            let paths = self.storedLedgerPaths(for: files, cache: cache)
            guard !paths.isEmpty,
                  let ledgers = self.store.syncLoadCodexRequestLedgers(paths: paths, receipt: self.receipt)
            else { return [] }
            for path in paths {
                if let ledger = ledgers[path] {
                    cache.files[path]?.codexRequestLedger = .loaded(ledger)
                } else {
                    // Without its ledger a grown file could count a request twice, so read it from the start.
                    cache.files[path]?.codexRequestLedger = nil
                    cache.files[path]?.codexNextUsageRowIndex = nil
                }
            }
            return paths
        }

        private func storedLedgerPaths(for files: [URL], cache: CostUsageCache) -> Set<String> {
            Set(files.flatMap { self.pathsByKey[CostUsageScanner.codexPathKey($0)] ?? [] }
                .filter { cache.files[$0]?.codexRequestLedger == .stored })
        }

        @discardableResult
        func hydrate(for files: [URL], cache: inout CostUsageCache) -> Set<String> {
            do { try self.loadRows(Set(files.map(\.path)), cache: &cache) } catch { return [] }
            let ledgerPaths = self.hydrateLedgers(for: files, cache: &cache)
            guard !self.unloadedTokenPaths.isEmpty else { return ledgerPaths }
            let paths = self.tokenHistoryPaths(for: files, cache: cache).intersection(self.unloadedTokenPaths)
            guard !paths.isEmpty,
                  let snapshotsByPath = self.store.syncLoadCodexTokenSnapshotsIfAvailable(
                      paths: paths,
                      receipt: self.receipt)
            else { return ledgerPaths }
            for path in paths {
                guard var usage = cache.files[path], let snapshots = snapshotsByPath[path] else { continue }
                usage.codexTokenSnapshots = snapshots
                usage.codexTokenCheckpoints = CostUsageScanner.codexTokenCheckpoints(for: snapshots)
                cache.files[path] = usage
                self.unloadedTokenPaths.remove(path)
            }
            return paths.union(ledgerPaths)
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

    private static func hasRunnableCodexScanWork(cache: CostUsageCache) -> Bool {
        cache.files.contains { path, usage in
            usage.hasPendingCodexScanWork
                && (usage.hasCurrentCodexParser || FileManager.default.isReadableFile(atPath: path))
        }
    }

    /// Keep the same daily, hourly and quota evidence together. A partial reparse can temporarily
    /// lose earlier rows, so never advance one day's subtotal at another day's expense.
    private static func advancingCodexReport(
        _ previous: CostUsageCodexPreviousReport,
        cache: CostUsageCache,
        range: CostUsageDayRange,
        plan: CodexRefreshPlan,
        history: CodexScanHistoryHydrator) throws -> CostUsageCodexPreviousReport
    {
        let tokens = Dictionary(previous.data.map { ($0.date, $0.totalTokens ?? 0) }, uniquingKeysWith: max)
        // Skip row pricing on historical passes that did not add any visible usage.
        var changes = cache
        changes.days = cache.days.filter { day, models in
            guard range.contains(day) else { return false }
            let counts = models.compactMap { model, packed in
                OpenCodexRouteDispatcher.countsTowardCodexSubscription(modelName: model)
                    ? CheckedSum.integers([packed[safe: 0] ?? 0, packed[safe: 2] ?? 0]) : nil
            }
            return (CheckedSum.integers(counts) ?? 0) > tokens[day, default: 0]
        }
        guard !changes.days.isEmpty else { return previous }
        changes.files = cache.files.filter { _, usage in
            usage.days.keys.contains { changes.days[$0] != nil }
        }
        try history.loadRows(Set(changes.files.keys), cache: &changes)
        let report = Self.buildCodexReportFromCache(
            cache: changes,
            range: range,
            modelsDevCatalog: plan.modelsDevCatalog,
            modelsDevCacheRoot: history.cacheRoot,
            priorityTurns: plan.priorityTurns)
        return previous.advancing(with: report, range: range, updatedAt: cache.lastScanUnixMs)
    }

    private static func codexPreviousReportCandidate(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        plan: CodexRefreshPlan,
        history: CodexScanHistoryHydrator) -> (() throws -> CostUsageCodexPreviousReport?)?
    {
        let currentScanIsPending = cache.codexScanCatchUpPending == true
            || Self.hasRunnableCodexScanWork(cache: cache)
        if currentScanIsPending,
           let previous = self.codexPreviousReport(
               cache: cache,
               range: range,
               rootsFingerprint: plan.rootsFingerprint)
        {
            return { previous }
        }

        // Freeze coverage and pricing before the scan. Only materialize the old window if a bounded
        // pass needs it, including a settled missing-parent lower bound.
        guard !currentScanIsPending,
              CostUsageStoreReadView(cache: cache, purpose: .report).historyCoverage(
                  range: range, rootsFingerprint: plan.rootsFingerprint) != .unavailable
        else { return nil }

        let priorityTurns = plan.priorityTurns
        let customPricing = CostUsagePricing.customPricingOverlay()
        return {
            var cache = cache
            try history.loadRows(Set(cache.files.keys), cache: &cache)
            let report = self.buildCodexReportFromCache(
                cache: cache,
                range: range,
                modelsDevCatalog: plan.modelsDevCatalog,
                modelsDevCacheRoot: history.cacheRoot,
                priorityTurns: priorityTurns,
                customPricing: customPricing)
            return CostUsageCodexPreviousReport(
                report: report,
                cache: cache,
                reportSinceKey: range.sinceKey,
                reportUntilKey: range.untilKey,
                calendar: range.calendar)
        }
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

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func refreshCodexHistory(
        range: CostUsageDayRange,
        now: Date,
        options: Options,
        unsaved: inout CostUsageCache?,
        checkCancellation: CancellationCheck?) throws -> Bool
    {
        let loadedCache = CostUsageStoreAccess.load(
            cacheRoot: options.cacheRoot,
            home: CodexHomeCostStoreScope.key(options: options),
            calendar: range.calendar)
        defer { loadedCache.release() }
        var cache = loadedCache.cache
        let history = CodexScanHistoryHydrator(load: loadedCache, cacheRoot: options.cacheRoot)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        // Timed warm refreshes can become catch-up work too. Keep their actual discovery range
        // compatible with retained coverage, so a wider caller can resume instead of reseeding it.
        let roots = Self.codexSessionsRoots(options: options)
        let rootsFingerprint = Self.codexRootsFingerprint(roots)
        if cache.roots != rootsFingerprint {
            let unchangedRoots = rootsFingerprint.keys.filter { cache.roots?[$0] != nil }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
            for (path, usage) in cache.files where usage.codexArchived != true || usage.isRetainedCodexHistory {
                let fileURL = URL(fileURLWithPath: path)
                if usage.isRetainedCodexHistory {
                    if Self.isWithinCodexRoots(fileURL: fileURL, roots: roots) { continue }
                    Self.dropCachedCodexFile(path: path, cached: usage, cache: &cache)
                    history.removeHistory(path: path)
                    continue
                }
                if Self.isWithinCodexRoots(fileURL: fileURL, roots: unchangedRoots),
                   Self.codexPathKey(fileURL) == Self.codexSessionPath(fileURL)
                   || (usage.codexScanFileId != nil
                       && usage.codexScanFileId == Self.codexFileMetadata(fileURL: fileURL).fileId)
                { continue }
                Self.dropCachedCodexFile(path: path, cached: usage, cache: &cache)
                history.removeHistory(path: path)
            }
        }
        let hasTimeLimit = options.codexScanBudgetForTesting?.hasTimeLimit
            ?? ((options.maxCodexScanDurationPerRefresh ?? 0) > 0)
        let preserveRootCoverage = cache.roots != rootsFingerprint
            && rootsFingerprint.keys.contains { cache.roots?[$0] != nil }
        // Keep the full window until legacy and partially parsed files finish, even after their marker changes.
        let unfinishedScanStart = cache.roots == rootsFingerprint
            && cache.files.contains { path, usage in
                (!usage.hasCurrentCodexParser || usage.codexScanComplete == false)
                    && (usage.hasCurrentCodexParser || FileManager.default.isReadableFile(atPath: path))
            }
            ? cache.scanSinceKey : nil
        var retainedScanStart: String? = if let pending = cache.codexActiveLookbackState,
                                            pending.rootPaths == roots.map(Self.codexResolvedPath).sorted()
        {
            pending.scanSinceKey
        } else if (hasTimeLimit && cache.roots == rootsFingerprint) || preserveRootCoverage {
            cache.scanSinceKey
        } else {
            nil
        }
        if let unfinishedScanStart {
            retainedScanStart = [retainedScanStart, unfinishedScanStart].compactMap(\.self).min()
        }
        let scanRange: CostUsageDayRange = if !options.forceRescan,
                                              cache.timeZoneIdentifier == range.calendar.timeZone.identifier,
                                              cache.scanUntilKey == range.scanUntilKey || unfinishedScanStart != nil
                                              || preserveRootCoverage || cache.codexActiveLookbackState != nil,
                                              let retainedScanStart
        {
            range.retainingScanWindow(
                since: retainedScanStart,
                until: cache.scanUntilKey ?? range.scanUntilKey)
        } else {
            range
        }
        let unloadedReads = CostUsageUnloadedRequests.current.count
        // Pricing and source recovery normally need only the saved day/model sums. A mismatch
        // (including a pruned group) needs exact rows before choosing which sources to replay.
        let inspect = Set(cache.files.compactMap { path, usage -> String? in
            guard case let .stored(groups, count) = usage.codexRequests else { return nil }
            return usage.codexCostCacheComplete != true || !usage.hasCurrentCodexParser
                || usage.codexNextUsageRowIndex == nil
                || CheckedSum.integers(groups.lazy.map { Int($0.requestCount) }) != count
                || groups.contains(where: \.needsRowInspection) ? path : nil
        })
        #if DEBUG
        let loadsAllRows = unloadedReads > 0 || CostUsageStoreTestHooks.current.loadAllCodexRows
        #else
        let loadsAllRows = unloadedReads > 0
        #endif
        if loadsAllRows { try history.loadRows(Set(cache.files.keys), cache: &cache) }
        try history.loadRows(inspect.union(loadedCache.rowMigrationPaths), cache: &cache)
        let plan = Self.makeCodexRefreshPlan(cache: cache, range: scanRange, now: now, nowMs: nowMs, options: options)
        // Which sessions hold a turn that changed its tier is only known from their requests.
        if options.forceRescan || plan.windowExpanded || plan.rootsChanged
            || plan.requiresAllFilesForCacheWideMigration || !plan.changedPriorityTurnIDs.isEmpty
        {
            try history.loadRows(Set(cache.files.keys), cache: &cache)
        }
        // A transient trace-database failure must not make this refresh look complete. Keep the
        // last published cache (including its freshness timestamp and durable priority cursor)
        // untouched so the next refresh retries validation against the same baseline.
        if plan.priorityValidationPending {
            return cache.roots == plan.rootsFingerprint
                && cache.timeZoneIdentifier == range.calendar.timeZone.identifier
        }

        if plan.shouldRefresh {
            let previousReport = Self.codexPreviousReportCandidate(
                cache: cache, range: range, plan: plan, history: history)
            let requestedRange = range
            let range = scanRange
            let archives = CodexArchives(roots: plan.roots, options: options, range: range)
            try checkCancellation?()
            if options.forceRescan {
                let archived = cache.files.filter { $0.value.codexArchived == true && !$0.value.isRetainedCodexHistory }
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
                options.codexScanWorkRecorderForTesting?.record(\.codexListingMetadataReads)
                let metadata = Self.codexFileMetadata(fileURL: url)
                listingMetadataByPath[path] = metadata
                return metadata
            }
            func ordered(_ urls: [URL]) -> [URL] {
                options.preferNewestCodexSessionsFirst
                    ? Self.sortedCodexSessionFilesNewestFirst(urls, metadata: listingMetadata) : urls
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
                    || Self.hasRunnableCodexScanWork(cache: cache)
                    || cache.codexActiveLookbackState != nil
                    || plan.requiresCacheWideFileReprocessing)
            let catchingUp = shouldBoundCatchUp && cache.codexScanCatchUpPending == true && !isExactInventoryProofPass
            let refreshLiveDays = catchingUp && (cache.codexPreviousReport != nil ||
                !activeLookbackState.pendingFilePaths.isEmpty ||
                activeLookbackState.currentWindowNextDayKeyByRoot?.values.contains { $0 < range.untilKey } == true)
            // Keep byte-only refreshes paged too while a backlog exceeds one pass. Leave the
            // exhaustive final inventory check in charge of confirming coverage.
            let largeBacklog = refreshLiveDays &&
                activeLookbackState.pendingFilePaths.count > Self.codexCatchUpScanCandidateLimit
            let shouldPageDiscovery = largeBacklog ||
                (scanBudget.hasTimeLimit && shouldBoundCatchUp && !isExactInventoryProofPass)
            let fullByteDiscovery = shouldBoundCatchUp && !scanBudget.hasTimeLimit && !largeBacklog
            if fullByteDiscovery || (shouldBoundCatchUp && activeLookbackStateWasReset) {
                Self.appendCodexActiveLookbackPaths(
                    cache.files.keys.sorted().filter {
                        cache.files[$0]?.hasPendingCodexScanWork == true
                            && (cache.files[$0]?.hasCurrentCodexParser == true
                                || FileManager.default.isReadableFile(atPath: $0))
                    }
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
            var pagedListedPaths: Set<String> = []
            let discovery = CodexPageDiscovery(
                range: range,
                preferNewest: options.preferNewestCodexSessionsFirst,
                excludedPendingPathKeys: discoveryExcludedPathKeys,
                workRecorder: options.codexScanWorkRecorderForTesting,
                listingMetadata: listingMetadata,
                noteListed: { urls in
                    pagedListedPaths
                        .formUnion(urls.map { Self.codexPathKey(standardizedPath: Self.codexSessionPath($0)) })
                })
            var remainingDiscoveryVisits = Self.codexCatchUpScanCandidateLimit
            for root in plan.roots {
                if shouldPageDiscovery {
                    Self.advanceCodexCurrentWindow(
                        root: root,
                        discovery: discovery,
                        remainingDiscoveryVisits: &remainingDiscoveryVisits,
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
                            discovery: discovery,
                            modifiedSince: coldCacheLookbackStart,
                            remainingDiscoveryVisits: &remainingDiscoveryVisits,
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

            // Discovery skips known migration paths, including growing sessions already drained
            // from the queue. Rotate metadata probes through the visible window on timed passes.
            var liveBoundaries: [Int] = []
            if catchingUp {
                let stopDiscovery = scanBudget.liveDiscoveryLimit()
                let directories = refreshLiveDays ? try Self.refreshCodexLiveDays(
                    state: &activeLookbackState,
                    cache: cache,
                    discovery: discovery,
                    listed: shouldPageDiscovery ? nil : files,
                    shouldStop: {
                        try checkCancellation?()
                        return stopDiscovery()
                    }) : [:]
                let candidates = cache.files.compactMap { path, usage -> String? in
                    guard usage.codexArchived != true, !usage.hasPendingCodexForkRetry,
                          usage.codexScanComplete == true || cache.codexPreviousReport != nil,
                          usage.days.keys.contains(where: {
                              range.contains($0) || $0 == cache.codexPreviousReport?.scanUntilKey
                          }) || (usage.days.isEmpty && Self.codexLiveAge(path, directories: directories) != nil)
                    else { return nil }
                    return path
                }.sorted(by: >)
                let offset = activeLookbackState.nextLiveFileIndex ?? 0
                let start = candidates.indices.contains(offset) ? offset : 0
                let limit = Self.codexCatchUpScanCandidateLimit
                var live: [String] = []
                let stopProbing = scanBudget.liveDiscoveryLimit()
                for index in candidates.indices.dropFirst(start).prefix(limit) {
                    try checkCancellation?()
                    if stopProbing() { break }
                    activeLookbackState.nextLiveFileIndex = index + 1
                    let path = candidates[index]
                    guard let usage = cache.files[path] else { continue }
                    let url = URL(fileURLWithPath: path, isDirectory: false)
                    guard discovery.hasTail(url, usage: usage),
                          Self.isWithinCodexRoots(fileURL: url, roots: plan.roots) else { continue }
                    live.append(Self.codexSessionPath(url))
                    if live.count == limit / 2 { break }
                }
                if activeLookbackState.nextLiveFileIndex == candidates.count {
                    activeLookbackState.nextLiveFileIndex = nil
                }
                liveBoundaries = Self.promoteCodexLiveFiles(
                    live, directories: directories, state: &activeLookbackState)
            }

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
            func needsScan(_ fileURL: URL) -> Bool {
                guard let usage = cache.files[fileURL.path], usage.codexScanComplete == true,
                      !usage.hasPendingCodexForkRetry else { return true }
                let metadata = listingMetadata(fileURL)
                return Self.codexLogicalTargetHasUnconsumedTail(metadata: metadata, cached: usage)
                    || usage.size != metadata.size || usage.mtimeUnixMs != metadata.mtimeUnixMs
                    || usage.codexScanFileId != metadata.fileId
            }
            if fullByteDiscovery {
                // Full byte-only discovery also sees appends to known completed files and
                // files that were discovered but never admitted on an earlier pass.
                Self.appendCodexActiveLookbackPaths(
                    ordered(files.filter(needsScan)), state: &activeLookbackState)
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
            if shouldBoundCatchUp {
                if let migrationSeedPathKeys {
                    Self.reseedCodexActiveLookbackPathKeys(migrationSeedPathKeys, state: &activeLookbackState)
                } else if shouldSeedBoundedQueue {
                    Self.appendCodexActiveLookbackPaths(
                        ordered(files), normalizeExisting: true, state: &activeLookbackState)
                } else if let previousDiscovery = cache.codexSessionDiscovery {
                    let previousPaths = Set(previousDiscovery.fileStamps.keys.map {
                        Self.codexSessionPath(URL(fileURLWithPath: $0, isDirectory: false))
                    })
                    // A session without an ID, such as an empty file, is never part of the discovery. Queueing it
                    // again after its scan would keep the history unfinished forever.
                    let newFiles = discoveredFiles.filter {
                        !previousPaths.contains(Self.codexSessionPath($0)) && needsScan($0)
                    }
                    Self.appendCodexActiveLookbackPaths(ordered(newFiles), state: &activeLookbackState)
                }
            }
            let canExtendSelectedPrefix = shouldSeedBoundedQueue
                || (!isExactInventoryProofPass && !hasUnmaterializedPendingPaths)
            let boundedQueuePathCount = canExtendSelectedPrefix
                ? min(Self.codexCatchUpScanCandidateLimit, activeLookbackState.pendingFilePaths.count)
                : materializedPendingPathCount
            let filesScheduledForRefresh: [URL] = if shouldBoundCatchUp {
                activeLookbackState.pendingFilePaths.prefix(boundedQueuePathCount).map {
                    options.codexScanWorkRecorderForTesting?.record(\.codexCandidateSelectionVisits)
                    let pending = URL(fileURLWithPath: $0)
                    return fileURLsByPathKey[Self.codexPathKey(pending)] ?? pending
                }
            } else {
                ordered(files)
            }
            let hasExhaustedVisitBudget = shouldBoundCatchUp
                && activeLookbackState.pendingFilePaths.count > filesScheduledForRefresh.count
            let completionStatesBeforeScan = Self.codexCompletionStates(
                paths: filesScheduledForRefresh.prefix(Self.codexCatchUpScanCandidateLimit).map(\.path),
                cache: cache,
                includePreviouslyCompletedSnapshots: true)
            let fileIndex = CodexSessionFileIndex(
                files: files,
                roots: plan.roots,
                cachedSessionFiles: shouldPageDiscovery ? [:] : Self.cachedCodexSessionIndex(
                    cache: cache,
                    roots: plan.roots,
                    knownExistingPaths: filePathsInScan),
                cachedDiscovery: plan.rootsChanged ? nil : cache.codexSessionDiscovery,
                scanBudget: scanBudget,
                headParseObserver: self.codexSessionHeadParseObserverStore?.observer,
                checkCancellation: checkCancellation)
            var archiveRoots = CodexSessionFolders(roots: plan.roots)
            var displacedArchives: [String] = []
            for (path, usage) in cache.files where usage.codexArchived == true && !usage.isRetainedCodexHistory {
                guard let id = usage.sessionId, archiveRoots.contain(session: path) else { continue }
                fileIndex.rememberArchive(path: path, sessionId: id)
                if (usage.codexForkAccountingState != nil && usage.codexScanComplete == false)
                    || (usage.forkedFromId != nil && usage.hasBufferedCodexForkRetryLines)
                {
                    displacedArchives.append(path)
                }
            }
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
                priorityTurns: plan.priorityTurns)
            let scanContext = CodexFileScanContext(
                requestedRange: requestedRange,
                range: range,
                forceFullScan: options.forceRescan || plan.windowExpanded
                    || plan.priorityMetadataChanged || plan.needsProjectMetadataMigration,
                sourceRowRecoveryPathKeys: plan.sourceRowRecoveryPathKeys,
                listedRolloutPaths: options.forceRescan || plan.rootsChanged
                    ? [] : (shouldPageDiscovery ? pagedListedPaths : seenPaths),
                preserveUnavailableHistory: plan.preserveUnavailableHistoryDuringRecovery,
                dropDeferredCodexRows: options.forceRescan || plan.needsTurnIDCacheMigration,
                requiresTurnIDCache: plan.needsTurnIDCacheMigration,
                changedPriorityTurnIDs: plan.changedPriorityTurnIDs,
                resources: resources,
                checkCancellation: checkCancellation,
                scanBudget: scanBudget,
                workRecorder: options.codexScanWorkRecorderForTesting)
            if !shouldPageDiscovery || Set(activeLookbackState.completedCurrentWindowRootPaths ?? []) ==
                Set(activeLookbackState.rootPaths)
            {
                try archives.discover(roots: plan.roots, cache: cache, budget: scanBudget, check: checkCancellation)
                try archives.enqueueDisplacedForks(displacedArchives, check: checkCancellation)
            }
            let scanResult = try Self.scanCodexFiles(
                filesScheduledForRefresh,
                archives: archives,
                liveBoundaries: liveBoundaries,
                context: scanContext,
                cache: &cache)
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
            // A displaced sibling may already have been visited, or be outside
            // the selected page. Give it another turn under the usual budget.
            let displaced = scanContext.resources.scanHistoryHydrator.pendingForkCopies(in: cache)
            // An unchanged child that waited twice still needs another turn. An archive
            // paused in this pass can keep discovery alive without listing that child again.
            Self.appendCodexActiveLookbackPaths(displaced + scanResult.waitingForks, state: &activeLookbackState)
            filePathsInScan.formUnion(displaced.map { Self.codexPathKey($0) })
            // Paged scans omit ordinary missing-file cleanup. Preserve only physically listed
            // rollouts observed missing during reconciliation, using the existing one-pass handoff.
            var pagedMoveHandoff = false
            if shouldPageDiscovery {
                for path in history.awaitingRolloutMovePaths where !FileManager.default.fileExists(atPath: path) {
                    guard let usage = cache.files[path], Self.canAwaitRolloutMove(path, usage: usage) else { continue }
                    cache.files[path]?.codexScanFileId = "zstd:missing"
                    pagedMoveHandoff = true
                }
            }
            let hasDeferredWork = !displaced.isEmpty || history.needsArchiveReplay || pagedMoveHandoff
                || !scanResult.waitingForks.isEmpty
                || scanBudget.resumedPartialFileCount > 0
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
                let resolvedPath = Self.codexSessionPath(fileURL)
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
            if archives.pending && finalizedLookbackState == nil {
                finalizedLookbackState = activeLookbackState
                finalizedLookbackState?.pendingFilePaths = []
            }
            cache.codexActiveLookbackState = finalizedLookbackState
            if hasDeferredWork {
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
            var awaitingCompression = false
            if !shouldPageDiscovery {
                func preserveMissing(_ path: String, usage: CostUsageFileUsage) -> Bool {
                    plan.preserveUnavailableHistoryDuringRecovery
                        || (!options.forceRescan && !usage.hasCurrentCodexParser
                            && Self.isWithinCodexRoots(fileURL: URL(fileURLWithPath: path), roots: plan.roots))
                }
                for (key, old) in cache.files where old.codexArchived != true {
                    let listed = filePathsInScan.contains(Self.codexPathKey(standardizedPath: key))
                    guard !listed || (!shouldDropAllUnscannedFiles && !scanResult.deferredCachePaths.contains(key)),
                          shouldDropAllUnscannedFiles || old.touchesCodexScanWindow(
                              sinceKey: range.scanSinceKey,
                              untilKey: range.scanUntilKey,
                              calendar: range.calendar)
                    else { continue }
                    if listed, FileManager.default.fileExists(atPath: key) { continue }
                    if preserveMissing(key, usage: old), listed || !FileManager.default.fileExists(atPath: key) {
                        continue
                    }
                    if !options.forceRescan, !plan.rootsChanged, Self.canAwaitRolloutMove(key, usage: old),
                       listed || FileManager.default.fileExists(atPath: key + ".zst")
                    {
                        // Moved or compressed during this scan: the next one finds it. Codex publishes the
                        // compressed file before it removes the plain one, so otherwise it was deleted.
                        cache.files[key]?.codexScanFileId = "zstd:missing"
                        awaitingCompression = true
                        continue
                    }
                    // When every surviving copy was compressed between refreshes,
                    // no plain path reached batch reconciliation to reclaim the prefix.
                    if !old.days.isEmpty, old.codexForkAccountingState != nil, let session = old.sessionId {
                        history.invalidateForkCopies(of: session, replacing: key, cache: &cache)
                    }
                    Self.dropCachedCodexFile(path: key, cached: old, cache: &cache)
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
            let canValidateExactInventory = Self.updateCodexScanProgress(
                cache: &cache,
                context: CodexScanProgressUpdateContext(
                    inventoryPaths: filePathsInScan,
                    hasDeferredWork: hasDeferredWork || hasExhaustedVisitBudget
                        || archives.pending || awaitingCompression || pagedMoveHandoff || history.needsArchiveReplay,
                    canReuseApproximateProgress: canReuseApproximateProgress,
                    isDiscoveryComplete: !fileIndex.hasPendingDiscovery,
                    completionStatesBeforeScan: completionStatesBeforeScan,
                    workRecorder: options.codexScanWorkRecorderForTesting))
            cache.codexSessionDiscovery = fileIndex.persistedState
            let catchUpPending = !canValidateExactInventory || Self.hasRunnableCodexScanWork(cache: cache)
            cache.codexScanCatchUpPending = catchUpPending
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
            // A search that began earlier can have missed archives which these sources already include.
            cache.codexScannedSources = archives.wasResumed ? nil : options.codexHistorySources?.scanned(range)
            cache.codexArchivesPendingUntil = archives.pendingUntil
            let retained = try catchUpPending ? previousReport?() ?? cache.codexPreviousReport : nil
            cache.codexPreviousReport = nil
            if let retained, retained.roots == plan.rootsFingerprint,
               retained.timeZoneIdentifier == range.calendar.timeZone.identifier
            {
                var snapshot = try Self.advancingCodexReport(
                    retained, cache: cache, range: range, plan: plan, history: history)
                // A rollover can force a bounded replay. Preserve overlapping days until it finishes.
                if let until = snapshot.scanUntilKey, until < range.untilKey, until >= range.sinceKey {
                    snapshot.scanUntilKey = range.untilKey
                    snapshot.isPartial = true
                }
                cache.codexPreviousReport = snapshot
            }
            try checkCancellation?()
            guard CostUsageUnloadedRequests.current.count == unloadedReads else {
                throw CostUsageStore.StoreError.invalidData
            }
            let saved = CostUsageStoreAccess.save(
                store: loadedCache.store,
                cache: cache,
                calendar: range.calendar,
                requestedScanWindow: (sinceKey: range.scanSinceKey, untilKey: range.scanUntilKey),
                reportWindow: (sinceKey: range.sinceKey, untilKey: range.untilKey),
                unloadedTokenSnapshotPaths: history.unloadedTokenPaths,
                skipIdenticalContent: true,
                receipt: loadedCache.receipt)
            if saved.catchUpRequired, loadedCache.cache.files.isEmpty { unsaved = cache }
        }

        return true
    }

    private struct CodexScanProgressUpdateContext {
        let inventoryPaths: Set<String>
        let hasDeferredWork: Bool
        let canReuseApproximateProgress: Bool
        let isDiscoveryComplete: Bool
        let completionStatesBeforeScan: [String: Bool]
        let workRecorder: CodexScanWorkRecorder?
    }

    private static func updateCodexScanProgress(
        cache: inout CostUsageCache,
        context: CodexScanProgressUpdateContext) -> Bool
    {
        cache.codexScanInventoryPaths = nil
        cache.codexScanProcessedBytes = 0
        cache.codexScanTotalBytes = 0
        let pendingQueuePathCount = cache.codexActiveLookbackState?.pendingFilePaths.count
        if context.isDiscoveryComplete, !context.hasDeferredWork, pendingQueuePathCount == nil {
            return Self.validateCodexInventory(cache: &cache, context: context)
        }

        let statesAfterScan = Self.codexCompletionStates(
            paths: context.completionStatesBeforeScan.keys,
            cache: cache,
            includePreviouslyCompletedSnapshots: false)
        let completionDelta = context.completionStatesBeforeScan.reduce(into: 0) { delta, entry in
            let after = statesAfterScan[entry.key] ?? false
            delta += (after ? 1 : 0) - (context.canReuseApproximateProgress && entry.value ? 1 : 0)
        }
        let previousCompletedFiles = context.canReuseApproximateProgress
            ? max(0, cache.codexScanCompletedFiles ?? 0)
            : 0
        let previousTotalFiles = context.canReuseApproximateProgress
            ? max(0, cache.codexScanTotalFiles ?? 0)
            : 0
        var completedFiles = max(0, previousCompletedFiles + completionDelta)
        let totalFiles = max(previousTotalFiles, context.inventoryPaths.count, 1)
        if let pendingQueuePathCount {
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
            && incompleteSelectedFiles == 0
            && (pendingQueuePathCount ?? 0) <= 1
        if canCloseFinalFile {
            completedFiles = min(completedFiles, totalFiles)
        } else {
            completedFiles = min(completedFiles, max(0, totalFiles - max(1, incompleteSelectedFiles)))
        }

        cache.codexScanCompletedFiles = completedFiles
        cache.codexScanTotalFiles = totalFiles
        return false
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

    /// Byte progress is published only for a fully validated inventory. An incomplete file
    /// contributes to the file count but needs no extra prefix read to estimate discarded bytes.
    private static func validateCodexInventory(
        cache: inout CostUsageCache,
        context: CodexScanProgressUpdateContext) -> Bool
    {
        let paths = context.inventoryPaths.sorted()
        var seenIdentities: Set<String> = []
        var completedFiles = 0
        var completedBytes: Int64 = 0
        for path in paths {
            context.workRecorder?.record(\.codexProgressAccountingVisits)
            let url = URL(fileURLWithPath: path)
            let metadata = Self.codexFileMetadata(fileURL: url)
            let identity = metadata.fileId ?? url.standardizedFileURL.path
            guard seenIdentities.insert(identity).inserted,
                  let usage = cache.files[path] ?? cache.files[url.standardizedFileURL.path],
                  let size = Self.completedCodexLogicalTargetSize(metadata: metadata, usage: usage)
            else { continue }
            completedFiles += 1
            completedBytes += size
        }
        cache.codexScanCompletedFiles = completedFiles
        cache.codexScanTotalFiles = seenIdentities.count
        guard completedFiles == seenIdentities.count else { return false }
        cache.codexScanInventoryPaths = paths
        cache.codexScanProcessedBytes = completedBytes
        cache.codexScanTotalBytes = completedBytes
        return true
    }

    private struct CodexFileScanResult {
        let waitingForks: [URL]
        let scannedPaths: Set<String>
        let attemptedPaths: Set<String>
        let processedPaths: Set<String>
        let deferredCachePaths: Set<String>
    }

    private static func scanCodexFiles(
        _ files: [URL],
        archives: CodexArchives,
        liveBoundaries: [Int],
        context: CodexFileScanContext,
        cache: inout CostUsageCache) throws -> CodexFileScanResult
    {
        var scanState = CodexScanState()
        var bufferedForkRetries: [URL] = []
        var waitingForParent: [(url: URL, dependency: Bool)] = []
        var visitedPaths = Set(files.map(\.standardizedFileURL.path))
        var scannedPaths = Set(files.map(\.path))
        var attemptedPaths: Set<String> = []
        var processedPaths: Set<String> = []
        let inheritedResolver = context.resources.inheritedResolver
        func scan(_ fileURL: URL, state: inout CodexScanState, dependency: Bool = false) throws {
            context.scanBudget?.fileAttempts += 1
            context.workRecorder?.recordCodexFileScanAttempt(path: Self.codexPathKey(fileURL))
            if dependency { scannedPaths.insert(fileURL.path) }
            attemptedPaths.insert(fileURL.path)
            let outcome = try Self.scanCodexFile(
                fileURL: fileURL,
                context: context,
                cache: &cache,
                state: &state,
                loadHistoryBeforeFreshness: dependency)
            if case .processed = outcome { processedPaths.insert(fileURL.path) }
            let usage = cache.files[fileURL.path]
            inheritedResolver.updateCachedUsage(fileURL: fileURL, usage: usage)
            if case .waitForParent = outcome { waitingForParent.append((fileURL, dependency)) }
            if usage?.hasBufferedCodexForkRetryLines == true { bufferedForkRetries.append(fileURL) }
        }

        // Reserve history's quarter first, then share the live allowance between
        // the newest day and older visible files. There are at most two boundaries.
        func scanGroups(through end: Int, boundaries: ArraySlice<Int>) throws {
            let start = boundaries.last ?? 0
            if start > 0 {
                try context.scanBudget?.withLiveScanBudget {
                    try scanGroups(through: start, boundaries: boundaries.dropLast())
                }
            }
            for fileURL in files[start..<end] {
                if context.scanBudget?.shouldStopBeforeNextFile() == true { break }
                try scan(fileURL, state: &scanState)
            }
        }
        let boundaries = liveBoundaries.prefix { $0 < files.count }
        if archives.needsBudget, let budget = context.scanBudget {
            try budget.withLiveScanBudget { try scanGroups(through: files.count, boundaries: boundaries) }
        } else {
            try scanGroups(through: files.count, boundaries: boundaries)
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
                try scan(fileURL, state: &dependencyState, dependency: true)
            }
        }

        // A waiting child has contributed no rows yet. Retry in the same deduplication
        // scope and keep its queue position if the parent still has an unread tail.
        let retries = Self.parentFirstRetries(waitingForParent, cache: cache) { $0.url }
        waitingForParent.removeAll()
        for (url, dependency) in retries {
            if dependency {
                try scan(url, state: &dependencyState, dependency: true)
            } else {
                try scan(url, state: &scanState)
            }
            if !processedPaths.contains(url.path) { attemptedPaths.remove(url.path) }
        }
        // Newest-first ordering commonly encounters a child before its parent. Once this
        // refresh has indexed the parent, replay the child's compact parsed events in memory;
        // do not reread the JSONL or wait for another refresh.
        try archives.scan(context: context, cache: &cache, state: &scanState)
        var retryState = CodexScanState()
        var retriedPaths: Set<String> = []
        // A touched intermediate file and its child can both be buffered. Resolve the
        // intermediate first so the leaf sees its refreshed parent during this single replay.
        let buffered = Self.parentFirstRetries(bufferedForkRetries, cache: cache) { $0 }
        for fileURL in buffered where retriedPaths.insert(fileURL.path).inserted {
            if let usage = cache.files[fileURL.path], let parent = usage.forkedFromId,
               usage.forkBaselineDependencyKey != nil, archives.resolved.contains(parent)
            {
                cache.files[fileURL.path]?.forkBaselineDependencyKey = nil
            }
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
        let redundant = try context.resources.scanHistoryHydrator.reconcileForkCopies(
            attemptedPaths.union(retries.map(\.url.path)), cache: &cache, context: context)
        processedPaths.formUnion(redundant)
        attemptedPaths.formUnion(redundant)
        try Self.reconcileCodexRequestMirrors(cache: &cache, context: context)
        return CodexFileScanResult(
            waitingForks: retries.map(\.url).filter { !processedPaths.contains($0.path) },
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
        context: CodexFileScanContext) -> String?
    {
        let aliasIndex = context.resources.cachePathAliasIndex
        let history = context.resources.scanHistoryHydrator
        let inheritedResolver = context.resources.inheritedResolver
        guard let fileID = metadata.fileId else { return nil }
        var aliases = aliasIndex.aliases(fileID: fileID, excludingPath: metadata.path)
        guard !aliases.isEmpty else { return nil }

        if cache.files[metadata.path] == nil, let migratedPath = aliases.first {
            guard Self.hydrateCodexScanHistory(
                for: URL(fileURLWithPath: migratedPath), context: context, cache: &cache)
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
            Self.dropCachedCodexFile(path: alias, cached: cache.files[alias], cache: &cache)
            history.removeHistory(path: alias)
            aliasIndex.remove(path: alias)
        }
        return nil
    }
}

// swiftlint:enable type_body_length
