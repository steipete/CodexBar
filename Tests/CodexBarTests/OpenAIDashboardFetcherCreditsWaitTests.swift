import Foundation
import Testing
@testable import CodexBarCore

struct OpenAIDashboardFetcherCreditsWaitTests {
    @Test
    func `subscription enrichment changes only subscription metadata`() {
        let snapshot = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            codeReviewRemainingPercent: 90,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            creditsRemaining: 10,
            accountPlan: "Pro",
            updatedAt: Date(timeIntervalSince1970: 1000.0))
        let renewal = Date(timeIntervalSince1970: 2000.0)

        let enriched = snapshot.withSubscriptionMetadata(.init(expiresAt: nil, renewsAt: renewal))

        #expect(enriched.signedInEmail == snapshot.signedInEmail)
        #expect(enriched.creditsRemaining == snapshot.creditsRemaining)
        #expect(enriched.accountPlan == snapshot.accountPlan)
        #expect(enriched.updatedAt == snapshot.updatedAt)
        #expect(enriched.subscriptionRenewsAt == renewal)
        #expect(enriched.subscriptionExpiresAt == nil)
    }

    struct CreditsReadinessCase: Sendable {
        let name: String
        let signalOffset: TimeInterval
        var headerOffset: TimeInterval?
        var didScroll = false
        let expected: Bool
    }

    @Test(arguments: [
        CreditsReadinessCase(name: "scroll request", signalOffset: -10, didScroll: true, expected: true),
        .init(name: "empty visible table", signalOffset: -10, headerOffset: -1, expected: true),
        .init(name: "visible header grace expired", signalOffset: -10, headerOffset: -3, expected: false),
        .init(name: "first dashboard signal", signalOffset: -2, expected: true),
        .init(name: "header never appears", signalOffset: -7, expected: false),
    ])
    func `credits history readiness`(testCase: CreditsReadinessCase) {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(OpenAIDashboardFetcher.shouldWaitForCreditsHistory(.init(
            now: now,
            anyDashboardSignalAt: now.addingTimeInterval(testCase.signalOffset),
            creditsHeaderVisibleAt: testCase.headerOffset.map { now.addingTimeInterval($0) },
            creditsHeaderPresent: testCase.headerOffset != nil,
            creditsHeaderInViewport: testCase.headerOffset != nil,
            didScrollToCredits: testCase.didScroll)) == testCase.expected, Comment(rawValue: testCase.name))
    }

    @Test(arguments: [(1.0, true), (5.0, false)])
    func `usage breakdown recovery grace`(age: TimeInterval, expected: Bool) {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(OpenAIDashboardFetcher.shouldWaitForUsageBreakdownRecovery(.init(
            now: now, errorFirstSeenAt: now.addingTimeInterval(-age))) == expected)
    }

    struct ProbeReadinessCase: Sendable {
        let name: String
        let routeOffset: TimeInterval
        var signalOffset: TimeInterval?
        var email: String?
        let expected: Bool
    }

    @Test(arguments: [
        ProbeReadinessCase(name: "route without signals", routeOffset: -1, expected: true),
        .init(name: "signal without email", routeOffset: -3, signalOffset: -1, expected: true),
        .init(
            name: "signed in email",
            routeOffset: -0.2,
            signalOffset: -0.2,
            email: "user@example.com",
            expected: false),
        .init(name: "reloaded route", routeOffset: 0, expected: true),
    ])
    func `probe readiness`(testCase: ProbeReadinessCase) {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(OpenAIDashboardFetcher.shouldWaitForProbeReadiness(.init(
            now: now,
            usageRouteSeenAt: now.addingTimeInterval(testCase.routeOffset),
            dashboardSignalSeenAt: testCase.signalOffset.map { now.addingTimeInterval($0) },
            signedInEmail: testCase.email,
            hasDashboardSignal: testCase.signalOffset != nil)) == testCase.expected, Comment(rawValue: testCase.name))
    }

    @Test(arguments: [
        ("user@example.com", "Credits remaining 42", true),
        (nil, "Codex Analytics", false),
    ] as [(String?, String, Bool)])
    func `probe handoff requires confirmed email`(email: String?, body: String, expected: Bool) {
        let result = OpenAIDashboardFetcher.ProbeResult(
            href: "https://chatgpt.com/codex/cloud/settings/analytics#usage",
            loginRequired: false,
            workspacePicker: false,
            cloudflareInterstitial: false,
            signedInEmail: email,
            bodyText: body)
        #expect(OpenAIDashboardFetcher.shouldPreserveLoadedPageAfterProbe(result) == expected)
    }

    @Test
    func `sanitized timeout preserves positive caller deadline`() {
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(60) == 60)
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(25) == 25)
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(0.5) == 0.5)
    }

    @Test
    func `sanitized timeout falls back for invalid values`() {
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(0) == 1)
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(-5) == 1)
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(.infinity) == 1)
        #expect(OpenAIDashboardFetcher.sanitizedTimeout(.nan) == 1)
    }

    @Test
    func `deadline starts at call start and remaining timeout shrinks from there`() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let deadline = OpenAIDashboardFetcher.deadline(startingAt: start, timeout: 15)

        #expect(deadline.timeIntervalSince(start) == 15)

        let remaining = OpenAIDashboardFetcher.remainingTimeout(
            until: deadline,
            now: start.addingTimeInterval(14.5))
        #expect(remaining == 0.5)
    }

    @Test
    func `remaining timeout does not go negative`() {
        let deadline = Date(timeIntervalSinceReferenceDate: 2000)
        let remaining = OpenAIDashboardFetcher.remainingTimeout(
            until: deadline,
            now: deadline.addingTimeInterval(3))
        #expect(remaining == 0)
    }

    @Test
    func `usage route matcher accepts legacy settings route`() {
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/settings/usage"))
    }

    @Test
    func `usage route matcher accepts cloud settings route`() {
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/cloud/settings/usage"))
    }

    @Test
    func `usage route matcher accepts analytics route`() {
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/cloud/settings/analytics"))
    }

    @Test
    func `usage route matcher accepts analytics usage hash route`() {
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/cloud/settings/analytics#usage"))
    }

    @Test
    func `usage route matcher accepts trailing slash variants`() {
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/settings/usage/"))
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/cloud/settings/usage/"))
        #expect(OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex/cloud/settings/analytics/"))
    }

    @Test
    func `usage route matcher rejects unrelated routes`() {
        #expect(!OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/"))
        #expect(!OpenAIDashboardFetcher.isUsageRoute("https://chatgpt.com/codex"))
        #expect(!OpenAIDashboardFetcher.isUsageRoute(nil))
    }

    @Test(arguments: [
        ("https://chatgpt.com/#usage", true, false, false, false),
        ("https://chatgpt.com/", false, false, true, false),
        ("https://chatgpt.com/", false, false, false, true)
    ])
    func `usage route reload skips blocking states`(
        href: String,
        loginRequired: Bool,
        workspacePicker: Bool,
        cloudflareInterstitial: Bool,
        expected: Bool)
    {
        #expect(OpenAIDashboardFetcher.shouldReloadUsageRoute(
            href: href,
            loginRequired: loginRequired,
            workspacePicker: workspacePicker,
            cloudflareInterstitial: cloudflareInterstitial) == expected)
    }

    @Test
    func `dashboard requests prefer English localization`() throws {
        let url = try #require(URL(string: "https://chatgpt.com/codex/cloud/settings/analytics#usage"))
        let request = OpenAIDashboardFetcher.usageURLRequest(url: url)
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-US,en;q=0.9")
    }

    @Test
    func `usage api request carries cookies and English localization`() {
        let request = OpenAIDashboardFetcher.dashboardUsageAPIRequest(cookieHeader: "a=b")
        #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
        #expect(request.value(forHTTPHeaderField: "Cookie") == "a=b")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-US,en;q=0.9")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test
    func `identity api request carries cookies and English localization`() throws {
        let url = try #require(URL(string: "https://chatgpt.com/backend-api/me"))
        let request = OpenAIDashboardFetcher.dashboardIdentityAPIRequest(url: url, cookieHeader: "a=b")

        #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/me")
        #expect(request.value(forHTTPHeaderField: "Cookie") == "a=b")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-US,en;q=0.9")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test
    func `dashboard api requests accept shared deadline timeout clamps`() throws {
        let url = try #require(URL(string: "https://chatgpt.com/backend-api/me"))
        let usageRequest = OpenAIDashboardFetcher.dashboardUsageAPIRequest(
            cookieHeader: "a=b",
            timeout: 1.25)
        let identityRequest = OpenAIDashboardFetcher.dashboardIdentityAPIRequest(
            url: url,
            cookieHeader: "a=b",
            timeout: 0.75)

        #expect(usageRequest.timeoutInterval == 1.25)
        #expect(identityRequest.timeoutInterval == 0.75)
    }

    @Test
    func `usage api data maps language independent rate limits and credits`() throws {
        let json = """
        {
          "plan_type": "pro",
          "rate_limit": {
            "primary_window": {
              "used_percent": 12,
              "reset_at": 1700003600,
              "limit_window_seconds": 18000
            },
            "secondary_window": {
              "used_percent": 34,
              "reset_at": 1700604800,
              "limit_window_seconds": 604800
            }
          },
          "credits": {
            "has_credits": true,
            "unlimited": false,
            "balance": 42.5
          }
        }
        """
        let response = try CodexOAuthUsageFetcher._decodeUsageResponseForTesting(Data(json.utf8))
        let data = OpenAIDashboardFetcher.dashboardAPIData(from: response)

        #expect(data.primaryLimit?.usedPercent == 12)
        #expect(data.primaryLimit?.windowMinutes == 300)
        #expect(data.secondaryLimit?.usedPercent == 34)
        #expect(data.secondaryLimit?.windowMinutes == 10080)
        #expect(data.creditsRemaining == 42.5)
        #expect(data.accountPlan == "pro")
        #expect(data.hasUsageData)
    }

    @Test
    func `find first email searches nested api payloads`() {
        let json = """
        {
          "accounts": [
            { "profile": { "name": "Test" } },
            { "profile": { "email": "nested@example.com" } }
          ]
        }
        """

        #expect(OpenAIDashboardFetcher.findFirstEmail(inJSONData: Data(json.utf8)) == "nested@example.com")
    }

    @Test
    func `api merge prefers the page derived plan over the generic api plan`() {
        let previous = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            accountPlan: "Pro 5x",
            updatedAt: Date(timeIntervalSince1970: 1))
        let apiData = OpenAIDashboardFetcher.DashboardAPIData(
            accountID: "workspace-fixture",
            primaryLimit: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondaryLimit: nil,
            extraRateWindows: [],
            creditsRemaining: nil,
            codexCreditLimit: nil,
            accountPlan: "pro")

        let snapshot = OpenAIDashboardFetcher.snapshotByMergingAPI(
            apiData: apiData,
            verifiedEmail: "user@example.com",
            previous: previous,
            updatedAt: Date(timeIntervalSince1970: 2))

        #expect(snapshot.accountPlan == "Pro 5x")
    }

    @Test
    func `placeholder rows still wait for parsed credit events before extract accepts`() {
        let now = Date()
        // rowCount > 0 in the readiness probe skipped the pre-extract wait; the post-extract
        // guard must still hold while parsed events are empty and the grace window is open.
        let probe = OpenAIDashboardFetcher.ReadinessProbe(
            loginRequired: false,
            workspacePicker: false,
            cloudflareInterstitial: false,
            href: "https://chatgpt.com/codex/cloud/settings/analytics#usage",
            signedInEmail: "user@example.com",
            authStatus: "logged_in",
            creditsHeaderPresent: true,
            creditsHeaderInViewport: true,
            didScrollToCredits: false,
            rowCount: 3,
            usageBreakdownReady: true,
            hasCodeReviewSignal: false,
            hasDashboardSignal: true)

        #expect(OpenAIDashboardFetcher.shouldWaitForCreditsHistory(
            probe: probe,
            anyDashboardSignalAt: now.addingTimeInterval(-1),
            creditsHeaderVisibleAt: now.addingTimeInterval(-1),
            now: now))
        #expect(!OpenAIDashboardFetcher.shouldWaitForCreditsHistory(
            probe: probe,
            anyDashboardSignalAt: now.addingTimeInterval(-10),
            creditsHeaderVisibleAt: now.addingTimeInterval(-3),
            now: now))
    }

    @Test
    func `page scrape is skipped whenever the caller disables it`() {
        #expect(OpenAIDashboardFetcher.shouldSkipPageScrape(allowPageScrape: false))
        #expect(!OpenAIDashboardFetcher.shouldSkipPageScrape(allowPageScrape: true))
    }

    @Test
    func `api snapshot keeps previous credits history and overwrites live usage`() {
        let previous = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: 81,
            creditEvents: [
                CreditEvent(date: Date(timeIntervalSince1970: 1_700_000_000), service: "Codex", creditsUsed: 2),
            ],
            dailyBreakdown: [
                OpenAIDashboardDailyBreakdown(
                    day: "2026-04-19",
                    services: [OpenAIDashboardServiceUsage(service: "Codex", creditsUsed: 2)],
                    totalCreditsUsed: 2),
            ],
            usageBreakdown: [
                OpenAIDashboardDailyBreakdown(
                    day: "2026-04-19",
                    services: [OpenAIDashboardServiceUsage(service: "Codex", creditsUsed: 2)],
                    totalCreditsUsed: 2),
            ],
            creditsPurchaseURL: "https://chatgpt.com/checkout",
            primaryLimit: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            creditsRemaining: 10,
            updatedAt: Date(timeIntervalSince1970: 1))
        let apiData = OpenAIDashboardFetcher.DashboardAPIData(
            accountID: "workspace-fixture",
            primaryLimit: RateWindow(usedPercent: 44, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondaryLimit: nil,
            extraRateWindows: [],
            creditsRemaining: 7.5,
            codexCreditLimit: nil,
            accountPlan: "pro")
        let subscription = OpenAISubscriptionMetadata.parse(
            activeUntil: "2026-08-20T14:30:07Z",
            willRenew: true)

        let snapshot = OpenAIDashboardFetcher.snapshotByMergingAPI(
            apiData: apiData,
            verifiedEmail: "user@example.com",
            subscriptionResult: .success(subscription),
            previous: previous,
            updatedAt: Date(timeIntervalSince1970: 2))

        #expect(snapshot.signedInEmail == "user@example.com")
        #expect(snapshot.primaryLimit?.usedPercent == 44)
        #expect(snapshot.creditsRemaining == 7.5)
        #expect(snapshot.accountPlan == "pro")
        #expect(snapshot.creditEvents.count == 1)
        #expect(snapshot.dailyBreakdown.count == 1)
        #expect(snapshot.usageBreakdown.count == 1)
        #expect(snapshot.codeReviewRemainingPercent == 81)
        #expect(snapshot.creditsPurchaseURL == "https://chatgpt.com/checkout")
        #expect(snapshot.subscriptionRenewsAt != nil)
    }

    @Test
    func `subscription replacement clears the mutually exclusive previous date`() {
        let previous = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            subscriptionRenewsAt: Date(timeIntervalSince1970: 1_800_000_000),
            updatedAt: Date(timeIntervalSince1970: 1))
        let apiData = OpenAIDashboardFetcher.DashboardAPIData(
            accountID: "workspace-fixture",
            primaryLimit: nil,
            secondaryLimit: nil,
            extraRateWindows: [],
            creditsRemaining: nil,
            codexCreditLimit: nil,
            accountPlan: nil)
        let subscription = OpenAISubscriptionMetadata.parse(
            activeUntil: "2026-08-20T14:30:07Z",
            willRenew: false)

        let snapshot = OpenAIDashboardFetcher.snapshotByMergingAPI(
            apiData: apiData,
            verifiedEmail: "user@example.com",
            subscriptionResult: .success(subscription),
            previous: previous,
            updatedAt: Date(timeIntervalSince1970: 2))

        #expect(snapshot.subscriptionExpiresAt != nil)
        #expect(snapshot.subscriptionRenewsAt == nil)
    }

    @Test
    func `page field subscription replacement clears the mutually exclusive previous date`() {
        let previous = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            subscriptionRenewsAt: Date(timeIntervalSince1970: 1_800_000_000),
            updatedAt: Date(timeIntervalSince1970: 1))
        let incoming = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            subscriptionExpiresAt: Date(timeIntervalSince1970: 1_900_000_000),
            updatedAt: Date(timeIntervalSince1970: 2))
        let subscription = OpenAISubscriptionMetadata.parse(
            activeUntil: "2026-08-20T14:30:07Z",
            willRenew: false)

        let snapshot = OpenAIDashboardFetcher.fillingMissingPageFields(
            incoming,
            from: previous,
            subscriptionResult: .success(subscription))

        #expect(snapshot.subscriptionExpiresAt != nil)
        #expect(snapshot.subscriptionRenewsAt == nil)
    }

    @Test
    func `successful empty subscription response clears stale dates`() {
        let previous = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            subscriptionRenewsAt: Date(timeIntervalSince1970: 1_800_000_000),
            updatedAt: Date(timeIntervalSince1970: 1))
        let apiData = OpenAIDashboardFetcher.DashboardAPIData(
            accountID: "workspace-fixture",
            primaryLimit: nil,
            secondaryLimit: nil,
            extraRateWindows: [],
            creditsRemaining: nil,
            codexCreditLimit: nil,
            accountPlan: nil)

        let snapshot = OpenAIDashboardFetcher.snapshotByMergingAPI(
            apiData: apiData,
            verifiedEmail: "user@example.com",
            subscriptionResult: .success(nil),
            previous: previous,
            updatedAt: Date(timeIntervalSince1970: 2))

        #expect(snapshot.subscriptionExpiresAt == nil)
        #expect(snapshot.subscriptionRenewsAt == nil)
    }

    @Test
    func `empty scrape keeps previous page history`() {
        let previous = OpenAIDashboardSnapshot(
            signedInEmail: "keep@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: 70,
            creditEvents: [
                CreditEvent(date: Date(timeIntervalSince1970: 1_700_000_000), service: "Codex", creditsUsed: 3),
            ],
            dailyBreakdown: [
                OpenAIDashboardDailyBreakdown(
                    day: "2026-04-19",
                    services: [OpenAIDashboardServiceUsage(service: "Codex", creditsUsed: 3)],
                    totalCreditsUsed: 3),
            ],
            usageBreakdown: [
                OpenAIDashboardDailyBreakdown(
                    day: "2026-04-19",
                    services: [OpenAIDashboardServiceUsage(service: "Codex", creditsUsed: 3)],
                    totalCreditsUsed: 3),
            ],
            creditsPurchaseURL: "https://chatgpt.com/checkout",
            creditsRemaining: 8,
            subscriptionRenewsAt: Date(timeIntervalSince1970: 1_800_000_000),
            updatedAt: Date(timeIntervalSince1970: 1))
        let incoming = OpenAIDashboardSnapshot(
            signedInEmail: "keep@example.com",
            accountID: "workspace-fixture",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            primaryLimit: RateWindow(usedPercent: 50, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            creditsRemaining: 6,
            updatedAt: Date(timeIntervalSince1970: 2))

        let snapshot = OpenAIDashboardFetcher.fillingMissingPageFields(incoming, from: previous)
        #expect(snapshot.signedInEmail == "keep@example.com")
        #expect(snapshot.codeReviewRemainingPercent == 70)
        #expect(snapshot.creditEvents.count == 1)
        #expect(snapshot.dailyBreakdown.count == 1)
        #expect(snapshot.usageBreakdown.count == 1)
        #expect(snapshot.creditsPurchaseURL == "https://chatgpt.com/checkout")
        #expect(snapshot.primaryLimit?.usedPercent == 50)
        #expect(snapshot.creditsRemaining == 6)
        #expect(snapshot.subscriptionRenewsAt != nil)
    }

    @Test
    func `subscription api request carries cookies and English localization`() {
        let request = OpenAIDashboardFetcher.dashboardSubscriptionAPIRequest(cookieHeader: "a=b")
        #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/subscriptions")
        #expect(request.value(forHTTPHeaderField: "Cookie") == "a=b")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en-US,en;q=0.9")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test
    func `subscription api payload maps renewal date`() {
        let json = #"{"active_until":"2026-08-20T14:30:07Z","will_renew":true}"#
        let metadata = OpenAIDashboardFetcher.subscriptionMetadata(from: Data(json.utf8))
        #expect(metadata?.renewsAt != nil)
        #expect(metadata?.expiresAt == nil)
    }

    @Test
    func `subscription api explicit empty payload is successful`() {
        let json = #"{"active_until":null,"will_renew":false}"#
        let result = OpenAIDashboardFetcher.subscriptionMetadataResult(from: Data(json.utf8))
        #expect(result == .success(nil))
    }

    @Test
    func `subscription api malformed payload is unavailable`() {
        let json = #"{"active_until":"not-a-date","will_renew":true}"#
        let result = OpenAIDashboardFetcher.subscriptionMetadataResult(from: Data(json.utf8))
        #expect(result == .unavailable)
    }

    @Test
    func `subscription api missing fields is unavailable`() {
        let json = #"{}"#
        let result = OpenAIDashboardFetcher.subscriptionMetadataResult(from: Data(json.utf8))
        #expect(result == .unavailable)
    }
}
