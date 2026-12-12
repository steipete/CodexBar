import CodexBarCore
import SwiftUI

struct DailyBarChartDetailLines: View {
    let detail: (primary: String, secondary: String?)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(self.detail.primary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 16, alignment: .leading)
            Text(self.detail.secondary ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 16, alignment: .leading)
                .opacity(self.detail.secondary == nil ? 0 : 1)
        }
    }

    static func dateFromDayKey(_ key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2])
        else {
            return nil
        }

        var comps = DateComponents()
        comps.calendar = Calendar.current
        comps.timeZone = TimeZone.current
        comps.year = year
        comps.month = month
        comps.day = day
        // Noon avoids off-by-one-day shifts if anything ends up interpreted in UTC.
        comps.hour = 12
        return comps.date
    }

    static func detailLines(
        dayKey: String?,
        breakdownByDayKey: [String: OpenAIDashboardDailyBreakdown],
        primary: (String, String) -> String) -> (primary: String, secondary: String?)
    {
        guard let key = dayKey,
              let day = breakdownByDayKey[key],
              let date = dateFromDayKey(key)
        else {
            return (L("Hover a bar for details"), nil)
        }

        let dayLabel = date.formatted(.dateTime.month(.abbreviated).day())
        let total = day.totalCreditsUsed.formatted(.number.precision(.fractionLength(0...2)))
        if day.services.isEmpty {
            return (primary(dayLabel, total), nil)
        }
        if day.services.count <= 1, let first = day.services.first {
            let used = first.creditsUsed.formatted(.number.precision(.fractionLength(0...2)))
            return (primary(dayLabel, used), first.service)
        }

        let services = day.services
            .sorted { lhs, rhs in
                if lhs.creditsUsed == rhs.creditsUsed {
                    return lhs.service < rhs.service
                }
                return lhs.creditsUsed > rhs.creditsUsed
            }
            .prefix(3)
            .map { "\($0.service) \($0.creditsUsed.formatted(.number.precision(.fractionLength(0...2))))" }
            .joined(separator: " · ")

        return (primary(dayLabel, total), services)
    }
}
