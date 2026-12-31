import CodexBarCore
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

struct CLICardMetric: Sendable, Equatable {
    let label: String
    let remainingPercent: Double?
    let resetText: String?
    var resetAt: Date?
    var detailText: String?

    var valueText: String {
        guard let remainingPercent else { return "Unavailable" }
        return UsageFormatter.usageLine(remaining: remainingPercent, used: 100 - remainingPercent, showUsed: false)
    }
}

struct CLICardModel: Sendable, Equatable {
    let provider: UsageProvider
    let title: String
    let sourceLabel: String
    var planBadge: String?
    var accountLine: String?
    var isActive = false
    var usesLastKnownUsage = false
    var accountProblem: String?
    var warning: String?
    let infoLines: [String]
    let metrics: [CLICardMetric]
    let extraLines: [String]
    var historySummary: String?
    let statusLine: String?
}

struct CLICardFailure: Sendable, Equatable {
    let provider: UsageProvider
    let accountLabel: String?
    let message: String
}

enum CLICardLayout {
    case grid
    case brief
}

struct CLICardBuildInput: Sendable {
    let provider: UsageProvider
    let snapshot: UsageSnapshot
    let credits: CreditsSnapshot?
    let source: String
    let status: ProviderStatusPayload?
    let notes: [String]
    var diagnostic: String?
    let useColor: Bool
    let resetStyle: ResetTimeDisplayStyle
    let weeklyWorkDays: Int?
    let now: Date
}

struct CLICardsRenderer {
    private let innerWidth: Int
    private let style: CLICardStyle

    private init(width: Int, useColor: Bool, enhanced: Bool) {
        self.innerWidth = max(12, width - 4)
        self.style = CLICardStyle(useColor: useColor, enhanced: enhanced)
    }

    static let minCardWidth = 38
    static let compactCardWidth = 42
    static let cardGap = 2

    static func terminalColumnCount() -> Int {
        if let value = terminalColumnCountFromTTY() {
            return value
        }
        if let columns = ProcessInfo.processInfo.environment["COLUMNS"],
           let value = Int(columns.trimmingCharacters(in: .whitespacesAndNewlines)),
           value > 0
        {
            return value
        }
        return 80
    }

    private static func terminalColumnCountFromTTY() -> Int? {
        guard isatty(STDOUT_FILENO) == 1 else { return nil }
        var windowSize = winsize(ws_row: 0, ws_col: 0, ws_xpixel: 0, ws_ypixel: 0)
        guard ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &windowSize) == 0 else { return nil }
        let columns = Int(windowSize.ws_col)
        return columns > 0 ? columns : nil
    }

    static func columnCount(terminalWidth: Int) -> Int {
        let usable = max(Self.minCardWidth, terminalWidth)
        return (usable + Self.cardGap) / (Self.minCardWidth + Self.cardGap)
    }

    static func cardWidth(terminalWidth: Int, columns: Int) -> Int {
        let totalGaps = (columns - 1) * Self.cardGap
        let availableWidth = max(1, (terminalWidth - totalGaps) / columns)
        return min(Self.compactCardWidth, availableWidth)
    }

    /// Cards share one width. Long lines get the space that the grid would leave free.
    private static func cardWidth(_ cards: [CLICardModel], terminalWidth: Int, columns: Int) -> Int {
        let used = max(1, min(columns, cards.count))
        let available = (terminalWidth - (used - 1) * Self.cardGap) / used
        return max(
            Self.cardWidth(terminalWidth: terminalWidth, columns: columns),
            min(available, cards.map(Self.detailWidth).max() ?? 0))
    }

    private static func detailWidth(_ card: CLICardModel) -> Int {
        var longest = (card.infoLines + card.extraLines).map(Self.visibleLength).max() ?? 0
        for metric in card.metrics {
            longest = max(
                longest,
                Self.visibleLength(metric.label) + 1 + metric.valueText.count,
                Self.visibleLength(metric.resetText ?? ""),
                Self.visibleLength(metric.detailText ?? ""))
        }
        return longest + 4
    }

    static func makeCard(_ input: CLICardBuildInput, layout: CLICardLayout = .grid) -> CLICardModel {
        let provider = input.provider
        let snapshot = input.snapshot
        let displayName = ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName
        let context = RenderContext(
            header: displayName,
            status: input.status,
            useColor: input.useColor,
            resetStyle: input.resetStyle,
            weeklyWorkDays: input.weeklyWorkDays,
            notes: input.notes)
        let brief = layout == .brief
        // Provider-specific by design: OpenCode Go's rejected-key diagnostic includes recovery guidance.
        // Keep key recovery instructions visible in brief cards and wrap them on narrow terminals.
        let warning = provider == .opencodego ? input.diagnostic : nil
        let metrics = CLIRenderer.collectCardMetrics(
            provider: provider,
            snapshot: snapshot,
            resetStyle: input.resetStyle,
            now: input.now,
            layout: layout)
        return CLICardModel(
            provider: provider,
            title: displayName,
            sourceLabel: Self.normalizedSourceLabel(input.source),
            planBadge: CLIRenderer.planBadgeText(provider: provider, snapshot: snapshot),
            accountLine: snapshot.accountEmail(for: provider),
            warning: warning,
            infoLines: brief ? [] : CLIRenderer.collectCardInfoLines(
                provider: provider,
                snapshot: snapshot,
                credits: input.credits,
                notes: input.notes.filter { $0 != warning },
                useColor: input.useColor,
                now: input.now),
            metrics: metrics,
            extraLines: brief ? [] : CLIRenderer.collectCardExtraLines(
                provider: provider, snapshot: snapshot, context: context),
            historySummary: brief ? nil : CLIRenderer.liveHistoryLine(snapshot: snapshot, useColor: false),
            statusLine: brief ? nil : CLIRenderer.statusLine(input.status, useColor: input.useColor))
    }

    static func lastKnownUsageNote(capturedAt: Date, now: Date) -> String {
        let days = Int(now.timeIntervalSince(capturedAt) / 86400)
        let age = days > 0 ? "\(days)d ago" : UsageFormatter.updatedString(from: capturedAt, now: now)
        return "Last known usage captured \(capturedAt.ISO8601Format()). \(age)"
    }

    static func makeClaudeSwapCard(
        account: ProviderAccountUsageSnapshot,
        renderOptions: CLIClaudeSwapCardsRenderOptions) -> CLICardModel
    {
        // The projection stamps every account with its source (claude-swap or tcr).
        let sourceLabel = account.sourceLabel ?? ClaudeSwapAccountProjection.sourceLabel
        let sanitizedLabel = CLIClaudeSwapText.sanitizeLabel(account.displayLabel)
        let label = sanitizedLabel.isEmpty
            ? CLIClaudeSwapText.sanitizeLabel("Account \(account.id.opaqueID)")
            : sanitizedLabel
        let problem = account.error.map(CLIClaudeSwapText.sanitizeDiagnostic)
        if let snapshot = account.snapshot {
            var notes: [String] = []
            if account.usesLastKnownUsage, renderOptions.layout == .grid {
                notes.append(Self.lastKnownUsageNote(capturedAt: snapshot.updatedAt, now: renderOptions.now))
            }
            // Provider-specific by design: claude-swap subprocess records render as Claude account cards.
            var card = Self.makeCard(CLICardBuildInput(
                provider: .claude,
                snapshot: snapshot,
                credits: nil,
                source: sourceLabel,
                status: renderOptions.status,
                notes: notes,
                useColor: renderOptions.useColor,
                resetStyle: renderOptions.resetStyle,
                weeklyWorkDays: renderOptions.weeklyWorkDays,
                now: renderOptions.now), layout: renderOptions.layout)
            card.planBadge = nil
            card.accountLine = label
            card.isActive = account.isActive
            card.usesLastKnownUsage = account.usesLastKnownUsage
            card.accountProblem = problem
            return card
        }

        return CLICardModel(
            provider: .claude,
            title: ProviderDescriptorRegistry.descriptor(for: .claude).metadata.displayName,
            sourceLabel: sourceLabel,
            planBadge: nil,
            accountLine: label,
            isActive: account.isActive,
            accountProblem: problem,
            infoLines: [],
            metrics: [],
            extraLines: [],
            statusLine: CLIRenderer.statusLine(renderOptions.status, useColor: renderOptions.useColor))
    }

    static func render(
        cards: [CLICardModel],
        failures: [CLICardFailure],
        terminalWidth: Int,
        useColor: Bool,
        enhanced: Bool = false) -> String
    {
        guard !cards.isEmpty else {
            return self.renderFailureFooter(failures: failures, useColor: useColor)
        }

        let columns = Self.columnCount(terminalWidth: terminalWidth)
        let width = Self.cardWidth(cards, terminalWidth: terminalWidth, columns: columns)
        let gap = String(repeating: " ", count: Self.cardGap)
        lazy var blank = Self(width: width, useColor: useColor, enhanced: enhanced).sideBorder("")
        var chunks: [String] = []
        for rowStart in stride(from: 0, to: cards.count, by: columns) {
            let rendered = cards[rowStart...].prefix(columns).map {
                Self.renderCard($0, width: width, useColor: useColor, enhanced: enhanced)
            }
            let rowHeight = rendered.map(\.count).max() ?? 0
            for lineIndex in 0..<rowHeight {
                let parts = rendered.map { lines -> String in
                    if lineIndex < lines.count - 1 {
                        return lines[lineIndex]
                    }
                    if lineIndex == rowHeight - 1, let bottom = lines.last {
                        return bottom
                    }
                    return blank
                }
                chunks.append(parts.joined(separator: gap))
            }
            if rowStart + columns < cards.count {
                chunks.append("")
            }
        }

        if !failures.isEmpty {
            chunks.append("")
            chunks.append(Self.renderFailureFooter(failures: failures, useColor: useColor))
        }

        return chunks.joined(separator: "\n")
    }

    static func renderCard(_ card: CLICardModel, width: Int, useColor: Bool, enhanced: Bool = false) -> [String] {
        Self(width: width, useColor: useColor, enhanced: enhanced).lines(card)
    }

    private func lines(_ card: CLICardModel) -> [String] {
        let rule = String(repeating: "─", count: self.innerWidth)
        var lines = [
            self.style.border("╭─\(rule)─╮"),
            self.headerLine(card),
        ]
        if let account = card.accountLine?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty {
            let active = card.isActive ? " [active]" : ""
            let labelWidth = max(1, self.innerWidth - 2 - active.count)
            lines.append(self.contentLine("@ \(Self.truncatePlain(account, width: labelWidth))\(active)", subtle: true))
        }
        lines.append(self.sideBorder(self.style.border(rule)))

        func wrapped(_ text: String?) {
            guard let text else { return }
            for line in Self.wrapPlainText(text, width: self.innerWidth) {
                lines.append(self.contentLine(line))
            }
        }

        wrapped(card.accountProblem)
        wrapped(card.warning)
        lines.append(contentsOf: card.infoLines.map(self.detailLine))
        for (index, metric) in card.metrics.enumerated() {
            if index > 0 || !card.infoLines.isEmpty {
                lines.append(self.sideBorder(""))
            }
            let label = self.style.readable(metric.label)
            if let remaining = metric.remainingPercent {
                lines.append(self.pair(label, self.style.percent(metric.valueText, remaining: remaining)))
                let bar = self.style.bar(percent: remaining, width: self.innerWidth - 4, showUsed: false)
                lines.append(self.sideBorder("[ \(bar) ]"))
            } else {
                lines.append(self.pair(label, metric.valueText))
            }
            if let reset = metric.resetText { lines.append(self.contentLine(reset, subtle: true)) }
            if let detail = metric.detailText { lines.append(self.contentLine(detail, subtle: true)) }
        }
        lines.append(contentsOf: card.extraLines.map(self.detailLine))
        wrapped(card.historySummary)
        if let status = card.statusLine { lines.append(self.contentLine(status)) }
        lines.append(self.style.border("╰─\(rule)─╯"))
        return lines
    }

    private func headerLine(_ card: CLICardModel) -> String {
        let left = self.style.title(card.title) + " " + self.style.badge(card.sourceLabel)
        let available = self.innerWidth - Self.visibleLength(left) - 1
        let rawPlan = card.planBadge.map { "PLAN \($0)" } ?? ""
        let plan = available >= 8 ? Self.truncatePlain(rawPlan, width: available) : ""
        return self.pair(left, plan, isPlan: true)
    }

    private func pair(_ left: String, _ right: String, isPlan: Bool = false) -> String {
        let gap = max(1, self.innerWidth - Self.visibleLength(left) - Self.visibleLength(right))
        return self.sideBorder(left + String(repeating: " ", count: gap) + (isPlan ? self.style.plan(right) : right))
    }

    private func detailLine(_ content: String) -> String {
        let normalized = Self.normalizeGlyphs(content)
        let plain = TextParsing.stripANSICodes(normalized)
        let parts = plain.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return self.contentLine(normalized) }
        let label = parts[0].trimmingCharacters(in: .whitespacesAndNewlines) + ":"
        let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return self.pair(self.style.readable(label), self.style.value(value))
    }

    private func contentLine(_ content: String, subtle: Bool = false) -> String {
        let normalized = Self.normalizeGlyphs(content)
        let stripped = TextParsing.stripANSICodes(normalized)
        if subtle, self.style != .plain {
            return self.sideBorder(self.style.subtle(Self.truncatePlain(stripped, width: self.innerWidth)))
        }
        let clipped = stripped.count <= self.innerWidth ? normalized : Self.truncatePlain(
            stripped,
            width: self.innerWidth)
        return self.sideBorder(clipped)
    }

    private func sideBorder(_ content: String) -> String {
        let visible = Self.visibleLength(content)
        let fitted = visible > self.innerWidth
            ? Self.truncatePlain(TextParsing.stripANSICodes(content), width: self.innerWidth)
            : content
        let padding = max(0, self.innerWidth - (visible > self.innerWidth ? Self.visibleLength(fitted) : visible))
        return self.style.border("│ ") + fitted + String(repeating: " ", count: padding) + self.style.border(" │")
    }

    private static func visibleLength(_ text: String) -> Int {
        TextParsing.stripANSICodes(self.normalizeGlyphs(text)).count
    }

    static func truncatePlain(_ text: String, width: Int) -> String {
        guard width > 0 else { return "" }
        guard text.count > width else { return text }
        if width <= 1 {
            return String(text.prefix(width))
        }
        return String(text.prefix(width - 1)) + "…"
    }

    private static func wrapPlainText(_ text: String, width: Int) -> [String] {
        guard width > 0 else { return [] }
        var lines: [String] = []
        var line = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            if word.count > width {
                if !line.isEmpty {
                    lines.append(line)
                    line = ""
                }
                var remainder = word[...]
                while remainder.count > width {
                    let end = remainder.index(remainder.startIndex, offsetBy: width)
                    lines.append(String(remainder[..<end]))
                    remainder = remainder[end...]
                }
                line = String(remainder)
            } else if line.isEmpty {
                line = String(word)
            } else if line.count + 1 + word.count <= width {
                line += " " + word
            } else {
                lines.append(line)
                line = String(word)
            }
        }
        if !line.isEmpty {
            lines.append(line)
        }
        return lines
    }

    private static func normalizeGlyphs(_ text: String) -> String {
        text
            .replacingOccurrences(of: "👤", with: "@")
            .replacingOccurrences(of: "⏳ Resets in ", with: "Reset in ")
            .replacingOccurrences(of: "⏳ Resets ", with: "Reset ")
            .replacingOccurrences(of: "⏳ ", with: "Reset ")
    }

    static func renderFailureFooter(failures: [CLICardFailure], useColor: Bool) -> String {
        guard !failures.isEmpty else { return "" }
        var lines = ["Failed providers:"]
        for failure in failures {
            let name = ProviderDescriptorRegistry.descriptor(for: failure.provider).metadata.displayName
            if let account = failure.accountLabel, !account.isEmpty {
                lines.append("  - \(name) (\(account)): \(failure.message)")
            } else {
                lines.append("  - \(name): \(failure.message)")
            }
        }
        let text = lines.joined(separator: "\n")
        guard useColor else { return text }
        return CLIRenderer.ansi("31", text)
    }

    private static func normalizedSourceLabel(_ source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "auto" }
        for source in ["oauth", "web", "api", "cli"] where trimmed.contains(source) {
            return source
        }
        return trimmed
    }
}
