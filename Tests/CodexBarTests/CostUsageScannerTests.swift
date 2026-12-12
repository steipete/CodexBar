import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Testing
@testable import CodexBarCore

// swiftlint:disable:next type_body_length
struct CostUsageScannerTests {
    @Test
    func `codex session metadata skips an oversized line without retaining it`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let fileURL = env.root.appendingPathComponent("oversized-session-meta.jsonl")
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }

        let oversizedPrefix = "{\"type\":\"session_meta\",\"payload\":{\"id\":\"too-large\",\"padding\":\""
        try handle.write(contentsOf: Data(oversizedPrefix.utf8))
        let chunk = Data(repeating: 0x78, count: 64 * 1024)
        for _ in 0..<128 {
            try handle.write(contentsOf: chunk)
        }
        let expectedLine = #"{"type":"session_meta","payload":{"id":"expected-session"}}"#
        try handle.write(contentsOf: Data((#""}}"# + "\n" + expectedLine).utf8))
        try handle.close()

        let sessionID = try CostUsageScanner.parseCodexSessionIdentifier(fileURL: fileURL)
        #expect(sessionID == "expected-session")
    }

    @Test
    func `codex session metadata accepts a line exactly at the byte limit`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let prefix = "{\"type\":\"session_meta\",\"payload\":{\"id\":\"limit-session\",\"padding\":\""
        let suffix = "\"}}"
        let paddingCount = CostUsageScanner.codexSessionMetadataMaxLineBytes
            - prefix.utf8.count
            - suffix.utf8.count
        var line = Data(prefix.utf8)
        line.append(Data(repeating: 0x78, count: paddingCount))
        line.append(contentsOf: suffix.utf8)
        #expect(line.count == CostUsageScanner.codexSessionMetadataMaxLineBytes)

        let fileURL = env.root.appendingPathComponent("max-size-session-meta.jsonl")
        try line.write(to: fileURL)
        #expect(try (JSONSerialization.jsonObject(with: line)) is [String: Any])

        let sessionID = try CostUsageScanner.parseCodexSessionIdentifier(fileURL: fileURL)
        #expect(sessionID == "limit-session")
    }

    @Test
    func `codex file metadata detects append truncation and replacement`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-codex-metadata-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("session.jsonl")
        try Data("abc".utf8).write(to: fileURL)

        let initial = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
        #expect(initial.size == 3)
        #expect(initial.fileId != nil)
        let linkURL = root.appendingPathComponent("linked-session.jsonl")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: fileURL)
        let linked = CostUsageScanner.codexFileMetadata(fileURL: linkURL)
        #expect(linked.size == initial.size)
        #expect(linked.fileId == initial.fileId)

        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("def".utf8))
        try handle.close()
        let appended = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
        #expect(appended.size == 6)
        #expect(appended.fileId == initial.fileId)

        let truncateHandle = try FileHandle(forWritingTo: fileURL)
        try truncateHandle.truncate(atOffset: 2)
        try truncateHandle.close()
        let truncated = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
        #expect(truncated.size == 2)
        #expect(truncated.fileId == initial.fileId)

        try FileManager.default.removeItem(at: fileURL)
        try Data("replacement".utf8).write(to: fileURL)
        let replaced = CostUsageScanner.codexFileMetadata(fileURL: fileURL)
        #expect(replaced.size == 11)
        #expect(replaced.fileId != initial.fileId)
    }

    @Test
    func `vertex daily report filters claude logs`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)

        let vertexEntry: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "metadata": [
                "provider": "vertexai",
                "projectId": "vertex-project",
                "location": "us-central1",
            ],
            "message": [
                "model": "claude-sonnet-4-20250514",
                "usage": [
                    "input_tokens": 10,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 5,
                ],
            ],
        ]
        let claudeEntry: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "metadata": [
                "provider": "anthropic",
            ],
            "message": [
                "model": "claude-sonnet-4-20250514",
                "usage": [
                    "input_tokens": 200,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 100,
                ],
            ],
        ]

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([vertexEntry, claudeEntry]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .vertexai,
            since: day,
            until: day,
            now: day,
            options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 10)
        #expect(report.data[0].outputTokens == 5)
        #expect(report.data[0].totalTokens == 15)
    }

    @Test
    func `vertex daily report detects by vrtx id prefix`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        // Vertex AI entries have "_vrtx_" in message.id and requestId
        let vertexEntry: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "requestId": "req_vrtx_011CWjK86SWeFuXqZKUtgB1H",
            "message": [
                "id": "msg_vrtx_0154LUXjFVzQGUca3yK2RUeo",
                "model": "claude-opus-4-5-20251101",
                "usage": [
                    "input_tokens": 100,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 50,
                ],
            ],
        ]
        // Anthropic API entries have regular IDs without "_vrtx_"
        let claudeEntry: [String: Any] = [
            "type": "assistant",
            "timestamp": iso1,
            "requestId": "req_011CW7BFSFkbK9qJrV8kiptH",
            "message": [
                "id": "msg_0152zX6DsQYcwH1qiXi4B3y2",
                "model": "claude-opus-4-5-20251101",
                "usage": [
                    "input_tokens": 200,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 100,
                ],
            ],
        ]

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([vertexEntry, claudeEntry]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        // Vertex AI report should only include entries with _vrtx_ prefix
        let vertexReport = CostUsageScanner.loadDailyReport(
            provider: .vertexai,
            since: day,
            until: day,
            now: day,
            options: options)

        #expect(vertexReport.data.count == 1)
        #expect(vertexReport.data[0].inputTokens == 100)
        #expect(vertexReport.data[0].outputTokens == 50)
        #expect(vertexReport.data[0].totalTokens == 150)

        // Claude report with excludeVertexAI should only include non-vrtx entries
        var claudeOptions = options
        claudeOptions.claudeLogProviderFilter = .excludeVertexAI
        let claudeReport = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: claudeOptions)

        #expect(claudeReport.data.count == 1)
        #expect(claudeReport.data[0].inputTokens == 200)
        #expect(claudeReport.data[0].outputTokens == 100)
        #expect(claudeReport.data[0].totalTokens == 300)
    }

    @Test
    func `claude report preserves per-request threshold pricing`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 9)
        let first = env.isoString(for: day)
        let second = env.isoString(for: day.addingTimeInterval(1))
        let model = "claude-sonnet-4-5"
        let firstEntry: [String: Any] = [
            "type": "assistant",
            "timestamp": first,
            "requestId": "req_one",
            "message": [
                "id": "msg_one",
                "model": model,
                "usage": [
                    "input_tokens": 150_000,
                    "output_tokens": 0,
                ],
            ],
        ]
        let secondEntry: [String: Any] = [
            "type": "assistant",
            "timestamp": second,
            "requestId": "req_two",
            "message": [
                "id": "msg_two",
                "model": model,
                "usage": [
                    "input_tokens": 150_000,
                    "output_tokens": 0,
                ],
            ],
        ]

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/threshold.jsonl",
            contents: env.jsonl([firstEntry, secondEntry]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)
        let expectedRequestCost = CostUsagePricing.claudeCostUSD(
            model: model,
            inputTokens: 150_000,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 0,
            modelsDevCacheRoot: env.cacheRoot) ?? 0
        let aggregateCost = CostUsagePricing.claudeCostUSD(
            model: model,
            inputTokens: 300_000,
            cacheReadInputTokens: 0,
            cacheCreationInputTokens: 0,
            outputTokens: 0,
            modelsDevCacheRoot: env.cacheRoot) ?? 0
        let expectedCost = expectedRequestCost * 2

        #expect(report.data.count == 1)
        #expect(report.data.first?.inputTokens == 300_000)
        #expect(abs((report.data.first?.costUSD ?? 0) - expectedCost) < 0.000001)
        #expect(abs((report.data.first?.costUSD ?? 0) - aggregateCost) > 0.000001)
        #expect(abs((report.data.first?.modelBreakdowns?.first?.costUSD ?? 0) - expectedCost) < 0.000001)
    }

    @Test
    func `claude parses large lines with usage at tail`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 28)
        let iso0 = env.isoString(for: day)
        let largeText = String(repeating: "a", count: 70000)

        let assistant: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "message": [
                "model": "claude-sonnet-4-20250514",
                "content": [
                    ["type": "text", "text": largeText],
                ],
                "usage": [
                    "input_tokens": 3714,
                    "output_tokens": 1,
                ],
            ],
        ]
        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/large-line.jsonl",
            contents: env.jsonl([assistant]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)
        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 3714)
        #expect(report.data[0].outputTokens == 1)
        #expect(report.data[0].totalTokens == 3715)
    }

    @Test
    func `claude daily report refreshes when file changes`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"
        let first: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "message": [
                "model": model,
                "usage": [
                    "input_tokens": 200,
                    "cache_creation_input_tokens": 50,
                    "cache_read_input_tokens": 25,
                    "output_tokens": 80,
                ],
            ],
        ]
        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([first]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let firstReport = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)
        #expect(firstReport.data.first?.totalTokens == 355)

        let second: [String: Any] = [
            "type": "assistant",
            "timestamp": iso1,
            "message": [
                "model": model,
                "usage": [
                    "input_tokens": 40,
                    "cache_creation_input_tokens": 10,
                    "cache_read_input_tokens": 5,
                    "output_tokens": 20,
                ],
            ],
        ]
        try env.jsonl([first, second]).write(to: fileURL, atomically: true, encoding: .utf8)

        let secondReport = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)
        #expect(secondReport.data.first?.totalTokens == 430)
    }

    @Test
    func `codex incremental parsing uses previous totals`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))

        let model = "openai/gpt-5.2-codex"
        let normalized = CostUsagePricing.normalizeCodexModel(model)
        #expect(normalized == "gpt-5.2-codex")
        let turnContext: [String: Any] = [
            "type": "turn_context",
            "timestamp": iso0,
            "payload": [
                "model": model,
            ],
        ]
        let firstTokenCount: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso1,
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": [
                        "input_tokens": 100,
                        "cached_input_tokens": 20,
                        "output_tokens": 10,
                        "reasoning_output_tokens": 4,
                    ],
                    "model": model,
                ],
            ],
        ]

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "session.jsonl",
            contents: env.jsonl([turnContext, firstTokenCount]))

        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)
        let first = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        #expect(first.parsedBytes > 0)
        #expect(first.lastTotals?.input == 100)
        #expect(first.lastTotals?.cached == 20)
        #expect(first.lastTotals?.output == 10)
        #expect(first.lastTotals?.reasoning == 4)
        #expect(first.rows.first?.reasoning == 4)

        let secondTokenCount: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso2,
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": [
                        "input_tokens": 160,
                        "cached_input_tokens": 40,
                        "output_tokens": 16,
                        "reasoning_output_tokens": 7,
                    ],
                    "model": model,
                ],
            ],
        ]
        try env.jsonl([turnContext, firstTokenCount, secondTokenCount])
            .write(to: fileURL, atomically: true, encoding: .utf8)

        let delta = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: range,
            startOffset: first.parsedBytes,
            initialModel: first.lastModel,
            initialTotals: first.lastTotals)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = delta.days[dayKey]?[normalized] ?? []
        #expect(packed.count >= 3)
        #expect(packed[0] == 60)
        #expect(packed[1] == 20)
        #expect(packed[2] == 6)
        #expect(delta.rows.first?.reasoning == 3)
    }

    @Test
    func `codex cached tokens use maximum of both cache fields`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso = env.isoString(for: day)
        let model = "openai/gpt-5.2-codex"
        // cache_read_input_tokens is the authoritative field in this fixture;
        // the legacy fallback would have silently used the stale zero instead.
        let tokenCount: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso,
            "payload": [
                "type": "token_count",
                "info": [
                    "last_token_usage": [
                        "input_tokens": 100,
                        "cached_input_tokens": 0,
                        "cache_read_input_tokens": 25,
                        "output_tokens": 10,
                    ],
                    "model": model,
                ],
            ],
        ]
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "cache-max.jsonl",
            contents: env.jsonl([tokenCount]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = parsed.days[dayKey]?["gpt-5.2-codex"] ?? []

        #expect(packed.count >= 3)
        #expect(packed[0] == 100)
        #expect(packed[1] == 25)
        #expect(packed[2] == 10)
    }

    @Test
    func `codex out-of-order stale snapshot does not double-count last usage`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let model = "openai/gpt-5.2-codex"
        let turnContext: [String: Any] = [
            "type": "turn_context",
            "timestamp": iso0,
            "payload": ["model": model],
        ]
        func tokenCount(_ timestamp: String, input: Int, output: Int) -> [String: Any] {
            [
                "type": "event_msg",
                "timestamp": timestamp,
                "payload": [
                    "type": "token_count",
                    "info": [
                        "total_token_usage": [
                            "input_tokens": input,
                            "output_tokens": output,
                        ],
                        "last_token_usage": [
                            "input_tokens": 5,
                            "output_tokens": 1,
                        ],
                    ],
                ],
            ]
        }
        // Normal increment, then a stale snapshot that regressed by roughly one
        // increment, then a resume from the true watermark.
        let lines = try env.jsonl([
            turnContext,
            tokenCount(iso1, input: 10, output: 3),
            tokenCount(iso2, input: 8, output: 2),
            tokenCount(iso2, input: 15, output: 5),
        ])
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "stale-regression.jsonl",
            contents: lines)
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = parsed.days[dayKey]?["gpt-5.2-codex"] ?? []

        // Stale detection skips the regressed snapshot without advancing its baseline;
        // the resumed true watermark contributes a second 5-token increment. Counted
        // usage is therefore 10/2, while the raw cumulative watermark remains 15/5.
        #expect(packed.count >= 3)
        #expect(packed[0] == 10)
        #expect(packed[2] == 2)
    }

    @Test
    func `codex stale detection treats omitted reasoning as unknown`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let model = "openai/gpt-5.2-codex"
        let turnContext: [String: Any] = [
            "type": "turn_context",
            "timestamp": iso0,
            "payload": ["model": model],
        ]
        func tokenCount(_ timestamp: String, input: Int, output: Int, reasoning: Int?) -> [String: Any] {
            var total: [String: Any] = [
                "input_tokens": input,
                "output_tokens": output,
            ]
            if let reasoning {
                total["reasoning_output_tokens"] = reasoning
            }
            return [
                "type": "event_msg",
                "timestamp": timestamp,
                "payload": [
                    "type": "token_count",
                    "info": [
                        "total_token_usage": total,
                        "last_token_usage": [
                            "input_tokens": 5,
                            "output_tokens": 1,
                        ],
                    ],
                ],
            ]
        }
        // The first snapshot includes reasoning; the resumed snapshot omits it. The
        // omitted field must not count as a reasoning regression that hides the row.
        let lines = try env.jsonl([
            turnContext,
            tokenCount(iso1, input: 10, output: 3, reasoning: 1),
            tokenCount(iso2, input: 15, output: 4, reasoning: nil),
        ])
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "stale-omitted-reasoning.jsonl",
            contents: lines)
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = parsed.days[dayKey]?["gpt-5.2-codex"] ?? []

        #expect(packed.count >= 3)
        #expect(packed[0] == 10)
        // Both increments contribute one output unit each (1 + 1); the omitted
        // reasoning field must not cause the second snapshot to be discarded.
        #expect(packed[2] == 2)
    }

    @Test
    func `codex bare usage rows keep cached input inside total input like token_count events`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 21)
        let iso = env.isoString(for: day)
        let model = "openai/gpt-5.2-codex"

        func bareUsage(model: String?, cachedTokens: Int) -> [String: Any] {
            var usage: [String: Any] = [
                "prompt_tokens": 120,
                "completion_tokens": 30,
            ]
            if cachedTokens > 0 {
                usage["cached_tokens"] = cachedTokens
            }
            var line: [String: Any] = [
                "timestamp": iso,
                "usage": usage,
            ]
            if let model {
                line["model"] = model
            }
            return line
        }

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "bare-usage.jsonl",
            contents: env.jsonl([
                bareUsage(model: model, cachedTokens: 20),
                ["timestamp": iso, "data": ["usage": ["input": 10, "output": 4]]],
            ]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)

        // Codex daily packs store input INCLUDING cached reads (same as token_count events), so pricing and
        // total-token math can treat cached as a subset. Subtracting here would bill 80 full-rate tokens
        // instead of 100 and report 130 total tokens instead of 150.
        #expect(parsed.days[dayKey]?["gpt-5.2-codex"] == [120, 20, 30])
        #expect(parsed.days[dayKey]?["unknown"] == [10, 0, 4])
        #expect(parsed.rows.count == 2)
    }

    @Test
    func `revision 15 bare usage rows reparse once with cached input inside total input`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 22)
        let iso = env.isoString(for: day)
        let file = try env.writeCodexSessionFile(
            day: day,
            filename: "bare-usage-upgrade.jsonl",
            contents: env.jsonl([
                // A session id lets an unchanged, complete file skip reparsing unless its parser revision is stale.
                ["type": "session_meta", "timestamp": iso, "payload": ["id": "bare-usage-upgrade"]],
                [
                    "timestamp": iso,
                    "model": "openai/gpt-5.2-codex",
                    "usage": ["prompt_tokens": 120, "cached_tokens": 20, "completion_tokens": 30],
                ],
            ]))
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0
        let fresh = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day, options: options)
        #expect(fresh.summary?.totalTokens == 150)

        // Revision 15 stored bare usage input without cached reads; compatible stores keep those rows.
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(cache.files[file.path]?.days[dayKey]?["gpt-5.2-codex"] == [120, 20, 30])
        cache.files[file.path]?.codexParserRevision = 15
        cache.files[file.path]?.days[dayKey]?["gpt-5.2-codex"] = [100, 20, 30]
        cache.days[dayKey]?["gpt-5.2-codex"] = [100, 20, 30]
        let row = try #require(cache.files[file.path]?.codexRows?.first)
        var rowObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        rowObject["input"] = 100
        cache.files[file.path]?.codexRows?[0] = try JSONDecoder().decode(
            CostUsageScanner.CodexUsageRow.self,
            from: JSONSerialization.data(withJSONObject: rowObject))
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        let stale = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(stale.files[file.path]?.days[dayKey]?["gpt-5.2-codex"] == [100, 20, 30])
        #expect(stale.days[dayKey]?["gpt-5.2-codex"] == [100, 20, 30])

        let upgraded = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(20), options: options)
        let restored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(restored.files[file.path]?.days[dayKey]?["gpt-5.2-codex"] == [120, 20, 30])
        #expect(restored.files[file.path]?.codexParserRevision == CostUsageFileUsage.currentCodexParserRevision)
        #expect(upgraded.summary?.totalTokens == 150)
        #expect(upgraded.summary?.totalCostUSD == fresh.summary?.totalCostUSD)
    }

    @Test(arguments: [false, true])
    func `revision upgrade preserves unavailable history outside a narrow report`(timed: Bool) throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let oldDay = try env.makeLocalNoon(year: 2026, month: 8, day: 20)
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 22)
        func write(_ date: Date, id: String) throws -> URL {
            let file = try env.writeCodexSessionFile(day: date, filename: "\(id).jsonl", contents: env.jsonl([
                ["type": "session_meta", "timestamp": env.isoString(for: date), "payload": ["id": id]],
                [
                    "timestamp": env.isoString(for: date),
                    "model": "gpt-5.2-codex",
                    "usage": ["input_tokens": 10, "output_tokens": 4],
                ],
            ]))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            return file
        }
        let unavailable = try write(oldDay, id: "unavailable-v15")
        _ = try write(oldDay, id: "retained-v15")
        let available = try write(day, id: "available-v15")
        var options = CostUsageScanner.Options(
            codexSessionsRoot: env.codexSessionsRoot,
            cacheRoot: env.cacheRoot,
            codexTraceDatabaseURL: env.root.appendingPathComponent("missing-traces.sqlite"))
        options.refreshMinIntervalSeconds = 0
        let wide = CostUsageScanner.loadDailyReport(
            provider: .codex, since: oldDay, until: day, now: day, options: options)
        #expect(wide.summary?.totalTokens == 42)
        var cache = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let dependencyDay = try env.makeLocalNoon(year: 2026, month: 8, day: 1)
        let dependencyData = try env.jsonl([
            [
                "type": "session_meta",
                "timestamp": env.isoString(for: dependencyDay),
                "payload": ["id": "empty-dependency"],
            ],
        ])
        let dependency = try env.writeCodexSessionFile(
            day: dependencyDay, filename: "dependency.jsonl", contents: dependencyData)
        try FileManager.default.setAttributes([.modificationDate: dependencyDay], ofItemAtPath: dependency.path)
        cache.files[dependency.path] = CostUsageFileUsage(
            mtimeUnixMs: Int64(dependencyDay.timeIntervalSince1970 * 1000),
            size: Int64(dependencyData.utf8.count),
            days: [:],
            parsedBytes: Int64(dependencyData.utf8.count),
            sessionId: "empty-dependency",
            codexCostCacheComplete: true,
            codexRows: [],
            codexScanComplete: true)
        for path in cache.files.keys {
            cache.files[path]?.codexParserRevision = 15
        }
        cache.files[unavailable.path]?.codexScanComplete = false
        _ = CostUsageStoreAccess.replace(cacheRoot: env.cacheRoot, home: env.codexStoreHome, cache: cache)
        try FileManager.default.removeItem(at: unavailable)
        options.maxCodexScanDurationPerRefresh = timed ? 60 : nil

        let narrow = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(20), options: options)
        #expect(narrow.summary?.totalTokens == 14)
        let restored = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        let oldKey = CostUsageScanner.CostUsageDayRange.dayKey(from: oldDay)
        #expect(restored.files[unavailable.path]?.days == cache.files[unavailable.path]?.days)
        #expect(restored.days[oldKey] == cache.days[oldKey])
        #expect(restored.files[available.path]?.hasCurrentCodexParser == true)
        #expect(restored.files[dependency.path]?.hasCurrentCodexParser == true)
        #expect(restored.files[unavailable.path]?.codexParserRevision == 15)

        for elapsed in [21.0, 22.0] {
            _ = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day.addingTimeInterval(elapsed), options: options)
        }
        let settled = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(settled.codexScanCatchUpPending != true)
        let recorder = CostUsageScanner.CodexScanWorkRecorder()
        options.codexScanWorkRecorderForTesting = recorder
        options.refreshMinIntervalSeconds = 3600
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(23), options: options)
        #expect(recorder.snapshot().codexFileScanAttempts == 0)
        if !timed {
            options.refreshMinIntervalSeconds = 0
            _ = CostUsageScanner.loadDailyReport(
                provider: .codex, since: day, until: day, now: day.addingTimeInterval(24), options: options)
            #expect(recorder.snapshot().codexFileScanAttempts == 1)
        }
        try FileManager.default.removeItem(at: available)
        options.refreshMinIntervalSeconds = 0
        let removed = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(25), options: options)
        #expect((removed.summary?.totalTokens ?? 0) == 0)
        let pruned = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(pruned.files[available.path] == nil)
        #expect(pruned.files[unavailable.path]?.days == cache.files[unavailable.path]?.days)
        _ = try write(oldDay, id: "unavailable-v15")
        _ = CostUsageScanner.loadDailyReport(
            provider: .codex, since: day, until: day, now: day.addingTimeInterval(26), options: options)
        let returned = CostUsageStoreAccess.read(cacheRoot: env.cacheRoot, home: env.codexStoreHome)
        #expect(returned.files[unavailable.path]?.hasCurrentCodexParser == true)
        #expect(returned.files[unavailable.path]?.codexScanComplete == true)
    }

    @Test
    func `codex bare usage rows bucket days with the range calendar like token_count events`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        // UTC+14 puts 12:00Z on the next calendar day; the system zone used by default must not win.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let day = try env.makeLocalNoon(year: 2026, month: 8, day: 21)
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "bare-usage-calendar.jsonl",
            contents: env.jsonl([
                [
                    "timestamp": "2026-08-21T12:00:00.000Z",
                    "usage": ["input_tokens": 10, "output_tokens": 4],
                ],
            ]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: nextDay, calendar: calendar)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)

        #expect(parsed.days["2026-08-22"]?["unknown"] == [10, 0, 4])
        #expect(parsed.days["2026-08-21"] == nil)
    }

    @Test
    func `codex bare usage without timestamp uses prior accepted timestamp`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let dayOne = try env.makeLocalNoon(year: 2026, month: 8, day: 21)
        let dayTwo = try env.makeLocalNoon(year: 2026, month: 8, day: 22)
        let isoOne = env.isoString(for: dayOne)
        let fileURL = try env.writeCodexSessionFile(
            day: dayOne,
            filename: "bare-usage-timestamp-fallback.jsonl",
            contents: env.jsonl([
                ["timestamp": isoOne, "response": ["usage": ["input_tokens": 7, "output_tokens": 3]]],
                ["result": ["usage": ["input_tokens": 5, "output_tokens": 1]]],
            ]))

        let parsed = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: .init(since: dayTwo, until: dayTwo))

        // The timestamp-less result row must stay attributable to the last accepted day,
        // not disappear when the requested report window is the following day.
        let firstDayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: dayOne)
        #expect(parsed.days[firstDayKey]?["unknown"] == [12, 0, 4])
        #expect(parsed.rows.map(\.day) == [firstDayKey, firstDayKey])
    }

    @Test
    func `codex incremental parsing keeps current turn id`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))
        let iso3 = env.isoString(for: day.addingTimeInterval(3))

        let model = "openai/gpt-5.5"
        let turnID = "22222222-2222-2222-2222-222222222222"
        let turnContext: [String: Any] = [
            "type": "turn_context",
            "timestamp": iso0,
            "payload": [
                "model": model,
            ],
        ]
        let taskStarted: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso1,
            "payload": [
                "type": "task_started",
                "id": turnID,
            ],
        ]
        let firstTokenCount: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso2,
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": [
                        "input_tokens": 100,
                        "cached_input_tokens": 20,
                        "output_tokens": 10,
                    ],
                ],
            ],
        ]

        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "priority-session.jsonl",
            contents: env.jsonl([turnContext, taskStarted, firstTokenCount]))
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let first = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        #expect(first.lastCodexTurnID == turnID)
        #expect(first.rows.map(\.turnID) == [turnID])

        let secondTokenCount: [String: Any] = [
            "type": "event_msg",
            "timestamp": iso3,
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": [
                        "input_tokens": 160,
                        "cached_input_tokens": 40,
                        "output_tokens": 16,
                    ],
                ],
            ],
        ]
        try env.jsonl([turnContext, taskStarted, firstTokenCount, secondTokenCount])
            .write(to: fileURL, atomically: true, encoding: .utf8)

        let delta = CostUsageScanner.parseCodexFile(
            fileURL: fileURL,
            range: range,
            startOffset: first.parsedBytes,
            initialModel: first.lastModel,
            initialTotals: first.lastTotals,
            initialCodexTurnID: first.lastCodexTurnID)

        #expect(delta.lastCodexTurnID == turnID)
        #expect(delta.rows.map(\.turnID) == [turnID])
        #expect(delta.rows.first?.input == 60)
        #expect(delta.rows.first?.cached == 20)
        #expect(delta.rows.first?.output == 6)
    }

    @Test
    func `codex fast parser does not trap on overflowing token integers`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2026, month: 5, day: 10)
        let iso = env.isoString(for: day)
        let hugeInteger = String(repeating: "9", count: 100)
        let line = """
        {"type":"event_msg","timestamp":"\(
            iso)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(
            hugeInteger),"cached_input_tokens":0,"output_tokens":5},"model":"openai/gpt-5.5"}}}
        """
        let fileURL = try env.writeCodexSessionFile(day: day, filename: "overflow.jsonl", contents: line + "\n")
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = parsed.days[dayKey]?["gpt-5.5"] ?? []

        #expect(packed.count >= 3)
        #expect(packed[0] == 0)
        #expect(packed[1] == 0)
        #expect(packed[2] == 5)
    }

    @Test
    func `codex json fallback applies maximum cache selection`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso = env.isoString(for: day)
        // The fast byte parser declines an escaped cache-read key, and the huge
        // integer also defeats its nil-coalescing fallback. The line therefore
        // reaches the JSONSerialization fallback, where the legacy
        // nil-coalescing selection would have used the present zero and
        // undercounted cached input.
        let hugeInteger = String(repeating: "9", count: 100)
        let cacheReadKey = "cache_\(String(UnicodeScalar(0x72)))ead_input_tokens"
        let usageJSONParts = [
            "{\"input_tokens\":\(hugeInteger)",
            "\"cached_input_tokens\":0",
            "\"\(cacheReadKey)\":25",
            "\"output_tokens\":10}",
        ]
        let usageJSON = usageJSONParts.joined(separator: ",")
        let eventJSONParts = [
            "{\"type\":\"event_msg\",\"timestamp\":\"\(iso)\"",
            "\"payload\":{\"type\":\"token_count\",\"info\":",
            "{\"last_token_usage\":\(usageJSON),\"model\":\"openai/gpt-5.5\"}}}",
        ]
        let line = eventJSONParts.joined()
        #expect(line.contains("\n") == false)
        let fileURL = try env.writeCodexSessionFile(
            day: day,
            filename: "fallback-cache-max.jsonl",
            contents: line + "\n")
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)

        let parsed = CostUsageScanner.parseCodexFile(fileURL: fileURL, range: range)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        let packed = parsed.days[dayKey]?["gpt-5.5"] ?? []

        #expect(packed.count >= 3)
        #expect(packed[1] == 25)
        #expect(packed[2] == 10)
    }

    @Test
    func `claude incremental parsing reads appended lines only`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"
        let normalized = CostUsagePricing.normalizeClaudeModel(model)
        let first: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "message": [
                "model": model,
                "usage": [
                    "input_tokens": 200,
                    "cache_creation_input_tokens": 50,
                    "cache_read_input_tokens": 25,
                    "output_tokens": 80,
                ],
            ],
        ]
        let fileURL = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([first]))

        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)
        let firstParse = CostUsageScanner.parseClaudeFile(
            fileURL: fileURL,
            range: range,
            providerFilter: .all,
            modelsDevCacheRoot: env.cacheRoot)
        #expect(firstParse.parsedBytes > 0)

        let second: [String: Any] = [
            "type": "assistant",
            "timestamp": iso1,
            "message": [
                "model": model,
                "usage": [
                    "input_tokens": 40,
                    "cache_creation_input_tokens": 10,
                    "cache_read_input_tokens": 5,
                    "output_tokens": 20,
                ],
            ],
        ]
        try env.jsonl([first, second]).write(to: fileURL, atomically: true, encoding: .utf8)

        let delta = CostUsageScanner.parseClaudeFile(
            fileURL: fileURL,
            range: range,
            providerFilter: .all,
            startOffset: firstParse.parsedBytes,
            modelsDevCacheRoot: env.cacheRoot)
        let dayKey = CostUsageScanner.CostUsageDayRange.dayKey(from: day)
        #expect(delta.rows.count == 1)
        let row = try #require(delta.rows.first)
        #expect(row.dayKey == dayKey)
        #expect(row.model == normalized)
        #expect(row.input == 40)
        #expect(row.cacheRead == 5)
        #expect(row.cacheCreate == 10)
        #expect(row.output == 20)
        #expect(try delta.parsedBytes == Int64(env.jsonl([first, second]).utf8.count))
    }

    @Test
    func `day key from timestamp matches ISO parsing`() {
        let timestamps = [
            "2025-12-20T23:59:59Z",
            "2025-12-20T23:59:59+02:00",
        ]

        for ts in timestamps {
            let expected = CostUsageScanner.dayKeyFromParsedISO(ts)
            let fast = CostUsageScanner.dayKeyFromTimestamp(ts)
            #expect(fast == expected)
        }
    }

    @Test
    func `claude deduplicates streaming chunks`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))
        let iso2 = env.isoString(for: day.addingTimeInterval(2))

        let model = "claude-sonnet-4-20250514"
        let messageId = "msg_01ABC123"
        let requestId = "req_01XYZ789"

        // Streaming emits multiple chunks with same message.id + requestId.
        // Each chunk has cumulative usage, not delta.
        let chunk1: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "requestId": requestId,
            "message": [
                "id": messageId,
                "model": model,
                "usage": [
                    "input_tokens": 100,
                    "cache_creation_input_tokens": 50,
                    "cache_read_input_tokens": 25,
                    "output_tokens": 10,
                ],
            ],
        ]
        let chunk2: [String: Any] = [
            "type": "assistant",
            "timestamp": iso1,
            "requestId": requestId,
            "message": [
                "id": messageId,
                "model": model,
                "usage": [
                    "input_tokens": 100,
                    "cache_creation_input_tokens": 50,
                    "cache_read_input_tokens": 25,
                    "output_tokens": 10,
                ],
            ],
        ]
        let chunk3: [String: Any] = [
            "type": "assistant",
            "timestamp": iso2,
            "requestId": requestId,
            "message": [
                "id": messageId,
                "model": model,
                "usage": [
                    "input_tokens": 100,
                    "cache_creation_input_tokens": 50,
                    "cache_read_input_tokens": 25,
                    "output_tokens": 10,
                ],
            ],
        ]

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([chunk1, chunk2, chunk3]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)

        // Should only count once, not 3x.
        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 100)
        #expect(report.data[0].cacheCreationTokens == 50)
        #expect(report.data[0].cacheReadTokens == 25)
        #expect(report.data[0].outputTokens == 10)
        #expect(report.data[0].totalTokens == 185)
    }

    @Test
    func `claude counts entries without ids as separate`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"

        // Entries without message.id or requestId should still be counted
        // (fallback for older log formats).
        let entry1: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "message": [
                "model": model,
                "usage": [
                    "input_tokens": 100,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 50,
                ],
            ],
        ]
        let entry2: [String: Any] = [
            "type": "assistant",
            "timestamp": iso1,
            "message": [
                "model": model,
                "usage": [
                    "input_tokens": 200,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 100,
                ],
            ],
        ]

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([entry1, entry2]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)

        // Both entries should be counted since no IDs to dedupe.
        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 300)
        #expect(report.data[0].outputTokens == 150)
        #expect(report.data[0].totalTokens == 450)
    }

    @Test
    func `claude counts different request ids separately`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }

        let day = try env.makeLocalNoon(year: 2025, month: 12, day: 20)
        let iso0 = env.isoString(for: day)
        let iso1 = env.isoString(for: day.addingTimeInterval(1))

        let model = "claude-sonnet-4-20250514"
        let messageId = "msg_01ABC123"

        let entry1: [String: Any] = [
            "type": "assistant",
            "timestamp": iso0,
            "requestId": "req_01AAA",
            "message": [
                "id": messageId,
                "model": model,
                "usage": [
                    "input_tokens": 10,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 5,
                ],
            ],
        ]
        let entry2: [String: Any] = [
            "type": "assistant",
            "timestamp": iso1,
            "requestId": "req_01BBB",
            "message": [
                "id": messageId,
                "model": model,
                "usage": [
                    "input_tokens": 20,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                    "output_tokens": 10,
                ],
            ],
        ]

        _ = try env.writeClaudeProjectFile(
            relativePath: "project-a/session-a.jsonl",
            contents: env.jsonl([entry1, entry2]))

        var options = CostUsageScanner.Options(
            codexSessionsRoot: nil,
            claudeProjectsRoots: [env.claudeProjectsRoot],
            cacheRoot: env.cacheRoot)
        options.refreshMinIntervalSeconds = 0

        let report = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: day,
            until: day,
            now: day,
            options: options)

        #expect(report.data.count == 1)
        #expect(report.data[0].inputTokens == 30)
        #expect(report.data[0].outputTokens == 15)
        #expect(report.data[0].totalTokens == 45)
    }
}

struct CostUsageTestEnvironment {
    let root: URL
    let cacheRoot: URL
    let codexHomeRoot: URL
    let codexSessionsRoot: URL
    let codexArchivedSessionsRoot: URL
    let claudeProjectsRoot: URL
    let piSessionsRoot: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "codexbar-cost-usage-\(UUID().uuidString)",
            isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.root = root
        self.cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
        self.codexHomeRoot = root.appendingPathComponent("codex-home", isDirectory: true)
        self.codexSessionsRoot = self.codexHomeRoot.appendingPathComponent("sessions", isDirectory: true)
        self.codexArchivedSessionsRoot = self.codexHomeRoot
            .appendingPathComponent("archived_sessions", isDirectory: true)
        self.claudeProjectsRoot = root.appendingPathComponent("claude-projects", isDirectory: true)
        self.piSessionsRoot = root.appendingPathComponent("pi-sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: self.cacheRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.codexSessionsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.codexArchivedSessionsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.claudeProjectsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: self.piSessionsRoot, withIntermediateDirectories: true)
    }

    func cleanup() {
        for provider in [UsageProvider.claude, .vertexai] {
            for context in [CostUsageReportContext.regular, .spendDashboard] {
                CostUsageScanner.evictClaudeReportMemoForTesting(
                    provider: provider, cacheRoot: self.cacheRoot, reportContext: context)
                CostUsageClaudeCacheIO.evictArtifactMemoForTesting(at: CostUsageClaudeCacheIO.cacheFileURL(
                    provider: provider, cacheRoot: self.cacheRoot, reportContext: context))
            }
        }
        try? FileManager.default.removeItem(at: self.root)
    }

    func makeLocalNoon(year: Int, month: Int, day: Int) throws -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar.current
        comps.timeZone = TimeZone.current
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        guard let date = comps.date else { throw NSError(domain: "CostUsageTestEnvironment", code: 1) }
        return date
    }

    func isoString(for date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    func writeCodexSessionFile(day: Date, filename: String, contents: String) throws -> URL {
        let url = try self.codexSessionFileURL(day: day, filename: filename)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func seedCodexSessionFile(day: Date, filename: String, contents: String) throws -> URL {
        let url = try self.codexSessionFileURL(day: day, filename: filename)
        // Initial corpus files have no readers until setup returns; no atomic publication or fsync is needed.
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(contents.utf8))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        return url
    }

    private func codexSessionFileURL(day: Date, filename: String) throws -> URL {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: day)
        let y = String(format: "%04d", comps.year ?? 1970)
        let m = String(format: "%02d", comps.month ?? 1)
        let d = String(format: "%02d", comps.day ?? 1)

        let dir = self.codexSessionsRoot
            .appendingPathComponent(y, isDirectory: true)
            .appendingPathComponent(m, isDirectory: true)
            .appendingPathComponent(d, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        return dir.appendingPathComponent(filename, isDirectory: false)
    }

    func writeClaudeProjectFile(relativePath: String, contents: String) throws -> URL {
        let url = self.claudeProjectsRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func writeClaudeDesktopLocalAgentFile(relativePath: String, contents: String) throws -> URL {
        let localAgentRoot = self.root
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("local-agent-mode-sessions", isDirectory: true)
            .appendingPathComponent("workspace-id", isDirectory: true)
            .appendingPathComponent("session-id", isDirectory: true)
            .appendingPathComponent("local_agent", isDirectory: true)
        let url = localAgentRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func writeClaudeDesktopLocalAgentProjectFile(relativePath: String, contents: String) throws -> URL {
        try self.writeClaudeDesktopLocalAgentFile(
            relativePath: ".claude/projects/\(relativePath)",
            contents: contents)
    }

    func writeClaudeDesktopCodeSessionProjectFile(relativePath: String, contents: String) throws -> URL {
        let projectsRoot = self.root
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("claude-code-sessions", isDirectory: true)
            .appendingPathComponent("account-id", isDirectory: true)
            .appendingPathComponent("org-id", isDirectory: true)
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
        let url = projectsRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func writeClaudeDesktopSharedProjectFile(relativePath: String, contents: String) throws -> URL {
        let projectsRoot = self.root
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
        let url = projectsRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func writeNestedClaudeDesktopLocalAgentProjectFile(relativePath: String, contents: String) throws -> URL {
        let projectsRoot = self.root
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("local-agent-mode-sessions", isDirectory: true)
            .appendingPathComponent("workspace-id", isDirectory: true)
            .appendingPathComponent("session-id", isDirectory: true)
            .appendingPathComponent("agent", isDirectory: true)
            .appendingPathComponent("local_agent", isDirectory: true)
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
        let url = projectsRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func writeCodexArchivedSessionFile(filename: String, contents: String) throws -> URL {
        let url = self.codexArchivedSessionsRoot.appendingPathComponent(filename, isDirectory: false)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func writePiSessionFile(relativePath: String, contents: String) throws -> URL {
        let url = self.piSessionsRoot.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func jsonl(_ objects: [Any]) throws -> String {
        let lines = try objects.map { obj in
            let data = try JSONSerialization.data(withJSONObject: obj)
            guard let text = String(bytes: data, encoding: .utf8) else {
                throw NSError(domain: "CostUsageTestEnvironment", code: 2)
            }
            return text
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
