import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ModelsDevPricingTests {
    enum RefreshCase: String, CaseIterable, Sendable {
        case missingProvider = "refresh preserves cache when fetched catalog drops cached provider"
        case modelChurn = "refresh accepts model churn and preserves removed pricing as fallback"
        case accumulatedFallback = "accumulated fallback models do not freeze later refreshes"
        case reusedMapKey = "historical fallback does not overwrite a refreshed model that reuses its map key"
        case renamedMapKey = "refresh updates cache when fetched catalog renames model key but keeps id"
        case unpriceableMatch = "refresh preserves cache when fetched matching model is not priceable"
        case canonicalAlias = "refresh updates cache when fetched catalog canonicalizes alias model id"
        case newSnapshot = "refresh keeps historical pinned pricing while accepting a new snapshot"
        case baseOnlyRefresh = "refresh preserves dated snapshot when fetched catalog only keeps base model"
        case unpriceableOldModel = "refresh ignores unpriceable models in old cache continuity check"
    }

    private enum CatalogFixture {
        case standard
        case prices([String: [String: [String: Any]]])
        case raw(String)
        case models([String: [String: [String: Any]]])

        func data() throws -> Data {
            switch self {
            case .standard: try ModelsDevPricingTests.fixtureData()
            case let .prices(prices): try Data(CostUsagePricingFixtures.catalogJSON(prices).utf8)
            case let .raw(json): Data(json.utf8)
            case let .models(models): try Data(CostUsagePricingFixtures.catalogJSON(models: models).utf8)
            }
        }
    }

    private struct RefreshFixture {
        let cached: CatalogFixture
        let fetched: CatalogFixture
        let expected: [(provider: String, model: String, inputPerMillion: Double, normalized: String?)]
    }

    // swiftlint:disable:next function_body_length
    private static func refreshFixture(_ testCase: RefreshCase) -> RefreshFixture {
        switch testCase {
        case .missingProvider:
            RefreshFixture(
                cached: .standard,
                fetched: .raw("""
                {
                  "openai": { "id": 7, "models": [] },
                  "anthropic": {
                    "id": "anthropic",
                    "models": {
                      "shared-model": {
                        "id": "shared-model",
                        "cost": { "input": 99, "output": 99 }
                      }
                    }
                  }
                }
                """),
                expected: [("openai", "gpt-4o-mini", 0.15, nil)])
        case .modelChurn:
            RefreshFixture(
                cached: .standard,
                fetched: .prices([
                    "openai": [
                        "shared-model": ["input": 99, "output": 99],
                        "provider-a-new": ["input": 7, "output": 8],
                    ],
                    "anthropic": [
                        "shared-model": ["input": 99, "output": 99],
                    ],
                    "google-vertex-anthropic": [
                        "claude-sonnet-4-6": ["input": 99, "output": 99],
                    ],
                ]),
                expected: [
                    ("openai", "gpt-4o-mini", 0.15, nil),
                    ("openai", "provider-a-new", 7, nil),
                    ("openai", "shared-model", 99, nil),
                ])
        case .accumulatedFallback:
            RefreshFixture(
                cached: .prices([
                    "openai": [
                        "provider-a-old": ["input": 1, "output": 2],
                    ],
                    "anthropic": [
                        "provider-b-old": ["input": 3, "output": 4],
                    ],
                    "stale-a": [
                        "model-a": ["input": 5, "output": 6],
                    ],
                    "stale-b": [
                        "model-b": ["input": 7, "output": 8],
                    ],
                    "stale-c": [
                        "model-c": ["input": 9, "output": 10],
                    ],
                ]),
                fetched: .prices([
                    "openai": [
                        "provider-a-new": ["input": 11, "output": 12],
                    ],
                    "anthropic": [
                        "provider-b-new": ["input": 13, "output": 14],
                    ],
                ]),
                expected: [("openai", "provider-a-new", 11, nil), ("stale-a", "model-a", 5, nil)])
        case .reusedMapKey:
            RefreshFixture(
                cached: .models([
                    "openai": [
                        "rolling": ["id": "provider-a-old", "cost": ["input": 1, "output": 2]],
                    ],
                    "anthropic": [
                        "provider-b-anchor": ["id": "provider-b-anchor", "cost": ["input": 3, "output": 4]],
                    ],
                ]),
                fetched: .models([
                    "openai": [
                        "rolling": ["id": "provider-a-new", "cost": ["input": 99, "output": 100]],
                    ],
                    "anthropic": [
                        "provider-b-anchor": ["id": "provider-b-anchor", "cost": ["input": 3, "output": 4]],
                    ],
                ]),
                expected: [("openai", "provider-a-new", 99, nil), ("openai", "provider-a-old", 1, nil)])
        case .renamedMapKey:
            RefreshFixture(
                cached: .standard,
                fetched: .models([
                    "openai": [
                        "renamed-model-key": ["id": "gpt-4o-mini", "cost": ["input": 99, "output": 99]],
                        "shared-model": ["id": "shared-model", "cost": ["input": 99, "output": 99]],
                    ],
                    "anthropic": [
                        "claude-sonnet-4-6": ["id": "claude-sonnet-4-6", "cost": ["input": 99, "output": 99]],
                        "shared-model": ["id": "shared-model", "cost": ["input": 99, "output": 99]],
                    ],
                    "google-vertex-anthropic": [
                        "renamed-vertex-key": ["id": "claude-sonnet-4-6", "cost": ["input": 99, "output": 99]],
                    ],
                ]),
                expected: [("openai", "gpt-4o-mini", 99, "gpt-4o-mini")])
        case .unpriceableMatch:
            RefreshFixture(
                cached: .standard,
                fetched: .prices([
                    "openai": [
                        "gpt-4o-mini": ["input": 99],
                        "shared-model": ["input": 99, "output": 99],
                    ],
                    "anthropic": [
                        "claude-sonnet-4-6": ["input": 99, "output": 99],
                        "shared-model": ["input": 99, "output": 99],
                    ],
                    "google-vertex-anthropic": [
                        "claude-sonnet-4-6": ["input": 99, "output": 99],
                    ],
                ]),
                expected: [("openai", "gpt-4o-mini", 0.15, nil), ("openai", "shared-model", 99, nil)])
        case .canonicalAlias:
            RefreshFixture(
                cached: .prices([
                    "openai": [
                        "gpt-4o-mini": ["input": 0.15, "output": 0.6],
                    ],
                    "anthropic": [
                        "claude-sonnet-4-6": ["input": 3, "output": 15],
                    ],
                    "google-vertex-anthropic": [
                        "snapshot-model@20250101": ["input": 3.1, "output": 15.1],
                    ],
                ]),
                fetched: .prices([
                    "openai": [
                        "gpt-4o-mini": ["input": 99, "output": 99],
                        "shared-model": ["input": 99, "output": 99],
                    ],
                    "anthropic": [
                        "claude-sonnet-4-6": ["input": 99, "output": 99],
                        "shared-model": ["input": 99, "output": 99],
                    ],
                    "google-vertex-anthropic": [
                        "snapshot-model-20250101": ["input": 99, "output": 99],
                    ],
                ]),
                expected: [
                    ("google-vertex-anthropic", "snapshot-model@20250101", 99, nil),
                    ("google-vertex-anthropic", "snapshot-model-20250101", 99, nil),
                ])
        case .newSnapshot:
            RefreshFixture(
                cached: .prices([
                    "google-vertex-anthropic": [
                        "snapshot-model@20250101": ["input": 3, "output": 15],
                    ],
                ]),
                fetched: .prices([
                    "openai": [
                        "provider-a-anchor": ["input": 1, "output": 2],
                    ],
                    "anthropic": [
                        "provider-b-anchor": ["input": 3, "output": 4],
                    ],
                    "google-vertex-anthropic": [
                        "snapshot-model@20250201": ["input": 99, "output": 99],
                    ],
                ]),
                expected: [
                    ("google-vertex-anthropic", "snapshot-model@20250101", 3, nil),
                    ("google-vertex-anthropic", "snapshot-model@20250201", 99, nil),
                ])
        case .baseOnlyRefresh:
            RefreshFixture(
                cached: .models([
                    "openai": [
                        "historical-map-key": ["id": "snapshot-model-2025-01-01", "cost": ["input": 3, "output": 15]],
                    ],
                    "anthropic": [
                        "provider-b-anchor": ["id": "provider-b-anchor", "cost": ["input": 3, "output": 4]],
                    ],
                ]),
                fetched: .prices([
                    "openai": [
                        "snapshot-model": ["input": 99, "output": 99],
                    ],
                    "anthropic": [
                        "provider-b-anchor": ["input": 3, "output": 4],
                    ],
                ]),
                expected: [("openai", "snapshot-model-2025-01-01", 3, nil), ("openai", "snapshot-model", 99, nil)])
        case .unpriceableOldModel:
            RefreshFixture(
                cached: .models([
                    "openai": [
                        "gpt-4o-mini": ["id": "gpt-4o-mini", "cost": ["input": 0.15, "output": 0.6]],
                        "unpriced-model": ["id": "unpriced-model"],
                    ],
                ]),
                fetched: .prices([
                    "openai": [
                        "gpt-4o-mini": ["input": 99, "output": 99],
                    ],
                    "anthropic": [
                        "provider-b-anchor": ["input": 3, "output": 4],
                    ],
                ]),
                expected: [("openai", "gpt-4o-mini", 99, nil)])
        }
    }

    @Test(arguments: RefreshCase.allCases)
    func `catalog refresh preserves pricing across model churn`(testCase: RefreshCase) async throws {
        let fixture = Self.refreshFixture(testCase)
        let root = try Self.cacheRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: fixture.cached.data())
        ModelsDevCache.save(catalog: catalog, fetchedAt: Date(timeIntervalSince1970: 1), cacheRoot: root)
        try await ModelsDevPricingPipeline.refreshIfNeeded(
            now: Date(timeIntervalSince1970: 1 + ModelsDevCache.ttlSeconds + 1),
            cacheRoot: root,
            client: ModelsDevClient(transport: MockTransport(
                result: .success((fixture.fetched.data(), Self.response(status: 200))))))
        for expected in fixture.expected {
            let lookup = try #require(ModelsDevPricingPipeline.lookup(
                providerID: expected.provider, modelID: expected.model, cacheRoot: root))
            #expect(lookup.pricing.inputCostPerToken == expected.inputPerMillion / 1_000_000.0)
            if let normalized = expected.normalized { #expect(lookup.normalizedModelID == normalized) }
        }
    }

    @Test
    func `parses models dev subset`() throws {
        let catalog = try Self.fixtureCatalog()

        #expect(catalog.providers["openai"]?.name == "OpenAI")
        #expect(catalog.providers["anthropic"]?.models["claude-sonnet-4-6"]?.cost?.cacheWrite == 3.75)
        #expect(catalog.providers["anthropic"]?.models["claude-sonnet-4-6"]?.limit?.context == 1_000_000)
    }

    @Test
    func `looks up pricing by provider and model`() throws {
        let catalog = try Self.fixtureCatalog()

        let openAI = try #require(catalog.pricing(providerID: "openai", modelID: "shared-model"))
        let anthropic = try #require(catalog.pricing(providerID: "anthropic", modelID: "shared-model"))

        #expect(openAI.pricing.inputCostPerToken == 1 / 1_000_000.0)
        #expect(openAI.pricing.outputCostPerToken == 2 / 1_000_000.0)
        #expect(anthropic.pricing.inputCostPerToken == 3 / 1_000_000.0)
        #expect(anthropic.pricing.outputCostPerToken == 4 / 1_000_000.0)
    }

    @Test
    func `does not fall back across providers`() throws {
        let catalog = try Self.fixtureCatalog()

        #expect(catalog.pricing(providerID: "openai", modelID: "claude-sonnet-4-6") == nil)
        #expect(catalog.pricing(providerID: "anthropic", modelID: "gpt-4o-mini") == nil)
    }

    @Test
    func `supports provider scoped model normalization`() throws {
        let catalog = try Self.fixtureCatalog()

        let anthropic = try #require(catalog.pricing(
            providerID: "anthropic",
            modelID: "us.anthropic.claude-sonnet-4-6"))
        let vertex = try #require(catalog.pricing(
            providerID: "google-vertex-anthropic",
            modelID: "claude-sonnet-4-6"))

        #expect(anthropic.normalizedModelID == "claude-sonnet-4-6")
        #expect(vertex.normalizedModelID == "claude-sonnet-4-6")
        #expect(vertex.pricing.inputCostPerToken == 3.1 / 1_000_000.0)
    }

    @Test
    func `converts models dev per million token prices to per token prices`() throws {
        let pricing = try #require(try Self.fixtureCatalog().pricing(
            providerID: "anthropic",
            modelID: "claude-sonnet-4-6")?
            .pricing)

        #expect(pricing.inputCostPerToken == 3 / 1_000_000.0)
        #expect(pricing.outputCostPerToken == 15 / 1_000_000.0)
        #expect(pricing.cacheReadInputCostPerToken == 0.3 / 1_000_000.0)
        #expect(pricing.cacheCreationInputCostPerToken == 3.75 / 1_000_000.0)
        #expect(pricing.thresholdTokens == 200_000)
        #expect(pricing.inputCostPerTokenAboveThreshold == 6 / 1_000_000.0)
        #expect(pricing.outputCostPerTokenAboveThreshold == 22.5 / 1_000_000.0)
        #expect(pricing.cacheReadInputCostPerTokenAboveThreshold == 0.6 / 1_000_000.0)
        #expect(pricing.cacheCreationInputCostPerTokenAboveThreshold == 7.5 / 1_000_000.0)
    }

    @Test
    func `stale cache is still readable`() throws {
        let root = try Self.cacheRoot()
        let old = Date(timeIntervalSince1970: 1)
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: old, cacheRoot: root)

        let load = ModelsDevCache.load(
            now: Date(timeIntervalSince1970: 1 + ModelsDevCache.ttlSeconds + 1),
            cacheRoot: root)

        #expect(load.artifact != nil)
        #expect(load.isStale)
        #expect(load.error == nil)
    }

    @Test
    func `pipeline lookup reads cached pricing`() throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)

        let lookup = try #require(ModelsDevPricingPipeline.lookup(
            providerID: "openai",
            modelID: "gpt-4o-mini",
            cacheRoot: root))

        #expect(lookup.pricing.inputCostPerToken == 0.15 / 1_000_000.0)
    }

    @Test
    func `network failure preserves last valid cache`() async throws {
        let root = try Self.cacheRoot()
        let old = Date(timeIntervalSince1970: 1)
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: old, cacheRoot: root)

        await ModelsDevPricingPipeline.refreshIfNeeded(
            now: Date(timeIntervalSince1970: 1 + ModelsDevCache.ttlSeconds + 1),
            cacheRoot: root,
            client: ModelsDevClient(transport: MockTransport(result: .failure(MockError.failed))))

        let lookup = try #require(ModelsDevPricingPipeline.lookup(
            providerID: "openai",
            modelID: "gpt-4o-mini",
            cacheRoot: root))

        #expect(lookup.pricing.inputCostPerToken == 0.15 / 1_000_000.0)
    }
}

extension ModelsDevPricingTests {
    @Test
    func `unknown model refresh makes newly published pricing available`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 10000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-901),
            cacheRoot: root)
        let refreshed = try Data(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-new": ["input": 2, "output": 8],
            ],
            "anthropic": [
                "claude-new": ["input": 3, "output": 15],
            ],
        ]).utf8)
        let transport = TrackingTransport(result: .success((refreshed, Self.response(status: 200))))
        let client = ModelsDevClient(transport: transport)

        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["gpt-new"],
            now: now,
            cacheRoot: root,
            client: client)
        #expect(outcome == .pricingAvailable)
        #expect(transport.calls == 1)
        #expect(ModelsDevPricingPipeline.lookup(
            providerID: "openai",
            modelID: "gpt-new",
            cacheRoot: root) != nil)
    }

    @Test
    func `unknown model refresh is bounded per provider cache`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 20000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-901),
            cacheRoot: root)
        let transport = try TrackingTransport(result: .success((
            JSONEncoder().encode(Self.fixtureCatalog()),
            Self.response(status: 200))))
        let client = ModelsDevClient(transport: transport)

        let first = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["still-unknown"],
            now: now,
            cacheRoot: root,
            client: client)
        let second = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["another-unknown-model"],
            now: now.addingTimeInterval(60),
            cacheRoot: root,
            client: client)

        #expect(first == .unavailable)
        #expect(second == .unavailable)
        #expect(transport.calls == 1)
    }

    @Test
    func `known requested model does not mask an unresolved unknown model`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 25000)
        let catalog = try Self.catalog(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "already-priced": ["input": 1, "output": 2],
            ],
            "anthropic": [
                "catalog-anchor": ["input": 3, "output": 4],
            ],
        ]))
        ModelsDevCache.save(
            catalog: catalog,
            fetchedAt: now.addingTimeInterval(-901),
            cacheRoot: root)
        let transport = try TrackingTransport(result: .success((
            JSONEncoder().encode(catalog),
            Self.response(status: 200))))

        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["already-priced", "still-unknown"],
            now: now,
            cacheRoot: root,
            client: ModelsDevClient(transport: transport))

        #expect(outcome == .unavailable)
        #expect(transport.calls == 1)
    }

    @Test
    func `pricing added by a completed background refresh requests a rescan`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 30000)
        let refreshed = try Data(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-new": ["input": 2, "output": 8],
            ],
            "anthropic": [
                "claude-new": ["input": 3, "output": 15],
            ],
        ]).utf8)
        let refreshedCatalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: refreshed)
        ModelsDevCache.save(catalog: refreshedCatalog, fetchedAt: now, cacheRoot: root)
        let transport = TrackingTransport(result: .failure(MockError.failed))

        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["gpt-new"],
            now: now,
            cacheRoot: root,
            client: ModelsDevClient(transport: transport))

        #expect(outcome == .pricingAvailable)
        #expect(transport.calls == 0)
    }

    @Test
    func `ttl and unknown model refreshes share one download`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 40000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-ModelsDevCache.ttlSeconds - 1),
            cacheRoot: root)
        let transport = try TrackingTransport(
            result: .success((JSONEncoder().encode(Self.fixtureCatalog()), Self.response(status: 200))),
            delayNanoseconds: 100_000_000)
        let client = ModelsDevClient(transport: transport)

        async let ttl: Void = ModelsDevPricingPipeline.refreshIfNeeded(
            now: now,
            cacheRoot: root,
            client: client)
        async let unknown = ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["still-unknown"],
            now: now,
            cacheRoot: root,
            client: client)
        _ = await (ttl, unknown)

        #expect(transport.calls == 1)
    }

    @Test
    func `completed ttl refresh bounds a following unknown model refresh`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 45000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-ModelsDevCache.ttlSeconds - 1),
            cacheRoot: root)
        let transport = try TrackingTransport(result: .success((
            JSONEncoder().encode(Self.fixtureCatalog()),
            Self.response(status: 200))))
        let client = ModelsDevClient(transport: transport)

        await ModelsDevPricingPipeline.refreshIfNeeded(
            now: now,
            cacheRoot: root,
            client: client)
        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["still-unknown"],
            now: now,
            cacheRoot: root,
            client: client)

        #expect(outcome == .unavailable)
        #expect(transport.calls == 1)
    }

    @Test
    func `failed ttl refresh bounds a following unknown model refresh within cooldown`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 46000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-ModelsDevCache.ttlSeconds - 1),
            cacheRoot: root)
        let transport = TrackingTransport(result: .failure(MockError.failed))
        let client = ModelsDevClient(transport: transport)

        await ModelsDevPricingPipeline.refreshIfNeeded(
            now: now,
            cacheRoot: root,
            client: client)
        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["still-unknown"],
            now: now,
            cacheRoot: root,
            client: client)

        #expect(outcome == .unavailable)
        #expect(transport.calls == 1)
    }

    @Test
    func `failed unknown model refresh bounds a following ttl refresh within cooldown`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 47000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-ModelsDevCache.ttlSeconds - 1),
            cacheRoot: root)
        let transport = TrackingTransport(result: .failure(MockError.failed))
        let client = ModelsDevClient(transport: transport)

        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["still-unknown"],
            now: now,
            cacheRoot: root,
            client: client)
        await ModelsDevPricingPipeline.refreshIfNeeded(
            now: now,
            cacheRoot: root,
            client: client)

        #expect(outcome == .unavailable)
        #expect(transport.calls == 1)
    }

    @Test
    func `ttl refresh rechecks cache freshness after coordination`() async throws {
        let root = try Self.cacheRoot()
        let now = Date(timeIntervalSince1970: 48000)
        try ModelsDevCache.save(
            catalog: Self.fixtureCatalog(),
            fetchedAt: now.addingTimeInterval(-ModelsDevCache.ttlSeconds - 1),
            cacheRoot: root)
        #expect(ModelsDevCache.load(now: now, cacheRoot: root).isStale)

        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: now, cacheRoot: root)
        let transport = TrackingTransport(result: .failure(MockError.failed))
        let cacheIsCurrent = await ModelsDevPricingPipeline.refreshStaleCache(
            now: now,
            cacheRoot: root,
            client: ModelsDevClient(transport: transport))

        #expect(cacheIsCurrent)
        #expect(transport.calls == 0)
    }

    @Test
    func `failed cache save does not report pricing available`() async throws {
        let root = URL(fileURLWithPath: "/dev/null", isDirectory: true)
        let now = Date(timeIntervalSince1970: 50000)
        let refreshed = try Data(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "gpt-new": ["input": 2, "output": 8],
            ],
            "anthropic": [
                "claude-new": ["input": 3, "output": 15],
            ],
        ]).utf8)

        let outcome = await ModelsDevPricingPipeline.refreshForUnknownModelsIfNeeded(
            providerID: "openai",
            modelIDs: ["gpt-new"],
            now: now,
            cacheRoot: root,
            client: ModelsDevClient(transport: MockTransport(
                result: .success((refreshed, Self.response(status: 200))))))

        #expect(outcome == .unavailable)
    }

    @Test(arguments: [("anthropic", "base-model@default"), ("openai", "openai/base-model-v1:0")])
    func `fallback merge treats provider aliases as canonical base models`(provider: String, alias: String) throws {
        let cachedCatalog = try Self.catalog(CostUsagePricingFixtures.catalogJSON([
            provider: [
                alias: ["input": 3, "output": 15],
            ],
        ]))
        let refreshedCatalog = try Self.catalog(CostUsagePricingFixtures.catalogJSON([
            provider: [
                "base-model": ["input": 99, "output": 100],
            ],
        ]))

        let merged = refreshedCatalog.mergingFallbackPricing(from: cachedCatalog)
        let aliasLookup = try #require(merged.pricing(
            providerID: provider,
            modelID: alias))

        #expect(aliasLookup.pricing.inputCostPerToken == 99 / 1_000_000.0)
        #expect(merged.providers[provider]?.models.count == 1)
    }

    @Test
    func `compact snapshot alias prefers snapshot pricing over base pricing`() throws {
        let catalog = try Self.catalog(CostUsagePricingFixtures.catalogJSON([
            "openai": [
                "snapshot-model": ["input": 99, "output": 100],
                "snapshot-model-20250101": ["input": 3, "output": 15],
            ],
        ]))

        let lookup = try #require(catalog.pricing(
            providerID: "openai",
            modelID: "snapshot-model@20250101"))

        #expect(lookup.pricing.inputCostPerToken == 3 / 1_000_000.0)
        #expect(lookup.normalizedModelID == "snapshot-model-20250101")
    }

    @Test
    func `fresh cache does not refresh`() async throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)
        let transport = TrackingTransport(result: .failure(MockError.failed))

        await ModelsDevPricingPipeline.refreshIfNeeded(
            now: Date(),
            cacheRoot: root,
            client: ModelsDevClient(transport: transport))

        #expect(transport.calls == 0)
    }

    @Test
    func `corrupt cache is ignored safely`() throws {
        let root = try Self.cacheRoot()
        let url = ModelsDevCache.cacheFileURL(cacheRoot: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        let load = ModelsDevCache.load(cacheRoot: root)

        #expect(load.artifact == nil)
        #expect(load.isStale)
        #expect(load.error == .invalidJSON)
    }

    @Test
    func `serves decoded catalog from memo while the file is unchanged`() throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)
        let url = ModelsDevCache.cacheFileURL(cacheRoot: root)

        // Pin a whole-second modification date so the memo key (which compares modification dates) round-trips
        // deterministically through the filesystem.
        let pinnedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)

        // Prime the in-memory memo with a successful decode.
        let primed = ModelsDevCache.load(cacheRoot: root)
        let cachedArtifact = try #require(primed.artifact)

        // Corrupt the file contents while preserving its size and modification date, so the on-disk identity
        // the memo keys on is unchanged. A re-decode would now fail; a memo hit returns the cached artifact.
        let size = try #require(
            try (FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber).intValue
        try Data(repeating: 0, count: size).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)

        let reloaded = ModelsDevCache.load(cacheRoot: root)

        #expect(reloaded.error == nil)
        #expect(reloaded.artifact == cachedArtifact)
    }

    @Test
    func `saving a new catalog invalidates the memo`() throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)
        #expect(ModelsDevCache.load(cacheRoot: root).artifact?.catalog.providers["openai"] != nil)

        // Overwriting the cache must drop the memo so the next load reflects the freshly written catalog.
        ModelsDevCache.save(catalog: ModelsDevCatalog(providers: [:]), fetchedAt: Date(), cacheRoot: root)
        let reloaded = ModelsDevCache.load(cacheRoot: root)

        #expect(reloaded.error == nil)
        #expect(reloaded.artifact?.catalog.providers.isEmpty == true)
    }

    @Test
    func `serves a failed load from memo while the file is unchanged`() throws {
        let root = try Self.cacheRoot()
        let url = ModelsDevCache.cacheFileURL(cacheRoot: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let validData = try Self.encodedArtifactData()

        // Write invalid JSON of the same size as a valid encoding, with a pinned modification date, then prime
        // the memo with the resulting failure.
        let pinnedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try Data(repeating: 0x7B, count: validData.count).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)
        #expect(ModelsDevCache.load(cacheRoot: root).error == .invalidJSON)

        // Replace the bytes with a valid encoding of identical size + modification date. A re-read would now
        // succeed, so a returned failure proves the unchanged-identity file was not read and decoded again.
        try validData.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)
        let reloaded = ModelsDevCache.load(cacheRoot: root)

        #expect(reloaded.error == .invalidJSON)
        #expect(reloaded.artifact == nil)
    }

    @Test
    func `memo invalidates when cache file size changes`() throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)
        let url = ModelsDevCache.cacheFileURL(cacheRoot: root)
        let pinnedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)
        let primed = try #require(ModelsDevCache.load(cacheRoot: root).artifact)
        let originalSize = try #require(
            try (FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber).intValue

        // Same pinned mtime, larger invalid payload: a memo keyed only on mtime would still hit.
        try Data(repeating: 0x7B, count: originalSize + 16).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)

        let reloaded = ModelsDevCache.load(cacheRoot: root)
        #expect(reloaded.artifact != primed)
        #expect(reloaded.error == .invalidJSON)
    }

    @Test
    func `memo invalidates when cache file mtime changes`() throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)
        let url = ModelsDevCache.cacheFileURL(cacheRoot: root)
        let pinnedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: url.path)
        let primed = try #require(ModelsDevCache.load(cacheRoot: root).artifact)

        let size = try #require(
            try (FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber).intValue
        try Data(repeating: 0, count: size).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_100)],
            ofItemAtPath: url.path)

        let reloaded = ModelsDevCache.load(cacheRoot: root)
        #expect(reloaded.artifact != primed)
        #expect(reloaded.error == .invalidJSON)
    }

    @Test
    func `load records one initial metadata snapshot per call`() throws {
        let root = try Self.cacheRoot()
        try ModelsDevCache.save(catalog: Self.fixtureCatalog(), fetchedAt: Date(), cacheRoot: root)
        let recorder = ModelsDevCache.MetadataReadRecorder()
        ModelsDevCache.withMetadataReadRecorderForTesting(recorder) {
            _ = ModelsDevCache.load(cacheRoot: root)
            #expect(recorder.snapshot() == 1)
            _ = ModelsDevCache.load(cacheRoot: root)
            #expect(recorder.snapshot() == 2)
        }
    }

    @Test
    func `client fetches with mock transport`() async throws {
        let data = try Self.fixtureData()
        let client = ModelsDevClient(transport: MockTransport(result: .success((data, Self.response(status: 200)))))

        let catalog = try #require(await client.fetchCatalog()).catalog

        #expect(catalog.providers["google-vertex-anthropic"]?.models["claude-sonnet-4-6"]?.cost?.input == 3.1)
    }

    @Test
    func `client reports http and json failures`() async throws {
        let data = try Self.fixtureData()
        let httpClient = ModelsDevClient(transport: MockTransport(result: .success((data, Self.response(status: 500)))))
        let jsonClient = ModelsDevClient(transport: MockTransport(
            result: .success((Data("not json".utf8), Self.response(status: 200)))))

        await #expect(throws: ModelsDevClient.Error.httpStatus(500)) {
            _ = try await httpClient.fetchCatalog()
        }
        await #expect(throws: ModelsDevClient.Error.invalidJSON) {
            _ = try await jsonClient.fetchCatalog()
        }
    }

    private static func fixtureData() throws -> Data {
        let url = try #require(Bundle.module.url(
            forResource: "models-dev-subset",
            withExtension: "json",
            subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private static func fixtureCatalog() throws -> ModelsDevCatalog {
        try JSONDecoder().decode(ModelsDevCatalog.self, from: self.fixtureData())
    }

    /// A valid `ModelsDevCacheArtifact` encoding, written the same way `ModelsDevCache.save` writes the file.
    private static func encodedArtifactData() throws -> Data {
        let artifact = try ModelsDevCacheArtifact(
            version: ModelsDevCache.artifactVersion,
            fetchedAt: Date(timeIntervalSince1970: 0),
            catalog: self.fixtureCatalog())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(artifact)
    }

    private static func catalog(_ json: String) throws -> ModelsDevCatalog {
        try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(json.utf8))
    }

    private static func cacheRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-modelsdev-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func response(status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://models.dev/api.json")!,
            statusCode: status,
            httpVersion: nil,
            headerFields: nil)!
    }
}

private enum MockError: Error {
    case failed
}

private struct MockTransport: ModelsDevHTTPTransport {
    let result: Result<(Data, URLResponse), Error>

    func data(for _: URLRequest) async throws -> (Data, URLResponse) {
        try self.result.get()
    }
}

private final class TrackingTransport: ModelsDevHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var callCount = 0
    let result: Result<(Data, URLResponse), Error>
    let delayNanoseconds: UInt64

    var calls: Int {
        self.lock.withLock { self.callCount }
    }

    init(result: Result<(Data, URLResponse), Error>, delayNanoseconds: UInt64 = 0) {
        self.result = result
        self.delayNanoseconds = delayNanoseconds
    }

    func data(for _: URLRequest) async throws -> (Data, URLResponse) {
        self.lock.withLock { self.callCount += 1 }
        if self.delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: self.delayNanoseconds)
        }
        return try self.result.get()
    }
}
