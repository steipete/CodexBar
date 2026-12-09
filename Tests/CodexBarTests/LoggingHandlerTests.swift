import Foundation
import Logging
import Testing
@testable import CodexBarCore

struct LoggingHandlerTests {
    @Test
    func `discard destination still delivers trace events and metadata to the file sink`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("test.log")
        let sink = FileLogSink()
        sink.setEnabled(true, fileURL: url)
        defer {
            sink.setEnabled(false)
            _ = sink.currentURL()
        }
        var logger = Logger(label: "fixture") { label in
            CodexBarLog.makeHandler(
                label: label,
                config: .init(destination: .discard, level: .trace, json: false),
                fileSink: sink)
        }
        logger[metadataKey: "scope"] = "base"
        #expect(logger.logLevel == .trace)
        #expect(logger[metadataKey: "scope"] == "base")
        logger.trace("trace event", metadata: ["scope": "event", "values": ["one", "two"]])
        logger.logLevel = .error
        logger.debug("filtered event")
        logger.error("error event")
        _ = sink.currentURL()
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        try #require(lines.count == 2)
        #expect(lines[0].hasSuffix("[TRACE] fixture: trace event scope=event values=[\"one\", \"two\"]"))
        #expect(lines[1].hasSuffix("[ERROR] fixture: error event scope=base"))
    }
}
