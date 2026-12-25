import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageCodexLineMarkersTests {
    @Test
    func `single pass markers match a per marker substring search`() {
        let markers = CostUsageScanner.CodexLineMarkers.all.map(\.marker)
        var lines: [String] = [
            "",
            "\"",
            #"{"type":"event_msg","payload":{"type":"token_count","info":{}}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-5"}}"#,
            #"{"type":"session_meta","payload":{"id":"x"}}"#,
            #"{"type":"token_usage_record","usage":{"input_tokens":1}}"#,
            #"{"usage":{"input_tokens":1},"timestamp":"t"}"#,
            #"{"inter_agent_communication_metadata":{}}"#,
            #"{"payload":{"type":"task_started"}}"#,
            #"{"payload":{"type":"task_complete"}}"#,
            #"{"payload":{"type":"thread_settings_applied"}}"#,
            // Overlaps and markers ending exactly at the line end.
            #""type":"event_msg""#,
            #""""token_count""#,
            #""token_usage_record"usage""#,
            // Prefixes and near misses must not match.
            #""token_usage_recor"#,
            #""usag"#,
            #""event_ms"#,
            #"{"type": "event_msg"}"#,
            #"\"usage\" inside text"#,
        ]
        var seed: UInt64 = 0xC0DE
        func next(_ upperBound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(max(1, upperBound)))
        }
        let pieces = markers + [#"""#, ":", "{", "}", "t", "u", "e", "s", "i", "x", " ", #"\"#]
        for _ in 0..<3000 {
            lines.append((0..<next(12)).map { _ in pieces[next(pieces.count)] }.joined())
        }
        for line in lines {
            let data = Data(line.utf8)
            let found = CostUsageScanner.CodexLineMarkers(scanning: data)
            for entry in CostUsageScanner.CodexLineMarkers.all {
                #expect(found.contains(entry.flag) == data.containsAscii(entry.marker), "\(entry.marker) in \(line)")
            }
        }
    }
}
