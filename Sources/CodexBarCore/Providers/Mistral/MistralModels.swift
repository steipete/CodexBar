import Foundation

// MARK: - API Response Models

/// Top-level response from `GET https://admin.mistral.ai/api/billing/v2/usage`.
struct MistralBillingResponse: Codable {
    let completion: MistralModelUsageCategory?
    let chat: MistralModelUsageCategory?
    let vibeCode: MistralVibeCodeUsageCategory?
    let ocr: MistralModelUsageCategory?
    let connectors: MistralModelUsageCategory?
    let librariesApi: MistralLibrariesUsageCategory?
    let fineTuning: MistralFineTuningCategory?
    let audio: MistralModelUsageCategory?
    let vibeUsage: Double?
    let date: String?
    let previousMonth: String?
    let nextMonth: String?
    let startDate: String?
    let endDate: String?
    let currency: String?
    let currencySymbol: String?
    let prices: [MistralPrice]?

    enum CodingKeys: String, CodingKey {
        case completion, chat, ocr, connectors, audio, date, currency, prices
        case vibeCode = "vibe_code"
        case librariesApi = "libraries_api"
        case fineTuning = "fine_tuning"
        case vibeUsage = "vibe_usage"
        case previousMonth = "previous_month"
        case nextMonth = "next_month"
        case startDate = "start_date"
        case endDate = "end_date"
        case currencySymbol = "currency_symbol"
    }
}

struct MistralModelUsageCategory: Codable {
    let models: [String: MistralModelUsageData]?
}

struct MistralVibeCodeUsageCategory: Codable {
    let completion: MistralModelUsageCategory?
}

struct MistralLibrariesUsageCategory: Codable {
    let pages: MistralModelUsageCategory?
    let tokens: MistralModelUsageCategory?
}

struct MistralFineTuningCategory: Codable {
    let training: [String: MistralModelUsageData]?
    let storage: [String: MistralModelUsageData]?
}

struct MistralModelUsageData: Codable {
    let input: [MistralUsageEntry]?
    let output: [MistralUsageEntry]?
    let cached: [MistralUsageEntry]?
}

struct MistralUsageEntry: Codable {
    let usageType: String?
    let eventType: String?
    let billingMetric: String?
    let billingDisplayName: String?
    let billingGroup: String?
    let apiZone: String?
    let serviceTier: String?
    let timestamp: String?
    let value: Int?
    let valuePaid: Int?

    enum CodingKeys: String, CodingKey {
        case timestamp, value
        case usageType = "usage_type"
        case eventType = "event_type"
        case billingMetric = "billing_metric"
        case billingDisplayName = "billing_display_name"
        case billingGroup = "billing_group"
        case apiZone = "api_zone"
        case serviceTier = "service_tier"
        case valuePaid = "value_paid"
    }
}

struct MistralPrice: Codable {
    let eventType: String?
    let billingMetric: String?
    let billingGroup: String?
    let apiZone: String?
    let serviceTier: String?
    let price: String?

    enum CodingKeys: String, CodingKey {
        case price
        case eventType = "event_type"
        case billingMetric = "billing_metric"
        case billingGroup = "billing_group"
        case apiZone = "api_zone"
        case serviceTier = "service_tier"
    }
}

// MARK: - Intermediate Snapshot

public struct MistralDailyUsageBucket: Codable, Equatable, Sendable, Identifiable {
    public struct ModelBreakdown: Codable, Equatable, Sendable, Identifiable {
        public let name: String
        public let cost: Double
        public let inputTokens: Int
        public let cachedTokens: Int
        public let outputTokens: Int

        public var id: String {
            self.name
        }

        public var totalTokens: Int {
            guard let total = self.checkedTotalTokens else {
                preconditionFailure("Mistral token count exceeds supported range")
            }
            return total
        }

        package var checkedTotalTokens: Int? {
            MistralTokenMath.total(input: self.inputTokens, cached: self.cachedTokens, output: self.outputTokens)
        }

        public init(name: String, cost: Double, inputTokens: Int, cachedTokens: Int, outputTokens: Int) {
            self.name = name
            self.cost = cost
            self.inputTokens = inputTokens
            self.cachedTokens = cachedTokens
            self.outputTokens = outputTokens
        }
    }

    public let day: String
    public let cost: Double
    public let inputTokens: Int
    public let cachedTokens: Int
    public let outputTokens: Int
    public let models: [ModelBreakdown]

    public var id: String {
        self.day
    }

    public var totalTokens: Int {
        guard let total = self.checkedTotalTokens else {
            preconditionFailure("Mistral token count exceeds supported range")
        }
        return total
    }

    package var checkedTotalTokens: Int? {
        MistralTokenMath.total(input: self.inputTokens, cached: self.cachedTokens, output: self.outputTokens)
    }

    public init(
        day: String,
        cost: Double,
        inputTokens: Int,
        cachedTokens: Int,
        outputTokens: Int,
        models: [ModelBreakdown])
    {
        self.day = day
        self.cost = cost
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.models = models
    }
}

public struct MistralUsageSnapshot: Codable, Sendable {
    public let totalCost: Double
    public let currency: String
    public let currencySymbol: String
    public let totalInputTokens: Int
    public let totalOutputTokens: Int
    public let totalCachedTokens: Int
    public let modelCount: Int
    public let daily: [MistralDailyUsageBucket]
    public let credits: MistralCreditsSnapshot?
    public let startDate: Date?
    public let endDate: Date?
    public let updatedAt: Date

    package var checkedTotalTokens: Int? {
        MistralTokenMath.total(
            input: self.totalInputTokens, cached: self.totalCachedTokens, output: self.totalOutputTokens)
    }

    public init(
        totalCost: Double,
        currency: String,
        currencySymbol: String,
        totalInputTokens: Int,
        totalOutputTokens: Int,
        totalCachedTokens: Int,
        modelCount: Int,
        daily: [MistralDailyUsageBucket] = [],
        credits: MistralCreditsSnapshot? = nil,
        startDate: Date?,
        endDate: Date?,
        updatedAt: Date)
    {
        self.totalCost = totalCost
        self.currency = currency
        self.currencySymbol = currencySymbol
        self.totalInputTokens = totalInputTokens
        self.totalOutputTokens = totalOutputTokens
        self.totalCachedTokens = totalCachedTokens
        self.modelCount = modelCount
        self.daily = daily.sorted { $0.day < $1.day }
        self.credits = credits
        self.startDate = startDate
        self.endDate = endDate
        self.updatedAt = updatedAt
    }

    public func with(credits: MistralCreditsSnapshot?) -> MistralUsageSnapshot {
        MistralUsageSnapshot(
            totalCost: self.totalCost,
            currency: self.currency,
            currencySymbol: self.currencySymbol,
            totalInputTokens: self.totalInputTokens,
            totalOutputTokens: self.totalOutputTokens,
            totalCachedTokens: self.totalCachedTokens,
            modelCount: self.modelCount,
            daily: self.daily,
            credits: credits,
            startDate: self.startDate,
            endDate: self.endDate,
            updatedAt: self.updatedAt)
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        // Negative totalCost means a refund/credit adjustment; clamp to zero rather than
        // showing a confusing negative amount in the menu bar.
        let spendText = if self.totalCost > 0 {
            "\(self.currencySymbol)\(String(format: "%.4f", self.totalCost)) this month"
        } else {
            "\(self.currencySymbol)0.0000 this month"
        }
        let identity = ProviderIdentitySnapshot(
            providerID: .mistral,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: "API spend: \(spendText)")
        return UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: nil,
            mistralUsage: self,
            updatedAt: self.updatedAt,
            identity: identity)
    }

    public func toCostUsageTokenSnapshot(historyDays: Int = 30) -> CostUsageTokenSnapshot {
        let window = self.dailyWindow(requestedHistoryDays: historyDays)
        let hasUnplacedCost = window.rows.contains { row in
            row.date == nil && (row.bucket.cost != 0 || row.bucket.models.contains { $0.cost != 0 })
        }
        let hasUnplacedTokens = window.rows.contains { row in
            row.date == nil && (
                row.bucket.inputTokens != 0
                    || row.bucket.cachedTokens != 0
                    || row.bucket.outputTokens != 0
                    || row.bucket.models.contains {
                        $0.inputTokens != 0 || $0.cachedTokens != 0 || $0.outputTokens != 0
                    })
        }
        let costDataIsComplete = window.coverageIsEstablished
            && self.dailyCostMatchesSnapshot()
            && !hasUnplacedCost
        let tokenDataIsComplete = window.coverageIsEstablished
            && self.dailyTokensMatchSnapshot()
            && !hasUnplacedTokens
        let entries = window.rows.map { row in
            let bucket = row.bucket
            let modelBreakdowns = bucket.models.map { model in
                CostUsageDailyReport.ModelBreakdown(
                    modelName: model.name,
                    costUSD: costDataIsComplete ? model.cost : nil,
                    totalTokens: tokenDataIsComplete ? model.checkedTotalTokens : nil)
            }
            let modelsUsed = bucket.models.map(\.name)
            return CostUsageDailyReport.Entry(
                date: bucket.day,
                inputTokens: tokenDataIsComplete ? bucket.inputTokens : nil,
                outputTokens: tokenDataIsComplete ? bucket.outputTokens : nil,
                cacheReadTokens: tokenDataIsComplete ? bucket.cachedTokens : nil,
                cacheCreationTokens: nil,
                totalTokens: tokenDataIsComplete ? bucket.checkedTotalTokens : nil,
                costUSD: costDataIsComplete ? bucket.cost : nil,
                modelsUsed: modelsUsed.isEmpty ? nil : modelsUsed,
                modelBreakdowns: modelBreakdowns.isEmpty ? nil : modelBreakdowns)
        }
        let latestIndex = window.rows.enumerated().lazy
            .compactMap { index, row in row.date.map { (index: index, date: $0) } }
            .max { $0.date < $1.date }?
            .index
        let latest = latestIndex.map { entries[$0] }
        // Completeness already proves that all bucket counters are nonnegative and their full sum fits.
        return CostUsageTokenSnapshot(
            sessionTokens: latest?.totalTokens,
            sessionCostUSD: latest?.costUSD,
            last30DaysTokens: tokenDataIsComplete ? CheckedSum.integers(entries.compactMap(\.totalTokens)) : nil,
            last30DaysCostUSD: costDataIsComplete ? entries.reduce(0) { $0 + ($1.costUSD ?? 0) } : nil,
            currencyCode: self.currency,
            historyDays: window.coveredDays,
            historyCoverageIsEstablished: window.coverageIsEstablished,
            historyLabel: window.isMonthToDate ? "This month" : nil,
            costProvenance: .vendorMetered,
            daily: entries,
            updatedAt: window.observationEnd)
    }

    private struct WindowedBucket {
        let bucket: MistralDailyUsageBucket
        let date: Date?
    }

    private struct DailyWindow {
        let rows: [WindowedBucket]
        let coveredDays: Int
        let coverageIsEstablished: Bool
        let isMonthToDate: Bool
        let observationEnd: Date
    }

    private struct DailyCoverage {
        let days: Int
        let end: Date
        let isEstablished: Bool
    }

    private func dailyWindow(requestedHistoryDays: Int) -> DailyWindow {
        let requestedDays = max(1, min(365, requestedHistoryDays))
        let calendar = Self.apiCalendar
        let selectionEnd = calendar.startOfDay(for: min(self.endDate ?? self.updatedAt, self.updatedAt))
        let windowStart = calendar.date(byAdding: .day, value: -(requestedDays - 1), to: selectionEnd)
            ?? selectionEnd
        var rows: [WindowedBucket] = []
        var selectedDates: [Date] = []
        for bucket in self.daily {
            guard let date = Self.apiDay(from: bucket.day, calendar: calendar) else {
                rows.append(WindowedBucket(bucket: bucket, date: nil))
                continue
            }
            guard date >= windowStart, date <= selectionEnd else { continue }
            rows.append(WindowedBucket(bucket: bucket, date: date))
            selectedDates.append(date)
        }
        let coverage = self.dailyCoverage(
            windowStart: windowStart,
            windowEnd: selectionEnd,
            selectedDates: selectedDates,
            calendar: calendar)

        return DailyWindow(
            rows: rows,
            coveredDays: coverage.days,
            coverageIsEstablished: coverage.isEstablished,
            isMonthToDate: self.isMonthToDateWindow(
                windowStart: windowStart,
                calendar: calendar),
            observationEnd: coverage.end)
    }

    private func dailyCoverage(
        windowStart: Date,
        windowEnd: Date,
        selectedDates: [Date],
        calendar: Calendar) -> DailyCoverage
    {
        if let startDate = self.startDate, self.endDate != nil,
           let coveredDays = Self.inclusiveDayCount(
               from: max(calendar.startOfDay(for: startDate), windowStart),
               through: windowEnd,
               calendar: calendar)
        {
            return DailyCoverage(days: coveredDays, end: windowEnd, isEstablished: true)
        }

        if let firstDay = selectedDates.min(), let lastDay = selectedDates.max(),
           let coveredDays = Self.inclusiveDayCount(from: firstDay, through: lastDay, calendar: calendar)
        {
            return DailyCoverage(days: coveredDays, end: lastDay, isEstablished: true)
        }

        return DailyCoverage(days: 1, end: windowEnd, isEstablished: false)
    }

    private func isMonthToDateWindow(windowStart: Date, calendar: Calendar) -> Bool {
        guard let startDate = self.startDate, let endDate = self.endDate else { return false }
        let monthStart = calendar.startOfDay(for: startDate)
        return calendar.component(.day, from: monthStart) == 1
            && calendar.isDate(monthStart, equalTo: self.updatedAt, toGranularity: .month)
            && calendar.startOfDay(for: endDate) >= calendar.startOfDay(for: self.updatedAt)
            && windowStart <= monthStart
    }

    private func dailyCostMatchesSnapshot() -> Bool {
        guard self.totalCost.isFinite, self.totalCost >= 0 else { return false }
        var dailyCost = 0.0
        for bucket in self.daily {
            guard bucket.cost >= 0, bucket.models.allSatisfy({ $0.cost.isFinite && $0.cost >= 0 }) else {
                return false
            }
            dailyCost += bucket.cost
        }
        guard dailyCost.isFinite else { return false }
        let tolerance = min(1e-6, max(1e-9, max(self.totalCost, dailyCost) * 1e-12))
        return abs(self.totalCost - dailyCost) <= tolerance
    }

    private func dailyTokensMatchSnapshot() -> Bool {
        guard self.hasNonnegativeTokenCounters(),
              let snapshotTokens = self.checkedTotalTokens,
              let dailyTokens = CheckedSum.integers(self.daily.flatMap { bucket in
                  [bucket.inputTokens, bucket.cachedTokens, bucket.outputTokens]
              })
        else { return false }
        return snapshotTokens == dailyTokens
    }

    private func hasNonnegativeTokenCounters() -> Bool {
        guard [self.totalInputTokens, self.totalCachedTokens, self.totalOutputTokens]
            .allSatisfy({ $0 >= 0 })
        else { return false }
        return self.daily.allSatisfy { bucket in
            [bucket.inputTokens, bucket.cachedTokens, bucket.outputTokens].allSatisfy { $0 >= 0 }
                && bucket.models.allSatisfy { model in
                    [model.inputTokens, model.cachedTokens, model.outputTokens].allSatisfy { $0 >= 0 }
                }
        }
    }

    private static var apiCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    private static func inclusiveDayCount(from start: Date, through end: Date, calendar: Calendar) -> Int? {
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        guard startDay <= endDay,
              let difference = calendar.dateComponents([.day], from: startDay, to: endDay).day,
              difference >= 0
        else { return nil }
        return min(365, difference + 1)
    }

    private static func apiDay(from rawValue: String, calendar: Calendar) -> Date? {
        let bytes = Array(rawValue.utf8)
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        guard bytes.count == 10,
              bytes[4] == 45,
              bytes[7] == 45,
              digitIndices.allSatisfy({ (48...57).contains(bytes[$0]) })
        else { return nil }
        let parts = rawValue.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(
                  year: year,
                  month: month,
                  day: day)
        else { return nil }
        return calendar.startOfDay(for: date)
    }
}

public struct MistralCreditsSnapshot: Codable, Equatable, Sendable {
    public let walletAmount: Double
    public let creditNotesAmount: Double
    public let ongoingUsageBalance: Double
    public let currency: String

    public init(
        walletAmount: Double,
        creditNotesAmount: Double,
        ongoingUsageBalance: Double,
        currency: String)
    {
        self.walletAmount = walletAmount
        self.creditNotesAmount = creditNotesAmount
        self.ongoingUsageBalance = ongoingUsageBalance
        self.currency = currency
    }

    public var availableAmount: Double {
        let amount = self.walletAmount + self.creditNotesAmount - self.ongoingUsageBalance
        return amount.isFinite ? max(0, amount) : 0
    }

    public var formattedAvailableAmount: String {
        UsageFormatter.currencyString(self.availableAmount, currencyCode: self.currency)
    }
}
