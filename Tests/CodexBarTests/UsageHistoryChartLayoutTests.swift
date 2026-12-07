import Foundation
import Testing
@testable import CodexBarCore
@testable import CodexBarWidget

/// Widget widths are fixed, so a 365-day series cannot keep one bar per day: 3pt of spacing alone
/// would exceed the widget and crush every bar to nothing. These tests pin the adaptive layout and
/// the calendar-span title that replaced point counting.
struct UsageHistoryChartLayoutTests {
    @Test(arguments: [150.0, 260.0, 330.0])
    func `a 365 day series stays readable at every widget width`(width: CGFloat) {
        let layout = UsageHistoryChartLayout(points: Self.points(365, tokens: 10), width: width)
        let used = CGFloat(layout.bars.count) * layout.barWidth
            + CGFloat(max(0, layout.bars.count - 1)) * layout.spacing

        #expect(layout.bars.count >= 1)
        #expect(layout.barWidth >= 2)
        #expect(layout.spacing >= 0)
        #expect(used <= width + 1e-6)
        #expect(layout.cornerRadius >= 0)
        #expect(layout.cornerRadius <= 2.5)
        // The tallest bar is drawn at 100% height, so the scale must come from the rendered bars.
        let scale = UsageChartScale(values: layout.bars.map(\.value))
        let peak = layout.bars.map(\.value).max() ?? 0
        #expect(scale.fraction(for: peak) == 1)
    }

    @Test(arguments: [260.0, 330.0])
    func `a 30 day series keeps one bar per day with visible spacing`(width: CGFloat) {
        let layout = UsageHistoryChartLayout(points: Self.points(30, tokens: 10), width: width)
        let used = CGFloat(layout.bars.count) * layout.barWidth
            + CGFloat(layout.bars.count - 1) * layout.spacing

        #expect(layout.bars.count == 30)
        #expect(layout.spacing > 0)
        #expect(layout.barWidth >= 2)
        #expect(used <= width + 1e-6)
    }

    @Test
    func `bucketing keeps chronological order highlights only the newest bar and preserves the true daily peak`() {
        let values = (0..<365).map { Double($0 + 1) }
        let layout = UsageHistoryChartLayout(values: values, isCostMode: false, width: 260)

        #expect(layout.bars.count < values.count)
        #expect(layout.bars.last?.isMostRecent == true)
        #expect(layout.bars.dropLast().allSatisfy { !$0.isMostRecent })
        #expect(layout.bars.allSatisfy { $0.value > 0 })
        // Monotonic daily values remain monotonically non-decreasing after peak bucketing, and the peak is exact.
        for index in 1..<layout.bars.count {
            #expect(layout.bars[index].value >= layout.bars[index - 1].value)
        }
        #expect(layout.bars.map(\.value).max() == 365)
    }

    @Test
    func `uniform stride bucketing aligns to the newest day and prevents sawtooth on constant usage`() {
        // Ten points at width 12 (max 6 bars): uniform stride 2 -> 5 equal-width 2-day buckets [1..2]..[9..10].
        let layout = UsageHistoryChartLayout(
            values: (1...10).map { Double($0) },
            isCostMode: false,
            width: 12)

        #expect(layout.bars.count == 5)
        #expect(layout.barWidth >= 2)
        #expect(layout.bars.map(\.value) == [2, 4, 6, 8, 10])
        #expect(layout.bars.last?.isMostRecent == true)

        // Constant $10/day over 365 days must stay flat and report the exact same $10 peak at every widget width.
        let constant = Array(repeating: 10.0, count: 365)
        var spiked = constant
        spiked[123] = 100.0
        for width in [150.0, 260.0, 330.0] as [CGFloat] {
            let flatLayout = UsageHistoryChartLayout(values: constant, isCostMode: true, width: width)
            #expect(flatLayout.bars.allSatisfy { $0.value == 10.0 })
            #expect(UsageChartScale(values: flatLayout.bars.map(\.value)).maximum == 10.0)

            let spikeLayout = UsageHistoryChartLayout(values: spiked, isCostMode: true, width: width)
            #expect(UsageChartScale(values: spikeLayout.bars.map(\.value)).maximum == 100.0)
        }
    }

    @Test
    func `degenerate inputs never produce negative or non finite geometry`() {
        let empty = UsageHistoryChartLayout(points: [], width: 260)
        #expect(empty.bars.isEmpty)
        #expect(empty.barWidth == 0)
        #expect(empty.spacing == 0)

        let single = UsageHistoryChartLayout(points: Self.points(1, tokens: 4), width: 260)
        #expect(single.bars.count == 1)
        #expect(single.spacing == 0)
        #expect(single.barWidth == 260)

        let zeroWidth = UsageHistoryChartLayout(points: Self.points(365, tokens: 10), width: 0)
        #expect(zeroWidth.bars.count == 1)
        #expect(zeroWidth.barWidth == 0)
        #expect(zeroWidth.spacing == 0)

        let allZero = UsageHistoryChartLayout(points: Self.points(90, tokens: 0), width: 260)
        #expect(allZero.bars.allSatisfy { $0.value == 0 })
        #expect(allZero.barWidth >= 2)

        let negative = UsageHistoryChartLayout(values: [-5, .nan, .infinity, 3], isCostMode: false, width: 260)
        #expect(negative.bars.allSatisfy { $0.value.isFinite && $0.value >= 0 })
    }

    @Test
    func `a nullable cost keeps the chart in token mode and sums tokens`() {
        let points = [
            WidgetSnapshot.DailyUsagePoint(dayKey: "2026-07-14", totalTokens: 100, costUSD: 1),
            WidgetSnapshot.DailyUsagePoint(dayKey: "2026-07-15", totalTokens: 200, costUSD: nil),
            WidgetSnapshot.DailyUsagePoint(dayKey: "2026-07-16", totalTokens: 300, costUSD: 2),
        ]
        let layout = UsageHistoryChartLayout(points: points, width: 260)

        #expect(layout.isCostMode == false)
        #expect(layout.bars.count == 3)
        #expect(layout.bars.map(\.value) == [100, 200, 300])
        #expect(layout.bars.map(\.value).reduce(0, +) == 600)

        let costPoints = points.map { WidgetSnapshot.DailyUsagePoint(
            dayKey: $0.dayKey,
            totalTokens: $0.totalTokens,
            costUSD: 1.5) }
        let costLayout = UsageHistoryChartLayout(points: costPoints, width: 260)
        #expect(costLayout.isCostMode)
        #expect(costLayout.bars.map(\.value) == [1.5, 1.5, 1.5])
    }

    @Test
    func `title follows the calendar span instead of the point count`() {
        WidgetLocalizationOverride.$language.withValue("en") {
            let sparseYear = Self.sparsePoints(from: "2025-07-17", daySpan: 364, count: 12)
            #expect(UsageHistoryChartCopy.title(points: sparseYear) == "Last 365 days")

            let sparseMonth = Self.sparsePoints(from: "2026-06-17", daySpan: 29, count: 5)
            #expect(UsageHistoryChartCopy.title(points: sparseMonth) == "Last 30 days")

            #expect(UsageHistoryChartCopy.title(points: Self.points(1, tokens: 1)) == "Daily usage")
            #expect(UsageHistoryChartCopy.title(points: []) == "Daily usage")
            #expect(UsageHistoryChartCopy.title(points: [
                WidgetSnapshot.DailyUsagePoint(dayKey: "not-a-day", totalTokens: 1, costUSD: nil),
                WidgetSnapshot.DailyUsagePoint(dayKey: "2026-13-45", totalTokens: 1, costUSD: nil),
            ]) == "Daily usage")
        }
    }

    /// Unsorted sparse points still describe the full span they cover.
    private static func sparsePoints(from start: String, daySpan: Int, count: Int) -> [WidgetSnapshot
        .DailyUsagePoint]
    {
        guard let first = UsageHistoryChartCopy.day(start), count > 0 else { return [] }
        return (0..<count).map { index in
            let offset = count == 1 ? 0 : Int((Double(index) * Double(daySpan) / Double(count - 1)).rounded())
            let date = first.addingTimeInterval(Double(offset) * 86400)
            return WidgetSnapshot.DailyUsagePoint(dayKey: Self.dayKey(date), totalTokens: 10, costUSD: nil)
        }
    }

    private static func points(_ count: Int, tokens: Int) -> [WidgetSnapshot.DailyUsagePoint] {
        let end = Date(timeIntervalSince1970: 1_784_179_200) // 2026-07-16 00:00:00 UTC
        return (0..<count).map { index in
            let date = end.addingTimeInterval(Double(index - count + 1) * 86400)
            return WidgetSnapshot.DailyUsagePoint(dayKey: Self.dayKey(date), totalTokens: tokens, costUSD: nil)
        }
    }

    private static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
