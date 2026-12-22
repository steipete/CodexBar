import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageCacheSavingsTests {
    @Test
    func `missing Claude cache duration remains unknown in retained requests`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        let file = env.root.appendingPathComponent("session.jsonl")
        try env.jsonl([[
            "type": "assistant", "timestamp": env.isoString(for: day),
            "message": ["id": "message", "model": "claude-sonnet-4-5", "usage": [
                "input_tokens": 10, "cache_creation_input_tokens": 100, "output_tokens": 10,
            ]],
        ]]).write(to: file, atomically: true, encoding: .utf8)
        let result = try CostUsageScanner.parseClaudeFileCancellable(
            fileURL: file,
            range: .init(since: day, until: day, calendar: .current),
            providerFilter: .all,
            pricingResolver: .init(catalog: .init(providers: [:])))
        #expect(result.rows.count == 1)
        #expect(result.rows.first?.cacheCreate1h == nil)
    }
}

extension CostUsageCacheSavingsTests {
    private func row(
        read: Int = 0,
        write: Int = 0,
        oneHour: Int? = 0,
        unknown: Int = 0,
        model: String = "claude-sonnet-4-5-20250929") -> CostUsageScanner.ClaudeUsageRow
    {
        CostUsageScanner.ClaudeUsageRow(
            dayKey: "2026-09-20",
            model: model,
            sessionId: "synthetic-session",
            messageId: "message",
            requestId: "request",
            timestampUnixMs: nil,
            isSidechain: false,
            pathRole: .parent,
            input: 10,
            cacheRead: read,
            cacheCreate: write,
            cacheCreate1h: oneHour,
            output: 20,
            costNanos: 0,
            costPriced: false,
            isIncomplete: nil,
            cacheCreateUnknown: unknown)
    }

    @Test
    func `partial duration metadata retains exactly the unknown write remainder`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        let file = env.root.appendingPathComponent("partial.jsonl")
        try env.jsonl([[
            "type": "assistant", "timestamp": env.isoString(for: day),
            "message": ["id": "message", "model": "claude-sonnet-4-5", "usage": [
                "input_tokens": 10, "output_tokens": 10, "cache_creation_input_tokens": 100,
                "cache_creation": ["ephemeral_5m_input_tokens": 20, "ephemeral_1h_input_tokens": 30],
            ]],
        ]]).write(to: file, atomically: true, encoding: .utf8)
        let resolver = CostUsagePricing.ClaudeResolver(catalog: .init(providers: [:]))
        let parsed = try CostUsageScanner.parseClaudeFileCancellable(
            fileURL: file, range: .init(since: day, until: day), providerFilter: .all, pricingResolver: resolver)
        let retained = try #require(parsed.rows.first)
        #expect(retained.cacheCreate1h == 30)
        #expect(retained.cacheCreateUnknown == 50)
        let roundTrip = try JSONDecoder().decode(
            CostUsageScanner.ClaudeUsageRow.self, from: JSONEncoder().encode(retained))
        #expect(roundTrip == retained)
        let ordinaryCost = try #require(resolver.costUSD(
            model: retained.model,
            inputTokens: 10,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 100,
            cacheCreationInputTokens1h: 30,
            outputTokens: 10))
        #expect(abs(Double(retained.costNanos) / 1e9 - ordinaryCost) < 1e-9)
    }

    @Test
    func `unknown writes use only their conservative premium and preserve negative savings`() {
        let resolver = CostUsagePricing.ClaudeResolver(catalog: .init(providers: [:]))
        let mixed = CostUsageScanner.claudeCacheSavings(
            row: self.row(read: 1000, write: 100, oneHour: 20, unknown: 30), pricingResolver: resolver)
        // 50 five-minute + 20 one-hour + 30 unknown writes; only the unknown 30 use the conservative rate.
        #expect(abs(mixed.savedUSD - 0.0025125) < 1e-12)
        #expect(mixed.hasUnknownWriteDuration)
        #expect(!mixed.isPartial)
        let writes = CostUsageScanner.claudeCacheSavings(
            row: self.row(write: 1000, oneHour: nil, unknown: 1000), pricingResolver: resolver)
        #expect(abs(writes.savedUSD + 0.003) < 1e-12)
        #expect(writes.isDisplayable)
        let unknown = CostUsageScanner.claudeCacheSavings(
            row: self.row(read: 1000, model: "example-unpriced"), pricingResolver: resolver)
        #expect(unknown.isPartial)
        #expect(!unknown.isDisplayable)
    }

    @Test
    func `missing cache tariffs do not become a known zero saving`() throws {
        let catalog = try CostUsageClaudeResolverTests.simpleCatalog(["claude-test-no-cache-tariff": 3])
        let result = CostUsageScanner.claudeCacheSavings(
            row: self.row(read: 100, model: "claude-test-no-cache-tariff"), pricingResolver: .init(catalog: catalog))
        #expect(result.isPartial)
        #expect(!result.isDisplayable)
        #expect(result.pricedCostUSD == 0)
    }

    @Test
    func `counterfactual prices each request across the long-context threshold`() {
        let resolver = CostUsagePricing.ClaudeResolver(catalog: .init(providers: [:]))
        let first = self.row(read: 150_000)
        let second = self.row(read: 150_000)
        var savings = CostUsageScanner.claudeCacheSavings(row: first, pricingResolver: resolver)
        savings.merge(CostUsageScanner.claudeCacheSavings(row: second, pricingResolver: resolver))
        // Two ordinary-context requests must not become one >200K long-context request.
        #expect(abs(savings.savedUSD - 0.81) < 1e-12)
        #expect(abs(savings.pricedCostUSD - 0.09066) < 1e-12)
    }

    @Test
    func `daily merges retain the API-priced cohort and exclude vendor amounts`() throws {
        var priced = CostUsageDailyReport.Entry(
            date: "2026-09-20",
            inputTokens: 100,
            outputTokens: 0,
            totalTokens: 100,
            costUSD: 2,
            modelsUsed: nil,
            modelBreakdowns: nil)
        var savings = CostUsageCacheSavings()
        savings.add(actual: 2, baseline: 20, hasCache: true)
        priced.cacheSavings = savings
        let retained = CostUsageCodexPreviousReport.Entry(priced)
        let restored = try JSONDecoder().decode(
            CostUsageCodexPreviousReport.Entry.self, from: JSONEncoder().encode(retained))
        #expect(restored.dailyReportValue.cacheSavings == savings)
        let vendor = CostUsageDailyReport.Entry(
            date: "2026-09-20",
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: nil,
            costUSD: 900,
            modelsUsed: nil,
            modelBreakdowns: nil)
        let report = CostUsageDailyReport.merged([
            .init(data: [priced], summary: nil), .init(data: [vendor], summary: nil),
        ])
        let decoded = try JSONDecoder().decode(CostUsageDailyReport.self, from: JSONEncoder().encode(report))
        let result = try #require(decoded.data.first?.cacheSavings)
        #expect(result.savedUSD == 18)
        #expect(result.pricedCostUSD == 2)
        #expect(result.isPartial)
        #expect(decoded.data.first?.costUSD == 902)
    }

    @Test
    func `overflow hides only the optional counterfactual and remains encodable`() throws {
        var savings = CostUsageCacheSavings()
        savings.add(actual: .greatestFiniteMagnitude, baseline: .greatestFiniteMagnitude, hasCache: true)
        savings.merge(savings)
        #expect(!savings.isDisplayable)
        #expect(savings.isPartial)
        let restored = try JSONDecoder().decode(CostUsageCacheSavings.self, from: JSONEncoder().encode(savings))
        #expect(!restored.isDisplayable)
    }

    @Test
    func `Codex savings exclude vendor amounts included requests and legacy aggregate rows`() {
        let catalog = ModelsDevCatalog(providers: [:])
        let pricing = CostUsageScanner.CodexReportDayPricingContext(
            rowsByDayModel: [:],
            unresolvedRowGroups: [],
            modeOwnershipMismatchGroups: [],
            requestPricingEvidenceGroups: [],
            incompletePricingEvidenceGroups: [],
            authoritativeCostEvidenceGroups: [],
            priorityTurns: [:],
            modelsDevCatalog: catalog,
            modelsDevCacheRoot: nil,
            customPricing: .empty,
            pricingResolver: .init(catalog: catalog))
        let request = CostUsageScanner.CodexUsageRow(
            day: "2026-09-20",
            model: "gpt-5",
            turnID: nil,
            eventIndex: 1,
            input: 1000,
            cached: 900,
            output: 100)
        var vendor = request
        vendor.knownCostNanos = 1
        var included = request
        included.isIncludedInPlan = true
        let legacy = CostUsageScanner.CodexUsageRow(
            day: request.day,
            model: request.model,
            turnID: nil,
            eventIndex: nil,
            input: 1000,
            cached: 900,
            output: 100)
        var result = CostUsageCacheSavings()
        for row in [request, vendor, included, legacy] {
            result.merge(CostUsageScanner.codexCacheSavings(row: row, pricing: pricing))
        }
        #expect(abs(result.savedUSD - 0.0010125) < 1e-12)
        #expect(abs(result.pricedCostUSD - 0.0012375) < 1e-12)
        #expect(result.isPartial)
    }
}

extension CostUsageCacheSavingsTests {
    @Test
    func `native report deduplicates cache savings and preserves them across restart without changing cost`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        let request: [String: Any] = [
            "type": "assistant", "timestamp": env.isoString(for: day), "requestId": "request",
            "message": ["id": "message", "model": "claude-sonnet-4-5", "usage": [
                "input_tokens": 10, "output_tokens": 20, "cache_read_input_tokens": 1000,
                "cache_creation_input_tokens": 100,
                "cache_creation": ["ephemeral_5m_input_tokens": 50, "ephemeral_1h_input_tokens": 20],
            ]],
        ]
        try env.jsonl([request, request]).write(
            to: env.claudeProjectsRoot.appendingPathComponent("first.jsonl"), atomically: true, encoding: .utf8)
        try env.jsonl([request]).write(
            to: env.claudeProjectsRoot.appendingPathComponent("copy.jsonl"), atomically: true, encoding: .utf8)
        let options = CostUsageScanner.Options(claudeProjectsRoots: [env.claudeProjectsRoot], cacheRoot: env.cacheRoot)
        let report = try CostUsageScanner.loadDailyReportCancellable(
            provider: .claude, since: day, until: day, now: day, options: options, checkCancellation: nil)
        #expect(try abs(#require(report.summary?.totalCostUSD) - 0.00105) < 1e-12)
        let savings = try #require(report.data.first?.cacheSavings)
        #expect(abs(savings.savedUSD - 0.0025125) < 1e-12)
        #expect(abs(savings.pricedCostUSD - 0.0011175) < 1e-12)
        #expect(savings.hasUnknownWriteDuration)
        CostUsageScanner.evictClaudeReportMemoForTesting(provider: .claude, cacheRoot: env.cacheRoot)
        let work = CostUsageScanner.ClaudeScanWorkRecorder()
        let restored = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
            try CostUsageScanner.loadDailyReportCancellable(
                provider: .claude, since: day, until: day, now: day, options: options, checkCancellation: nil)
        }
        #expect(restored.data == report.data)
        #expect(work.snapshot().transcriptParses == 0)
    }
}
