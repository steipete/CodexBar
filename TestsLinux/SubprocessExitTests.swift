import Foundation
import Testing
@testable import CodexBarCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

@Suite(.timeLimit(.minutes(1)))
struct SubprocessExitTests {
    @Test
    func `cancellation before the first wait still reaps the child`() async throws {
        let pids = AsyncStream.makeStream(of: pid_t.self)
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let task = Task {
            try await SpawnedProcessGroup.$rootIdentityProvider.withValue({ pid in
                pids.continuation.yield(pid)
                return nil
            }) {
                try await SubprocessRunner.$scheduleTimeout.withValue({ _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }) {
                    try await SubprocessRunner.run(
                        binary: "/bin/cat", arguments: [], environment: [:], timeout: 15,
                        standardInput: input, label: "pre-cancelled-fixture")
                }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        var iterator = pids.stream.makeAsyncIterator()
        let pid = try #require(await iterator.next())
        #expect(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)
    }

    @Test
    func `cancellation does not escalate on the cancelling main thread`() async throws {
        let ready = AsyncStream.makeStream(of: Void.self)
        let aborted = AsyncStream.makeStream(of: Void.self)
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let task = Task {
            try await SubprocessRunner.$cancellationWillAbort.withValue({
                #expect(!Thread.isMainThread)
                aborted.continuation.yield(())
            }) {
                try await SubprocessRunner.$scheduleTimeout.withValue({ _, _ in ready.continuation.yield(()) }) {
                    try await SubprocessRunner.run(
                        binary: "/bin/cat", arguments: [], environment: [:], timeout: 15,
                        standardInput: input, label: "cancellation-thread-fixture")
                }
            }
        }
        defer { task.cancel() }
        var readyIterator = ready.stream.makeAsyncIterator()
        try #require(await readyIterator.next() != nil)
        await MainActor.run { task.cancel() }
        var abortIterator = aborted.stream.makeAsyncIterator()
        try #require(await abortIterator.next() != nil)
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test
    func `the exit waiter does not retain the process wrapper`() throws {
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        var process: SpawnedProcessGroup? = try SpawnedProcessGroup.launch(
            binary: "/bin/cat", arguments: [], environment: [:], stdoutPipe: Pipe(), stderrPipe: Pipe(),
            standardInput: input.fileHandleForReading.fileDescriptor)
        weak var reference = process
        let pid = try #require(process?.pid)
        defer { kill(pid, SIGKILL) }
        process?.finishSynchronously(timeout: 0)
        process = nil
        #expect(reference == nil)
    }

    @Test
    func `a failed waiter launch kills and reaps the spawned child`() async throws {
        let pids = AsyncStream.makeStream(of: pid_t.self)
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        SpawnedProcessGroup.$rootIdentityProvider.withValue({ pid in
            pids.continuation.yield(pid)
            return nil
        }) {
            SpawnedProcessGroup.$waiterStartError.withValue(EAGAIN) {
                do {
                    let process = try SpawnedProcessGroup.launch(
                        binary: "/bin/cat", arguments: [], environment: [:],
                        stdoutPipe: Pipe(), stderrPipe: Pipe(),
                        standardInput: input.fileHandleForReading.fileDescriptor)
                    process.abortSynchronously()
                    Issue.record("Waiter creation failure must reject the launch")
                } catch SpawnedProcessGroup.LaunchError.setupFailed {} catch {
                    Issue.record(error)
                }
            }
        }
        var iterator = pids.stream.makeAsyncIterator()
        let pid = try #require(await iterator.next())
        #expect(waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD)
    }

    @Test
    func `an owned process group receives its full TERM grace`() async throws {
        let exited = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let stdout = Pipe()
        let stderr = Pipe()
        let process = try SpawnedProcessGroup.$exitObservedForTesting.withValue({
            exited.continuation.yield(())
            release.wait()
        }) {
            try SpawnedProcessGroup.launch(
                binary: "/bin/sh", arguments: ["-c", "exit 0"], environment: [:], stdoutPipe: stdout,
                stderrPipe: stderr)
        }
        var iterator = exited.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        let start = Date()
        process.abortSynchronously(grace: 0.1) { release.signal() }
        #expect(Date().timeIntervalSince(start) >= 0.1)
    }

    @Test
    func `concurrent held commands cannot starve their timeout callbacks`() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    let input = Pipe()
                    defer { try? input.fileHandleForWriting.close() }
                    do {
                        _ = try await SubprocessRunner.run(
                            binary: "/bin/cat", arguments: [], environment: [:], timeout: 0.1,
                            standardInput: input, label: "timeout-pool-fixture")
                        Issue.record("Held command completed without a timeout")
                    } catch SubprocessRunnerError.timedOut {}
                }
            }
            try await group.waitForAll()
        }
    }

    @Test
    func `completed children cannot time out during process group bookkeeping`() async throws {
        let exited = AsyncStream.makeStream(of: Void.self)
        let timeouts = AsyncStream.makeStream(of: (@Sendable () -> Void).self)
        let fired = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let task = Task {
            try await SpawnedProcessGroup.$exitObservedForTesting.withValue({
                exited.continuation.yield(())
                release.wait()
            }) {
                try await SubprocessRunner.$scheduleTimeout.withValue({ _, fire in
                    timeouts.continuation.yield(fire)
                }) {
                    try await SubprocessRunner.run(
                        binary: "/bin/echo", arguments: ["finished"], environment: [:],
                        timeout: 15, label: "exit-bookkeeping-fixture")
                }
            }
        }
        defer { task.cancel() }
        var exitIterator = exited.stream.makeAsyncIterator()
        try #require(await exitIterator.next() != nil)
        var timeoutIterator = timeouts.stream.makeAsyncIterator()
        let fire = try #require(await timeoutIterator.next())
        Thread.detachNewThread {
            fire()
            fired.continuation.yield(())
        }
        var firedIterator = fired.stream.makeAsyncIterator()
        try #require(await firedIterator.next() != nil)
        release.signal()
        #expect(try await task.value.stdout == "finished\n")
    }

    #if os(Linux)
    @Test(arguments: [false, true])
    func `root termination survives unavailable process identity`(cancel: Bool) async throws {
        let ready = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: ready) }
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let pids = AsyncStream.makeStream(of: pid_t.self)
        let timeouts = AsyncStream.makeStream(of: (@Sendable () -> Void).self)
        let task = Task {
            defer {
                pids.continuation.finish()
                timeouts.continuation.finish()
            }
            return try await SpawnedProcessGroup.$rootIdentityProvider.withValue({ pid in
                pids.continuation.yield(pid)
                return nil
            }) {
                try await SubprocessRunner.$scheduleTimeout.withValue({ _, fire in
                    timeouts.continuation.yield(fire)
                }) {
                    try await SubprocessRunner.run(
                        binary: "/usr/bin/python3", arguments: ["-c", """
                        import os, signal, sys
                        if os.fork() == 0:
                            os.setsid()
                            signal.signal(signal.SIGTERM, signal.SIG_IGN)
                            with open(sys.argv[1] + '.tmp', 'w') as handle: handle.write(str(os.getpid()))
                            os.rename(sys.argv[1] + '.tmp', sys.argv[1])
                            signal.pause()
                        else:
                            sys.stdin.read(1)
                        """, ready.path], environment: [:], timeout: 0,
                        standardInput: input, label: "unavailable-identity-fixture")
                }
            }
        }
        defer { task.cancel() }
        var pidIterator = pids.stream.makeAsyncIterator()
        let pid = try #require(await pidIterator.next())
        let identity = try #require(TTYProcessTreeTerminator.processIdentity(for: pid))
        defer {
            if TTYProcessTreeTerminator.isCurrent(identity) { kill(pid, SIGKILL) }
        }
        var timeoutIterator = timeouts.stream.makeAsyncIterator()
        let fire = try #require(await timeoutIterator.next())
        while !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let child = try #require(pid_t(String(contentsOf: ready, encoding: .utf8)))
        defer { kill(child, SIGKILL) }
        if cancel {
            task.cancel()
        } else {
            Thread.detachNewThread { fire() }
        }
        switch await BoundedTaskJoin(sourceTask: task).value(joinGrace: .seconds(30)) {
        case .failure(is CancellationError): #expect(cancel)
        case let .failure(error as SubprocessRunnerError):
            guard case .timedOut = error else { throw error }
            #expect(!cancel)
        case let .failure(error): throw error
        case .value, .timedOut: Issue.record("Root termination did not complete")
        }
        #expect(!TTYProcessTreeTerminator.isCurrent(identity))
        let state = (try? String(contentsOfFile: "/proc/\(child)/stat", encoding: .utf8))?
            .split(separator: ")").last?.split(separator: " ").first
        #expect(state == nil || state == "Z", "Escaped descendant survives cleanup")
    }

    @Test
    func `children cannot inherit exit notification sockets`() async throws {
        let result = try await SubprocessRunner.run(
            binary: "/usr/bin/python3",
            arguments: ["-c", """
            import os
            for descriptor in os.listdir('/proc/self/fd'):
                try:
                    target = os.readlink('/proc/self/fd/' + descriptor)
                except FileNotFoundError:
                    continue
                if int(descriptor) > 2:
                    print(target)
            """],
            environment: [:],
            timeout: .infinity,
            standardInput: FileHandle.nullDevice,
            label: "inherited-descriptor-fixture")

        // Foundation's Linux Process passes a lifecycle socket to the child. An inheriting sibling or
        // descendant can then delay exit notification even after this command closes stdout and exits.
        #expect(result.stdout.isEmpty, "Unexpected inherited descriptors: \(result.stdout)")
    }

    @Test(arguments: [false, true])
    func `timeout joins cleanup of a TERM ignoring descendant`(escapeReplacement: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = root.appendingPathComponent("ready")
        let forkGate = root.appendingPathComponent("fork")
        let replacementFile = root.appendingPathComponent("replacement")
        let escalating = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let input = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let timeouts = AsyncStream.makeStream(of: (@Sendable () -> Void).self)
        let task = Task {
            try await SpawnedProcessGroup.$abortWillEscalateForTesting.withValue({
                escalating.continuation.yield(())
                release.wait()
            }) {
                try await SubprocessRunner.$scheduleTimeout.withValue({ _, fire in
                    timeouts.continuation.yield(fire)
                }) {
                    try await SubprocessRunner.run(
                        binary: "/usr/bin/python3",
                        arguments: ["-c", """
                        import os, signal, sys, time
                        if os.fork() == 0:
                            signal.signal(signal.SIGTERM, signal.SIG_IGN)
                            with open(sys.argv[1] + '.tmp', 'w') as handle:
                                handle.write(str(os.getpid()) + ' ' + str(os.getppid()))
                            os.rename(sys.argv[1] + '.tmp', sys.argv[1])
                            while not os.path.exists(sys.argv[2]): time.sleep(0.001)
                            if os.fork() == 0:
                                if sys.argv[4] == 'escape': os.setsid()
                                with open(sys.argv[3] + '.tmp', 'w') as handle: handle.write(str(os.getpid()))
                                os.rename(sys.argv[3] + '.tmp', sys.argv[3])
                            signal.pause()
                        else:
                            sys.stdin.read(1)
                        """, ready.path, forkGate.path, replacementFile.path, escapeReplacement ? "escape" : "group"],
                        environment: [:], timeout: 0, standardInput: input,
                        label: "timeout-cleanup-fixture")
                }
            }
        }
        defer { task.cancel() }
        // Readiness, not elapsed time, decides when the real timeout callback may run.
        while !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pids = try String(contentsOf: ready, encoding: .utf8).split(separator: " ").compactMap { pid_t($0) }
        let child = try #require(pids.first)
        defer { _ = kill(child, SIGKILL) }
        var iterator = timeouts.stream.makeAsyncIterator()
        let fire = try #require(await iterator.next())
        Thread.detachNewThread { fire() }
        var escalationIterator = escalating.stream.makeAsyncIterator()
        try #require(await escalationIterator.next() != nil)
        try Data().write(to: forkGate)
        while !FileManager.default.fileExists(atPath: replacementFile.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        release.signal()
        do {
            _ = try await task.value
            Issue.record("Expected timeout")
        } catch SubprocessRunnerError.timedOut {}
        let state = (try? String(contentsOfFile: "/proc/\(child)/stat", encoding: .utf8))?
            .split(separator: ")").last?.split(separator: " ").first
        #expect(state == nil || state == "Z", "Descendant still runs after timeout: \(String(describing: state))")
        let replacement = try #require(pid_t(String(contentsOf: replacementFile, encoding: .utf8)))
        defer { kill(replacement, SIGKILL) }
        let replacementState = (try? String(contentsOfFile: "/proc/\(replacement)/stat", encoding: .utf8))?
            .split(separator: ")").last?.split(separator: " ").first
        #expect(replacementState == nil || replacementState == "Z", "Replacement survives timeout escalation")
    }

    @Test
    func `descriptor pressure preserves root cancellation`() throws {
        let environmentKey = "CODEXBAR_SUBPROCESS_PRESSURE_CHILD"
        guard ProcessInfo.processInfo.environment[environmentKey] == "1" else {
            let process = Process()
            let output = Pipe()
            process.standardOutput = output
            process.executableURL = URL(fileURLWithPath: "/proc/self/exe")
            process.arguments = [
                "--filter", "SubprocessExitTests.*descriptor pressure", "--testing-library", "swift-testing",
            ]
            var environment = ProcessInfo.processInfo.environment
            environment[environmentKey] = "1"
            process.environment = environment
            try process.run()
            let text = ProcessPipeCapture.decodeUTF8(output.fileHandleForReading.readDataToEndOfFile())
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            #expect(text.contains("descriptor-pressure-checked"))
            return
        }
        let stdout = Pipe()
        let stderr = Pipe()
        var originalLimit = rlimit()
        let resource = Int32(RLIMIT_NOFILE.rawValue)
        try #require(getrlimit(resource, &originalLimit) == 0)
        let maximum = try FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd")
            .compactMap(Int.init).max() ?? 32
        var limit = originalLimit
        limit.rlim_cur = min(originalLimit.rlim_cur, rlim_t(maximum + 32))
        try #require(setrlimit(resource, &limit) == 0)
        var held: [Int32] = []
        defer {
            for descriptor in held {
                close(descriptor)
            }
            _ = setrlimit(resource, &originalLimit)
        }
        while true {
            let descriptor = dup(STDIN_FILENO)
            if descriptor < 0 { break }
            held.append(descriptor)
        }
        try #require(errno == EMFILE)
        let process = try SpawnedProcessGroup.launch(
            binary: "/bin/sleep", arguments: ["60"], environment: [:], stdoutPipe: stdout, stderrPipe: stderr)
        for descriptor in held {
            close(descriptor)
        }
        held.removeAll()
        try #require(setrlimit(resource, &originalLimit) == 0)
        let result = process.abortSynchronously(grace: 0)
        if result == nil {
            _ = kill(process.pid, SIGKILL)
            _ = process.finishSynchronously()
        }
        #expect(result != nil)
        print("descriptor-pressure-checked")
    }
    #endif
}
