import Foundation

extension CostUsagePricing {
    /// The cached models.dev prices for Claude usage, or an empty catalog when there are none.
    static func claudeCatalog(now: Date = Date(), cacheRoot: URL? = nil) -> ModelsDevCatalog {
        self.modelsDevCatalog(now: now, cacheRoot: cacheRoot)?.withClaudeContextTiers()
            ?? ModelsDevCatalog(providers: [:])
    }
}

extension ModelsDevCacheArtifact {
    /// For readers that also build a pricing key, so that the key and the costs see the same rates.
    func withClaudeContextTiers() -> ModelsDevCacheArtifact {
        var artifact = self
        artifact.catalog = self.catalog.withClaudeContextTiers()
        return artifact
    }
}

extension ModelsDevCatalog {
    /// models.dev leaves `context_over_200k` out for prices that rise below 200K, such as Claude Haiku 5.5 at 100K.
    /// Copies a Claude model's only context tier into that lane, which the shared pricing reads.
    /// This rule stays in a Claude file: the shared pricing files are part of the Codex store's parser hash, and a
    /// Claude price must not make older versions rebuild that store.
    func withClaudeContextTiers() -> ModelsDevCatalog {
        var catalog = self
        for (providerKey, provider) in self.providers {
            for (modelKey, model) in provider.models {
                // Provider-specific by design: a tier size does not say whether the price rises at it or above it.
                // Anthropic's rises above it, as the shared cost math expects.
                guard var cost = model.cost, cost.contextOver200K == nil,
                      let tiers = cost.tiers, tiers.count == 1, var rates = tiers.first,
                      rates.tier?.type == "context", (rates.tier?.size ?? 0) > 0,
                      model.id.lowercased().contains("claude")
                else { continue }
                rates.tier = nil
                cost.contextOver200K = rates
                catalog.providers[providerKey]?.models[modelKey] = ModelsDevModel(
                    id: model.id, name: model.name, cost: cost, limit: model.limit)
            }
        }
        return catalog
    }
}
