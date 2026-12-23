import Foundation
import Testing
@testable import CodexBarCLI

struct CLIServeMemoryReliefTests {
    @Test
    func `memory is released once after a burst of work and again after the next one`() async {
        let releases = Counter()
        let relief = CLIServeMemoryRelief(quietDelay: .milliseconds(200)) { await releases.add() }
        for _ in 0..<5 {
            relief.workFinished()
        }
        await expectEventually { await releases.value == 1 }
        relief.workFinished()
        await expectEventually { await releases.value == 2 }
    }

    @Test
    func `the quiet delay outlasts a one minute poll and stays short for long intervals`() {
        #expect(CLIServeMemoryRelief.quietDelay(refreshInterval: 0) == .seconds(30))
        #expect(CLIServeMemoryRelief.quietDelay(refreshInterval: 60) == .seconds(90))
        #expect(CLIServeMemoryRelief.quietDelay(refreshInterval: 3600) == .seconds(150))
    }

    @Test
    func `a source that outlives its request still reports when it ends`() async {
        let finished = Counter()
        let gate = AsyncStream.makeStream(of: Void.self)
        let coordinator = CLIServeOperationCoordinator<Int>(sourceFinished: { Task { await finished.add() } })
        let value = await coordinator.value(
            for: "cost",
            fingerprint: "a",
            deadline: ContinuousClock().now.advanced(by: .milliseconds(50)),
            timeoutValue: -1)
        {
            // Ignores cancellation, like a scan that is committing its results.
            await Task.detached { for await _ in gate.stream {
                break
            } }.value
            return 1
        }
        #expect(value == -1)
        #expect(await finished.value == 0)
        gate.continuation.yield()
        await expectEventually { await finished.value == 1 }
    }

    private actor Counter {
        private(set) var value = 0

        func add() {
            self.value += 1
        }
    }
}
