import CodexBarCore
import Foundation

struct CLICardsBriefRow: Sendable, Equatable {
    let providerName: String
    let sourceLabel: String
    let planBadge: String?
    let accountLabel: String?
    let isActive: Bool
    let accountProblem: String?
    let metricLabel: String?
    let usedPercent: Double?
    let resetLabel: String?
    let resetAt: Date?
    var warning: String?
}

private struct CLICardsBriefColumns {
    let provider: Int
    let usage: Int
    let reset: Int
}

enum CLICardsBriefRenderer {
    private static let warningUsedThreshold = 85.0
    private static let tableBorderOverhead = 10
    private static let providerColumnMin = 20
    private static let providerColumnFloor = 8
    private static let providerColumnMax = 34
    private static let usageColumnMin = 22
    private static let usageColumnFloor = 9
    private static let usageColumnWidth = 28
    private static let usageBarMaxWidth = 22
    private static let resetColumnMin = 8
    private static let resetColumnFloor = 5
    private static let resetColumnMax = 10

    static func makeRows(cards: [CLICardModel]) -> [CLICardsBriefRow] {
        cards.map { card in
            let metric = card.usesLastKnownUsage ? nil : card.metrics.first
            let usedPercent = metric.flatMap(\.remainingPercent).map { max(0, min(100, 100 - $0)) }
            let resetLabel = Self.briefResetLabel(metric?.resetText)
            return CLICardsBriefRow(
                providerName: card.title,
                sourceLabel: card.sourceLabel,
                planBadge: card.planBadge,
                accountLabel: card.accountLine,
                isActive: card.isActive,
                accountProblem: card.accountProblem,
                metricLabel: metric?.label,
                usedPercent: usedPercent,
                resetLabel: resetLabel,
                resetAt: metric?.resetAt,
                warning: card.warning)
        }
    }

    static func render(
        rows: [CLICardsBriefRow],
        failures: [CLICardFailure],
        terminalWidth: Int,
        useColor: Bool,
        enhanced: Bool = false,
        now: Date = Date()) -> String
    {
        guard !rows.isEmpty else {
            return CLICardsRenderer.renderFailureFooter(failures: failures, useColor: useColor)
        }

        let style = CLICardStyle(useColor: useColor, enhanced: enhanced)
        var lines = [Self.titleLine(now: now, terminalWidth: terminalWidth, style: style)]
        if let nextReset = self.nextResetSummary(rows: rows, now: now) {
            let summary = self.wrapText("Next reset: \(nextReset)", firstPrefix: "", width: terminalWidth)
            lines.append(contentsOf: summary.map(style.readable))
        }
        lines.append("")
        lines.append(contentsOf: Self.tableLines(rows: rows, terminalWidth: terminalWidth, style: style))

        let warnings = Self.warningLines(rows: rows, terminalWidth: terminalWidth, useColor: useColor)
        if !warnings.isEmpty {
            lines.append("")
            lines.append(contentsOf: warnings)
        }
        if !failures.isEmpty {
            lines.append("")
            lines.append(CLICardsRenderer.renderFailureFooter(failures: failures, useColor: useColor))
        }

        return lines.joined(separator: "\n")
    }

    private static func titleLine(now: Date, terminalWidth: Int, style: CLICardStyle) -> String {
        let title = "codexbar • AI Usage & Limits"
        guard title.count <= terminalWidth else { return CLICardsRenderer.truncatePlain(title, width: terminalWidth) }
        let left = style.title(title)
        let timestamp = Self.timestampString(now: now)
        let gap = terminalWidth - title.count - timestamp.count
        guard gap >= 1 else { return left }
        let right = style == .enhanced ? style.muted(timestamp) : style.subtle(timestamp)
        return left + String(repeating: " ", count: gap) + right
    }

    private static func providerPlainLabel(_ row: CLICardsBriefRow) -> String {
        if let account = row.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty {
            let active = row.isActive ? " [active]" : ""
            return "\(row.providerName)\(active) · \(account) · \(row.sourceLabel)"
        }
        if let plan = row.planBadge, !plan.isEmpty {
            return "\(row.providerName) · \(row.sourceLabel) · \(plan)"
        }
        return "\(row.providerName) · \(row.sourceLabel)"
    }

    private static func tableLines(
        rows: [CLICardsBriefRow],
        terminalWidth: Int,
        style: CLICardStyle) -> [String]
    {
        let columns = Self.tableColumnWidths(rows: rows, terminalWidth: terminalWidth)
        let segments = [columns.provider, columns.usage, columns.reset].map { String(repeating: "─", count: $0 + 2) }
        func border(_ left: String, _ joint: String, _ right: String) -> String {
            style.border(left + segments.joined(separator: joint) + right)
        }

        func header(_ label: String, width: Int, alignRight: Bool = false) -> String {
            let text = style.readable(label)
            return Self.pad(text, width: width, alignRight: alignRight)
        }

        let provider = header("Provider", width: columns.provider)
        let usage = header("Usage", width: columns.usage)
        let reset = header("Reset", width: columns.reset, alignRight: true)
        var lines = [border("┌", "┬", "┐"), "│ \(provider) │ \(usage) │ \(reset) │", border("├", "┼", "┤")]
        for row in rows {
            lines.append(Self.dataRow(row: row, columns: columns, style: style))
        }
        lines.append(border("└", "┴", "┘"))
        return lines
    }

    private static func styledProviderCell(
        row: CLICardsBriefRow,
        width: Int,
        style: CLICardStyle) -> String
    {
        let activeOnly = row.isActive && width < row.providerName.count + " [active]".count
        if activeOnly || row.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            let label = activeOnly ? "[active]" : Self.providerPlainLabel(row)
            return style.readable(Self.fitCell(label, width: width))
        }
        guard style != .plain else { return Self.plainProviderCell(row: row, width: width) }
        let name = style == .enhanced ? style.title(row.providerName) : style.readable(row.providerName)
        var label = name + " " + style.badge(row.sourceLabel)
        let separator = " · "
        let badgeWidth = row.sourceLabel.count + 2
        let planWidth = width - row.providerName.count - 1 - badgeWidth - separator.count
        if let plan = row.planBadge, !plan.isEmpty, planWidth > 0 {
            let text = separator + CLICardsRenderer.truncatePlain(plan, width: planWidth)
            label += style.muted(text)
        }
        return Self.fitCell(label, width: width)
    }

    private static func plainProviderCell(row: CLICardsBriefRow, width: Int) -> String {
        guard
            let plan = row.planBadge,
            !plan.isEmpty
        else {
            return self.fitCell(self.providerPlainLabel(row), width: width)
        }

        let prefix = "\(row.providerName) · \(row.sourceLabel) · "
        let planWidth = max(0, width - prefix.count)
        if planWidth > 0 {
            return Self.pad(prefix + CLICardsRenderer.truncatePlain(plan, width: planWidth), width: width)
        }
        return Self.fitCell("\(row.providerName) · \(row.sourceLabel)", width: width)
    }

    private static func dataRow(
        row: CLICardsBriefRow,
        columns: CLICardsBriefColumns,
        style: CLICardStyle) -> String
    {
        let provider = Self.styledProviderCell(row: row, width: columns.provider, style: style)
        let usage: String
        if let problem = row.accountProblem, !problem.isEmpty {
            usage = style.readable(Self.fitCell(problem, width: columns.usage))
        } else if let used = row.usedPercent {
            let percent = String(format: "%.0f%%", used.rounded())
            let width = min(Self.usageBarMaxWidth, columns.usage - percent.count - 1)
            let bar = style.bar(percent: used, width: width, showUsed: true)
            usage = Self.pad("\(style.usedPercent(percent, used: used)) \(bar)", width: columns.usage)
        } else {
            usage = Self.pad("—", width: columns.usage)
        }
        let reset = Self.fitCell(style.muted(row.resetLabel ?? "—"), width: columns.reset, alignRight: true)
        return "│ \(provider) │ \(usage) │ \(reset) │"
    }

    private static func warningLines(
        rows: [CLICardsBriefRow],
        terminalWidth: Int,
        useColor: Bool) -> [String]
    {
        var warnings = rows.compactMap { row -> String? in
            guard let used = row.usedPercent, used >= Self.warningUsedThreshold else { return nil }
            let label = row.metricLabel ?? "Usage"
            return "\(row.providerName) \(label): \(Int(used.rounded()))% used"
        }
        for row in rows {
            if let warning = row.warning { warnings.append("\(row.providerName): \(warning)") }
        }
        guard !warnings.isEmpty else { return [] }
        let lines = Self.wrapText(
            warnings.joined(separator: "; "),
            firstPrefix: "⚠ Warnings: ",
            width: terminalWidth)
        return useColor ? lines.map { CLIRenderer.ansi("33", $0) } : lines
    }

    private static func wrapText(
        _ text: String,
        firstPrefix: String,
        width: Int) -> [String]
    {
        let continuationPrefix = "  "
        let lineWidth = max(16, width)
        var lines: [String] = []
        var line = firstPrefix
        var hasContent = false
        for word in text.split(separator: " ").map(String.init) {
            let separator = hasContent ? " " : ""
            if line.count + separator.count + word.count <= lineWidth {
                line += separator + word
                hasContent = true
                continue
            }
            if hasContent {
                lines.append(line)
            } else if !line.isEmpty {
                lines.append(CLICardsRenderer.truncatePlain(line, width: lineWidth))
            }
            let available = max(1, lineWidth - continuationPrefix.count)
            line = continuationPrefix + CLICardsRenderer.truncatePlain(word, width: available)
            hasContent = true
        }
        if hasContent {
            lines.append(line)
        }
        return lines
    }

    private static func nextResetSummary(rows: [CLICardsBriefRow], now: Date) -> String? {
        guard let (row, label, _) = rows.lazy.compactMap({ row -> (CLICardsBriefRow, String, Date)? in
            guard let reset = row.resetLabel, !reset.isEmpty, reset != "—" else { return nil }
            let sortDate = row.resetAt ?? Self.resetSortDate(reset, now: now)
            guard let sortDate else { return nil }
            return (row, reset, sortDate)
        }).min(by: { $0.2 < $1.2 })
        else { return nil }
        let separator = Self.resetDurationMinutes(label) == nil ? " · " : " in "
        return "\(row.providerName)\(separator)\(label)"
    }

    private static func resetSortDate(_ label: String, now: Date) -> Date? {
        guard let minutes = resetDurationMinutes(label) else { return nil }
        return now.addingTimeInterval(TimeInterval(minutes * 60))
    }

    private static func resetDurationMinutes(_ label: String) -> Int? {
        var minutes = 0
        var matched = false
        for (unit, multiplier) in [("d", 1440), ("h", 60), ("m", 1)] {
            if let match = label.range(of: #"(\d+)\#(unit)"#, options: .regularExpression) {
                matched = true
                minutes += (Int(label[match].dropLast()) ?? 0) * multiplier
            }
        }
        return matched ? minutes : nil
    }

    private static func tableColumnWidths(
        rows: [CLICardsBriefRow],
        terminalWidth: Int) -> CLICardsBriefColumns
    {
        let providerContent = rows.lazy.map { Self.providerPlainLabel($0).count }.max() ?? Self.providerColumnMin
        let resetContent = rows.lazy.compactMap(\.resetLabel).map(\.count).max() ?? 6

        var providerWidth = min(Self.providerColumnMax, max(Self.providerColumnMin, providerContent))
        var usageWidth = Self.usageColumnWidth
        var resetWidth = min(Self.resetColumnMax, max(Self.resetColumnMin, resetContent))

        // Shrink to comfortable minima first, then sacrifice provider width before the usage bar.
        var overflow = providerWidth + usageWidth + resetWidth + Self.tableBorderOverhead - max(0, terminalWidth)
        func shrink(_ width: inout Int, to minimum: Int) {
            let reduction = min(max(0, overflow), width - minimum)
            width -= reduction
            overflow -= reduction
        }
        shrink(&usageWidth, to: Self.usageColumnMin)
        shrink(&providerWidth, to: Self.providerColumnMin)
        shrink(&resetWidth, to: Self.resetColumnMin)
        shrink(&providerWidth, to: Self.providerColumnFloor)
        shrink(&usageWidth, to: Self.usageColumnFloor)
        shrink(&resetWidth, to: Self.resetColumnFloor)
        return CLICardsBriefColumns(provider: providerWidth, usage: usageWidth, reset: resetWidth)
    }

    private static func briefResetLabel(_ resetText: String?) -> String? {
        guard var text = resetText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if text.hasPrefix("⏳ ") {
            text = String(text.dropFirst(2))
        }
        if text.hasPrefix("Resets in ") {
            text = String(text.dropFirst("Resets in ".count))
        } else if text.hasPrefix("Resets ") {
            text = String(text.dropFirst("Resets ".count))
        }
        return text.isEmpty ? nil : text
    }

    private static func timestampString(now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: now)
    }

    private static func pad(_ text: String, width: Int, alignRight: Bool = false) -> String {
        let visible = TextParsing.stripANSICodes(text).count
        guard visible < width else { return text }
        let padding = String(repeating: " ", count: width - visible)
        return alignRight ? padding + text : text + padding
    }

    private static func fitCell(_ text: String, width: Int, alignRight: Bool = false) -> String {
        let plain = TextParsing.stripANSICodes(text)
        let fitted = plain.count > width ? CLICardsRenderer.truncatePlain(plain, width: width) : text
        return Self.pad(fitted, width: width, alignRight: alignRight)
    }
}
