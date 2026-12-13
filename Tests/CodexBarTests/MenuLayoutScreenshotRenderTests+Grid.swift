import AppKit
import SwiftUI
import XCTest
@testable import CodexBar
@testable import CodexBarCore

extension MenuLayoutScreenshotRenderTests {
    func test_renderMergedGridProof() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_GRID_SCREENSHOT_DIR"] else {
            throw XCTSkip("Set CODEXBAR_GRID_SCREENSHOT_DIR to render merged icons.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = MenuBarLayoutRendererTests()
        let renderer = MenuBarLayoutRenderer()
        let providers: [UsageProvider] = [.codex, .claude, .gemini, .cursor]
        let percentages = [18.0, 67.0, 42.0, 100.0]
        for colored in [false, true] {
            let cells = zip(providers, percentages).map { provider, percent in
                (name: provider.rawValue, row: renderer.render(
                    layout: MenuBarLayout(lines: [[.icon, .percent(window: .automatic)]]),
                    data: fixture.data(automaticUsedPercent: percent, provider: provider, accountLabel: nil),
                    icon: ProviderBrandIcon.image(for: provider),
                    options: fixture.options(colorByProvider: colored, forceStackedStyle: true)))
            }
            let before = MenuBarLayoutRenderer.composeStackedProviderRows(
                top: cells[0].row,
                bottom: cells[1].row,
                topProviderName: cells[0].name,
                bottomProviderName: cells[1].name)
            for (name, rendered) in [
                ("stacked-before", before),
                ("grid-three-after", MenuBarLayoutRenderer.composeProviderGrid(Array(cells.prefix(3)), gap: .regular)),
                ("grid-four-after", MenuBarLayoutRenderer.composeProviderGrid(cells, gap: .regular)),
            ] {
                let button = NSButton()
                _ = StatusItemController.applyMenuBarLayoutContent(rendered, for: button, gap: .regular)
                let image = try XCTUnwrap(button.image)
                XCTAssertEqual(image.size.height, 22)
                let view = AnyView(Image(nsImage: image)
                    .foregroundStyle(.primary)
                    .frame(width: 180, height: 24)
                    .padding(12)
                    .environment(\.colorScheme, .light)
                    .background(Color.white))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: .aqua)
                let png = try XCTUnwrap(Self.pngData(hosting: hosting))
                try png.write(to: directory.appendingPathComponent("\(name)-\(colored ? "color" : "mono").png"))
            }
        }
    }
}
