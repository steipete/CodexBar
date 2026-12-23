import Testing

@MainActor
struct TestGateTests {
    @Test
    func `opening before wait lets late work finish`() async {
        let gate = TestGate()
        gate.open()
        var finished = false
        let work = Task {
            await gate.wait()
            finished = true
        }
        await expectEventually(timeout: TestGate.timeout) { finished }
        gate.open()
        await work.value
    }

    @Test
    func `opening releases all current waiters and stays open`() async {
        let gate = TestGate()
        let first = Task { await gate.wait() }
        let second = Task { await gate.wait() }
        await gate.waitForArrival(2)
        #expect(gate.isWaiting)
        gate.open()
        #expect(!gate.isWaiting)
        await first.value
        await second.value
        await gate.wait()
        #expect(gate.arrivals == 3)
    }

    @Test
    func `a missing arrival records a failure at the deadline`() async {
        let gate = TestGate()
        await withKnownIssue("The second arrival never happens") {
            gate.open()
            await gate.wait()
            await gate.waitForArrival(2, timeout: .zero)
        }
        #expect(gate.arrivals == 1)
    }
}
