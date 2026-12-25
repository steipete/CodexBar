import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageJsonlScannerTests {
    @Test
    func `jsonl scanner handles lines across read chunks`() throws {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("large-lines.jsonl", isDirectory: false)
        let largeLine = String(repeating: "x", count: 300_000)
        let contents = "\(largeLine)\nsmall\n"
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)

        var scanned: [(count: Int, truncated: Bool, start: Int64, end: Int64)] = []
        let endOffset = try CostUsageJsonl.scan(
            fileURL: fileURL,
            maxLineBytes: 400_000,
            prefixBytes: 400_000)
        { line in
            scanned.append((line.bytes.count, line.wasTruncated, line.startOffset, line.endOffset))
        }

        #expect(endOffset == Int64(Data(contents.utf8).count))
        #expect(scanned.count == 2)
        #expect(scanned[0].count == 300_000)
        #expect(scanned[0].truncated == false)
        #expect(scanned[0].start == 0)
        #expect(scanned[0].end == 300_001)
        #expect(scanned[1].count == 5)
        #expect(scanned[1].truncated == false)
        #expect(scanned[1].start == 300_001)
        #expect(scanned[1].end == 300_007)
    }

    @Test
    func `jsonl scanner retains prefix for truncated lines`() throws {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("truncated-lines.jsonl", isDirectory: false)
        let shortLine = "ok"
        let longLine = String(repeating: "a", count: 2000)
        let contents = "\(shortLine)\n\(longLine)\n"
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)

        var scanned: [CostUsageJsonl.Line] = []
        _ = try CostUsageJsonl.scan(
            fileURL: fileURL,
            maxLineBytes: 10000,
            prefixBytes: 64)
        { line in
            scanned.append(line)
        }

        #expect(scanned.count == 2)
        #expect(String(data: scanned[0].bytes, encoding: .utf8) == "ok")
        #expect(scanned[0].wasTruncated == false)
        #expect(scanned[1].bytes.count == 64)
        #expect(String(data: scanned[1].bytes, encoding: .utf8) == String(repeating: "a", count: 64))
        #expect(scanned[1].wasTruncated == true)
    }

    @Test(arguments: [
        (#"{"type":"message","id":"partial"#, #""}"# + "\n", 1024),
        (#"{"message":"\#(String(repeating: "x", count: 256))"#, #""}"# + "\n", 64),
        (#"{"message":""# + String(repeating: "x", count: 256) + #"\u12"#, #"34"}"# + "\n", 64),
        (#"{"message":""# + String(repeating: "x", count: 300_000), #""}"# + "\n", 64),
        (String(repeating: " ", count: 128) + "tru", "e\n", 64),
        (String(repeating: " ", count: 128) + "fals", "e\n", 64),
        (String(repeating: " ", count: 128) + "nul", "l\n", 64),
        (String(repeating: "9", count: 300_000) + "e-", "2\n", 64),
        ("1", "2\n", 64),
        (String(repeating: " ", count: 128) + "1", "2\n", 64),
    ] as [(String, String, Int)])
    func `jsonl scanner retries incomplete records after append`(
        initial: String, completion: String, limit: Int) throws
    {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("appending.jsonl")
        try initial.write(to: fileURL, atomically: true, encoding: .utf8)

        var firstPass: [CostUsageJsonl.Line] = []
        let resumeOffset = try CostUsageJsonl.scan(fileURL: fileURL, maxLineBytes: limit, prefixBytes: limit) {
            firstPass.append($0)
        }
        #expect(firstPass.isEmpty)
        #expect(resumeOffset == 0)

        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(completion.utf8))

        var secondPass: [CostUsageJsonl.Line] = []
        let endOffset = try CostUsageJsonl.scan(
            fileURL: fileURL, offset: resumeOffset, maxLineBytes: limit, prefixBytes: limit)
        {
            secondPass.append($0)
        }
        let record = Data((initial + completion.dropLast()).utf8)
        #expect(secondPass.count == 1)
        let line = try #require(secondPass.first)
        #expect(line.wasTruncated == (record.count > limit))
        #expect(line.bytes == record.prefix(limit))
        #expect(endOffset == Int64(Data((initial + completion).utf8).count))
    }

    @Test(arguments: [
        (#"{"type":"message","id":"complete"}"#, 1024, 1024),
        (#"{"message":"\#(String(repeating: "x", count: 256))"}"#, 64, 64),
        ("12 ", 64, 64),
        (#"{"message":"\#(String(repeating: "x", count: 128))"}"#, 1024, 64),
    ] as [(String, Int, Int)])
    func `jsonl scanner accepts complete EOF records and retains their prefix`(
        record: String, maxLineBytes: Int, prefixBytes: Int) throws
    {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("final-record.jsonl")
        try record.write(to: fileURL, atomically: true, encoding: .utf8)

        var scanned: [CostUsageJsonl.Line] = []
        let endOffset = try CostUsageJsonl.scan(
            fileURL: fileURL, maxLineBytes: maxLineBytes, prefixBytes: prefixBytes)
        {
            scanned.append($0)
        }
        #expect(scanned.count == 1)
        let line = try #require(scanned.first)
        #expect(line.wasTruncated == (record.utf8.count > prefixBytes))
        #expect(line.bytes == Data(record.utf8).prefix(prefixBytes))
        #expect(endOffset == Int64(Data(record.utf8).count))
    }

    @Test
    func `jsonl scanner ignores nested delimiters inside strings`() throws {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("string-delimiters.jsonl", isDirectory: false)
        let message = String(repeating: "{[", count: 64) + #""nested""#
        let recordData = try JSONEncoder().encode(["message": message])
        try recordData.write(to: fileURL)

        var scanned: [CostUsageJsonl.Line] = []
        let endOffset = try CostUsageJsonl.scan(
            fileURL: fileURL,
            maxLineBytes: 64,
            prefixBytes: 64)
        { line in
            scanned.append(line)
        }

        #expect(scanned.count == 1)
        #expect(scanned[0].wasTruncated)
        #expect(scanned[0].bytes.count == 64)
        #expect(endOffset == Int64(recordData.count))
    }

    @Test
    func `jsonl scanner commits only complete CRLF records`() throws {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("crlf.jsonl", isDirectory: false)
        let firstRecord = #"{"id":1}"#
        let partialRecord = #"{"id":"par"#
        let initial = firstRecord + "\r\n" + partialRecord
        try initial.write(to: fileURL, atomically: true, encoding: .utf8)

        var firstPass: [String?] = []
        let resumeOffset = try CostUsageJsonl.scan(
            fileURL: fileURL,
            maxLineBytes: 1024,
            prefixBytes: 1024)
        { line in
            firstPass.append(String(bytes: line.bytes, encoding: .utf8))
        }

        #expect(firstPass == [firstRecord + "\r"])
        #expect(resumeOffset == Int64(Data((firstRecord + "\r\n").utf8).count))

        let completion = #"tial"}"# + "\r\n"
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(completion.utf8))

        var secondPass: [String?] = []
        let endOffset = try CostUsageJsonl.scan(
            fileURL: fileURL,
            offset: resumeOffset,
            maxLineBytes: 1024,
            prefixBytes: 1024)
        { line in
            secondPass.append(String(bytes: line.bytes, encoding: .utf8))
        }

        let completedRecord = partialRecord + #"tial"}"# + "\r"
        #expect(secondPass == [completedRecord])
        #expect(endOffset == Int64(Data((initial + completion).utf8).count))
    }

    @Test
    func `bounded jsonl scanner yields after a chunk and resumes the same record`() throws {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("time-sliced.jsonl", isDirectory: false)
        let first = #"{"message":"\#(String(repeating: "x", count: 300_000))"}"#
        let second = #"{"message":"done"}"#
        try "\(first)\n\(second)\n".write(to: fileURL, atomically: true, encoding: .utf8)

        var firstPassLines: [CostUsageJsonl.Line] = []
        let firstProgress = try CostUsageJsonl.scanBounded(
            fileURL: fileURL,
            maxLineBytes: 400_000,
            prefixBytes: 400_000,
            maxBytesToRead: nil,
            resumeState: nil,
            shouldStop: { $0 >= 256 * 1024 },
            onLine: { line in
                firstPassLines.append(line)
            })

        #expect(firstPassLines.isEmpty)
        #expect(firstProgress.readOffset == 256 * 1024)
        #expect(firstProgress.committedOffset == 0)
        let resumeState = try #require(firstProgress.resumeState)

        var resumedLines: [String] = []
        let completed = try CostUsageJsonl.scanBounded(
            fileURL: fileURL,
            maxLineBytes: 400_000,
            prefixBytes: 400_000,
            maxBytesToRead: nil,
            resumeState: resumeState,
            onLine: { line in
                resumedLines.append(String(data: line.bytes, encoding: .utf8) ?? "")
            })

        #expect(resumedLines == [first, second])
        #expect(completed.resumeState == nil)
        #expect(completed.committedOffset == Int64(Data("\(first)\n\(second)\n".utf8).count))
    }

    @Test
    func `capped reads cross a multi megabyte compacted line after persisted resumes`() throws {
        let root = try self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("compacted.jsonl")
        let padding = String(repeating: "x", count: 2_000_000)
        let compacted = #"{"type":"compacted","payload":{"replacement_history":[{"text":"\#(padding)"}]}}"#
        let tokenCount = #"{"type":"event_msg","payload":{"type":"token_count"}}"#
        let contents = compacted + "\n" + tokenCount + "\n"
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        var state: CostUsageJsonl.ResumeState?
        var offset: Int64 = 0
        var lines: [CostUsageJsonl.Line] = []
        for _ in 0..<20 {
            let progress = try CostUsageJsonl.scanBounded(
                fileURL: fileURL,
                maxLineBytes: 1024,
                prefixBytes: 128,
                maxBytesToRead: 128 * 1024,
                resumeState: state,
                onLine: { lines.append($0) })
            #expect(progress.readOffset > offset)
            offset = progress.readOffset
            guard let resume = progress.resumeState else { break }
            state = try JSONDecoder().decode(
                CostUsageJsonl.ResumeState.self, from: JSONEncoder().encode(resume))
        }
        #expect(offset == Int64(contents.utf8.count))
        #expect(lines.count == 2)
        #expect(lines.first?.wasTruncated == true)
        #expect(lines.last.flatMap { String(data: $0.bytes, encoding: .utf8) } == tokenCount)
    }

    @Test
    func `bulk tail state matches the bytewise state machine at every split`() {
        // Escapes, escaped quotes and backslashes, nested containers, scalars, and whitespace
        // exercise every state the bulk string skip can cross, including splits mid-escape.
        let fragments: [String] = [
            #"{"a":"x\"y","b":[1,2.5e-3,true,null,false],"c":{"d":"\\"}}"#,
            #"{"t":"\\\"\\\\\"","u":"\n\t\u00e9","v":[[{}],[]]}"#,
            #""lone string with \" escaped quote and trailing backslash \\""#,
            #"-12.5E+7 "#,
            "true ",
            "nul",
            #"{"open":"unterminated \"#,
            #"  [ "spaced" , { "k" : "v" } ]  "#,
            #"{"payload":"\#(String(repeating: "QUJD", count: 4096))"}"#,
            "}}]] stray closers \" quote",
        ]
        var seed: UInt64 = 0x5EED
        func next(_ upperBound: Int) -> Int {
            // Deterministic LCG so a failure reproduces.
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(max(1, upperBound)))
        }
        for fragment in fragments {
            let bytes = Array(fragment.utf8)
            #expect(CostUsageJsonl.bulkTailStateMatchesBytewiseForTesting(bytes, splits: []))
            for cut in 0...min(bytes.count, 96) {
                #expect(CostUsageJsonl.bulkTailStateMatchesBytewiseForTesting(bytes, splits: [cut]))
            }
        }
        let alphabet = Array(#"{}[]":,\ ntrufalse0123456789.-+eExyz"#.utf8)
        for _ in 0..<2000 {
            let length = next(160)
            let bytes = (0..<length).map { _ in alphabet[next(alphabet.count)] }
            let splits = (0..<next(6)).map { _ in next(length + 1) }
            #expect(CostUsageJsonl.bulkTailStateMatchesBytewiseForTesting(bytes, splits: splits))
        }
    }

    private func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "codexbar-cost-usage-jsonl-\(UUID().uuidString)",
            isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
