import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ExtraWindowPaceLinuxTests {
    @Test
    func `Vercel monthly extra forecasts use calendar months and skip early or exhausted usage`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let cases: [(month: Int, day: Int, resetMonth: Int, expected: Double)] = [
            (2, 15, 3, 50),
            (7, 16, 8, 48),
        ]
        for value in cases {
            let now = try #require(calendar.date(from: DateComponents(year: 2026, month: value.month, day: value.day)))
            let reset = try #require(calendar.date(from: DateComponents(year: 2026, month: value.resetMonth, day: 1)))
            let window = Self.monthlyWindow(used: 40, reset: reset)
            let snapshot = UsageSnapshot(
                primary: nil,
                secondary: nil,
                extraRateWindows: [NamedRateWindow(
                    id: "token-pass-monthly",
                    title: "Token Pass monthly",
                    window: window)],
                updatedAt: now)
            let pace = try #require(CLIRenderer.providerPacePayload(provider: .vercel, snapshot: snapshot, now: now))
            #expect(pace.primary == nil)
            #expect(pace.extraWindows?["token-pass-monthly"]?.expectedUsedPercent == value.expected)
        }

        let reset = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1)))
        let earlyNow = try #require(calendar.date(from: DateComponents(year: 2026, month: 2, day: 1, hour: 12)))
        #expect(CLIRenderer.providerPacePayload(
            provider: .vercel,
            snapshot: Self.monthlySnapshot(used: 1, reset: reset, now: earlyNow),
            now: earlyNow) == nil)

        let exhaustedNow = try #require(calendar.date(from: DateComponents(year: 2026, month: 2, day: 15)))
        #expect(CLIRenderer.providerPacePayload(
            provider: .vercel,
            snapshot: Self.monthlySnapshot(used: 100, reset: reset, now: exhaustedNow),
            now: exhaustedNow) == nil)
    }

    @Test
    func `Vercel skips unknown extra usage and standard monthly budgets`() throws {
        let now = try #require(ISO8601DateParser.parse("2026-02-15T00:00:00Z"))
        let reset = try #require(ISO8601DateParser.parse("2026-03-01T00:00:00Z"))
        let unknown = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "token-pass-monthly",
                title: "Token Pass monthly",
                window: Self.monthlyWindow(used: 40, reset: reset),
                usageKnown: false)],
            updatedAt: now)
        #expect(CLIRenderer.providerPacePayload(provider: .vercel, snapshot: unknown, now: now) == nil)

        let budget = UsageSnapshot(
            primary: Self.monthlyWindow(used: 40, reset: reset),
            secondary: nil,
            updatedAt: now)
        #expect(CLIRenderer.providerPacePayload(provider: .vercel, snapshot: budget, now: now) == nil)
    }

    @Test
    func `CLI text prints one pace line for the visible monthly extra`() throws {
        let now = try #require(ISO8601DateParser.parse("2026-02-15T00:00:00Z"))
        let reset = try #require(ISO8601DateParser.parse("2026-03-01T00:00:00Z"))
        let snapshot = Self.monthlySnapshot(used: 40, reset: reset, now: now)
        let text = CLIRenderer.renderText(
            provider: .vercel,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(
                header: "Vercel",
                status: nil,
                useColor: false,
                resetStyle: .absolute),
            now: now)
        let paceLines = text.split(separator: "\n").filter { $0.hasPrefix("Pace:") }
        #expect(paceLines == ["Pace: 10% in reserve | Expected 50% used | Lasts until reset"])
    }

    @Test
    func `CLI JSON ignores extra windows hidden from text`() throws {
        let now = try #require(ISO8601DateParser.parse("2026-02-15T00:00:00Z"))
        let reset = try #require(ISO8601DateParser.parse("2026-03-01T00:00:00Z"))
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "copilot-premium-requests",
                title: "Premium requests",
                window: RateWindow(usedPercent: 40, windowMinutes: nil, resetsAt: reset, resetDescription: nil))],
            updatedAt: now)
        #expect(CLIRenderer.providerPacePayload(provider: .copilot, snapshot: snapshot, now: now) == nil)
        let text = CLIRenderer.renderText(
            provider: .copilot,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(
                header: "Copilot",
                status: nil,
                useColor: false,
                resetStyle: .absolute),
            now: now)
        #expect(!text.contains("Pace:"))
    }

    @Test
    func `Doubao monthly extra capability resolves a calendar pace but hidden extras stay out of CLI`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 2, day: 15)))
        let reset = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1)))
        let snapshot = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "session", percent: 10, resetTime: reset),
            .init(level: "weekly", percent: 20, resetTime: reset),
            .init(level: "monthly", percent: 30, resetTime: reset),
            .init(level: "agent_5h", percent: 10, resetTime: reset),
            .init(level: "agent_weekly", percent: 20, resetTime: reset),
            .init(level: "agent_monthly", percent: 40, resetTime: reset),
        ]).toUsageSnapshot(updatedAt: now)

        let monthly = try #require(snapshot.extraRateWindows?.first { $0.id == "doubao-agent-monthly" })
        let capability = ProviderDescriptorRegistry.descriptor(for: .doubao).pace
        #expect(capability.resolvedKind(slot: .extraWindow, window: monthly.window, now: now) == .weekly)
        let resolved = capability.resolvedResetWindowForPace(
            slot: .extraWindow,
            window: monthly.window,
            now: now)
        let pace = try #require(UsagePace.weekly(window: resolved, now: now))
        #expect(pace.expectedUsedPercent == 50)
        let payload = try #require(CLIRenderer.providerPacePayload(provider: .doubao, snapshot: snapshot, now: now))
        #expect(payload.tertiary?.expectedUsedPercent == 50)
        #expect(payload.extraWindows == nil)
    }

    @Test
    func `provider without matched extra pace keeps the old pace JSON shape`() throws {
        let now = try #require(ISO8601DateParser.parse("2026-02-15T00:00:00Z"))
        let reset = try #require(ISO8601DateParser.parse("2026-02-15T02:00:00Z"))
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 40, windowMinutes: 300, resetsAt: reset, resetDescription: nil),
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "claude-weekly-scoped-test",
                title: "Test only",
                window: RateWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: reset, resetDescription: nil))],
            updatedAt: now).withDataConfidence(.exact)
        let pace = try #require(CLIRenderer.providerPacePayload(provider: .claude, snapshot: snapshot, now: now))
        let data = try JSONEncoder().encode(pace)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["primary"] != nil)
        #expect(json["extraWindows"] == nil)
    }

    private static func monthlyWindow(used: Double, reset: Date) -> RateWindow {
        RateWindow(
            usedPercent: used,
            windowMinutes: ProviderPaceCapability.monthlyWindowSentinelMinutes,
            resetsAt: reset,
            resetDescription: nil)
    }

    private static func monthlySnapshot(used: Double, reset: Date, now: Date) -> UsageSnapshot {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [NamedRateWindow(
                id: "token-pass-monthly",
                title: "Token Pass monthly",
                window: self.monthlyWindow(used: used, reset: reset))],
            updatedAt: now)
    }
}
