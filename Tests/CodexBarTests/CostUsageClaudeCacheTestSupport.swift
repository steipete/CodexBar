import Foundation
import Testing
@testable import CodexBarCore

/// Keep metrics and fixture orchestration in the test target; core only emits work events.
extension CostUsageScanner {
    struct ClaudeScanWorkMetrics: Equatable, Sendable {
        var cacheDecodes = 0
        var transcriptParses = 0
        var incrementalTranscriptParses = 0
        var reconciliations = 0
        var cacheEncodes = 0
        var fragmentEncodes = 0
        var repricedRows = 0
        var largestQuotaEncodingBatch = 0
        var groupedRowCopies = 0
        var normalizationCacheMisses = 0
        var identifierTrims = 0
        var vertexMetadataWalks = 0
        var claudeLineDecodes = 0
        var claudeCostCalculations = 0
        var catalogModelLookups = 0
        var catalogModelHits = 0
        var catalogModelMisses = 0
    }

    final class ClaudeScanWorkRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var metrics = ClaudeScanWorkMetrics()
        private var inventoryURLs = 0
        var inventoryURLCount: Int {
            self.lock.withLock { self.inventoryURLs }
        }

        private var artifactIO = (reads: 0, writes: 0)

        func record(_ work: ClaudeScanWork) {
            self.lock.lock()
            defer { self.lock.unlock() }
            switch work {
            case .inventoryURL: self.inventoryURLs += 1
            case .cacheDecode: self.metrics.cacheDecodes += 1
            case let .transcriptParse(startOffset):
                self.metrics.transcriptParses += 1
                if startOffset > 0 {
                    self.metrics.incrementalTranscriptParses += 1
                }
            case .reconcile: self.metrics.reconciliations += 1
            case .cacheEncode: self.metrics.cacheEncodes += 1
            case .fragmentEncode: self.metrics.fragmentEncodes += 1
            case .artifactRead: self.artifactIO.reads += 1
            case .artifactWrite: self.artifactIO.writes += 1
            case .reprice: self.metrics.repricedRows += 1
            case let .quotaEncodingBatch(count):
                self.metrics.largestQuotaEncodingBatch = max(count, self.metrics.largestQuotaEncodingBatch)
            case let .groupedRowCopies(count): self.metrics.groupedRowCopies += count
            case .normalizationCacheMiss: self.metrics.normalizationCacheMisses += 1
            case .identifierTrim: self.metrics.identifierTrims += 1
            case .vertexMetadataWalk: self.metrics.vertexMetadataWalks += 1
            case .claudeLineDecode: self.metrics.claudeLineDecodes += 1
            case .claudeCostCalculation: self.metrics.claudeCostCalculations += 1
            case let .catalogModelLookup(found):
                self.metrics.catalogModelLookups += 1
                if found {
                    self.metrics.catalogModelHits += 1
                } else {
                    self.metrics.catalogModelMisses += 1
                }
            }
        }

        func snapshot() -> ClaudeScanWorkMetrics {
            self.lock.withLock { self.metrics }
        }

        func persistenceSnapshot() -> (reads: Int, writes: Int) {
            self.lock.withLock { self.artifactIO }
        }
    }

    static func withClaudeScanWorkRecorderForTesting<T>(
        _ recorder: ClaudeScanWorkRecorder,
        operation: () throws -> T) rethrows -> T
    {
        try self.$observeClaudeScanWorkForTesting.withValue(recorder.record) {
            try operation()
        }
    }

    static func evictClaudeReportMemoForTesting(
        provider: UsageProvider,
        cacheRoot: URL?,
        reportContext: CostUsageReportContext = .regular)
    {
        let cacheURL = CostUsageClaudeCacheIO.cacheFileURL(
            provider: provider,
            cacheRoot: cacheRoot,
            reportContext: reportContext)
        let canonicalCachePath = cacheURL.standardizedFileURL.resolvingSymlinksInPath().path
        CostUsageClaudeReportMemo.shared.evict(
            provider: provider,
            canonicalCachePath: canonicalCachePath)
    }

    static func evictPersistedClaudeReportMemoForTesting(provider: UsageProvider, cacheRoot: URL?) {
        let cacheURL = CostUsageClaudeCacheIO.cacheFileURL(provider: provider, cacheRoot: cacheRoot)
            .standardizedFileURL.resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: CostUsageClaudeReportMemo.reportMemoFileURL(cacheFileURL: cacheURL))
    }
}

extension CostUsageClaudeCacheIO {
    static func withIsolatedCachesForTesting(operation: @Sendable () async throws -> Void) async throws {
        try await CostUsageClaudeReportMemo.$shared.withValue(CostUsageClaudeReportMemo()) {
            try await CostUsageClaudeFragments.$shared.withValue(CostUsageClaudeFragments()) {
                try await operation()
            }
        }
    }

    static func evictArtifactMemoForTesting(at url: URL) {
        CostUsageClaudeFragments.shared.evict(at: url.standardizedFileURL.resolvingSymlinksInPath())
    }
}

/// Convenience entry points used only by scanner tests.
extension CostUsageScanner {
    static func parseClaudeFile(
        fileURL: URL,
        range: CostUsageDayRange,
        providerFilter: ClaudeLogProviderFilter,
        startOffset: Int64 = 0,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        modelsDevCacheRoot: URL? = nil) -> ClaudeParseResult
    {
        let pricingResolver = modelsDevCatalog.map { CostUsagePricing.ClaudeResolver(catalog: $0) }
            ?? CostUsagePricing.ClaudeResolver(now: Date(), cacheRoot: modelsDevCacheRoot)
        return (
            try? self.parseClaudeFileCancellable(
                fileURL: fileURL,
                range: range,
                providerFilter: providerFilter,
                startOffset: startOffset,
                pricingResolver: pricingResolver,
                checkCancellation: nil)) ?? ClaudeParseResult(rows: [], parsedBytes: startOffset)
    }

    static func buildClaudeReportFromCache(
        cache: CostUsageCache,
        range: CostUsageDayRange,
        now: Date = Date(),
        modelsDevCacheRoot: URL? = nil) -> CostUsageDailyReport
    {
        self.buildClaudeReportFromCache(
            cache: cache,
            rows: self.reconciledClaudeRows(cache: cache),
            range: range,
            pricingResolver: CostUsagePricing.ClaudeResolver(now: now, cacheRoot: modelsDevCacheRoot))
    }
}

/// Reconstitute the legacy memo envelope for schema-mutation regression fixtures.
func claudeMemoObjectForTesting(at url: URL) throws -> [String: Any] {
    let raw = try Data(contentsOf: url)
    let object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    guard let encoded = object["header"] as? String, let header = Data(base64Encoded: encoded) else { return object }
    var envelope = try #require(JSONSerialization.jsonObject(with: header) as? [String: Any])
    let shards = object["shards"] as? [String: [String: Any]] ?? [:]
    var inventory: [String: Any] = [:]
    for shard in shards.values {
        let digest = try #require(shard["digest"] as? String)
        let data = try Data(contentsOf: url.appendingPathExtension("fragments")
            .appendingPathComponent(digest + ".json"))
        let entries = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        inventory.merge(entries) { _, new in new }
    }
    envelope["sourceInventory"] = inventory
    return envelope
}
