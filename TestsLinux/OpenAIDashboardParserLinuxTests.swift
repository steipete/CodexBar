import Foundation
import Testing
@testable import CodexBarCore

/// Cross-platform tests for the OpenAI dashboard text parser.
///
/// The dashboard renders reset countdowns like "Resets Wednesday at 3pm". The parser
/// converts a textual weekday into the next occurrence of that weekday so it can be
/// formatted into a concrete `Date`. These tests pin down full-weekday-name coverage
/// because the underlying regex previously missed "Wednesday" and "Saturday" (their
/// abbreviations were not long enough to combine with the optional "day" suffix).
@Suite
struct OpenAIDashboardParserLinuxTests {
    private static func fixedNow() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // 2026-05-21 is a Thursday in the Gregorian calendar; using a fixed anchor keeps
        // the test deterministic regardless of when it executes.
        return calendar.date(from: DateComponents(year: 2026, month: 5, day: 21))!
    }

    private static func body(forWeekday weekday: String) -> String {
        """
        5h limit
        50% remaining
        Resets \(weekday)
        """
    }

    @Test(arguments: [
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
        "wednesday", "saturday",
    ])
    func `parses reset lines for full weekday names including lowercase regressions`(weekday: String) {
        let result = OpenAIDashboardParser.parseRateLimits(
            lines: OpenAIDashboardParser.limitLines(Self.body(forWeekday: weekday)),
            now: Self.fixedNow())
        #expect(result.primary?.resetsAt != nil, "Expected a parsed resetsAt for weekday \(weekday)")
    }

    private static func localDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        // The parser reads dashboard text in the current time zone, so expectations are built in that zone too.
        Calendar(identifier: .gregorian).date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func resetsAt(_ reset: String, now: Date) -> Date? {
        OpenAIDashboardParser.parseRateLimits(
            lines: ["Weekly limit", "41% remaining", "Resets \(reset)"],
            now: now).secondary?.resetsAt
    }

    @Test(arguments: [
        ("tomorrow at 2:15 PM", Self.localDate(2026, 12, 31, 12), Self.localDate(2027, 1, 1, 14, 15)),
        ("Fri at 9:00 AM", Self.localDate(2026, 12, 29, 12), Self.localDate(2027, 1, 1, 9)),
        ("Monday at 9:00 AM", Self.localDate(2026, 12, 29, 12), Self.localDate(2027, 1, 4, 9)),
        ("today at 2:15 PM", Self.localDate(2026, 12, 31, 12), Self.localDate(2026, 12, 31, 14, 15)),
        ("today at 9:00 AM", Self.localDate(2026, 12, 31, 12), Self.localDate(2027, 1, 1, 9)),
        ("Thu at 9:00 AM", Self.localDate(2026, 12, 31, 12), Self.localDate(2027, 1, 7, 9)),
    ])
    func `relative reset days resolve to the named day across new year`(reset: String, now: Date, expected: Date) {
        #expect(Self.resetsAt(reset, now: now) == expected)
    }

    @Test(arguments: [
        ("Jan 2 at 9:00 AM", Self.localDate(2027, 1, 2, 9)),
        ("Jan 2, 9:00AM", Self.localDate(2027, 1, 2, 9)),
        ("Jan 2 at 21:30", Self.localDate(2027, 1, 2, 21, 30)),
        ("Jan 2", Self.localDate(2027, 1, 2, 12)),
        ("1/2 9:00 AM", Self.localDate(2027, 1, 2, 9)),
        ("1/2", Self.localDate(2027, 1, 2, 12)),
    ])
    func `yearless January reset seen in late December lands in the next year`(reset: String, expected: Date) {
        #expect(Self.resetsAt(reset, now: Self.localDate(2026, 12, 29, 12)) == expected)
    }

    @Test(arguments: [
        ("Dec 31 at 11:00 PM", Self.localDate(2027, 1, 1, 12), Self.localDate(2026, 12, 31, 23)),
        ("12/31 11:00 PM", Self.localDate(2027, 1, 1, 12), Self.localDate(2026, 12, 31, 23)),
        ("Dec 29 at 9:00 AM", Self.localDate(2026, 12, 29, 12), Self.localDate(2026, 12, 29, 9)),
        ("Jun 2 at 9:00 AM", Self.localDate(2026, 6, 2, 12), Self.localDate(2026, 6, 2, 9)),
    ])
    func `yearless reset that just passed stays in the past`(reset: String, now: Date, expected: Date) {
        #expect(Self.resetsAt(reset, now: now) == expected)
    }

    @Test(arguments: [
        ("today at 2:15 PM", Self.localDate(2026, 6, 2, 14, 15)),
        ("today at 9:00 AM", Self.localDate(2026, 6, 3, 9)),
        ("tomorrow at 2:15 PM", Self.localDate(2026, 6, 3, 14, 15)),
        ("Fri at 9:00 AM", Self.localDate(2026, 6, 5, 9)),
        ("Tue at 9:00 AM", Self.localDate(2026, 6, 9, 9)),
        ("Jun 30 at 9:00 AM", Self.localDate(2026, 6, 30, 9)),
        ("May 1 at 9:00 AM", Self.localDate(2026, 5, 1, 9)),
    ])
    func `yearless resets seen mid year keep the current year`(reset: String, expected: Date) {
        #expect(Self.resetsAt(reset, now: Self.localDate(2026, 6, 2, 12)) == expected)
    }

    @Test(arguments: [
        ("1/2/2026 9:00 AM", Self.localDate(2026, 1, 2, 9)),
        ("1/2/2028 9:00 AM", Self.localDate(2028, 1, 2, 9)),
        ("2026-01-02 09:00", Self.localDate(2026, 1, 2, 9)),
        ("2027-01-02", Self.localDate(2027, 1, 2, 12)),
    ])
    func `explicit reset year is kept as written`(reset: String, expected: Date) {
        #expect(Self.resetsAt(reset, now: Self.localDate(2026, 12, 29, 12)) == expected)
    }

    @Test(arguments: [
        ("Feb 29 at 9:00 AM", Self.localDate(2028, 2, 27, 12), Self.localDate(2028, 2, 29, 9)),
        ("tomorrow at 9:00 AM", Self.localDate(2028, 2, 28, 12), Self.localDate(2028, 2, 29, 9)),
        ("Mar 1 at 9:00 AM", Self.localDate(2028, 2, 29, 12), Self.localDate(2028, 3, 1, 9)),
    ])
    func `resets around leap day resolve in the leap year`(reset: String, now: Date, expected: Date) {
        #expect(Self.resetsAt(reset, now: now) == expected)
    }

    @Test
    func `reset that is no valid date this year does not borrow another year`() {
        // Feb 29 exists in 2028 but not in 2027. A time skipped by daylight saving fails the same way,
        // but only in some time zones.
        #expect(Self.resetsAt("Feb 29 at 9:00 AM", now: Self.localDate(2027, 2, 27, 12)) == nil)
    }
}
