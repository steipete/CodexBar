import AppKit
import SwiftUI
import Testing
@testable import CodexBar

@MainActor
struct InlineUsageDashboardLayoutTests {
    @Test(arguments: AppLanguage.allCases.filter { $0 != .system })
    func `localized statistic headings reserve their full wrapped height`(language: AppLanguage) {
        CodexBarLocalizationOverride.$appLanguage.withValue(language.rawValue) {
            let title = L("Estimated: %@", L("%@ tokens", L("Current window")))
            let columnWidth: CGFloat = 130
            let proposal = CGSize(width: columnWidth, height: .greatestFiniteMagnitude)
            let fullTitleHeight = NSHostingController(rootView: Text(title).font(.caption2)
                .fixedSize(horizontal: false, vertical: true)).sizeThatFits(in: proposal).height
            let shortTitleHeight = NSHostingController(rootView: Text("X").font(.caption2))
                .sizeThatFits(in: proposal).height
            let dashboardProposal = CGSize(width: columnWidth * 2 + 8, height: .greatestFiniteMagnitude)
            let shortHeight = NSHostingController(rootView: InlineUsageDashboardContent(model: Self.model(title: "X")))
                .sizeThatFits(in: dashboardProposal).height
            let fullHeight = NSHostingController(rootView: InlineUsageDashboardContent(model: Self.model(title: title)))
                .sizeThatFits(in: dashboardProposal).height

            #expect(
                fullHeight - shortHeight >= fullTitleHeight - shortTitleHeight - 1,
                "\(language.rawValue): the heading must fit without truncation")
            if language == .english {
                #expect(fullTitleHeight > shortTitleHeight)
            }
        }
    }

    @Test
    func `render synthetic statistics proof when requested`() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_MENU_CARD_PROOF_DIR"] else { return }
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let title = L("Estimated: %@", L("%@ tokens", L("Current window")))
            let content = VStack(alignment: .leading, spacing: 12) {
                Text("Codex statistics · synthetic").font(.headline)
                InlineUsageDashboardContent(model: Self.model(title: title))
            }
            .padding(14)
            .frame(width: 296)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("statistics.png"))
        }
    }

    @Test
    func `five KPI dashboard measures strictly taller than four KPI dashboard at height one`() {
        let width: CGFloat = 296
        let detailLines = [
            "Top model: claude-sonnet-4",
            "30d requests: 456 requests",
            "Estimated from local logs",
        ]
        let fourKPIs: [InlineUsageDashboardModel.KPI] = [
            .init(title: "Today", value: "$1.23", emphasis: true),
            .init(title: "30d cost", value: "$45.67", emphasis: false),
            .init(title: "30d tokens", value: "12.3M", emphasis: false),
            .init(title: "Requests", value: "456", emphasis: false),
        ]
        var fiveKPIs = fourKPIs
        fiveKPIs.insert(.init(title: "Metered", value: "$12.34", emphasis: true), at: 0)

        let fourView = InlineUsageDashboardContent(
            model: Self.model(kpis: fourKPIs, detailLines: detailLines),
            showsChart: false)
            .frame(width: width, alignment: .leading)
        let fiveView = InlineUsageDashboardContent(
            model: Self.model(kpis: fiveKPIs, detailLines: detailLines),
            showsChart: false)
            .frame(width: width, alignment: .leading)
        let fiveWithoutDetailsView = InlineUsageDashboardContent(
            model: Self.model(kpis: fiveKPIs, detailLines: []),
            showsChart: false)
            .frame(width: width, alignment: .leading)

        let fourMeasured = MenuHostingView(rootView: fourView).measuredFittingHeight(width: width)
        let fiveMeasured = MenuHostingView(rootView: fiveView).measuredFittingHeight(width: width)
        let fiveWithoutDetailsMeasured = MenuHostingView(rootView: fiveWithoutDetailsView)
            .measuredFittingHeight(width: width)
        let fiveIdeal = NSHostingController(rootView: fiveView)
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height

        #expect(fiveMeasured > fourMeasured)
        #expect(fiveMeasured > fiveWithoutDetailsMeasured)
        #expect(abs(fiveMeasured - fiveIdeal) <= 1)
    }

    private static func model(title: String) -> InlineUsageDashboardModel {
        Self.model(
            kpis: [
                .init(title: L("Latest tokens"), value: "1K", emphasis: false),
                .init(title: title, value: "2K", emphasis: false),
            ],
            detailLines: [])
    }

    private static func model(
        kpis: [InlineUsageDashboardModel.KPI],
        detailLines: [String]) -> InlineUsageDashboardModel
    {
        InlineUsageDashboardModel(
            accessibilityLabel: "Synthetic statistics",
            valueStyle: .tokens,
            kpis: kpis,
            points: [],
            detailLines: detailLines)
    }
}
