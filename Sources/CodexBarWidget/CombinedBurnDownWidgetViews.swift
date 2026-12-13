import AppKit
import CodexBarCore
import SwiftUI
import WidgetKit

// MARK: - Entry View

struct CombinedBurnDownWidgetView: View {
    let entry: CombinedBurnDownEntry

    var body: some View {
        let state = BurnDownState(
            snapshot: self.entry.snapshot,
            provider: self.entry.provider,
            selection: .session)

        Group {
            if let state {
                CombinedBurnDownLayout(state: state, provider: self.entry.provider)
            } else {
                BurnDownEmptyState()
            }
        }
        .containerBackground(for: .widget) {
            BurnWidgetBackground()
        }
    }
}

// MARK: - Layout

private struct CombinedBurnDownLayout: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme

    let state: BurnDownState
    let provider: UsageProvider

    var body: some View {
        let dark = self.colorScheme == .dark
        let isMonochrome = self.renderingMode != .fullColor

        let selections = self.state.combinedSelections
        // Header, divider and empty rows use only the theme's neutral colors.
        let baseTheme = BurnTheme(provider: self.provider, status: .onpace, dark: dark, isMonochrome: isMonochrome)

        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(baseTheme.brandDot)
                        .frame(width: 7, height: 7)
                        .shadow(color: baseTheme.brandDot.opacity(0.7), radius: 3.5)
                    Text(ProviderTitle.text(for: self.provider))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(baseTheme.text)
                        .lineLimit(1)
                }
                Spacer()
                Text(selections.map { self.state.title(for: $0) }.joined(separator: " & "))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .font(.system(size: 10))
                    .foregroundStyle(baseTheme.sub)
                    .kerning(0.3)
            }

            // Two rows
            VStack(spacing: 0) {
                ForEach(Array(selections.enumerated()), id: \.element) { index, selection in
                    if index > 0 {
                        Rectangle().fill(baseTheme.hair).frame(height: 1)
                    }
                    let title = self.state.title(for: selection)
                    if let window = self.state.window(for: selection) {
                        let geom = BurnGeom(window: window)
                        let blankChart = self.state.blanksChart(for: selection)
                        CombinedBurnRow(
                            window: window,
                            geom: geom,
                            theme: BurnTheme(
                                provider: self.provider, status: geom.status, dark: dark, isMonochrome: isMonochrome),
                            tag: title + " · " + burnCompactWindowLabel(window.windowMinutes, fallback: ""),
                            periods: window.windowMinutes == 300 ? 5 : 7,
                            showsPace: index != 0,
                            dark: dark,
                            blankChart: blankChart,
                            resetsAtOverride: blankChart ? self.state.secondaryWindow?.resetsAt : nil)
                    } else {
                        CombinedEmptyRow(tag: title, theme: baseTheme)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .padding(.top, 6)
        }
        .padding(.horizontal, 15)
        .padding(.top, 12)
        .padding(.bottom, 11)
    }
}

// MARK: - Row

private struct CombinedBurnRow: View {
    let window: RateWindow
    let geom: BurnGeom
    let theme: BurnTheme
    let tag: String
    let periods: Int
    let showsPace: Bool
    let dark: Bool
    var blankChart = false
    var resetsAtOverride: Date?

    var body: some View {
        let windowMins = self.window.windowMinutes ?? 300
        let isDailyWindow = windowMins >= 1440

        let heroNum = self.showsPace ? abs(Int(self.geom.margin.rounded())) : Int(self.geom.vNow.rounded())
        let effectiveResetDate = self.geom.resetDate(
            window: self.window, blankChart: self.blankChart, override: self.resetsAtOverride, now: Date())
        let heroColor = self.geom.depleted ? self.theme.danger : self.theme.statusColor

        HStack(alignment: .center, spacing: 12) {
            // Label column
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(self.tag)
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundStyle(self.theme.sub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        if !self.showsPace {
                            Text(self.geom.arrow)
                                .font(.system(size: 8))
                                .foregroundStyle(self.theme.statusColor)
                        }
                        Text(self.geom.paceWord(ahead: "under pace"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(self.theme.statusColor)
                    }
                    .lineLimit(1)
                }

                // Line 2: hero number. Pace metric prefixes an arrow glyph.
                HStack(alignment: .lastTextBaseline, spacing: 2) {
                    if self.showsPace {
                        Text(self.geom.arrow)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(heroColor)
                    }
                    Text("\(heroNum)")
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(heroColor)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("%")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(self.theme.sub)
                    if !self.showsPace {
                        Text(W("left"))
                            .font(.system(size: 10))
                            .foregroundStyle(self.theme.sub)
                    }
                }
                .padding(.top, 1)

                // Line 3: reset line — refresh glyph + countdown + compact time
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9))
                        .foregroundStyle(self.theme.sub.opacity(0.85))
                    if let effectiveResetDate {
                        WidgetDateText.offset(effectiveResetDate)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(self.theme.text)
                            .monospacedDigit()
                        Text("· \(combinedCompactResetTime(effectiveResetDate, isDailyWindow: isDailyWindow))")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(self.theme.text)
                    } else {
                        Text("—")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(self.theme.text)
                    }
                }
                .padding(.top, 2)
                .lineLimit(1)
            }
            .frame(width: 140, alignment: .leading)

            // Chart column — blanked when the session window is blocked by an exhausted
            // weekly cap; there is no session burn to chart until the weekly resets.
            if self.blankChart {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
            } else {
                BurnChartCanvas(geom: self.geom, theme: self.theme, periods: self.periods, dark: self.dark)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Empty Row

private struct CombinedEmptyRow: View {
    let tag: String
    let theme: BurnTheme

    var body: some View {
        HStack {
            Text(self.tag)
                .font(.system(size: 9.5, weight: .heavy))
                .foregroundStyle(self.theme.sub)
                .kerning(1)
            Text(W("No data"))
                .font(.system(size: 10))
                .foregroundStyle(self.theme.sub)
            Spacer()
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Compact reset time helper

/// Formats a reset date compactly: "4:30p", "5p", "Sun 9a".
/// Weekday prefix is added for the 7-day window or when the reset is ≥20h away.
private func combinedCompactResetTime(_ date: Date, isDailyWindow: Bool) -> String {
    let includeDay = isDailyWindow || date.timeIntervalSinceNow >= 20 * 3600
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate(includeDay ? "EEEjm" : "jm")
    return formatter.string(from: date)
}
