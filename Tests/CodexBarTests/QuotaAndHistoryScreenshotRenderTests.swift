import AppKit
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore
@testable import CodexBarWidget

@MainActor
final class QuotaAndHistoryScreenshotRenderTests: XCTestCase {
    func test_denseHistoryKeepsVisibleBars() throws {
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let start = try XCTUnwrap(CostUsageLocalDay.date(fromKey: "2025-07-17", calendar: calendar))
        let points = (0..<365).map { index in
            WidgetSnapshot.DailyUsagePoint(
                dayKey: CostUsageLocalDay.key(
                    from: start.addingTimeInterval(Double(index) * 86400),
                    calendar: calendar),
                totalTokens: nil,
                costUSD: index == 250 ? 100 : index == 364 ? 25 : 10)
        }
        for width: CGFloat in [155, 300] {
            let view = UsageHistoryChart(points: points, color: .blue, currencyCode: "USD")
                .frame(width: width, height: 110)
                .padding(12)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            let image = try self.render(view, name: "dense-history-\(Int(width))")
            let coloredColumns = (0..<image.pixelsWide).filter { x in
                (0..<image.pixelsHigh).contains { y in
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return color.blueComponent > color.redComponent + 0.2
                        && color.blueComponent > color.greenComponent + 0.1
                }
            }
            XCTAssertGreaterThan(coloredColumns.count, image.pixelsWide / 2, "Dense history must paint visible bars")
        }
    }

    func test_renderEnabledGeminiQuotas() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let definitions: [(String, String, Double, Int)] = [
            ("gemini-5h", "Gemini 5-hour", 0, 300),
            ("gemini-weekly", "Gemini weekly", 0, 10080),
            ("3p-5h", "Claude/GPT 5-hour", 20, 300),
            ("3p-weekly", "Claude/GPT weekly", 40, 10080),
        ]
        let windows = definitions.map { id, title, used, minutes in
            NamedRateWindow(id: "antigravity-quota-summary-\(id)", title: title, window: RateWindow(
                usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil))
        }
        let model = try self.model(
            provider: .antigravity,
            snapshot: UsageSnapshot(primary: nil, secondary: nil, extraRateWindows: windows, updatedAt: now))
            .applyingUsageItemVisibility(hiddenItemIDs: [
                .metric("antigravity-quota-summary-3p-5h"), .metric("antigravity-quota-summary-3p-weekly"),
            ])
        _ = try self.render(
            UsageMenuCardView(model: model, width: 360)
                .padding(12).frame(width: 384).background(Color.white),
            name: "enabled-gemini")
        XCTAssertEqual(model.metrics.map(\.percent), [100, 100])
    }

    func test_rollingSelectionRendersOnlyItsOwnCosts() throws {
        let calendar = CostUsageBucketTimeZone.calendar(identifier: "UTC")
        let now = try XCTUnwrap(CostUsageLocalDay.date(fromKey: "2026-02-02", calendar: calendar))
        let rows = [("2026-01-01", 100.0), ("2026-02-02", 4.0)].map { day, cost in
            CostUsageDailyReport.Entry(
                date: day,
                inputTokens: nil,
                outputTokens: nil,
                totalTokens: nil,
                costUSD: cost,
                modelsUsed: nil,
                modelBreakdowns: nil)
        }
        let source = CostUsageFetcher.tokenSnapshot(
            from: .init(data: rows, summary: nil),
            now: now,
            historyDays: 90,
            calendar: calendar,
            historyLabel: "Billing cycle")
        let selected = source.selecting(.rolling(days: 7), now: now, calendar: calendar)
        for (name, snapshot) in [("before", source), ("after", selected)] {
            let view = CostHistoryChartMenuView(
                provider: .openai,
                daily: snapshot.daily,
                totalCostUSD: snapshot.last30DaysCostUSD,
                historyDays: snapshot.historyDays,
                windowLabel: snapshot.historyLabel,
                hidePersonalInfo: true,
                width: 320)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.timeZone, calendar.timeZone)
                .environment(\.colorScheme, .light)
                .background(Color.white)
            _ = try self.render(view, name: "rolling-cost-\(name)")
        }
        XCTAssertEqual(selected.last30DaysCostUSD, 4)
    }

    func test_denseBarGroupingPreservesBaselineAndPeak() {
        var values = Array(repeating: 10.0, count: 365)
        XCTAssertTrue(UsageHistoryChart.barValues(values, width: 155).allSatisfy { $0 == 10 })
        values[250] = 100
        values[364] = 25
        for width: CGFloat in [155, 300] {
            let bars = UsageHistoryChart.barValues(values, width: width)
            XCTAssertLessThanOrEqual(CGFloat(bars.count) * 2, width)
            XCTAssertEqual(bars.max(), 100)
            XCTAssertEqual(bars.last, 25)
        }
    }

    func test_renderClaudeOrganizationFallback() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let before = UsageSnapshot(primary: nil, secondary: nil, updatedAt: now)
        let after = UsageSnapshot(
            primary: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 34, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            updatedAt: now,
            identity: .init(
                providerID: .claude,
                accountEmail: nil,
                accountOrganization: "Synthetic Team",
                loginMethod: "Claude Team"))
        for (name, snapshot) in [("before", before), ("after", after)] {
            let model = try self.model(provider: .claude, snapshot: snapshot)
            _ = try self.render(
                UsageMenuCardView(model: model, width: 360)
                    .padding(12).frame(width: 384).background(Color.white),
                name: "claude-organization-\(name)")
        }
        XCTAssertEqual(try self.model(provider: .claude, snapshot: after).metrics.map(\.percent), [88, 66])
    }

    private func model(provider: UsageProvider, snapshot: UsageSnapshot) throws -> UsageMenuCardView.Model {
        try UsageMenuCardView.Model.make(.init(
            provider: provider,
            metadata: XCTUnwrap(ProviderDefaults.metadata[provider]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: snapshot.updatedAt))
    }

    private func render(_ view: some View, name: String) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        let data = try XCTUnwrap(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        if let path = ProcessInfo.processInfo.environment["CODEXBAR_QUOTA_HISTORY_PROOF_DIR"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(name).png"))
        }
        return try XCTUnwrap(NSBitmapImageRep(data: data))
    }
}
