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
