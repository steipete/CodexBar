import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageScannerClaudeRegressionTests {
    @Test
    func `parseClaudeFile counts assistant usage on lines larger than 512 KB`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 21)
        // A Write tool call with a large file body pushes one assistant line past the old 512 KB cap.
        let largeInput = String(repeating: "x", count: 600 * 1024)
        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/large-tool-input.jsonl",
            contents: env.jsonl([
                [
                    "type": "assistant",
                    "timestamp": env.isoString(for: day),
                    "sessionId": "large-session",
                    "requestId": "req_large",
                    "isSidechain": false,
                    "message": [
                        "id": "msg_large",
                        "model": "claude-sonnet-4-20250514",
                        "content": [["type": "tool_use", "name": "Write", "input": ["content": largeInput]]],
                        "usage": [
                            "input_tokens": 40,
                            "cache_creation_input_tokens": 0,
                            "cache_read_input_tokens": 0,
                            "output_tokens": 9000,
                        ],
                    ],
                ],
            ]))

        let parsed = CostUsageScanner.parseClaudeFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            providerFilter: .all,
            modelsDevCacheRoot: env.cacheRoot)

        #expect(parsed.rows.count == 1)
        #expect(parsed.rows.first?.output == 9000)
    }

    @Test
    func `parseClaudeFile snapshots keep the last streaming chunk`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 21)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/parse-stream-last.jsonl",
            contents: env.jsonl([
                CostUsageLogFixture.claude(
                    timestamp: iso0,
                    model: "claude-sonnet-4-20250514",
                    usage: (input: 50, cacheCreation: 5, cacheRead: 0, output: 7),
                    messageID: "msg_parse_stream",
                    requestID: "req_parse_stream",
                    sessionID: "parse-session",
                    isSidechain: false),
                CostUsageLogFixture.claude(
                    timestamp: iso1,
                    model: "claude-sonnet-4-20250514",
                    usage: (input: 50, cacheCreation: 5, cacheRead: 0, output: 19),
                    messageID: "msg_parse_stream",
                    requestID: "req_parse_stream",
                    sessionID: "parse-session",
                    isSidechain: false),
            ]))

        let parsed = CostUsageScanner.parseClaudeFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            providerFilter: .all,
            modelsDevCacheRoot: env.cacheRoot)

        #expect(parsed.rows.count == 1)
        #expect(parsed.rows[0].sessionId == "parse-session")
        #expect(parsed.rows[0].messageId == CostUsageIdentity.compact("msg_parse_stream"))
        #expect(parsed.rows[0].requestId == CostUsageIdentity.compact("req_parse_stream"))
        #expect(parsed.rows[0].output == 19)
    }

    @Test
    func `claude proxy usage keeps the last chunk across refreshes`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 21)

        func chunk(output: Int) -> [String: Any] {
            CostUsageLogFixture.claude(
                timestamp: env.isoString(for: day.addingTimeInterval(Double(output))),
                model: "claude-sonnet-4-20250514",
                usage: (input: 50, cacheCreation: nil, cacheRead: 100, output: output),
                messageID: "resp_proxy",
                sessionID: "proxy-session")
        }

        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/proxy-session.jsonl",
            contents: env.jsonl([chunk(output: 7), chunk(output: 19), chunk(output: 19)]))
        let options = env.claudeOptions()

        let firstReport = CostUsageScanner.loadDailyReport(
            provider: .claude, since: day, until: day, now: day, options: options)
        let first = try #require(firstReport.data.first)
        #expect(first.inputTokens == 50)
        #expect(first.cacheReadTokens == 100)
        #expect(first.outputTokens == 19)
        #expect(first.totalTokens == 169)
        #expect(try abs(#require(first.costUSD) - 0.000465) < 0.000000001)

        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(env.jsonl([chunk(output: 31), chunk(output: 31)]).utf8))
        try handle.close()

        let secondReport = CostUsageScanner.loadDailyReport(
            provider: .claude, since: day, until: day, now: day.addingTimeInterval(60), options: options)
        let second = try #require(secondReport.data.first)
        #expect(second.inputTokens == 50)
        #expect(second.cacheReadTokens == 100)
        #expect(second.outputTokens == 31)
        #expect(second.totalTokens == 181)
        #expect(try abs(#require(second.costUSD) - 0.000645) < 0.000000001)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/proxy-session/subagents/agent-copy.jsonl",
            contents: env.jsonl([chunk(output: 31)]))
        let copiedReport = CostUsageScanner.loadDailyReport(
            provider: .claude, since: day, until: day, now: day.addingTimeInterval(120), options: options)
        #expect(copiedReport.summary?.totalTokens == 181)
    }

    @Test
    func `parseClaudeFile snapshots keep missing id rows distinct`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 21)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/parse-missing-ids.jsonl",
            contents: env.jsonl([
                CostUsageLogFixture.claude(
                    timestamp: iso0,
                    model: "claude-sonnet-4-20250514",
                    usage: (input: 11, cacheCreation: 0, cacheRead: 0, output: 3)),
                CostUsageLogFixture.claude(
                    timestamp: iso1,
                    model: "claude-sonnet-4-20250514",
                    usage: (input: 13, cacheCreation: 0, cacheRead: 0, output: 5)),
            ]))

        let parsed = CostUsageScanner.parseClaudeFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            providerFilter: .all,
            modelsDevCacheRoot: env.cacheRoot)

        #expect(parsed.rows.count == 2)
        #expect(parsed.rows.map(\.input).sorted() == [11, 13])
        #expect(parsed.rows.allSatisfy { $0.messageId == nil && $0.requestId == nil })
    }

    // #1210: absent built-in pricing previously left the Opus 4.8 issue row unpriced.
    @Test(arguments: [("claude-opus-4-7", 4, 23), ("claude-opus-4-8", 5, 29)])
    func `claude opus issue rows get priced`(model: String, month: Int, dayOfMonth: Int) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: month, day: dayOfMonth)
        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(model).jsonl",
            contents: env.jsonl([
                [
                    "message": [
                        "model": model,
                        "id": "msg_01NrvWoSMk2Eig6vkCgyRZqc",
                        "type": "message",
                        "role": "assistant",
                        "usage": [
                            "input_tokens": 6,
                            "cache_creation_input_tokens": 1389,
                            "cache_read_input_tokens": 50352,
                            "output_tokens": 3922,
                        ],
                    ],
                    "requestId": "req_011CaLLcFQD712ZnCTxHFk71",
                    "type": "assistant",
                    "timestamp": String(format: "2026-%02d-%02dT07:51:34.428Z", month, dayOfMonth),
                    "sessionId": "39d4b923-8273-4c35-ad9c-e098395286f1",
                ],
            ]))

        let parsed = CostUsageScanner.parseClaudeFile(
            fileURL: fileURL,
            range: CostUsageScanner.CostUsageDayRange(since: day, until: day),
            providerFilter: .all,
            modelsDevCacheRoot: env.cacheRoot)

        #expect(parsed.rows.count == 1)
        #expect(parsed.rows[0].model == model)
        #expect(parsed.rows[0].input == 6)
        #expect(parsed.rows[0].cacheCreate == 1389)
        #expect(parsed.rows[0].cacheRead == 50352)
        #expect(parsed.rows[0].output == 3922)

        let expected = 0.13193725
        #expect(abs((Double(parsed.rows[0].costNanos) / 1_000_000_000) - expected) < 0.000000001)
    }

    @Test
    func `claude streaming keeps the last cumulative chunk`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 21)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))

        let model = "claude-sonnet-4-20250514"
        let sessionId = "session-stream-last-wins"
        let messageId = "msg_stream_last_wins"
        let requestId = "req_stream_last_wins"

        let chunk1: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso0,
            model: model,
            usage: (input: 120, cacheCreation: 10, cacheRead: 5, output: 12),
            messageID: messageId,
            requestID: requestId,
            sessionID: sessionId,
            isSidechain: false)
        let chunk2: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso1,
            model: model,
            usage: (input: 120, cacheCreation: 10, cacheRead: 5, output: 48),
            messageID: messageId,
            requestID: requestId,
            sessionID: sessionId,
            isSidechain: false)
        let chunk3: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso2,
            model: model,
            usage: (input: 120, cacheCreation: 10, cacheRead: 5, output: 90),
            messageID: messageId,
            requestID: requestId,
            sessionID: sessionId,
            isSidechain: false)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/stream-last-wins.jsonl",
            contents: env.jsonl([chunk1, chunk2, chunk3]))

        let options = env.claudeOptions()

        let report = env.dailyReport(provider: .claude, day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 120)
        #expect(report.data[0].cacheCreationTokens == 10)
        #expect(report.data[0].cacheReadTokens == 5)
        #expect(report.data[0].outputTokens == 90)
        #expect(report.data[0].totalTokens == 225)
    }

    @Test
    func `claude cross file dedup prefers parent and keeps unique sidechain rows`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 22)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let iso3 = env.isoString(for: day.addingTimeInterval(3))

        let model = "claude-sonnet-4-20250514"
        let sessionId = "session-cross-file"

        let parentOverlap: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso0,
            model: model,
            usage: (input: 100, cacheCreation: 20, cacheRead: 10, output: 30),
            messageID: "msg_overlap",
            requestID: "req_overlap",
            sessionID: sessionId,
            isSidechain: false)
        let compactOverlap: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso1,
            model: model,
            usage: (input: 100, cacheCreation: 20, cacheRead: 10, output: 30),
            messageID: "msg_overlap",
            requestID: "req_overlap",
            sessionID: sessionId,
            isSidechain: true)
        let nonCompactOverlap: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso2,
            model: model,
            usage: (input: 100, cacheCreation: 20, cacheRead: 10, output: 30),
            messageID: "msg_overlap",
            requestID: "req_overlap",
            sessionID: sessionId,
            isSidechain: true)
        let uniqueSidechain: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso3,
            model: model,
            usage: (input: 70, cacheCreation: 5, cacheRead: 0, output: 20),
            messageID: "msg_unique_sidechain",
            requestID: "req_unique_sidechain",
            sessionID: sessionId,
            isSidechain: true)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId).jsonl",
            contents: env.jsonl([parentOverlap]))
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId)/subagents/agent-acompact-overlap.jsonl",
            contents: env.jsonl([compactOverlap]))
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId)/subagents/agent-aside_question-overlap.jsonl",
            contents: env.jsonl([nonCompactOverlap, uniqueSidechain]))

        let options = env.claudeOptions()

        let report = env.dailyReport(provider: .claude, day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 170)
        #expect(report.data[0].cacheCreationTokens == 25)
        #expect(report.data[0].cacheReadTokens == 10)
        #expect(report.data[0].outputTokens == 50)
        #expect(report.data[0].totalTokens == 255)
    }

    @Test
    func `claude forked transcript history dedups globally while new fork rows count`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 22)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let model = "claude-sonnet-4-20250514"

        let copiedHistoryInOriginal: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "sessionId": "session-original",
            "requestId": "req_copied_history",
            "isSidechain": false,
            "uuid": "assistant-uuid-copied",
            "parentUuid": "parent-uuid-copied",
            "message": [
                "id": "msg_copied_history",
                "model": model,
                "usage": [
                    "input_tokens": 100,
                    "cache_creation_input_tokens": 20,
                    "cache_read_input_tokens": 10,
                    "output_tokens": 30,
                ],
            ],
        ]
        var copiedHistoryInFork = copiedHistoryInOriginal
        copiedHistoryInFork["sessionId"] = "session-fork"

        let originalContinuation: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso1,
            model: model,
            usage: (input: 40, cacheCreation: 0, cacheRead: 0, output: 10),
            messageID: "msg_original_new",
            requestID: "req_original_new",
            sessionID: "session-original",
            isSidechain: false)
        let forkContinuation: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso2,
            model: model,
            usage: (input: 70, cacheCreation: 5, cacheRead: 0, output: 20),
            messageID: "msg_fork_new",
            requestID: "req_fork_new",
            sessionID: "session-fork",
            isSidechain: false)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-original.jsonl",
            contents: env.jsonl([copiedHistoryInOriginal, originalContinuation]))
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-fork.jsonl",
            contents: env.jsonl([copiedHistoryInFork, forkContinuation]))

        let options = env.claudeOptions()

        let report = env.dailyReport(provider: .claude, day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 210)
        #expect(report.data[0].cacheCreationTokens == 25)
        #expect(report.data[0].cacheReadTokens == 10)
        #expect(report.data[0].outputTokens == 60)
        #expect(report.data[0].totalTokens == 305)
    }

    @Test
    func `claude cross file dedup uses stable path order for same rank sidechains`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 23)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"
        let sessionId = "session-sidechain-path-order"

        let firstSidechain: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso0,
            model: model,
            usage: (input: 10, cacheCreation: 0, cacheRead: 0, output: 1),
            messageID: "msg_path_order",
            requestID: "req_path_order",
            sessionID: sessionId,
            isSidechain: true)
        let secondSidechain: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso1,
            model: model,
            usage: (input: 999, cacheCreation: 0, cacheRead: 0, output: 999),
            messageID: "msg_path_order",
            requestID: "req_path_order",
            sessionID: sessionId,
            isSidechain: true)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId)/subagents/agent-a-first.jsonl",
            contents: env.jsonl([firstSidechain]))
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId)/subagents/agent-b-second.jsonl",
            contents: env.jsonl([secondSidechain]))

        let options = env.claudeOptions()

        let report = env.dailyReport(provider: .claude, day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 10)
        #expect(report.data[0].outputTokens == 1)
        #expect(report.data[0].totalTokens == 11)
    }

    @Test
    func `claude cross file dedup uses provider ids when session id is missing`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 23)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"

        let missingSession: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso0,
            model: model,
            usage: (input: 10, cacheCreation: 0, cacheRead: 0, output: 1),
            messageID: "msg_shared",
            requestID: "req_shared",
            isSidechain: false)
        let sessionScoped: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso1,
            model: model,
            usage: (input: 20, cacheCreation: 0, cacheRead: 0, output: 2),
            messageID: "msg_shared",
            requestID: "req_shared",
            sessionID: "session-has-id",
            isSidechain: true)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/missing-session-parent.jsonl",
            contents: env.jsonl([missingSession]))
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-has-id/subagents/agent-a-sidechain.jsonl",
            contents: env.jsonl([sessionScoped]))

        let options = env.claudeOptions()

        let report = env.dailyReport(provider: .claude, day: day, options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 10)
        #expect(report.data[0].outputTokens == 1)
        #expect(report.data[0].totalTokens == 11)
    }

    @Test
    func `claude rescans sessions when a new parent file overlaps cached sidechain data`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 24)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"
        let sessionId = "session-cache-recompute"

        let sidechainOverlap: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso0,
            model: model,
            usage: (input: 40, cacheCreation: 0, cacheRead: 0, output: 10),
            messageID: "msg_overlap",
            requestID: "req_overlap",
            sessionID: sessionId,
            isSidechain: true)
        let uniqueSidechain: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso1,
            model: model,
            usage: (input: 5, cacheCreation: 0, cacheRead: 0, output: 1),
            messageID: "msg_unique",
            requestID: "req_unique",
            sessionID: sessionId,
            isSidechain: true)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId)/subagents/agent-acompact-cached.jsonl",
            contents: env.jsonl([sidechainOverlap, uniqueSidechain]))

        let options = env.claudeOptions()

        let firstReport = env.dailyReport(provider: .claude, day: day, options: options)

        #expect(firstReport.data.count == 1)
        #expect(firstReport.data[0].inputTokens == 45)
        #expect(firstReport.data[0].outputTokens == 11)
        #expect(firstReport.data[0].totalTokens == 56)

        let parentOverlap: [String: Any] = CostUsageLogFixture.claude(
            timestamp: iso0,
            model: model,
            usage: (input: 40, cacheCreation: 0, cacheRead: 0, output: 10),
            messageID: "msg_overlap",
            requestID: "req_overlap",
            sessionID: sessionId,
            isSidechain: false)

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/\(sessionId).jsonl",
            contents: env.jsonl([parentOverlap]))

        let secondReport = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day.addingTimeInterval(10),
            options: options)

        #expect(secondReport.data.count == 1)
        #expect(secondReport.data[0].inputTokens == 45)
        #expect(secondReport.data[0].outputTokens == 11)
        #expect(secondReport.data[0].totalTokens == 56)
    }

    @Test
    func `claude sonnet 4 6 pricing is available for base and dated models`() {
        let baseCost = CostUsagePricing.claudeCostUSD(
            model: "claude-sonnet-4-6",
            inputTokens: 1000,
            cacheReadInputTokens: 100,
            cacheCreationInputTokens: 50,
            outputTokens: 25,
            modelsDevCatalog: ModelsDevCatalog(providers: [:]))
        let datedCost = CostUsagePricing.claudeCostUSD(
            model: "claude-sonnet-4-6-20260219",
            inputTokens: 1000,
            cacheReadInputTokens: 100,
            cacheCreationInputTokens: 50,
            outputTokens: 25,
            modelsDevCatalog: ModelsDevCatalog(providers: [:]))

        #expect(baseCost != nil)
        #expect(datedCost != nil)
        #expect(baseCost == datedCost)
    }
}
