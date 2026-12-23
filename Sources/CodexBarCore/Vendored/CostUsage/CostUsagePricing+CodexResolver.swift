import Foundation

extension CostUsagePricing {
    /// One synchronous report collection owns one immutable catalog and bounded exact-input memos.
    /// Dates, token thresholds, custom overlays and priority multipliers stay in the scalar pricing path.
    final class CodexResolver {
        private let catalog: ModelsDevCatalog
        private var normalizedModels = CostUsageModelMemo<String>()
        private var lookups = CostUsageModelMemo<ModelsDevPricingLookup?>()

        #if DEBUG
        var memoizedKeyByteCountForTesting: Int {
            self.normalizedModels.keyByteCount + self.lookups.keyByteCount
        }
        #endif

        init(catalog: ModelsDevCatalog) {
            self.catalog = catalog
        }

        func normalize(_ model: String) -> String {
            self.normalizedModels.value(for: model, resolve: CostUsagePricing.normalizeCodexModel)
        }

        func lookup(_ model: String) -> ModelsDevPricingLookup? {
            self.lookups.value(for: model) {
                CostUsagePricing.codexModelsDevLookup(model: $0, catalog: self.catalog, cacheRoot: nil)
            }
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
