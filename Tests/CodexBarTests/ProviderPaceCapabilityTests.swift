import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct ProviderPaceCapabilityTests {
    private static let weeklyWindowMinutes = 7 * 24 * 60
    private static let monthlyWindowSentinelMinutes = 30 * 24 * 60

    @Test
    func `descriptor pace capabilities match the supported provider mapping`() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let fixtures: [RateWindow] = [
            Self.window(minutes: nil, resetsAt: nil),
            Self.window(minutes: nil, resetsAt: now.addingTimeInterval(4 * 24 * 60 * 60)),
            Self.window(minutes: nil, resetsAt: now.addingTimeInterval(8 * 24 * 60 * 60)),
            Self.window(minutes: nil, resetsAt: now.addingTimeInterval(30 * 24 * 60 * 60)),
            Self.window(minutes: 60, resetsAt: now.addingTimeInterval(30 * 60)),
            Self.window(minutes: Self.weeklyWindowMinutes, resetsAt: nil),
            Self.window(minutes: Self.weeklyWindowMinutes, resetsAt: now.addingTimeInterval(4 * 24 * 60 * 60)),
            Self.window(minutes: Self.weeklyWindowMinutes, resetsAt: now.addingTimeInterval(8 * 24 * 60 * 60)),
            Self.window(minutes: Self.monthlyWindowSentinelMinutes, resetsAt: nil),
            Self.window(
                minutes: Self.monthlyWindowSentinelMinutes,
                resetsAt: now.addingTimeInterval(20 * 24 * 60 * 60)),
            Self.window(
                minutes: Self.monthlyWindowSentinelMinutes,
                resetsAt: now.addingTimeInterval(20 * 24 * 60 * 60),
                resetDescription: "MCP"),
            Self.window(minutes: 0, resetsAt: now.addingTimeInterval(60)),
            Self.window(minutes: Self.weeklyWindowMinutes, resetsAt: now.addingTimeInterval(-60)),
        ]

        for provider in UsageProvider.allCases {
            let capability = ProviderDescriptorRegistry.descriptor(for: provider).pace
            for window in fixtures {
                let actualResetWindowPace = capability.supportsResetWindowPace(window: window, now: now)
                let expectedResetWindowPace = Self.expectedSupportsResetWindowPace(
                    provider: provider,
                    window: window,
                    now: now)
                #expect(
                    actualResetWindowPace == expectedResetWindowPace,
                    "Reset-window pace changed for \(provider.rawValue), window=\(String(describing: window)).")

                let actualMonthlyInference = capability.usesInferredMonthlyDuration(window: window)
                let legacyMonthlyInference = Self.legacyUsesInferredMonthlyDuration(
                    provider: provider,
                    window: window)
                #expect(
                    actualMonthlyInference == legacyMonthlyInference,
                    "Monthly inference changed for \(provider.rawValue), window=\(String(describing: window)).")
            }
        }
    }

    @Test
    func `amp monthly pace is limited to subscription windows`() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let capability = AmpProviderDescriptor.descriptor.pace
        let freeTier = Self.window(
            minutes: 24 * 60,
            resetsAt: now.addingTimeInterval(12 * 60 * 60))
        let subscription = Self.window(
            minutes: Self.monthlyWindowSentinelMinutes,
            resetsAt: now.addingTimeInterval(20 * 24 * 60 * 60),
            resetDescription: "renews in 20 days")

        #expect(!capability.supportsResetWindowPace(window: freeTier, now: now))
        #expect(!capability.usesInferredMonthlyDuration(window: freeTier))
        #expect(capability.supportsResetWindowPace(window: subscription, now: now))
        #expect(!capability.usesInferredMonthlyDuration(window: subscription))
    }

    @Test
    func `calendar month pace resolves the real cycle duration`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let resetsAt = try #require(calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 3,
            day: 1)))
        let window = Self.window(
            minutes: Self.monthlyWindowSentinelMinutes,
            resetsAt: resetsAt)

        let resolved = ProviderPaceCapability.calendarMonthResetWindow.resolvedResetWindowForPace(window)

        #expect(resolved.windowMinutes == 28 * 24 * 60)
        #expect(resolved.resetsAt == resetsAt)
        #expect(resolved.usedPercent == window.usedPercent)
    }

    @Test
    func `Vercel calendar reset pace applies only to extra windows`() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let reset = now.addingTimeInterval(15 * 24 * 60 * 60)
        let window = Self.window(minutes: Self.monthlyWindowSentinelMinutes, resetsAt: reset)
        let capability = VercelProviderDescriptor.descriptor.pace

        #expect(!capability.supportsResetWindowPace(window: window, now: now))
        #expect(capability.supportsExtraWindowResetPace(window: window, now: now))
        #expect(capability.resolvedKind(slot: .primary, window: window, now: now) == nil)
        #expect(capability.resolvedKind(slot: .extraWindow, window: window, now: now) == .weekly)
    }

    @Test
    func `codex paces its fixed 30 day window with the reported duration`() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let capability = CodexProviderDescriptor.descriptor.pace
        let monthly = Self.window(
            minutes: Self.monthlyWindowSentinelMinutes,
            resetsAt: now.addingTimeInterval(20 * 24 * 60 * 60))
        let session = Self.window(minutes: 5 * 60, resetsAt: now.addingTimeInterval(2 * 60 * 60))
        let weekly = Self.window(
            minutes: Self.weeklyWindowMinutes,
            resetsAt: now.addingTimeInterval(4 * 24 * 60 * 60))

        #expect(capability.supportsResetWindowPace(window: monthly, now: now))
        #expect(!capability.usesInferredMonthlyDuration(window: monthly))
        #expect(capability.resolvedKind(slot: .primary, window: monthly, now: now) == .weekly)
        // The reported 43200 minutes is kept, not replaced by the calendar month ending at the reset.
        #expect(capability.resolvedResetWindowForPace(monthly) == monthly)

        // Session and weekly lanes are unchanged.
        #expect(!capability.supportsResetWindowPace(window: session, now: now))
        #expect(!capability.supportsResetWindowPace(window: weekly, now: now))
        #expect(capability.resolvedKind(slot: .primary, window: session, now: now) == .session)
        #expect(capability.resolvedKind(slot: .secondary, window: weekly, now: now) == .weekly)

        // 20 of 30 days left means 10 days elapsed, so a third of the window is expected to be used.
        let pace = try #require(UsagePace.weekly(
            window: capability.resolvedResetWindowForPace(monthly),
            now: now,
            defaultWindowMinutes: Self.monthlyWindowSentinelMinutes))
        #expect(abs(pace.expectedUsedPercent - 100.0 / 3.0) < 0.001)
    }

    @Test
    func `reported fixed monthly OAuth window reaches CLI pace without calendar inference`() throws {
        // A March reset makes accidental February calendar-month inference observable.
        let reset = try #require(ISO8601DateParser.parse("2026-03-01T16:08:45Z"))
        let now = reset.addingTimeInterval(-20 * 24 * 60 * 60)
        let response = """
        {"plan_type":"free","rate_limit":{"primary_window":{
          "used_percent":11,"reset_at":\(Int(reset.timeIntervalSince1970)),
          "limit_window_seconds":2592000},"secondary_window":null}}
        """
        let credentials = CodexOAuthCredentials(
            accessToken: "fixture", refreshToken: "fixture", idToken: nil, accountId: nil, lastRefresh: now)
        let snapshot = try #require(try CodexOAuthFetchStrategy._mapUsageForTesting(
            Data(response.utf8), credentials: credentials))

        #expect(snapshot.primary?.windowMinutes == 43200)
        let pace = try #require(CLIRenderer.providerPacePayload(provider: .codex, snapshot: snapshot, now: now)?
            .primary)
        #expect(pace.expectedUsedPercent == 33)
        #expect(pace.deltaPercent == -22)
        #expect(pace.willLastToReset)
    }

    @Test
    func `zai pace maps only verified coding windows`() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let capability = ZaiProviderDescriptor.descriptor.pace
        let session = Self.window(minutes: 5 * 60, resetsAt: now.addingTimeInterval(2 * 60 * 60))
        let weekly = Self.window(
            minutes: Self.weeklyWindowMinutes,
            resetsAt: now.addingTimeInterval(4 * 24 * 60 * 60))
        let unknown = Self.window(minutes: nil, resetsAt: now.addingTimeInterval(2 * 60 * 60))
        let monthlyMCP = Self.window(
            minutes: Self.monthlyWindowSentinelMinutes,
            resetsAt: now.addingTimeInterval(20 * 24 * 60 * 60),
            resetDescription: "MCP")
        let rollingThirtyDay = Self.window(
            minutes: Self.monthlyWindowSentinelMinutes,
            resetsAt: now.addingTimeInterval(20 * 24 * 60 * 60),
            resetDescription: "30 days window")

        #expect(capability.resolvedKind(slot: .primary, window: session, now: now) == .session)
        #expect(capability.resolvedKind(slot: .secondary, window: weekly, now: now) == .weekly)
        #expect(capability.resolvedKind(slot: .primary, window: weekly, now: now) == nil)
        #expect(capability.resolvedKind(slot: .secondary, window: session, now: now) == nil)
        #expect(capability.supportsSessionPace(window: session, now: now))
        #expect(!capability.supportsSessionPace(window: unknown, now: now))
        #expect(capability.supportsResetWindowPace(window: monthlyMCP, now: now))
        #expect(capability.usesInferredMonthlyDuration(window: monthlyMCP))
        #expect(!capability.supportsResetWindowPace(window: rollingThirtyDay, now: now))
        #expect(!capability.usesInferredMonthlyDuration(window: rollingThirtyDay))
        #expect(capability.resolvedKind(slot: .primary, window: rollingThirtyDay, now: now) == nil)
        #expect(capability.resolvedResetWindowForPace(rollingThirtyDay) == rollingThirtyDay)
    }

    private static func window(
        minutes: Int?,
        resetsAt: Date?,
        resetDescription: String? = nil) -> RateWindow
    {
        RateWindow(
            usedPercent: 50,
            windowMinutes: minutes,
            resetsAt: resetsAt,
            resetDescription: resetDescription)
    }

    /// Expected provider-specific reset-window behavior, including newly declared capabilities.
    private static func expectedSupportsResetWindowPace(
        provider: UsageProvider,
        window: RateWindow,
        now: Date) -> Bool
    {
        switch provider {
        case .copilot:
            return window.resetsAt != nil
        case .cursor:
            return window.windowMinutes != nil
        case .grok:
            guard GrokProviderDescriptor.primaryLabel(window: window, now: now) == "Weekly",
                  let resetsAt = window.resetsAt
            else { return false }
            let windowMinutes = window.windowMinutes ?? self.weeklyWindowMinutes
            let timeUntilReset = resetsAt.timeIntervalSince(now)
            return windowMinutes > 0
                && timeUntilReset > 0
                && timeUntilReset <= TimeInterval(windowMinutes) * 60
        case .kimi:
            return window.windowMinutes == self.weeklyWindowMinutes
        case .zai:
            return window.windowMinutes == self.monthlyWindowSentinelMinutes
                && window.resetDescription == "MCP"
        case .amp:
            return window.windowMinutes != nil && window.resetDescription?.hasPrefix("renews in ") == true
        case .alibaba, .alibabatokenplan, .claude, .codex, .commandcode, .doubao, .kiro, .mimo, .notion, .ollama,
             .opencodego, .stepfun:
            return window.windowMinutes == self.monthlyWindowSentinelMinutes
        default:
            return false
        }
    }

    private static func legacyUsesInferredMonthlyDuration(
        provider: UsageProvider,
        window: RateWindow) -> Bool
    {
        switch provider {
        case .copilot:
            window.windowMinutes == nil
        case .zai:
            window.windowMinutes == self.monthlyWindowSentinelMinutes
                && window.resetDescription == "MCP"
        case .alibaba, .alibabatokenplan, .claude, .commandcode, .doubao, .kiro, .mimo, .notion, .ollama,
             .opencodego, .stepfun:
            window.windowMinutes == self.monthlyWindowSentinelMinutes
        default:
            false
        }
    }
}
