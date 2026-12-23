import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeCLIAuthStatusProbeTests {
    @Test
    func `parses logged in status`() {
        #expect(ClaudeCLIAuthStatusProbe.parseLoggedIn(#"{"loggedIn":true,"authMethod":"claude.ai"}"#))
    }

    @Test
    func `rejects logged out and malformed status`() {
        #expect(!ClaudeCLIAuthStatusProbe.parseLoggedIn(#"{"loggedIn":false,"authMethod":"none"}"#))
        #expect(!ClaudeCLIAuthStatusProbe.parseLoggedIn("not-json"))
        #expect(!ClaudeCLIAuthStatusProbe.parseLoggedIn(#"{"authMethod":"none"}"#))
        #expect(ClaudeCLIAuthStatusProbe.parseStatus(#"{"loggedIn":false}"#) == .loggedOut)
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

        let loggedIn = await ClaudeCLIAuthStatusProbe.isLoggedIn(
            binary: binary.path,
            environment: [ClaudeConfigPaths.configDirectoryEnvironmentKey: "relative-profile"],
            workingDirectory: workingDirectory)

        #expect(loggedIn)
        #expect(try String(contentsOf: invocationLog, encoding: .utf8) == "\(workingDirectory.path)|yes\n")
    }

    @Test
    func `timed out auth can finish without overlapping a subsequent probe`() async throws {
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
