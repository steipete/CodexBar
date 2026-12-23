import Foundation
import Testing
@testable import CodexBarCore

private final class MetadataDirectoryCounter: FileManager, @unchecked Sendable {
    private(set) var reads: [URL] = []

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL]
    {
        self.reads.append(url)
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

struct AgentSessionIdleWorkTests {
    @Test
    func `one idle hour lists each shared state directory once per scan`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentSessionIdleWorkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = ["first", "second"].map { root.appendingPathComponent($0, isDirectory: true) }
        for project in projects {
            try FileManager.default.createDirectory(
                at: project.appendingPathComponent("state"), withIntermediateDirectories: true)
        }
        // Both projects resolve the same database but remain distinct working-directory inputs.
        try "sqlite_home = '\(root.path)'\n".write(
            to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rollouts = (0..<128).map { index in
            LocalAgentSessionScanner.Rollout(
                url: root.appendingPathComponent("rollout-\(index).jsonl"),
                modifiedAt: now,
                metadata: CodexRolloutMetadata(
                    sessionID: "session-\(index)",
                    cwd: projects[index % 2].path,
                    originator: nil,
                    source: "cli"))
        }
        let index = rollouts.map {
            "{\"id\":\"\($0.metadata.sessionID)\",\"thread_name\":\"Synthetic title\"}"
        }.joined(separator: "\n") + "\n"
        try index.write(to: root.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        let fileManager = MetadataDirectoryCounter()

        // The existing Agent Sessions scheduler requests one local scan every 30 seconds.
        for _ in 0..<120 {
            let metadata = LocalAgentSessionScanner.codexThreadMetadata(
                rollouts: rollouts, codexHomeDirectory: root, environment: [:], fileManager: fileManager)
            #expect(metadata.count == 128)
            #expect(metadata.values.allSatisfy { $0.title == "Synthetic title" })
        }

        print("IDLE-HOUR scans=120 rollouts=128 metadata-directory-reads=\(fileManager.reads.count)")
        #expect(fileManager.reads.count == 120)
        #expect(Set(fileManager.reads) == [root])

        // A later scan still reads edits and resolves relative state roots separately for each project.
        try "".write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        try index.replacingOccurrences(of: "Synthetic title", with: "Renamed title").write(
            to: root.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        let refreshed = LocalAgentSessionScanner.codexThreadMetadata(
            rollouts: rollouts,
            codexHomeDirectory: root,
            environment: ["CODEX_SQLITE_HOME": "state"],
            fileManager: fileManager)
        #expect(refreshed.count == 128)
        #expect(refreshed.values.allSatisfy { $0.title == "Renamed title" })
        let expectedRoots = Set(projects.map { $0.appendingPathComponent("state", isDirectory: true) })
        #expect(Set(fileManager.reads.suffix(2)) == expectedRoots)
    }
}
