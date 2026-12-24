import Foundation
import Testing
@testable import CodexBarCore

struct ExecutableSearchSecurityTests {
    @Test
    func `plugin resources cannot come from an unrelated app bundle`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Unrelated.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try #require(CodexBarCoreResources.bundle)
        try FileManager.default.copyItem(
            at: source.bundleURL.resolvingSymlinksInPath(),
            to: resources.appendingPathComponent("CodexBar_CodexBarCore.bundle"))
        let resolved = try CodexBarCoreResources.resolve(
            mainBundle: #require(Bundle(url: app)),
            executableURL: root.appendingPathComponent("real-binary"),
            swiftPMBuildDirectory: nil)
        #expect(resolved == nil)
    }

    @Test
    func `implicit lookup ignores relative PATH entries`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let planted = root.appendingPathComponent("synthetic-tool")
        try FakeExecutable.install("printf planted", at: planted)
        let relativeDirectory = String(repeating: "../", count: URL(fileURLWithPath: FileManager.default
                .currentDirectoryPath).pathComponents.count - 1) + root.path.dropFirst()
        #expect(FileManager.default.isExecutableFile(atPath: relativeDirectory + "/synthetic-tool"))
        let found = BinaryLocator.resolve(
            CLITool(name: "synthetic-tool", overrideKey: "SYNTHETIC_TOOL_PATH") { _ in [] },
            env: ["PATH": relativeDirectory],
            loginPATH: [".", relativeDirectory],
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: .default,
            home: root.path)
        #expect(found == nil)
    }

    @Test(arguments: [
        "directory",
        "symlink to a directory",
    ])
    func `implicit lookup skips a folder that shares the program's name`(decoy: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let searched = root.appendingPathComponent("searched")
        let installed = root.appendingPathComponent("installed/synthetic-tool")
        try FileManager.default.createDirectory(at: searched, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let decoyPath = searched.appendingPathComponent("synthetic-tool")
        if decoy == "directory" {
            try FileManager.default.createDirectory(at: decoyPath, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("elsewhere"),
                withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: decoyPath, withDestinationURL: root.appendingPathComponent("elsewhere"))
        }
        // isExecutableFile(atPath:) follows the execute bit, and a directory carries it.
        #expect(FileManager.default.isExecutableFile(atPath: decoyPath.path))
        let program = root.appendingPathComponent("real-tool")
        try FakeExecutable.install("printf installed", at: program)
        try FileManager.default.createSymbolicLink(at: installed, withDestinationURL: program)
        let found = BinaryLocator.resolve(
            CLITool(name: "synthetic-tool", overrideKey: "SYNTHETIC_TOOL_PATH") { _ in [] },
            env: ["PATH": "\(searched.path):\(installed.deletingLastPathComponent().path)"],
            loginPATH: nil,
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: .default,
            home: root.path)
        #expect(found == installed.path)
    }

    @Test
    func `explicit override pointing at a folder is ignored`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("synthetic-tool")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let found = BinaryLocator.resolve(
            CLITool(name: "synthetic-tool", overrideKey: "SYNTHETIC_TOOL_PATH") { _ in [] },
            env: ["SYNTHETIC_TOOL_PATH": folder.path],
            loginPATH: nil,
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: .default,
            home: root.path)
        #expect(found == nil)
    }

    @Test
    func `subprocess launcher reports a folder as a missing binary`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("synthetic-tool")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        await #expect {
            try await SubprocessRunner.run(
                binary: folder.path,
                arguments: [],
                environment: [:],
                timeout: 5,
                label: "synthetic folder fixture")
        } throws: { error in
            guard case let SubprocessRunnerError.binaryNotFound(binary) = error else { return false }
            return binary.hasSuffix("synthetic-tool")
        }
    }

    @Test
    func `explicit relative shell and PTY executables remain usable`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let planted = root.appendingPathComponent("synthetic-tool")
        try FakeExecutable.install("printf planted", at: planted)
        let relative = String(repeating: "../", count: URL(fileURLWithPath: FileManager.default
                .currentDirectoryPath).pathComponents.count - 1) + planted.path.dropFirst()
        let shell = try #require(ShellCommandLocator.runShellCommand(
            shell: relative, arguments: [], timeout: 5))
        #expect(String(data: shell, encoding: .utf8) == "planted")
        #expect(TTYCommandRunner.which(relative) == planted.standardizedFileURL.path)
        let result = try TTYCommandRunner().run(
            binary: relative,
            send: "",
            options: .init(timeout: 5, baseEnvironment: ["PATH": "/usr/bin:/bin"], initialDelay: 0))
        #expect(result.text == "planted")
    }

    @Test
    func `tailscale candidates exclude relative search directories`() {
        let candidates = RemoteSessionFetcher.tailscaleBinaryCandidates(path: ":.:tools:/usr/bin")
        #expect(candidates.allSatisfy { $0.hasPrefix("/") })
        #expect(candidates.contains("/usr/bin/tailscale"))
    }

    @Test
    func `child PATH removes working directory entries and retains absolute install paths`() {
        let path = PathBuilder.effectivePATH(
            purposes: [.tty],
            env: ["PATH": ":.:tools:../bin:/usr/bin:"],
            loginPATH: ["", ".", "bin", "/custom/bin"])
        #expect(path == "/custom/bin:/usr/bin")
        #expect(PathBuilder.effectivePATH(purposes: [.rpc], env: ["PATH": ".:bin:"], loginPATH: nil)
            == "/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test
    func `child interpreter search ignores a planted relative PATH directory`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let relative = String(repeating: "../", count: URL(fileURLWithPath: FileManager.default
                .currentDirectoryPath).pathComponents.count - 1) + root.path.dropFirst()
        try FakeExecutable.install("printf planted", at: root.appendingPathComponent("synthetic-tool"))
        let trusted = root.appendingPathComponent("trusted")
        try FileManager.default.createDirectory(at: trusted, withIntermediateDirectories: true)
        try FakeExecutable.install("printf trusted", at: trusted.appendingPathComponent("synthetic-tool"))
        let result = try await SubprocessRunner.run(
            binary: "/usr/bin/env",
            arguments: ["synthetic-tool"],
            environment: ["PATH": relative + ":" + trusted.path],
            timeout: 5,
            label: "synthetic PATH fixture")
        #expect(result.stdout == "trusted")
    }

    @Test
    func `explicit relative subprocess executable remains usable`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let planted = root.appendingPathComponent("synthetic-tool")
        try FakeExecutable.install("printf planted", at: planted)
        let relative = String(repeating: "../", count: URL(fileURLWithPath: FileManager.default
                .currentDirectoryPath).pathComponents.count - 1) + planted.path.dropFirst()
        let result = try await SubprocessRunner.run(
            binary: relative,
            arguments: [],
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: 5,
            currentDirectoryURL: root,
            label: "synthetic explicit executable fixture")
        #expect(result.stdout == "planted")
    }
}
