import CodexBarCore
import Foundation

extension SpendDashboardModel {
    /// Compares the window/source overlap with the window that was asked for. A source that starts
    /// after the window's own start (a 120-day history viewed over 365 days) or misses trailing days
    /// understates the requested window. Only a source whose contract explicitly excludes the current
    /// in-progress day (completed-days feeds such as OpenRouter) tolerates a one-day trailing lag.
    static func windowCoverageIsPartial(
        input: ProviderInput,
        covered: ClosedRange<Date>?,
        bounds: ClosedRange<Date>,
        calendar: Calendar) -> Bool
    {
        guard let covered, covered.lowerBound <= bounds.lowerBound else { return true }
        let trailingEnd = max(covered.upperBound, bounds.upperBound)
        let allowedTrailingDays = input.snapshot.excludesCurrentDay ? 2 : 1
        return Self.dayCount(in: covered.upperBound...trailingEnd, calendar: calendar) > allowedTrailingDays
    }

    static func day(
        _ rawValue: String,
        input: ProviderInput,
        displayCalendar: Calendar) -> Date?
    {
        self.day(
            rawValue,
            provider: input.provider,
            bucketTimeZone: input.snapshot.bucketTimeZone,
            displayCalendar: displayCalendar)
    }

    static func day(
        _ rawValue: String,
        provider: ProviderInstanceID,
        bucketTimeZone: TimeZone? = nil,
        displayCalendar: Calendar) -> Date?
    {
        let bytes = Array(rawValue.utf8)
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        guard bytes.count == 10,
              bytes[4] == 45,
              bytes[7] == 45,
              digitIndices.allSatisfy({ (48...57).contains(bytes[$0]) })
        else { return nil }
        let parts = rawValue.split(separator: "-")
        let bucketCalendar = bucketTimeZone.map(Self.gregorianCalendar(timeZone:))
            ?? Self.bucketCalendar(for: provider, displayCalendar: displayCalendar)
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let date = bucketCalendar.date(from: DateComponents(year: year, month: month, day: day)),
              bucketCalendar.dateComponents([.year, .month, .day], from: date) == DateComponents(
                  year: year,
                  month: month,
                  day: day)
        else { return nil }
        return displayCalendar.startOfDay(for: date)
    }

    static func bucketCalendar(for input: ProviderInput, displayCalendar: Calendar) -> Calendar {
        if let bucketTimeZone = input.snapshot.bucketTimeZone {
            return self.gregorianCalendar(timeZone: bucketTimeZone)
        }
        return Self.bucketCalendar(for: input.provider, displayCalendar: displayCalendar)
    }
}
