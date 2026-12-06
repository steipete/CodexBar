#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import XCTest
@testable import CodexBarCore

final class ShellCommandLocatorProcessTests: XCTestCase {
    func test_shellProbePipeDescriptorsCloseAcrossUnrelatedExecs() throws {
        let fds = try XCTUnwrap(ShellCommandLocator.test_makeCloseOnExecPipe())
        defer {
            close(fds.read)
            close(fds.write)
        }

        for fd in [fds.read, fds.write] {
            let flags = fcntl(fd, F_GETFD)
            XCTAssertGreaterThanOrEqual(flags, 0)
            XCTAssertNotEqual(flags & FD_CLOEXEC, 0)
        }
    }

    func test_shellRunnerReturnsOutputBeforeDeadline() {
        let data = ShellCommandLocator.test_runShellCommand(
            shell: "/bin/sh",
            arguments: ["-c", "printf 'fixture output'"],
            timeout: 5,
            now: { Date(timeIntervalSince1970: 1000) },
            poll: { sched_yield() })
        XCTAssertEqual(data, Data("fixture output".utf8))
    }

    func test_shellRunnerTerminatesSessionEscapedPartialOutputHoldersAfterTimeout() throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-shell-runner-timeout-\(UUID().uuidString)")
            .path
        let stdoutPIDFile = "\(pidFile).stdout"
        let stderrPIDFile = "\(pidFile).stderr"
        let pidFiles = [stdoutPIDFile, stderrPIDFile]
        defer {
            for file in pidFiles {
                if let pidText = try? String(contentsOfFile: file, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    let pid = pid_t(pidText)
                {
                    kill(pid, SIGKILL)
                }
                try? FileManager.default.removeItem(atPath: file)
            }
        }
        let script = """
        import os
        import signal
        import sys

        for stream, suffix in ((1, ".stdout"), (2, ".stderr")):
            child = os.fork()
            if child == 0:
                os.setsid()
                signal.signal(signal.SIGHUP, signal.SIG_IGN)
                signal.signal(signal.SIGTERM, signal.SIG_IGN)
                os.close(2 if stream == 1 else 1)
                with open(sys.argv[1] + suffix + ".tmp", "w") as handle:
                    handle.write(str(os.getpid()))
                os.rename(sys.argv[1] + suffix + ".tmp", sys.argv[1] + suffix)
                signal.pause()
                os._exit(0)

        signal.pause()
        """

        let start = Date(timeIntervalSince1970: 1000)
        var clock = start
        var polls = 0
        let data = ShellCommandLocator.test_runShellCommand(
            shell: "/usr/bin/python3",
            arguments: ["-c", script, pidFile],
            timeout: 5.0,
            now: { clock },
            poll: {
                polls += 1
                if polls >= 100, pidFiles.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) {
                    clock = start.addingTimeInterval(5)
                }
                sched_yield()
            })
        XCTAssertGreaterThanOrEqual(polls, 100)
        XCTAssertEqual(clock, start.addingTimeInterval(5))
        let pids = try pidFiles.map { file in
            let pidText = try String(contentsOfFile: file, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return try XCTUnwrap(pid_t(pidText))
        }

        XCTAssertNil(data)
        for pid in pids {
            XCTAssertNotEqual(kill(pid, 0), 0)
        }
    }
}
