import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageClaudeInventoryTests {
    @Test
    func `unchanged folders are listed once and every change is still found`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = try fixture.write("one/a.jsonl")
        try fixture.write("one/deep/b.jsonl")
        try fixture.write("two/c.jsonl")
        #expect(try fixture.names() == ["a.jsonl", "b.jsonl", "c.jsonl"])
        #expect(try fixture.entriesListed() == 0)

        // Appending to a transcript leaves its folder alone, but its stamp must move.
        let before = try fixture.stamps()[first.path]
        let handle = try FileHandle(forWritingTo: first)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more\n".utf8))
        try handle.close()
        let after = try fixture.stamps()[first.path]
        #expect(after != nil && after != before)
        #expect(try fixture.entriesListed() == 0)

        // Only the folder with the new entry is listed: b.jsonl and d.jsonl.
        try fixture.write("one/deep/d.jsonl")
        #expect(try fixture.entriesListed() == 2)
        #expect(try fixture.names() == ["a.jsonl", "b.jsonl", "c.jsonl", "d.jsonl"])

        try FileManager.default.moveItem(at: fixture.url("one/deep"), to: fixture.url("two/moved"))
        #expect(try fixture.stamps().keys.contains(fixture.url("two/moved/d.jsonl").path))
        try FileManager.default.removeItem(at: fixture.url("two"))
        #expect(try fixture.names() == ["a.jsonl"])

        // The same name can come back as another folder.
        try fixture.write("two/e.jsonl")
        #expect(try fixture.names() == ["a.jsonl", "e.jsonl"])
    }

    @Test
    func `a folder that changed just now is listed again`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one/a.jsonl")
        _ = try fixture.stamps(settled: false)
        #expect(try fixture.entriesListed(settled: false) == 2)
        #expect(try fixture.entriesListed() == 2)
        #expect(try fixture.entriesListed() == 0)
    }

    @Test
    func `folders that become hidden or visible are noticed`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one/a.jsonl")
        try fixture.write("two/b.jsonl")
        try fixture.setHidden(true, "one")
        #expect(try fixture.names() == ["b.jsonl"])
        try fixture.setHidden(false, "one")
        #expect(try fixture.names() == ["a.jsonl", "b.jsonl"])
        try fixture.setHidden(true, "two")
        try fixture.setHidden(true, "one/a.jsonl")
        #expect(try fixture.names().isEmpty)
    }

    #if canImport(Darwin)
    @Test
    func `packages are left out and other folders with a dot are read`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("Tool.app/a.jsonl")
        try fixture.write("release-1.2/b.jsonl")
        #expect(try fixture.names() == ["b.jsonl"])
        #expect(try fixture.names() == ["b.jsonl"])
    }
    #endif

    @Test
    func `linked transcripts are read and linked folders are not followed`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let target = try fixture.write("one/a.jsonl")
        try FileManager.default.createSymbolicLink(at: fixture.url("one/link.jsonl"), withDestinationURL: target)
        try FileManager.default.createSymbolicLink(
            at: fixture.url("folder"), withDestinationURL: fixture.url("one"))
        #expect(try fixture.names() == ["a.jsonl", "link.jsonl"])
        #expect(try fixture.names() == ["a.jsonl", "link.jsonl"])
    }

    @Test
    func `a folder that cannot be read fails until it can`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("one/a.jsonl")
        try fixture.write("two/b.jsonl")
        #expect(try fixture.names() == ["a.jsonl", "b.jsonl"])
        let locked = fixture.url("one").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        #expect(throws: (any Error).self) { try fixture.stamps() }
        #expect(throws: (any Error).self) { try fixture.stamps() }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked)
        #expect(try fixture.names() == ["a.jsonl", "b.jsonl"])
    }

    private struct Fixture {
        let root: URL
        let inventory = CostUsageClaudeInventory()

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            self.root = try URL(fileURLWithPath: #require(realpath(base.path, nil).map { path in
                defer { free(path) }
                return String(cString: path)
            }))
        }

        func remove() {
            try? FileManager.default.removeItem(at: self.root)
        }

        func url(_ path: String) -> URL {
            self.root.appendingPathComponent(path)
        }

        @discardableResult
        func write(_ path: String) throws -> URL {
            let url = self.url(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: url)
            return url
        }

        func setHidden(_ hidden: Bool, _ path: String) throws {
            var url = self.url(path)
            var values = URLResourceValues()
            values.isHidden = hidden
            try url.setResourceValues(values)
        }

        /// Settled scans pretend that the last change is long enough ago to trust a folder's change time.
        func stamps(settled: Bool = true) throws -> CostUsageClaudeInventory.Stamps {
            try self.inventory.stamps(in: [self.root], now: Date().addingTimeInterval(settled ? 60 : 0))
        }

        func names() throws -> [String] {
            try self.stamps().keys.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
        }

        func entriesListed(settled: Bool = true) throws -> Int {
            let recorder = CostUsageScanner.ClaudeScanWorkRecorder()
            _ = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(recorder) {
                try self.stamps(settled: settled)
            }
            return recorder.inventoryURLCount
        }
    }
}
