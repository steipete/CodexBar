import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct PerplexityPluginTests {
    private static let noUBBBody =
        #"{"detail":{"error_code":"no_ubb_customer","message":"User does not have a UBB customer"}}"#

    private static let consumerCreditsBody = #"""
    {
      "balance_cents": 1200,
      "renewal_date_ts": 1790000000,
      "current_period_purchased_cents": 0,
      "total_usage_cents": 300,
      "credit_grants": [
        { "type": "recurring", "amount_cents": 1500 }
      ]
    }
    """#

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
            },
            legacyUnscopedCacheDomain: "www.perplexity.ai")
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
    func `legacy unscoped consumer cache survives upgrade without leaking to console`(
        engine: ProviderPluginEngineKind) async throws
    {
        let service = "perplexity-legacy-upgrade-\(UUID().uuidString)"
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(service)
        defer { try? FileManager.default.removeItem(at: base) }
        let legacyEntry = "__Secure-next-auth.session-token=legacy-consumer"
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { _, _ in nil },
            legacyUnscopedCacheDomain: "www.perplexity.ai")

        try Self.isolated(service, base: base) { () throws in
            CookieHeaderCache.store(provider: .perplexity, cookieHeader: legacyEntry, sourceLabel: "Chrome")
            #expect(try broker.nextSession(domain: "console.perplexity.ai", cachedOnly: true) == nil)
            #expect(try broker.nextSession(domain: "console.perplexity.ai") == nil)
        }

        let transport = ConsoleFixtureTransport(
            wwwStatus: 200,
            wwwBody: Self.consumerCreditsBody,
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": Self.singleOrgDetailBody])
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        let usage = try await runtime.fetchUsage(
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service, base: base) {
                    try broker.nextSession(domain: domain, cachedOnly: cachedOnly)
                }
            },
            cookieSessionInvalidator: { domain, id in
                Self.isolated(service, base: base) { broker.rejectCookie(domain: domain, id: id) }
            })

        #expect(usage.primary?.usedPercent == 20)
        #expect(usage.identity?.loginMethod == "Pro")
        let requests = await transport.recordedRequests
        #expect(requests.map(\.host) == ["www.perplexity.ai"])
        #expect(requests.first?.cookie == legacyEntry)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `expired legacy unscoped consumer cache clears cleanly on rejection`(
        engine: ProviderPluginEngineKind) async throws
    {
        let service = "perplexity-legacy-evict-\(UUID().uuidString)"
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(service)
        defer { try? FileManager.default.removeItem(at: base) }
        Self.isolated(service, base: base) {
            CookieHeaderCache.store(
                provider: .perplexity,
                cookieHeader: "__Secure-next-auth.session-token=expired-legacy",
                sourceLabel: "Chrome")
        }
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { _, _ in nil },
            legacyUnscopedCacheDomain: "www.perplexity.ai")
        let transport = ConsoleFixtureTransport(
            wwwStatus: 401,
            wwwBody: "{}",
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: [:])
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)

        await #expect {
            _ = try await runtime.fetchUsage(
                cookieSessionResolver: { domain, cachedOnly in
                    try Self.isolated(service, base: base) {
                        try broker.nextSession(domain: domain, cachedOnly: cachedOnly)
                    }
                },
                cookieSessionInvalidator: { domain, id in
                    Self.isolated(service, base: base) { broker.rejectCookie(domain: domain, id: id) }
                })
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired
        }

        Self.isolated(service, base: base) {
            #expect(CookieHeaderCache.load(provider: .perplexity) == nil)
        }
    }

    @Test
    func `console cookie query and matching accept parent domain while rejecting sibling and lookalike hosts`() {
        #expect(ProviderPluginCookieBroker.queryDomains(for: "console.perplexity.ai") == [
            "console.perplexity.ai",
            "perplexity.ai",
        ])
        #expect(ProviderPluginCookieBroker.queryDomains(for: "www.perplexity.ai") == [
            "www.perplexity.ai",
            "perplexity.ai",
        ])
        #expect(ProviderPluginCookieBroker.queryDomains(for: "qoder.com.cn") == [
            "qoder.com.cn",
            "www.qoder.com.cn",
        ])
        #expect(ProviderPluginCookieBroker.matches(cookieDomain: ".perplexity.ai", domain: "console.perplexity.ai"))
        #expect(ProviderPluginCookieBroker.matches(
            cookieDomain: "console.perplexity.ai",
            domain: "console.perplexity.ai"))
        for rejected in [
            "perplexity.ai",
            "www.perplexity.ai",
            ".www.perplexity.ai",
            "console.perplexity.ai.evil.test",
            ".ai",
        ] {
            #expect(!ProviderPluginCookieBroker.matches(cookieDomain: rejected, domain: "console.perplexity.ai"))
        }
        #expect(!ProviderPluginCookieBroker.matches(cookieDomain: ".com.cn", domain: "qoder.com.cn"))
    }

    #if os(macOS)
    @Test(arguments: BundledPluginTestSupport.engines)
    func `parent domain cookie resolves console balance while excluding sibling www host-only cookie`(
        engine: ProviderPluginEngineKind) async throws
    {
        let rawCookies = try [
            (".perplexity.ai", "parent-session"),
            ("www.perplexity.ai", "www-only-session"),
            ("perplexity.ai", "apex-host-only"),
            ("console.perplexity.ai.evil.test", "lookalike-session"),
        ].map { domain, value in
            try #require(HTTPCookie(properties: [
                .domain: domain,
                .path: "/",
                .name: "__Secure-next-auth.session-token",
                .value: value,
                .secure: true,
            ]))
        }
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailsByOrgID: ["org-alpha-1": Self.singleOrgDetailBody])
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: ["www.perplexity.ai", "console.perplexity.ai"],
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { domain, batch in
                guard batch == 0 else { return nil }
                let queryDomains = Set(ProviderPluginCookieBroker.queryDomains(for: domain))
                let queried = rawCookies.filter { cookie in
                    let host = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    return queryDomains.contains(host)
                }
                let selected = ProviderPluginCookieBroker.cookiesForRequest(queried, domain: domain)
                let header = selected.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                return header.isEmpty ? [] : [(header: header, source: "Synthetic Chrome")]
            },
            legacyUnscopedCacheDomain: "www.perplexity.ai")
        let service = "perplexity-parent-cookie-\(UUID().uuidString)"
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        let usage = try await runtime.fetchUsage(
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service) { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            },
            cookieSessionInvalidator: { domain, id in
                Self.isolated(service) { broker.rejectCookie(domain: domain, id: id) }
            })

        #expect(usage.details.first?.rows.map(\.label) == ["Acme Research"])
        #expect(usage.details.first?.rows.map(\.value) == ["$12.35"])
        let requests = await transport.recordedRequests
        #expect(requests.map(\.host) == [
            "www.perplexity.ai",
            "console.perplexity.ai",
            "console.perplexity.ai",
        ])
        #expect(requests[0].cookie == "__Secure-next-auth.session-token=www-only-session")
        #expect(requests[1].cookie == "__Secure-next-auth.session-token=parent-session")
        #expect(requests[2].cookie == "__Secure-next-auth.session-token=parent-session")
    }
    #endif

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
    func `manual cookie pinned to www origin gives actionable recovery instead of ineffective console sign-in`(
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
            },
            legacyUnscopedCacheDomain: "www.perplexity.ai")
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)

        await #expect {
            _ = try await runtime.fetchUsage(
                cookieSource: .manual,
                cookieSessionResolver: { try broker.nextSession(domain: $0, cachedOnly: $1) },
                cookieSessionInvalidator: { broker.rejectCookie(domain: $0, id: $1) })
        } throws: { error in
            guard let classified = error as? ProviderFetchClassifiedError else { return false }
            let message = classified.localizedDescription
            #if os(macOS)
            return classified.kind == .missingCredential
                && message.contains("Manual cookie headers only apply to www.perplexity.ai")
                && message.contains("Automatic")
                && !message.contains("Sign in at console.perplexity.ai")
            #else
            return classified.kind == .missingCredential
                && message.contains("Manual cookie headers only apply to www.perplexity.ai")
                && message.contains("console.perplexity.ai")
                && !message.contains("Sign in at console.perplexity.ai")
            #endif
        }

        let requests = await transport.recordedRequests
        #expect(requests.map(\.host) == ["www.perplexity.ai"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `twenty four console organizations complete within production timeout with deterministic order`(
        engine: ProviderPluginEngineKind) async throws
    {
        #expect(PerplexityProviderDescriptor.webTimeout == 60)
        var orgEntries: [String] = []
        var detailsByOrgID: [String: String] = [:]
        for index in 1...24 {
            let orgID = "org-\(index)"
            let isDefault = index == 24 ? "true" : "false"
            orgEntries.append(
                #"{"api_org_id":"\#(orgID)","display_name":"Org \#(index)","is_default_org":\#(isDefault)}"#)
            detailsByOrgID[orgID] = #"{"customerInfo":{"balance":\#(index)}}"#
        }
        let groupsBody = "{\"orgs\":[\(orgEntries.joined(separator: ","))]}"
        let transport = ConsoleFixtureTransport(
            groupsBody: groupsBody,
            detailsByOrgID: detailsByOrgID,
            detailDelay: .milliseconds(25))
        let timeout = engine == .javaScriptCore
            ? ProviderPluginRuntime.defaultTimeout
            : PerplexityProviderDescriptor.webTimeout
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "perplexity",
            transport: transport,
            timeout: timeout,
            contextOptions: .production,
            engine: engine)
        let usage = try await Self.fetchWithSeparateOriginCookies(runtime: runtime)

        let rows = try #require(usage.details.first?.rows)
        #expect(rows.count == 24)
        #expect(rows.first?.label == "Org 24")
        #expect(rows.first?.value == "$24.00")
        #expect(rows[1].label == "Org 1")
        #expect(rows[1].value == "$1.00")
        #expect(rows.last?.label == "Org 23")
        #expect(rows.last?.value == "$23.00")
        let maxInFlight = await transport.maxDetailInFlight
        #expect(maxInFlight <= 4)
        if engine == .javaScriptCore {
            #expect(maxInFlight > 1)
        }
    }

    @Test(
        arguments: [
            #"{"detail":{"error_code":"other_error"}}"#,
            "Not Found",
            "{}",
        ],
        BundledPluginTestSupport.engines)
    func `non no_ubb_customer 404 responses keep API failure without querying console`(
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
            guard let classified = error as? ProviderFetchClassifiedError else { return false }
            return classified.kind == .apiFailure
                && classified.localizedDescription == "Perplexity API error: HTTP 404"
        }

        let requests = await transport.recordedRequests
        #expect(requests.map(\.host) == ["www.perplexity.ai"])
    }

    @Test(
        arguments: [
            #"{"orgs":[{"api_org_id":"../admin","display_name":"Bad"}]}"#,
            #"{"orgs":[{"api_org_id":"org/1","display_name":"Bad"}]}"#,
            #"{"orgs":[{"api_org_id":"","display_name":"Bad"}]}"#,
            #"{"orgs":[{"api_org_id":123,"display_name":"Bad"}]}"#,
            #"{"orgs":"not-an-array"}"#,
            "not-json",
        ],
        BundledPluginTestSupport.engines)
    func `malformed or unsafe console org identifiers fail parsing before requesting detail URL`(
        groupsBody: String,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(groupsBody: groupsBody, detailsByOrgID: [:])
        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .parseFailure
        }

        let requests = await transport.recordedRequests
        #expect(requests.map(\.path) == [
            "/rest/billing/credits",
            "/rest/pplx-api/v2/groups",
        ])
    }

    @Test(
        arguments: [
            "{}",
            #"{"customerInfo":{}}"#,
            #"{"customerInfo":{"balance":null}}"#,
            #"{"customerInfo":{"balance":"12.34"}}"#,
            "not-json",
        ],
        BundledPluginTestSupport.engines)
    func `malformed or missing console balance fails parsing instead of defaulting to zero`(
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
    func `empty console org list fails explicitly instead of returning blank snapshot`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleFixtureTransport(groupsBody: #"{"orgs":[]}"#, detailsByOrgID: [:])
        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            guard let classified = error as? ProviderFetchClassifiedError else { return false }
            return classified.kind == .apiFailure
                && classified.localizedDescription.contains("no API organizations")
        }
    }

    @Test(
        arguments: [
            (401, ProviderFetchClassifiedError.Kind.authenticationExpired),
            (403, ProviderFetchClassifiedError.Kind.permissionDenied),
            (429, ProviderFetchClassifiedError.Kind.rateLimited),
            (503, ProviderFetchClassifiedError.Kind.providerUnavailable),
        ],
        BundledPluginTestSupport.engines)
    func `console detail HTTP errors map to expected failure kinds`(
        caseValue: (Int, ProviderFetchClassifiedError.Kind),
        engine: ProviderPluginEngineKind) async throws
    {
        let (status, expectedKind) = caseValue
        let transport = ConsoleFixtureTransport(
            groupsBody: Self.singleOrgListBody,
            detailStatus: status,
            detailsByOrgID: [:])
        await #expect {
            _ = try await Self.fetchWithSeparateOriginCookies(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == expectedKind
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `rejected console session advances to next console browser candidate`(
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
                    return [("__Secure-next-auth.session-token=www-session", "Chrome")]
                case "console.perplexity.ai":
                    return [
                        ("__Secure-next-auth.session-token=stale-console", "Safari"),
                        ("__Secure-next-auth.session-token=fresh-console", "Chrome"),
                    ]
                default:
                    return []
                }
            },
            legacyUnscopedCacheDomain: "www.perplexity.ai")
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

    @Test
    func `perplexity descriptor wires production timeout and legacy consumer cache domain`() throws {
        let webSource = try #require(PerplexityProviderDescriptor.spec.webSource)
        #expect(PerplexityProviderDescriptor.webTimeout == 60)
        #expect(webSource.legacyCookieCacheDomain == "www.perplexity.ai")
        let browserDetection = BrowserDetection()
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .web,
            includeCredits: false,
            webTimeout: 15,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
        let strategy = PerplexityProviderDescriptor.spec.webStrategy(webSource, context: context)
        #expect(strategy.timeout == 60)
    }

    private static func fetchWithSeparateOriginCookies(
        engine: ProviderPluginEngineKind,
        transport: ConsoleFixtureTransport) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        return try await Self.fetchWithSeparateOriginCookies(runtime: runtime)
    }

    private static func fetchWithSeparateOriginCookies(
        runtime: ProviderPluginRuntime) async throws -> UsageSnapshot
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
            },
            legacyUnscopedCacheDomain: "www.perplexity.ai")
        let service = "perplexity-api-console-\(UUID().uuidString)"
        return try await runtime.fetchUsage(
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service) { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            },
            cookieSessionInvalidator: { domain, id in
                Self.isolated(service) { broker.rejectCookie(domain: domain, id: id) }
            })
    }

    private static func isolated<T>(_ service: String, base: URL? = nil, operation: () throws -> T) rethrows -> T {
        let legacyBase = base ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            if base == nil {
                try? FileManager.default.removeItem(at: legacyBase)
            }
        }
        return try KeychainCacheStore.withImplicitTestStoreForTesting {
            try KeychainCacheStore.withServiceOverrideForTesting(service) {
                try CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacyBase, operation: operation)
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
        let detailDelay: Duration?
        var recordedRequests: [RecordedRequest] = []
        private var activeDetailRequests = 0
        var maxDetailInFlight = 0

        init(
            wwwStatus: Int = 404,
            wwwBody: String = PerplexityPluginTests.noUBBBody,
            groupsStatus: Int = 200,
            groupsBody: String,
            detailStatus: Int = 200,
            rejectedConsoleCookies: Set<String> = [],
            detailsByOrgID: [String: String],
            detailDelay: Duration? = nil)
        {
            self.wwwStatus = wwwStatus
            self.wwwBody = wwwBody
            self.groupsStatus = groupsStatus
            self.groupsBody = groupsBody
            self.detailStatus = detailStatus
            self.rejectedConsoleCookies = rejectedConsoleCookies
            self.detailsByOrgID = detailsByOrgID
            self.detailDelay = detailDelay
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

            if host == "console.perplexity.ai", url.path.hasPrefix("/rest/pplx-api/v2/groups/") {
                self.activeDetailRequests += 1
                self.maxDetailInFlight = max(self.maxDetailInFlight, self.activeDetailRequests)
                defer { self.activeDetailRequests -= 1 }
                if let detailDelay = self.detailDelay {
                    try await Task.sleep(for: detailDelay)
                }
            }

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
