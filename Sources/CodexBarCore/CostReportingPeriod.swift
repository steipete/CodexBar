import Foundation

/// Calendar selection shared by cost surfaces. Day counts are resolved at the operation boundary.
public enum CostReportingPeriod: Hashable, Sendable, RawRepresentable {
    case rolling(days: Int)
    case monthToDate
    case allTime

    public static let defaultsKey = "costReportingPeriod"
    public static let legacyDaysKey = "tokenCostUsageHistoryDays"

    public init?(rawValue: String) {
        switch rawValue {
        case "month-to-date": self = .monthToDate
        case "all": self = .allTime
        default:
            guard rawValue.hasPrefix("rolling:"), let days = Int(rawValue.dropFirst(8)), days > 0 else { return nil }
            self = .rolling(days: min(365, days))
        }
    }

    public var rawValue: String {
        switch self {
        case let .rolling(days): "rolling:\(days)"
        case .monthToDate: "month-to-date"
        case .allTime: "all"
        }
    }

    public static func migrated(rawValue: String?, legacyDays: Int?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? .rolling(days: max(1, min(365, legacyDays ?? 30)))
    }

    public var label: String {
        switch self {
        case let .rolling(days): days == 1 ? "Today" : "Last \(days) days"
        case .monthToDate: "Month to date"
        case .allTime: "All"
        }
    }

    public func bounds(now: Date, calendar: Calendar = .current, earliest: Date? = nil) -> ClosedRange<Date> {
        let calendar = CostUsageLocalDay.gregorianCalendar(matching: calendar)
        let end = calendar.startOfDay(for: now)
        let start: Date = switch self {
        case let .rolling(days): calendar.date(byAdding: .day, value: -(max(1, days) - 1), to: end) ?? end
        case .monthToDate: calendar.dateInterval(of: .month, for: now)?.start ?? end
        case .allTime: calendar.startOfDay(for: earliest ?? .distantPast)
        }
        return calendar.startOfDay(for: min(start, end))...end
    }

    public func days(now: Date, calendar: Calendar = .current, earliest: Date? = nil) -> Int {
        let bounds = self.bounds(now: now, calendar: calendar, earliest: earliest)
        return (calendar.dateComponents([.day], from: bounds.lowerBound, to: bounds.upperBound).day ?? 0) + 1
    }

    public func entries(
        _ entries: [CostUsageDailyReport.Entry], now: Date, calendar: Calendar) -> [CostUsageDailyReport.Entry]
    {
        let bounds = self.bounds(now: now, calendar: calendar)
        let start = CostUsageLocalDay.key(from: bounds.lowerBound, calendar: calendar)
        let end = CostUsageLocalDay.key(from: bounds.upperBound, calendar: calendar)
        return entries.filter {
            guard let day = CostUsageTokenSnapshot.localDayKey(for: $0.date, calendar: calendar) else { return false }
            return day >= start && day <= end
        }
    }

    public func identity(now: Date, calendar: Calendar = .current) -> String {
        let bounds = self.bounds(now: now, calendar: calendar)
        return "\(self.rawValue)|\(calendar.timeZone.identifier)|"
            + "\(CostUsageLocalDay.key(from: bounds.lowerBound, calendar: calendar))|"
            + CostUsageLocalDay.key(from: bounds.upperBound, calendar: calendar)
    }
}

extension CostUsageTokenSnapshot {
    public func displayHistoryDays(calendar sourceCalendar: Calendar = .current) -> Int {
        guard self.reportingPeriod == .allTime else { return self.historyDays }
        let calendar = self.bucketCalendar ?? sourceCalendar
        let earliest = self.daily.compactMap {
            Self.localDayKey(for: $0.date, calendar: calendar)
                .flatMap { CostUsageLocalDay.date(fromKey: $0, calendar: calendar) }
        }.min()
        return CostReportingPeriod.allTime.days(
            now: self.historyEndDate ?? self.updatedAt,
            calendar: calendar,
            earliest: earliest ?? self.historyEndDate ?? self.updatedAt)
    }

    public var periodLabel: String {
        self.historyLabel ?? self.reportingPeriod?.label ?? CostReportingPeriod.rolling(days: self.historyDays).label
    }

    /// Attach the selection only after a scan of the resolved window, never to a previous-period cache entry.
    public func reporting(_ period: CostReportingPeriod) -> Self {
        if case .rolling = period { return self }
        var result = self
        result.reportingPeriod = period
        result.historyLabel = period.label
        return result
    }

    /// Daily-backed provider reports can cover a billing cycle wider than the selected calendar window.
    public func selecting(_ period: CostReportingPeriod, now: Date, calendar sourceCalendar: Calendar) -> Self {
        let calendar = self.bucketCalendar ?? sourceCalendar
        if case let .rolling(days) = period, days < self.historyDays {
            return self.slicing(toRollingDays: max(1, days), now: now, calendar: calendar)
        }
        guard period == .monthToDate else { return self.reporting(period) }
        let bounds = period.bounds(now: now, calendar: calendar)
        let coverage = CostReportingPeriod.rolling(days: self.historyDays).bounds(
            now: self.historyEndDate ?? self.updatedAt,
            calendar: calendar)
        let coverageContainsPeriod = coverage.lowerBound <= bounds.lowerBound
            && coverage.upperBound >= bounds.upperBound
        let entries = period.entries(self.daily, now: now, calendar: calendar)
        var result = CostUsageFetcher.tokenSnapshot(
            from: .init(
                data: entries,
                summary: self.historyScanIsPartial ? CostUsageDailyReport.summary(for: entries) : nil),
            now: now,
            historyDays: period.days(now: now, calendar: calendar),
            currencyCode: self.currencyCode,
            calendar: calendar,
            historyCoverageIsEstablished: self.historyCoverageIsEstablished && coverageContainsPeriod,
            historyScanIsPartial: self.historyScanIsPartial,
            hasSettledMissingParentGap: self.hasSettledMissingParentGap && coverageContainsPeriod,
            monetaryValuesAreAvailable: self.hasSettledMissingParentGap
                || self.last30DaysCostUSD != nil || self.daily.contains { $0.costUSD != nil },
            costProvenance: self.costProvenance,
            credentialScopeFingerprint: self.credentialScopeFingerprint,
            updatedAt: self.updatedAt).reporting(period)
        result.observedAt = self.observedAt
        result.historyEndDate = bounds.upperBound
        result.bucketCalendar = calendar
        if result.daily.isEmpty, result.historyIsFullyScanned, self.last30DaysRequests != nil {
            result.sessionRequests = 0
            result.last30DaysRequests = 0
        }
        return result
    }

    /// Narrows dated totals without widening coverage or inventing unavailable metrics. Session values survive
    /// only on their original billing day; a completed-days source must not turn missing Today data into zero.
    private func slicing(toRollingDays days: Int, now: Date, calendar: Calendar) -> Self {
        let period = CostReportingPeriod.rolling(days: days)
        let bounds = period.bounds(now: now, calendar: calendar)
        let coverage = CostReportingPeriod.rolling(days: self.historyDays).bounds(
            now: self.historyEndDate ?? self.updatedAt,
            calendar: calendar)
        let entries = period.entries(self.daily, now: now, calendar: calendar)
        // A positive aggregate cannot establish an empty slice without dated values.
        let tracksCost = self.last30DaysCostUSD == 0 || self.daily.contains { $0.costUSD != nil }
        let tracksTokens = self.last30DaysTokens == 0 || self.daily.contains { $0.totalTokens != nil }
        let tracksRequests = self.last30DaysRequests == 0 || self.daily.contains { $0.requestCount != nil }
        let established = self.historyCoverageIsEstablished
            && coverage.lowerBound <= bounds.lowerBound && coverage.upperBound >= bounds.upperBound
            && (self.last30DaysCostUSD == nil || tracksCost)
            && (self.last30DaysTokens == nil || tracksTokens)
            && (self.last30DaysRequests == nil || tracksRequests)
        let provenEmpty = established && !self.historyScanIsPartial
        let sliced = CostUsageFetcher.tokenSnapshot(
            from: .init(data: entries, summary: nil),
            now: now,
            historyDays: days,
            calendar: calendar,
            historyCoverageIsEstablished: established,
            historyScanIsPartial: self.historyScanIsPartial,
            monetaryValuesAreAvailable: tracksCost)
        let retainsSession = calendar.isDate(self.historyEndDate ?? self.updatedAt, inSameDayAs: now)
        var result = Self(
            sessionTokens: retainsSession ? self.sessionTokens : nil,
            sessionCostUSD: retainsSession ? self.sessionCostUSD : nil,
            sessionRequests: retainsSession ? self.sessionRequests : nil,
            last30DaysTokens: tracksTokens ? sliced.last30DaysTokens : nil,
            last30DaysCostUSD: sliced.last30DaysCostUSD,
            last30DaysRequests: entries.isEmpty && provenEmpty && tracksRequests ? 0 : sliced.last30DaysRequests,
            currencyCode: self.currencyCode,
            historyDays: days,
            historyCoverageIsEstablished: established,
            historyScanIsPartial: self.historyScanIsPartial,
            // A wider label and metered total describe coverage the narrower window no longer has.
            historyLabel: sliced.historyIsFullyScanned ? nil : "\(period.label) (partial)",
            meteredCostUSD: nil,
            // Daily rows do not retain the metered/estimated dollar split of a mixed source.
            costProvenance: self.costProvenance == .mixed ? .unknown : self.costProvenance,
            credentialScopeFingerprint: self.credentialScopeFingerprint,
            daily: entries,
            updatedAt: self.updatedAt)
        result.observedAt = self.observedAt
        result.historyEndDate = bounds.upperBound
        result.bucketCalendar = calendar
        return result
    }
}
