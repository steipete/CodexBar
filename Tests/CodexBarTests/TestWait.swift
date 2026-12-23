#if canImport(os)
import os
#else
import Synchronization
#endif
import Testing

/// Only a failing test waits this long. A full run on a loaded machine can keep a condition waiting past 10 seconds.
let testWaitTimeout = Duration.seconds(40)

/// A busy executor can burn through thousands of yields before the producer gets a turn.
func pollUntil(
    timeout: Duration = testWaitTimeout,
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async throws -> Bool) async rethrows -> Bool
{
    let deadline = ContinuousClock.now + timeout
    while try await !condition() {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

func expectEventually(
    timeout: Duration = testWaitTimeout,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool) async
{
    if await !pollUntil(timeout: timeout, condition) {
        Issue.record("Condition did not become true within \(timeout)", sourceLocation: sourceLocation)
    }
}

func requireEventually(
    timeout: Duration = testWaitTimeout,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool) async throws
{
    let ready = try await pollUntil(timeout: timeout, condition)
    try #require(ready, "Condition did not become true within \(timeout)", sourceLocation: sourceLocation)
}

/// Give queued work a chance to run before asserting that state stayed unchanged.
func yieldForPendingTasks(_ turns: Int, isolation: isolated (any Actor)? = #isolation) async {
    for _ in 0..<turns {
        await Task.yield()
    }
}

/// Holds work until the test opens it. Opening before anyone waits is remembered.
final class TestGate: Sendable {
    static let timeout = Duration.seconds(10)

    private struct State {
        var arrivals = 0
        var isOpen = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    #if canImport(os)
    private let state = OSAllocatedUnfairLock(initialState: State())
    #else
    private let state = Mutex(State())
    #endif

    var arrivals: Int {
        self.state.withLock { $0.arrivals }
    }

    var isWaiting: Bool {
        self.state.withLock { !$0.waiters.isEmpty }
    }

    var isOpen: Bool {
        self.state.withLock { $0.isOpen }
    }

    nonisolated(nonsending) func wait() async {
        await withCheckedContinuation { continuation in
            let open = self.state.withLock { state in
                state.arrivals += 1
                if !state.isOpen { state.waiters.append(continuation) }
                return state.isOpen
            }
            if open { continuation.resume() }
        }
    }

    func open() {
        let waiters = self.state.withLock { state in
            state.isOpen = true
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Record the failure and let the test run its release and cleanup paths.
    func waitForArrival(
        _ count: Int = 1,
        timeout: Duration = TestGate.timeout,
        sourceLocation: SourceLocation = #_sourceLocation) async
    {
        if await !pollUntil(timeout: timeout, { self.arrivals >= count }) {
            Issue.record(
                "Expected \(count) gate arrivals within \(timeout), got \(self.arrivals)",
                sourceLocation: sourceLocation)
        }
    }

    /// A transport ignoring cancellation still needs a deadline if the operation under test never returns.
    func waitWithTimeout(sourceLocation: SourceLocation = #_sourceLocation) async {
        let watchdog = Task {
            if await !pollUntil(timeout: Self.timeout, { self.isOpen }), !Task.isCancelled {
                Issue.record("Timed out waiting for the test to open the gate", sourceLocation: sourceLocation)
                self.open()
            }
        }
        defer { watchdog.cancel() }
        await self.wait()
    }

    func waitForOpen(sourceLocation: SourceLocation = #_sourceLocation) async {
        await expectEventually(timeout: Self.timeout, sourceLocation: sourceLocation) { self.isOpen }
    }
}
