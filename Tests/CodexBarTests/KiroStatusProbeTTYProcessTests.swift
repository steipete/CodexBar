import Foundation
import Testing
@testable import CodexBarCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

extension KiroStatusProbeTests {
    @Test
    func `tty runner hard stops a process that ignores SIGTERM`() async throws {
        let readyFile = Self.temporaryMarker("hard-stop-ready")
        let startFile = Self.temporaryMarker("hard-stop-start")
        let cliURL = try self.makeTTYCLI(
            """
            #!/bin/sh
            : > "$1"
            while [ ! -e "$2" ]; do sleep 0.01; done
            trap '' TERM
            printf 'https://example.com/partial-output\n'
            while true; do sleep 1; done
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [readyFile, startFile]) }

        let result = try await KiroProcessTestSupport.runTTYAfterFixtureReady(
            binary: cliURL,
            readyFile: readyFile,
            startFile: startFile,
            options: .init(
                timeout: 30,
                idleTimeout: 0.1,
                extraArgs: [readyFile.path, startFile.path]))

        #expect(result.completion == .idleTimeout)
        #expect(result.text.contains("partial-output"))
    }

    @Test
    func `tty runner kills a pipe holder that escapes the process group`() async throws {
        let childPIDFile = Self.temporaryMarker("escaped", pathExtension: "pid")
        let readyFile = Self.temporaryMarker("escaped-ready")
        let startFile = Self.temporaryMarker("escaped-start")
        let cliURL = try self.makeTTYCLI(
            """
            #!/usr/bin/python3
            import os
            import subprocess
            import sys
            import time

            child = subprocess.Popen(
                [
                    sys.executable,
                    "-c",
                    "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)",
                ],
                start_new_session=True,
            )
            with open(sys.argv[1], "w") as handle:
                handle.write(str(child.pid))
            with open(sys.argv[2], "w"):
                pass
            while not os.path.exists(sys.argv[3]):
                time.sleep(0.01)
            print("partial output", flush=True)
            time.sleep(30)
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [childPIDFile, readyFile, startFile]) }

        let result = try await KiroProcessTestSupport.runTTYAfterFixtureReady(
            binary: cliURL,
            readyFile: readyFile,
            startFile: startFile,
            options: .init(
                timeout: 30,
                idleTimeout: 0.1,
                extraArgs: [childPIDFile.path, readyFile.path, startFile.path]))

        #expect(result.completion == .idleTimeout)
        #expect(result.text.contains("partial output"))

        let childPID = try await KiroProcessTestSupport.waitForPID(in: childPIDFile)
        defer { _ = kill(childPID, SIGKILL) }
        try await KiroProcessTestSupport.waitForExit(
            of: childPID,
            timeout: .seconds(20),
            description: "the escaped PTY output holder to exit")
        #expect(kill(childPID, 0) == -1)
    }

    @Test
    func `tty runner cleans a same group helper after normal exit`() async throws {
        let childPIDFile = Self.temporaryMarker("normal-exit", pathExtension: "pid")
        let readyFile = Self.temporaryMarker("normal-exit-ready")
        let startFile = Self.temporaryMarker("normal-exit-start")
        let cliURL = try self.makeTTYCLI(
            """
            #!/usr/bin/python3
            import os
            import signal
            import sys
            import time

            child = os.fork()
            if child == 0:
                os.close(1)
                os.close(2)
                signal.signal(signal.SIGTERM, signal.SIG_IGN)
                with open(sys.argv[1], "w") as handle:
                    handle.write(str(os.getpid()))
                time.sleep(30)
                os._exit(0)

            while not os.path.exists(sys.argv[1]):
                time.sleep(0.01)
            with open(sys.argv[2], "w"):
                pass
            while not os.path.exists(sys.argv[3]):
                time.sleep(0.01)
            print("parent complete", flush=True)
            os._exit(0)
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [childPIDFile, readyFile, startFile]) }

        let result = try await KiroProcessTestSupport.runTTYAfterFixtureReady(
            binary: cliURL,
            readyFile: readyFile,
            startFile: startFile,
            options: .init(
                timeout: 30,
                extraArgs: [childPIDFile.path, readyFile.path, startFile.path]))

        #expect(result.completion == .processExited(status: 0))
        #expect(result.text.contains("parent complete"))

        let childPID = try await KiroProcessTestSupport.waitForPID(in: childPIDFile)
        defer { _ = kill(childPID, SIGKILL) }
        try await KiroProcessTestSupport.waitForExit(
            of: childPID,
            timeout: .seconds(20),
            description: "the same-group PTY helper to exit")
        #expect(kill(childPID, 0) == -1)
    }

    @Test
    func `tty runner preserves completed no-output failure status`() async throws {
        let readyFile = Self.temporaryMarker("empty-exit-ready")
        let startFile = Self.temporaryMarker("empty-exit-start")
        let cliURL = try self.makeTTYCLI(
            """
            #!/bin/sh
            : > "$1"
            while [ ! -e "$2" ]; do sleep 0.01; done
            exit 23
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [readyFile, startFile]) }

        let result = try await KiroProcessTestSupport.runTTYAfterFixtureReady(
            binary: cliURL,
            readyFile: readyFile,
            startFile: startFile,
            options: .init(
                timeout: 30,
                extraArgs: [readyFile.path, startFile.path],
                returnOnEmptyProcessExit: true))

        #expect(result.text.isEmpty)
        #expect(result.completion == .processExited(status: 23))
    }

    @Test
    func `tty runner cancellation terminates the process`() async throws {
        let pidFile = Self.temporaryMarker("cancel", pathExtension: "pid")
        let cliURL = try self.makeTTYCLI(
            """
            #!/bin/sh
            printf '%s\n' "$$" > "$1"
            trap '' TERM
            while true; do sleep 1; done
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [pidFile]) }

        let task = Task {
            try TTYCommandRunner().run(
                binary: cliURL.path,
                send: "",
                options: .init(timeout: 30, extraArgs: [pidFile.path]))
        }
        defer { task.cancel() }

        let processID = try await KiroProcessTestSupport.waitForPID(in: pidFile)
        defer { _ = kill(processID, SIGKILL) }

        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(kill(processID, 0) == -1)
    }

    @Test
    func `child environment sets KIRO_NO_AUTO_UPDATE without dropping ambient keys`() {
        let child = KiroStatusProbe.childEnvironment([
            "AWS_REGION": "us-east-1",
            "KIRO_NO_AUTO_UPDATE": "0",
        ])

        #expect(child["KIRO_NO_AUTO_UPDATE"] == "1")
        #expect(child["AWS_REGION"] == "us-east-1")
    }

    @Test
    func `version detection passes KIRO_NO_AUTO_UPDATE to kiro-cli`() throws {
        let cliURL = try self.makeTTYCLI(
            """
            #!/bin/sh
            [ "${KIRO_NO_AUTO_UPDATE:-}" = "1" ] || exit 42
            if [ "$1" = "--version" ]; then
              printf 'kiro-cli 3.8.1\\n'
              exit 0
            fi
            exit 1
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: []) }

        let version = KiroStatusProbe.detectVersion(
            binaryResolver: { cliURL.path },
            environment: ["KIRO_NO_AUTO_UPDATE": "0", "PATH": "/usr/bin:/bin"])

        #expect(version == "3.8.1")
    }

    @Test
    func `pipe and PTY probes pass KIRO_NO_AUTO_UPDATE to kiro-cli`() async throws {
        let guardLog = Self.temporaryMarker("update-guard", pathExtension: "log")
        let cliURL = try self.makeTTYCLI(
            """
            #!/bin/sh
            [ "${KIRO_NO_AUTO_UPDATE:-}" = "1" ] || exit 42
            if [ "$1" = "whoami" ]; then
              if [ ! -t 1 ]; then
                printf 'pipe-whoami:%s\\n' "${KIRO_NO_AUTO_UPDATE:-missing}" >> '\(guardLog.path)'
                exit 1
              fi
              printf 'pty-whoami:%s\\n' "${KIRO_NO_AUTO_UPDATE:-missing}" >> '\(guardLog.path)'
              printf 'Logged in with Google\\nEmail: person@example.com\\n'
              exit 0
            fi
            if [ "$1" = "chat" ] && [ "$3" = "/usage" ]; then
              printf 'pipe-usage:%s\\n' "${KIRO_NO_AUTO_UPDATE:-missing}" >> '\(guardLog.path)'
              printf 'Estimated Usage | resets on 2026-06-01 | KIRO FREE\\n'
              printf 'Credits (12.50 of 50 covered in plan)\\n'
              printf '████████████████████ 25%%\\n'
              exit 0
            fi
            if [ "$1" = "chat" ] && [ "$3" = "/context" ]; then
              exit 0
            fi
            exit 1
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [guardLog]) }

        var env = ProcessInfo.processInfo.environment
        env["KIRO_NO_AUTO_UPDATE"] = "0"
        let probe = KiroStatusProbe(
            cliBinaryResolver: { cliURL.path },
            baseEnvironment: env)
        let snapshot = try await probe.fetch()

        #expect(snapshot.planName == "KIRO FREE")
        #expect(snapshot.accountEmail == "person@example.com")
        let recorded = try String(contentsOf: guardLog, encoding: .utf8)
        #expect(recorded.contains("pipe-whoami:1"))
        #expect(recorded.contains("pty-whoami:1"))
        #expect(recorded.contains("pipe-usage:1"))
    }

    @Test
    func `pipe and PTY probes fall back to home directory when HOME is empty`() async throws {
        let expectedHome = NSHomeDirectory()
        #expect(!expectedHome.isEmpty)

        let homeLog = Self.temporaryMarker("empty-home-fallback", pathExtension: "log")
        let cliURL = try self.makeTTYCLI(
            """
            #!/bin/sh
            [ "${KIRO_NO_AUTO_UPDATE:-}" = "1" ] || exit 42
            if [ "$1" = "whoami" ]; then
              if [ ! -t 1 ]; then
                printf 'pipe-home:%s\\n' "${HOME:-missing}" >> '\(homeLog.path)'
                exit 1
              fi
              printf 'pty-home:%s\\n' "${HOME:-missing}" >> '\(homeLog.path)'
              printf 'Logged in with Google\\nEmail: person@example.com\\n'
              exit 0
            fi
            if [ "$1" = "chat" ] && [ "$3" = "/usage" ]; then
              printf 'pipe-usage-home:%s\\n' "${HOME:-missing}" >> '\(homeLog.path)'
              printf 'Estimated Usage | resets on 2026-06-01 | KIRO FREE\\n'
              printf 'Credits (12.50 of 50 covered in plan)\\n'
              printf '████████████████████ 25%%\\n'
              exit 0
            fi
            if [ "$1" = "chat" ] && [ "$3" = "/context" ]; then
              exit 0
            fi
            exit 1
            """)
        defer { self.removeTTYFixture(cliURL: cliURL, files: [homeLog]) }

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = ""
        let probe = KiroStatusProbe(
            cliBinaryResolver: { cliURL.path },
            baseEnvironment: env)
        let snapshot = try await probe.fetch()

        #expect(snapshot.planName == "KIRO FREE")
        let recorded = try String(contentsOf: homeLog, encoding: .utf8)
        #expect(recorded.contains("pipe-home:\(expectedHome)"))
        #expect(recorded.contains("pty-home:\(expectedHome)"))
        #expect(recorded.contains("pipe-usage-home:\(expectedHome)"))
    }

    private static func temporaryMarker(_ name: String, pathExtension: String = "started") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-kiro-\(name)-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }

    private func makeTTYCLI(_ script: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-kiro-tty-\(UUID().uuidString)", isDirectory: true)
        let cliURL = root.appendingPathComponent("kiro-cli")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try script.write(to: cliURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliURL.path)
        return cliURL
    }

    private func removeTTYFixture(cliURL: URL, files: [URL]) {
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
        try? FileManager.default.removeItem(at: cliURL.deletingLastPathComponent())
    }
}
