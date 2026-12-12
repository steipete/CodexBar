import Charts
import CodexBarCore
import SwiftUI

@MainActor
struct UsageBreakdownChartMenuView: View {
    enum PresentationState: Equatable {
        case empty
        case totalsOnly
        case chart
    }

    private struct Point: Identifiable {
        let id: String
        let date: Date
        let service: String
        let creditsUsed: Double

        init(date: Date, service: String, creditsUsed: Double) {
            self.date = date
            self.service = service
            self.creditsUsed = creditsUsed
            self.id = "\(service)-\(Int(date.timeIntervalSince1970))- \(creditsUsed)"
        }
    }

    private let breakdown: [OpenAIDashboardDailyBreakdown]
    private let now: Date
    private let calendar: Calendar
    private let width: CGFloat
    @State private var selectedDayKey: String?

    init(
        breakdown: [OpenAIDashboardDailyBreakdown],
        now: Date = Date(),
        calendar: Calendar = .current,
        width: CGFloat)
    {
        self.breakdown = breakdown
        self.now = now
        self.calendar = calendar
        self.width = width
    }

    var body: some View {
        let summary = OpenAIDashboardDailyBreakdown.recentUsageSummary(
            from: self.breakdown,
            now: self.now,
            calendar: self.calendar)
        let model = Self.makeModel(from: summary.daily)
        let presentationState = Self.presentationState(
            hasSummary: !summary.daily.isEmpty,
            hasChartPoints: !model.points.isEmpty)
        VStack(alignment: .leading, spacing: 10) {
            if presentationState != .empty {
                HStack(alignment: .firstTextBaseline) {
                    self.summaryMetric(title: L("Today"), credits: summary.todayCredits)
                    Spacer(minLength: 12)
                    self.summaryMetric(
                        title: String(format: L("Last %d days"), summary.historyDays),
                        credits: summary.totalCredits)
                }
            }

            if presentationState == .empty {
                Text(L("No usage breakdown data."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L("No usage breakdown data available."))
            } else if presentationState == .chart {
                Chart {
                    ForEach(model.points) { point in
                        BarMark(
                            x: .value(L("Day"), point.date, unit: .day),
                            y: .value(L("Credits used"), point.creditsUsed),
                            width: .ratio(ChartBarHoverSelection.barWidthRatio))
                            .foregroundStyle(by: .value(L("Service"), point.service))
                    }
                    if let peak = model.peakPoint {
                        let capStart = max(peak.creditsUsed - model.maxCreditsUsed * 0.05, 0)
                        BarMark(
                            x: .value(L("Day"), peak.date, unit: .day),
                            yStart: .value(L("Cap start"), capStart),
                            yEnd: .value(L("Cap end"), peak.creditsUsed),
                            width: .ratio(ChartBarHoverSelection.barWidthRatio))
                            .foregroundStyle(Color(nsColor: .systemYellow))
                    }
                }
                .chartForegroundStyleScale(domain: model.services, range: model.serviceColors)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: model.axisDates) { value in
                        AxisGridLine().foregroundStyle(Color.clear)
                        AxisTick().foregroundStyle(Color.clear)
                        if let date = value.as(Date.self) {
                            AxisValueLabel(anchor: ChartAxisLabelLayout.barCenteredAnchor) {
                                ChartAxisLabelLayout.dateLabel(
                                    Text(date, format: .dateTime.month(.abbreviated).day()))
                            }
                        }
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 130)
                .accessibilityLabel(L("Usage breakdown chart"))
                .accessibilityValue(
                    model.points.isEmpty
                        ? L("No data")
                        : String(
                            format: L("%d days of usage data across %d services"),
                            model.points.count,
                            model.services.count))
                .chartOverlay { proxy in
                    DailyBarChartOverlay(
                        proxy: proxy,
                        dates: model.selectableDayDates,
                        selectedKey: self.$selectedDayKey)
                }

                DailyBarChartDetailLines(detail: DailyBarChartDetailLines.detailLines(
                    dayKey: self.selectedDayKey,
                    breakdownByDayKey: model.breakdownByDayKey,
                    primary: { "\($0): \($1)" }))

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)],
                    alignment: .leading,
                    spacing: 6)
                {
                    ForEach(model.services, id: \.self) { service in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(model.color(for: service))
                                .frame(width: 7, height: 7)
                            Text(service)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minWidth: self.width, maxWidth: .infinity, alignment: .leading)
    }

    static func presentationState(hasSummary: Bool, hasChartPoints: Bool) -> PresentationState {
        if hasChartPoints {
            return .chart
        }
        if hasSummary {
            return .totalsOnly
        }
        return .empty
    }

    private struct Model {
        let points: [Point]
        let breakdownByDayKey: [String: OpenAIDashboardDailyBreakdown]
        let selectableDayDates: [(key: String, date: Date)]
        let peakPoint: (date: Date, creditsUsed: Double)?
        let services: [String]
        let serviceColors: [Color]
        let axisDates: [Date]
        let maxCreditsUsed: Double

        func color(for service: String) -> Color {
            guard let idx = self.services.firstIndex(of: service), idx < self.serviceColors.count else {
                return .secondary
            }
            return self.serviceColors[idx]
        }
    }

    private func summaryMetric(title: String, credits: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(Self.creditsString(credits))
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private static func creditsString(_ credits: Double?) -> String {
        guard let credits, credits.isFinite else { return "—" }
        let value = credits.formatted(.number.precision(.fractionLength(0...2)))
        return "\(value) \(L("credits"))"
    }

    private static func makeModel(from breakdown: [OpenAIDashboardDailyBreakdown]) -> Model {
        let sorted = OpenAIDashboardDailyBreakdown.removingSkillUsageServices(from: breakdown)
            .sorted { lhs, rhs in lhs.day < rhs.day }

        var points: [Point] = []
        points.reserveCapacity(sorted.count * 2)

        var breakdownByDayKey: [String: OpenAIDashboardDailyBreakdown] = [:]
        breakdownByDayKey.reserveCapacity(sorted.count)

        var selectableDayDates: [(key: String, date: Date)] = []
        selectableDayDates.reserveCapacity(sorted.count)

        var peak: (date: Date, creditsUsed: Double)?
        var maxCreditsUsed: Double = 0

        for day in sorted {
            guard let date = DailyBarChartDetailLines.dateFromDayKey(day.day) else { continue }
            breakdownByDayKey[day.day] = day
            if day.totalCreditsUsed > 0 {
                if let cur = peak {
                    if day.totalCreditsUsed > cur.creditsUsed {
                        peak = (date, day.totalCreditsUsed)
                    }
                } else {
                    peak = (date, day.totalCreditsUsed)
                }
                maxCreditsUsed = max(maxCreditsUsed, day.totalCreditsUsed)
            }
            var addedSelectable = false
            for service in day.services where service.creditsUsed > 0 {
                points.append(Point(date: date, service: service.service, creditsUsed: service.creditsUsed))
                if !addedSelectable {
                    selectableDayDates.append((key: day.day, date: date))
                    addedSelectable = true
                }
            }
        }

        let services = Self.serviceOrder(from: sorted)
        let colors = services.map { Self.colorForService($0) }
        let axisDates = Self.axisDates(fromSortedDays: sorted)

        return Model(
            points: points,
            breakdownByDayKey: breakdownByDayKey,
            selectableDayDates: selectableDayDates,
            peakPoint: peak,
            services: services,
            serviceColors: colors,
            axisDates: axisDates,
            maxCreditsUsed: maxCreditsUsed)
    }

    private static func serviceOrder(from breakdown: [OpenAIDashboardDailyBreakdown]) -> [String] {
        var totals: [String: Double] = [:]
        for day in breakdown {
            for service in day.services {
                totals[service.service, default: 0] += service.creditsUsed
            }
        }

        return totals
            .sorted { lhs, rhs in
                if lhs.value == rhs.value {
                    return lhs.key < rhs.key
                }
                return lhs.value > rhs.value
            }
            .map(\.key)
    }

    private static func colorForService(_ service: String) -> Color {
        let lower = service.lowercased()
        if lower == "cli" {
            return Color(red: 0.26, green: 0.55, blue: 0.96)
        }
        if lower.contains("github"), lower.contains("review") {
            return Color(red: 0.94, green: 0.53, blue: 0.18)
        }
        let palette: [Color] = [
            Color(red: 0.46, green: 0.75, blue: 0.36),
            Color(red: 0.80, green: 0.45, blue: 0.92),
            Color(red: 0.26, green: 0.78, blue: 0.86),
            Color(red: 0.94, green: 0.74, blue: 0.26),
        ]
        let idx = abs(service.hashValue) % palette.count
        return palette[idx]
    }

    private static func axisDates(fromSortedDays sortedDays: [OpenAIDashboardDailyBreakdown]) -> [Date] {
        guard let first = sortedDays.first, let last = sortedDays.last else { return [] }
        guard let firstDate = DailyBarChartDetailLines.dateFromDayKey(first.day),
              let lastDate = DailyBarChartDetailLines.dateFromDayKey(last.day)
        else {
            return []
        }
        if Calendar.current.isDate(firstDate, inSameDayAs: lastDate) {
            return [firstDate]
        }
        return [firstDate, lastDate]
    }
}
