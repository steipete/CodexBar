import CodexBarCore
import Foundation

extension UsageStore {
    func widgetSourceSnapshot(for provider: UsageProvider) -> UsageSnapshot? {
        if provider == .deepseek {
            return self.presentationSnapshot(for: .deepseek)
        }
        return self.snapshots[provider.instanceID]
    }

    func widgetTokenSnapshot(for provider: UsageProvider) -> CostUsageTokenSnapshot? {
        let rawTokenSnapshot = self.tokenSnapshotForCurrentProviderConfig(for: provider)?.snapshot
        if provider == .deepseek, !self.settings.showOptionalCreditsAndExtraUsage {
            return nil
        }
        return rawTokenSnapshot
    }

    nonisolated static func widgetChartProjection(
        for provider: UsageProvider,
        from snapshot: CostUsageTokenSnapshot?) -> DeepSeekWidgetChartProjection?
    {
        guard provider == .deepseek, let snapshot else { return nil }
        return Self.deepSeekWidgetChartProjection(from: snapshot)
    }

    nonisolated static func widgetDetails(
        for provider: UsageProvider,
        snapshot: UsageSnapshot?,
        showOptionalCreditsAndExtraUsage: Bool) -> [ProviderDetailSection]?
    {
        guard let snapshot, !snapshot.details.isEmpty else { return nil }
        guard provider == .deepseek else { return snapshot.details }
        guard showOptionalCreditsAndExtraUsage else { return nil }
        // Widgets render grouped `dailyUsage` bars (<= 45 points), so omit DeepSeek's raw detail charts.
        let stripped = snapshot.details.compactMap { section -> ProviderDetailSection? in
            guard section.chart != nil else { return section }
            guard !section.rows.isEmpty else { return nil }
            return try? ProviderDetailSection(title: section.title, rows: section.rows, chart: nil)
        }
        return stripped.isEmpty ? nil : stripped
    }

    struct DeepSeekWidgetChartProjection: Sendable, Equatable {
        let points: [WidgetSnapshot.DailyUsagePoint]
        let chartTitle: String?
        let compactPeriodLabel: String?
        let startDayKey: String?
        let endDayKey: String?
        let bucketDays: Int?
        let prefersCostMode: Bool?
    }

    private struct WidgetDayBucketAggregate: Sendable {
        private(set) var tokens: Int?
        private(set) var tokensInvalid = false
        private(set) var costUSD: Double?
        private(set) var costInvalid = false

        mutating func add(tokens: Int?, costUSD: Double?) {
            self.addTokensOnly(tokens)
            self.addCostOnly(costUSD)
        }

        private mutating func addTokensOnly(_ tokens: Int?) {
            guard let tokens, !self.tokensInvalid else { return }
            guard tokens >= 0 else {
                self.tokensInvalid = true
                self.tokens = nil
                return
            }
            if let existing = self.tokens {
                let addition = existing.addingReportingOverflow(tokens)
                if addition.overflow {
                    self.tokensInvalid = true
                    self.tokens = nil
                } else {
                    self.tokens = addition.partialValue
                }
            } else {
                self.tokens = tokens
            }
        }

        private mutating func addCostOnly(_ costUSD: Double?) {
            guard !self.costInvalid else { return }
            guard let costUSD, costUSD.isFinite, costUSD.sign != .minus else {
                self.costInvalid = true
                self.costUSD = nil
                return
            }
            if let existing = self.costUSD {
                let sum = existing + costUSD
                if sum.isFinite {
                    self.costUSD = sum
                } else {
                    self.costInvalid = true
                    self.costUSD = nil
                }
            } else {
                self.costUSD = costUSD
            }
        }

        mutating func merge(_ other: Self) {
            if other.tokensInvalid {
                self.tokensInvalid = true
                self.tokens = nil
            } else if let otherTokens = other.tokens, !self.tokensInvalid {
                self.addTokensOnly(otherTokens)
            }
            if other.costInvalid {
                self.costInvalid = true
                self.costUSD = nil
            } else if let otherCost = other.costUSD, !self.costInvalid {
                self.addCostOnly(otherCost)
            }
        }
    }

    nonisolated static func deepSeekWidgetChartProjection(
        from snapshot: CostUsageTokenSnapshot,
        maxBuckets: Int = 45) -> DeepSeekWidgetChartProjection
    {
        let calendar = CostUsageLocalDay.fixedOffsetGregorianCalendar(secondsFromGMT: 0)
        var entriesByDay: [String: WidgetDayBucketAggregate] = [:]
        var orderedDayKeys: [String] = []
        for entry in snapshot.daily {
            if entriesByDay[entry.date] == nil {
                orderedDayKeys.append(entry.date)
            }
            var aggregate = entriesByDay[entry.date] ?? WidgetDayBucketAggregate()
            aggregate.add(tokens: entry.totalTokens, costUSD: entry.costUSD)
            entriesByDay[entry.date] = aggregate
        }

        let intervalDates = (snapshot.coveredDayIntervals ?? []).flatMap { interval -> [Date] in
            [
                CostUsageLocalDay.date(fromKey: interval.startDay, calendar: calendar),
                CostUsageLocalDay.date(fromKey: interval.endDay, calendar: calendar),
            ].compactMap(\.self)
        }
        let entryDates = entriesByDay.keys.compactMap { CostUsageLocalDay.date(fromKey: $0, calendar: calendar) }
        let allDates = intervalDates + entryDates
        let hasAnyCost = entriesByDay.values.contains { !$0.costInvalid && $0.costUSD != nil }
        let chartTitle = snapshot.historyLabel
            ?? (snapshot.historyDays == 1 ? "Today" : "Last \(snapshot.historyDays) days")
        let compactLabel = Self.deepSeekCompactWidgetPeriodLabel(from: snapshot)

        guard let startDate = allDates.min(), let endDate = allDates.max() else {
            return DeepSeekWidgetChartProjection(
                points: [],
                chartTitle: chartTitle,
                compactPeriodLabel: compactLabel,
                startDayKey: nil,
                endDayKey: nil,
                bucketDays: nil,
                prefersCostMode: nil)
        }

        let startDayKey = CostUsageLocalDay.key(from: startDate, calendar: calendar)
        let endDayKey = CostUsageLocalDay.key(from: endDate, calendar: calendar)
        let spanDays = max(1, (calendar.dateComponents([.day], from: startDate, to: endDate).day ?? 0) + 1)
        let bucketLimit = max(1, maxBuckets)

        if spanDays <= bucketLimit, orderedDayKeys.count <= bucketLimit {
            let points = orderedDayKeys.map { dayKey in
                let aggregate = entriesByDay[dayKey]
                return WidgetSnapshot.DailyUsagePoint(
                    dayKey: dayKey,
                    totalTokens: aggregate?.tokensInvalid == true ? nil : aggregate?.tokens,
                    costUSD: aggregate?.costInvalid == true ? nil : aggregate?.costUSD)
            }
            return DeepSeekWidgetChartProjection(
                points: points,
                chartTitle: chartTitle,
                compactPeriodLabel: compactLabel,
                startDayKey: startDayKey,
                endDayKey: endDayKey,
                bucketDays: nil,
                prefersCostMode: hasAnyCost ? true : nil)
        }

        let bucketDays = Self.calendarAlignedWidgetBucketDays(spanDays: spanDays, maxBuckets: bucketLimit)
        let parsedIntervals: [ClosedRange<Date>] = (snapshot.coveredDayIntervals ?? []).compactMap { interval in
            guard let start = CostUsageLocalDay.date(fromKey: interval.startDay, calendar: calendar),
                  let end = CostUsageLocalDay.date(fromKey: interval.endDay, calendar: calendar),
                  start <= end
            else { return nil }
            return start...end
        }

        // Group backwards from endDate so the newest bar ends cleanly on endDayKey, then reverse to chronological.
        var reversedPoints: [WidgetSnapshot.DailyUsagePoint] = []
        var bucketEnd = endDate
        while bucketEnd >= startDate {
            let candidateStart = calendar.date(byAdding: .day, value: -(bucketDays - 1), to: bucketEnd) ?? startDate
            let bucketStart = max(startDate, candidateStart)

            var bucket = WidgetDayBucketAggregate()
            var sawCoveredDay = parsedIntervals.isEmpty

            var day = bucketStart
            while day <= bucketEnd {
                if !sawCoveredDay, parsedIntervals.contains(where: { $0.contains(day) }) {
                    sawCoveredDay = true
                }
                let key = CostUsageLocalDay.key(from: day, calendar: calendar)
                if let entry = entriesByDay[key] {
                    bucket.merge(entry)
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }

            let isNewestBucket = bucketEnd == endDate
            let bucketKey = isNewestBucket
                ? endDayKey
                : CostUsageLocalDay.key(from: bucketStart, calendar: calendar)
            let pointTokens: Int? = if bucket.tokensInvalid {
                nil
            } else if let total = bucket.tokens {
                total
            } else {
                sawCoveredDay ? 0 : nil
            }
            let pointCost: Double? = if bucket.costInvalid {
                nil
            } else if let total = bucket.costUSD {
                total
            } else {
                sawCoveredDay && hasAnyCost ? 0 : nil
            }
            reversedPoints.append(WidgetSnapshot.DailyUsagePoint(
                dayKey: bucketKey,
                totalTokens: pointTokens,
                costUSD: pointCost))

            guard let previousEnd = calendar.date(byAdding: .day, value: -1, to: bucketStart) else { break }
            bucketEnd = previousEnd
        }

        return DeepSeekWidgetChartProjection(
            points: reversedPoints.reversed(),
            chartTitle: chartTitle,
            compactPeriodLabel: compactLabel,
            startDayKey: startDayKey,
            endDayKey: endDayKey,
            bucketDays: bucketDays,
            prefersCostMode: hasAnyCost ? true : nil)
    }

    private nonisolated static func calendarAlignedWidgetBucketDays(spanDays: Int, maxBuckets: Int) -> Int {
        for candidate in [1, 2, 3, 7, 14, 30] where (spanDays + candidate - 1) / candidate <= maxBuckets {
            return candidate
        }
        return max(1, (spanDays + maxBuckets - 1) / maxBuckets)
    }

    private nonisolated static func deepSeekCompactWidgetPeriodLabel(from snapshot: CostUsageTokenSnapshot) -> String? {
        guard let label = snapshot.historyLabel else { return nil }
        if label == "This month" || label == "Month to date" {
            return label
        }
        if let intervals = snapshot.coveredDayIntervals, snapshot.historyScanIsPartial {
            let calendar = CostUsageLocalDay.fixedOffsetGregorianCalendar(secondsFromGMT: 0)
            let coveredDays = intervals.reduce(0) { sum, interval in
                guard let start = CostUsageLocalDay.date(fromKey: interval.startDay, calendar: calendar),
                      let end = CostUsageLocalDay.date(fromKey: interval.endDay, calendar: calendar),
                      start <= end
                else { return sum }
                return sum + (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1
            }
            if coveredDays > 0, coveredDays < snapshot.historyDays {
                return "\(coveredDays)/\(snapshot.historyDays)d"
            }
        }
        if label == "Last \(snapshot.historyDays) days" {
            return "\(snapshot.historyDays)d"
        }
        return label
    }
}
