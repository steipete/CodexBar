import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct ClaudeSessionBarTests {
    @Test
    func `An exhausted week blocks the session until the weekly reset`() {
        let now = Date(timeIntervalSince1970: 1000)
        let reset = now.addingTimeInterval(60)
        let week = RateWindow(usedPercent: 100, windowMinutes: 10080, resetsAt: reset, resetDescription: nil)
        for used in [0.0, 7.0, 100.0] {
            let session = RateWindow(
                usedPercent: used,
                windowMinutes: 300,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil)
            let snapshot = UsageSnapshot(primary: session, secondary: week, updatedAt: now)
            #expect(ClaudeSessionBar.remaining(in: snapshot, now: now) == 0)
            #expect(ClaudeSessionBar.remaining(in: snapshot, now: reset) == 100 - used)
        }
    }

    @Test
    func `A partially used week does not replace the five hour reading`() {
        let now = Date()
        let session = RateWindow(usedPercent: 7, windowMinutes: 300, resetsAt: nil, resetDescription: nil)
        let week = RateWindow(usedPercent: 98, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)
        let snapshot = UsageSnapshot(primary: session, secondary: week, updatedAt: now)
        #expect(ClaudeSessionBar.remaining(in: snapshot, now: now) == 93)
        let missing = UsageSnapshot(primary: nil, secondary: week, updatedAt: now)
        #expect(ClaudeSessionBar.remaining(in: missing, now: now) == nil)
    }
}
