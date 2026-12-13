import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct MuseEstimateScreenshotRenderTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEXBAR_MUSE_ESTIMATE_SCREENSHOT_DIR"] != nil))
    func `render synthetic Muse token history and estimate`() throws {
        let directory = try URL(fileURLWithPath: #require(
            ProcessInfo.processInfo.environment["CODEXBAR_MUSE_ESTIMATE_SCREENSHOT_DIR"]), isDirectory: true)
        let suffix = ProcessInfo.processInfo.environment["CODEXBAR_MUSE_ESTIMATE_PROOF_SUFFIX"] ?? "after"
        let now = Date(timeIntervalSince1970: 1_788_177_600)
        let history = CostUsageTokenSnapshot(
            sessionTokens: 300,
            sessionCostUSD: 1.25,
            last30DaysTokens: 300,
            last30DaysCostUSD: 1.25,
            costProvenance: .listPriceEstimate,
            daily: [.init(
                date: "2026-08-31",
                inputTokens: 200,
                outputTokens: 100,
                totalTokens: 300,
                costUSD: 1.25,
                modelsUsed: nil,
                modelBreakdowns: nil)],
            updatedAt: now)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 20, windowMinutes: 300, resetsAt: now.addingTimeInterval(7200), resetDescription: nil),
            secondary: RateWindow(
                usedPercent: 35,
                windowMinutes: 10080,
                resetsAt: now.addingTimeInterval(86400 * 3),
                resetDescription: nil),
            updatedAt: now)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .muse,
            metadata: #require(ProviderDefaults.metadata[.muse]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: history,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: "Pro"),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: true,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            preferredCurrencyCode: "USD",
            now: now))
        let view = UsageMenuCardView(model: model, width: 320)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .dark)
            .environment(\.displayScale, 2)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("muse-estimate-\(suffix).png"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEXBAR_MUSE_ESTIMATE_SCREENSHOT_DIR"] != nil))
    func `render a synthetic Muse chart with an unpriced model`() throws {
        let directory = try URL(fileURLWithPath: #require(
            ProcessInfo.processInfo.environment["CODEXBAR_MUSE_ESTIMATE_SCREENSHOT_DIR"]), isDirectory: true)
        let suffix = ProcessInfo.processInfo.environment["CODEXBAR_MUSE_ESTIMATE_PROOF_SUFFIX"] ?? "after"
        let entry = CostUsageDailyReport.Entry(
            date: "2026-08-31",
            inputTokens: 350_000,
            outputTokens: 12500,
            totalTokens: 362_500,
            requestCount: 2,
            costUSD: 1.25,
            modelsUsed: nil,
            modelBreakdowns: [
                .init(modelName: "muse-wonder-1.0", costUSD: 1.25, totalTokens: 262_500),
                .init(modelName: "muse-custom-model", costUSD: nil, totalTokens: 100_000),
            ],
            unpricedRequestCount: 1,
            estimatedRequestCount: 1)
        let view = CostHistoryChartMenuView(
            provider: .muse, daily: [entry], totalCostUSD: 1.25, hidePersonalInfo: true, width: 320)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .dark)
            .environment(\.displayScale, 2)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .darkAqua)
        let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent("muse-mixed-chart-\(suffix).png"))
    }
}
