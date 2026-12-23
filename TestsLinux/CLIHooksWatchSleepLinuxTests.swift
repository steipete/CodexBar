import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIHooksWatchSleepLinuxTests {
    @Test
    func `already requested stop skips sleep`() async {
        let stop = HooksWatchStopSignal()
        stop.request()

        await stop.sleepInterruptibly(interval: 30) { _ in
            Issue.record("An already requested stop must not sleep")
        }
    }

    @Test
    func `stop signals cancel the registered sleep without cancelling the watcher`() async {
        let stop = HooksWatchStopSignal()
        await stop.sleepInterruptibly(interval: 10) { nanoseconds in
            #expect(nanoseconds == 10_000_000_000)
            stop.request()
            #expect(Task.isCancelled)
        }
        #expect(stop.isRequested)
        #expect(!Task.isCancelled)
    }

    private actor Sleeps {
        var count = 0
        var total: UInt64 = 0

        func record(_ nanoseconds: UInt64) {
            self.count += 1
            self.total += nanoseconds
        }
    }

    @Test(arguments: [0.0, -1.0, 0.05, 0.4, 0.45, CodexBarCLI.hooksWatchDefaultInterval])
    func `idle watch sleeps once per positive poll interval`(interval: TimeInterval) async {
        let sleeps = Sleeps()
        await HooksWatchStopSignal().sleepInterruptibly(interval: interval) {
            await sleeps.record($0)
        }
        #expect(await sleeps.total == UInt64((max(0, interval) * 1_000_000_000).rounded()))
        #expect(await sleeps.count == (interval > 0 ? 1 : 0))
    }
}
