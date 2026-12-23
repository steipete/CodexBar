struct MiniMaxModelRemains: Decodable {
    let modelName: String?
    let interval: Window
    let weekly: Window

    struct Window {
        let total: Int?
        // Both current_*_usage_count fields report remaining quota.
        let remaining: Int?
        let remainingPercent: Double?
        let status: Int?
        let start: Int?
        let end: Int?
        let remainsTime: Int?
        let boostPermille: Int?
        let isWebPercentSchema: Bool
        let windowTypeOverride: String?
    }

    private enum CodingKeys: String, CodingKey {
        case modelName = "model_name"
        case currentIntervalTotalCount = "current_interval_total_count"
        case currentIntervalUsageCount = "current_interval_usage_count"
        case startTime = "start_time"
        case endTime = "end_time"
        case remainsTime = "remains_time"
        case intervalBoostPermille = "interval_boost_permill"
        case intervalBoostPermilleAlt = "interval_boost_permille"
        case currentIntervalRemainingPercent = "current_interval_remaining_percent"
        case currentIntervalUsedPercent = "current_interval_used_percent"
        case currentIntervalTotalPercent = "current_interval_total_percent"
        case currentIntervalStatus = "current_interval_status"
        case currentWeeklyTotalCount = "current_weekly_total_count"
        case currentWeeklyUsageCount = "current_weekly_usage_count"
        case weeklyStartTime = "weekly_start_time"
        case weeklyEndTime = "weekly_end_time"
        case weeklyRemainsTime = "weekly_remains_time"
        case weeklyBoostPermille = "weekly_boost_permill"
        case weeklyBoostPermilleAlt = "weekly_boost_permille"
        case currentWeeklyRemainingPercent = "current_weekly_remaining_percent"
        case currentWeeklyUsedPercent = "current_weekly_used_percent"
        case currentWeeklyTotalPercent = "current_weekly_total_percent"
        case currentWeeklyStatus = "current_weekly_status"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
        self.interval = Self.window(container, weekly: false)
        self.weekly = Self.window(container, weekly: true)
    }

    private static func window(_ container: KeyedDecodingContainer<CodingKeys>, weekly: Bool) -> Window {
        func integer(_ key: CodingKeys) -> Int? {
            MiniMaxDecoding.decodeInt(container, forKey: key)
        }
        let start = integer(weekly ? .weeklyStartTime : .startTime)
        let used = self.percentValue(container, key: weekly ? .currentWeeklyUsedPercent : .currentIntervalUsedPercent)
        let limit = self.percentValue(
            container,
            key: weekly ? .currentWeeklyTotalPercent : .currentIntervalTotalPercent)
        let remainingPercent = MiniMaxDecoding.decodeDouble(
            container, forKey: weekly ? .currentWeeklyRemainingPercent : .currentIntervalRemainingPercent)
            ?? self.remainingPercent(used: used, total: limit ?? 100)
        let boost = integer(weekly ? .weeklyBoostPermille : .intervalBoostPermille)
            ?? integer(weekly ? .weeklyBoostPermilleAlt : .intervalBoostPermilleAlt)
            ?? limit.flatMap { $0 > 0 ? Int(exactly: ($0 * 10).rounded()) : nil }
        return Window(
            total: integer(weekly ? .currentWeeklyTotalCount : .currentIntervalTotalCount),
            remaining: integer(weekly ? .currentWeeklyUsageCount : .currentIntervalUsageCount),
            remainingPercent: remainingPercent,
            status: integer(weekly ? .currentWeeklyStatus : .currentIntervalStatus),
            start: start,
            end: integer(weekly ? .weeklyEndTime : .endTime),
            remainsTime: integer(weekly ? .weeklyRemainsTime : .remainsTime),
            boostPermille: boost,
            isWebPercentSchema: used != nil,
            windowTypeOverride: weekly ? "Weekly" : (used != nil && start == nil ? "5 hours" : nil))
    }

    private static func percentValue(_ container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Double? {
        if let value = MiniMaxDecoding.decodeDouble(container, forKey: key), value.isFinite { return value }
        guard let text = try? container.decode(String.self, forKey: key), text.hasSuffix("%"),
              let value = Double(text.dropLast()), value.isFinite else { return nil }
        return value
    }

    private static func remainingPercent(used: Double?, total: Double) -> Double? {
        guard let used, used >= 0, total >= 0 else { return nil }
        let limit = total == 0 ? 100 : total
        return max(0, min(100, 100 - used / limit * 100))
    }
}
