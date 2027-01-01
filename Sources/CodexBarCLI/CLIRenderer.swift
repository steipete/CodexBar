import CodexBarCore
import Foundation

enum CLIRenderer {
    private static let accentColor = "95"
    private static let accentBoldColor = "1;95"
    private static let subtleColor = "90"
    private static let paceMinimumExpectedPercent: Double = 3
    private static let usageBarWidth = 12

    static func renderText(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        credits: CreditsSnapshot?,
        context: RenderContext,
        now: Date = Date()) -> String
    {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let useColor = context.useColor
        let cost = descriptor.presentation.cost(snapshot: snapshot)
        var lines = [self.headerLine(context.header, useColor: useColor)]
        let rows = self.windowRows(descriptor: descriptor, snapshot: snapshot, layout: nil)
        if rows.showsFallback {
            self.appendFallbackCostLine(cost, snapshot: snapshot, useColor: useColor, lines: &lines)
        }
        for row in rows.windows {
            let window = row.named.window
            lines.append(row.named.usageKnown
                ? self.rateLine(title: row.named.title, window: window, useColor: useColor)
                : self.labelValueLine(row.named.title, value: "Unavailable", useColor: useColor))
            if let slot = row.slot, descriptor.pace.allowsPace(dataConfidence: snapshot.dataConfidence),
               let pace = self.pacePayload(
                   provider: provider, window: window, slot: slot, weeklyWorkDays: context.weeklyWorkDays, now: now)
            {
                lines.append(self.labelValueLine("Pace", value: pace.summary, useColor: useColor))
            }
            let (reset, detail) = row.resetAndDetail(style: context.resetStyle, now: now)
            if let reset { lines.append(self.subtleLine(reset, useColor: useColor)) }
            if let detail { lines.append(self.subtleLine(detail, useColor: useColor)) }
        }
        self.appendDetails(snapshot, cost: cost, useColor: useColor, lines: &lines)
        if let history = self.liveHistoryLine(snapshot: snapshot, useColor: useColor) {
            lines.append(history)
        }
        self.appendLimitsUnavailableLine(provider: provider, snapshot: snapshot, useColor: useColor, lines: &lines)
        self.appendCreditsLine(provider: provider, credits: credits, useColor: useColor, lines: &lines)
        self.appendCodexResetCreditsLine(
            provider: provider, snapshot: snapshot, now: now, useColor: useColor, includeExpiry: true, lines: &lines)
        if let email = snapshot.accountEmail(for: provider), !email.isEmpty {
            lines.append(self.labelValueLine("Account", value: email, useColor: useColor))
        }
        let identity = descriptor.presentation.identity(provider: provider, snapshot: snapshot)
        if let plan = identity.plan {
            lines.append(self.labelValueLine("Plan", value: plan, useColor: useColor))
        }
        self.appendIdentityDetails(identity, useColor: useColor, lines: &lines)
        self.appendNotes(context.notes, useColor: useColor, lines: &lines)
        if let status = self.statusLine(context.status, useColor: useColor) { lines.append(status) }
        return lines.joined(separator: "\n")
    }

    private struct WindowRow {
        let named: NamedRateWindow
        let slot: ProviderPaceSlot?
        let usesDetail: Bool

        init(named: NamedRateWindow, slot: ProviderPaceSlot?, usesDetail: Bool) {
            let title = CLIClaudeSwapText.sanitizeLabel(named.title)
            self.named = NamedRateWindow(
                id: named.id,
                title: title.isEmpty ? "Usage" : title,
                window: named.window,
                usageKnown: named.usageKnown,
                isBlockedByWeeklyLimit: named.isBlockedByWeeklyLimit)
            self.slot = slot
            self.usesDetail = usesDetail
        }

        func resetAndDetail(style: ResetTimeDisplayStyle, now: Date) -> (reset: String?, detail: String?) {
            let window = self.named.window
            // Some providers use resetDescription for detail. Only a date can establish a reset then.
            let reset = self.usesDetail && window.resetsAt == nil
                ? nil : UsageFormatter.resetLine(for: window, style: style, now: now)
            let sanitizedReset = reset.map(CLIClaudeSwapText.sanitizeLabel)
            let detail = self.usesDetail ? window.resetDescription.map(CLIClaudeSwapText.sanitizeLabel) : nil
            return (
                sanitizedReset?.isEmpty == false ? sanitizedReset : nil,
                detail?.isEmpty == false ? detail : nil)
        }
    }

    private static func windowRows(
        descriptor: ProviderDescriptor,
        snapshot: UsageSnapshot,
        layout: CLICardLayout?) -> (windows: [WindowRow], showsFallback: Bool)
    {
        let usesDetail = descriptor.metadata.usesDetailBackedWindow
        if let lanes = self.antigravityQuotaSummaryLanes(provider: descriptor.id, snapshot: snapshot) {
            let visible = layout == .brief ? lanes.prefix(1) : lanes[...]
            return (visible.map { WindowRow(named: $0, slot: nil, usesDetail: layout != nil && usesDetail) }, false)
        }

        let labels = descriptor.cliWindowLabels(for: snapshot)
        let slots: [(String, RateWindow?, ProviderPaceSlot)] = [
            (labels.primary, snapshot.primary?.measured, .primary),
            (labels.secondary, snapshot.secondary, .secondary),
            (labels.tertiary, labels.showsTertiary ? snapshot.tertiary : nil, .tertiary),
        ]
        var windows: [WindowRow] = []
        for (title, window, slot) in slots {
            // Text historically hides only synthetic primary windows. Cards hide all synthetic slots.
            guard let window, layout == nil || !window.isSyntheticPlaceholder else { continue }
            let named = NamedRateWindow(id: title, title: title, window: window)
            let detail = usesDetail || descriptor.presentation.quotaDetailSlots.contains(slot)
            windows.append(WindowRow(named: named, slot: slot, usesDetail: detail))
            if layout == .brief { return (windows, false) }
        }
        for extra in descriptor.presentation.extraRateWindows(snapshot: snapshot) {
            let detail = descriptor.presentation.menuCard.extraRateWindowShowsResetDescriptionAsDetail(extra)
                || (layout != nil && usesDetail)
            windows.append(WindowRow(named: extra, slot: nil, usesDetail: detail))
            if layout == .brief { break }
        }
        return (windows, snapshot.primary?.measured == nil)
    }

    static func planBadgeText(provider: UsageProvider, snapshot: UsageSnapshot) -> String? {
        ProviderDescriptorRegistry.descriptor(for: provider)
            .presentation
            .identity(provider: provider, snapshot: snapshot)
            .badge
    }

    static func collectCardMetrics(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        resetStyle: ResetTimeDisplayStyle,
        now: Date = Date(),
        layout: CLICardLayout = .grid) -> [CLICardMetric]
    {
        let rows = self.windowRows(
            descriptor: ProviderDescriptorRegistry.descriptor(for: provider), snapshot: snapshot, layout: layout)
        return rows.windows.map { row in
            let named = row.named
            let (reset, detail) = row.resetAndDetail(style: resetStyle, now: now)
            return CLICardMetric(
                label: named.title,
                remainingPercent: named.usageKnown ? named.window.remainingPercent : nil,
                resetText: reset.map { "⏳ \($0)" },
                resetAt: named.window.resetsAt,
                detailText: detail)
        }
    }

    static func collectCardInfoLines(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        credits: CreditsSnapshot?,
        notes: [String],
        useColor: Bool,
        now: Date = Date()) -> [String]
    {
        var lines: [String] = []
        self.appendCodexResetCreditsLine(
            provider: provider, snapshot: snapshot, now: now, useColor: useColor, lines: &lines)
        self.appendCreditsLine(provider: provider, credits: credits, useColor: useColor, lines: &lines)
        self.appendNotes(notes, useColor: useColor, lines: &lines)
        return lines
    }

    static func collectCardExtraLines(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        context: RenderContext) -> [String]
    {
        var lines: [String] = []
        let presentation = ProviderDescriptorRegistry.descriptor(for: provider).presentation
        let cost = presentation.cost(snapshot: snapshot)
        // Cards distinguish a missing primary from a synthetic placeholder when showing fallback cost.
        if snapshot.primary == nil {
            self.appendFallbackCostLine(cost, snapshot: snapshot, useColor: context.useColor, lines: &lines)
        }
        self.appendDetails(snapshot, cost: cost, useColor: context.useColor, lines: &lines)
        self.appendLimitsUnavailableLine(
            provider: provider,
            snapshot: snapshot,
            useColor: context.useColor,
            lines: &lines)
        let identity = presentation.identity(provider: provider, snapshot: snapshot)
        self.appendIdentityDetails(identity, useColor: context.useColor, lines: &lines)
        return lines
    }

    static func providerPacePayload(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        weeklyWorkDays: Int? = nil,
        now: Date = Date()) -> ProviderPacePayload?
    {
        guard ProviderDescriptorRegistry.descriptor(for: provider).pace
            .allowsPace(dataConfidence: snapshot.dataConfidence) else { return nil }
        func payload(_ window: RateWindow?, _ slot: ProviderPaceSlot) -> PacePayload? {
            guard let window else { return nil }
            return self.pacePayload(
                provider: provider, window: window, slot: slot, weeklyWorkDays: weeklyWorkDays, now: now)
        }
        let primary = payload(snapshot.primary, .primary)
        let secondary = payload(snapshot.secondary, .secondary)
        let tertiary = payload(snapshot.tertiary, .tertiary)
        guard primary != nil || secondary != nil || tertiary != nil else { return nil }
        return ProviderPacePayload(primary: primary, secondary: secondary, tertiary: tertiary)
    }

    static func rateLine(title: String, window: RateWindow, useColor: Bool) -> String {
        let text = UsageFormatter.usageLine(
            remaining: window.remainingPercent,
            used: window.usedPercent,
            showUsed: false)
        let colored = self.colorizeUsage(text, remainingPercent: window.remainingPercent, useColor: useColor)
        let bar = self.usageBar(remainingPercent: window.remainingPercent, useColor: useColor)
        return "\(title): \(colored) \(bar)"
    }

    private static func appendFallbackCostLine(
        _ presentation: ProviderCostPresentation,
        snapshot: UsageSnapshot,
        useColor: Bool,
        lines: inout [String])
    {
        guard presentation.showsGenericFallback, let cost = snapshot.providerCost else { return }
        // Fallback to cost/quota display if no primary rate window.
        let label = cost.currencyCode == "Quota" ? "Quota" : "Cost"
        let used = String(format: "%.1f", cost.used)
        let value = cost.limit == 0 ? used : "\(used) / \(String(format: "%.1f", cost.limit))"
        lines.append(self.labelValueLine(label, value: value, useColor: useColor))
    }

    private static func appendDetails(
        _ snapshot: UsageSnapshot,
        cost: ProviderCostPresentation,
        useColor: Bool,
        lines: inout [String])
    {
        for section in snapshot.details {
            if let title = section.title, !section.rows.isEmpty || section.chart != nil {
                lines.append(title)
            }
            for row in section.rows {
                let value = [row.value, row.secondaryValue]
                    .compactMap(\.self)
                    .joined(separator: " · ")
                lines.append(self.labelValueLine(row.label, value: value, useColor: useColor))
            }
            if let chart = section.chart {
                let unit = chart.unit.map { " \($0)" } ?? ""
                for point in chart.points {
                    let label = chart.title.map { "\($0) · \(point.label)" } ?? point.label
                    lines.append(self.labelValueLine(
                        label,
                        value: "\(point.value.formatted())\(unit)",
                        useColor: useColor))
                }
            }
        }
        for balance in cost.balances {
            let value = UsageFormatter.currencyString(balance.amount, currencyCode: balance.currencyCode)
            lines.append(self.labelValueLine(balance.label, value: value, useColor: useColor))
        }
    }

    static func liveHistoryLine(snapshot: UsageSnapshot, useColor: Bool) -> String? {
        guard let history = snapshot.costUsage else { return nil }
        var values: [String] = []
        if let amount = history.last30DaysCostUSD {
            let value = UsageFormatter.currencyString(amount, currencyCode: history.currencyCode)
            let provenance: String? = switch history.costProvenance {
            case .vendorMetered: "reported"
            case .listPriceEstimate: "estimated"
            case .mixed: "includes estimates"
            case .unknown: nil
            }
            values.append(provenance.map { "\(value) (\($0))" } ?? value)
        }
        if let tokens = history.last30DaysTokens {
            let unit = tokens == 1 ? "token" : "tokens"
            values.append("\(UsageFormatter.tokenCountString(tokens)) \(unit)")
        }
        guard !values.isEmpty else { return nil }
        let label: String = if let custom = history.historyLabel,
                               !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            custom
        } else {
            history.historyDays == 1 ? "Last 1 day" : "Last \(history.historyDays) days"
        }
        return self.labelValueLine(label, value: values.joined(separator: " · "), useColor: useColor)
    }

    /// Quota-summary buckets replace legacy family representatives only on CLI display surfaces.
    /// Keep raw snapshots intact and retain the existing all-idle/unknown-family visibility policy.
    private static func antigravityQuotaSummaryLanes(
        provider: UsageProvider,
        snapshot: UsageSnapshot) -> [NamedRateWindow]?
    {
        // Provider-specific by design: quota buckets replace Antigravity family representatives only in CLI views.
        guard provider == .antigravity else { return nil }
        let extras = snapshot.extraRateWindows ?? []
        guard extras.contains(where: { AntigravityStatusSnapshot.isQuotaSummaryWindowID($0.id) }) else {
            return nil
        }
        let idleWindowIDs = AntigravityQuotaFamilyVisibility.idleWindowIDs(in: snapshot)
        return extras.filter { !idleWindowIDs.contains($0.id) }
    }

    private static func appendCreditsLine(
        provider: UsageProvider,
        credits: CreditsSnapshot?,
        useColor: Bool,
        lines: inout [String])
    {
        guard let credits,
              let remaining = ProviderDescriptorRegistry.descriptor(for: provider)
                  .presentation
                  .creditRemaining(credits)
        else { return }
        lines.append(self.labelValueLine(
            "Credits",
            value: UsageFormatter.creditsString(from: remaining),
            useColor: useColor))
    }

    private static func appendCodexResetCreditsLine(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        now: Date,
        useColor: Bool,
        includeExpiry: Bool = false,
        lines: inout [String])
    {
        // Provider-specific by design: codexResetCredits is a behavioral Codex payload, not presentation metadata.
        guard provider == .codex, let resetCredits = snapshot.codexResetCredits else { return }
        let inventory = ProviderResetCreditsPayload(resetCredits, now: now)
        let value = "\(inventory.available) available"
        lines.append(self.labelValueLine("Limit Reset Credits", value: value, useColor: useColor))
        guard includeExpiry, let expiresAt = inventory.nextExpiresAt else { return }
        let expiry = UsageFormatter.resetCountdownDescription(from: expiresAt, now: now)
        lines.append(self.subtleLine("Next reset credit expires \(expiry)", useColor: useColor))
    }

    private static func appendLimitsUnavailableLine(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        useColor: Bool,
        lines: inout [String])
    {
        guard snapshot.rateLimitsUnavailable(for: provider) else { return }
        lines.append(self.labelValueLine("Limits", value: "not available", useColor: useColor))
    }

    private static func appendIdentityDetails(
        _ identity: ProviderIdentityPresentation,
        useColor: Bool,
        lines: inout [String])
    {
        for detail in identity.details {
            lines.append(self.labelValueLine(detail.label, value: detail.value, useColor: useColor))
        }
    }

    private static func appendNotes(_ notes: [String], useColor: Bool, lines: inout [String]) {
        for note in notes {
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            lines.append(self.labelValueLine("Note", value: trimmed, useColor: useColor))
        }
    }

    private static func headerLine(_ header: String, useColor: Bool) -> String {
        let decorated = "== \(header) =="
        guard useColor else { return decorated }
        return self.ansi(self.accentBoldColor, decorated)
    }

    private static func labelValueLine(_ label: String, value: String, useColor: Bool) -> String {
        let labelText = self.label(label, useColor: useColor)
        return "\(labelText): \(value)"
    }

    private static func label(_ text: String, useColor: Bool) -> String {
        guard useColor else { return text }
        return self.ansi(self.accentColor, text)
    }

    private static func subtleLine(_ text: String, useColor: Bool) -> String {
        guard useColor else { return text }
        return self.ansi(self.subtleColor, text)
    }

    private static func usageBar(remainingPercent: Double, useColor: Bool) -> String {
        let clamped = max(0, min(100, remainingPercent))
        let filled = Int((clamped / 100) * Double(Self.usageBarWidth))
        let empty = Self.usageBarWidth - filled
        let bar = "[\(String(repeating: "=", count: filled))\(String(repeating: "-", count: empty))]"
        guard useColor else { return bar }
        return self.ansi(self.accentColor, bar)
    }

    /// .session mirrors the GUI's session pace (5h window, real session windows only); .weekly reads
    /// weeklyProgressWorkDays from the GUI's UserDefaults (same key) and passes it to UsagePace.weekly,
    /// so the baseline matches the menu bar when the setting is configured. Descriptor-backed reset windows
    /// also use .weekly wording. Codex historical refinement is not applied, so it can still differ from the
    /// menu for Codex accounts.
    private struct PaceComputation {
        let pace: UsagePace
        let kind: ProviderPaceKind
    }

    private static func computePace(
        provider: UsageProvider,
        window: RateWindow,
        slot: ProviderPaceSlot,
        weeklyWorkDays: Int? = nil,
        now: Date) -> PaceComputation?
    {
        let capability = ProviderDescriptorRegistry.descriptor(for: provider).pace
        guard let resolvedKind = capability.resolvedKind(slot: slot, window: window, now: now) else { return nil }
        let paceWindow: RateWindow = if capability.supportsResetWindowPace(window: window, now: now) {
            capability.resolvedResetWindowForPace(window)
        } else {
            window
        }
        guard paceWindow.remainingPercent > 0 else { return nil }
        // workDays applies only to the weekly (10 080-min) window; UsagePace.weekly ignores it for other durations.
        let workDays = resolvedKind == .weekly ? weeklyWorkDays : nil
        guard let pace = UsagePace.weekly(
            window: paceWindow,
            now: now,
            defaultWindowMinutes: resolvedKind.defaultWindowMinutes,
            workDays: workDays), pace.expectedUsedPercent >= Self.paceMinimumExpectedPercent else { return nil }
        return PaceComputation(pace: pace, kind: resolvedKind)
    }

    private static func paceSummary(
        provider: UsageProvider,
        for pace: UsagePace,
        kind: ProviderPaceKind,
        now: Date) -> String
    {
        let expected = Int(pace.expectedUsedPercent.rounded())
        var parts = [Self.paceLeftLabel(for: pace), "Expected \(expected)% used"]
        if let rightLabel = Self.paceRightLabel(provider: provider, for: pace, kind: kind, now: now) {
            parts.append(rightLabel)
        }
        return parts.joined(separator: " | ")
    }

    private static func pacePayload(
        provider: UsageProvider,
        window: RateWindow,
        slot: ProviderPaceSlot,
        weeklyWorkDays: Int? = nil,
        now: Date) -> PacePayload?
    {
        guard let computation = self.computePace(
            provider: provider,
            window: window,
            slot: slot,
            weeklyWorkDays: weeklyWorkDays,
            now: now) else { return nil }
        return PacePayload(
            stage: Self.stageString(computation.pace.stage),
            deltaPercent: computation.pace.deltaPercent.rounded(),
            expectedUsedPercent: computation.pace.expectedUsedPercent.rounded(),
            willLastToReset: computation.pace.willLastToReset,
            etaSeconds: computation.pace.etaSeconds.map { $0.rounded() },
            runOutProbability: computation.pace.runOutProbability,
            summary: self.paceSummary(
                provider: provider,
                for: computation.pace,
                kind: computation.kind,
                now: now))
    }

    private static func stageString(_ stage: UsagePace.Stage) -> String {
        switch stage {
        case .farAhead: "farAhead"
        case .ahead: "ahead"
        case .slightlyAhead: "slightlyAhead"
        case .onTrack: "onTrack"
        case .slightlyBehind: "slightlyBehind"
        case .behind: "behind"
        case .farBehind: "farBehind"
        }
    }

    private static func paceLeftLabel(for pace: UsagePace) -> String {
        let deltaValue = Int(abs(pace.deltaPercent).rounded())
        switch pace.stage {
        case .onTrack:
            return "On pace"
        case .slightlyAhead, .ahead, .farAhead:
            return "\(deltaValue)% in deficit"
        case .slightlyBehind, .behind, .farBehind:
            return "\(deltaValue)% in reserve"
        }
    }

    private static func paceRightLabel(
        provider: UsageProvider,
        for pace: UsagePace,
        kind: ProviderPaceKind,
        now: Date) -> String?
    {
        if pace.willLastToReset {
            return self.combinedLastsLabel(for: pace, provider: provider)
        }
        guard let etaSeconds = pace.etaSeconds else { return nil }
        let etaText = Self.paceDurationText(seconds: etaSeconds, now: now)
        switch kind {
        case .session:
            return etaText == "now" ? "Projected empty now" : "Projected empty in \(etaText)"
        case .weekly:
            return etaText == "now" ? "Runs out now" : "Runs out in \(etaText)"
        }
    }

    private static func combinedLastsLabel(for pace: UsagePace, provider: UsageProvider) -> String {
        if ProviderDescriptorRegistry.descriptor(for: provider).pace.showsHeadroomHint,
           pace.deltaPercent < -15, let multiplier = pace.speedMultiplierToReset, multiplier >= 1.5
        {
            return "Lasts until reset | 1.5× headroom"
        }
        return "Lasts until reset"
    }

    private static func paceDurationText(seconds: TimeInterval, now: Date) -> String {
        let date = now.addingTimeInterval(seconds)
        let countdown = UsageFormatter.resetCountdownDescription(from: date, now: now)
        if countdown.hasPrefix("in ") {
            return String(countdown.dropFirst(3))
        }
        return countdown
    }

    private static func colorizeUsage(_ text: String, remainingPercent: Double, useColor: Bool) -> String {
        guard useColor else { return text }

        let code = switch remainingPercent {
        case ..<10:
            "31" // red
        case ..<25:
            "33" // yellow
        default:
            "32" // green
        }
        return self.ansi(code, text)
    }

    static func statusLine(_ status: ProviderStatusPayload?, useColor: Bool) -> String? {
        guard let status else { return nil }
        let text = "Status: \(status.indicator.cliLabel)\(status.descriptionSuffix)"
        guard useColor else { return text }
        let code = switch status.indicator {
        case .none: "32" // green
        case .minor: "33" // yellow
        case .major, .critical: "31" // red
        case .maintenance: "34" // blue
        case .unknown: "90" // gray
        }
        return self.ansi(code, text)
    }

    static func ansi(_ code: String, _ text: String) -> String {
        "\u{001B}[\(code)m\(text)\u{001B}[0m"
    }
}

enum CLICardStyle {
    case plain
    case standard
    case enhanced

    init(useColor: Bool, enhanced: Bool) {
        self = useColor ? (enhanced ? .enhanced : .standard) : .plain
    }

    private typealias RGB = (Int, Int, Int)

    private func paint(_ text: String, _ code: String, _ color: RGB) -> String {
        switch self {
        case .plain: text
        case .standard: CLIRenderer.ansi(code, text)
        case .enhanced: Self.trueColor(color, text)
        }
    }

    private static func trueColor(_ rgb: RGB, _ text: String, background: Bool = false) -> String {
        CLIRenderer.ansi("\(background ? 48 : 38);2;\(rgb.0);\(rgb.1);\(rgb.2)", text)
    }

    func title(_ text: String) -> String {
        self.paint(text, "1;95", (198, 146, 255))
    }

    func border(_ text: String) -> String {
        self.paint(text, "90", (90, 95, 110))
    }

    func readable(_ text: String) -> String {
        self.paint(text, "97", (235, 238, 245))
    }

    func muted(_ text: String) -> String {
        self.paint(text, "37", (170, 178, 195))
    }

    func subtle(_ text: String) -> String {
        self.paint(text, "90", (130, 135, 150))
    }

    func value(_ text: String) -> String {
        self.paint(text, "95", (116, 220, 195))
    }

    func badge(_ source: String) -> String {
        switch self {
        case .plain: "[\(source)]"
        case .standard: CLIRenderer.ansi("97;44", " \(source) ")
        case .enhanced: CLIRenderer.ansi("38;2;245;248;255;48;2;66;133;244", " \(source) ")
        }
    }

    func plan(_ text: String) -> String {
        guard self != .plain, !text.isEmpty else { return text }
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return CLIRenderer.ansi("37", text) }
        return self.paint(parts[0], "37", (104, 111, 135)) + " " + self.paint(parts[1], "33", (238, 184, 92))
    }

    func percent(_ text: String, remaining: Double) -> String {
        switch self {
        case .plain: text
        case .standard: Self.remainingColor(text, remaining: remaining)
        case .enhanced: Self.trueColor(Self.gradient(remaining).light, text)
        }
    }

    private static func remainingColor(_ text: String, remaining: Double) -> String {
        let code = switch remaining {
        case ..<10: "31"
        case ..<50: "33"
        default: "36"
        }
        return CLIRenderer.ansi(code, text)
    }

    func usedPercent(_ text: String, used: Double) -> String {
        guard self == .standard else { return self.percent(text, remaining: 100 - used) }
        let code = switch used {
        case 90...: "31"
        case 60...: "33"
        default: "36"
        }
        return CLIRenderer.ansi(code, text)
    }

    func bar(percent: Double, width: Int, showUsed: Bool) -> String {
        let clamped = max(0, min(100, percent))
        let width = max(!showUsed && self != .enhanced ? 8 : 4, width)
        let filled = Int((clamped / 100) * Double(width))
        let empty = width - filled
        if self != .enhanced {
            if showUsed {
                let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: empty)
                return self.usedPercent(bar, used: clamped)
            }
            let track = self.percent(String(repeating: "━", count: filled), remaining: percent)
            return track + self.subtle(String(repeating: self == .plain ? " " : "─", count: empty))
        }
        let colors = Self.gradient(showUsed ? 100 - clamped : clamped)
        var bar = ""
        for index in 0..<filled {
            let t = filled == 1 ? 1.0 : Double(index) / Double(filled - 1)
            func blend(_ dark: Int, _ light: Int) -> Int {
                Int(Double(dark) * (1 - t) + Double(light) * t)
            }
            let color = (
                blend(colors.dark.0, colors.light.0),
                blend(colors.dark.1, colors.light.1),
                blend(colors.dark.2, colors.light.2))
            bar += Self.trueColor(color, showUsed ? "█" : " ", background: !showUsed)
        }
        let cell = showUsed
            ? Self.trueColor((48, 50, 62), "░")
            : Self.trueColor((17, 30, 50), " ", background: true)
        return bar + String(repeating: cell, count: empty)
    }

    private static func gradient(_ remaining: Double) -> (dark: RGB, light: RGB) {
        switch remaining {
        case ..<10: ((180, 55, 55), (255, 95, 95))
        case ..<50: ((200, 120, 40), (255, 190, 90))
        default: ((40, 150, 140), (90, 220, 200))
        }
    }
}

struct RenderContext {
    let header: String
    let status: ProviderStatusPayload?
    let useColor: Bool
    let resetStyle: ResetTimeDisplayStyle
    let weeklyWorkDays: Int?
    let notes: [String]

    init(
        header: String,
        status: ProviderStatusPayload?,
        useColor: Bool,
        resetStyle: ResetTimeDisplayStyle,
        weeklyWorkDays: Int? = nil,
        notes: [String] = [])
    {
        self.header = header
        self.status = status
        self.useColor = useColor
        self.resetStyle = resetStyle
        self.weeklyWorkDays = weeklyWorkDays
        self.notes = notes
    }
}
