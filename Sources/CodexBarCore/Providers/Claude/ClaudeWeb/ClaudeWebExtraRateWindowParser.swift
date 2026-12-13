import CoreFoundation
import Foundation

enum ClaudeWebExtraRateWindowParser {
    static let routineKeys = [
        "seven_day_routines",
        "seven_day_claude_routines",
        "claude_routines",
        "routines",
        "routine",
        "seven_day_cowork",
        "cowork",
    ]

    static func parse(from json: [String: Any]) -> (windows: [NamedRateWindow], routineKey: String?) {
        // Scoped limits stay ahead of Daily Routines. Web uses the first object even if its utilization is missing.
        var windows = ClaudeScopedWeeklyLimitMapper.extraRateWindows(from: self.scopedWeeklyLimits(from: json))
        for key in self.routineKeys {
            guard let window = json[key] as? [String: Any] else { continue }
            guard let percent = self.percentValue(from: window["utilization"]) else { break }
            windows.append(NamedRateWindow(
                id: "claude-routines",
                title: "Daily Routines",
                window: RateWindow(
                    usedPercent: percent,
                    windowMinutes: 7 * 24 * 60,
                    resetsAt: ISO8601DateParser.parse(window["resets_at"] as? String),
                    resetDescription: nil)))
            return (windows, key)
        }
        return (windows, nil)
    }

    /// Entry-by-entry parse of the `limits` array, shared with the OAuth path: a field of an
    /// unexpected type reads as missing instead of discarding the entry or its siblings.
    static func scopedWeeklyLimits(from json: [String: Any]) -> [ClaudeScopedWeeklyLimitMapper.Limit] {
        guard let limits = json["limits"] as? [Any] else { return [] }
        return limits.compactMap { $0 as? [String: Any] }.map { entry in
            let scope = entry["scope"] as? [String: Any]
            let model = scope?["model"] as? [String: Any]
            return ClaudeScopedWeeklyLimitMapper.Limit(
                kind: entry["kind"] as? String,
                group: entry["group"] as? String,
                percent: Self.percentValue(from: entry["percent"]),
                resetsAt: ISO8601DateParser.parse(entry["resets_at"] as? String),
                modelID: model?["id"] as? String,
                modelName: model?["display_name"] as? String)
        }
    }

    private static func percentValue(from value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return number.doubleValue
    }
}
