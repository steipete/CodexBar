import Foundation
import Testing
@testable import CodexBarCore

struct CopilotUsageFetcherTests {
    @Test
    func `token billing overage cannot appear as unused quota or zero credit progress`() throws {
        let data = Data("""
        {"copilot_plan":"individual","token_based_billing":true,"quota_reset_date":"2026-12-01",
         "quota_snapshots":{
           "premium_interactions":{"entitlement":1500,"remaining":1500,"quota_remaining":1500,
             "percent_remaining":100,"credits_used":0,"overage_count":100,
             "quota_id":"premium_interactions","unlimited":false,"token_based_billing":true},
           "chat":{"unlimited":true,"credits_used":0}}}
        """.utf8)
        let response = try JSONDecoder().decode(CopilotUsageResponse.self, from: data)
        let usage = try CopilotUsageFetcher(token: "fixture-token", seatEntitlement: 7000).snapshot(from: response)

        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.detailRow(id: CopilotCreditDetailRows.seatRowID) == nil)
        #expect(usage.copilotMeteredZeroCredits == false)
        #expect(usage.detailRow(label: "Status")?.value == "Unavailable")
    }

    @Test
    func `ended subscription explains why quotas are unavailable`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                fields: [
                    "login": "fixture-user",
                    "access_type_sku": "subscription_ended",
                    "chat_enabled": false,
                    "cli_enabled": false,
                    "can_signup_for_limited": true,
                ])
            return (data, response)
        }
        await #expect {
            try await CopilotUsageFetcher(token: "fixture-token", transport: transport).fetch()
        } throws: { error in
            guard case CopilotUsageFetcher.Error.subscriptionEnded = error else { return false }
            return error.localizedDescription == "Copilot subscription ended"
        }
    }

    @Test
    func `unknown quota-less response keeps its decoding error`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"copilot_plan":"individual","access_type_sku":"future-entitlement"}"#.utf8), response)
        }
        await #expect {
            try await CopilotUsageFetcher(token: "fixture-token", transport: transport).fetch()
        } throws: { ($0 as? URLError)?.code == .cannotDecodeRawData }
    }

    @Test
    func `transport decoding failure is not mistaken for an ended subscription`() async throws {
        let transport = ProviderHTTPTransportStub { _ in throw URLError(.cannotDecodeRawData) }
        await #expect {
            try await CopilotUsageFetcher(token: "fixture-token", transport: transport).fetch()
        } throws: { ($0 as? URLError)?.code == .cannotDecodeRawData }
    }

    @Test
    func `identity lookup follows the configured enterprise API host`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            #expect(url.absoluteString == "https://api.example.ghe.com:8443/user")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token fixture-token")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"id":42,"login":"same-login"}"#.utf8), response)
        }
        let identity = try await CopilotUsageFetcher.fetchGitHubIdentity(
            token: "fixture-token", enterpriseHost: "https://example.ghe.com:8443/login", transport: transport)
        #expect(identity == CopilotUsageFetcher.GitHubUserIdentity(id: 42, login: "same-login"))
        #expect(await transport.requests().count == 1)
    }

    @Test
    func `fetchGitHubIdentity uses shared client`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            guard request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder" else {
                throw URLError(.userAuthenticationRequired)
            }
            let response = try Self.response(for: request)
            return (Data(#"{"login":"testuser","id":123}"#.utf8), response)
        }

        let identity = try await CopilotUsageFetcher.fetchGitHubIdentity(
            token: "test-token-placeholder",
            transport: transport)

        #expect(identity.login == "testuser")
        #expect(identity.id == 123)
        let requests = await transport.requests()
        #expect(requests.count == 1)
        #expect(requests.first?.url?.host == "api.github.com")
    }

    @Test
    func `fetch returns unavailable snapshot for business token billing placeholders`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 0,
                        remaining: 0,
                        percent: 100,
                        credits: 31),
                    "chat": CopilotUsageFixture.quota("chat", entitlement: 0, remaining: 0, percent: 100, credits: 0),
                ],
                fields: ["token_based_billing": true, "quota_reset_date": "2026-09-01"])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.detailRow(label: "Credits used")?.value == "31")
        #expect(snapshot.detailRow(label: "Credits used")?.secondaryValue != nil)
        #expect(snapshot.identity?.loginMethod == "Business")
    }

    @Test
    func `fetch retains token billed credits counter across zero entitlement fallback`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 0,
                        remaining: 0,
                        percent: 100,
                        credits: 31),
                ],
                fields: [
                    "token_based_billing": true,
                    "quota_reset_date": "2026-09-01",
                    "monthly_quotas": ["completions": 300],
                    "limited_user_quotas": ["completions": 75],
                ])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary?.usedPercent == 75)
        #expect(snapshot.detailRow(label: "Credits used")?.value == "31")
    }

    @Test
    func `fetch retains token billed credits counter across monthly quota fallback`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 0,
                        remaining: 0,
                        percent: 100,
                        unlimited: true,
                        credits: 31),
                    "chat": CopilotUsageFixture.quota(
                        "chat",
                        entitlement: 0,
                        remaining: 0,
                        percent: 100,
                        unlimited: true,
                        credits: 0),
                ],
                fields: [
                    "token_based_billing": true,
                    "quota_reset_date": "2026-09-01",
                    "monthly_quotas": ["completions": 300],
                    "limited_user_quotas": ["completions": 75],
                ])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary?.usedPercent == 75)
        #expect(snapshot.detailRow(label: "Credits used")?.value == "31")
    }

    @Test
    func `fetch omits explicitly unlimited only chat quota without failing`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                quotas: [
                    "chat_messages": CopilotUsageFixture.quota(
                        "chat_messages",
                        entitlement: 0,
                        remaining: 0,
                        unlimited: true),
                ],
                fields: ["quota_reset_date": "2026-07-01"])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.identity?.loginMethod == "Individual")
    }

    @Test
    func `fetch keeps finite premium quota and omits unlimited chat quota`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 200,
                        remaining: 156.2,
                        percent: 78.1),
                    "chat_messages": CopilotUsageFixture.quota(
                        "chat_messages",
                        entitlement: 0,
                        remaining: 0,
                        unlimited: true),
                ],
                fields: ["quota_reset_date": "2026-08-01T00:00:00Z"])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)
        let expectedReset = try #require(CopilotUsageFetcher.parseQuotaResetDate("2026-08-01T00:00:00Z"))

        let snapshot = try await fetcher.fetch()

        let usedPercent = try #require(snapshot.primary?.usedPercent)
        #expect(abs(usedPercent - 21.9) < 0.0001)
        #expect(snapshot.primary?.resetsAt == expectedReset)
        #expect(snapshot.secondary == nil)
    }

    @Test
    func `fetch uses finite monthly chat quota when direct chat quota is unlimited`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                quotas: [
                    "chat_messages": CopilotUsageFixture.quota(
                        "chat_messages",
                        entitlement: 0,
                        remaining: 0,
                        unlimited: true),
                ],
                fields: ["monthly_quotas": ["chat": 100], "limited_user_quotas": ["chat": 60]])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 40)
    }

    @Test
    func `fetch attaches quota reset date to copilot windows`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "token test-token-placeholder")
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 500,
                        remaining: 125,
                        percent: 25),
                    "chat": CopilotUsageFixture.quota("chat", entitlement: 300, remaining: 240, percent: 80),
                ],
                fields: ["quota_reset_date": "2026-07-01"])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)
        let expectedReset = try #require(CopilotUsageFetcher.parseQuotaResetDate("2026-07-01"))

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary?.usedPercent == 75)
        #expect(snapshot.primary?.resetsAt == expectedReset)
        #expect(snapshot.secondary?.usedPercent == 20)
        #expect(snapshot.secondary?.resetsAt == expectedReset)
    }

    @Test
    func `fetch attaches free plan reset date to monthly quota windows`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                fields: [
                    "access_type_sku": "free_limited_copilot",
                    "monthly_quotas": ["chat": 50, "completions": 2000],
                    "limited_user_quotas": ["chat": 40, "completions": 1800],
                    "limited_user_reset_date": "2026-02-01",
                ])
            return (data, response)
        }
        let fetcher = CopilotUsageFetcher(token: "test-token-placeholder", transport: transport)
        let expectedReset = try #require(CopilotUsageFetcher.parseQuotaResetDate("2026-02-01T00:00:00Z"))

        let snapshot = try await fetcher.fetch()

        #expect(snapshot.primary?.usedPercent == 10)
        #expect(snapshot.primary?.resetsAt == expectedReset)
        #expect(snapshot.secondary?.usedPercent == 20)
        #expect(snapshot.secondary?.resetsAt == expectedReset)
    }

    @Test
    func `free plan reset date applies to quota snapshot windows`() throws {
        let data = try CopilotUsageFixture.data(
            plan: "individual",
            quotas: [
                "premium_interactions": CopilotUsageFixture.quota(
                    "premium_interactions",
                    entitlement: 500,
                    remaining: 125,
                    percent: 25),
                "chat": CopilotUsageFixture.quota("chat", entitlement: 300, remaining: 240, percent: 80),
            ],
            fields: ["limited_user_reset_date": "2026-02-01"])
        let response = try JSONDecoder().decode(CopilotUsageResponse.self, from: data)
        let expectedReset = try #require(CopilotUsageFetcher.parseQuotaResetDate("2026-02-01T00:00:00Z"))

        let snapshot = try CopilotUsageFetcher(token: "test-token-placeholder").snapshot(from: response)

        #expect(snapshot.primary?.resetsAt == expectedReset)
        #expect(snapshot.secondary?.resetsAt == expectedReset)
    }

    @Test
    func `malformed free plan reset date keeps windows without a reset`() throws {
        for resetDate: Any in [20_260_201, ""] {
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                fields: [
                    "monthly_quotas": ["chat": 50, "completions": 2000],
                    "limited_user_quotas": ["chat": 40, "completions": 1800],
                    "limited_user_reset_date": resetDate,
                ])
            let response = try JSONDecoder().decode(CopilotUsageResponse.self, from: data)

            let snapshot = try CopilotUsageFetcher(token: "test-token-placeholder").snapshot(from: response)

            #expect(snapshot.primary?.usedPercent == 10)
            #expect(snapshot.primary?.resetsAt == nil)
            #expect(snapshot.secondary?.usedPercent == 20)
            #expect(snapshot.secondary?.resetsAt == nil)
        }
    }

    @Test
    func `makeRateWindow drops business token billing placeholder quota`() {
        // entitlement=0/remaining=0/percent_remaining=100 must not become a "0% used"
        // rate window for Copilot Business token-based billing accounts. (#1258)
        let placeholder = CopilotUsageResponse.QuotaSnapshot(
            entitlement: 0,
            remaining: 0,
            percentRemaining: 100,
            quotaId: "premium_interactions")
        #expect(CopilotUsageFetcher.makeRateWindow(from: placeholder) == nil)
    }

    @Test
    func `makeRateWindow drops unlimited quota`() {
        let unlimited = CopilotUsageResponse.QuotaSnapshot(
            entitlement: 0,
            remaining: 0,
            percentRemaining: 0,
            quotaId: "chat_messages",
            unlimited: true)

        #expect(CopilotUsageFetcher.makeRateWindow(from: unlimited) == nil)
    }

    @Test
    func `makeRateWindow keeps real quota window`() {
        let real = CopilotUsageResponse.QuotaSnapshot(
            entitlement: 500,
            remaining: 125,
            percentRemaining: 25,
            quotaId: "premium_interactions")
        let window = CopilotUsageFetcher.makeRateWindow(from: real)
        #expect(window?.usedPercent == 75)
    }

    @Test
    func `makeRateWindow carries reset date`() {
        let resetDate = Date(timeIntervalSince1970: 1_783_468_800)
        let real = CopilotUsageResponse.QuotaSnapshot(
            entitlement: 500,
            remaining: 125,
            percentRemaining: 25,
            quotaId: "premium_interactions")

        let window = CopilotUsageFetcher.makeRateWindow(from: real, resetsAt: resetDate)

        #expect(window?.usedPercent == 75)
        #expect(window?.resetsAt == resetDate)
    }

    @Test
    func `fetch renders a credit bar when a seat entitlement is configured`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 0,
                        remaining: 0,
                        percent: 100,
                        unlimited: true,
                        credits: 31),
                ],
                fields: ["token_based_billing": true, "quota_reset_date": "2026-09-01"])
            return (data, response)
        }

        let usage = try await CopilotUsageFetcher(
            token: "test-token-placeholder",
            seatEntitlement: 3000,
            transport: transport)
            .fetch()

        let row = try #require(usage.detailRow(id: CopilotCreditDetailRows.seatRowID))
        #expect(row.label == "Credits used")
        #expect(row.value == "31 / 3000")
        #expect(row.progress?.used == 31)
        #expect(row.progress?.total == 3000)
        #expect(row.usageValue == 31)
        #expect(row.secondaryValue != nil)
        // Regression guard for #1258: credits must not resurrect a fake quota bar.
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
    }

    @Test
    func `fetch renders seat credits as text when no entitlement is configured`() async throws {
        // Isolates the `tokenBasedBilling` disjunct in the seat-row gate: credits_used is zero, no
        // snapshot carries `unlimited`, and no seatEntitlement is configured, so tokenBasedBilling is
        // the only thing that can make the gate true. A Business account reporting zero credits early
        // in the billing month is a real, common state, and the seat row must still appear for it --
        // that is this gate's entire purpose.
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 0,
                        remaining: 0,
                        percent: 100,
                        credits: 0),
                ],
                fields: ["token_based_billing": true])
            return (data, response)
        }

        let usage = try await CopilotUsageFetcher(
            token: "test-token-placeholder",
            transport: transport)
            .fetch()

        let row = try #require(usage.detailRow(id: CopilotCreditDetailRows.seatRowID))
        #expect(row.value == "0")
        #expect(row.progress == nil)
        // Text-only rows still carry the numeric usage so a later entitlement edit can grow
        // the bar from the cached snapshot without a refresh.
        #expect(row.usageValue == 0)
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
    }

    @Test
    func `fetch omits seat credits for metered accounts reporting zero credits`() async throws {
        // Regression guard: `credits_used: 0` on a NOT credit-billed snapshot must not grow a
        // permanent, unremovable "0 credits used" row on Copilot Pro/Individual seats.
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 300,
                        remaining: 300,
                        percent: 100,
                        credits: 0),
                ],
                fields: ["token_based_billing": false])
            return (data, response)
        }

        let usage = try await CopilotUsageFetcher(
            token: "test-token-placeholder",
            transport: transport)
            .fetch()

        #expect(usage.detailRow(id: CopilotCreditDetailRows.seatRowID) == nil)
        // The metered bar itself is unaffected by the credits suppression.
        #expect(usage.primary?.usedPercent == 0)
        #expect(usage.copilotMeteredZeroCredits)
    }

    @Test
    func `fetch retains seat credits for a metered account with positive credits`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 300,
                        remaining: 275,
                        percent: 91.67,
                        credits: 25),
                ],
                fields: ["token_based_billing": false])
            return (data, response)
        }

        let usage = try await CopilotUsageFetcher(
            token: "test-token-placeholder",
            transport: transport)
            .fetch()

        #expect(usage.detailRow(id: CopilotCreditDetailRows.seatRowID)?.value == "25")
        #expect(usage.primary != nil)
    }

    @Test
    func `fetch retains seat credits for a metered account with a configured entitlement`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "business",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 300,
                        remaining: 300,
                        percent: 100,
                        credits: 0),
                ],
                fields: ["token_based_billing": false])
            return (data, response)
        }

        let usage = try await CopilotUsageFetcher(
            token: "test-token-placeholder",
            seatEntitlement: 3000,
            transport: transport)
            .fetch()

        let row = try #require(usage.detailRow(id: CopilotCreditDetailRows.seatRowID))
        #expect(row.value == "0 / 3000")
        #expect(row.progress?.total == 3000)
    }

    @Test
    func `fetch omits credits when the payload has none`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let response = try Self.response(for: request)
            let data = try CopilotUsageFixture.data(
                plan: "individual",
                quotas: [
                    "premium_interactions": CopilotUsageFixture.quota(
                        "premium_interactions",
                        entitlement: 300,
                        remaining: 150,
                        percent: 50),
                ])
            return (data, response)
        }

        let usage = try await CopilotUsageFetcher(
            token: "test-token-placeholder",
            transport: transport)
            .fetch()

        #expect(usage.detailRow(id: CopilotCreditDetailRows.seatRowID) == nil)
        // Metered accounts keep their real bar.
        #expect(usage.primary?.usedPercent == 50)
    }

    @Test
    func `makeCreditDetails suppresses metered zero credit accounts without an entitlement`() {
        let details = CopilotUsageFetcher.makeCreditDetails(
            creditsUsed: 0,
            seatEntitlement: nil,
            tokenBasedBilling: false,
            hasUnlimitedQuota: false,
            resetsAt: nil)

        #expect(details.isEmpty)
    }

    @Test
    func `makeCreditDetails retains credits when the account has unlimited quota`() {
        let details = CopilotUsageFetcher.makeCreditDetails(
            creditsUsed: 0,
            seatEntitlement: nil,
            tokenBasedBilling: false,
            hasUnlimitedQuota: true,
            resetsAt: nil)

        #expect(details.first?.rows.first?.id == CopilotCreditDetailRows.seatRowID)
    }

    @Test
    func `parseQuotaResetDate supports date only and ISO timestamps`() throws {
        let dateOnly = try #require(ISO8601DateFormatter().date(from: "2026-07-01T00:00:00Z"))
        let iso = try #require(ISO8601DateFormatter().date(from: "2026-07-01T08:30:45Z"))
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractionalISO = try #require(fractionalFormatter.date(from: "2026-07-01T08:30:45.123Z"))

        #expect(CopilotUsageFetcher.parseQuotaResetDate("2026-07-01") == dateOnly)
        #expect(CopilotUsageFetcher.parseQuotaResetDate("2026-07-01T08:30:45Z") == iso)
        #expect(CopilotUsageFetcher.parseQuotaResetDate("2026-07-01T08:30:45.123Z") == fractionalISO)
        #expect(CopilotUsageFetcher.parseQuotaResetDate(" ") == nil)
    }

    private static func response(for request: URLRequest) throws -> HTTPURLResponse {
        let url = try #require(request.url)
        return try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]))
    }
}
