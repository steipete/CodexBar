#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

extension FileManager {
    func isExecutableProgram(atPath path: String) -> Bool {
        guard self.isExecutableFile(atPath: path) else { return false }
        // Execute permission makes directories searchable; they still cannot be launched.
        var isDirectory: ObjCBool = false
        _ = self.fileExists(atPath: path, isDirectory: &isDirectory)
        return !isDirectory.boolValue
    }
}

public enum SubprocessRunnerError: LocalizedError, Sendable {
    case binaryNotFound(String)
    case launchFailed(String)
    case timedOut(String)
    case outputTooLarge(String)
    case nonZeroExit(code: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case let .binaryNotFound(binary):
            return "Missing CLI '\(binary)'. Install it and restart CodexBar."
        case let .launchFailed(details):
            return "Failed to launch process: \(details)"
        case let .timedOut(label):
            return "Command timed out: \(label)"
        case let .outputTooLarge(label):
            return "Command produced too much output: \(label)"
        case let .nonZeroExit(code, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Command failed with exit code \(code)."
            }
            return "Command failed (\(code)): \(trimmed)"
        }
    }
}

public struct SubprocessResult: Sendable {
    public let stdout: String
    public let stderr: String
}

public enum SubprocessRunner {
    private static let log = CodexBarLog.logger(LogCategories.subprocess)
    private static let timeoutQueue = DispatchQueue(
        label: "com.steipete.codexbar.subprocess.timeout",
        qos: .userInitiated,
        attributes: .concurrent)

    @TaskLocal static var scheduleTimeout: (@Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void)?
    @TaskLocal static var cancellationWillAbort: (@Sendable () -> Void)?
    @TaskLocal static var timeoutWillFire: (@Sendable () -> Void)?

    /// Thread-safe flag for communicating between concurrent tasks (e.g. timeout → caller).
    private final class TimeoutState: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var timer: (any DispatchSourceTimer)?

        func set() {
            self.lock.withLock { self.value = true }
        }

        var isSet: Bool {
            self.lock.withLock { self.value }
        }
    }

    /// Terminates a process and its process group, escalating from SIGTERM to SIGKILL.
    package static func terminateProcess(_ process: Process, processGroup: pid_t?) {
        guard process.isRunning else { return }
        let descendants = TTYProcessTreeTerminator.descendantPIDs(of: process.processIdentifier)
        let descendantIdentities = descendants.compactMap(TTYProcessTreeTerminator.processIdentity(for:))
        TTYProcessTreeTerminator.terminateProcessTree(
            rootPID: process.processIdentifier,
            processGroup: processGroup,
            signal: SIGTERM,
            knownDescendants: descendants)
        let killDeadline = Date().addingTimeInterval(0.4)
        while process.isRunning, Date() < killDeadline {
            usleep(50000)
        }
        if process.isRunning {
            let currentDescendants = descendantIdentities
                .filter(TTYProcessTreeTerminator.isCurrent(_:))
                .map(\.pid)
            TTYProcessTreeTerminator.terminateProcessTree(
                rootPID: process.processIdentifier,
                processGroup: processGroup,
                signal: SIGKILL,
                knownDescendants: currentDescendants)
            let reapDeadline = Date().addingTimeInterval(0.4)
            while process.isRunning, Date() < reapDeadline {
                usleep(50000)
            }
        } else {
            for identity in descendantIdentities where TTYProcessTreeTerminator.isCurrent(identity) {
                kill(identity.pid, SIGKILL)
            }
        }
    }

    // MARK: - Public API

    /// Runs a process to natural exit without letting caller cancellation or a
    /// forced timeout interrupt an external mutation after launch.
    public static func runToCompletion(
        binary: String,
        arguments: [String],
        environment: [String: String],
        currentDirectoryURL: URL? = nil,
        acceptsNonZeroExit: Bool = false,
        label: String) async throws -> SubprocessResult
    {
        let task = Task.detached(priority: .userInitiated) {
            try await self.run(
                binary: binary,
                arguments: arguments,
                environment: environment,
                timeout: .infinity,
                currentDirectoryURL: currentDirectoryURL,
                acceptsNonZeroExit: acceptsNonZeroExit,
                label: label)
        }
        return try await task.value
    }

    public static func run(
        binary: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval,
        // Preserve the legacy bounded-prefix capture when omitted. Structured-output callers can opt into
        // fail-closed rejection by supplying an explicit limit.
        maxOutputBytes: Int? = nil,
        standardInput: Any? = nil,
        currentDirectoryURL: URL? = nil,
        acceptsNonZeroExit: Bool = false,
        // Mark this invocation so even detached descendants can be reaped after it exits.
        reapDescendants: Bool = false,
        label: String) async throws -> SubprocessResult
    {
        let executableURL = URL(fileURLWithPath: binary).standardizedFileURL
        guard FileManager.default.isExecutableProgram(atPath: executableURL.path) else {
            throw SubprocessRunnerError.binaryNotFound(binary)
        }

        let start = Date()
        let binaryName = executableURL.lastPathComponent
        func logMetadata(duration: TimeInterval, exitCode: Int32? = nil) -> [String: String] {
            var metadata = ["label": label, "binary": binaryName, "duration_ms": "\(Int(duration * 1000))"]
            if let exitCode { metadata["status"] = "\(exitCode)" }
            return metadata
        }
        self.log.debug(
            "Subprocess start",
            metadata: ["label": label, "binary": binaryName, "timeout": "\(timeout)"])

        var launchEnvironment = environment
        launchEnvironment["PATH"] = PathBuilder.effectivePATH(purposes: [.tty], env: environment, loginPATH: nil)
        let ownership = reapDescendants ? ProcessOwnershipReaper() : nil
        if let ownership { launchEnvironment[ProcessOwnershipReaper.environmentKey] = ownership.marker }
        let input = (standardInput as? Pipe)?.fileHandleForReading ?? (standardInput as? FileHandle)
        guard standardInput == nil || input != nil else {
            throw SubprocessRunnerError.launchFailed("Unsupported standard input")
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let normalizedMaxOutputBytes = maxOutputBytes.map { max(0, $0) }
        let captureMaxBytes = normalizedMaxOutputBytes.map { limit in
            limit == Int.max ? Int.max : limit + 1
        } ?? ProcessPipeCapture.defaultMaxBytes
        let stdoutCapture = ProcessPipeCapture(pipe: stdoutPipe, maxBytes: captureMaxBytes)
        let stderrCapture = ProcessPipeCapture(pipe: stderrPipe, maxBytes: captureMaxBytes)

        let process: SpawnedProcessGroup
        do {
            // Foundation's Linux Process inherits a lifecycle socket whose EOF can be delayed by other
            // children. Observe waitpid instead, and close unrelated descriptors at spawn.
            process = try SpawnedProcessGroup.launch(
                binary: executableURL.path,
                arguments: arguments,
                environment: launchEnvironment,
                stdoutPipe: stdoutPipe,
                stderrPipe: stderrPipe,
                standardInput: input === FileHandle.nullDevice ? nil : input?.fileDescriptor,
                workingDirectory: currentDirectoryURL)
            (standardInput as? Pipe)?.fileHandleForReading.closeFile()
        } catch {
            stdoutCapture.stop()
            stderrCapture.stop()
            throw SubprocessRunnerError.launchFailed(error.localizedDescription)
        }
        defer { process.finishSynchronously(timeout: 0) }
        stdoutCapture.start()
        stderrCapture.start()

        defer { ownership?.reap(processGroup: process.processGroup) }

        let killedByTimeout = TimeoutState()
        if timeout.isFinite {
            let timeoutWillFire = self.timeoutWillFire
            let fire: @Sendable () -> Void = {
                timeoutWillFire?()
                process.abortSynchronously(onlyIfRunning: true) { killedByTimeout.set() }
            }
            if let scheduleTimeout = self.scheduleTimeout {
                scheduleTimeout(timeout, fire)
            } else {
                let timeoutTimer = DispatchSource.makeTimerSource(queue: self.timeoutQueue)
                let nanoseconds = max(0, timeout * 1_000_000_000).rounded(.towardZero)
                timeoutTimer.schedule(deadline: .now() + .nanoseconds(Int(exactly: nanoseconds) ?? Int.max))
                timeoutTimer.setEventHandler(handler: fire)
                killedByTimeout.timer = timeoutTimer
                timeoutTimer.resume()
            }
        }

        defer { killedByTimeout.timer?.setEventHandler(handler: nil) }

        let cancellationWillAbort = self.cancellationWillAbort
        do {
            let exitCode = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let code = await process.wait()
                try Task.checkCancellation()
                return code
            } onCancel: {
                killedByTimeout.timer?.cancel()
                self.timeoutQueue.async {
                    cancellationWillAbort?()
                    process.abortSynchronously(onlyIfRunning: true)
                }
            }
            killedByTimeout.timer?.cancel()

            let duration = Date().timeIntervalSince(start)
            // Race guard: the timeout timer may kill the process just before the
            // exit code arrives. Key off the explicit kill flag so a completed
            // process is not misclassified when the awaiting task resumes late.
            if killedByTimeout.isSet {
                self.log.warning(
                    "Subprocess timed out",
                    metadata: logMetadata(duration: duration))
                throw SubprocessRunnerError.timedOut(label)
            }

            async let stdoutData = stdoutCapture.finish(timeout: .seconds(1))
            async let stderrData = stderrCapture.finish(timeout: .seconds(1))
            let capturedStdout = await stdoutData
            let capturedStderr = await stderrData
            if let normalizedMaxOutputBytes,
               capturedStdout.count > normalizedMaxOutputBytes || capturedStderr.count > normalizedMaxOutputBytes
            {
                self.log.warning(
                    "Subprocess output exceeded memory limit",
                    metadata: ["label": label, "binary": binaryName])
                throw SubprocessRunnerError.outputTooLarge(label)
            }
            let stdout = ProcessPipeCapture.decodeUTF8(capturedStdout)
            let stderr = ProcessPipeCapture.decodeUTF8(capturedStderr)

            if exitCode != 0, !acceptsNonZeroExit {
                let duration = Date().timeIntervalSince(start)
                self.log.warning(
                    "Subprocess failed",
                    metadata: logMetadata(duration: duration, exitCode: exitCode))
                throw SubprocessRunnerError.nonZeroExit(code: exitCode, stderr: stderr)
            }

            self.log.debug(
                "Subprocess exit",
                metadata: logMetadata(duration: duration, exitCode: exitCode))
            return SubprocessResult(stdout: stdout, stderr: stderr)
        } catch {
            let duration = Date().timeIntervalSince(start)
            self.log.warning(
                "Subprocess error",
                metadata: logMetadata(duration: duration))
            // Cancellation can arrive before the first wait; always join any claimed cleanup.
            process.abortSynchronously(onlyIfRunning: true)
            _ = await process.wait()
            stdoutCapture.stop()
            stderrCapture.stop()
            throw error
        }
    }
}
