import XCTest
@testable import CodexBarCore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class ProviderVersionDetectorTests: XCTestCase {
    func test_run_returnsFirstLineForSuccessfulCommand() {
        let version = ProviderVersionDetector.run(
            path: "/bin/sh",
            args: ["-c", "printf 'gemini 1.2.3\\nextra\\n'"],
            timeout: 1.0,
            waitForExit: Self.waitForOutputAndExit)

        XCTAssertEqual(version, "gemini 1.2.3")
    }

    func test_run_alreadyExpiredDeadlineTerminatesCommand() {
        let version = ProviderVersionDetector.run(
            path: "/usr/bin/python3",
            args: ["-c", "import signal; signal.pause()"],
            timeout: 0)
        XCTAssertNil(version)
    }

    func test_run_returnsNilAfterTimeout() throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-version-timeout-\(UUID().uuidString)")
        defer {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text) {
                _ = kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: pidFile)
        }
        let script = """
        import os, signal, sys
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open(sys.argv[1], "w") as handle:
            handle.write(str(os.getpid()))
        print("ready", flush=True)
        signal.pause()
        """
        var waits: [TimeInterval] = []
        let version = ProviderVersionDetector.run(
            path: "/usr/bin/python3",
            args: ["-c", script, pidFile.path],
            timeout: 0.1,
            waitForExit: { semaphore, output, timeout in
                waits.append(timeout)
                if waits.count == 1 {
                    // Readiness, not Python startup speed, selects the deadline path.
                    while !output.currentSnapshot().contains(0x0A) {
                        sched_yield()
                    }
                    return false
                }
                if waits.count == 2 { return false } // Exhaust the TERM grace; require SIGKILL.
                semaphore.wait()
                return true
            })

        XCTAssertNil(version)
        XCTAssertEqual(waits, [0.1, 0.5, 1.0])
        let pid = try XCTUnwrap(pid_t(String(contentsOf: pidFile, encoding: .utf8)))
        XCTAssertNotEqual(kill(pid, 0), 0, "The timed-out child must be reaped")
    }

    func test_run_returnsOutputWhenDetachedChildKeepsPipeOpen() throws {
        let childPIDFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-version-drain-\(UUID().uuidString)")
        defer {
            if let text = try? String(contentsOf: childPIDFile, encoding: .utf8), let pid = pid_t(text) {
                _ = kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: childPIDFile)
        }
        let script = """
        import os, signal, sys
        child = os.fork()
        if child == 0:
            signal.signal(signal.SIGHUP, signal.SIG_IGN)
            signal.pause()
            os._exit(0)
        with open(sys.argv[1], "w") as handle:
            handle.write(str(child))
        print("grok 1.2.3", flush=True)
        os._exit(0)
        """
        let version = ProviderVersionDetector.run(
            path: "/usr/bin/python3",
            args: ["-c", script, childPIDFile.path],
            timeout: 1.0,
            waitForExit: Self.waitForOutputAndExit)

        XCTAssertEqual(version, "grok 1.2.3")
        let childPID = try XCTUnwrap(pid_t(String(contentsOf: childPIDFile, encoding: .utf8)))
        XCTAssertEqual(kill(childPID, 0), 0, "Descendant should still hold the inherited pipe open")
    }

    private static func waitForOutputAndExit(
        _ semaphore: DispatchSemaphore,
        _ output: ProcessPipeCapture,
        _ timeout: TimeInterval) -> Bool
    {
        XCTAssertEqual(timeout, 1.0)
        for _ in 0..<100 {
            sched_yield()
        }
        semaphore.wait()
        while !output.currentSnapshot().contains(0x0A), !output.reachedEOF {
            sched_yield()
        }
        return true
    }

    override func invokeTest() {
        ProviderVersionDetector.$claudeState.withValue(.init()) {
            super.invokeTest()
        }
    }

    private final class MockDetectorState {
        var callCount = 0
        var beforeReturn: (() -> Void)?
        var runnerResult: TTYCommandRunner.Result? = .init(
            text: "claude-code 2.1.70",
            completion: .processExited(status: 0))
        let lock = NSLock()

        func increment() -> TTYCommandRunner.Result? {
            self.lock.lock()
            self.callCount += 1
            let beforeReturn = self.beforeReturn
            let res = self.runnerResult
            self.lock.unlock()
            beforeReturn?()
            return res
        }

        func setResult(text: String, completion: TTYCommandRunner.Result.Completion = .processExited(status: 0)) {
            self.lock.lock()
            self.runnerResult = .init(text: text, completion: completion)
            self.lock.unlock()
        }
    }

    func test_claudeVersion_fixtureDoesNotInterceptUnrelatedTask() async {
        let state = MockDetectorState()
        self.configureClaudeVersionHooks(state: state)

        let version = await Task.detached {
            ProviderInteractionContext.$current.withValue(.userInitiated) {
                ProviderVersionDetector.claudeVersion(environment: ["CLAUDE_CLI_PATH": "/usr/bin/true"])
            }
        }.value

        XCTAssertNil(version)
        XCTAssertEqual(state.callCount, 0)
    }

    func test_claudeVersion_cachesSuccessfulResult() {
        let state = MockDetectorState()
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        let first = Self.userInitiatedClaudeVersion()
        XCTAssertEqual(first, "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        let second = Self.userInitiatedClaudeVersion()
        XCTAssertEqual(second, "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)
    }

    func test_claudeVersion_productionPathProof() {
        let state = MockDetectorState()
        var size = 5000
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: size),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        let cold = Self.userInitiatedClaudeVersion()
        let warm = Self.userInitiatedClaudeVersion()
        size = 6000
        let afterFingerprintChange = Self.userInitiatedClaudeVersion()

        print(
            "ProviderVersionDetector proof: cold=\(cold ?? "nil") "
                + "warm=\(warm ?? "nil") "
                + "afterFingerprintChange=\(afterFingerprintChange ?? "nil") "
                + "productionProbeCount=\(state.callCount)")
        XCTAssertEqual(cold, "claude-code 2.1.70")
        XCTAssertEqual(warm, "claude-code 2.1.70")
        XCTAssertEqual(afterFingerprintChange, "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_backgroundColdDetectionSkipsChildAndUsesFallback() async {
        let state = MockDetectorState()
        self.configureClaudeVersionHooks(state: state)

        let userAgent = await ClaudeCLIBackgroundAvailability.withIsolatedStoreForTesting {
            KeychainAccessGate.withTaskOverrideForTesting(false) {
                ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.onlyOnUserAction) {
                    ProviderInteractionContext.$current.withValue(.background) {
                        ClaudeOAuthUsageFetcher._userAgentForTesting(
                            versionString: ProviderVersionDetector.claudeVersion(environment: [:]))
                    }
                }
            }
        }

        XCTAssertEqual(userAgent, "claude-code/2.1.0")
        XCTAssertEqual(state.callCount, 0)
    }

    func test_claudeVersion_disabledKeychainWithoutMarkerStillSkipsChild() async throws {
        let state = MockDetectorState()
        self.configureClaudeVersionHooks(state: state)
        let profile = try self.makeClaudeProfile(accountID: "account-a")
        defer { try? FileManager.default.removeItem(at: profile.root) }

        let version = await ClaudeCLIBackgroundAvailability.withIsolatedStoreForTesting {
            KeychainAccessGate.withTaskOverrideForTesting(true) {
                ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                    ProviderInteractionContext.$current.withValue(.background) {
                        ProviderVersionDetector.claudeVersion(environment: profile.environment)
                    }
                }
            }
        }

        XCTAssertNil(version)
        XCTAssertEqual(state.callCount, 0)
    }

    func test_claudeVersion_userInitiatedColdDetectionRunsChild() async {
        let state = MockDetectorState()
        self.configureClaudeVersionHooks(state: state)

        let version = await ClaudeCLIBackgroundAvailability.withIsolatedStoreForTesting {
            ProviderInteractionContext.$current.withValue(.userInitiated) {
                ProviderVersionDetector.claudeVersion(environment: [:])
            }
        }

        XCTAssertEqual(version, "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)
    }

    func test_claudeVersion_establishedBackgroundWithPromptOptInRunsChild() async throws {
        let state = MockDetectorState()
        self.configureClaudeVersionHooks(state: state)
        let profile = try self.makeClaudeProfile(accountID: "account-a")
        defer { try? FileManager.default.removeItem(at: profile.root) }

        let version = await ClaudeCLIBackgroundAvailability.withIsolatedStoreForTesting {
            ClaudeCLIBackgroundAvailability.establish(binary: "/mock/bin/claude", environment: profile.environment)
            return KeychainAccessGate.withTaskOverrideForTesting(false) {
                ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.always) {
                    ProviderInteractionContext.$current.withValue(.background) {
                        ProviderVersionDetector.claudeVersion(environment: profile.environment)
                    }
                }
            }
        }

        XCTAssertEqual(version, "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)
    }

    func test_claudeVersion_cachedValueRemainsAvailableInUnconsentedBackground() async {
        let state = MockDetectorState()
        self.configureClaudeVersionHooks(state: state)

        let cold = ProviderInteractionContext.$current.withValue(.userInitiated) {
            ProviderVersionDetector.claudeVersion(environment: [:])
        }
        let cached = await ClaudeCLIBackgroundAvailability.withIsolatedStoreForTesting {
            KeychainAccessGate.withTaskOverrideForTesting(false) {
                ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.never) {
                    ProviderInteractionContext.$current.withValue(.background) {
                        ProviderVersionDetector.claudeVersion(environment: [:])
                    }
                }
            }
        }

        XCTAssertEqual(cold, "claude-code 2.1.70")
        XCTAssertEqual(cached, "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)
    }

    func test_claudeVersion_realExecutableProof() throws {
        guard ProcessInfo.processInfo.environment["LIVE_CLAUDE_TTY"] == "1" else {
            throw XCTSkip("Set LIVE_CLAUDE_TTY=1 to probe the installed Claude executable")
        }
        guard let path = TTYCommandRunner.which("claude") else {
            throw XCTSkip("claude executable is not installed in PATH")
        }

        let direct = try XCTUnwrap(ProviderVersionDetector.run(path: path, args: ["--version"]))
        let cold = try XCTUnwrap(Self.userInitiatedClaudeVersion())
        let warm = try XCTUnwrap(Self.userInitiatedClaudeVersion())

        print(
            "Claude real executable proof: path=\(URL(fileURLWithPath: path).lastPathComponent) "
                + "direct=\(direct) cold=\(cold) warm=\(warm)")
        XCTAssertEqual(cold, direct)
        XCTAssertEqual(warm, direct)
    }

    func test_claudeVersion_coalescesConcurrentProbes() {
        let state = MockDetectorState()
        let release = DispatchSemaphore(value: 0)
        let totalThreads = 20
        let lock = NSLock()
        var waiting = 0
        state.beforeReturn = { release.wait() }
        ProviderVersionDetector.claudeState.pendingDetectionWaitHook = {
            lock.lock()
            waiting += 1
            if waiting == totalThreads - 1 { release.signal() }
            lock.unlock()
        }
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        let semaphore = DispatchSemaphore(value: 0)

        let detectorState = ProviderVersionDetector.claudeState
        for _ in 0..<totalThreads {
            Thread.detachNewThread {
                ProviderVersionDetector.$claudeState.withValue(detectorState) {
                    let res = Self.userInitiatedClaudeVersion()
                    XCTAssertEqual(res, "claude-code 2.1.70")
                    semaphore.signal()
                }
            }
        }

        for _ in 0..<totalThreads {
            semaphore.wait()
        }

        XCTAssertEqual(state.callCount, 1)
    }

    func test_claudeVersion_invalidatesOnModificationDateChange() {
        let state = MockDetectorState()
        var modDate = Date(timeIntervalSince1970: 1000)
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: modDate,
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        modDate = Date(timeIntervalSince1970: 2000)
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_invalidatesOnSizeOrInodeOrPathChange() {
        let state = MockDetectorState()
        var path = "/mock/bin/claude"
        var size = 5000
        var inode = 99
        ProviderVersionDetector.claudeState.whichHook = { _ in path }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: size),
                .systemFileNumber: NSNumber(value: inode),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        size = 6000
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 2)

        inode = 100
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 3)

        path = "/mock/bin/claude2"
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 4)
    }

    func test_claudeVersion_doesNotCacheFailurePermanently() {
        let state = MockDetectorState()
        state.runnerResult = nil
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        XCTAssertNil(Self.userInitiatedClaudeVersion())
        XCTAssertEqual(state.callCount, 1)

        XCTAssertNil(Self.userInitiatedClaudeVersion())
        XCTAssertEqual(state.callCount, 2)

        state.setResult(text: "claude-code 2.1.70")

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 3)

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 3)
    }

    func test_claudeVersion_doesNotCacheEmptyOutput() {
        let state = MockDetectorState()
        state.setResult(text: "  ")
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        XCTAssertNil(Self.userInitiatedClaudeVersion())
        XCTAssertEqual(state.callCount, 1)

        XCTAssertNil(Self.userInitiatedClaudeVersion())
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_doesNotCacheNonzeroExitDiagnostics() {
        let state = MockDetectorState()
        state.setResult(
            text: "claude-code 2.1.70 failed to load",
            completion: .processExited(status: 1))
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in state.increment() }

        XCTAssertNil(Self.userInitiatedClaudeVersion())
        XCTAssertEqual(state.callCount, 1)

        state.setResult(text: "claude-code 2.1.70")
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 2)
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_doesNotCacheDeadlineOutput() {
        let state = MockDetectorState()
        state.setResult(text: "claude-code 2.1.70", completion: .deadlineExceeded)
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in state.increment() }

        XCTAssertNil(Self.userInitiatedClaudeVersion())
        XCTAssertEqual(state.callCount, 1)

        state.setResult(text: "claude-code 2.1.70")
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_refreshesStableWrapperAfterTTL() {
        let state = MockDetectorState()
        var now = Date(timeIntervalSince1970: 10000)
        ProviderVersionDetector.claudeState.nowHook = { now }
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in state.increment() }

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        state.setResult(text: "claude-code 2.1.71")
        now.addTimeInterval(ProviderVersionDetector.claudeVersionCacheTTL - 1)
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        now.addTimeInterval(2)
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.71")
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_refreshesAfterClockRollback() {
        let state = MockDetectorState()
        var now = Date(timeIntervalSince1970: 10000)
        ProviderVersionDetector.claudeState.nowHook = { now }
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in state.increment() }

        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.70")
        XCTAssertEqual(state.callCount, 1)

        state.setResult(text: "claude-code 2.1.71")
        now.addTimeInterval(-1)
        XCTAssertEqual(Self.userInitiatedClaudeVersion(), "claude-code 2.1.71")
        XCTAssertEqual(state.callCount, 2)
    }

    func test_claudeVersion_benchmark1000SequentialCalls() {
        let state = MockDetectorState()
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in
            state.increment()
        }

        for _ in 0..<1000 {
            _ = Self.userInitiatedClaudeVersion()
        }

        XCTAssertEqual(state.callCount, 1)
    }

    private func configureClaudeVersionHooks(state: MockDetectorState) {
        ProviderVersionDetector.claudeState.whichHook = { _ in "/mock/bin/claude" }
        ProviderVersionDetector.claudeState.attributesHook = { _ in
            [
                .modificationDate: Date(timeIntervalSince1970: 1000),
                .size: NSNumber(value: 5000),
                .systemFileNumber: NSNumber(value: 99),
            ]
        }
        ProviderVersionDetector.claudeState.runClaudeVersionHook = { _ in state.increment() }
    }

    private static func userInitiatedClaudeVersion() -> String? {
        ProviderInteractionContext.$current.withValue(.userInitiated) {
            ProviderVersionDetector.claudeVersion()
        }
    }

    private func makeClaudeProfile(accountID: String) throws -> (
        root: URL,
        environment: [String: String])
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-version-profile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configURL = root.appendingPathComponent(".config.json")
        try Data(#"{"oauthAccount":{"accountUuid":"\#(accountID)"}}"#.utf8)
            .write(to: configURL, options: .atomic)
        return (root: root, environment: ["CLAUDE_CONFIG_DIR": root.path])
    }
}
