import Foundation

/// Shared OpenCode web protocol parsing. Callers retain their own quota encodings and required lanes.
enum OpenCodeWebParsing {
    static let percentKeys = [
        "usagePercent",
        "usedPercent",
        "percentUsed",
        "percent",
        "usage_percent",
        "used_percent",
        "utilization",
        "utilizationPercent",
        "utilization_percent",
        "usage",
    ]
    static let resetInKeys = [
        "resetInSec",
        "resetInSeconds",
        "resetSeconds",
        "reset_sec",
        "reset_in_sec",
        "resetsInSec",
        "resetsInSeconds",
        "resetIn",
        "resetSec",
    ]
    static let renewAtKeys = [
        "renewAt",
        "renew_at",
    ]
    static let resetAtKeys = [
        "resetAt",
        "resetsAt",
        "reset_at",
        "resets_at",
        "nextReset",
        "next_reset",
    ] + renewAtKeys

    private static func number(from value: Any?) -> Double? {
        switch value {
        case let number as Double:
            number
        case let number as NSNumber:
            number.doubleValue
        case let string as String:
            Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            nil
        }
    }

    static func doubleValue(from value: Any?) -> Double? {
        guard let number = self.number(from: value), number.isFinite else { return nil }
        return number
    }

    static func intValue(from value: Any?) -> Int? {
        switch value {
        case let number as Int:
            number
        case let number as NSNumber:
            number.intValue
        case let string as String:
            Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            nil
        }
    }

    static func looksSignedOut(text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("login") ||
            lower.contains("sign in") ||
            lower.contains("auth/authorize") ||
            lower.contains("not associated with an account") ||
            lower.contains("actor of type \"public\"")
    }

    static func extractServerErrorMessage(from text: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
            if let match = text.range(of: #"(?i)<title>([^<]+)</title>"#, options: .regularExpression) {
                return String(text[match].dropFirst(7).dropLast(8)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return nil
        }

        guard let dict = object as? [String: Any] else { return nil }
        for key in ["message", "error", "detail"] {
            if let message = dict[key] as? String, !message.isEmpty { return message }
        }
        return nil
    }

    static func doubleValue(from dict: [String: Any], keys: [String]) -> Double? {
        keys.lazy.compactMap { self.doubleValue(from: dict[$0]) }.first
    }

    static func intValue(from dict: [String: Any], keys: [String]) -> Int? {
        keys.lazy.compactMap { self.intValue(from: dict[$0]) }.first
    }

    static func dateValue(from value: Any?) -> Date? {
        if let number = self.number(from: value) {
            guard number.isFinite, number > 1_000_000_000 else { return nil }
            return Date(timeIntervalSince1970: number > 1_000_000_000_000 ? number / 1000 : number)
        }
        guard let string = value as? String else { return nil }
        return ISO8601DateParser.parse(string)
    }

    static func normalizeWorkspaceID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("wrk_"), trimmed.count > 4 {
            return trimmed
        }
        if let parts = URL(string: trimmed)?.pathComponents,
           let index = parts.firstIndex(of: "workspace"), parts.count > index + 1
        {
            let candidate = parts[index + 1]
            if candidate.hasPrefix("wrk_"), candidate.count > 4 { return candidate }
        }
        if let match = trimmed.range(of: #"wrk_[A-Za-z0-9]+"#, options: .regularExpression) {
            return String(trimmed[match])
        }
        return nil
    }

    static func parseWorkspaceIDs(text: String) -> [String] {
        let pattern = #"id\s*:\s*\"(wrk_[^\"]+)\""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let nsrange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: nsrange).compactMap { match in
            guard let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }

    static func parseWorkspaceIDsFromJSON(text: String) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return [] }
        var results: [String] = []
        func collect(_ value: Any) {
            if let dict = value as? [String: Any] {
                dict.values.forEach(collect)
            } else if let array = value as? [Any] {
                array.forEach(collect)
            } else if let id = value as? String, id.hasPrefix("wrk_"), !results.contains(id) {
                results.append(id)
            }
        }
        collect(object)
        return results
    }

    static func extractDouble(pattern: String, text: String) -> Double? {
        TextParsing.firstCapture(pattern: pattern, text: text).flatMap(Double.init)
    }

    static func extractInt(pattern: String, text: String) -> Int? {
        TextParsing.firstCapture(pattern: pattern, text: text).flatMap(Int.init)
    }

    static func value(from dict: [String: Any], keys: [String]) -> Any? {
        keys.lazy.compactMap { dict[$0] }.first
    }

    static func resetInterval(from resetAt: Date, now: Date) -> Int? {
        let interval = resetAt.timeIntervalSince(now)
        guard interval.isFinite else { return nil }
        if interval <= 0 { return 0 }
        guard interval < Double(Int.max) else { return nil }
        return Int(interval)
    }
}
