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
                ? "G 5h 90%\u{2009}G W 20%\u{2009}C/G 5h 80%\u{2009}C/G W 60%"
                : "G 5h 10%\u{2009}G W 80%\u{2009}C/G 5h 20%\u{2009}C/G W 40%"))
        #expect(rendered.accessibilityLabel == (showUsed
                ? "Gemini 5-hour 90%, Gemini weekly 20%, Claude/GPT 5-hour 80%, Claude/GPT weekly 60%"
                : "Gemini 5-hour 10%, Gemini weekly 80%, Claude/GPT 5-hour 20%, Claude/GPT weekly 40%"))
        let missing = renderer.render(
            layout: MenuBarLayout(lines: [tokens]),
            data: fixture.data(provider: .antigravity, extraRateWindows: extras.filter {
                $0.id != "antigravity-quota-summary-gemini-weekly"
            }),
            icon: nil,
            options: fixture.options(showUsed: showUsed))
        #expect(missing.attributedTitle.string == (showUsed
                ? "G 5h 90%\u{2009}G W –\u{2009}C/G 5h 80%\u{2009}C/G W 60%"
                : "G 5h 10%\u{2009}G W –\u{2009}C/G 5h 20%\u{2009}C/G W 40%"))
        let otherProvider = renderer.render(
            layout: MenuBarLayout(lines: [[.lanePercent(lane: .primary)] + tokens]),
            data: fixture.data(provider: .claude, extraRateWindows: extras),
            icon: nil,
            options: fixture.options(showUsed: showUsed))
        #expect(otherProvider.attributedTitle.string == (showUsed ? "10%" : "90%"))
    }

    @Test
    func `unavailable named allowances have no pace`() throws {
        let id = "antigravity-quota-summary-gemini-weekly"
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: id,
                title: "Gemini weekly",
                window: RateWindow(
                    usedPercent: 20,
                    windowMinutes: 10080,
                    resetsAt: now.addingTimeInterval(3.5 * 86400),
                    resetDescription: nil),
                usageKnown: false)],
            updatedAt: now,
            dataConfidence: .exact)
        let data = Self.store().menuBarLayoutRenderData(
            provider: .antigravity,
            snapshot: snapshot,
            iconKey: "antigravity",
            accountLabel: nil,
            costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
            now: now)
        let extra = try #require(data.extraRateWindows.first { $0.id == id })
        #expect(extra.window == nil)
        #expect(extra.pace == nil)
        #expect(extra.paceDelta == nil)
        let rendered = MenuBarLayoutRenderer().render(
            layout: MenuBarLayout(lines: [[.extraPace(id: id)]]),
            data: data,
            icon: nil,
            options: MenuBarLayoutRendererTests().options())
        #expect(rendered.accessibilityLabel == "Gemini weekly pace unavailable")
    }

    @Test
    func `family pace chips pace each quota on its own`() throws {
        let store = Self.store()
        let reset = try #require(ISO8601DateFormatter().date(from: "2026-06-19T08:45:39Z"))
        let now = reset.addingTimeInterval(-3.5 * 24 * 60 * 60)
        let data = try store.menuBarLayoutRenderData(
            provider: .antigravity,
            snapshot: self.snapshot(),
            iconKey: "antigravity",
            accountLabel: nil,
            costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
            now: now)
        let fixture = MenuBarLayoutRendererTests()
        let cases: [(String, String, NSColor)] = [
            ("antigravity-quota-summary-gemini-weekly", "-30%", .systemGreen),
            ("antigravity-quota-summary-3p-weekly", "+19%", .systemRed),
        ]
        for (id, pace, color) in cases {
            let rendered = MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: [[.extraPace(id: id)]]),
                data: data,
                icon: nil,
                options: fixture.options(colorPace: true))
            #expect(rendered.attributedTitle.string.hasSuffix(pace))
            #expect(rendered.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                == color)
        }
        if let directory = ProcessInfo.processInfo.environment["CODEXBAR_NAMED_PACE_PROOF_DIR"] {
            let layouts: [(String, [MenuBarLayoutToken])] = [
                ("before", [.percent(window: .weekly), .pace(window: .weekly)]),
                ("after", [
                    .extraPercent(id: "antigravity-quota-summary-gemini-weekly"),
                    .extraPace(id: "antigravity-quota-summary-gemini-weekly"),
                ]),
            ]
            for (name, tokens) in layouts {
                let output = MenuBarLayoutRenderer().render(
                    layout: MenuBarLayout(lines: [tokens]),
                    data: data,
                    icon: nil,
                    options: fixture.options(showUsed: false, colorPace: true))
                let image = NSImage(size: NSSize(width: 520, height: 130))
                image.lockFocus()
                NSColor.white.setFill()
                NSRect(x: 0, y: 0, width: 520, height: 130).fill()
                let caption = name == "before" ? "Generic weekly pace" : "Gemini weekly and its own pace"
                ("Antigravity · Synthetic data\n" + caption as NSString).draw(
                    at: NSPoint(x: 16, y: 86), withAttributes: [
                        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black,
                    ])
                let transform = NSAffineTransform()
                transform.scale(by: 2)
                transform.concat()
                NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                    output.attributedTitle.draw(at: NSPoint(x: 8, y: 16))
                }
                image.unlockFocus()
                let bitmap = try NSBitmapImageRep(data: #require(image.tiffRepresentation))
                let png = try #require(bitmap?.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("named-pace-\(name).png"))
            }
        }
        let unavailable = MenuBarLayoutRenderer().render(
            layout: MenuBarLayout(lines: [[.extraPace(id: "antigravity-quota-summary-gemini-weekly")]]),
            data: fixture.data(provider: .antigravity),
            icon: nil,
            options: fixture.options(colorPace: true))
        #expect(unavailable.accessibilityLabel == "Gemini weekly pace unavailable")
    }

    @Test
    func `family tags show only when both families share the menu bar`() throws {
        let fixture = MenuBarLayoutRendererTests()
        let extras = try (self.snapshot().extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init)
        func render(_ tokens: [MenuBarLayoutToken]) -> MenuBarLayoutRenderedTitle {
            MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: [tokens]),
                data: fixture.data(provider: .antigravity, extraRateWindows: extras),
                icon: nil,
                options: fixture.options(showUsed: false))
        }
        let gemini = render(Array(self.tokens.prefix(2)) + [.extraPace(id: "antigravity-quota-summary-3p-weekly")])
        #expect(gemini.attributedTitle.string.hasPrefix("5h 10%\u{2009}W 80%\u{2009}"))
        #expect(gemini.accessibilityLabel.hasPrefix("Gemini 5-hour 10%, Gemini weekly 80%"))
        #expect(render(Array(self.tokens.suffix(2))).attributedTitle.string == "5h 20%\u{2009}W 40%")
        #expect(render([self.tokens[0], self.tokens[3]]).attributedTitle.string == "G 5h 10%\u{2009}C/G W 40%")
        CodexBarLocalizationOverride.$appLanguage.withValue("it") {
            #expect(render(Array(self.tokens.prefix(2))).attributedTitle.string == "5h 10%\u{2009}S 80%")
        }
    }

    @Test
    func `shared row window labels name each cadence once per row`() throws {
        let fixture = MenuBarLayoutRendererTests()
        let extras = try (self.snapshot().extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init)
        func render(_ lines: [[MenuBarLayoutToken]], share: Bool = true) -> MenuBarLayoutRenderedTitle {
            MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: lines),
                data: fixture.data(provider: .antigravity, extraRateWindows: extras),
                icon: nil,
                options: fixture.options(showUsed: false, shareRowWindowLabels: share))
        }
        let rows = [[self.tokens[0], self.tokens[2]], [self.tokens[1], self.tokens[3]]]
        let shared = render(rows)
        #expect(shared.attributedTitle.string == "G 5h 10%\u{2009}C/G 20%\nG W 80%\u{2009}C/G 40%")
        // VoiceOver still names both families.
        #expect(shared.accessibilityLabel.hasPrefix("Gemini 5-hour 10%, Claude/GPT 5-hour 20%"))
        #expect(shared.accessibilityLabel.hasSuffix("Gemini weekly 80%, Claude/GPT weekly 40%"))
        // The Claude/GPT tags start at the same offset on both rows.
        let title = shared.attributedTitle
        let text = title.string as NSString
        let offsets = [text.range(of: "C/G"), text.range(of: "C/G", options: .backwards)].map { range in
            let line = text.lineRange(for: range)
            let leading = title.attributedSubstring(from: NSRange(
                location: line.location,
                length: range.location - line.location))
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(leading), nil, nil, nil)
        }
        #expect(abs(offsets[0] - offsets[1]) < 0.5)
        #expect(render(rows, share: false).attributedTitle.string
            == "G 5h 10%\u{2009}C/G 5h 20%\nG W 80%\u{2009}C/G W 40%")
        #expect(render([[self.tokens[2], self.tokens[0]]]).attributedTitle.string == "C/G 5h 20%\u{2009}G 10%")
        // Families split across rows keep their tags; a single family needs none.
        #expect(render([[self.tokens[1]], [self.tokens[3]]]).attributedTitle.string == "G W 80%\nC/G W 40%")
        #expect(render([[self.tokens[0]], [self.tokens[1]]]).attributedTitle.string == "5h 10%\nW 80%")
        // Only consecutive values of the same window share a cadence.
        #expect(render([self.tokens]).attributedTitle.string
            == "G 5h 10%\u{2009}G W 80%\u{2009}C/G 5h 20%\u{2009}C/G W 40%")
    }

    @Test
    func `shared row labels keep the family tag after a generic percentage`() throws {
        let fixture = MenuBarLayoutRendererTests()
        let data = try Self.store().menuBarLayoutRenderData(
            provider: .antigravity,
            snapshot: self.snapshot(),
            iconKey: "antigravity",
            accountLabel: nil,
            costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
            now: fixture.now)
        func render(_ lines: [MenuBarLayoutToken]...) -> String {
            MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: lines),
                data: data,
                icon: nil,
                options: fixture.options(showUsed: false, shareRowWindowLabels: true)).attributedTitle.string
        }
        // Generic Session % resolves to Gemini 5-hour and generic Weekly % to Claude/GPT weekly; the named value
        // after either keeps its family tag.
        #expect(render([.percent(window: .session), self.tokens[2]]) == "5h 10%\u{2009}C/G 20%")
        #expect(render([.percent(window: .weekly), self.tokens[1]]) == "W 40%\u{2009}G 80%")
        // A single family shows no tags, so the named value keeps its whole label.
        #expect(render([.percent(window: .session), self.tokens[0]]) == "5h 10%\u{2009}5h 10%")
        // An Auto value for another window between two weekly allowances ends the shared cadence, so the last
        // weekly value keeps its label instead of reading as a 5-hour value.
        #expect(render([self.tokens[1], .percent(window: .automatic), self.tokens[3]])
            == "G W 80%\u{2009}5h 10%\u{2009}C/G W 40%")
        // Cadences are compared by window, not by translated label: in French the generic weekly prefix and Gemini's
        // weekly label are spelled differently but name the same window, so the named value still drops its prefix.
        let french = CodexBarLocalizationOverride.$appLanguage.withValue("fr") {
            render([.percent(window: .weekly), self.tokens[1]])
        }
        #expect(french.hasSuffix("\u{2009}G 80%"))
        // A Weekly meter names the weekly window too: with both families on the bar, the Gemini weekly value after it
        // drops only the repeated cadence and the meter keeps its own label.
        #expect(render([.progressBar(window: .weekly), self.tokens[1]], [self.tokens[3]])
            == "W \u{FFFC}\u{2009}G 80%\nC/G W 40%")
        #expect(render([.progressBar(window: .weekly), self.tokens[1]]) == "W \u{FFFC}\u{2009}W 80%")
    }

    @Test
    func `shared row labels keep the name of an allowance without a family tag`() {
        let fixture = MenuBarLayoutRendererTests()
        let grokBot = MenuBarLayoutRenderExtra(NamedRateWindow(
            id: "cursor-grok-bot",
            title: "Grok Bot",
            window: RateWindow(usedPercent: 42, windowMinutes: 10080, resetsAt: nil, resetDescription: nil)))
        let output = MenuBarLayoutRenderer().render(
            layout: MenuBarLayout(lines: [[.percent(window: .weekly), .extraPercent(id: "cursor-grok-bot")]]),
            data: fixture.data(provider: .cursor, extraRateWindows: [grokBot]),
            icon: nil,
            options: fixture.options(shareRowWindowLabels: true))
        // Grok Bot's weekly window matches Weekly %, but `GB` is the allowance's name rather than a window label.
        #expect(output.attributedTitle.string == "C 60%\u{2009}GB 42%")
    }

    @Test
    func `resolved percentages count across rows including the most constrained family`() throws {
        let fixture = MenuBarLayoutRendererTests()
        let data = try Self.store().menuBarLayoutRenderData(
            provider: .antigravity,
            snapshot: self.snapshot(),
            iconKey: "antigravity",
            accountLabel: nil,
            costs: MenuBarLayoutCostValues(today: nil, last30Days: nil, todayUSD: nil, last30DaysUSD: nil),
            now: fixture.now)
        let renderer = MenuBarLayoutRenderer()
        func render(_ token: MenuBarLayoutToken, conditionals: [MenuBarLayoutConditional] = []) -> String {
            renderer.render(
                layout: MenuBarLayout(lines: [[self.tokens[1]], [token]]),
                data: data,
                icon: nil,
                options: fixture.options(showUsed: false, conditionals: conditionals)).attributedTitle.string
        }
        #expect(render(.percent(window: .weekly)) == "G W 80%\nW 40%")
        #expect(render(.percent(window: .session)) == "W 80%\n5h 10%")
        #expect(render(.lanePercent(lane: .secondary)).hasPrefix("G W 80%"))
        var conditional = MenuBarLayoutConditional(clauses: [], thenToken: self.tokens[3], elseToken: .hidden)
        let token = MenuBarLayoutToken.conditional(id: conditional.id)
        #expect(render(token, conditionals: [conditional]) == "G W 80%\nC/G W 40%")
        conditional.clauses[0].predicate.threshold = 99
        #expect(render(token, conditionals: [conditional]) == "W 80%")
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
            #expect(rendered.attributedTitle.string == "G 5h 10%\u{2009}G S 80%\u{2009}C/G 5h 20%\u{2009}C/G S 40%")
            #expect(rendered
                .accessibilityLabel ==
                "Gemini 5 ore 10%, Gemini settimanale 80%, Claude/GPT 5 ore 20%, Claude/GPT settimanale 40%")
            #expect(self.tokens.map { $0.editorLabel(provider: .antigravity) } == [
                "Gemini 5 ore %", "Gemini settimanale %", "Claude/GPT 5 ore %", "Claude/GPT settimanale %",
            ])
            #expect(MenuBarLayoutToken.extraPace(id: "antigravity-quota-summary-gemini-weekly")
                .editorLabel(provider: .antigravity) == "Gemini settimanale andamento")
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

    @Test
    func `synthetic shared row window labels before and after proof`() throws {
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_SHARED_ROW_LABELS_PROOF_DIR"] else {
            return
        }
        let extras = try (self.snapshot().extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init)
        let fixture = MenuBarLayoutRendererTests()
        let lines = [[self.tokens[0], self.tokens[2]], [self.tokens[1], self.tokens[3]]]
        for after in [false, true] {
            let rendered = MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: lines),
                data: fixture.data(provider: .antigravity, extraRateWindows: extras),
                icon: nil,
                options: fixture.options(showUsed: false, shareRowWindowLabels: after))
            let image = NSImage(size: NSSize(width: 520, height: 150))
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 520, height: 150).fill()
            let caption = after ? "After: One window label per row" : "Before: family-tagged labels"
            ("Antigravity · Synthetic data\n" + caption as NSString).draw(
                at: NSPoint(x: 16, y: 106), withAttributes: [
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
                .appendingPathComponent("antigravity-shared-row-labels-\(after ? "after" : "before").png"))
        }
    }

    private var tokens: [MenuBarLayoutToken] {
        [
            .extraPercent(id: "antigravity-quota-summary-gemini-5h"),
            .extraPercent(id: "antigravity-quota-summary-gemini-weekly"),
            .extraPercent(id: "antigravity-quota-summary-3p-5h"),
            .extraPercent(id: "antigravity-quota-summary-3p-weekly"),
        ]
    }

    private static func store() -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "antigravity-family-pace",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
    }

    private func snapshot() throws -> UsageSnapshot {
        let json = antigravityQuotaSummaryJSON(
            geminiSession: 0.1, geminiWeekly: 0.8, claudeSession: 0.2, claudeWeekly: 0.4)
        return try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
    }
}
