import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension MenuBarLayoutRendererTests {
    @Test
    func `named reset palette pairs countdown and clock for dynamic Antigravity buckets`() {
        let id = "antigravity-quota-summary-synthetic-daily"
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: id,
                title: "Synthetic daily",
                window: RateWindow(
                    usedPercent: 20,
                    windowMinutes: 1440,
                    resetsAt: self.now.addingTimeInterval(300),
                    resetDescription: nil))],
            updatedAt: self.now)
        let tokens = MenuBarLayoutNamedExtra.availableResetTokens(provider: .antigravity, snapshot: snapshot)
        #expect(tokens.map { $0.editorLabel(provider: .antigravity, snapshot: snapshot) } == [
            "Synthetic daily: Resets in", "Synthetic daily: Reset at",
        ])
    }

    @Test(arguments: [false, true])
    func `named clocks use each quota's own reset time`(statusLine: Bool) throws {
        let snapshot = try self.namedResetSnapshot(statusLine: statusLine)
        let data = self.namedResetData(snapshot)
        let tokens = MenuBarLayoutNamedExtra.availableResetTokens(provider: .antigravity, snapshot: snapshot)
        let windows = try #require(snapshot.extraRateWindows)
        #expect(windows.count == 4)
        let expectedTokens: [MenuBarLayoutToken] = windows.flatMap {
            [.extraResetCountdown(id: $0.id), .extraResetAbsolute(id: $0.id)]
        }
        #expect(tokens == expectedTokens)
        let renderer = MenuBarLayoutRenderer()
        for extra in windows {
            let clock = MenuBarLayoutToken.extraResetAbsolute(id: extra.id)
            let title = try #require(MenuBarLayoutNamedExtra.title(id: extra.id))
            #expect(clock.editorLabel(provider: .antigravity) == "\(title): Reset at")
            #expect(clock.resetIsAbsolute)
            let output = renderer.render(
                layout: MenuBarLayout(lines: [[clock]]), data: data, icon: nil, options: self.options())
            let date = try #require(extra.window.resetsAt)
            let expected = UsageFormatter.resetDescription(from: date, now: self.now)
            #expect(output.attributedTitle.string == expected)
            #expect(output.accessibilityLabel == "\(extra.title): \(expected)")
        }
    }

    @Test
    func `named reset layouts preserve saved countdowns and round trip clocks`() throws {
        let id = "antigravity-quota-summary-gemini-weekly"
        let saved = #"{"lines":[[{"extraPercent":{"id":"\#(id)"}},{"extraResetCountdown":{"id":"\#(id)"}}]]}"#
        let decoder = JSONDecoder()
        let previous = try decoder.decode(MenuBarLayout.self, from: Data(saved.utf8))
        #expect(previous.lines == [[.extraPercent(id: id), .extraResetCountdown(id: id)]])
        #expect(try JSONEncoder().encode(previous) == Data(saved.utf8))
        let snapshot = try self.namedResetSnapshot(statusLine: false)
        let output = MenuBarLayoutRenderer().render(
            layout: previous, data: self.namedResetData(snapshot), icon: nil, options: self.options(showUsed: false))
        // A single drawn family omits its tag (#5558).
        #expect(output.attributedTitle.string == "W 91%\u{2009}in 7d")

        let clock = MenuBarLayoutToken.extraResetAbsolute(id: id)
        let layout = MenuBarLayout(lines: [[.extraPercent(id: id), clock]])
        let encoded = try MenuBarLayoutPersistence.encoded(layout)
        #expect(try decoder.decode(MenuBarLayout.self, from: encoded.current) == layout)
        #expect(try decoder.decode(MenuBarLayout.self, from: encoded.v7).lines == [[.extraPercent(id: id), .hidden]])
        #expect(throws: DecodingError.self) {
            try decoder.decode(MenuBarLayout.self, from: Data(#"{"lines":[[{"futureToken":{}}]]}"#.utf8))
        }
    }

    @Test(arguments: [false, true])
    func `named Antigravity countdowns pin both lines to their quota`(statusLine: Bool) throws {
        let snapshot = try self.namedResetSnapshot(statusLine: statusLine)
        let layout = MenuBarLayout(lines: ["gemini-5h", "gemini-weekly"].map { bucket in
            let id = "antigravity-quota-summary-" + bucket
            return [.extraPercent(id: id), .separatorDot, .extraResetCountdown(id: id)]
        })
        let output = MenuBarLayoutRenderer().render(
            layout: layout, data: self.namedResetData(snapshot), icon: nil, options: self.options(showUsed: false))
        let lines = output.attributedTitle.string.components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].contains("99%") && lines[0].hasSuffix("in 4h 53m"))
        #expect(lines[1].contains("91%") && lines[1].hasSuffix("in 7d"))
        #expect(!output.attributedTitle.string.contains("43m"))
        let token = MenuBarLayoutToken.extraResetCountdown(id: "antigravity-quota-summary-gemini-5h")
        #expect(token.editorLabel(provider: .antigravity) == "Gemini 5-hour: Resets in")
        let persisted = try MenuBarLayoutPersistence.encoded(layout)
        #expect(try JSONDecoder().decode(MenuBarLayout.self, from: persisted.current) == layout)
        #expect(token.v7Compatible == .hidden)
    }

    @Test(arguments: [false, true], [
        MenuBarLayoutToken.extraResetCountdown(id: "antigravity-quota-summary-gemini-5h"),
        .extraResetAbsolute(id: "antigravity-quota-summary-gemini-5h"),
    ])
    func `missing named resets omit the timer and separator without borrowing a family`(
        statusLine: Bool, token: MenuBarLayoutToken) throws
    {
        let snapshot = try self.namedResetSnapshot(statusLine: statusLine, missingSessionReset: true)
        let data = self.namedResetData(snapshot)
        let output = MenuBarLayoutRenderer().render(
            layout: MenuBarLayout(lines: [[
                .extraPercent(id: "antigravity-quota-summary-gemini-5h"),
                .separatorDot,
                token,
            ]]),
            data: data,
            icon: nil,
            options: self.options(showUsed: false))
        #expect(output.attributedTitle.string == "5h 99%")
        #expect(MenuBarLayoutRenderer.resolvedDisplayToken(token, data: data, conditionals: [:], outcomes: [:]) == nil)
        let signature = MenuBarLayoutRenderExtra.signature(tokens: [token], provider: .antigravity, snapshot: snapshot)
        #expect(try signature != MenuBarLayoutRenderExtra.signature(
            tokens: [token], provider: .antigravity, snapshot: self.namedResetSnapshot(statusLine: statusLine)))
    }

    @Test
    func `named reset clocks refresh only when their displayed countdown changes`() throws {
        let snapshot = try self.namedResetSnapshot(statusLine: false, sessionDelay: 410)
        let data = self.namedResetData(snapshot)
        let layout = MenuBarLayout(lines: [[.extraResetCountdown(id: "antigravity-quota-summary-gemini-5h")]])
        let renderer = MenuBarLayoutRenderer()
        let first = renderer.render(layout: layout, data: data, icon: nil, options: self.options())
        let same = renderer.render(
            layout: layout, data: data, icon: nil, options: self.options(now: self.now.addingTimeInterval(20)))
        let next = renderer.render(
            layout: layout, data: data, icon: nil, options: self.options(now: self.now.addingTimeInterval(51)))
        #expect(first.attributedTitle.string == "in 7m")
        #expect(first.attributedTitle === same.attributedTitle)
        #expect(next.attributedTitle.string == "in 6m")
        #expect(first.attributedTitle !== next.attributedTitle)
    }

    private func namedResetData(_ snapshot: UsageSnapshot) -> MenuBarLayoutRenderData {
        let otherFamily = snapshot.extraRateWindows?.first { $0.id == "antigravity-quota-summary-3p-5h" }?.window
        return self.data(
            automaticUsedPercent: otherFamily?.usedPercent ?? 0,
            provider: .antigravity,
            automaticResetAt: otherFamily?.resetsAt,
            accountLabel: nil,
            extraRateWindows: (snapshot.extraRateWindows ?? []).map(MenuBarLayoutRenderExtra.init))
    }

    private func namedResetSnapshot(
        statusLine: Bool,
        missingSessionReset: Bool = false,
        sessionDelay: TimeInterval = 293 * 60) throws -> UsageSnapshot
    {
        let buckets: [(String, Double, TimeInterval?)] = [
            ("gemini-5h", 0.99, missingSessionReset ? nil : sessionDelay),
            ("gemini-weekly", 0.91, 7 * 86400),
            ("3p-5h", 0.88, 43 * 60),
            ("3p-weekly", 0.89, 3 * 86400),
        ]
        let formatter = ISO8601DateFormatter()
        if statusLine {
            let quota = Dictionary(uniqueKeysWithValues: buckets.map { id, fraction, delay in
                var value: [String: Any] = ["remaining_fraction": fraction]
                if let delay { value["reset_time"] = formatter.string(from: self.now.addingTimeInterval(delay)) }
                return (id, value)
            })
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("statusline.json")
            try AntigravityStatusLine.capture(
                JSONSerialization.data(withJSONObject: ["quota": quota]),
                at: self.now,
                to: file)
            return try AntigravityStatusLine.read(from: file).usage(updatedAt: self.now)
        }
        let groups = ["gemini", "3p"].map { family in
            [
                "displayName": family == "gemini" ? "Gemini Models" : "Claude and GPT models",
                "buckets": buckets.filter { $0.0.hasPrefix(family) }.map { id, fraction, delay in
                    var bucket: [String: Any] = [
                        "bucketId": id,
                        "displayName": id.hasSuffix("5h") ? "Five Hour Limit" : "Weekly Limit",
                        "remaining": ["remainingFraction": fraction],
                    ]
                    if let delay { bucket["resetTime"] = formatter.string(from: self.now.addingTimeInterval(delay)) }
                    return bucket
                },
            ] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "status": "SUCCESS", "command": ["name": "usage", "data": ["groups": groups]],
        ])
        return try AntigravityStatusProbe.parseCLIUsageReport(data).toUsageSnapshot()
    }
}
