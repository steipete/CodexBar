import AppKit
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AntigravityWeeklyLayoutTests {
    @Test(arguments: [false, true])
    func `family tokens render independently and never borrow another quota`(showUsed: Bool) throws {
        let snapshot = try self.snapshot()
        let fixture = MenuBarLayoutRendererTests()
        let tokens = self.tokens
        let extras = (snapshot.extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init)
        let renderer = MenuBarLayoutRenderer()
        let rendered = renderer.render(
            layout: MenuBarLayout(lines: [tokens]),
            data: fixture.data(provider: .antigravity, extraRateWindows: extras),
            icon: nil,
            options: fixture.options(showUsed: showUsed))
        #expect(rendered.attributedTitle.string == (showUsed
                ? "5h 90%\u{2009}G W 20%\u{2009}C/G W 60%"
                : "5h 10%\u{2009}G W 80%\u{2009}C/G W 40%"))
        #expect(rendered.accessibilityLabel == (showUsed
                ? "Gemini 5-hour 90%, Gemini weekly 20%, Claude/GPT weekly 60%"
                : "Gemini 5-hour 10%, Gemini weekly 80%, Claude/GPT weekly 40%"))
        let missing = renderer.render(
            layout: MenuBarLayout(lines: [tokens]),
            data: fixture.data(provider: .antigravity, extraRateWindows: extras.filter {
                $0.id != "antigravity-quota-summary-gemini-weekly"
            }),
            icon: nil,
            options: fixture.options(showUsed: showUsed))
        #expect(missing.attributedTitle.string == (showUsed
                ? "5h 90%\u{2009}G W –\u{2009}C/G W 60%" : "5h 10%\u{2009}G W –\u{2009}C/G W 40%"))
        let otherProvider = renderer.render(
            layout: MenuBarLayout(lines: [[.lanePercent(lane: .primary)] + tokens]),
            data: fixture.data(provider: .claude, extraRateWindows: extras),
            icon: nil,
            options: fixture.options(showUsed: showUsed))
        #expect(otherProvider.attributedTitle.string == (showUsed ? "10%" : "90%"))
    }

    @Test
    func `named allowance labels follow the selected language`() throws {
        try CodexBarLocalizationOverride.$appLanguage.withValue("it") {
            let fixture = MenuBarLayoutRendererTests()
            let extras = try (self.snapshot().extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init)
            let rendered = MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: [self.tokens]),
                data: fixture.data(provider: .antigravity, extraRateWindows: extras),
                icon: nil,
                options: fixture.options(showUsed: false))
            #expect(rendered.attributedTitle.string == "5 ore 10%\u{2009}G S 80%\u{2009}C/G S 40%")
            #expect(rendered
                .accessibilityLabel == "Gemini 5 ore 10%, Gemini settimanale 80%, Claude/GPT settimanale 40%")
            #expect(self.tokens.map { $0.editorLabel(provider: .antigravity) } == [
                "Gemini 5 ore %", "Gemini settimanale %", "Claude/GPT settimanale %",
            ])
        }
    }

    @Test
    func `synthetic family weekly before and after proof`() throws {
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_WEEKLY_LAYOUT_PROOF_DIR"] else { return }
        let extras = try (self.snapshot().extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init)
        let fixture = MenuBarLayoutRendererTests()
        for after in [false, true] {
            let lines = after ? self.tokens.prefix(2).map { [$0] } : [[MenuBarLayoutToken.percent(window: .weekly)]]
            let rendered = MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: lines),
                data: fixture.data(provider: .antigravity, extraRateWindows: extras),
                icon: nil,
                options: fixture.options(showUsed: false))
            let image = NSImage(size: NSSize(width: 520, height: 130))
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 520, height: 130).fill()
            let caption = after ? "After: Gemini 5h / Gemini weekly" : "Before: most constrained weekly"
            ("Antigravity · Synthetic data\n" + caption as NSString).draw(
                at: NSPoint(x: 16, y: 86), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black,
                ])
            let transform = NSAffineTransform()
            transform.scale(by: 2)
            transform.concat()
            let text = NSMutableAttributedString(attributedString: rendered.attributedTitle)
            text.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: text.length))
            text.draw(at: NSPoint(x: 8, y: 8))
            image.unlockFocus()
            let bitmap = try NSBitmapImageRep(data: #require(image.tiffRepresentation))
            let png = try #require(bitmap?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory)
                .appendingPathComponent("antigravity-weekly-\(after ? "after" : "before").png"))
        }
    }

    private var tokens: [MenuBarLayoutToken] {
        [
            .extraPercent(id: "antigravity-quota-summary-gemini-5h"),
            .extraPercent(id: "antigravity-quota-summary-gemini-weekly"),
            .extraPercent(id: "antigravity-quota-summary-3p-weekly"),
        ]
    }

    private func snapshot() throws -> UsageSnapshot {
        let json = antigravityQuotaSummaryJSON(
            geminiSession: 0.1, geminiWeekly: 0.8, claudeSession: 0.2, claudeWeekly: 0.4)
        return try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
    }
}
