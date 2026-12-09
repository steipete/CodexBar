import Testing
@testable import CodexBarCore

struct ProviderPluginCacheCostTests {
    @Test(arguments: ProviderPluginTransportTests.engines)
    func `cache subsets become disjoint buckets without changing totals`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine, fields: "cacheReadTokens: 60, cacheWriteTokens: 10,")
        let day = try #require(usage.costUsage?.daily.first)
        #expect(day.inputTokens == 30)
        #expect(day.cacheReadTokens == 60)
        #expect(day.cacheCreationTokens == 10)
        #expect(day.totalTokens == 120)
        #expect(usage.costUsage?.last30DaysTokens == 120)
        let model = try #require(day.modelBreakdowns?.first)
        #expect(model.inputTokens == 30)
        #expect(model.cacheReadTokens == 60)
        #expect(model.cacheCreationTokens == 10)
        #expect(model.totalTokens == 120)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `cache buckets aggregate across rows and models without shrinking totals`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(
            engine,
            fields: "cacheReadTokens: 60, cacheWriteTokens: 10,",
            additionalEntries: """
            ,{date: '2026-12-03', inputTokens: 50, outputTokens: 5, requests: 1, cost: 0,
              model: 'example-model', cacheReadTokens: 20}
            ,{date: '2026-12-03', inputTokens: 10, outputTokens: 5, requests: 1, cost: 0,
              model: 'other-model', cacheWriteTokens: 0}
            """)
        let day = try #require(usage.costUsage?.daily.first)
        #expect(day.inputTokens == 70)
        #expect(day.cacheReadTokens == 80)
        #expect(day.cacheCreationTokens == 10)
        #expect(day.totalTokens == 190)
        #expect(usage.costUsage?.last30DaysTokens == 190)
        let model = try #require(day.modelBreakdowns?.first { $0.modelName == "example-model" })
        #expect(model.inputTokens == 60)
        #expect(model.totalTokens == 175)
        let other = try #require(day.modelBreakdowns?.first { $0.modelName == "other-model" })
        #expect(other.cacheReadTokens == nil)
        #expect(other.cacheCreationTokens == 0)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `omitted cache counters remain unknown and explicit zero remains known`(
        engine: ProviderPluginEngineKind) async throws
    {
        let unknown = try await Self.fetch(engine, fields: "cacheReadTokens: null,")
        let day = try #require(unknown.costUsage?.daily.first)
        #expect(day.inputTokens == 100)
        #expect(day.cacheReadTokens == nil)
        #expect(day.cacheCreationTokens == nil)
        #expect(day.totalTokens == 120)
        let zero = try await Self.fetch(engine, fields: "cacheReadTokens: 0, cacheWriteTokens: 0,")
        #expect(zero.costUsage?.daily.first?.cacheReadTokens == 0)
        #expect(zero.costUsage?.daily.first?.cacheCreationTokens == 0)
        #expect(zero.costUsage?.last30DaysTokens == 120)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `invalid cache counters reject the result`(engine: ProviderPluginEngineKind) async throws {
        for fields in [
            "cacheReadTokens: -1,", "cacheWriteTokens: -1,",
            "cacheReadTokens: 0.5,", "cacheWriteTokens: 0.5,",
            "cacheReadTokens: 101,", "cacheReadTokens: 60, cacheWriteTokens: 41,",
            "cacheReadTokens: Infinity,", "cacheWriteTokens: '1',",
        ] {
            await #expect(throws: ProviderPluginError.self) { try await Self.fetch(engine, fields: fields) }
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        fields: String,
        additionalEntries: String = "") async throws -> UsageSnapshot
    {
        let runtime = try ProviderPluginTransportTests.runtime(engine, body: """
        return {costUsage: {currency: 'USD', historyDays: 1, windowEnd: '2026-12-03', entries: [
          {date: '2026-12-03', inputTokens: 100, outputTokens: 20, requests: 1, cost: 0,
           model: 'example-model', \(fields)}\(additionalEntries)
        ]}};
        """)
        return try await runtime.fetchUsage()
    }
}
