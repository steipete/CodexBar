import AppKit
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore

extension MenuLayoutScreenshotRenderTests {
    func test_renderMissingParentCostProof() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_FORK_SCREENSHOT_FILE"] else {
            throw XCTSkip("Set CODEXBAR_FORK_SCREENSHOT_FILE to render missing-parent spend.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-07-16T12:00:00Z"))
        var snapshot = CostUsageTokenSnapshot(
            sessionTokens: 20,
            sessionCostUSD: 3,
            last30DaysTokens: 20,
            last30DaysCostUSD: 3,
            historyDays: 90,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            daily: [
                .init(
                    date: "2026-06-06",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: nil,
                    costUSD: nil,
                    modelsUsed: nil,
                    modelBreakdowns: nil,
                    unmeteredRequestCount: 1),
                .init(
                    date: "2026-07-16",
                    inputTokens: 15,
                    outputTokens: 5,
                    totalTokens: 20,
                    costUSD: 3,
                    modelsUsed: ["gpt-5.4"],
                    modelBreakdowns: nil),
            ],
            updatedAt: now)
        snapshot.hasSettledMissingParentGap = true
        let model = SpendDashboardModel.build(
            inputs: [.init(provider: .codex, displayName: "Codex", snapshot: snapshot)],
            requestedDays: 90,
            now: now,
            calendar: calendar)
        let group = try XCTUnwrap(model.groups.first)
        let view = AnyView(VStack(alignment: .leading, spacing: 18) {
            Text("Codex — synthetic missing-parent history").font(.headline)
            SpendDashboardSummary(group: group, onClearSelectedDay: nil)
            SpendDashboardDetailPanel(group: group, hidePersonalInfo: true, selection: .constant(.providers))
        }
        .padding(24).frame(width: 700)
        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.colorScheme, .light)
        .background(Color(nsColor: .windowBackgroundColor)))
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        try XCTUnwrap(Self.pngData(hosting: hosting)).write(to: URL(fileURLWithPath: path))
        let projectSnapshot = CostUsageFetcher.tokenSnapshot(
            from: .init(data: snapshot.daily, summary: CostUsageDailyReport.summary(for: snapshot.daily)),
            now: now,
            historyDays: 90,
            calendar: calendar,
            historyCoverageIsEstablished: false,
            historyScanIsPartial: true,
            hasSettledMissingParentGap: true,
            projects: [.init(
                name: "Fixture project",
                path: nil,
                totalTokens: 20,
                totalCostUSD: 3,
                daily: snapshot.daily,
                modelBreakdowns: nil)])
        let projectModel = SpendDashboardModel.build(
            inputs: [.init(provider: .codex, displayName: "Codex", snapshot: projectSnapshot)],
            requestedDays: 90,
            now: now,
            calendar: calendar)
        let projectGroup = try XCTUnwrap(projectModel.groups.first)
        XCTAssertEqual(projectGroup.projects.first?.totalCost, 3)
        XCTAssertEqual(projectGroup.projects.first?.isLowerBound, true)
        let projectView = AnyView(SpendDashboardDetailPanel(
            group: projectGroup, hidePersonalInfo: false, selection: .constant(.projects))
            .padding(24).frame(width: 700)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.colorScheme, .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        let projectHosting = NSHostingView(rootView: projectView)
        projectHosting.appearance = NSAppearance(named: .aqua)
        try XCTUnwrap(Self.pngData(hosting: projectHosting)).write(
            to: URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("projects.png"))
    }
}
