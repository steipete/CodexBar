import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityQuotaResetParsingTests {
    @Test(arguments: ["1970-01-01T00:00:00Z", "0001-01-01T00:00:00Z", "0", "-1", "nan", "inf"])
    func `CLI ignores unscheduled and invalid reset times`(value: String) {
        #expect(AntigravityStatusProbe.parseDate(value) == nil)
    }

    @Test
    func `CLI accepts fractional seconds and preserves numeric and whole second resets`() throws {
        let expected = Date(timeIntervalSince1970: 1_789_670_427)
        #expect(AntigravityStatusProbe.parseDate("1789670427") == expected)
        #expect(AntigravityStatusProbe.parseDate("2026-09-17T18:40:27Z") == expected)
        let reset = try #require(AntigravityStatusProbe.parseDate(" 2026-09-17T18:40:27.123456Z "))
        #expect(abs(reset.timeIntervalSince(expected) - 0.123456) < 0.001)
    }
}
