import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct KimiMenuBarWindowTests {
    @Test
    func `exhausted membership takes precedence over reset Code windows`() throws {
        let monthly = Self.monthly(used: 100)
        let weekly = Self.window(used: 0, minutes: 10080)
        let session = Self.window(used: 0, minutes: 300)
        #expect(try Self.resolve(primary: weekly, secondary: session, extra: monthly) == monthly.window)
    }

    @Test(arguments: [
        nil,
        Self.monthly(used: 99),
        Self.monthly(used: 100, known: false),
        NamedRateWindow(id: "unrelated", title: "Other", window: Self.window(used: 100, minutes: nil)),
    ])
    func `only known exhausted monthly usage overrides the session`(extra: NamedRateWindow?) throws {
        let session = Self.window(used: 25, minutes: 300)
        #expect(try Self.resolve(
            primary: Self.window(used: 50, minutes: 10080),
            secondary: session,
            extra: extra) == session)
    }

    @Test(arguments: [false, true])
    func `Code exhaustion still takes precedence over partial membership`(weeklyExhausted: Bool) throws {
        let weekly = Self.window(used: weeklyExhausted ? 100 : 0, minutes: 10080)
        let session = Self.window(used: weeklyExhausted ? 0 : 100, minutes: 300)
        #expect(try Self.resolve(primary: weekly, secondary: session, extra: Self.monthly(used: 50)) ==
            (weeklyExhausted ? weekly : session))
    }

    @Test(arguments: [
        ProviderMenuBarMetric.primary,
        .secondary,
        .primaryAndSecondary,
        .tertiary,
        .extraUsage,
        .average,
        .monthlyPlan,
    ])
    func `explicit metrics keep their standard resolution`(metric: ProviderMenuBarMetric) {
        let resolution = Self.resolution(
            metric: metric,
            primary: Self.window(used: 0, minutes: 10080),
            secondary: Self.window(used: 0, minutes: 300),
            extra: Self.monthly(used: 100))
        guard case .unhandled = resolution else {
            Issue.record("Kimi must leave explicit metric selection to the standard resolver")
            return
        }
    }

    @Test
    func `status indicator resolves monthly automatically and preserves explicit Code windows`() {
        let weekly = Self.window(used: 20, minutes: 10080)
        let session = Self.window(used: 0, minutes: 300)
        let monthly = Self.monthly(used: 100)
        let snapshot = UsageSnapshot(
            primary: weekly, secondary: session, extraRateWindows: [monthly], updatedAt: Date())
        for (preference, expected) in [
            (MenuBarMetricPreference.automatic, monthly.window), (.primary, weekly), (.secondary, session),
        ] {
            #expect(MenuBarMetricWindowResolver.rateWindow(
                preference: preference, provider: .kimi, snapshot: snapshot, supportsAverage: false) == expected)
        }
    }

    @Test
    func `expired exhausted monthly usage does not override live Code windows`() throws {
        let weekly = Self.window(used: 20, minutes: 10080)
        let session = Self.window(used: 15, minutes: 300)
        for offset: TimeInterval in [0, -60] {
            let expired = Self.monthly(used: 100, resetsAt: Self.now.addingTimeInterval(offset))
            #expect(try Self.resolve(primary: weekly, secondary: session, extra: expired) == session)
        }
        let active = Self.monthly(used: 100, resetsAt: Self.now.addingTimeInterval(3600))
        #expect(try Self.resolve(primary: weekly, secondary: session, extra: active) == active.window)
    }

    @Test
    func `lapsed monthly-only snapshot falls back to the monthly gauge`() throws {
        let monthly = Self.monthly(used: 35, resetsAt: Self.now.addingTimeInterval(3600))
        #expect(try Self.resolve(primary: nil, secondary: nil, extra: monthly) == monthly.window)

        let snapshot = UsageSnapshot(
            primary: nil, secondary: nil, extraRateWindows: [monthly], updatedAt: Self.now)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .automatic,
            provider: .kimi,
            snapshot: snapshot,
            supportsAverage: false,
            now: Self.now) == monthly.window)

        let expired = Self.monthly(used: 100, resetsAt: Self.now)
        #expect(try Self.resolve(primary: nil, secondary: nil, extra: expired) == nil)
        let unknown = Self.monthly(used: 35, known: false)
        #expect(try Self.resolve(primary: nil, secondary: nil, extra: unknown) == nil)
    }

    private static let now = Date(timeIntervalSince1970: 1_788_000_000)

    private static func resolve(
        primary: RateWindow?, secondary: RateWindow?, extra: NamedRateWindow?) throws -> RateWindow?
    {
        guard case let .resolved(window) = resolution(
            metric: .automatic, primary: primary, secondary: secondary, extra: extra)
        else {
            Issue.record("Kimi automatic metric should resolve")
            return nil
        }
        return window
    }

    private static func resolution(
        metric: ProviderMenuBarMetric, primary: RateWindow?, secondary: RateWindow?, extra: NamedRateWindow?)
        -> ProviderMenuBarWindowResolution
    {
        KimiProviderDescriptor.descriptor.presentation.menuBarWindow(context: .init(
            metric: metric,
            snapshot: UsageSnapshot(
                primary: primary, secondary: secondary, extraRateWindows: extra.map { [$0] }, updatedAt: self.now),
            supportsAverage: false,
            prioritizesExhaustedQuotas: false,
            now: self.now))
    }

    private static func monthly(used: Double, known: Bool = true, resetsAt: Date? = nil) -> NamedRateWindow {
        NamedRateWindow(
            id: "kimi-monthly",
            title: "Total usage",
            window: self.window(
                used: used,
                minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes,
                resetsAt: resetsAt),
            usageKnown: known)
    }

    private static func window(used: Double, minutes: Int?, resetsAt: Date? = nil) -> RateWindow {
        RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: resetsAt, resetDescription: nil)
    }
}
