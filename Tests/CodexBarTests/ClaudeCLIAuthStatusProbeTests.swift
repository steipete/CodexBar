import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeCLIAuthStatusProbeTests {
    @Test
    func `fallback keeps relative credentials and projects outside the private launch directory`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = root.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        case "$PWD" in */CodexBar-ClaudeProbe-*) ;; *) exit 1 ;; esac
        [ "$CLAUDE_SECURESTORAGE_CONFIG_DIR" = "\(root.lastPathComponent)" ] &&
        [ "$CLAUDE_CONFIG_DIR" = "$EXPECTED_PROFILE" ] &&
          echo '{"loggedIn":true}'
        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let profile = ClaudeConfigPaths.fallbackProfileDirectory()
            .appendingPathComponent(root.lastPathComponent, isDirectory: true)
        let env = ["HOME": root.path, "CLAUDE_CONFIG_DIR": root.lastPathComponent, "EXPECTED_PROFILE": profile.path]
        await ClaudeStatusProbe.$dedicatedProbeDirectoryOverrideForTesting
            .withValue(binary.appendingPathComponent("x")) {
                let credentials = ClaudeConfigPaths.credentialsURL(environment: env)
                #expect(credentials == profile.appendingPathComponent(".credentials.json"))
                #expect(ClaudeConfigPaths.costProjectsRoots(environment: env).first?.path == profile.path + "/projects")
                let status = await ClaudeCLIAuthStatusProbe.authenticationStatus(binary: binary.path, environment: env)
                #expect(status == .loggedIn)
            }
    }

    @Test
    func `shared temporary directories cannot supply a relative fallback profile`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        #expect(ClaudeConfigPaths.fallbackProfileDirectory(root) == root)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: root.path)
        #expect(ClaudeConfigPaths.fallbackProfileDirectory(root) == URL.currentDirectory())
    }

    @Test
    func `parses logged in status`() {
        #expect(ClaudeCLIAuthStatusProbe.parseStatus(#"{"loggedIn":true,"authMethod":"claude.ai"}"#) == .loggedIn)
    }

    @Test
    func `rejects logged out and malformed status`() {
        #expect(ClaudeCLIAuthStatusProbe.parseStatus(#"{"loggedIn":false,"authMethod":"none"}"#) == .loggedOut)
        #expect(ClaudeCLIAuthStatusProbe.parseStatus(#"{"authMethod":"none"}"#) == nil)
        #expect(ClaudeCLIAuthStatusProbe.parseStatus("not-json") == nil)
    }

    @Test
    func `auth status uses the Claude owner working directory for relative profiles`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeCLIAuthStatusProbe-\(UUID().uuidString)", isDirectory: true)
        let workingDirectory = root.appendingPathComponent("probe", isDirectory: true)
        let profile = workingDirectory.appendingPathComponent("relative-profile", isDirectory: true)
        let invocationLog = root.appendingPathComponent("invocation.log")
        let binary = root.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: profile.appendingPathComponent(".config.json"))
        defer { try? FileManager.default.removeItem(at: root) }

        let script = """
        #!/bin/sh
        if [ -f "$CLAUDE_CONFIG_DIR/.config.json" ]; then
          FOUND=yes
        else
          FOUND=no
        fi
        printf '%s|%s\n' "$PWD" "$FOUND" > '\(invocationLog.path)'
        printf '%s\n' '{"loggedIn":true,"authMethod":"claude.ai"}'
        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)

        let status = await ClaudeCLIAuthStatusProbe.authenticationStatus(
            binary: binary.path,
            environment: [ClaudeConfigPaths.configDirectoryEnvironmentKey: "relative-profile"],
            workingDirectory: workingDirectory)

        #expect(status == .loggedIn)
        #expect(try String(contentsOf: invocationLog, encoding: .utf8) == "\(workingDirectory.path)|yes\n")
    }

    @Test(.serialized, arguments: [false, true])
    func `timed out auth finishes before the next probe or shutdown`(shutdown: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = root.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        echo start >> events
        if [ ! -e saved ]; then
          /bin/sleep 1
          echo finish >> events
          touch saved
        fi
        echo '{"loggedIn":true}'
        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let first = await ClaudeCLIAuthStatusProbe.authenticationStatus(
            binary: binary.path, environment: [:], workingDirectory: root, timeout: 0.5)
        #expect(first == .unavailable)
        if shutdown {
            await TTYCommandRunner.waitForPendingExits()
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("saved").path))
        }
        let second = await ClaudeCLIAuthStatusProbe.authenticationStatus(
            binary: binary.path, environment: [:], workingDirectory: root)
        #expect(second == .loggedIn)
        let events = try String(contentsOf: root.appendingPathComponent("events"), encoding: .utf8)
        #expect(events == "start\nfinish\nstart\n")
    }

    @Test
    func `nonzero logged out status remains definitive`() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeCLIAuthStatusProbe-\(UUID().uuidString)", isDirectory: true)
        let binary = root.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("#!/bin/sh\nprintf '%s\\n' '{\"loggedIn\":false}'\nexit 1\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)

        let status = await ClaudeCLIAuthStatusProbe.authenticationStatus(
            binary: binary.path,
            environment: [:],
            workingDirectory: root)

        #expect(status == .loggedOut)
    }
}
