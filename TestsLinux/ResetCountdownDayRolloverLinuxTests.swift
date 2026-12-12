import Foundation
import Testing
@testable import CodexBarCore

struct ResetCountdownDayRolloverLinuxTests {
    @Test(arguments: [(23.0, "Resets in 23h 0m"), (24.0, "Resets in 1d 0h"), (25.0, "Resets in 1d 1h")])
    func `compact reset descriptions roll over at twenty four hours`(hours: Double, expected: String) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(UsageFormatter.compactResetDescription(now.addingTimeInterval(hours * 3600), now: now) == expected)
    }
}
