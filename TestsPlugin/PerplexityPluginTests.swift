import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct PerplexityPluginTests {
    private static let noUBBBody =
        #"{"detail":{"error_code":"no_ubb_customer","message":"User does not have a UBB customer"}}"#

    private static let singleOrgListBody = #"""
    {
      "orgs": [
        {
          "api_org_id": "org-alpha-1",
          "display_name": "Acme Research",
          "description": "API workspace",
          "user_role": "ADMIN",
          "runtime_settings": {
            "usage_tier": 2,
            "search_zdr_enabled": false,
            "block_api_key_creation": false,
            "is_api_key_creation_disabled_by_org_admin": false,
            "block_api_token_usage": false
          },
          "is_default_org": true
        }
      ]
    }
    """#

    private static let singleOrgDetailBody = #"""
    {
      "apiOrganization": {
        "api_org_id": "org-alpha-1",
        "display_name": "Acme Research",
        "is_default_org": true
      },
      "customerInfo": {
        "user_id": "user-1",
        "name": "Acme",
        "is_pro": false,
        "auto_top_up_amount": 0,
        "auto_top_up_threshold": 0,
        "balance": 12.3456,
        "pending_balance": 0,
        "spend": {
          "total_spend": 7.25,
          "start_time": null,
          "details": null
        },
        "created_timestamp": "2026-01-01T00:00:00Z",
        "billing_in_arrears_mode": false,
        "is_stripe_migrated": true,
        "is_partner_managed": false,
        "acquisition_channel": null
      },
      "hasDefaultPaymentMethod": true,
      "manualTopupPaymentRecoveryEnabled": false
    }
    """#

    private static let multiOrgListBody = #"""
    {
      "orgs": [
        {
          "api_org_id": "org-sandbox",
          "display_name": "Sandbox",
          "is_default_org": false
        },
        {
          "api_org_id": "org-primary",
          "display_name": "Production",
          "is_default_org": true
        }
      ]
    }
    """#

    @Test(arguments: BundledPluginTestSupport.engines)
    func `no_ubb_customer 404 falls back to console API organization USD balance without inventing spend`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": Self.singleOrgDetailBody])
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { domain, batch in
                guard batch == 0 else { return nil }
                switch domain {
                case "www.perplexity.ai":
                    return [("__Secure-next-auth.session-token=www-session", "Chrome")]
                case "console.perplexity.ai":
                    return [("__Secure-next-auth.session-token=console-session", "Chrome")]
                default:
                    return []
                }
            })
        let service = "perplexity-api-console-\(UUID().uuidString)"
        let rejectedDomains = LockedArray<String>()
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        let usage = try await runtime.fetchUsage(
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service) { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            },
            cookieSessionInvalidator: { domain, id in
                rejectedDomains.append(domain)
                Self.isolated(service) { broker.rejectCookie(domain: domain, id: id) }
            })

        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.tertiary == nil)
        #expect(usage.extraRateWindows == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity?.accountOrganization == "Acme Research")
        #expect(usage.identity?.loginMethod == "API Console")
        #expect(usage.details.count == 1)
        #expect(usage.details[0].title == "API balance")
        #expect(usage.details[0].rows.map(\.label) == ["Acme Research"])
        #expect(usage.details[0].rows.map(\.value) == ["$12.35"])
        #expect(rejectedDomains.values.isEmpty)

        let requests = await transport.recordedRequests
        #expect(requests.map { "\($0.host)\($0.path)" } == [
            "www.perplexity.ai/rest/billing/credits",
            "console.perplexity.ai/rest/pplx-api/v2/groups",
            "console.perplexity.ai/rest/pplx-api/v2/groups/org-alpha-1",
        ])
        #expect(requests[0].cookie == "__Secure-next-auth.session-token=www-session")
        #expect(requests[1].cookie == "__Secure-next-auth.session-token=console-session")
        #expect(requests[2].cookie == "__Secure-next-auth.session-token=console-session")
        #expect(requests[1].origin == "https://console.perplexity.ai")
        #expect(requests[2].origin == "https://console.perplexity.ai")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `multiple API organizations render separately with default org first and no cross-org total`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.multiOrgListBody,
            detailsByOrgID: [
                "org-primary": #"""
                {"customerInfo":{"balance":12.3456,"pending_balance":0,"spend":{"total_spend":7.25,"start_time":null}}}
                """#,
                "org-sandbox": #"""
                {"customerInfo":{"balance":0,"pending_balance":0,"spend":{"total_spend":0,"start_time":null}}}
                """#,
            ])
        let usage = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)

        #expect(usage.primary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.identity?.accountOrganization == nil)
        #expect(usage.identity?.loginMethod == "API Console")
        #expect(usage.details.count == 1)
        #expect(usage.details[0].rows.map(\.label) == ["Production", "Sandbox"])
        #expect(usage.details[0].rows.map(\.value) == ["$12.35", "$0.00"])
    }

    @Test(arguments: [("0", "$0.00"), ("-2.15", "-$2.15"), ("12.3456", "$12.35")], BundledPluginTestSupport.engines)
    func `console USD balances preserve zero negative and half-even rounded values`(
        caseValue: (String, String),
        engine: ProviderPluginEngineKind) async throws
    {
        let (balanceJSON, expected) = caseValue
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": "{\"customerInfo\":{\"balance\":\(balanceJSON)}}"])
        let usage = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)

        #expect(usage.details.first?.rows.first?.value == expected)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `manual cookie pinned to www origin is never forwarded to console origin on no_ubb_customer`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": Self.singleOrgDetailBody])
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .manual, manualCookieHeader: "__Secure-next-auth.session-token=www-manual"),
            batches: { _, _ in
                Issue.record("Manual mode must not import browser cookies")
                return []
            })
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)

        await #expect {
            _ = try await runtime.fetchUsage(
                cookieSource: .manual,
                cookieSessionResolver: { try broker.nextSession(domain: $0, cachedOnly: $1) },
                cookieSessionInvalidator: { broker.rejectCookie(domain: $0, id: $1) })
        } throws: { error in
            guard let classified = error as? ProviderFetchClassifiedError else { return false }
            return classified.kind == .missingCredential
                && classified.localizedDescription.contains("console.perplexity.ai")
        }

        let requests = await transport.recordedRequests
        #expect(requests.map(\.host) == ["www.perplexity.ai"])
    }

    @Test(
        arguments: [
            #"{"detail":{"error_code":"other_error"}}"#,
            "Not Found",
            "{}",
        ],
        BundledPluginTestSupport.engines)
    func `other 404 responses fail as API errors without calling console endpoints`(
        body: String,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            wwwStatus: 404,
            wwwBody: body,
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": Self.singleOrgDetailBody])

        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .apiFailure
        }

        let requests = await transport.recordedRequests
        #expect(requests.map(\.host) == ["www.perplexity.ai"])
    }

    @Test(
        arguments: [
            "{}",
            #"{"orgs":[{"api_org_id":"../escape","display_name":"Bad"}]}"#,
            #"{"orgs":[{"api_org_id":"","display_name":"Empty"}]}"#,
            "not-json",
        ],
        BundledPluginTestSupport.engines)
    func `malformed or unsafe org lists fail parsing before requesting group details`(
        groupsBody: String,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: groupsBody,
            detailsByOrgID: [:])

        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
        }

        let requests = await transport.recordedRequests
        #expect(requests.map(\.path) == ["/rest/billing/credits", "/rest/pplx-api/v2/groups"])
    }

    @Test(
        arguments: [
            "{}",
            #"{"customerInfo":{}}"#,
            #"{"customerInfo":{"balance":null}}"#,
            #"{"customerInfo":{"balance":"12.35"}}"#,
            #"{"customerInfo":{"balance":true}}"#,
            "not-json",
        ],
        BundledPluginTestSupport.engines)
    func `malformed console customerInfo balances fail parsing instead of inventing zero`(
        detailBody: String,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": detailBody])

        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `empty org list fails without inventing a zero balance`(engine: ProviderPluginEngineKind) async throws {
        let transport = ConsoleFixtureTransport(
            groupsBody: #"{"orgs":[]}"#,
            detailsByOrgID: [:])

        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .apiFailure
        }
    }

    @Test(arguments: [401, 429, 503], BundledPluginTestSupport.engines)
    func `console groups HTTP failures retain their classification`(
        status: Int,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsStatus: status,
            groupsBody: "{}",
            detailsByOrgID: [:])
        let expected: ProviderFetchClassifiedError.Kind = switch status {
        case 401: .authenticationExpired
        case 429: .rateLimited
        default: .providerUnavailable
        }

        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == expected
        }
    }

    @Test(arguments: [401, 403], BundledPluginTestSupport.engines)
    func `console group detail auth failures distinguish expired session from denied org`(
        status: Int,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailStatus: status,
            detailsByOrgID: [:])
        let expected: ProviderFetchClassifiedError.Kind = status == 401 ? .authenticationExpired : .permissionDenied

        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == expected
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `console fallback rejects stale console session and advances to next profile`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            rejectedConsoleCookies: ["__Secure-next-auth.session-token=stale-console"],
            detailsByOrgID: ["org-alpha-1": Self.singleOrgDetailBody])
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { domain, batch in
                guard batch == 0 else { return nil }
                switch domain {
                case "www.perplexity.ai":
                    return [("__Secure-next-auth.session-token=www-session", "Profile 1")]
                case "console.perplexity.ai":
                    return [
                        ("__Secure-next-auth.session-token=stale-console", "Profile 1"),
                        ("__Secure-next-auth.session-token=fresh-console", "Profile 2"),
                    ]
                default:
                    return []
                }
            })
        let service = "perplexity-console-advance-\(UUID().uuidString)"
        let rejectedDomains = LockedArray<String>()
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        let usage = try await runtime.fetchUsage(
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service) { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            },
            cookieSessionInvalidator: { domain, id in
                rejectedDomains.append(domain)
                Self.isolated(service) { broker.rejectCookie(domain: domain, id: id) }
            })

        #expect(usage.details.first?.rows.first?.value == "$12.35")
        #expect(rejectedDomains.values == ["console.perplexity.ai"])
    }

    private static func fetchWithSeparateOriginCookies(
        engine: ProviderPluginEngineKind,
        transport: ConsoleFixtureTransport) async throws -> UsageSnapshot
    {
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { domain, batch in
                guard batch == 0 else { return nil }
                switch domain {
                case "www.perplexity.ai":
                    return [("__Secure-next-auth.session-token=www-session", "Chrome")]
                case "console.perplexity.ai":
                    return [("__Secure-next-auth.session-token=console-session", "Chrome")]
                default:
                    return []
                }
            })
        let service = "perplexity-api-console-\(UUID().uuidString)"
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        return try await runtime.fetchUsage(
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service) { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            },
            cookieSessionInvalidator: { domain, id in
                Self.isolated(service) { broker.rejectCookie(domain: domain, id: id) }
            })
    }

    private static func isolated<T>(_ service: String, operation: () throws -> T) rethrows -> T {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        return try KeychainCacheStore.withImplicitTestStoreForTesting {
            try KeychainCacheStore.withServiceOverrideForTesting(service) {
                try CookieHeaderCache.withLegacyBaseURLOverrideForTesting(base, operation: operation)
            }
        }
    }

    private struct RecordedRequest: Sendable {
        let host: String
        let path: String
        let cookie: String?
        let origin: String?
    }

    private final class LockedArray<Element: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Element] = []

        func append(_ element: Element) {
            self.lock.withLock { self.storage.append(element) }
        }

        var values: [Element] {
            self.lock.withLock { self.storage }
        }
    }

    private actor ConsoleFixtureTransport: ProviderHTTPTransport {
        let wwwStatus: Int
        let wwwBody: String
        let groupsStatus: Int
        let groupsBody: String
        let detailStatus: Int
        let rejectedConsoleCookies: Set<String>
        let detailsByOrgID: [String: String]
        var recordedRequests: [RecordedRequest] = []

        init(
            wwwStatus: Int = 404,
            wwwBody: String = PerplexityPluginTests.noUBBBody,
            groupsStatus: Int = 200,
            groupsBody: String,
            detailStatus: Int = 200,
            rejectedConsoleCookies: Set<String> = [],
            detailsByOrgID: [String: String])
        {
            self.wwwStatus = wwwStatus
            self.wwwBody = wwwBody
            self.groupsStatus = groupsStatus
            self.groupsBody = groupsBody
            self.detailStatus = detailStatus
            self.rejectedConsoleCookies = rejectedConsoleCookies
            self.detailsByOrgID = detailsByOrgID
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            let host = url.host ?? ""
            let cookie = request.value(forHTTPHeaderField: "Cookie")
            self.recordedRequests.append(RecordedRequest(
                host: host,
                path: url.path,
                cookie: cookie,
                origin: request.value(forHTTPHeaderField: "Origin")))

            let status: Int
            let body: String
            switch (host, url.path) {
            case ("www.perplexity.ai", "/rest/billing/credits"):
                status = self.wwwStatus
                body = self.wwwBody
            case ("console.perplexity.ai", "/rest/pplx-api/v2/groups"):
                if let cookie, self.rejectedConsoleCookies.contains(cookie) {
                    status = 401
                    body = "{}"
                } else {
                    status = self.groupsStatus
                    body = self.groupsBody
                }
            case let ("console.perplexity.ai", path) where path.hasPrefix("/rest/pplx-api/v2/groups/"):
                let orgID = String(path.dropFirst("/rest/pplx-api/v2/groups/".count))
                if self.detailStatus != 200 {
                    status = self.detailStatus
                    body = "{}"
                } else if let detail = self.detailsByOrgID[orgID] {
                    status = 200
                    body = detail
                } else {
                    status = 404
                    body = "{}"
                }
            default:
                Issue.record("Unexpected fixture request: \(url.absoluteString)")
                throw URLError(.badURL)
            }

            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])))
        }
    }
}
