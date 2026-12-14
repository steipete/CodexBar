import Foundation

enum OllamaUsageParser {
    // Current settings use monthly credits; retain legacy usage labels for older pages.
    private static let monthlyUsageLabels = ["Monthly usage", "Free usage"]
    private static let legacyPrimaryUsageLabels = ["Session usage", "Hourly usage"]
    private static let usageLabels = monthlyUsageLabels + legacyPrimaryUsageLabels + ["Weekly usage"]

    static let missingUsageMessage = "Missing Ollama usage data."

    enum ParseFailure: Error, Equatable {
        case notLoggedIn
        case missingUsageData

        var usageError: OllamaUsageError {
            switch self {
            case .notLoggedIn: .notLoggedIn
            case .missingUsageData: .parseFailed(OllamaUsageParser.missingUsageMessage)
            }
        }
    }

    static func parse(html: String, now: Date = Date()) throws -> OllamaUsageSnapshot {
        try self.parseClassified(html: html, now: now).mapError(\.usageError).get()
    }

    static func parseClassified(html: String, now: Date = Date()) -> Result<OllamaUsageSnapshot, ParseFailure> {
        let details = self.parseCreditDetails(html)
        let monthly = self.parseUsageBlock(labels: self.monthlyUsageLabels, html: html)
        let session = self.parseUsageBlock(labels: Self.legacyPrimaryUsageLabels, html: html)
        let weekly = self.parseUsageBlock(labels: ["Weekly usage"], html: html)

        if monthly == nil, session == nil, weekly == nil, details.isEmpty {
            return .failure(self.looksSignedOut(html) ? .notLoggedIn : .missingUsageData)
        }

        return .success(OllamaUsageSnapshot(
            planName: self.parsePlanName(html),
            accountEmail: self.parseAccountEmail(html),
            monthlyUsedPercent: monthly?.usedPercent,
            monthlyResetsAt: monthly?.resetsAt,
            sessionUsedPercent: session?.usedPercent,
            weeklyUsedPercent: weekly?.usedPercent,
            sessionResetsAt: session?.resetsAt,
            weeklyResetsAt: weekly?.resetsAt,
            sessionWindowMinutes: session?.windowMinutes,
            details: details,
            updatedAt: now))
    }

    private struct UsageBlock {
        let usedPercent: Double
        let resetsAt: Date?
        let windowMinutes: Int?
    }

    private static func parsePlanName(_ html: String) -> String? {
        // The new heading is "Included usage <plan>"; its closing tag renders as
        // "</span\n>", so the pattern intentionally omits the final ">".
        let patterns = [
            #"Included usage\s*</span>\s*<span[^>]*>([^<]+)</span"#,
            #"Cloud Usage\s*</span>\s*<span[^>]*>([^<]+)</span>"#,
            #"<h[1-6][^>]*>\s*Usage credits\s*<span[^>]*>\s*([^<]+)</span"#,
        ]
        for pattern in patterns {
            guard let raw = TextParsing.firstCapture(pattern: pattern, text: html, options: [.dotMatchesLineSeparators])
            else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    /// Wallet fields use complete elements, so missing values cannot borrow adjacent spending or prose.
    private static func parseCreditDetails(_ html: String) -> [ProviderDetailSection] {
        let page = html.replacingOccurrences(
            of: #"(?is)<(script|style)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let heading = #"<h[1-6][^>]*>\s*Usage credits(?:\s*<span[^>]*>[^<]*</span\s*>)?\s*</h[1-6]\s*>"#
        guard let wallet = TextParsing.firstCapture(
            pattern: heading + #"(.*?)(?=</section\s*>|<h[1-6]\b|$)"#,
            text: page,
            options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let amount = #"(\$(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?)"#
        let fields = [
            ("Credit balance", #"^\s*(?:<div[^>]*>\s*)*<span[^>]*>\s*\#(amount)\s*</span\s*>"#),
            (
                "Monthly credits used",
                #"<span[^>]*>\s*Monthly credits used\s*</span\s*>\s*<span[^>]*>\s*\#(amount)\s*</span\s*>"#),
            ("Next refill", #"<p[^>]*>\s*Refills\s+(to\s+\#(amount)\s+in\s+[^<]{1,160}?)\s*</p\s*>"#),
        ]
        let rows = fields.compactMap { label, pattern in
            TextParsing.firstCapture(pattern: pattern, text: wallet, options: [.caseInsensitive])
                .map { ProviderDetailSection.makeRow(label: label, value: $0) }
        }
        guard rows.contains(where: { $0.label != "Next refill" }) else { return [] }
        return [ProviderDetailSection.makeSection(title: "Credits", rows: rows)]
    }

    private static func parseAccountEmail(_ html: String) -> String? {
        let pattern = #"id=\"header-email\"[^>]*>([^<]+)<"#
        guard let raw = TextParsing.firstCapture(pattern: pattern, text: html, options: [.dotMatchesLineSeparators])
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("@") else { return nil }
        return trimmed
    }

    private static func parseUsageBlock(labels: [String], html: String) -> UsageBlock? {
        for label in labels {
            guard let range = html.range(of: #">\s*\#(label)\s*<"#, options: .regularExpression) else { continue }
            let window = self.usageBlockWindow(after: label, in: String(html[range.upperBound...]))
            guard let usedPercent = self.parsePercent(in: window) else { continue }
            return UsageBlock(
                usedPercent: usedPercent,
                resetsAt: self.parseISODate(in: window),
                windowMinutes: label == "Session usage" ? 5 * 60 : nil)
        }
        return nil
    }

    private static func usageBlockWindow(after label: String, in tail: String) -> String {
        let maxLength = 4000
        let boundary = self.usageLabels
            .filter { $0 != label }
            .compactMap { tail.range(of: #">\s*\#($0)\s*<"#, options: .regularExpression)?.lowerBound }
            .min()
        return String(tail[..<(boundary ?? tail.endIndex)].prefix(maxLength))
    }

    private static func parsePercent(in text: String) -> Double? {
        let usedPattern = #"([0-9]+(?:\.[0-9]+)?)\s*%\s*used"#
        if let raw = TextParsing.firstCapture(pattern: usedPattern, text: text, options: [.caseInsensitive]) {
            return Double(raw)
        }
        if let dollarPercent = self.parseDollarUsedPercent(in: text) {
            return dollarPercent
        }
        let widthPattern = #"width:\s*([0-9]+(?:\.[0-9]+)?)%"#
        return TextParsing.firstCapture(pattern: widthPattern, text: text, options: [.caseInsensitive])
            .flatMap(Double.init)
    }

    /// Convert included dollar credits to quota utilization, not a spend estimate.
    private static func parseDollarUsedPercent(in text: String) -> Double? {
        let amount = #"((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?)"#
        let pattern = #"\$\#(amount)\s+of\s+\$\#(amount)\s+used"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 2,
              let usedRange = Range(match.range(at: 1), in: text),
              let limitRange = Range(match.range(at: 2), in: text)
        else { return nil }
        guard let used = Double(text[usedRange].replacingOccurrences(of: ",", with: "")),
              let limit = Double(text[limitRange].replacingOccurrences(of: ",", with: "")),
              used.isFinite, limit.isFinite, limit > 0
        else { return nil }
        let percent = used / limit * 100
        return percent.isFinite ? percent : nil
    }

    private static func parseISODate(in text: String) -> Date? {
        let pattern = #"data-time=\"([^\"]+)\""#
        guard let raw = TextParsing.firstCapture(pattern: pattern, text: text) else { return nil }
        return ISO8601DateParser.parse(raw)
    }

    private static func looksSignedOut(_ html: String) -> Bool {
        let lower = html.lowercased()
        guard lower.contains("<form") else { return false }
        func hasAttribute(_ name: String, _ value: String) -> Bool {
            lower.contains("\(name)=\"\(value)\"") || lower.contains("\(name)='\(value)'")
        }
        if lower.contains("/auth/signin")
            || hasAttribute("action", "/login") || hasAttribute("href", "/login")
            || hasAttribute("action", "/signin") || hasAttribute("href", "/signin")
        {
            return true
        }
        let email = hasAttribute("type", "email") || hasAttribute("name", "email")
        let password = hasAttribute("type", "password") || hasAttribute("name", "password")
        let heading = lower.contains("sign in to ollama") || lower.contains("log in to ollama")
        return (email && password) || (heading && (email || password))
    }
}
