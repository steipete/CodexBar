import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(macOS)
@testable import CodexBar
#endif

struct TraeCNPluginTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let cookie = "sessionid=fixture-session"
    private static let fixture = #"""
    {"is_credits_billing":true,"usage_summary":{"total_amount":10000,"consumed_amount":2000},
    "user_entitlement_pack_list":[
      {"group_type":0,"status":1,"display_desc":"Fixture Pro","expire_time":2000000000,"next_billing_time":1900000000},
      {"group_type":4,"status":1,"expire_time":1850000000}]}
    """#

    #if os(macOS)
    @Test(arguments: BundledPluginTestSupport.engines)
    func `both requests use only API host and shared parent cookies`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = LockIsolated<[String]>([])
        let imports = LockIsolated<[String]>([])
        let runtime = try Self.runtime(engine: engine, requests: requests)
        let broker = ProviderPluginCookieBroker(
            provider: .traecn,
            domains: runtime.manifest.cookieDomains,
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { domain, batch in
                imports.setValue(imports.value + [domain])
                guard batch == 0 else { return nil }
                let query = ProviderPluginCookieBroker.cookieQuery(
                    domain: domain,
                    declaredDomains: runtime.manifest.cookieDomains)
                #expect(query.domains == ["api.trae.cn", "trae.cn"])
                let parentCookie = try #require(HTTPCookie(properties: [
                    .domain: ".trae.cn", .path: "/", .name: "sessionid", .value: "fixture-session",
                ]))
                let hostOnlyApex = try #require(HTTPCookie(properties: [
                    .domain: "trae.cn", .path: "/", .name: "apex_only", .value: "must-not-leak",
                ]))
                let api = try #require(HTTPCookie(properties: [
                    .domain: "api.trae.cn", .path: "/", .name: "api_only", .value: "fixture",
                ]))
                let sibling = try #require(HTTPCookie(properties: [
                    .domain: "www.trae.cn", .path: "/", .name: "www_only", .value: "fixture",
                ]))
                let cookies = ProviderPluginCookieBroker.cookiesForRequest(
                    [parentCookie, hostOnlyApex, api, sibling],
                    domain: domain)
                let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                return header.isEmpty ? [] : [(header: header, source: "Synthetic parent-domain browser")]
            })
        let usage = try await Self.fetch(runtime: runtime, cookies: broker)
        #expect(usage.primary?.usedPercent == 20)
        #expect(imports.value == ["api.trae.cn"])
        #expect(requests.value == [
            "/cloudide/api/v3/common/GetUserToken " + Self.cookie + "; api_only=fixture",
            "/trae/api/v2/pay/user_current_entitlement_list " + Self.cookie + "; api_only=fixture",
        ])
    }

    @Test @MainActor
    func `settings cookie picker reads provider-variant cache scope for Trae CN`() throws {
        let service = "traecn-settings-cache-\(UUID().uuidString)"
        let legacy = FileManager.default.temporaryDirectory.appendingPathComponent(service)
        defer { try? FileManager.default.removeItem(at: legacy) }
        try KeychainCacheStore.withImplicitTestStoreForTesting {
            try KeychainCacheStore.withServiceOverrideForTesting(service) {
                try CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacy) {
                    let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(
                        suite: "TraeCNPluginTests-settings-cache")
                    let implementation = try #require(ProviderCatalog.implementation(for: .traecn))
                    let pickers = implementation.settingsPickers(
                        context: fixture.settingsContext(provider: .traecn))
                    let picker = try #require(pickers.first { $0.id == "traecn-cookie-source" })
                    CookieHeaderCache.store(
                        provider: .traecn,
                        scope: .providerVariant("trae.cn"),
                        cookieHeader: "apex_only=fixture",
                        sourceLabel: "Safari",
                        now: Date().addingTimeInterval(60))
                    #expect(picker.trailingText?()?.contains("Safari") != true)
                    CookieHeaderCache.store(
                        provider: .traecn,
                        scope: .providerVariant("api.trae.cn"),
                        cookieHeader: Self.cookie,
                        sourceLabel: "Chrome")
                    let trailing = try #require(picker.trailingText?())
                    #expect(trailing.contains("Chrome"))
                }
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `manual API-origin cookies still use the shared broker`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try Self.runtime(engine: engine)
        let broker = ProviderPluginCookieBroker(
            provider: .traecn,
            domains: runtime.manifest.cookieDomains,
            settings: .init(
                cookieSource: .manual,
                manualCookieHeader: Self.cookie,
                manualCookieOrigin: "https://api.trae.cn"),
            batches: { _, _ in Issue.record("Manual cookies must not import a browser"); return nil })
        let usage = try await Self.fetch(runtime: runtime, cookies: broker)
        #expect(usage.primary?.usedPercent == 20)
    }

    private static func fetch(
        runtime: ProviderPluginRuntime,
        cookies: ProviderPluginCookieBroker) async throws -> UsageSnapshot
    {
        let service = "traecn-broker-\(UUID().uuidString)"
        let legacy = FileManager.default.temporaryDirectory.appendingPathComponent(service)
        defer { try? FileManager.default.removeItem(at: legacy) }
        return try await runtime.fetchUsage(
            now: Self.now,
            cookieSource: cookies.cookieSource,
            cookieSessionResolver: { domain, cachedOnly in
                // QuickJS crosses a detached-task boundary; isolate cache access inside that callback.
                try KeychainCacheStore.withImplicitTestStoreForTesting {
                    try KeychainCacheStore.withServiceOverrideForTesting(service) {
                        try CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacy) {
                            try cookies.nextSession(domain: domain, cachedOnly: cachedOnly)
                        }
                    }
                }
            })
    }
    #endif

    @Test(arguments: BundledPluginTestSupport.engines)
    func `credit summary does not invent reset or renewal dates`(engine: ProviderPluginEngineKind) async throws {
        let usage = try await Self.fetch(engine: engine)
        #expect(usage.primary?.usedPercent == 20)
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.subscriptionRenewsAt == nil)
        #expect(usage.subscriptionExpiresAt == nil)
        #expect(usage.identity?.providerID == .traecn)
        #expect(usage.identity?.loginMethod == "Fixture Pro")
        #expect(usage.details.first?.title == "Credits")
        #expect(usage.details.first?.rows.map(\.value) == ["2,000", "10,000", "8,000"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `fractional credits align all summary rows to two decimals`(engine: ProviderPluginEngineKind) async throws {
        let body = #"{"is_credits_billing":true,"usage_summary":{"total_amount":16400,"consumed_amount":5677.34}}"#
        let usage = try await Self.fetch(body: body, engine: engine)
        #expect(usage.details.first?.rows.map(\.value) == ["5,677.34", "16,400.00", "10,722.66"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `zero credits remain visible without a fabricated quota`(engine: ProviderPluginEngineKind) async throws {
        let body = #"{"is_credits_billing":true,"usage_summary":{"total_amount":0,"consumed_amount":0}}"#
        let usage = try await Self.fetch(body: body, engine: engine)
        #expect(usage.primary == nil)
        #expect(usage.subscriptionRenewsAt == nil)
        #expect(usage.details.first?.rows.map(\.value) == ["0", "0", "0"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid credits and dollar billing do not become zero usage`(engine: ProviderPluginEngineKind) async {
        for body in [
            "null",
            #"{"is_credits_billing":true}"#,
            #"{"is_credits_billing":true,"usage_summary":{"total_amount":100}}"#,
            #"{"is_credits_billing":true,"usage_summary":{"total_amount":100,"consumed_amount":-1}}"#,
            #"{"is_credits_billing":true,"usage_summary":{"total_amount":"100","consumed_amount":1}}"#,
            #"{"is_credits_billing":false,"usage_summary":{"total_amount":100,"consumed_amount":1}}"#,
        ] {
            await CookiePluginFixtures.expectFailure(.parseFailure) {
                try await Self.fetch(body: body, engine: engine)
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `rejected sessions are replaced lazily and traversal stops on success`(
        engine: ProviderPluginEngineKind) async throws
    {
        let requests = LockIsolated<[String]>([])
        let runtime = try Self.runtime(engine: engine, requests: requests)
        let next = LockIsolated(0)
        _ = try await runtime.fetchUsage(
            now: Self.now,
            cookieSource: .auto,
            cookieSessionResolver: { domain, _ in
                #expect(domain == "api.trae.cn")
                let index = next.value
                next.setValue(index + 1)
                let headers = ["rejected=fixture", Self.cookie, "unused=fixture"]
                guard index < headers.count else { return nil }
                return ProviderPluginCookieSession(
                    header: headers[index], source: "Fixture", origin: "https://\(domain)")
            })
        #expect(next.value == 2)
        #expect(requests.value.count == 3)
        #expect(!requests.value.contains { $0.contains("unused") })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP 200 sign-out rejects only the stale Trae CN session`(
        engine: ProviderPluginEngineKind) async throws
    {
        let stale = ProviderPluginCookieSession(header: "stale=fixture", source: "First", origin: "https://api.trae.cn")
        let fresh = ProviderPluginCookieSession(header: Self.cookie, source: "Second", origin: stale.origin)
        let rejected = LockIsolated<[String]>([])
        let runtime = try Self.runtime(engine: engine, tokenBody: { cookie in
            cookie == stale.header ? #"{"code":1001}"# : #"{"Result":{"Token":"fixture-jwt"}}"#
        })
        let next = LockIsolated(0)
        let usage = try await runtime.fetchUsage(
            now: Self.now,
            cookieSource: .auto,
            cookieSessionResolver: { _, _ in
                let index = next.value
                next.setValue(index + 1)
                return index == 0 ? stale : (index == 1 ? fresh : nil)
            },
            cookieSessionInvalidator: { _, id in rejected.setValue(rejected.value + [id]) })
        #expect(usage.primary?.usedPercent == 20)
        #expect(next.value == 2)
        #expect(rejected.value == [stale.id])
    }

    @Test(arguments: [
        ("text/html; charset=utf-8", "Sign in"),
        ("application/json", "  <!DOCTYPE html><html>Sign in</html>"),
    ], BundledPluginTestSupport.engines)
    func `HTTP 200 HTML login page rejects stale Trae CN session and fails over`(
        htmlCase: (contentType: String, body: String),
        engine: ProviderPluginEngineKind) async throws
    {
        let stale = ProviderPluginCookieSession(
            header: "stale=fixture", source: "First", origin: "https://api.trae.cn")
        let fresh = ProviderPluginCookieSession(header: Self.cookie, source: "Second", origin: stale.origin)
        let rejected = LockIsolated<[String]>([])
        let runtime = try Self.runtime(
            engine: engine,
            tokenBody: { cookie in
                cookie == stale.header ? htmlCase.body : #"{"Result":{"Token":"fixture-jwt"}}"#
            },
            tokenContentType: { cookie in
                cookie == stale.header ? htmlCase.contentType : "application/json"
            })
        let next = LockIsolated(0)
        let usage = try await runtime.fetchUsage(
            now: Self.now,
            cookieSource: .auto,
            cookieSessionResolver: { _, _ in
                let index = next.value
                next.setValue(index + 1)
                return index == 0 ? stale : (index == 1 ? fresh : nil)
            },
            cookieSessionInvalidator: { _, id in rejected.setValue(rejected.value + [id]) })
        #expect(usage.primary?.usedPercent == 20)
        #expect(next.value == 2)
        #expect(rejected.value == [stale.id])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unexpected token replies preserve the session unless explicitly signed out`(
        engine: ProviderPluginEngineKind) async throws
    {
        for (payload, kind) in [
            (#"{"code":1001}"#, ProviderFetchClassifiedError.Kind.authenticationExpired),
            (#"{"ResponseMetadata":{"Error":{"Code":"Unauthorized"}}}"#, .authenticationExpired),
            (#"{"ResponseMetadata":{"Error":{"Code":"Unavailable"}}}"#, .parseFailure),
            (#"{"Result":{"Token":""}}"#, .parseFailure),
            (#"{"Result":{}}"#, .parseFailure),
            ("null", .parseFailure),
        ] {
            let runtime = try Self.runtime(engine: engine, tokenBody: { _ in payload })
            let rejected = LockIsolated(false)
            let next = LockIsolated(false)
            await CookiePluginFixtures.expectFailure(kind) {
                try await runtime.fetchUsage(
                    now: Self.now,
                    cookieSource: .auto,
                    cookieSessionResolver: { _, _ in
                        guard !next.value else { return nil }
                        next.setValue(true)
                        return ProviderPluginCookieSession(
                            header: Self.cookie,
                            source: "Fixture",
                            origin: "https://api.trae.cn")
                    },
                    cookieSessionInvalidator: { _, _ in rejected.setValue(true) })
            }
            #expect(rejected.value == (kind == .authenticationExpired))
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `off cookies never import or contact the API`(engine: ProviderPluginEngineKind) async throws {
        let requests = LockIsolated<[String]>([])
        let runtime = try Self.runtime(engine: engine, requests: requests)
        await CookiePluginFixtures.expectFailure(.missingCredential) {
            try await runtime.fetchUsage(cookieSource: .off, cookieResolver: { _, _ in
                Issue.record("Off must not read browser cookies")
                return Self.cookie
            })
        }
        #expect(requests.value.isEmpty)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `API failures retain classification and never echo bodies or tokens`(
        engine: ProviderPluginEngineKind) async
    {
        for (code, kind) in [
            (401, ProviderFetchClassifiedError.Kind.authenticationExpired),
            (429, .rateLimited),
            (503, .providerUnavailable),
        ] {
            do {
                _ = try await Self.fetch(engine: engine, usageStatus: code)
                Issue.record("Expected classified failure")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == kind)
                #expect(!error.message.contains("private-response"))
                #expect(!error.message.contains("fixture-jwt"))
            } catch { Issue.record("Unexpected error: \(error)") }
        }
    }

    @Test
    func `provider uses shared cookies and starts disabled`() {
        let descriptor = TraeCNProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.browserCookieOrder == ProviderBrowserCookieDefaults.defaultImportOrder)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .web])
    }

    private static func fetch(
        body: String = Self.fixture,
        engine: ProviderPluginEngineKind,
        usageStatus: Int = 200) async throws -> UsageSnapshot
    {
        let runtime = try Self.runtime(engine: engine, body: body, usageStatus: usageStatus)
        return try await runtime.fetchUsage(
            now: Self.now, cookieSource: .manual, cookieResolver: { _, _ in Self.cookie })
    }

    private static func runtime(
        engine: ProviderPluginEngineKind,
        body: String = Self.fixture,
        usageStatus: Int = 200,
        requests: LockIsolated<[String]> = LockIsolated([]),
        tokenBody: (@Sendable (String) -> String)? = nil,
        tokenContentType: (@Sendable (String) -> String)? = nil) throws -> ProviderPluginRuntime
    {
        try BundledPluginTestSupport.runtime(
            "traecn",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                #expect(url.host == "api.trae.cn")
                #expect(request.httpMethod == "POST")
                let path = url.path
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                requests.setValue(requests.value + [path + " " + cookie])
                let isToken = path == "/cloudide/api/v3/common/GetUserToken"
                #expect(isToken || path == "/trae/api/v2/pay/user_current_entitlement_list")
                let status = cookie.hasPrefix("rejected=") ? 401 : (isToken ? 200 : usageStatus)
                if isToken {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                } else {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == "Cloud-IDE-JWT fixture-jwt")
                    let bodyData = try #require(request.httpBody)
                    let payload = try JSONSerialization.jsonObject(with: bodyData) as? [String: Bool]
                    #expect(payload == ["require_usage": true, "full_data": true])
                }
                let contentType = isToken ? (tokenContentType?(cookie) ?? "application/json") : "application/json"
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: ["Content-Type": contentType]))
                let payload = if status == 200 {
                    isToken ? (tokenBody?(cookie) ?? #"{"Result":{"Token":"fixture-jwt"}}"#) : body
                } else {
                    "private-response"
                }
                return (Data(payload.utf8), response)
            })
    }
}
