import Foundation

extension CostUsagePricing {
    /// One synchronous report collection owns one immutable catalog and bounded exact-input memos.
    /// Dates, token thresholds, custom overlays and priority multipliers stay in the scalar pricing path.
    final class CodexResolver {
        static let memoEntryLimit = 1024
        static let memoKeyByteLimit = 512

        private struct LookupResult {
            let value: ModelsDevPricingLookup?
        }

        private let catalog: ModelsDevCatalog
        // Swift String equality folds canonically equivalent spellings; keep serialized model bytes exact.
        private var normalizedModels: [[UInt8]: String] = [:]
        private var lookups: [[UInt8]: LookupResult] = [:]
        // Neighboring requests nearly always use the same model.
        private var lastNormalized: (model: String, value: String)?
        private var lastLookup: (model: String, value: ModelsDevPricingLookup?)?

        #if DEBUG
        var memoizedKeyByteCountForTesting: Int {
            self.normalizedModels.keys.reduce(0) { $0 + $1.count }
                + self.lookups.keys.reduce(0) { $0 + $1.count }
        }
        #endif

        init(catalog: ModelsDevCatalog) {
            self.catalog = catalog
        }

        func normalize(_ model: String) -> String {
            if let last = self.lastNormalized, Self.haveSameBytes(last.model, model) { return last.value }
            guard let key = Self.memoKey(model) else { return CostUsagePricing.normalizeCodexModel(model) }
            let value = self.normalizedModels[key] ?? CostUsagePricing.normalizeCodexModel(model)
            if self.normalizedModels.count < Self.memoEntryLimit {
                self.normalizedModels[key] = value
            }
            self.lastNormalized = (model, value)
            return value
        }

        func lookup(_ model: String) -> ModelsDevPricingLookup? {
            if let last = self.lastLookup, Self.haveSameBytes(last.model, model) { return last.value }
            guard let key = Self.memoKey(model) else {
                return CostUsagePricing.codexModelsDevLookup(model: model, catalog: self.catalog, cacheRoot: nil)
            }
            let result = self.lookups[key] ?? LookupResult(
                value: CostUsagePricing.codexModelsDevLookup(model: model, catalog: self.catalog, cacheRoot: nil))
            if self.lookups.count < Self.memoEntryLimit {
                self.lookups[key] = result
            }
            self.lastLookup = (model, result.value)
            return result.value
        }

        private static func haveSameBytes(_ lhs: String, _ rhs: String) -> Bool {
            lhs.utf8.count == rhs.utf8.count && lhs.utf8.elementsEqual(rhs.utf8)
        }

        private static func memoKey(_ model: String) -> [UInt8]? {
            // Count before allocating: transcript-controlled identifiers can be much larger than real model IDs.
            guard model.utf8.count <= self.memoKeyByteLimit else { return nil }
            return Array(model.utf8)
        }
    }

    #if DEBUG
    @TaskLocal static var codexPricingWorkRecorder: CodexPricingWorkRecorder?

    final class CodexPricingWorkRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var lookups = 0

        var catalogLookups: Int {
            self.lock.withLock { self.lookups }
        }

        func recordCatalogLookup() {
            self.lock.withLock { self.lookups += 1 }
        }
    }
    #endif
}
