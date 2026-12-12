import Foundation

enum CodexCompactSubagentFixture {
    typealias Usage = (input: Int, cached: Int, output: Int)

    struct Child {
        let sessionID: String
        let parentID: String
        let leafModel: String
        let prefix: Usage
        let suffix: Usage
        let preBoundaryLast: Usage?
    }

    static func parentContents(
        env: CostUsageTestEnvironment,
        day: Date,
        sessionID: String,
        model: String,
        totals: Usage) throws -> String
    {
        try env.jsonl([
            CodexCompactSubagentFixture.sessionMeta(
                timestamp: env.isoString(for: day.addingTimeInterval(-2)),
                id: sessionID),
            self.turnContext(
                timestamp: env.isoString(for: day.addingTimeInterval(-2)),
                model: model),
            self.tokenCount(
                timestamp: env.isoString(for: day.addingTimeInterval(-1)),
                model: model,
                total: totals,
                last: totals),
        ])
    }

    static func childContents(
        env: CostUsageTestEnvironment,
        day: Date,
        fixture: Child) throws -> String
    {
        let forkTimestamp = env.isoString(for: day)
        var lines: [[String: Any]] = [
            CodexCompactSubagentFixture.sessionMeta(
                timestamp: forkTimestamp,
                id: fixture.sessionID,
                forkedFromID: fixture.parentID,
                payloadTimestamp: forkTimestamp,
                parentThreadID: fixture.parentID),
            self.tokenCount(
                timestamp: env.isoString(for: day.addingTimeInterval(0.1)),
                total: fixture.prefix,
                last: fixture.prefix),
        ]
        if let preBoundaryLast = fixture.preBoundaryLast {
            lines.append(self.tokenCount(
                timestamp: env.isoString(for: day.addingTimeInterval(0.2)),
                last: preBoundaryLast))
        }
        lines.append(contentsOf: [
            self.turnContext(
                timestamp: env.isoString(for: day.addingTimeInterval(1)),
                model: fixture.leafModel),
            [
                "type": "inter_agent_communication_metadata",
                "timestamp": env.isoString(for: day.addingTimeInterval(1)),
                "payload": ["trigger_turn": true],
            ],
            self.tokenCount(
                timestamp: env.isoString(for: day.addingTimeInterval(2)),
                total: (
                    input: fixture.prefix.input + fixture.suffix.input,
                    cached: fixture.prefix.cached + fixture.suffix.cached,
                    output: fixture.prefix.output + fixture.suffix.output),
                last: fixture.suffix),
        ])
        return try env.jsonl(lines)
    }

    static func sessionMeta(
        timestamp: String,
        id: String,
        forkedFromID: String? = nil,
        payloadTimestamp: String? = nil,
        parentThreadID: String? = nil) -> [String: Any]
    {
        var payload: [String: Any] = ["id": id]
        if let forkedFromID { payload["forked_from_id"] = forkedFromID }
        if let payloadTimestamp { payload["timestamp"] = payloadTimestamp }
        if let parentThreadID {
            payload["source"] = ["subagent": ["thread_spawn": ["parent_thread_id": parentThreadID]]]
        }
        return [
            "type": "session_meta",
            "timestamp": timestamp,
            "payload": payload,
        ]
    }

    static func tokenCount(
        timestamp: String,
        model: String? = nil,
        total: Usage? = nil,
        last: Usage? = nil) -> [String: Any]
    {
        var info: [String: Any] = [:]
        if let model { info["model"] = model }
        if let total {
            info["total_token_usage"] = self.usagePayload(total)
        }
        if let last {
            info["last_token_usage"] = self.usagePayload(last)
        }
        return [
            "type": "event_msg",
            "timestamp": timestamp,
            "payload": [
                "type": "token_count",
                "info": info,
            ],
        ]
    }

    static func turnContext(timestamp: String, model: String) -> [String: Any] {
        [
            "type": "turn_context",
            "timestamp": timestamp,
            "payload": ["model": model],
        ]
    }

    private static func usagePayload(_ usage: Usage) -> [String: Any] {
        [
            "input_tokens": usage.input,
            "cached_input_tokens": usage.cached,
            "output_tokens": usage.output,
        ]
    }
}
