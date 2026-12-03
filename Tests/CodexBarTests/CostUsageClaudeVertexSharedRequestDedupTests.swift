import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized, CostUsageClaudeCacheFixtures())
struct CostUsageClaudeVertexSharedRequestDedupTests {
    @Test(arguments: [false, true])
    func `same file shared request counts once in the last complete rows provider`(firstVertex: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let source = try fixture.write("session.jsonl", [
            fixture.entry(vertex: firstVertex, input: 10),
            fixture.entry(vertex: !firstVertex, input: 20),
        ])

        let reports = try fixture.load()

        Self.expect(reports, claude: firstVertex ? 22 : 0, vertex: firstVertex ? 0 : 22)
        #expect(reports.totalTokens == 22)
        let range = CostUsageScanner.CostUsageDayRange(
            since: fixture.day, until: fixture.day, calendar: .current)
        for (filter, expectedCount) in [
            (CostUsageScanner.ClaudeLogProviderFilter.all, 1),
            (.excludeVertexAI, firstVertex ? 1 : 0),
            (.vertexAIOnly, firstVertex ? 0 : 1),
        ] {
            let parsed = CostUsageScanner.parseClaudeFile(
                fileURL: source,
                range: range,
                providerFilter: filter,
                modelsDevCatalog: ModelsDevCatalog(providers: [:]))
            #expect(parsed.rows.count == expectedCount)
            #expect(parsed.rows.first?.input == (expectedCount == 1 ? 20 : nil))
        }
    }

    @Test(arguments: [false, true], [nil, "", " \t\n"] as [String?])
    func `session fallback without a request keeps both providers`(crossFile: Bool, request: String?) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let claude = fixture.entry(vertex: false, request: request, session: "shared-session", input: 10)
        let vertex = fixture.entry(vertex: true, request: request, session: "shared-session", input: 20)
        if crossFile {
            _ = try fixture.write("a-claude.jsonl", [claude])
            _ = try fixture.write("z-vertex.jsonl", [vertex])
        } else {
            _ = try fixture.write("session.jsonl", [claude, vertex])
        }

        let reports = try fixture.load()

        Self.expect(reports, claude: 12, vertex: 22)
        #expect(reports.totalTokens == 34)
    }

    @Test(arguments: ["", " \t\n"])
    func `blank request ids stay provider local while non-blank still dedupe`(blank: String) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("session.jsonl", [
            fixture.entry(vertex: false, request: blank, input: 10),
            fixture.entry(vertex: true, request: blank, input: 20),
        ])

        let reports = try fixture.load()

        Self.expect(reports, claude: 12, vertex: 22)
        #expect(reports.totalTokens == 34)
    }

    @Test(arguments: [false, true], [false, true])
    func `session fallback still deduplicates within each provider`(vertex: Bool, crossFile: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let first = fixture.entry(vertex: vertex, request: nil, session: "shared-session", input: 10)
        let winner = fixture.entry(vertex: vertex, request: nil, session: "shared-session", input: 20)
        if crossFile {
            _ = try fixture.write("a-winner.jsonl", [winner])
            _ = try fixture.write("z-other.jsonl", [first])
        } else {
            _ = try fixture.write("session.jsonl", [first, winner])
        }

        let reports = try fixture.load()

        Self.expect(reports, claude: vertex ? 0 : 22, vertex: vertex ? 22 : 0)
        #expect(reports.totalTokens == 22)
    }

    @Test(arguments: [false, true])
    func `shared session and request still count once across providers`(crossFile: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let claude = fixture.entry(vertex: false, session: "shared-session", input: 10)
        let vertex = fixture.entry(vertex: true, session: "shared-session", input: 20)
        if crossFile {
            _ = try fixture.write("a-vertex.jsonl", [vertex])
            _ = try fixture.write("z-claude.jsonl", [claude])
        } else {
            _ = try fixture.write("session.jsonl", [claude, vertex])
        }

        let reports = try fixture.load()

        Self.expect(reports, claude: 0, vertex: 22)
        #expect(reports.totalTokens == 22)
    }

    @Test(arguments: [false, true])
    func `distinct message or request ids both count`(sameMessage: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("session.jsonl", [
            fixture.entry(vertex: false, message: "shared-message", request: "shared-request", input: 10),
            fixture.entry(
                vertex: true,
                message: sameMessage ? "shared-message" : "other-message",
                request: sameMessage ? "other-request" : "shared-request",
                input: 20),
        ])

        let reports = try fixture.load()

        Self.expect(reports, claude: 12, vertex: 22)
        #expect(reports.totalTokens == 34)
    }

    @Test(arguments: [0, 1, 2])
    func `missing ids retain every unkeyed row in its provider`(missing: Int) throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let message: String? = missing == 2 ? "shared-message" : nil
        let request: String? = missing == 1 ? "shared-request" : nil
        _ = try fixture.write("session.jsonl", [
            fixture.entry(vertex: false, message: message, request: request, input: 10),
            fixture.entry(vertex: true, message: message, request: request, input: 20),
            fixture.entry(vertex: false, message: message, request: request, input: 30),
            fixture.entry(vertex: true, message: message, request: request, input: 40),
        ])

        let reports = try fixture.load()

        Self.expect(reports, claude: 44, vertex: 64)
        #expect(reports.totalTokens == 108)
    }

    @Test(arguments: [false, true], [false, true])
    func `complete streaming row wins in its provider regardless of line order`(
        finalVertex: Bool,
        finalLast: Bool) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let partial = fixture.entry(vertex: !finalVertex, input: 900, incomplete: true)
        let final = fixture.entry(vertex: finalVertex, input: 20)
        _ = try fixture.write("session.jsonl", finalLast ? [partial, final] : [final, partial])

        let reports = try fixture.load()

        Self.expect(reports, claude: finalVertex ? 0 : 22, vertex: finalVertex ? 22 : 0)
        #expect(reports.totalTokens == 22)
        let winning = finalVertex ? reports.vertex : reports.claude
        let losing = finalVertex ? reports.claude : reports.vertex
        #expect(losing.data.isEmpty)
        #expect(winning.data.first?.incompleteRequestCount == 0)
    }

    @Test(arguments: [false, true])
    func `cross file parent beats an opposite provider subagent even when its path sorts later`(
        parentVertex: Bool) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("a-session/subagents/agent.jsonl", [
            fixture.entry(vertex: !parentVertex, input: 900),
        ])
        _ = try fixture.write("z-parent.jsonl", [fixture.entry(vertex: parentVertex, input: 20)])

        let reports = try fixture.load()

        Self.expect(reports, claude: parentVertex ? 0 : 22, vertex: parentVertex ? 22 : 0)
        #expect(reports.totalTokens == 22)
    }

    @Test(arguments: [false, true])
    func `opposite provider append supersedes the cached row and matches a cold rescan`(
        initialVertex: Bool) throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let source = try fixture.write("session.jsonl", [fixture.entry(vertex: initialVertex, input: 10)])
        let original = try fixture.load()
        Self.expect(original, claude: initialVertex ? 0 : 12, vertex: initialVertex ? 12 : 0)
        let handle = try FileHandle(forWritingTo: source)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(fixture.env.jsonl([
            fixture.entry(vertex: !initialVertex, input: 20),
        ]).utf8))
        try handle.close()

        let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
        let appended = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
            try fixture.load(cycle: 1)
        }

        #expect(recorder.snapshot().incrementalTranscriptParses == 2)
        Self.expect(appended, claude: initialVertex ? 22 : 0, vertex: initialVertex ? 0 : 22)
        #expect(appended.totalTokens == 22)
        let cold = try fixture.load(
            cycle: 2,
            cacheRoot: fixture.env.root.appendingPathComponent("cold-oracle"),
            forceRescan: true)
        for (actual, expected) in [(appended.claude, cold.claude), (appended.vertex, cold.vertex)] {
            #expect(actual.data == expected.data)
            #expect(actual.summary == expected.summary)
            #expect(actual.hourly == expected.hourly)
            #expect(actual.quotaSlices == expected.quotaSlices)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func `fetcher keeps an empty Vertex projection when Claude wins every shared request`(
        crossFile: Bool,
        appendAfterScan: Bool) async throws
    {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        let vertex = fixture.entry(vertex: true, input: 10)
        let claude = fixture.entry(vertex: false, input: 20)
        let distinct = fixture.entry(vertex: false, request: "distinct-request", input: 30)
        let source = try fixture.write(crossFile ? "z-vertex.jsonl" : "session.jsonl", [vertex])
        if appendAfterScan {
            let initial = try await fixture.fetch(provider: .vertexai, cycle: 0)
            #expect(initial.last30DaysTokens == 12)
        }
        if crossFile {
            _ = try fixture.write("a-claude.jsonl", [claude, distinct])
        } else {
            let handle = try FileHandle(forWritingTo: source)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(fixture.env.jsonl([claude, distinct]).utf8))
            try handle.close()
        }

        let expectProjection: @Sendable (Int) async throws -> Void = { cycle in
            let vertexSnapshot = try await fixture.fetch(provider: .vertexai, cycle: cycle)
            let claudeSnapshot = try await fixture.fetch(provider: .claude, cycle: cycle)
            #expect(vertexSnapshot.daily.isEmpty)
            #expect((vertexSnapshot.last30DaysTokens ?? 0) == 0)
            #expect(claudeSnapshot.last30DaysTokens == 54)
            #expect((vertexSnapshot.last30DaysTokens ?? 0) + (claudeSnapshot.last30DaysTokens ?? 0) == 54)
        }
        for cycle in 1...2 {
            try await expectProjection(cycle)
        }
        try await CostUsageClaudeCacheIO.withIsolatedCachesForTesting {
            try await expectProjection(3)
        }
    }

    /// The fetcher retries an empty Vertex report with the `.all` filter, but the daily loader scopes Vertex back to
    /// Vertex rows. Without that scoping the retry would report every Claude request under both providers.
    @Test
    func `fetcher never imports Claude rows into an empty Vertex report`() async throws {
        let fixture = try Fixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write("session.jsonl", [
            fixture.entry(vertex: false, input: 20),
            fixture.entry(vertex: false, request: "distinct-request", input: 30),
        ])

        for cycle in 0...1 {
            let vertex = try await fixture.fetch(provider: .vertexai, cycle: cycle)
            let claude = try await fixture.fetch(provider: .claude, cycle: cycle)
            #expect(vertex.daily.isEmpty)
            #expect((vertex.last30DaysTokens ?? 0) == 0)
            #expect(claude.last30DaysTokens == 54)
        }
    }

    private static func expect(_ reports: Reports, claude: Int, vertex: Int) {
        #expect((reports.claude.summary?.totalTokens ?? 0) == claude)
        #expect((reports.vertex.summary?.totalTokens ?? 0) == vertex)
    }

    private struct Reports {
        let claude: CostUsageDailyReport
        let vertex: CostUsageDailyReport

        var totalTokens: Int {
            (self.claude.summary?.totalTokens ?? 0) + (self.vertex.summary?.totalTokens ?? 0)
        }
    }

    private struct Fixture {
        let env: CostUsageTestEnvironment
        let day: Date

        init() throws {
            let env = try CostUsageTestEnvironment()
            self.env = env
            self.day = try env.makeLocalNoon(year: 2026, month: 9, day: 30)
        }

        func entry(
            vertex: Bool,
            message: String? = "shared-message",
            request: String? = "shared-request",
            session: String? = nil,
            input: Int,
            incomplete: Bool = false) -> [String: Any]
        {
            var payload: [String: Any] = [
                "model": "claude-sonnet-4-20250514",
                "usage": ["input_tokens": input, "output_tokens": incomplete ? 0 : 2],
            ]
            if let message { payload["id"] = message }
            if incomplete { payload["stop_reason"] = NSNull() }
            var object: [String: Any] = [
                "type": "assistant", "timestamp": self.env.isoString(for: self.day), "message": payload,
            ]
            if let request { object["requestId"] = request }
            if let session { object["sessionId"] = session }
            if vertex { object["metadata"] = ["provider": "vertex"] }
            return object
        }

        func write(_ path: String, _ entries: [[String: Any]]) throws -> URL {
            try self.env.writeClaudeProjectFile(relativePath: path, contents: self.env.jsonl(entries))
        }

        func fetch(provider: UsageProvider, cycle: Int) async throws -> CostUsageTokenSnapshot {
            var options = CostUsageScanner.Options(
                claudeProjectsRoots: [self.env.claudeProjectsRoot],
                cacheRoot: self.env.cacheRoot)
            options.refreshMinIntervalSeconds = 0
            return try await CostUsageFetcher.loadTokenSnapshot(
                provider: provider,
                environment: ["HOME": self.env.root.path],
                now: self.day.addingTimeInterval(Double(cycle * 900)),
                historyDays: 1,
                allowPricingRefresh: false,
                refreshPricingInBackground: false,
                includePiSessions: false,
                scannerOptions: options)
        }

        func load(cycle: Int = 0, cacheRoot: URL? = nil, forceRescan: Bool = false) throws -> Reports {
            func report(
                provider: UsageProvider,
                filter: CostUsageScanner.ClaudeLogProviderFilter) throws -> CostUsageDailyReport
            {
                var options = CostUsageScanner.Options(
                    claudeProjectsRoots: [self.env.claudeProjectsRoot],
                    cacheRoot: cacheRoot ?? self.env.cacheRoot)
                options.claudeLogProviderFilter = filter
                options.refreshMinIntervalSeconds = 0
                options.forceRescan = forceRescan
                return try CostUsageScanner.loadDailyReportCancellable(
                    provider: provider,
                    since: self.day,
                    until: self.day,
                    now: self.day.addingTimeInterval(Double(cycle * 900)),
                    options: options,
                    reportContext: .regular,
                    checkCancellation: nil)
            }
            return try Reports(
                claude: report(provider: .claude, filter: .excludeVertexAI),
                vertex: report(provider: .vertexai, filter: .vertexAIOnly))
        }
    }
}
