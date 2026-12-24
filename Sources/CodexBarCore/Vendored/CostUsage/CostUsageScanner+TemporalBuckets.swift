import Foundation

extension CostUsageScanner {
    typealias HourlyBucket = CostUsageTemporalTotals

    struct TemporalBuckets {
        var hourly: [Date: HourlyBucket] = [:]
        /// One entry per request, in any order. A year has too many for a dictionary.
        var quotaSlices: [(timestamp: Date, totals: HourlyBucket)] = []
        var collectsQuotaSlices = true
    }

    static func hourStart(for timestamp: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .hour, for: timestamp)?.start ?? timestamp
    }

    static func date(fromUnixMs millis: Int64?) -> Date? {
        millis.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    static func sortedHourlyEntries(_ buckets: [Date: HourlyBucket]) -> [CostUsageHourlyEntry] {
        buckets.keys.sorted().map { hour in
            (buckets[hour] ?? HourlyBucket()).hourlyEntry(hour: hour)
        }
    }

    static func sortedQuotaSlices(_ slices: [(timestamp: Date, totals: HourlyBucket)]) -> [CostUsageTimedEntry] {
        let slices = slices.sorted { $0.timestamp < $1.timestamp }
        var entries: [CostUsageTimedEntry] = []
        entries.reserveCapacity(slices.count)
        var index = 0
        while index < slices.count {
            let timestamp = slices[index].timestamp
            var totals = slices[index].totals
            index += 1
            while index < slices.count, slices[index].timestamp == timestamp {
                totals.merge(slices[index].totals)
                index += 1
            }
            entries.append(totals.timedEntry(timestamp: timestamp))
        }
        return entries
    }

    static func addClaudeTemporal(
        row: ClaudeUsageRow,
        costUSD: Double?,
        range: CostUsageDayRange,
        into buckets: inout TemporalBuckets)
    {
        guard CostUsageDayRange.isInRange(dayKey: row.dayKey, since: range.sinceKey, until: range.untilKey),
              let timestamp = self.date(fromUnixMs: row.timestampUnixMs)
        else { return }
        let hour = self.hourStart(for: timestamp, calendar: range.calendar)
        var totals = HourlyBucket()
        for tokens in [row.input, row.cacheRead, row.cacheCreate, row.output] {
            totals.addTokens(tokens)
        }
        totals.addCost(costUSD)
        buckets.hourly[hour, default: HourlyBucket()].merge(totals)
        guard buckets.collectsQuotaSlices, row.dayKey >= range.quotaSlicesSinceKey else { return }
        buckets.quotaSlices.append((timestamp, totals))
    }

    static func addCodexTemporal(
        _ group: CodexReportGroup,
        ownerIsClear: Bool,
        includesPlan: Bool,
        into buckets: inout TemporalBuckets,
        onPricedRow: ((CodexUsageRow, Double?, Bool) -> Void)? = nil)
    {
        group.addHours(ownerIsClear: ownerIsClear, includesPlan: includesPlan, to: &buckets.hourly)
        guard buckets.collectsQuotaSlices || onPricedRow != nil else { return }
        for (index, request) in group.requests.joined().enumerated() {
            let amount = request.amount(ownerIsClear: ownerIsClear, includesPlan: includesPlan)
            if let onPricedRow { onPricedRow(group.rows[index], amount.costUSD, amount.isComplete) }
            guard buckets.collectsQuotaSlices, let timestamp = self.date(fromUnixMs: request.timestampUnixMs)
            else { continue }
            var slice = HourlyBucket()
            slice.addTokens(request.input)
            slice.addTokens(request.output)
            slice.addCost(amount.costUSD, isComplete: amount.isComplete)
            buckets.quotaSlices.append((timestamp, slice))
        }
    }
}
