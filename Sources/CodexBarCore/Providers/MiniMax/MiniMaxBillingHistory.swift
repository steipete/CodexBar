import Foundation

public struct MiniMaxBillingSummary: Sendable {
    public let todayTokens: Int
    public let last30DaysTokens: Int
    public let todayCash: Double?
    public let last30DaysCash: Double?
    public let daily: [MiniMaxBillingDay]
    public let topMethods: [MiniMaxBillingBreakdown]
    public let topModels: [MiniMaxBillingBreakdown]
    public let updatedAt: Date

    public init(
        todayTokens: Int,
        last30DaysTokens: Int,
        todayCash: Double?,
        last30DaysCash: Double?,
        daily: [MiniMaxBillingDay],
        topMethods: [MiniMaxBillingBreakdown],
        topModels: [MiniMaxBillingBreakdown],
        updatedAt: Date)
    {
        self.todayTokens = todayTokens
        self.last30DaysTokens = last30DaysTokens
        self.todayCash = todayCash
        self.last30DaysCash = last30DaysCash
        self.daily = daily
        self.topMethods = topMethods
        self.topModels = topModels
        self.updatedAt = updatedAt
    }
}

public struct MiniMaxBillingDay: Sendable, Equatable {
    public let day: String
    public let tokens: Int
    public let cash: Double?

    public init(day: String, tokens: Int, cash: Double?) {
        self.day = day
        self.tokens = tokens
        self.cash = cash
    }
}

public struct MiniMaxBillingBreakdown: Sendable, Equatable {
    public let name: String
    public let tokens: Int
    public let cash: Double?

    public init(name: String, tokens: Int, cash: Double?) {
        self.name = name
        self.tokens = tokens
        self.cash = cash
    }
}

struct MiniMaxBillingHistoryPayload: Decodable {
    let baseResp: MiniMaxBaseResponse?
    let chargeRecords: [MiniMaxBillingRecord]
    let totalCount: Int?

    private enum CodingKeys: String, CodingKey {
        case baseResp = "base_resp"
        case chargeRecords = "charge_records"
        case totalCount = "total_cnt"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.baseResp = try container.decodeIfPresent(MiniMaxBaseResponse.self, forKey: .baseResp)
        self.chargeRecords = try container.decodeIfPresent([MiniMaxBillingRecord].self, forKey: .chargeRecords) ?? []
        self.totalCount = MiniMaxDecoding.decodeInt(container, forKey: .totalCount)
    }
}

struct MiniMaxBillingRecord: Decodable {
    let consumeToken: Int?
    let consumeInputToken: Int?
    let consumeOutputToken: Int?
    let consumeCash: Double?
    let consumeCashAfterVoucher: Double?
    let createdAt: Int?
    let ymd: String?
    let consumeTime: String?
    let method: String?
    let model: String?
    let result: String?
    let status: String?

    private enum CodingKeys: String, CodingKey {
        case consumeToken = "consume_token"
        case consumeInputToken = "consume_input_token"
        case consumeOutputToken = "consume_output_token"
        case consumeCash = "consume_cash"
        case consumeCashAfterVoucher = "consume_cash_after_voucher"
        case createdAt = "created_at"
        case ymd
        case consumeTime = "consume_time"
        case method
        case model
        case result
        case status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.consumeToken = MiniMaxDecoding.decodeInt(container, forKey: .consumeToken)
        self.consumeInputToken = MiniMaxDecoding.decodeInt(container, forKey: .consumeInputToken)
        self.consumeOutputToken = MiniMaxDecoding.decodeInt(container, forKey: .consumeOutputToken)
        self.consumeCash = MiniMaxDecoding.decodeDouble(container, forKey: .consumeCash)
        self.consumeCashAfterVoucher = MiniMaxDecoding.decodeDouble(container, forKey: .consumeCashAfterVoucher)
        self.createdAt = MiniMaxDecoding.decodeInt(container, forKey: .createdAt)
        self.ymd = try container.decodeIfPresent(String.self, forKey: .ymd)
        self.consumeTime = try container.decodeIfPresent(String.self, forKey: .consumeTime)
        self.method = try container.decodeIfPresent(String.self, forKey: .method)
        self.model = try container.decodeIfPresent(String.self, forKey: .model)
        self.result = Self.decodeOptionalScalarString(container, forKey: .result)
        self.status = Self.decodeOptionalScalarString(container, forKey: .status)
    }

    var recordResult: String? {
        [self.result, self.status].lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var tokenCount: Int {
        if let consumeToken, consumeToken > 0 { return consumeToken }
        return max(0, (self.consumeInputToken ?? 0) + (self.consumeOutputToken ?? 0))
    }

    var cashValue: Double? {
        self.consumeCashAfterVoucher ?? self.consumeCash
    }

    private static func decodeOptionalScalarString<K: CodingKey>(
        _ container: KeyedDecodingContainer<K>,
        forKey key: K) -> String?
    {
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
            return String(value)
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
            return String(value)
        }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: key) {
            return String(value)
        }
        return nil
    }
}

enum MiniMaxBillingHistoryParser {
    static func decodePayload(data: Data) throws -> MiniMaxBillingHistoryPayload {
        try JSONDecoder().decode(MiniMaxBillingHistoryPayload.self, from: data)
    }

    private struct Total {
        var tokens = 0
        var cash: Double?

        mutating func add(tokens: Int, cash: Double?) {
            self.tokens += tokens
            if let cash { self.cash = (self.cash ?? 0) + cash }
        }
    }

    static func aggregate(
        records: [MiniMaxBillingRecord],
        now: Date = Date(),
        calendar: Calendar = .current) -> MiniMaxBillingSummary
    {
        let startOf30Days = self.windowStart(now: now, calendar: calendar)

        var daily: [String: (date: Date, total: Total)] = [:]
        var methodTotals: [String: Total] = [:]
        var modelTotals: [String: Total] = [:]

        for record in records {
            if let recordResult = record.recordResult,
               recordResult.caseInsensitiveCompare("SUCCESS") != .orderedSame
            {
                continue
            }

            guard let date = self.recordDate(record, calendar: calendar),
                  date >= startOf30Days,
                  date <= now
            else {
                continue
            }

            let day = self.dayString(date, calendar: calendar)
            let tokens = record.tokenCount
            let cash = record.cashValue
            daily[day, default: (calendar.startOfDay(for: date), Total())].total.add(tokens: tokens, cash: cash)

            if let method = record.method?.trimmingCharacters(in: .whitespacesAndNewlines), !method.isEmpty {
                methodTotals[method, default: Total()].add(tokens: tokens, cash: cash)
            }
            if let model = record.model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                modelTotals[model, default: Total()].add(tokens: tokens, cash: cash)
            }
        }

        let sortedDays = daily
            .sorted { $0.value.date < $1.value.date }
            .map { key, value in
                MiniMaxBillingDay(day: key, tokens: value.total.tokens, cash: value.total.cash)
            }
        let todayKey = self.dayString(now, calendar: calendar)
        let today = daily[todayKey]?.total
        let last30Tokens = sortedDays.reduce(0) { $0 + $1.tokens }
        let last30CashValues = sortedDays.compactMap(\.cash)
        let last30Cash = last30CashValues.isEmpty ? nil : last30CashValues.reduce(0, +)

        return MiniMaxBillingSummary(
            todayTokens: today?.tokens ?? 0,
            last30DaysTokens: last30Tokens,
            todayCash: today?.cash,
            last30DaysCash: last30Cash,
            daily: sortedDays,
            topMethods: self.breakdowns(from: methodTotals),
            topModels: self.breakdowns(from: modelTotals),
            updatedAt: now)
    }

    private static func breakdowns(from totals: [String: Total]) -> [MiniMaxBillingBreakdown] {
        totals
            .map { name, value in
                MiniMaxBillingBreakdown(name: name, tokens: value.tokens, cash: value.cash)
            }
            .sorted {
                if $0.tokens == $1.tokens {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.tokens > $1.tokens
            }
            .prefix(3)
            .map(\.self)
    }

    static func containsRecordBefore30DayWindow(
        _ records: [MiniMaxBillingRecord],
        now: Date = Date(),
        calendar: Calendar = .current) -> Bool
    {
        let startOf30Days = self.windowStart(now: now, calendar: calendar)
        return records.contains { record in
            guard let date = self.recordDate(record, calendar: calendar) else { return false }
            return date < startOf30Days
        }
    }

    private static func windowStart(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -29, to: today) ?? today
    }

    private static func recordDate(_ record: MiniMaxBillingRecord, calendar: Calendar) -> Date? {
        if let createdAt = record.createdAt, createdAt > 0 {
            let interval = createdAt > 1_000_000_000_000
                ? TimeInterval(createdAt) / 1000
                : TimeInterval(createdAt)
            return Date(timeIntervalSince1970: interval)
        }
        let trimmedYMD = record.ymd?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ymd = trimmedYMD?.isEmpty == false ? trimmedYMD : nil
        let trimmedConsumeTime = record.consumeTime?.trimmingCharacters(in: .whitespacesAndNewlines)
        let consumeTime = trimmedConsumeTime?.isEmpty == false ? trimmedConsumeTime : nil
        guard let text = ymd ?? consumeTime else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let formats: [String]
        if ymd != nil {
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formats = ["yyyy-MM-dd", "yyyyMMdd", "yyyy/MM/dd"]
        } else {
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formats = ["yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ssXXXXX"]
        }
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) {
                return ymd == nil ? date : calendar.startOfDay(for: date)
            }
        }
        return nil
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year,
              let month = components.month,
              let day = components.day
        else { return "" }
        return CostUsageLocalDay.key(year: year, month: month, day: day)
    }
}
