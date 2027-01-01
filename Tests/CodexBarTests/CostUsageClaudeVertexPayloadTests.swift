import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageClaudeVertexPayloadTests {
    /// Claude Code keys these maps by tool-call ID. The IDs are random and can spell a marker.
    private static let markerID = "toolu_01SyntheticGcpExample"
    private static let timestamp = "2026-09-29T12:00:00Z"

    private static func line(root: String = "", content: String = #"{"type":"text","text":"done"}"#) -> String {
        #"{"type":"assistant","timestamp":"\#(self.timestamp)","requestId":"req_synthetic",\#(root)"#
            + #""message":{"id":"msg_synthetic","model":"claude-sonnet-4-6","content":[\#(content)],"#
            + #""usage":{"input_tokens":10,"output_tokens":2}}}"#
    }

    private static func toolUse(input: String) -> String {
        #"{"type":"tool_use","id":"\#(self.markerID)","name":"Bash","input":\#(input)}"#
    }

    private static func rowCounts(_ line: String) throws -> (claude: Int, vertex: Int) {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try #require(ISO8601DateFormatter().date(from: Self.timestamp))
        let range = CostUsageScanner.CostUsageDayRange(
            since: day,
            until: day,
            calendar: Calendar(identifier: .gregorian))
        let file = try env.writeClaudeProjectFile(relativePath: "payload/session.jsonl", contents: line + "\n")
        func rows(_ filter: CostUsageScanner.ClaudeLogProviderFilter) -> Int {
            CostUsageScanner.parseClaudeFile(
                fileURL: file,
                range: range,
                providerFilter: filter,
                modelsDevCatalog: ModelsDevCatalog(providers: [:])).rows.count
        }
        return (rows(.excludeVertexAI), rows(.vertexAIOnly))
    }

    @Test(arguments: [
        Self.line(
            root: #""wireToolInputs":{"\#(Self.markerID)":{"command":"ls"}},"#,
            content: Self.toolUse(input: #"{"command":"ls"}"#)),
        Self.line(root: #""wireIngestContext":{"\#(Self.markerID)":{}},"#),
        Self.line(content: Self.toolUse(input: #"{"gcp_project":"example"}"#)),
        Self.line(content: Self.toolUse(input: #"{"mesh":{"vertex_count":8}}"#)),
        Self.line(content: Self.toolUse(input: #"{"source":"vertex.glsl"}"#)),
    ])
    func `tool calls do not move Claude usage to Vertex AI`(line: String) throws {
        let counts = try Self.rowCounts(line)
        #expect(counts.claude == 1)
        #expect(counts.vertex == 0)
    }

    @Test(arguments: [
        Self.line(root: #""metadata":{"provider":"vertex"},"#),
        Self.line(root: #""request":{"gcp_project":"example"},"#),
        Self.line(root: #""context":{"content":{"backend":"vertex"}},"#),
        Self.line(
            root: #""client":{"platform":"vertexai"},"#,
            content: Self.toolUse(input: #"{"command":"ls"}"#)),
        Self.line().replacingOccurrences(of: "req_synthetic", with: "req_vrtx_synthetic"),
        Self.line().replacingOccurrences(of: #""usage":"#, with: #""metadata":{"vendor":"vertex"},"usage":"#),
    ])
    func `request metadata still marks Vertex AI usage`(line: String) throws {
        let counts = try Self.rowCounts(line)
        #expect(counts.claude == 0)
        #expect(counts.vertex == 1)
    }
}
