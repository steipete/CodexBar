import CodexBarCore
import Foundation

enum IconRemainingResolver {
    /// The renderer caches percentages in tenths. This is the smallest robust value that has a distinct cache
    /// key from zero while still rounding to a zero-pixel fill in the 30-pixel meter.
    private static let visibleZeroPercent = 0.1

    /// A binary availability flag is not a measured quota. Leave real windows and amount-only sources alone.
    static func usesNeutralGlyph(provider: UsageProvider, snapshot: UsageSnapshot?) -> Bool {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        guard descriptor.metadata.balanceOnly,
              descriptor.presentation.menuCard.movesPrimaryDetailToStatus(snapshot: snapshot),
              let snapshot, let primary = snapshot.primary,
              primary.windowMinutes == nil, primary.resetsAt == nil, primary.quotaLimit == nil,
              primary.usedPercent == 0 || primary.usedPercent == 100,
              snapshot.secondary == nil, snapshot.tertiary == nil,
              snapshot.extraRateWindows?.isEmpty != false else { return false }
        return true
    }

    static func resolvedWindows(
        snapshot: UsageSnapshot,
        style: IconStyle,
        percentWindowPreference: MenuBarPercentWindowPreference? = nil,
        secondaryOverrideWindowID: String? = nil,
        now: Date = Date())
        -> (primary: RateWindow?, secondary: RateWindow?)
    {
        guard let provider = UsageProvider(rawValue: style.rawValue) else {
            return (primary: snapshot.primary, secondary: snapshot.secondary)
        }
        // Provider-specific by design: a named Antigravity quota selects the model family for both icon bars.
        if provider == .antigravity, case let .extra(id) = percentWindowPreference,
           AntigravityStatusSnapshot.isQuotaSummaryWindowID(id)
        {
            let windows = MenuBarMetricWindowResolver.antigravityIconWindows(snapshot: snapshot, selectedID: id)
            return (windows.primary, windows.secondary)
        }
        let windows = ProviderDescriptorRegistry.descriptor(for: provider).presentation.iconWindows(
            context: ProviderIconWindowContext(
                snapshot: snapshot,
                secondaryOverrideWindowID: secondaryOverrideWindowID,
                now: now))
        return (primary: windows.primary, secondary: windows.secondary)
    }

    static func resolvedPercents(
        snapshot: UsageSnapshot,
        style: IconStyle,
        showUsed: Bool,
        percentWindowPreference: MenuBarPercentWindowPreference? = nil,
        secondaryOverrideWindowID: String? = nil,
        now: Date = Date())
        -> (primary: Double?, secondary: Double?)
    {
        if let provider = UsageProvider(rawValue: style.rawValue),
           self.usesNeutralGlyph(provider: provider, snapshot: snapshot)
        {
            return (nil, nil)
        }
        let windows = Self.resolvedWindows(
            snapshot: snapshot,
            style: style,
            percentWindowPreference: percentWindowPreference,
            secondaryOverrideWindowID: secondaryOverrideWindowID,
            now: now)
        var percents = (
            primary: showUsed ? windows.primary?.usedPercent : windows.primary?.remainingPercent,
            secondary: showUsed ? windows.secondary?.usedPercent : windows.secondary?.remainingPercent)
        // Provider style chooses both the usage lanes and provider-specific layout sentinels. This must also
        // apply when the visual rendering style is `.combined`, because the renderer receives provider policy
        // separately from its visual style.
        let presentation = UsageProvider(rawValue: style.rawValue)
            .map { ProviderDescriptorRegistry.descriptor(for: $0).presentation }
        if showUsed,
           presentation?.treatsExhaustedSecondaryIconWindowAsMissing == true,
           let secondary = windows.secondary
        {
            if secondary.remainingPercent <= 0 {
                // Preserve Warp's exhausted/no-bonus layout even though used percent is 100.
                percents.secondary = 0
            } else if percents.secondary == 0 {
                // A zero fill means "lane absent" to IconRenderer; keep an unused bonus lane visible.
                percents.secondary = self.visibleZeroPercent
            }
        }
        return percents
    }
}
