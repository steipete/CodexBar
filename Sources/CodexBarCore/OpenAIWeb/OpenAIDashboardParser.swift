import Foundation

public enum OpenAIDashboardParser {
    public static func parseCodeReviewRemainingPercent(bodyText: String) -> Double? {
        let cleaned = bodyText.replacingOccurrences(of: "\r", with: "\n")
        for regex in self.codeReviewRegexes {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            guard let match = regex.firstMatch(in: cleaned, options: [], range: range),
                  match.numberOfRanges >= 2,
                  let r = Range(match.range(at: 1), in: cleaned)
            else { continue }
            if let val = Double(cleaned[r]) { return min(100, max(0, val)) }
        }
        return nil
    }

    public static func parseCreditsRemaining(bodyText: String) -> Double? {
        let cleaned = bodyText.replacingOccurrences(of: "\r", with: "\n")
        let patterns = [
            #"credits\s*remaining[^0-9]*([0-9][0-9.,]*)"#,
            #"remaining\s*credits[^0-9]*([0-9][0-9.,]*)"#,
            #"credit\s*balance[^0-9]*([0-9][0-9.,]*)"#,
        ]
        for pattern in patterns {
            if let val = TextParsing.firstNumber(pattern: pattern, text: cleaned) { return val }
        }
        return nil
    }

    public static func parseRateLimits(
        bodyText: String,
        now: Date = .init()) -> (primary: RateWindow?, secondary: RateWindow?)
    {
        self.parseRateLimits(lines: self.limitLines(bodyText), now: now)
    }

    static func limitLines(_ bodyText: String) -> [String] {
        bodyText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func parseRateLimits(
        lines: [String], now: Date = .init()) -> (primary: RateWindow?, secondary: RateWindow?)
    {
        let primary = self.parseRateWindow(
            lines: lines,
            match: self.isFiveHourLimitLine,
            windowMinutes: 5 * 60,
            now: now)
        let secondary = self.parseRateWindow(
            lines: lines,
            match: self.isWeeklyLimitLine,
            windowMinutes: 7 * 24 * 60,
            now: now)
        return (primary, secondary)
    }

    public static func parseCodeReviewLimit(bodyText: String, now: Date = .init()) -> RateWindow? {
        self.parseCodeReviewLimit(lines: self.limitLines(bodyText), now: now)
    }

    static func parseCodeReviewLimit(lines: [String], now: Date = .init()) -> RateWindow? {
        self.parseRateWindow(
            lines: lines,
            match: self.isCodeReviewLimitLine,
            windowMinutes: nil,
            now: now)
    }

    public static func parseCreditEvents(rows: [[String]]) -> [CreditEvent] {
        guard !rows.isEmpty else { return [] }
        let formatter = self.creditDateFormatter()

        return rows.compactMap { row in
            guard row.count >= 3 else { return nil }
            let dateString = row[0]
            let service = row[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let amountString = row[2]
            guard let date = formatter.date(from: dateString) else { return nil }
            let creditsUsed = Self.parseCreditsUsed(amountString)
            return CreditEvent(date: date, service: service, creditsUsed: creditsUsed)
        }
        .sorted { $0.date > $1.date }
    }

    private static func parseCreditsUsed(_ text: String) -> Double {
        guard let raw = self.firstNumberToken(in: text) else { return 0 }
        let token = raw
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: " ", with: "")
        let hasComma = token.contains(",")
        let hasDot = token.contains(".")
        if hasComma, hasDot {
            return TextParsing.firstNumber(pattern: #"([0-9][0-9.,\s\p{Zs}]*)"#, text: token) ?? 0
        }
        if hasComma {
            if !self.usesLocalizedDecimalCommaCreditLabel(text),
               token.range(of: #"^\d{1,3}(,\d{3})+$"#, options: .regularExpression) != nil
            {
                return Double(token.replacingOccurrences(of: ",", with: "")) ?? 0
            }
            return Double(token.replacingOccurrences(of: ",", with: ".")) ?? 0
        }
        return Double(token) ?? 0
    }

    private static func usesLocalizedDecimalCommaCreditLabel(_ text: String) -> Bool {
        text
            .lowercased()
            .contains("crédit")
    }

    private static let creditNumber = try? NSRegularExpression(pattern: #"([0-9][0-9.,\s\p{Zs}]*)"#)

    private static func firstNumberToken(in text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = self.creditNumber?.firstMatch(in: text, range: range),
              let token = Range(match.range, in: text) else { return nil }
        return String(text[token])
    }

    // MARK: - Private

    private static let codeReviewRegexes: [NSRegularExpression] = {
        let patterns = [
            #"Code\s*review[^0-9%]*([0-9]{1,3})%\s*remaining"#,
            #"Core\s*review[^0-9%]*([0-9]{1,3})%\s*remaining"#,
        ]
        return patterns.compactMap { pattern in
            try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }()

    private static let creditDateFormatterKey = "OpenAIDashboardParser.creditDateFormatter"

    private static func creditDateFormatter() -> DateFormatter {
        let threadDict = Thread.current.threadDictionary
        if let cached = threadDict[self.creditDateFormatterKey] as? DateFormatter {
            return cached
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d, yyyy"
        threadDict[self.creditDateFormatterKey] = formatter
        return formatter
    }

    private static func parseRateWindow(
        lines: [String],
        match: (String) -> Bool,
        windowMinutes: Int?,
        now: Date) -> RateWindow?
    {
        for idx in lines.indices where match(lines[idx]) {
            let windowLines = lines[idx...].prefix(6)
            guard let usedPercent = windowLines.lazy.compactMap(self.usedPercent).first else { continue }
            let resetLine = windowLines.first { $0.localizedCaseInsensitiveContains("reset") }
            return RateWindow(
                usedPercent: usedPercent,
                windowMinutes: windowMinutes,
                resetsAt: resetLine.flatMap { self.parseResetDate(from: $0, now: now) },
                resetDescription: resetLine)
        }
        return nil
    }

    private static func usedPercent(_ line: String) -> Double? {
        guard let percent = TextParsing.firstNumber(pattern: #"([0-9]{1,3})\s*%"#, text: line) else { return nil }
        let lower = line.lowercased()
        let isUsed = lower.contains("used") || lower.contains("spent") || lower.contains("consumed")
        return max(0, min(100, isUsed ? percent : 100 - percent))
    }

    private static func isFiveHourLimitLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("5h") || lower.contains("5-hour") || lower.contains("5 hour")
            || lower.range(of: #"\b5\s*h\b"#, options: .regularExpression) != nil
    }

    private static func isWeeklyLimitLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("weekly") || lower.contains("7-day") || lower.contains("7 day")
            || lower.contains("7d") || lower.range(of: #"\b7\s*d\b"#, options: .regularExpression) != nil
    }

    private static func isCodeReviewLimitLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return (lower.contains("code review") || lower.contains("core review")) && !lower.contains("github code review")
    }

    private static func parseResetDate(from line: String, now: Date) -> Date? {
        var raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
        raw = raw.replacingOccurrences(of: #"(?i)^resets?:?\s*"#, with: "", options: .regularExpression)
        raw = raw.replacingOccurrences(of: " at ", with: " ", options: .caseInsensitive)
        raw = raw.replacingOccurrences(of: " on ", with: " ", options: .caseInsensitive)
        raw = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let calendar = Calendar(identifier: .gregorian)
        let monthDayFormatter = DateFormatter()
        monthDayFormatter.locale = Locale(identifier: "en_US_POSIX")
        monthDayFormatter.timeZone = TimeZone.current
        monthDayFormatter.dateFormat = "MMM d"

        var candidate = raw
        let lower = candidate.lowercased()
        var usedRelativeDay = false

        if lower.contains("today") {
            usedRelativeDay = true
            let dateText = monthDayFormatter.string(from: now)
            candidate = candidate.replacingOccurrences(of: "today", with: dateText, options: .caseInsensitive)
        } else if lower.contains("tomorrow") {
            usedRelativeDay = true
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) {
                let dateText = monthDayFormatter.string(from: tomorrow)
                candidate = candidate.replacingOccurrences(of: "tomorrow", with: dateText, options: .caseInsensitive)
            }
        }

        if let weekdayMatch = self.weekdayMatch(in: candidate) {
            usedRelativeDay = true
            let target = self.nextWeekdayDate(weekday: weekdayMatch.weekday, now: now, calendar: calendar)
            let dateText = monthDayFormatter.string(from: target)
            candidate = candidate.replacingOccurrences(
                of: weekdayMatch.matched,
                with: dateText,
                options: .caseInsensitive)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.defaultDate = now

        let formats = [
            "MMM d h:mma",
            "MMM d, h:mma",
            "MMM d h:mm a",
            "MMM d, h:mm a",
            "MMM d HH:mm",
            "MMM d, HH:mm",
            "MMM d",
            "M/d h:mma",
            "M/d h:mm a",
            "M/d/yyyy h:mm a",
            "M/d/yy h:mm a",
            "M/d",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd h:mm a",
            "yyyy-MM-dd",
        ]

        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: candidate) {
                if usedRelativeDay, date < now {
                    if lower.contains("today"),
                       let bumped = calendar.date(byAdding: .day, value: 1, to: date)
                    {
                        return bumped
                    }
                    if let bumped = calendar.date(byAdding: .day, value: 7, to: date) {
                        return bumped
                    }
                }
                return date
            }
        }
        return nil
    }

    private struct WeekdayMatch {
        let matched: String
        let weekday: Int
    }

    /// Long prefixes allow the optional suffix to match Wednesday and Saturday.
    private static let weekdayRegex = try? NSRegularExpression(
        pattern: #"\b(mon|tue|tues|wed|wednes|thu|thur|thurs|fri|sat|satur|sun)(day)?\b"#,
        options: [.caseInsensitive])

    private static func weekdayMatch(in text: String) -> WeekdayMatch? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = self.weekdayRegex?.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 0), in: text)
        else { return nil }
        let matched = String(text[r])
        let lower = matched.lowercased()
        let weekday = switch lower.prefix(3) {
        case "mon": 2
        case "tue": 3
        case "wed": 4
        case "thu": 5
        case "fri": 6
        case "sat": 7
        default: 1
        }
        return WeekdayMatch(matched: matched, weekday: weekday)
    }

    private static func nextWeekdayDate(weekday: Int, now: Date, calendar: Calendar) -> Date {
        let currentWeekday = calendar.component(.weekday, from: now)
        var delta = weekday - currentWeekday
        if delta < 0 { delta += 7 }
        guard let next = calendar.date(byAdding: .day, value: delta, to: calendar.startOfDay(for: now)) else {
            return now
        }
        return next
    }
}
