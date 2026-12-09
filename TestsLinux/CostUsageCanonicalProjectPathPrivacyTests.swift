import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageCanonicalProjectPathPrivacyTests {
    @Test
    func `protected session folders retain their path without filesystem access`() {
        let files = RecordingFileManager()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: URL(fileURLWithPath: "/synthetic"), fileManager: files)
        for path in [
            "/synthetic/Documents/chat",
            "/synthetic/Desktop/repo",
            "/synthetic/Downloads/repo",
            "/synthetic/Library/Mobile Documents/repo",
            "/synthetic/Library/CloudStorage/repo",
            "/Volumes/external/repo", "/System/Volumes/Data/synthetic/Documents/chat",
            "/synthetic/documents/chat",
            "/synthetic/code/../Documents/chat",
        ] {
            #expect(resolver.canonicalProjectPath(for: path) == path)
        }
        #expect(files.probes.isEmpty)
    }

    @Test
    func `linked worktrees derive protected source paths without accessing them`() {
        let files = RecordingFileManager()
        files.gitFiles["/synthetic/worktree/.git"] = "gitdir: ../Documents/repo/.git/worktrees/task\n"
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: URL(fileURLWithPath: "/synthetic"), fileManager: files)
        #expect(resolver.canonicalProjectPath(for: "/synthetic/worktree/Sources") == "/synthetic/Documents/repo")
        #expect(!files.probes.contains { $0.contains("/Documents") })
    }

    @Test
    func `safe repositories group nested paths and opaque git pointers keep the original path`() {
        let files = RecordingFileManager()
        files.gitDirectories.insert("/synthetic/repo/.git")
        files.gitFiles["/synthetic/opaque/.git"] = "gitdir: /synthetic/Documents/custom\n"
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: URL(fileURLWithPath: "/synthetic"), fileManager: files)
        #expect(resolver.canonicalProjectPath(for: "/synthetic/repo/Sources") == "/synthetic/repo")
        #expect(resolver.canonicalProjectPath(for: "/synthetic/opaque") == "/synthetic/opaque")
        #expect(!files.probes.contains { $0.contains("/Documents") })
    }

    @Test
    func `directory and git symlinks do not read protected targets`() {
        let files = RecordingFileManager()
        files.links["/synthetic/link"] = "/synthetic/Documents"
        files.links["/synthetic/repo/.git"] = "/synthetic/Documents/repo/.git"
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: URL(fileURLWithPath: "/synthetic"), fileManager: files)
        #expect(resolver.canonicalProjectPath(for: "/synthetic/link/project") == "/synthetic/link/project")
        #expect(resolver.canonicalProjectPath(for: "/synthetic/repo") == "/synthetic/repo")
        #expect(!files.probes.contains { $0.contains("/Documents") })
    }

    private final class RecordingFileManager: FileManager, @unchecked Sendable {
        var probes: [String] = []
        var gitFiles: [String: String] = [:]
        var gitDirectories: Set<String> = []
        var links: [String: String] = [:]

        override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
            self.probes.append(path)
            return false
        }

        override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
            self.probes.append(path)
            if self.links[path] != nil { return [.type: FileAttributeType.typeSymbolicLink] }
            if let text = self.gitFiles[path] {
                return [.type: FileAttributeType.typeRegular, .size: NSNumber(value: text.utf8.count)]
            }
            if path.hasSuffix("/.git"), !self.gitDirectories.contains(path) {
                throw CocoaError(.fileNoSuchFile)
            }
            return [.type: FileAttributeType.typeDirectory]
        }

        override func contents(atPath path: String) -> Data? {
            self.probes.append(path)
            return self.gitFiles[path].map { Data($0.utf8) }
        }

        override func destinationOfSymbolicLink(atPath path: String) throws -> String {
            self.probes.append(path)
            return try #require(self.links[path])
        }
    }
}
