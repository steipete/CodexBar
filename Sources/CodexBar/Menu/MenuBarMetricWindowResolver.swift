import CodexBarCore
import Foundation

enum MenuBarMetricWindowResolver {
    static func rateWindow(
        preference: MenuBarMetricPreference,
        provider: UsageProvider,
        snapshot: UsageSnapshot?,
        supportsAverage: Bool,
        antigravityPrioritizeExhaustedQuotas: Bool = false,
        now: Date = Date())
        -> RateWindow?
    {
        guard let original = snapshot else { return nil }
        let presentation = ProviderDescriptorRegistry.descriptor(for: provider).presentation
        let snapshot = presentation.quotaSnapshot(original)
        let metric = preference.providerMetric
        switch presentation.menuBarWindow(context: ProviderMenuBarWindowContext(
            metric: metric,
            snapshot: snapshot,
            supportsAverage: supportsAverage,
            prioritizesExhaustedQuotas: antigravityPrioritizeExhaustedQuotas,
            now: now))
        {
        case let .resolved(window):
            return window
        case let .automaticCandidates(windows):
            return AutomaticQuotaSelection.select(
                candidates: AutomaticQuotaSelection.candidates(windows: windows, snapshot: snapshot),
                provider: provider,
                now: now,
                dataConfidence: snapshot.dataConfidence)?.window
        case .unhandled:
            break
        }
        switch preference {
        case .monthlyPlan:
            return nil
        case .extraUsage:
            return snapshot.providerCost?.spendLimitWindow
        case .primary, .secondary, .tertiary:
            if preference == .tertiary, original.tertiary == nil, let projected = snapshot.tertiary {
                return projected
            }
            return ProviderUsagePresentation.window(
                in: snapshot,
                following: presentation.requestedMenuBarLaneOrder(for: metric))
        case .primaryAndSecondary:
            // Claude accounts that only expose an enterprise/extra-usage spend limit have no real
            // session/weekly lanes; surface the spend limit (as `.automatic` does) instead of an empty
            // or 0% placeholder lane.
            return ProviderUsagePresentation.mostConstrained(snapshot.primary, snapshot.secondary)
        case .average:
            return Self.averageWindow(snapshot: snapshot, supportsAverage: supportsAverage)
        case .automatic:
            return AutomaticQuotaSelection.select(
                candidates: AutomaticQuotaSelection.candidates(snapshot: snapshot),
                provider: provider,
                now: now,
                dataConfidence: snapshot.dataConfidence)?.window
        }
    }

    static func automaticSelectionPrioritizesExhaustedWindow(for provider: UsageProvider) -> Bool {
        ProviderDescriptorRegistry.descriptor(for: provider).presentation
            .automaticSelectionPrioritizesExhaustedWindow
    }

    private static func averageWindow(
        snapshot: UsageSnapshot,
        supportsAverage: Bool)
        -> RateWindow?
    {
        guard supportsAverage,
              let primary = snapshot.primary,
              let secondary = snapshot.secondary
        else {
            return snapshot.primary ?? snapshot.secondary ?? snapshot.tertiary
        }

        let usedPercent = (primary.usedPercent + secondary.usedPercent) / 2
        return RateWindow(usedPercent: usedPercent, windowMinutes: nil, resetsAt: nil, resetDescription: nil)
    }

    private static let antigravityQuotaSummaryWindowIDPrefix = "antigravity-quota-summary-"
    /// Picks the binding supported quota-summary lane for the exhausted-first opt-in.
    static func antigravityQuotaSummaryRankingWindow(
        snapshot: UsageSnapshot,
        now: Date)
        -> RateWindow?
    {
        self.rateWindow(
            preference: .automatic,
            provider: .antigravity,
            snapshot: snapshot,
            supportsAverage: false,
            antigravityPrioritizeExhaustedQuotas: true,
            now: now)
    }

    /// True only when every fully understood quota family has an exhausted binding lane.
    /// Any incomplete or unfamiliar summary row fails open so automatic provider rotation
    /// does not hide quota that CodexBar cannot classify safely.
    static func antigravityQuotaSummaryFamiliesAreAllBlocked(snapshot: UsageSnapshot) -> Bool {
        let rows = Self.antigravityQuotaSummaryRows(snapshot: snapshot)
        guard !rows.isEmpty else { return false }

        var familyBlocked: [String: Bool] = [:]
        for row in rows {
            guard row.usageKnown,
                  row.window.usedPercent.isFinite,
                  Self.isSupportedAntigravityQuotaCadence(row.window.windowMinutes),
                  let family = Self.antigravityQuotaFamily(for: row)
            else {
                return false
            }
            familyBlocked[family, default: false] =
                familyBlocked[family, default: false] || row.window.usedPercent >= 100
        }
        return !familyBlocked.isEmpty && familyBlocked.values.allSatisfy(\.self)
    }

    private static let antigravitySupportedQuotaCadences: Set<Int> = [300, 10080]

    private static func isSupportedAntigravityQuotaCadence(_ windowMinutes: Int?) -> Bool {
        guard let windowMinutes else { return false }
        return Self.antigravitySupportedQuotaCadences.contains(windowMinutes)
    }

    private static func antigravityQuotaSummaryRows(snapshot: UsageSnapshot) -> [NamedRateWindow] {
        snapshot.extraRateWindows?.filter {
            $0.id.hasPrefix(Self.antigravityQuotaSummaryWindowIDPrefix)
        } ?? []
    }

    private static func antigravityQuotaFamily(for row: NamedRateWindow) -> String? {
        self.antigravityQuotaFamily(id: row.id, minutes: row.window.windowMinutes)
    }

    /// A saved family can outlive either bucket. Never borrow the missing lane from another family.
    static func antigravityIconWindows(snapshot: UsageSnapshot, selectedID: String) -> ProviderUsageWindowPair {
        let rows = self.antigravityQuotaSummaryRows(snapshot: snapshot)
        let family = self.antigravityQuotaFamily(id: selectedID, minutes: 300)
            ?? self.antigravityQuotaFamily(id: selectedID, minutes: 10080)

        func window(minutes: Int) -> RateWindow? {
            let matches = rows.filter { $0.window.windowMinutes == minutes }
            let row = matches.first { $0.id == selectedID } ?? matches.first {
                family != nil && self.antigravityQuotaFamily(for: $0) == family
            }
            guard let row, row.usageKnown, row.window.usedPercent.isFinite else { return nil }
            return row.window.measured
        }

        return ProviderUsageWindowPair(primary: window(minutes: 300), secondary: window(minutes: 10080))
    }

    private static func antigravityQuotaFamily(id: String, minutes: Int?) -> String? {
        let suffix = id.dropFirst(Self.antigravityQuotaSummaryWindowIDPrefix.count)
        var normalizedSuffix = suffix
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if normalizedSuffix.hasSuffix(" limit") {
            normalizedSuffix.removeLast(" limit".count)
        }
        let cadenceSuffixes: [String]
        switch minutes {
        case 300:
            cadenceSuffixes = ["-session", "-5h", "-5-hour", "-five hour", "-five-hour"]
        case 10080:
            cadenceSuffixes = ["-weekly"]
        default:
            return nil
        }

        guard let cadenceSuffix = cadenceSuffixes.first(where: normalizedSuffix.hasSuffix) else {
            return nil
        }
        let family = normalizedSuffix
            .dropLast(cadenceSuffix.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !family.isEmpty,
              family.first != "-",
              family.last != "-",
              family.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." })
        else {
            return nil
        }
        return family
    }

    /// The Claude spend-limit window when the account only exposes an enterprise/extra-usage spend limit
    /// and has no real session/weekly quota lanes (`primary` nil or an explicitly marked placeholder). Lets the
    /// automatic and combined metrics surface the spend limit instead of an empty
    /// or 0% placeholder lane. Returns nil for accounts that expose genuine quota lanes.
    static func claudeSpendLimitWindow(snapshot: UsageSnapshot) -> RateWindow? {
        guard snapshot.primary == nil || snapshot.primary?.isSyntheticPlaceholder == true,
              snapshot.secondary == nil, snapshot.tertiary == nil,
              snapshot.claudeScopedWeeklyWindow == nil
        else { return nil }
        return snapshot.claudeMonthlySpendWindow?.window
    }
}
