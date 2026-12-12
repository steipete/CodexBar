import Foundation
import Testing

/// models.dev envelope shared by pricing fixtures; decoder edge cases keep their raw JSON.
enum CostUsagePricingFixtures {
    static func catalogJSON(_ prices: [String: [String: [String: Any]]]) throws -> String {
        var catalog: [String: Any] = [:]
        for (providerID, pricesByModel) in prices {
            var models: [String: Any] = [:]
            for (modelID, cost) in pricesByModel {
                models[modelID] = ["id": modelID, "cost": cost]
            }
            catalog[providerID] = ["id": providerID, "models": models]
        }
        let data = try JSONSerialization.data(withJSONObject: catalog, options: [.sortedKeys])
        return try #require(String(bytes: data, encoding: .utf8))
    }

    static func catalogJSON(models: [String: [String: [String: Any]]]) throws -> String {
        var providers: [String: Any] = [:]
        for (id, providerModels) in models {
            providers[id] = ["id": id, "models": providerModels]
        }
        let data = try JSONSerialization.data(withJSONObject: providers, options: [.sortedKeys])
        return try #require(String(bytes: data, encoding: .utf8))
    }
}
