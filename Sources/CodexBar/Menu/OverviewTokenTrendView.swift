import CodexBarCore
import Observation
import SwiftUI

struct OverviewTrendSelection: Equatable {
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
    let selectionState: OverviewTrendSelectionState

    private var selection: OverviewTrendSelection {
        self.selectionState.selection
    }

    private var series: OverviewTokenTrend.Series {
        self.trend.series(self.selection.period)
    }

    private var selected: OverviewTokenTrend.Bucket? {
        self.selectedBucket(for: self.selection)
    }

    private func selectedBucket(for selection: OverviewTrendSelection) -> OverviewTokenTrend.Bucket? {
        guard let date = selection.selectedDate else { return nil }
        return self.trend.series(selection.period).buckets.first { $0.date == date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L("Tracked tokens"))
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                self.picker
            }
            HStack(spacing: 4) {
                Text(self.subtitle(for: self.selection))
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
            .help(L("overview_trend_recorded_help"))
            .accessibilityHint(L("overview_trend_recorded_help"))
            self.chart
            self.legend
        }
        .monospacedDigit()
        .menuCardInteractiveControl()
        .onChange(of: self.series.buckets.last?.date) {
            self.selectionState.reconcile(with: self.trend)
        }
    }

    func subtitle(for selection: OverviewTrendSelection, locale: Locale = codexBarLocalizedLocale()) -> String {
        if let bucket = self.selectedBucket(for: selection) {
            return self.detail(bucket, locale: locale)
        }
        let series = self.trend.series(selection.period)
        let range = self.dateRangeText(for: series, locale: locale)
        guard series.total.value != nil else {
            return "\(range) · \(L("No data"))"
        }
        return "\(range) · \(L("overview_trend_recorded_only"))"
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
                let barHeight = max(2, 64 * CGFloat(total) / CGFloat(peak))
                VStack(spacing: 0) {
                    ForEach(self.trend.providers.indices.reversed(), id: \.self) { index in
                        let tokens = bucket.counts[index].value ?? 0
                        if tokens > 0 {
                            self.color(index).frame(height: barHeight * CGFloat(tokens) / CGFloat(total))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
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
                    color: self.color(index))
            }
            self.legendEntry(L("Total"), count: total)
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func legendEntry(
        _ label: String,
        count: OverviewTokenTrend.Count,
        color: Color? = nil) -> some View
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
        .help("\(label) · \(self.exact(count))")
    }

    private func color(_ index: Int) -> Color {
        Color(nsColor: SpendChartPalette.color(
            sourceID: self.trend.providers[index].rawValue,
            provider: self.trend.providers[index],
            providers: []))
    }

    private func name(_ index: Int) -> String {
        let provider = self.trend.providers[index]
        return provider.firstPartyProvider.map { ProviderDescriptorRegistry.descriptor(for: $0).metadata.displayName }
            ?? provider.rawValue
    }

    private func title(_ period: OverviewTokenTrend.Period) -> String {
        switch period {
        case .week: L("7d").uppercased()
        case .month: L("30d").uppercased()
        }
    }

    func text(_ count: OverviewTokenTrend.Count) -> String {
        guard let value = count.value else { return "—" }
        if count.isLowerBound {
            return "≥" + Self.compactLowerBound(value)
        }
        return ShareStatsFormatting.compactCount(value)
    }

    static func compactLowerBound(_ value: Int, locale: Locale = codexBarLocalizedLocale()) -> String {
        let (divisor, suffix) = switch value {
        case 1_000_000_000...: (1_000_000_000, "B")
        case 1_000_000...: (1_000_000, "M")
        case 1000...: (1000, "K")
        default: (1, "")
        }
        guard divisor > 1 else {
            return value.formatted(.number.locale(locale).grouping(.automatic))
        }
        let digits = value >= divisor * 100 ? 0 : value >= divisor * 10 ? 1 : 2
        let scale = digits == 2 ? 100 : digits == 1 ? 10 : 1
        let step = divisor / scale
        let floored = Decimal(value / step) / Decimal(scale)
        return floored.formatted(
            .number
                .locale(locale)
                .precision(.fractionLength(0...digits))) + suffix
    }

    private func exact(_ count: OverviewTokenTrend.Count) -> String {
        guard let value = count.value else { return L("No data") }
        return (count.isLowerBound ? "≥" : "") + L("%@ tokens", codexBarLocalizedInteger(value))
    }

    private func dateFormatStyle(locale: Locale = codexBarLocalizedLocale()) -> Date.FormatStyle {
        Date.FormatStyle(
            locale: locale,
            calendar: self.trend.calendar,
            timeZone: self.trend.calendar.timeZone)
    }

    private func detail(
        _ bucket: OverviewTokenTrend.Bucket,
        locale: Locale = codexBarLocalizedLocale()) -> String
    {
        let date = bucket.date.formatted(
            self.dateFormatStyle(locale: locale).weekday(.abbreviated).day().month(.abbreviated))
        return "\(date) · \(self.exact(bucket.total))"
    }

    private func breakdown(_ bucket: OverviewTokenTrend.Bucket) -> String {
        bucket.counts.indices.map {
            "\(self.name($0)) · \(self.exact(bucket.counts[$0]))"
        }.joined(separator: "\n")
    }

    private func dateRangeText(
        for series: OverviewTokenTrend.Series,
        locale: Locale = codexBarLocalizedLocale()) -> String
    {
        guard let first = series.buckets.first?.date, let last = series.buckets.last?.date else {
            return L("Last %d days", series.buckets.count)
        }
        let format = self.dateFormatStyle(locale: locale)
            .month(.abbreviated)
            .day()
        if self.trend.calendar.isDate(first, inSameDayAs: last) {
            return first.formatted(format)
        }
        return "\(first.formatted(format)) – \(last.formatted(format))"
    }

    func axisLabel(
        _ date: Date,
        period: OverviewTokenTrend.Period? = nil,
        locale: Locale = codexBarLocalizedLocale()) -> String
    {
        let activePeriod = period ?? self.selection.period
        let style = self.dateFormatStyle(locale: locale)
        return activePeriod == .week
            ? date.formatted(style.weekday(.abbreviated))
            : date.formatted(style.month(.abbreviated).day())
    }
}
