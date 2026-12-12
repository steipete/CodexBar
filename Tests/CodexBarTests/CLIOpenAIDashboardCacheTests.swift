import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

@Suite(.serialized, CodexCredentialFixtures())
struct CLIOpenAIDashboardCacheTests {
    @Test
    func `dashboard cache requires a fixture URL in tests`() async {
        let fixtureURL = URL(fileURLWithPath: "/synthetic/codexbar/dashboard.json")
        let unscopedURL = await OpenAIDashboardCacheStore.$cacheURLOverride.withValue(fixtureURL) {
            #expect(OpenAIDashboardCacheStore.cacheURL == fixtureURL)
            return await Task.detached { OpenAIDashboardCacheStore.cacheURL }.value
        }
        #expect(unscopedURL == nil)
        OpenAIDashboardCacheStore.$cacheURLOverride.withValue(nil) {
            #expect(OpenAIDashboardCacheStore.cacheURL == nil)
        }
    }

    @Test(arguments: [
        CacheCase(
            "authority allows cached reuse",
            auth: ("owner@example.com", "acct-owner"),
            owners: [("acct-owner", "owner@example.com")],
            cachedEmail: "stale-route@example.com",
            dashboardEmail: "owner@example.com",
            usageEmail: nil,
            source: "openai-web",
            restores: true),
        CacheCase(
            "display-only authority",
            auth: ("shared@example.com", nil),
            owners: [("acct-alpha", "shared@example.com"), ("acct-beta", "shared@example.com")],
            cachedEmail: "shared@example.com",
            dashboardEmail: "shared@example.com",
            usageEmail: "shared@example.com"),
        CacheCase(
            "authority rejects matching cached email",
            auth: ("owner@example.com", "acct-owner"),
            owners: [("acct-other", "owner@example.com")],
            cachedEmail: "owner@example.com",
            dashboardEmail: "owner@example.com",
            usageEmail: "owner@example.com"),
        CacheCase(
            "wrong dashboard email",
            auth: ("owner@example.com", "acct-owner"),
            owners: [("acct-owner", "owner@example.com")],
            cachedEmail: "other@example.com",
            dashboardEmail: "other@example.com",
            usageEmail: "owner@example.com"),
        CacheCase(
            "provider account without scoped email",
            auth: (nil, "acct-owner"),
            owners: [("acct-alpha", "shared@example.com"), ("acct-beta", "shared@example.com")],
            cachedEmail: "shared@example.com",
            dashboardEmail: "shared@example.com",
            usageEmail: "shared@example.com"),
        CacheCase(
            "competing continuity owners",
            owners: [("acct-alpha", "shared@example.com"), ("acct-beta", "shared@example.com")],
            cachedEmail: "shared@example.com",
            dashboardEmail: "shared@example.com",
            usageEmail: "shared@example.com"),
        CacheCase(
            "CLI continuity",
            owners: [("acct-owner", "owner@example.com")],
            cachedEmail: "stale-route@example.com",
            dashboardEmail: "owner@example.com",
            usageEmail: "owner@example.com",
            restores: true),
        CacheCase(
            "OAuth continuity",
            owners: [("acct-owner", "owner@example.com")],
            cachedEmail: "stale-route@example.com",
            dashboardEmail: "owner@example.com",
            usageEmail: "owner@example.com",
            source: "oauth",
            restores: true),
        CacheCase(
            "web usage is not trusted continuity",
            owners: [("acct-owner", "owner@example.com")],
            cachedEmail: "owner@example.com",
            dashboardEmail: "owner@example.com",
            usageEmail: "owner@example.com",
            source: "openai-web"),
    ])
    func `cached dashboard restoration requires account authority`(testCase: CacheCase) throws {
        OpenAIDashboardCacheStore.clear()
        defer { OpenAIDashboardCacheStore.clear() }
        let home = try testCase.auth.map { try self.makeAuthHome(email: $0.email, accountId: $0.accountID) }
            ?? self.makeEmptyHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let context = self.makeContext(authHome: home, knownOwners: testCase.owners.map {
            CodexDashboardKnownOwnerCandidate(identity: .providerAccount(id: $0.id), normalizedEmail: $0.email)
        })
        let dashboard = self.makeDashboard(email: testCase.dashboardEmail)
        OpenAIDashboardCacheStore.save(OpenAIDashboardCache(accountEmail: testCase.cachedEmail, snapshot: dashboard))

        let restored = CodexBarCLI.loadOpenAIDashboardIfAvailable(
            usage: self.makeUsage(email: testCase.usageEmail),
            sourceLabel: testCase.source,
            context: context,
            now: Date(timeIntervalSince1970: 2000))

        #expect(restored == (testCase.restores ? dashboard : nil))
        if !testCase.restores {
            #expect(OpenAIDashboardCacheStore.load() == nil)
        }
    }

    struct CacheCase: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let auth: (email: String?, accountID: String?)?
        let owners: [(id: String, email: String)]
        let cachedEmail: String
        let dashboardEmail: String
        let usageEmail: String?
        let source: String
        let restores: Bool

        init(
            _ name: String,
            auth: (String?, String?)? = nil,
            owners: [(String, String)],
            cachedEmail: String,
            dashboardEmail: String,
            usageEmail: String?,
            source: String = "codex-cli",
            restores: Bool = false)
        {
            self.testDescription = name
            self.auth = auth
            self.owners = owners
            self.cachedEmail = cachedEmail
            self.dashboardEmail = dashboardEmail
            self.usageEmail = usageEmail
            self.source = source
            self.restores = restores
        }
    }

    @Test(arguments: [
        (0.0, true), (1500.0, true), (3600.0, true), (3601.0, false),
        (5_616_000.0, false), (-60.0, true), (-61.0, false),
    ])
    func `oauth dashboard attachment is bounded by cache age`(age: TimeInterval, shouldAttach: Bool) throws {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let authHome = try self.makeAuthHome(email: "owner@example.com", accountId: "acct-owner")
        defer { try? FileManager.default.removeItem(at: authHome) }
        let context = self.makeContext(
            authHome: authHome,
            knownOwners: [
                CodexDashboardKnownOwnerCandidate(
                    identity: .providerAccount(id: "acct-owner"),
                    normalizedEmail: "owner@example.com"),
            ])
        let dashboard = self.makeDashboard(email: "owner@example.com", updatedAt: now.addingTimeInterval(-age))
        OpenAIDashboardCacheStore.save(OpenAIDashboardCache(accountEmail: "owner@example.com", snapshot: dashboard))
        defer { OpenAIDashboardCacheStore.clear() }

        let restored = CodexBarCLI.loadOpenAIDashboardIfAvailable(
            usage: self.makeUsage(email: "owner@example.com", updatedAt: now),
            sourceLabel: "oauth",
            context: context,
            now: now)

        #expect(restored == (shouldAttach ? dashboard : nil))
        // Age alone must not delete the shared cache, which other surfaces can display as history.
        #expect(OpenAIDashboardCacheStore.load()?.snapshot == dashboard)
    }

    private func makeContext(
        authHome: URL?,
        knownOwners: [CodexDashboardKnownOwnerCandidate]) -> ProviderFetchContext
    {
        let env = authHome.map { ["CODEX_HOME": $0.path] } ?? [:]
        let browserDetection = BrowserDetection(cacheTTL: 0)
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: .auto,
            includeCredits: true,
            webTimeout: 60,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: ProviderSettingsSnapshot.make(
                codex: .init(
                    usageDataSource: .auto,
                    cookieSource: .auto,
                    manualCookieHeader: nil,
                    dashboardAuthorityKnownOwners: knownOwners)),
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
    }

    private func makeUsage(
        email: String?,
        updatedAt: Date = Date(timeIntervalSince1970: 2000)) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: 10,
                windowMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 7200),
                resetDescription: nil),
            secondary: nil,
            updatedAt: updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .codex,
                accountEmail: email,
                accountOrganization: nil,
                loginMethod: nil))
    }

    private func makeDashboard(
        email: String,
        updatedAt: Date = Date(timeIntervalSince1970: 2000)) -> OpenAIDashboardSnapshot
    {
        let creditEvents = [
            CreditEvent(
                date: Date(timeIntervalSince1970: 1000),
                service: "codex",
                creditsUsed: 3),
        ]
        return OpenAIDashboardSnapshot(
            signedInEmail: email,
            codeReviewRemainingPercent: 75,
            codeReviewLimit: RateWindow(
                usedPercent: 25,
                windowMinutes: 60,
                resetsAt: Date(timeIntervalSince1970: 3600),
                resetDescription: nil),
            creditEvents: creditEvents,
            dailyBreakdown: OpenAIDashboardSnapshot.makeDailyBreakdown(from: creditEvents, maxDays: 30),
            usageBreakdown: [],
            creditsPurchaseURL: nil,
            primaryLimit: RateWindow(
                usedPercent: 10,
                windowMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 7200),
                resetDescription: nil),
            secondaryLimit: nil,
            creditsRemaining: 42,
            accountPlan: "pro",
            updatedAt: updatedAt)
    }

    private func makeAuthHome(email: String?, accountId: String? = nil) throws -> URL {
        let homeURL = CodexCredentialFixtures.root.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true)
        try self.writeCodexAuthFile(homeURL: homeURL, email: email, accountId: accountId)
        return homeURL
    }

    private func makeEmptyHome() -> URL {
        let homeURL = CodexCredentialFixtures.root.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true)
        try? FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        return homeURL
    }

    private func writeCodexAuthFile(
        homeURL: URL,
        email: String?,
        accountId: String?) throws
    {
        try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        var tokens: [String: Any] = [
            "accessToken": "access-token",
            "refreshToken": "refresh-token",
            "idToken": Self.fakeJWT(email: email, accountId: accountId),
        ]
        if let accountId {
            tokens["accountId"] = accountId
        }
        let auth = ["tokens": tokens]
        let data = try JSONSerialization.data(withJSONObject: auth)
        try data.write(to: homeURL.appendingPathComponent("auth.json"))
    }

    private static func fakeJWT(email: String?, accountId: String?) -> String {
        let header = (try? JSONSerialization.data(withJSONObject: ["alg": "none"])) ?? Data()
        var authClaims: [String: Any] = [
            "chatgpt_plan_type": "pro",
        ]
        if let accountId {
            authClaims["chatgpt_account_id"] = accountId
        }
        var claims: [String: Any] = [
            "chatgpt_plan_type": "pro",
            "https://api.openai.com/auth": authClaims,
        ]
        if let email {
            claims["email"] = email
        }
        let payload = (try? JSONSerialization.data(withJSONObject: claims)) ?? Data()

        func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
        }

        return "\(base64URL(header)).\(base64URL(payload))."
    }
}
