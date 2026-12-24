import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeWebUsageExtraWindowTests {
    @Test
    func `boolean scoped percentages do not become zero or one percent`() throws {
        let json = #"""
        {"five_hour":{"utilization":12},"limits":[
          {"kind":"weekly_scoped","group":"weekly","percent":true,"scope":{"model":{"display_name":"Fable"}}},
          {"kind":"weekly_scoped","group":"weekly","percent":false,"scope":{"model":{"display_name":"Story"}}}
        ]}
        """#
        let data = Data(json.utf8)
        let web = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        let oauth = try ClaudeUsageFetcher._mapOAuthUsageForTesting(data)
        #expect(web.extraRateWindows.isEmpty)
        #expect(oauth.extraRateWindows.isEmpty)
    }

    @Test
    func `parses claude web API sonnet usage response`() throws {
        let json = """
        {
          "five_hour": { "utilization": 9, "resets_at": "2025-12-23T16:00:00.000Z" },
          "seven_day_sonnet": { "utilization": 6, "resets_at": "2025-12-30T23:00:00.000Z" }
        }
        """
        let data = Data(json.utf8)
        let parsed = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        #expect(parsed.opusPercentUsed == 6)
    }

    @Test
    func `web model window keeps its own reset without a shared weekly window`() throws {
        let json = """
        {
          "seven_day_sonnet": { "utilization": 6, "resets_at": "2025-12-30T23:00:00Z" }
        }
        """
        let webData = try ClaudeWebAPIFetcher.parseUsageResponse(Data(json.utf8))
        let window = try #require(ClaudeUsageFetcher.webModelWindow(from: webData))

        #expect(window.usedPercent == 6)
        #expect(window.windowMinutes == 7 * 24 * 60)
        #expect(window.resetsAt == ISO8601DateFormatter().date(from: "2025-12-30T23:00:00Z"))
    }

    @Test(arguments: ["seven_day_sonnet", "seven_day_opus"])
    func `web model window prefers its own reset over the shared weekly reset`(modelKey: String) throws {
        let json = """
        {
          "seven_day": { "utilization": 42, "resets_at": "2025-12-29T23:00:00Z" },
          "\(modelKey)": { "utilization": 6, "resets_at": "2025-12-30T23:00:00Z" }
        }
        """
        let webData = try ClaudeWebAPIFetcher.parseUsageResponse(Data(json.utf8))
        let window = try #require(ClaudeUsageFetcher.webModelWindow(from: webData))

        #expect(window.usedPercent == 6)
        #expect(window.resetsAt == ISO8601DateFormatter().date(from: "2025-12-30T23:00:00Z"))
    }

    @Test
    func `web model window falls back to the shared weekly reset when its own is missing`() throws {
        let json = """
        {
          "seven_day": { "utilization": 42, "resets_at": "2025-12-29T23:00:00Z" },
          "seven_day_sonnet": { "utilization": 6 }
        }
        """
        let webData = try ClaudeWebAPIFetcher.parseUsageResponse(Data(json.utf8))
        let window = try #require(ClaudeUsageFetcher.webModelWindow(from: webData))

        #expect(window.usedPercent == 6)
        #expect(window.resetsAt == ISO8601DateFormatter().date(from: "2025-12-29T23:00:00Z"))
    }

    @Test(arguments: ["2025-12-29T23:00:00Z", nil])
    func `web fetch publishes the model window with its own weekly reset`(sharedReset: String?) async throws {
        let shared = sharedReset.map { #""seven_day": { "utilization": 42, "resets_at": "\#($0)" },"# } ?? ""
        let usageBody = """
        {
          \(shared)
          "seven_day_sonnet": { "utilization": 6, "resets_at": "2025-12-30T23:00:00Z" }
        }
        """
        let fetcher = ClaudeUsageFetcher(
            browserDetection: BrowserDetection(cacheTTL: 0),
            environment: [:],
            dataSource: .web,
            manualCookieHeader: "sessionKey=sk-ant-fixture-token",
            includePrepaidBalance: false)
        let usage = try await ClaudeWebTestFixture.withClaudeWebStub(handler: { request in
            let url = try #require(request.url)
            guard url.path == "/api/organizations/org-123/usage" else {
                return try ClaudeWebTestFixture.response(for: request, setCookie: nil)
            }
            return ClaudeWebTestFixture.jsonResponse(url: url, body: usageBody, setCookie: nil)
        }, operation: {
            try await fetcher.loadLatestUsage()
        })
        let snapshot = ClaudeOAuthFetchStrategy.snapshot(from: usage)

        #expect(snapshot.tertiary?.usedPercent == 6)
        #expect(snapshot.tertiary?.resetsAt == ISO8601DateFormatter().date(from: "2025-12-30T23:00:00Z"))
        #expect(snapshot.secondary?.resetsAt == sharedReset.flatMap { ISO8601DateFormatter().date(from: $0) })
    }

    @Test
    func `parses Claude prepaid credits in minor units`() throws {
        let data = Data(#"{"amount":10000,"currency":"usd"}"#.utf8)
        let cost = try #require(ClaudeWebAPIFetcher._parsePrepaidCreditsForTesting(data))

        #expect(cost.balance == 100)
        #expect(cost.currencyCode == "USD")
        #expect(cost.used == 0)
        #expect(cost.limit == 0)
    }

    @Test
    func `rejects invalid Claude prepaid credit balances`() {
        let negative = Data(#"{"amount":-1,"currency":"USD"}"#.utf8)
        let missingCurrency = Data(#"{"amount":10000}"#.utf8)
        let booleanAmount = Data(#"{"amount":true,"currency":"USD"}"#.utf8)

        #expect(ClaudeWebAPIFetcher._parsePrepaidCreditsForTesting(negative) == nil)
        #expect(ClaudeWebAPIFetcher._parsePrepaidCreditsForTesting(missingCurrency) == nil)
        #expect(ClaudeWebAPIFetcher._parsePrepaidCreditsForTesting(booleanAmount) == nil)
    }

    @Test
    func `merges Claude prepaid balance into primary O auth cost`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let primary = ProviderCostSnapshot(
            used: 5,
            limit: 20,
            currencyCode: "USD",
            period: "Monthly cap",
            updatedAt: now)
        let web = ProviderCostSnapshot(
            used: 0,
            limit: 0,
            currencyCode: "usd",
            period: "Extra usage",
            balance: 100,
            updatedAt: now.addingTimeInterval(1))

        let merged = try #require(ClaudeUsageFetcher.mergeProviderCost(
            primary: primary,
            web: web))

        #expect(merged.used == 5)
        #expect(merged.limit == 20)
        #expect(merged.period == "Monthly cap")
        #expect(merged.balance == 100)
        #expect(merged.updatedAt == now)
    }

    @Test
    func `does not merge Claude prepaid balance with a different currency`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let primary = ProviderCostSnapshot(
            used: 5,
            limit: 20,
            currencyCode: "USD",
            period: "Monthly cap",
            updatedAt: now)
        let web = ProviderCostSnapshot(
            used: 0,
            limit: 0,
            currencyCode: "EUR",
            period: "Extra usage",
            balance: 100,
            updatedAt: now)

        let merged = try #require(ClaudeUsageFetcher.mergeProviderCost(
            primary: primary,
            web: web))

        #expect(merged == primary)
    }

    @Test
    func `web extras preserve OAuth credential ownership evidence`() {
        let primaryCost = ProviderCostSnapshot(
            used: 5,
            limit: 20,
            currencyCode: "USD",
            period: "Monthly cap",
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let snapshot = ClaudeUsageSnapshot(
            primary: RateWindow(usedPercent: 7, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            opus: nil,
            providerCost: primaryCost,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_001),
            accountEmail: "user@example.com",
            accountOrganization: "org-123",
            loginMethod: "Pro",
            rawText: nil,
            oauthKeychainPersistentRefHash: "persistent-ref",
            oauthHistoryOwnerIdentifier: "history-owner",
            oauthCredentialOwner: .claudeCLI,
            oauthKeychainCredentialUnavailable: true)
        let webCost = ProviderCostSnapshot(
            used: 0,
            limit: 0,
            currencyCode: "USD",
            period: "Extra usage",
            balance: 100,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_002))

        let enriched = snapshot.replacingWebExtras(
            extraRateWindows: [],
            providerCost: webCost)

        #expect(enriched.providerCost == webCost)
        #expect(enriched.oauthCredentialOwner == .claudeCLI)
        #expect(enriched.oauthKeychainPersistentRefHash == "persistent-ref")
        #expect(enriched.oauthHistoryOwnerIdentifier == "history-owner")
        #expect(enriched.oauthKeychainCredentialUnavailable)
    }

    @Test
    func `web extras require the same Claude account and organization`() {
        let snapshot = ClaudeUsageSnapshot(
            primary: RateWindow(usedPercent: 7, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            opus: nil,
            providerCost: nil,
            updatedAt: Date(),
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: "Pro",
            rawText: nil)
        let webData = ClaudeWebAPIFetcher.WebUsageData(
            sessionPercentUsed: 7,
            sessionResetsAt: nil,
            weeklyPercentUsed: nil,
            weeklyResetsAt: nil,
            opusPercentUsed: nil,
            extraRateWindows: [],
            extraUsageCost: nil,
            accountOrganization: "Test Org",
            accountOrganizationID: "org-123",
            accountEmail: "user@example.com",
            loginMethod: "Pro")

        #expect(ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: snapshot,
            webData: webData,
            oauthProfile: OAuthProfileResponse(
                emailAddress: "user@example.com",
                organizationUuid: "org-123")))
        #expect(!ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: snapshot,
            webData: webData,
            oauthProfile: OAuthProfileResponse(
                emailAddress: "other@example.com",
                organizationUuid: "org-123")))
        #expect(!ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: snapshot,
            webData: webData,
            oauthProfile: OAuthProfileResponse(
                emailAddress: "user@example.com",
                organizationUuid: "org-other")))
    }

    @Test(arguments: [false, true], [false, true])
    func `CLI web extras require matching emails even when organization names match`(
        primaryHasEmail: Bool,
        webHasEmail: Bool)
    {
        let snapshot = Self.identitySnapshot(email: primaryHasEmail ? " USER@example.com " : nil)
        let webData = Self.identityWebData(email: webHasEmail ? "user@example.com" : nil)

        #expect(ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: snapshot,
            webData: webData,
            oauthProfile: nil) == (primaryHasEmail && webHasEmail))
    }

    @Test
    func `CLI matching emails still reject known organization mismatch`() {
        #expect(!ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: Self.identitySnapshot(email: "user@example.com"),
            webData: Self.identityWebData(email: "user@example.com", organization: "Other Team"),
            oauthProfile: nil))
    }

    @Test
    func `OAuth organization UUID retains identity when account email is unavailable`() {
        #expect(ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: Self.identitySnapshot(email: nil),
            webData: Self.identityWebData(email: nil),
            oauthProfile: OAuthProfileResponse(emailAddress: nil, organizationUuid: "org-123")))
        #expect(!ClaudeUsageFetcher.webExtrasAccountMatches(
            snapshot: Self.identitySnapshot(email: nil),
            webData: Self.identityWebData(email: nil),
            oauthProfile: OAuthProfileResponse(emailAddress: nil, organizationUuid: nil)))
    }

    private static func identitySnapshot(email: String?) -> ClaudeUsageSnapshot {
        ClaudeUsageSnapshot(
            primary: RateWindow(usedPercent: 7, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            opus: nil,
            providerCost: nil,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            accountEmail: email,
            accountOrganization: "Shared Team",
            loginMethod: "Pro",
            rawText: nil)
    }

    private static func identityWebData(
        email: String?,
        organization: String = "Shared Team") -> ClaudeWebAPIFetcher.WebUsageData
    {
        ClaudeWebAPIFetcher.WebUsageData(
            sessionPercentUsed: 7,
            sessionResetsAt: nil,
            weeklyPercentUsed: nil,
            weeklyResetsAt: nil,
            opusPercentUsed: nil,
            extraRateWindows: [],
            extraUsageCost: nil,
            accountOrganization: organization,
            accountOrganizationID: "org-123",
            accountEmail: email,
            loginMethod: "Pro")
    }

    @Test
    func `ignores merged claude web API omelette usage window`() throws {
        let json = """
        {
          "five_hour": { "utilization": 9, "resets_at": "2025-12-23T16:00:00.000Z" },
          "seven_day_omelette": { "utilization": 26, "resets_at": "2025-12-30T23:00:00.000Z" },
          "seven_day_cowork": { "utilization": 11, "resets_at": "2025-12-31T23:00:00.000Z" }
        }
        """
        let data = Data(json.utf8)
        let parsed = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        #expect(parsed.extraRateWindows.count == 1)
        #expect(parsed.extraRateWindows.contains { $0.id == "claude-design" } == false)
        #expect(parsed.extraRateWindows.first(where: { $0.id == "claude-routines" })?.window.usedPercent == 11)
    }

    @Test
    func `omits routines window when claude web API cowork is null`() throws {
        let json = """
        {
          "five_hour": { "utilization": 9, "resets_at": "2025-12-23T16:00:00.000Z" },
          "seven_day_omelette": { "utilization": 26, "resets_at": "2025-12-30T23:00:00.000Z" },
          "seven_day_cowork": null
        }
        """
        let data = Data(json.utf8)
        let parsed = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        #expect(parsed.extraRateWindows.contains { $0.id == "claude-routines" } == false)
        #expect(parsed.extraRateWindows.contains { $0.id == "claude-design" } == false)
    }

    @Test
    func `surfaces Fable scoped weekly limit from claude web API limits array`() throws {
        // Real shape observed 2026-07-03 from claude.ai/api/organizations/{org}/usage during
        // Anthropic's Fable 5 promotional access window (up to 50% of the weekly limit).
        let data = try Self.scopedUsage(
            models: [("Fable", 5)], session: 16, weekly: 10, routines: nil, includeAggregateLimits: true)
        let parsed = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        let fable = parsed.extraRateWindows.first(where: { $0.id == "claude-weekly-scoped-fable" })
        #expect(fable?.title == "Fable only")
        #expect(fable?.window.usedPercent == 5)
        #expect(fable?.window.resetsAt != nil)
    }

    @Test
    func `orders scoped weekly windows before daily routines`() throws {
        let data = try Self.scopedUsage(models: [("Fable", 29)])
        let parsed = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        #expect(parsed.extraRateWindows.map(\.title) == ["Fable only", "Daily Routines"])
    }

    @Test
    func `keeps multiple scoped weekly windows in payload order before routines`() throws {
        let data = try Self.scopedUsage(models: [("Opus", 12), ("Fable", 29)])
        let parsed = try ClaudeWebAPIFetcher.parseUsageResponse(data)
        #expect(parsed.extraRateWindows.map(\.title) == ["Opus only", "Fable only", "Daily Routines"])
    }

    private static func scopedUsage(
        models: [(String, Double)],
        session: Double = 9,
        weekly: Double = 20,
        routines: Double? = 11,
        includeAggregateLimits: Bool = false) throws -> Data
    {
        let sessionReset = "2026-07-03T00:30:00.440902+00:00"
        let weeklyReset = "2026-07-08T09:00:00.440924+00:00"
        var limits: [[String: Any]] = models.map { model, percent in
            [
                "kind": "weekly_scoped", "group": "weekly", "percent": percent,
                "resets_at": "2026-07-08T09:00:00.441154+00:00",
                "scope": ["model": ["id": NSNull(), "display_name": model], "surface": NSNull()],
                "is_active": false,
            ]
        }
        if includeAggregateLimits {
            limits.insert(contentsOf: [
                [
                    "kind": "session",
                    "group": "session",
                    "percent": session,
                    "resets_at": sessionReset,
                    "scope": NSNull(),
                    "is_active": true,
                ],
                [
                    "kind": "weekly_all",
                    "group": "weekly",
                    "percent": weekly,
                    "resets_at": weeklyReset,
                    "scope": NSNull(),
                    "is_active": false,
                ],
            ], at: 0)
        }
        var response: [String: Any] = [
            "five_hour": ["utilization": session, "resets_at": sessionReset],
            "seven_day": ["utilization": weekly, "resets_at": weeklyReset],
            "limits": limits,
        ]
        if let routines {
            response["seven_day_cowork"] = ["utilization": routines, "resets_at": weeklyReset]
        }
        return try JSONSerialization.data(withJSONObject: response)
    }
}
