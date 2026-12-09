import Foundation
import Testing
@testable import CodexBarCore

struct CostUsageCanonicalProjectPathPrivacyTests {
    @Test(arguments: [
        "Documents/Codex/2026-12-08/chat-1",
        "Desktop/project",
        "Downloads/archive",
        "Library/Mobile Documents/com~apple~CloudDocs/repo",
        "Library/CloudStorage/OneDrive-Personal/repo",
    ])
    func `protected home subdirectories never probe filesystem or launch git`(relativePath: String) throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let protectedDir = env.home.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: protectedDir, withIntermediateDirectories: true)

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            },
            filesystemProbeObserver: { path in
                probes.recordFilesystem(path)
            })

        let resolved = resolver.canonicalProjectPath(for: protectedDir.path)
        #expect(resolved == protectedDir.path)
        #expect(probes.gitCalls.isEmpty)
        #expect(probes.filesystemProbes.isEmpty)
    }

    #if os(macOS)
    @Test
    func `macOS case variants of protected directories never probe filesystem or launch git`() throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let docsDir = env.home.appendingPathComponent("Documents/Codex/chat-1", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        let lowercasePath = env.home.appendingPathComponent("documents/Codex/chat-1", isDirectory: true).path

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            },
            filesystemProbeObserver: { path in
                probes.recordFilesystem(path)
            })

        let resolved = resolver.canonicalProjectPath(for: lowercasePath)
        #expect(resolved == lowercasePath)
        #expect(probes.gitCalls.isEmpty)
        #expect(probes.filesystemProbes.isEmpty)
    }
    #endif

    @Test
    func `volumes paths never probe filesystem or launch git`() throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            },
            filesystemProbeObserver: { path in
                probes.recordFilesystem(path)
            })

        let volumePath = "/Volumes/ExternalDrive/repo"
        let resolved = resolver.canonicalProjectPath(for: volumePath)
        #expect(resolved == volumePath)
        #expect(probes.gitCalls.isEmpty)
        #expect(probes.filesystemProbes.isEmpty)
    }

    @Test
    func `symlink pointing into protected folder stops before statting target or launching git`() throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let protectedRepo = env.home.appendingPathComponent("Documents/protected-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: protectedRepo, withIntermediateDirectories: true)
        let safeDir = env.home.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: safeDir, withIntermediateDirectories: true)
        let symlink = safeDir.appendingPathComponent("link-to-docs")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: protectedRepo)

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            },
            filesystemProbeObserver: { path in
                probes.recordFilesystem(path)
            })

        let subdirThroughSymlink = symlink.appendingPathComponent("Sources", isDirectory: true).path
        let resolved = resolver.canonicalProjectPath(for: subdirThroughSymlink)
        #expect(resolved == subdirThroughSymlink)
        #expect(probes.gitCalls.isEmpty)
        #expect(probes.filesystemProbes.allSatisfy { !$0.lowercased().contains("/documents") })
    }

    @Test(arguments: [false, true])
    func `linked worktree with gitdir in Documents derives main repo without git or protected stats`(
        useRelativeGitDir: Bool) throws
    {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let worktreeRoot = env.home.appendingPathComponent(".codex/worktrees/wt1/my-repo", isDirectory: true)
        let nestedCwd = worktreeRoot.appendingPathComponent("Sources/App", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedCwd, withIntermediateDirectories: true)

        let gitDirValue = useRelativeGitDir
            ? "../../../../Documents/my-repo/.git/worktrees/wt1"
            : "\(env.home.path)/Documents/my-repo/.git/worktrees/wt1"
        try "gitdir: \(gitDirValue)\n".write(
            to: worktreeRoot.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8)

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            },
            filesystemProbeObserver: { path in
                probes.recordFilesystem(path)
            })

        let expectedMainRepo = env.resolvedHome.appendingPathComponent("Documents/my-repo", isDirectory: true).path
        let expectedAlternate = env.home.appendingPathComponent("Documents/my-repo", isDirectory: true).path
        let resolved = resolver.canonicalProjectPath(for: nestedCwd.path)
        #expect(resolved == expectedMainRepo || resolved == expectedAlternate)
        #expect(probes.gitCalls.isEmpty)
        #expect(probes.filesystemProbes.allSatisfy { !$0.lowercased().contains("/documents") })
    }

    @Test
    func `linked worktree with opaque gitdir in Documents fails closed without git or protected stats`() throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let worktreeRoot = env.home.appendingPathComponent(".codex/worktrees/wt2/custom", isDirectory: true)
        try FileManager.default.createDirectory(at: worktreeRoot, withIntermediateDirectories: true)
        try "gitdir: \(env.home.path)/Documents/custom-gitdir\n".write(
            to: worktreeRoot.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8)

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            },
            filesystemProbeObserver: { path in
                probes.recordFilesystem(path)
            })

        let resolved = resolver.canonicalProjectPath(for: worktreeRoot.path)
        #expect(resolved == worktreeRoot.path)
        #expect(probes.gitCalls.isEmpty)
        #expect(probes.filesystemProbes.allSatisfy { !$0.lowercased().contains("/documents") })
    }

    @Test
    func `unprotected non-git folder does not launch git`() throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let plainDir = env.home.appendingPathComponent("workspace/notes", isDirectory: true)
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let probes = ProbeRecorder()
        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.home,
            environment: ["HOME": env.home.path],
            gitWorktreeListRunner: { projectPath, _ in
                probes.recordGit(projectPath)
                return nil
            })

        let resolved = resolver.canonicalProjectPath(for: plainDir.path)
        #expect(resolved == plainDir.path)
        #expect(probes.gitCalls.isEmpty)
    }

    @Test
    func `safe unprotected repository and linked worktree still canonicalize to source repo`() async throws {
        let env = try PrivacyFixtureEnvironment()
        defer { env.cleanup() }

        let repoPath = env.resolvedHome.appendingPathComponent("code/safe-repo", isDirectory: true).path
        let worktreePath = env.resolvedHome
            .appendingPathComponent(".codex/worktrees/abcd/safe-repo", isDirectory: true)
            .path
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: repoPath, isDirectory: true),
            withIntermediateDirectories: true)
        try await Self.runGit(["init", repoPath])
        try await Self.runGit(["-C", repoPath, "config", "user.email", "codexbar-test@example.com"])
        try await Self.runGit(["-C", repoPath, "config", "user.name", "CodexBar Test"])
        try await Self.runGit(["-C", repoPath, "config", "commit.gpgsign", "false"])
        try "hello\n".write(
            to: URL(fileURLWithPath: repoPath).appendingPathComponent("README.md"),
            atomically: false,
            encoding: .utf8)
        try await Self.runGit(["-C", repoPath, "add", "README.md"])
        try await Self.runGit(["-C", repoPath, "commit", "-m", "init"])
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: worktreePath).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try await Self.runGit(["-C", repoPath, "worktree", "add", "-b", "wt-branch", worktreePath])

        let resolver = CostUsageScanner.CodexCanonicalProjectPathResolver(
            homeDirectory: env.resolvedHome,
            environment: ["HOME": env.resolvedHome.path])

        #expect(resolver.canonicalProjectPath(for: worktreePath) == repoPath)
        #expect(resolver.canonicalProjectPath(for: repoPath) == repoPath)
    }

    private static func runGit(_ arguments: [String]) async throws {
        _ = try await SubprocessRunner.run(
            binary: "/usr/bin/env",
            arguments: ["git"] + arguments,
            environment: ProcessInfo.processInfo.environment,
            timeout: 15,
            maxOutputBytes: 1024 * 1024,
            label: "git privacy fixture")
    }

    private struct PrivacyFixtureEnvironment {
        let root: URL
        let home: URL
        let resolvedHome: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("codexbar-privacy-\(UUID().uuidString)", isDirectory: true)
            let home = root.appendingPathComponent("home", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            self.root = root
            self.home = home
            self.resolvedHome = home.resolvingSymlinksInPath().standardizedFileURL
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: self.root)
        }
    }

    private final class ProbeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var recordedGitCalls: [String] = []
        private var recordedFilesystemProbes: [String] = []

        func recordGit(_ path: String) {
            self.lock.withLock { self.recordedGitCalls.append(path) }
        }

        func recordFilesystem(_ path: String) {
            self.lock.withLock { self.recordedFilesystemProbes.append(path) }
        }

        var gitCalls: [String] {
            self.lock.withLock { self.recordedGitCalls }
        }

        var filesystemProbes: [String] {
            self.lock.withLock { self.recordedFilesystemProbes }
        }
    }
}
