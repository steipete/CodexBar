import CodexBarCore
import SwiftUI
import WidgetKit

extension WidgetTileSize {
    init(family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .small
        case .systemMedium: self = .medium
        default: self = .large
        }
    }
}

private struct PinnedProviderTile<Content: View>: View {
    let provider: UsageProvider
    let snapshot: WidgetSnapshot
    @ViewBuilder let content: (WidgetSnapshot.ProviderEntry) -> Content

    var body: some View {
        Group {
            if let entry = self.snapshot.entries.first(where: { $0.provider == self.provider.instanceID }) {
                self.content(entry)
            } else {
                WidgetEmptyState(message: WidgetEmptyStateCopy.message(
                    provider: self.provider, snapshot: self.snapshot))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct CodexBarUsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CodexBarWidgetEntry

    var body: some View {
        let size = WidgetTileSize(family: self.family)
        PinnedProviderTile(provider: self.entry.provider, snapshot: self.entry.snapshot) { entry in
            UsageTile(entry: entry, size: size) {
                TileHeader(provider: entry.provider, updatedAt: entry.updatedAt, size: size)
            }
        }
        .environment(\.widgetUsageShowsUsed, self.entry.snapshot.usageBarsShowUsed)
    }
}

struct CodexBarHistoryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CodexBarWidgetEntry

    var body: some View {
        PinnedProviderTile(provider: self.entry.provider, snapshot: self.entry.snapshot) { entry in
            HistoryView(entry: entry, isLarge: self.family == .systemLarge)
        }
    }
}

struct CodexBarCompactWidgetView: View {
    let entry: CodexBarCompactEntry

    var body: some View {
        PinnedProviderTile(provider: self.entry.provider, snapshot: self.entry.snapshot) { entry in
            CompactMetricView(entry: entry, metric: self.entry.metric)
        }
    }
}

struct CodexBarSwitcherWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CodexBarSwitcherEntry

    var body: some View {
        let providerEntry = self.entry.snapshot.entries.first { $0.provider == self.entry.provider.instanceID }
        let size = WidgetTileSize(family: self.family)
        Group {
            if let providerEntry {
                UsageTile(entry: providerEntry, size: size) {
                    self.header(updatedAt: providerEntry.updatedAt, size: size)
                }
            } else {
                VStack(alignment: .leading, spacing: WidgetLayout.sectionSpacing) {
                    self.header(updatedAt: Date(), size: size)
                    WidgetEmptyState(message: WidgetEmptyStateCopy.switcherMessage(
                        provider: self.entry.provider,
                        snapshot: self.entry.snapshot))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(.fill.tertiary, for: .widget)
        .environment(\.widgetUsageShowsUsed, self.entry.snapshot.usageBarsShowUsed)
    }

    private func header(updatedAt: Date, size: WidgetTileSize) -> some View {
        ProviderPagerHeader(
            providers: self.entry.availableProviders,
            selected: self.entry.provider,
            updatedAt: updatedAt,
            size: size)
    }
}

private struct CompactMetricView: View {
    let entry: WidgetSnapshot.ProviderEntry
    let metric: CompactMetric

    var body: some View {
        let display = CompactMetricFormatter.display(for: self.entry, metric: self.metric)
        VStack(alignment: .leading, spacing: WidgetLayout.sectionSpacing) {
            TileHeader(provider: self.entry.provider, updatedAt: self.entry.updatedAt, size: .small)
            Spacer(minLength: 0)
            HeroBlock(
                value: display.value,
                caption: WidgetFormat.tokenRowTitle(
                    display.label,
                    summary: self.metric == .credits ? nil : self.entry.tokenUsage,
                    entryUpdatedAt: self.entry.updatedAt),
                detail: (display.detail ?? CompactMetricFormatter.unavailableDetail(
                    value: display.value,
                    entry: self.entry))
                    .map { Text($0) },
                numberSize: WidgetLayout.compactMetricNumberSize)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct CompactMetricDisplay: Equatable {
    let value: String
    let label: String
    let detail: String?
}

enum CompactMetricFormatter {
    static func display(for entry: WidgetSnapshot.ProviderEntry, metric: CompactMetric) -> CompactMetricDisplay {
        switch metric {
        case .credits:
            let balance = WidgetFallbackHero.balance(for: entry)
            return CompactMetricDisplay(
                value: balance?.value ?? WidgetFormat.unavailable,
                label: balance?.caption ?? W("Credits left"),
                detail: nil)
        case .todayCost, .last30DaysCost:
            let today = metric == .todayCost
            guard let token = entry.tokenUsage else {
                return CompactMetricDisplay(
                    value: WidgetFormat.unavailable, label: today ? W("Today cost") : W("30d cost"), detail: nil)
            }
            let cost = today ? token.sessionCostUSD : token.last30DaysCostUSD
            let tokens = today ? token.sessionTokens : token.last30DaysTokens
            let label = today ? token.sessionLabel : token.last30DaysLabel
            return CompactMetricDisplay(
                value: cost.map { WidgetFormat.currency($0, code: token.currencyCode) } ?? WidgetFormat.unavailable,
                label: self.costMetricLabel(label, provider: entry.provider),
                detail: tokens.map(WidgetFormat.tokenCount))
        }
    }

    /// A tile pinned to a metric its provider never reports would otherwise be a blank square. Name
    /// the provider so the reason is obvious and the widget can be reconfigured.
    static func unavailableDetail(value: String, entry: WidgetSnapshot.ProviderEntry) -> String? {
        guard value == WidgetFormat.unavailable else { return nil }
        return W("Not reported by %@", ProviderTitle.text(forInstance: entry.provider))
    }

    static func costMetricLabel(_ label: String, provider: ProviderInstanceID) -> String {
        // Provider-specific by design: old Codex widget timelines lack the API-estimate billing disclaimer.
        guard provider == .codex else { return W("%@ cost", self.localizedPeriod(label)) }
        // Snapshots written by older app versions contain the English estimate suffix.
        // Keep its meaning while translating the period and billing disclaimer together.
        let suffix = " API est. · not billed"
        if label.hasSuffix(suffix) {
            return W("%@ API est. · not billed", self.localizedPeriod(String(label.dropLast(suffix.count))))
        }
        let shortSuffix = " API est."
        if label.hasSuffix(shortSuffix) {
            return W("%@ %@", self.localizedPeriod(String(label.dropLast(shortSuffix.count))), W("API est."))
        }
        guard !label.contains(W("API est.")) else { return label }
        return W("%@ API est. · not billed", self.localizedPeriod(label))
    }

    private static func localizedPeriod(_ label: String) -> String {
        if label.hasSuffix("d"), let days = Int(label.dropLast()) {
            return W("%dd", days)
        }
        return W(label)
    }
}

enum WidgetEmptyStateCopy {
    static func message(provider: UsageProvider, snapshot: WidgetSnapshot) -> String {
        guard !snapshot.enabledProviders.isEmpty else {
            return W("Enable a provider in CodexBar → Settings → Providers.")
        }
        guard !snapshot.enabledProviders.contains(provider.instanceID) else { return W("No data") }
        let name = ProviderTitle.text(for: provider)
        return W("%@ is unavailable. Edit the widget to choose a provider.", name)
    }

    static func switcherMessage(provider: UsageProvider, snapshot: WidgetSnapshot) -> String {
        snapshot.enabledProviders.contains(provider.instanceID)
            ? W("No data") : W("Enable a provider in CodexBar → Settings → Providers.")
    }
}

struct ProviderPagerHeader: View {
    let providers: [UsageProvider]
    let selected: UsageProvider
    let updatedAt: Date
    let size: WidgetTileSize

    var body: some View {
        let pager = ProviderPager.make(providers: self.providers, selected: self.selected)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                ProviderMark(provider: self.selected, size: self.size.markSize)
                Text(ProviderTitle.text(for: self.selected))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(2)
                if self.size != .small {
                    FreshnessLabel(updatedAt: self.updatedAt)
                        .layoutPriority(0)
                }
                Spacer(minLength: 4)
                if let pager, pager.isPageable {
                    ProviderPagerControls(pager: pager, size: self.size)
                        .layoutPriority(1)
                }
            }
            if self.size == .small {
                FreshnessLabel(updatedAt: self.updatedAt)
            }
        }
    }
}

private struct ProviderPagerControls: View {
    let pager: ProviderPager
    let size: WidgetTileSize

    var body: some View {
        HStack(spacing: 3) {
            if self.size != .small {
                ProviderPageButton(provider: self.pager.previous, symbol: "chevron.left", size: self.size)
                Text(self.pager.positionText)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            ProviderPageButton(provider: self.pager.next, symbol: "chevron.right", size: self.size)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(W("Provider %@", self.pager.positionText)))
    }
}

private struct ProviderPageButton: View {
    @Environment(\.widgetProviderSelectionOverride) private var selectionOverride
    let provider: UsageProvider
    let symbol: String
    let size: WidgetTileSize

    var body: some View {
        if let choice = ProviderChoice(provider: self.provider) {
            Group {
                if let selectionOverride {
                    Button { selectionOverride(self.provider) } label: { self.glyph }
                } else {
                    Button(intent: SwitchWidgetProviderIntent(provider: choice)) { self.glyph }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(ProviderPageButtonLabel.text(for: self.provider)))
        } else {
            self.glyph.opacity(0.4)
        }
    }

    private var glyph: some View {
        let side = self.size.markSize - 2
        return Image(systemName: self.symbol)
            .font(.system(size: side * 0.44, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: side, height: side)
            .background(
                RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
                    .fill(Color.primary.opacity(0.07)))
    }
}

enum ProviderPageButtonLabel {
    static func text(for provider: UsageProvider) -> String {
        W("Switch to %@", ProviderTitle.text(for: provider))
    }
}

struct WidgetUsageRow: Identifiable, Equatable {
    let id: String
    let title: String
    let percentLeft: Double?
    var resetsAt: Date?
    var resetDescription: String?
    /// Non-reset caption shown with the quota, such as Warp's Unlimited monthly plan.
    var detail: String?

    static func smallWidgetRowLimit(for entry: WidgetSnapshot.ProviderEntry) -> Int? {
        self.widgetRowLimit(for: entry, family: .small)
    }

    static func mediumWidgetRowLimit(for entry: WidgetSnapshot.ProviderEntry) -> Int? {
        self.widgetRowLimit(for: entry, family: .medium)
    }

    private static func widgetRowLimit(
        for entry: WidgetSnapshot.ProviderEntry,
        family: ProviderWidgetFamily) -> Int?
    {
        guard let provider = entry.provider.firstPartyProvider else { return nil }
        return ProviderDescriptorRegistry.descriptor(for: provider).presentation.widgetRowLimit(
            rows: entry.usageRows,
            family: family)
    }

    static func rows(
        for entry: WidgetSnapshot.ProviderEntry,
        limit: Int? = nil,
        applyBindingCap: Bool = true,
        now: Date = Date()) -> [WidgetUsageRow]
    {
        // Provider-specific by design: DeepSeek exposes no quota denominator, so a 100% bar would be misleading.
        guard entry.provider != .deepseek else { return [] }
        var rows: [WidgetUsageRow]
        if let usageRows = entry.usageRows {
            let cap = applyBindingCap ? self.weeklyCap(for: entry, rows: usageRows, now: now) : nil
            rows = usageRows.map { row in
                let window = row.window ?? self.legacyCodexRateWindow(for: row.id, entry: entry)
                let blocker = row.id == "session" ? cap : nil
                // Generic slots supply reset metadata only. The row owns its percentage.
                let reset = blocker ?? window ?? self.slotWindow(for: row.id, entry: entry)
                return WidgetUsageRow(
                    id: row.id,
                    title: row.title,
                    percentLeft: blocker?.remainingPercent ?? window?.remainingPercent ?? row.percentLeft,
                    resetsAt: reset?.resetsAt,
                    resetDescription: reset?.resetDescription)
            }
        } else {
            let metadata = entry.provider.firstPartyProvider.flatMap { ProviderDefaults.metadata[$0] }
            var slots = [
                ("primary", metadata?.sessionLabel ?? "Session"),
                ("secondary", metadata?.weeklyLabel ?? "Weekly"),
            ]
            if metadata?.supportsOpus == true {
                slots.append(("tertiary", metadata?.opusLabel ?? "Opus"))
            }
            rows = slots.compactMap { id, title in
                guard let window = self.slotWindow(for: id, entry: entry) else { return nil }
                return WidgetUsageRow(
                    id: id,
                    title: title,
                    percentLeft: window.remainingPercent,
                    resetsAt: window.resetsAt,
                    resetDescription: window.resetDescription)
            }
        }
        if let provider = entry.provider.firstPartyProvider {
            let presentation = ProviderDescriptorRegistry.descriptor(for: provider).presentation.menuCard
            for index in rows.indices where
                (rows[index].id == "primary" && presentation.showsPrimaryBalanceDescription) ||
                (rows[index].id == "secondary" && presentation.showsSecondaryBalanceDescription)
            {
                // Provider-specific by design: Warp's unlimited allowance is a caption, not a reset.
                if provider == .warp, rows[index].id == "primary", rows[index].resetDescription == "Unlimited" {
                    rows[index].detail = W("Unlimited")
                }
                rows[index].resetDescription = nil
            }
            // Provider-specific by design: Kiro bonus credits expire on their date instead of resetting.
            if provider == .kiro, let bonus = rows.firstIndex(where: { $0.id == "secondary" }) {
                rows[bonus].resetsAt = nil
                rows[bonus].resetDescription = nil
            }
        }
        guard let limit else { return rows }
        // Provider-specific by design: Antigravity medium widgets select one constrained row per model family.
        if entry.provider == .antigravity,
           limit >= 2,
           rows.contains(where: { $0.id.hasPrefix("antigravity-quota-summary-") })
        {
            var selected = AntigravityQuotaFamilyVisibility.KnownFamily.allCases.compactMap { family in
                rows.filter {
                    AntigravityQuotaFamilyVisibility.knownFamily(windowID: $0.id, title: $0.title) == family
                }.min(by: self.isMoreConstrained)
            }
            let selectedIDs = Set(selected.map(\.id))
            let fallbackRows = rows.filter { !selectedIDs.contains($0.id) }.sorted(by: self.isMoreConstrained)
            selected.append(contentsOf: fallbackRows.prefix(max(0, limit - selected.count)))
            return selected
        }
        return Array(rows.prefix(max(0, limit)))
    }

    private static func weeklyCap(
        for entry: WidgetSnapshot.ProviderEntry,
        rows: [WidgetSnapshot.WidgetUsageRowSnapshot],
        now: Date) -> RateWindow?
    {
        // Provider-specific by design: Codex weekly exhaustion suppresses its paired legacy session widget row.
        guard entry.provider == .codex,
              let row = rows.first(where: { $0.id == "weekly" }),
              let weekly = row.window ?? self.legacyCodexRateWindow(for: row.id, entry: entry),
              weekly.remainingPercent <= 0,
              weekly.resetsAt.map({ $0 > now }) ?? true else { return nil }
        return weekly
    }

    /// Reset metadata for the slot IDs the generic snapshot writer emits. Deliberately narrow:
    /// provider-specific row IDs carry their own window when the writer has one.
    static func slotWindow(for rowID: String, entry: WidgetSnapshot.ProviderEntry) -> RateWindow? {
        switch rowID {
        case "primary": entry.primary
        case "secondary": entry.secondary
        case "tertiary": entry.tertiary
        default: nil
        }
    }

    private static func legacyCodexRateWindow(
        for rowID: String,
        entry: WidgetSnapshot.ProviderEntry) -> RateWindow?
    {
        // Provider-specific by design: old Codex timelines reconstruct session/weekly windows by duration.
        guard entry.provider == .codex else { return nil }
        let candidates = [(entry.primary, "session"), (entry.secondary, "weekly")]
        for (window, fallbackID) in candidates {
            guard let window else { continue }
            let classifiedID = switch window.windowMinutes {
            case 300: "session"
            case 10080: "weekly"
            default: fallbackID
            }
            if classifiedID == rowID {
                return window
            }
        }
        return nil
    }

    private static func isMoreConstrained(_ lhs: WidgetUsageRow, than rhs: WidgetUsageRow) -> Bool {
        WidgetUsageDisplay.isMoreConstrained(lhs.percentLeft, than: rhs.percentLeft)
    }
}

enum WidgetUsageDisplay {
    static func isMoreConstrained(_ lhs: Double?, than rhs: Double?) -> Bool {
        guard let lhs else { return false }
        guard let rhs else { return true }
        return lhs < rhs
    }

    static func percent(fromRemaining remaining: Double?, showUsed: Bool) -> Double? {
        guard let remaining else { return nil }
        let clamped = max(0, min(100, remaining))
        return showUsed ? 100 - clamped : clamped
    }
}

private struct HistoryView: View {
    let entry: WidgetSnapshot.ProviderEntry
    let isLarge: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: WidgetLayout.sectionSpacing) {
            TileHeader(
                provider: self.entry.provider,
                updatedAt: self.entry.updatedAt,
                size: self.isLarge ? .large : .medium)
            UsageHistoryChart(
                points: self.entry.dailyUsage,
                color: WidgetColors.color(for: self.entry.provider),
                currencyCode: self.entry.tokenUsage?.currencyCode)
                .frame(minHeight: self.isLarge ? 110 : 58, maxHeight: .infinity)
            if let token = entry.tokenUsage {
                VStack(alignment: .leading, spacing: 4) {
                    WidgetSeparator().padding(.bottom, 2)
                    WidgetMetricRow.session(token, compact: false).line(for: self.entry)
                    WidgetMetricRow.history(token).line(for: self.entry)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Daily cost or token history. The chart now labels its peak and its date range, and the most
/// recent day is drawn at full strength so "where am I today" is answerable at a glance.
struct UsageHistoryChart: View {
    let points: [WidgetSnapshot.DailyUsagePoint]
    let color: Color
    let currencyCode: String?

    var body: some View {
        let isCreditsMode = UsageHistoryChartMode.isCreditsMode(self.points)
        let isCostMode = UsageHistoryChartMode.isCostMode(self.points)
        let values = self.points.map { point -> Double in
            if isCreditsMode { return point.credits ?? 0 }
            return isCostMode ? (point.costUSD ?? 0) : Double(point.totalTokens ?? 0)
        }
        let scale = UsageChartScale(values: values)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(UsageHistoryChartCopy.title(dayCount: self.points.count))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let peak = UsageHistoryChartCopy.peak(
                    maximum: scale.maximum,
                    isCostMode: isCostMode,
                    isCreditsMode: isCreditsMode,
                    currencyCode: self.currencyCode)
                {
                    Text(peak)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .allowsTightening(true)
                }
            }
            GeometryReader { geometry in
                let bars = Self.barValues(values, width: geometry.size.width)
                let spacing = min(3, max(
                    0,
                    (geometry.size.width - CGFloat(bars.count) * 2)
                        / CGFloat(max(1, bars.count - 1))))
                HStack(alignment: .bottom, spacing: spacing) {
                    ForEach(bars.indices, id: \.self) { index in
                        let fraction = scale.fraction(for: bars[index])
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(self.color.opacity(index == bars.indices.last ? 1 : 0.55))
                            .frame(maxWidth: .infinity)
                            .frame(height: max(fraction > 0 ? 2 : 0, CGFloat(fraction) * geometry.size.height))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .frame(maxHeight: .infinity)
            WidgetSeparator()
            if let range = UsageHistoryChartCopy.range(points: self.points) {
                HStack(spacing: 4) {
                    Text(range.start)
                    Spacer(minLength: 4)
                    Text(range.end)
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
        }
    }

    /// Dense histories group adjacent days by peak, preserving a flat baseline and the daily peak label.
    /// Align equal-sized groups to the newest day so resizing cannot create alternating bucket sizes.
    static func barValues(_ values: [Double], width: CGFloat) -> [Double] {
        guard !values.isEmpty, width.isFinite, width > 0 else { return [] }
        let capacity = max(1, Int(min(CGFloat(values.count), width / 2)))
        let stride = (values.count + capacity - 1) / capacity
        return Array(Swift.stride(from: values.count, to: 0, by: -stride).map { end in
            values[max(0, end - stride)..<end].max() ?? 0
        }.reversed())
    }
}

enum UsageHistoryChartCopy {
    static func title(dayCount: Int) -> String {
        dayCount > 0 ? W("Last %d days", dayCount) : W("Daily usage")
    }

    static func peak(
        maximum: Double,
        isCostMode: Bool,
        isCreditsMode: Bool = false,
        currencyCode: String?) -> String?
    {
        guard maximum > 0 else { return nil }
        if isCreditsMode { return W("Peak %@", WidgetFormat.credits(maximum.rounded())) }
        if isCostMode {
            guard let currencyCode else { return nil }
            return W(
                "Peak %@",
                UsageFormatter.compactCurrencyString(maximum, currencyCode: currencyCode))
        }
        return W("Peak %@", UsageFormatter.tokenCountString(Int(maximum)))
    }

    static func range(points: [WidgetSnapshot.DailyUsagePoint]) -> (start: String, end: String)? {
        guard let first = points.first?.dayKey,
              let last = points.last?.dayKey,
              let start = WidgetFormat.dayLabel(first),
              let end = WidgetFormat.dayLabel(last),
              start != end
        else { return nil }
        return (start, end)
    }
}

enum UsageHistoryChartMode {
    static func isCreditsMode(_ points: [WidgetSnapshot.DailyUsagePoint]) -> Bool {
        !points.isEmpty && points.allSatisfy { $0.credits != nil }
    }

    static func isCostMode(_ points: [WidgetSnapshot.DailyUsagePoint]) -> Bool {
        !points.isEmpty && points.allSatisfy { $0.costUSD != nil }
    }
}

enum WidgetColors {
    static func color(for instanceID: ProviderInstanceID) -> Color {
        guard let provider = instanceID.firstPartyProvider else { return .secondary }
        // The widget cannot read ~/.codexbar/config.json, so it resolves the user override from the
        // copy the app mirrors into the App Group.
        let color = ProviderAccentColors.sharedOverride(for: instanceID)
            ?? ProviderDescriptorRegistry.descriptor(for: provider).branding.widgetColor
        return Color(red: color.red, green: color.green, blue: color.blue)
    }
}

struct WidgetBalanceLine: Equatable {
    let title: String
    let value: String
}

enum WidgetBalanceFormatter {
    static func providerBalance(for entry: WidgetSnapshot.ProviderEntry) -> WidgetBalanceLine? {
        // Provider-specific by design: these providers publish their widget value through the balance-text field.
        guard entry.provider == .deepseek || entry.provider == .openrouter || entry.provider == .claudeplatform,
              let value = entry.balanceText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else { return nil }
        return WidgetBalanceLine(title: "Balance", value: value)
    }

    static func extraUsageCost(for entry: WidgetSnapshot.ProviderEntry) -> ProviderCostSnapshot? {
        // Provider-specific by design: Devin encodes its extra-usage balance as a named provider-cost period.
        guard entry.provider == .devin,
              let cost = entry.providerCost,
              cost.period == "Extra usage balance"
        else { return nil }
        return cost
    }

    static func extraUsageBalance(for entry: WidgetSnapshot.ProviderEntry) -> WidgetBalanceLine? {
        guard let cost = self.extraUsageCost(for: entry) else { return nil }
        return WidgetBalanceLine(
            title: "Extra usage",
            value: W("%@: %@", W("Balance"), WidgetFormat.currency(cost.used, code: cost.currencyCode)))
    }
}

enum WidgetFormat {
    /// Shown when a provider does not report a figure at all.
    static let unavailable = "—"

    static func percent(_ value: Double?) -> String {
        guard let value else { return self.unavailable }
        return String(format: "%.0f%%", value)
    }

    static func credits(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    static func costAndTokens(cost: Double?, tokens: Int?, currencyCode: String) -> String {
        let costText = cost.map { self.currency($0, code: currencyCode) } ?? self.unavailable
        if let tokens {
            return "\(costText) · \(self.tokenCount(tokens))"
        }
        return costText
    }

    static func currency(_ value: Double, code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? "\(code) \(String(format: "%.2f", value))"
    }

    static func tokenCount(_ value: Int) -> String {
        "\(UsageFormatter.tokenCountString(value)) tokens"
    }

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let dayLabelFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    /// "2026-08-12" to "Aug 12". Returns nil for keys the chart cannot date.
    static func dayLabel(_ dayKey: String) -> String? {
        guard let date = self.dayKeyFormatter.date(from: dayKey) else { return nil }
        return self.dayLabelFormatter.string(from: date)
    }

    /// Suffixes the title with the token snapshot's own age once it lags the entry's
    /// freshness signal past `TokenUsageSummary.staleLagThreshold`.
    static func tokenRowTitle(
        _ base: String,
        summary: WidgetSnapshot.TokenUsageSummary?,
        entryUpdatedAt: Date) -> Text
    {
        guard let summary, summary.isStale(comparedTo: entryUpdatedAt), let updatedAt = summary.updatedAt else {
            return Text(W(base))
        }
        return Text("\(W(base)) · \(WidgetDateText.offset(updatedAt))")
    }
}
