import CodexBarCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

struct Sub2APIIconWindowTests {
    private static let now = Date(timeIntervalSince1970: 1_783_771_200)

    @Test(arguments: [
        ("5h", "7d"),
        ("5H", "7D"),
    ])
    func `icon windows fall back to 5h and 7d rate limits without mutating snapshot`(
        shortWindow: String,
        weeklyWindow: String) async throws
    {
        let snapshot = try await Self.fetch("""
        {
          "mode": "quota_limited",
          "isValid": true,
          "status": "active",
          "rate_limits": [
            {
              "window": "\(shortWindow)",
              "limit": 20,
              "used": 5,
              "remaining": 15,
              "reset_at": "2026-07-11T12:30:00Z"
            },
            {
              "window": "\(weeklyWindow)",
              "limit": 200,
              "used": 40,
              "remaining": 160,
              "reset_at": "2026-07-17T00:00:00Z"
            }
          ]
        }
        """)

        let windows = Self.iconWindows(snapshot)
        let primary = try #require(windows.primary)
        let secondary = try #require(windows.secondary)

        #expect(primary.usedPercent == 25)
        #expect(primary.remainingPercent == 75)
        #expect(primary.windowMinutes == 300)
        #expect(primary.resetsAt == Date(timeIntervalSince1970: 1_783_773_000))

        #expect(secondary.usedPercent == 20)
        #expect(secondary.remainingPercent == 80)
        #expect(secondary.windowMinutes == 10080)
        #expect(secondary.resetsAt == Date(timeIntervalSince1970: 1_784_246_400))

        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.tertiary == nil)
        #expect(snapshot.extraRateWindows?.map(\.id) == [shortWindow, weeklyWindow])
    }

    @Test
    func `standard subscription windows keep precedence over rate limits`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "mode": "unrestricted",
          "planName": "Claude Team",
          "subscription": {
            "daily_usage_usd": 30,
            "weekly_usage_usd": 60,
            "monthly_usage_usd": 90,
            "daily_limit_usd": 100,
            "weekly_limit_usd": 100,
            "monthly_limit_usd": 100
          },
          "rate_limits": [
            { "window": "5h", "limit": 20, "used": 5, "remaining": 15 },
            { "window": "7d", "limit": 200, "used": 40, "remaining": 160 }
          ]
        }
        """)

        let windows = Self.iconWindows(snapshot)
        let primary = try #require(windows.primary)
        let secondary = try #require(windows.secondary)

        #expect(primary == snapshot.primary)
        #expect(primary.usedPercent == 30)
        #expect(primary.remainingPercent == 70)
        #expect(primary.windowMinutes == 1440)

        #expect(secondary == snapshot.secondary)
        #expect(secondary.usedPercent == 60)
        #expect(secondary.remainingPercent == 40)
        #expect(secondary.windowMinutes == 10080)
    }

    @Test
    func `standard quota keeps primary lane while missing secondary falls back to 7d`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "mode": "quota_limited",
          "isValid": true,
          "quota": { "limit": 100, "used": 35, "remaining": 65, "unit": "USD" },
          "rate_limits": [
            { "window": "5h", "limit": 20, "used": 5, "remaining": 15 },
            { "window": "7d", "limit": 200, "used": 40, "remaining": 160 }
          ]
        }
        """)

        let windows = Self.iconWindows(snapshot)
        let primary = try #require(windows.primary)
        let secondary = try #require(windows.secondary)

        #expect(primary == snapshot.primary)
        #expect(primary.usedPercent == 35)
        #expect(primary.remainingPercent == 65)

        #expect(secondary.usedPercent == 20)
        #expect(secondary.remainingPercent == 80)
        #expect(secondary.windowMinutes == 10080)
        #expect(snapshot.secondary == nil)
    }

    @Test
    func `missing subscription daily lane falls back to 5h while weekly keeps precedence`() async throws {
        let snapshot = try await Self.fetch("""
        {
          "mode": "unrestricted",
          "subscription": {
            "weekly_usage_usd": 140,
            "weekly_limit_usd": 200
          },
          "rate_limits": [
            { "window": "5h", "limit": 20, "used": 10, "remaining": 10 },
            { "window": "7d", "limit": 200, "used": 40, "remaining": 160 }
          ]
        }
        """)

        let windows = Self.iconWindows(snapshot)
        let primary = try #require(windows.primary)
        let secondary = try #require(windows.secondary)

        #expect(primary.usedPercent == 50)
        #expect(primary.remainingPercent == 50)
        #expect(primary.windowMinutes == 300)
        #expect(snapshot.primary == nil)

        #expect(secondary == snapshot.secondary)
        #expect(secondary.usedPercent == 70)
        #expect(secondary.remainingPercent == 30)
    }

    @Test(arguments: [
        (false, 75.0, 80.0),
        (true, 25.0, 20.0),
    ])
    func `resolved icon windows support both used and remaining meter percentages`(
        showUsed: Bool,
        expectedPrimary: Double,
        expectedSecondary: Double) async throws
    {
        let snapshot = try await Self.fetch("""
        {
          "mode": "quota_limited",
          "isValid": true,
          "rate_limits": [
            { "window": "5h", "limit": 20, "used": 5, "remaining": 15 },
            { "window": "7d", "limit": 200, "used": 40, "remaining": 160 }
          ]
        }
        """)

        let windows = Self.iconWindows(snapshot)
        let primaryPercent = showUsed ? windows.primary?.usedPercent : windows.primary?.remainingPercent
        let secondaryPercent = showUsed ? windows.secondary?.usedPercent : windows.secondary?.remainingPercent

        #expect(primaryPercent == expectedPrimary)
        #expect(secondaryPercent == expectedSecondary)
    }

    @Test(arguments: [
        ("5h", 30.0 as Double?, nil as Double?),
        ("7d", nil as Double?, 30.0 as Double?),
        ("1d", nil as Double?, nil as Double?),
        ("30d", nil as Double?, nil as Double?),
    ])
    func `partial and non-matching rate limits preserve missing icon lanes`(
        windowID: String,
        expectedPrimaryUsed: Double?,
        expectedSecondaryUsed: Double?) async throws
    {
        let snapshot = try await Self.fetch("""
        {
          "mode": "quota_limited",
          "isValid": true,
          "rate_limits": [
            { "window": "\(windowID)", "limit": 100, "used": 30, "remaining": 70 }
          ]
        }
        """)

        let windows = Self.iconWindows(snapshot)
        #expect(windows.primary?.usedPercent == expectedPrimaryUsed)
        #expect(windows.primary?.remainingPercent == expectedPrimaryUsed.map { 100 - $0 })
        #expect(windows.secondary?.usedPercent == expectedSecondaryUsed)
        #expect(windows.secondary?.remainingPercent == expectedSecondaryUsed.map { 100 - $0 })
    }

    @Test
    func `balance-only and unknown-usage windows leave icon lanes empty`() async throws {
        let balanceOnly = try await Self.fetch(#"{"mode":"unrestricted","isValid":true,"balance":5}"#)
        let balanceWindows = Self.iconWindows(balanceOnly)
        #expect(balanceWindows.primary == nil)
        #expect(balanceWindows.secondary == nil)

        let unknownUsage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "5h",
                    title: "5 hour limit",
                    window: RateWindow(usedPercent: 100, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                    usageKnown: false),
                NamedRateWindow(
                    id: "7d",
                    title: "7 day limit",
                    window: RateWindow(usedPercent: 100, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
                    usageKnown: false),
            ],
            updatedAt: Self.now)
        let unknownWindows = Self.iconWindows(unknownUsage)
        #expect(unknownWindows.primary == nil)
        #expect(unknownWindows.secondary == nil)
    }

    private static func iconWindows(_ snapshot: UsageSnapshot) -> ProviderUsageWindowPair {
        ProviderDescriptorRegistry.descriptor(for: .sub2api).presentation.iconWindows(
            context: ProviderIconWindowContext(
                snapshot: snapshot,
                secondaryOverrideWindowID: nil,
                now: Self.now))
    }

    private static func fetch(_ body: String) async throws -> UsageSnapshot {
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "sub2api",
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
                return (Data(body.utf8), response)
            })
        return try await runtime.fetchUsage(
            settings: [Sub2APISettingsReader.baseURLEnvironmentKey: "https://api.example.com"],
            secrets: [Sub2APISettingsReader.apiKeyEnvironmentKey: "fixture-key"],
            now: Self.now)
    }
}
