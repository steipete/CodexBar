import Foundation
import Testing
@testable import CodexBar

struct UsageStoreTimeoutTests {
    @Test
    func `timeout does not wait for a cancellation ignoring probe`() async {
        let gate = TestGate()
        defer { gate.open() }

        let result = await UsageStore.runWithTimeout(seconds: 0.03) {
            await gate.wait()
            return "late result"
        }

        #expect(result == "Probe timed out after 0s")
        #expect(!gate.isOpen)
    }

    @Test
    func `completed probe wins timeout race`() async {
        let result = await UsageStore.runWithTimeout(seconds: 10) {
            "probe result"
        }

        #expect(result == "probe result")
    }
}
