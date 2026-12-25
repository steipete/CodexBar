import CodexBarCore
import Observation
import SwiftUI

struct OverviewTrendSelection {
    var period: OverviewTokenTrend.Period = .week
    var hovered: Date?
    var pinned: Date?

    var selectedDate: Date? {
        self.hovered ?? self.pinned
    }

    mutating func select(_ period: OverviewTokenTrend.Period) {
        self = Self(period: period)
    }

    mutating func reconcile(with series: OverviewTokenTrend.Series) {
        if let pinned, !series.buckets.contains(where: { $0.date == pinned }) { self.pinned = nil }
        if let hovered, !series.buckets.contains(where: { $0.date == hovered }) { self.hovered = nil }
    }

    mutating func toggle(_ date: Date) {
        self.pinned = self.pinned == date ? nil : date
    }
}

@Observable
@MainActor
final class OverviewTrendSelectionState {
    var selection = OverviewTrendSelection()

    func reconcile(with trend: OverviewTokenTrend) {
        self.selection.reconcile(with: trend.series(self.selection.period))
    }
}

struct OverviewTokenTrendView: View {
    let trend: OverviewTokenTrend
    @State private var ownedSelectionState = OverviewTrendSelectionState()
    private let sharedSelectionState: OverviewTrendSelectionState?

    init(trend: OverviewTokenTrend, selectionState: OverviewTrendSelectionState? = nil) {
        self.trend = trend
        self.sharedSelectionState = selectionState
    }

    private var selectionState: OverviewTrendSelectionState {
        self.sharedSelectionState ?? self.ownedSelectionState
    }

    private var selection: OverviewTrendSelection {
        self.selectionState.selection
    }

    private var series: OverviewTokenTrend.Series {
        self.trend.series(self.selection.period)
    }

    private var selected: OverviewTokenTrend.Bucket? {
        guard let date = self.selection.selectedDate else { return nil }
        return self.series.buckets.first { $0.date == date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("Tokens"))
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                self.picker
            }
            HStack(spacing: 4) {
                Text(self.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if self.selection.pinned != nil {
                    Button { self.selectionState.selection.pinned = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Clear"))
                }
            }
            .frame(height: 15)
            .contentShape(Rectangle())
            .help(self.coverageHelp)
            .accessibilityHint(self.coverageHelp)
            self.chart
            self.legend
        }
        .monospacedDigit()
        .menuCardInteractiveControl()
        .onChange(of: self.series.buckets.last?.date) {
            self.selectionState.reconcile(with: self.trend)
        }
    }

    private var subtitle: String {
        self.subtitle(for: self.selection)
    }

    private var coverageHelp: String {
        self.coverageHelp(for: self.selection)
    }

    func subtitle(for selection: OverviewTrendSelection) -> String {
        let series = self.trend.series(selection.period)
        if let date = selection.selectedDate, let bucket = series.buckets.first(where: { $0.date == date }) {
            return self.detail(bucket, period: selection.period)
        }
        let range = selection.period == .hours ? self.title(.hours) : L("Last %d days", series.buckets.count)
        if series.total.hasGap { return range + " · " + L("codex_workspaces_partial_data") }
        guard series.total.value != nil else { return L("No data available") }
        return range
    }

    func coverageHelp(for selection: OverviewTrendSelection) -> String {
        let series = self.trend.series(selection.period)
        let selectedBucket = selection.selectedDate.flatMap { date in
            series.buckets.first { $0.date == date }
        }
        let counts = selectedBucket?.counts ?? series.totals
        var notes = counts.indices.compactMap { index -> String? in
            let count = counts[index]
            guard count.partial else { return nil }
            let reason: String = if count.hasDailyOnlyGap, !count.hasMissingGap, !count.hasWindowLimitGap {
                self.dailyOnlyReason
            } else if count.hasWindowLimitGap, !count.hasMissingGap, !count.hasDailyOnlyGap {
                self.windowLimitReason(for: index)
            } else if count.hasGap, count.value == nil {
                L("Unavailable")
            } else if count.hasGap {
                L("codex_workspaces_partial_data")
            } else {
                L("Partial local history · recorded token subtotal")
            }
            return self.name(index) + " · " + reason
        }
        if counts.contains(where: \.hasMissingGap) {
            notes.append(L("Turn on cost tracking or refresh after using a supported provider."))
        }
        return notes.isEmpty ? self.subtitle(for: selection) : notes.joined(separator: "\n")
    }

    private var picker: some View {
        HStack(spacing: 0) {
            ForEach(OverviewTokenTrend.Period.allCases, id: \.self) { period in
                let active = self.selection.period == period
                Button { self.selectionState.selection.select(period) } label: {
                    Text(self.title(period))
                        .font(.caption.weight(active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 37)
                        .frame(height: 20)
                        .background(active ? Color.primary.opacity(0.13) : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.secondary.opacity(0.1), in: Capsule())
    }

    private var chart: some View {
        let buckets = self.series.buckets
        let peak = buckets.compactMap(\.total.value).max() ?? 0
        return VStack(spacing: 4) {
            HStack(spacing: 5) {
                Color.secondary.opacity(0.2).frame(height: 1)
                if peak > 0 {
                    Text(ShareStatsFormatting.compactCount(peak))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .frame(height: 10)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(buckets, id: \.date) { bucket in
                    Button { self.selectionState.selection.toggle(bucket.date) } label: {
                        self.bar(bucket, peak: max(peak, 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(self.detail(bucket))
                    .accessibilityValue(self.breakdown(bucket))
                    .onHover { inside in
                        if inside {
                            self.selectionState.selection.hovered = bucket.date
                        } else if self.selection.hovered == bucket.date {
                            self.selectionState.selection.hovered = nil
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) { Divider() }
            GeometryReader { proxy in
                let width = proxy.size.width / CGFloat(buckets.count)
                ForEach(Array(buckets.enumerated()), id: \.element.date) { index, bucket in
                    if self.selection.period == .week || index % 6 == 3 {
                        Text(self.axisLabel(bucket.date))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: self.selection.period == .week ? width : width * 5)
                            .minimumScaleFactor(0.75)
                            .position(x: width * (CGFloat(index) + 0.5), y: 6)
                    }
                }
            }
            .frame(height: 12)
        }
    }

    private func bar(_ bucket: OverviewTokenTrend.Bucket, peak: Int) -> some View {
        let selected = self.selection.selectedDate
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let total = bucket.total.value, total > 0 {
                VStack(spacing: 0) {
                    ForEach(self.trend.providers.indices.reversed(), id: \.self) { index in
                        let tokens = bucket.counts[index].value ?? 0
                        self.color(index).frame(height: max(2, 64 * CGFloat(total) / CGFloat(peak))
                            * CGFloat(tokens) / CGFloat(total))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
            } else if bucket.total.value == nil {
                Capsule().fill(.tertiary).frame(maxWidth: 7).frame(height: 2).padding(.bottom, 2)
            }
        }
        .frame(maxWidth: 22)
        .opacity(selected == nil || selected == bucket.date ? 1 : 0.4)
        .padding(.horizontal, 1)
        .frame(maxWidth: .infinity)
        .frame(height: 64)
        .overlay(alignment: .bottom) {
            if self.selection.pinned == bucket.date { Color.accentColor.frame(height: 2) }
        }
        .contentShape(Rectangle())
    }

    private var legend: some View {
        let counts = self.selected?.counts ?? self.series.totals
        let total = self.selected?.total ?? self.series.total
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            ForEach(counts.indices, id: \.self) { index in
                self.legendEntry(
                    self.name(index),
                    count: counts[index],
                    color: self.color(index),
                    providerIndex: index)
            }
            self.legendEntry(L("Total"), count: total)
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func legendEntry(
        _ label: String,
        count: OverviewTokenTrend.Count,
        color: Color? = nil,
        providerIndex: Int? = nil) -> some View
    {
        HStack(spacing: 5) {
            if let color {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(label).foregroundStyle(color == nil ? .primary : .secondary)
            Spacer(minLength: 0)
            Text(self.text(count)).fixedSize()
        }
        .fontWeight(color == nil ? .semibold : .regular)
        .help(label + " · " + self.exact(count, providerIndex: providerIndex))
    }

    private func color(_ index: Int) -> Color {
        Color(nsColor: SpendChartPalette.color(
            sourceID: self.trend.providers[index].rawValue, provider: self.trend.providers[index], providers: []))
    }

    private func name(_ index: Int) -> String {
        let provider = self.trend.providers[index]
        return provider.firstPartyProvider.map { ProviderDescriptorRegistry.descriptor(for: $0).metadata.displayName }
            ?? provider.rawValue
    }

    private func title(_ period: OverviewTokenTrend.Period) -> String {
        switch period {
        case .hours: "24H"
        case .week: L("7d").uppercased()
        case .month: L("30d").uppercased()
        }
    }

    private func text(_ count: OverviewTokenTrend.Count) -> String {
        guard let value = count.value else { return "—" }
        return (count.partial ? "~" : "") + ShareStatsFormatting.compactCount(value)
    }

    private var dailyOnlyReason: String {
        L("Daily tokens") + " (" + self.title(.week) + " / " + self.title(.month) + ")"
    }

    private func windowLimitReason(for index: Int?) -> String {
        guard let index, let limit = self.trend.providerWindowLimits[index] else {
            return L("Token history")
        }
        if let label = limit.label, !label.isEmpty {
            return L(label)
        }
        if limit.days == 1 {
            return L("Usage history (today)")
        }
        return L("Usage history (%d days)", limit.days)
    }

    private func exact(_ count: OverviewTokenTrend.Count, providerIndex: Int? = nil) -> String {
        guard let value = count.value else {
            if count.hasDailyOnlyGap, !count.hasMissingGap, !count.hasWindowLimitGap { return self.dailyOnlyReason }
            if count.hasWindowLimitGap, !count.hasMissingGap, !count.hasDailyOnlyGap {
                return self.windowLimitReason(for: providerIndex)
            }
            return count.hasGap ? L("Unavailable") : L("No data")
        }
        return (count.partial ? "~" : "") + L("%@ tokens", codexBarLocalizedInteger(value))
    }

    private func detail(
        _ bucket: OverviewTokenTrend.Bucket,
        period: OverviewTokenTrend.Period? = nil) -> String
    {
        let resolvedPeriod = period ?? self.selection.period
        let date = resolvedPeriod == .hours
            ? SpendTrendChartModel.hourText(bucket.date, calendar: self.trend.calendar)
            : spendDashboardLedgerDateText(bucket.date, timeZone: self.trend.calendar.timeZone)
        return date + " · " + self.exact(bucket.total)
    }

    private func breakdown(_ bucket: OverviewTokenTrend.Bucket) -> String {
        bucket.counts.indices.map {
            self.name($0) + " · " + self.exact(bucket.counts[$0], providerIndex: $0)
        }.joined(separator: "\n")
    }

    private func axisLabel(_ date: Date) -> String {
        if self.selection.period == .hours {
            return SpendTrendChartModel.clockText(date, calendar: self.trend.calendar)
        }
        var style = self.selection.period == .week
            ? Date.FormatStyle.dateTime.weekday(.abbreviated) : Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = self.trend.calendar.timeZone
        style.locale = codexBarLocalizedLocale()
        return date.formatted(style)
    }
}
