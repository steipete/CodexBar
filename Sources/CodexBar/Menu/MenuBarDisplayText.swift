import CodexBarCore
import Foundation

enum MenuBarDisplayText {
    static func prefixedValue(
        from text: String?,
        prefix: String,
        removingSuffix suffix: String = "")
        -> String?
    {
        guard let rawValue = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawValue.hasPrefix(prefix)
        else {
            return nil
        }
        var value = rawValue.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        if !suffix.isEmpty, value.hasSuffix(suffix) {
            value = String(value.dropLast(suffix.count)).trimmingCharacters(
                in: .whitespacesAndNewlines)
        }
        return value.isEmpty ? nil : value
    }

    static func deepSeekBalanceText(snapshot: UsageSnapshot?) -> String? {
        guard
            let rawValue = snapshot?.primary?.resetDescription?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                rawValue.hasPrefix("$") || rawValue.hasPrefix("¥")
        else {
            return nil
        }

        let balance = rawValue.split(separator: " ", maxSplits: 1).first
        return balance.map(String.init)
    }

    static func percentText(window: RateWindow?, showUsed: Bool, estimated: Bool = false) -> String? {
        guard let window else { return nil }
        let percent = showUsed ? window.usedPercent : window.remainingPercent
        return "\(estimated ? "~" : "")\(UsageFormatter.percentString(percent))"
    }

    static func paceText(pace: UsagePace?, reservePositive: Bool = false) -> String? {
        guard let pace else { return nil }
        let deltaValue = Int(abs(pace.deltaPercent).rounded())
        if deltaValue == 0 {
            return "0%"
        }
        let sign = (pace.deltaPercent >= 0) != reservePositive ? "+" : "-"
        return "\(sign)\(deltaValue)%"
    }

    /// Combined "session · weekly" menu-bar text shared by providers that expose both a
    /// session (5h) and weekly (7d) lane, e.g. Codex and Claude.
    static func combinedSessionWeeklyPercentText(
        sessionWindow: RateWindow?,
        weeklyWindow: RateWindow?,
        showUsed: Bool,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        showsResetTimeWhenExhausted: Bool = false,
        now: Date = .init())
        -> String?
    {
        func lane(_ window: RateWindow?) -> String? {
            self.displayText(
                mode: .percent,
                percentWindow: window,
                showUsed: showUsed,
                resetTimeDisplayStyle: resetTimeDisplayStyle,
                showsResetTimeWhenExhausted: showsResetTimeWhenExhausted,
                now: now)
        }

        var parts: [String] = []
        if let sessionWindow, let session = lane(sessionWindow) {
            parts.append("\(self.sessionWindowLabel(window: sessionWindow)) \(session)")
        }
        if let weekly = lane(weeklyWindow) {
            parts.append("W \(weekly)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func sessionWindowLabel(window: RateWindow) -> String {
        guard let minutes = window.windowMinutes, minutes > 0 else { return "S" }
        guard minutes.isMultiple(of: 60) else { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }

    static func displayText(
        mode: MenuBarDisplayMode,
        percentWindow: RateWindow?,
        pace: UsagePace? = nil,
        paceReservePositive: Bool = false,
        showUsed: Bool,
        estimated: Bool = false,
        estimatedReset: Bool = false,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        showsResetTimeWhenExhausted: Bool = false,
        now: Date = .init()) -> String?
    {
        if mode != .resetTime,
           showsResetTimeWhenExhausted,
           let percentWindow,
           percentWindow.remainingPercent <= 0
        {
            if let resetsAt = percentWindow.resetsAt, resetsAt > now {
                return self.resetTimeText(
                    window: percentWindow,
                    style: resetTimeDisplayStyle,
                    now: now,
                    estimated: estimatedReset)
            }
            // Smart mode cannot replace an exhausted percentage unless the reset is concrete, future,
            // and schedulable. Preserve the quota signal in pace/both modes too; a pace from another
            // combined lane must not hide that this displayed lane is already exhausted.
            return self.percentText(window: percentWindow, showUsed: showUsed, estimated: estimated)
        }
        switch mode {
        case .percent:
            return self.percentText(window: percentWindow, showUsed: showUsed, estimated: estimated)
        case .pace:
            // Pace can be temporarily unavailable near a reset or when a provider omits window metadata.
            // Keep the selected quota visible instead of collapsing the status item to an icon-only state.
            return self.paceText(pace: pace, reservePositive: paceReservePositive)
                ?? self.percentText(window: percentWindow, showUsed: showUsed, estimated: estimated)
        case .both:
            guard let percent = percentText(window: percentWindow, showUsed: showUsed, estimated: estimated)
            else { return nil }
            // Fall back to percent-only when pace is unavailable (e.g. Copilot)
            guard let paceText = Self.paceText(pace: pace, reservePositive: paceReservePositive) else { return percent }
            return "\(percent) · \(paceText)"
        case .resetTime:
            guard let percentWindow else { return nil }
            return self.resetTimeText(
                window: percentWindow,
                style: resetTimeDisplayStyle,
                now: now,
                estimated: estimatedReset)
                ?? self.percentText(window: percentWindow, showUsed: showUsed, estimated: estimated)
        }
    }

    /// "↻ …" reset text for a window, or nil when it carries no usable reset metadata.
    static func resetTimeText(
        window: RateWindow,
        style: ResetTimeDisplayStyle,
        now: Date,
        estimated: Bool = false) -> String?
    {
        if let resetsAt = window.resetsAt {
            return "↻ \(self.formattedTime(resetsAt, style: style, now: now, estimated: estimated))"
        }
        if let resetDescription = self.resetMetadataText(window.resetDescription) {
            return "↻ \(resetDescription)"
        }
        return nil
    }

    static func formattedTime(
        _ date: Date,
        style: ResetTimeDisplayStyle,
        now: Date,
        estimated: Bool = false) -> String
    {
        switch style {
        case .countdown, .combined:
            return estimated
                ? UsageFormatter.estimatedResetCountdownDescription(from: date, now: now)
                : UsageFormatter.resetCountdownDescription(from: date, now: now)
        case .absolute:
            let value = UsageFormatter.resetDescription(from: date, now: now)
            return estimated ? "~\(value)" : value
        }
    }

    private static func resetMetadataText(_ description: String?) -> String? {
        guard let description else { return nil }
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // RateWindow.resetDescription predates provider-specific detail fields and is also used for
        // request/token summaries. Only trust phrases that explicitly describe reset timing.
        let normalized = trimmed.lowercased()
        let resetPrefixes = [
            "reset ", "resets ", "in ", "today ", "today,", "tomorrow ", "tomorrow,", "next ",
            "expire ", "expires ", "refill ", "refills ",
        ]
        let exactResetDescriptions = ["today", "tomorrow", "expired", "now", "soon"]
        return exactResetDescriptions.contains(normalized) || resetPrefixes.contains(where: normalized.hasPrefix)
            ? trimmed
            : nil
    }
}
