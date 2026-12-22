import Foundation
import Testing
@testable import CodexBarCore

struct HelmcodeCookieCompatibilityTests {
    @TaskLocal private static var cacheContext: CacheContext?

    @Test(arguments: BundledPluginTestSupport.engines)
    func `automatic sessions ignore both parent caches and filter for each API host`(
        engine: ProviderPluginEngineKind) async throws
    {
        try await Self.isolated {
            for parent in ["helmcode.com", "nan.builders"] {
                _ = try Self.store(domain: parent, header: "apex=legacy")
            }
            let broker = ProviderPluginCookieBroker(
                provider: .helmcode,
                domains: HelmcodePluginTests.cookieDomains,
                settings: .init(cookieSource: .auto, manualCookieHeader: nil),
                batches: { domain, batch in
                    guard batch == 0 else { return nil }
                    let parent = domain.hasSuffix("nan.builders") ? "nan.builders" : "helmcode.com"
                    let host = "cloud-api.\(parent)"
                    let query = ProviderPluginCookieBroker.cookieQuery(
                        domain: domain,
                        declaredDomains: HelmcodePluginTests.cookieDomains)
                    #expect(query.domains == [host, parent])
                    let scopes = [
                        ("api", host),
                        ("shared", ".\(parent)"),
                        ("apex", parent),
                        ("other", "cloud.\(parent)"),
                    ]
                    let cookies = try scopes.map { name, scope in
                        try #require(HTTPCookie(properties: [
                            .domain: scope, .path: "/", .name: name, .value: "fixture",
                        ]))
                    }
                    let header = ProviderPluginCookieBroker.cookiesForRequest(cookies, domain: domain)
                        .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    return [(header, "Synthetic")]
                })
            let result = try await Self.fetch(engine: engine, broker: broker) { request in
                request.url?.host == "cloud-api.helmcode.com" ? 401 : 200
            }
            #expect(result.requests.compactMap { $0.url?.host } == [
                "cloud-api.helmcode.com", "cloud-api.nan.builders", "cloud-api.nan.builders", "cloud-api.nan.builders",
            ])
            #expect(result.requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Cookie") == "api=fixture; shared=fixture"
            })
            #expect(Self.cached("cloud-api.helmcode.com") == nil)
            #expect(Self.cached("cloud-api.nan.builders")?.cookieHeader == "api=fixture; shared=fixture")
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `late rejection cannot remove a newer API session`(engine: ProviderPluginEngineKind) async throws {
        try await Self.isolated {
            _ = try Self.store(domain: "cloud-api.helmcode.com", header: "session=old-cloud")
            _ = try Self.store(domain: "cloud-api.nan.builders", header: "session=current-nan")
            let imports = LockIsolated<[String]>([])
            let broker = Self.broker(imports: imports)

            let result = try await Self.fetch(engine: engine, broker: broker, sessionStatus: { request in
                guard request.value(forHTTPHeaderField: "Cookie") == "session=old-cloud" else { return 200 }
                CookieHeaderCache.store(
                    provider: .helmcode,
                    scope: .providerVariant("cloud-api.helmcode.com"),
                    cookieHeader: "session=newer-cloud",
                    sourceLabel: "Synthetic newer session")
                return 401
            })

            #expect(result.usage.identity?.accountOrganization == "NaN Builders")
            #expect(Self.cached("cloud-api.helmcode.com")?.cookieHeader == "session=newer-cloud")
            #expect(Self.cached("cloud-api.nan.builders")?.cookieHeader == "session=current-nan")
            #expect(imports.value == ["cloud-api.helmcode.com"])
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `NaN cache remains usable when Cloud browser access is unavailable`(
        engine: ProviderPluginEngineKind) async throws
    {
        try await Self.isolated {
            let nan = try Self.store(domain: "cloud-api.nan.builders", header: "session=nan")
            let imports = LockIsolated<[String]>([])
            let broker = Self.broker(imports: imports)

            let result = try await Self.fetch(engine: engine, broker: broker)

            #expect(result.usage.identity?.accountOrganization == "NaN Builders")
            #expect(result.requests.count == 3)
            #expect(result.requests.allSatisfy { $0.url?.host == "cloud-api.nan.builders" })
            #expect(result.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nan.cookieHeader })
            #expect(imports.value == ["cloud-api.helmcode.com"])
            #expect(Self.cached("cloud-api.nan.builders")?.cookieHeader == nan.cookieHeader)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `API host cache remains usable without a previous Cloud entry`(engine: ProviderPluginEngineKind) async throws {
        try await Self.isolated {
            let cloud = try Self.store(domain: "cloud-api.helmcode.com", header: "session=current-cloud")
            let imports = LockIsolated<[String]>([])
            let broker = Self.broker(imports: imports)

            let result = try await Self.fetch(engine: engine, broker: broker)

            #expect(result.usage.identity?.accountOrganization == "Helmcode Cloud")
            #expect(result.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == cloud.cookieHeader })
            #expect(imports.value.isEmpty)
            #expect(Self.cached("cloud-api.helmcode.com")?.cookieHeader == cloud.cookieHeader)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines, ["helmcode", "nanBuilders"])
    func `manual tenant selection does not consume or change existing caches`(
        engine: ProviderPluginEngineKind,
        tenant: String) async throws
    {
        try await Self.isolated {
            let cloud = try Self.store(domain: "helmcode.com", header: "session=previous-cloud")
            let nan = try Self.store(domain: "nan.builders", header: "session=nan")
            let imports = LockIsolated<[String]>([])
            let broker = Self.broker(imports: imports, source: .manual)

            let result = try await Self.fetch(engine: engine, broker: broker, source: .manual, tenant: tenant)

            let host = tenant == "helmcode" ? "cloud-api.helmcode.com" : "cloud-api.nan.builders"
            #expect(result.requests.allSatisfy { $0.url?.host == host })
            #expect(result.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "session=manual" })
            #expect(imports.value.isEmpty)
            #expect(Self.cached("helmcode.com")?.cookieHeader == cloud.cookieHeader)
            #expect(Self.cached("nan.builders")?.cookieHeader == nan.cookieHeader)
        }
    }

    private static func cached(_ domain: String) -> CookieHeaderCache.Entry? {
        CookieHeaderCache.load(provider: .helmcode, scope: .providerVariant(domain))
    }

    private static func store(domain: String, header: String) throws -> CookieHeaderCache.Entry {
        CookieHeaderCache.store(
            provider: .helmcode,
            scope: .providerVariant(domain),
            cookieHeader: header,
            sourceLabel: "Synthetic cached session",
            now: HelmcodePluginTests.now)
        return try #require(self.cached(domain))
    }

    private static func broker(
        imports: LockIsolated<[String]>,
        source: ProviderCookieSource = .auto) -> ProviderPluginCookieBroker
    {
        ProviderPluginCookieBroker(
            provider: .helmcode,
            domains: HelmcodePluginTests.cookieDomains,
            settings: .init(cookieSource: source, manualCookieHeader: "session=manual"),
            batches: { domain, _ in
                imports.setValue(imports.value + [domain])
                throw URLError(.userAuthenticationRequired)
            })
    }

    private static func fetch(
        engine: ProviderPluginEngineKind,
        broker: ProviderPluginCookieBroker,
        source: ProviderCookieSource = .auto,
        tenant: String = "helmcode",
        sessionStatus: @escaping @Sendable (URLRequest) -> Int = { _ in 200 }) async throws
        -> (usage: UsageSnapshot, requests: [URLRequest])
    {
        let context = try #require(Self.cacheContext)
        let quota = try HelmcodePluginTests.fixture("quota")
        let billing = try HelmcodePluginTests.fixture("billing")
        let credits = try HelmcodePluginTests.fixture("credits")
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            let domain = url.host == "cloud-api.helmcode.com" ? "helmcode.com" : "nan.builders"
            #expect(request.value(forHTTPHeaderField: "Origin") == "https://cloud.\(domain)")
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://cloud.\(domain)/dashboard")
            let body: String
            let status: Int
            switch url.path {
            case "/api/usage/quota":
                body = quota
                status = context.perform { sessionStatus(request) }
            case "/api/usage/credits":
                // The compatibility fixtures only cover token-metered tenants.
                body = "{}"
                let code = context.perform { sessionStatus(request) }
                status = code == 200 ? 404 : code
            case "/api/billing":
                body = billing
                status = 200
            case "/api/billing/credits":
                #expect(url.host == "cloud-api.helmcode.com")
                body = credits
                status = 200
            default:
                throw URLError(.badURL)
            }
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])))
        }
        let runtime = try BundledPluginTestSupport.runtime("helmcode", engine: engine, transport: transport)
        #expect(runtime.manifest.cookieDomains == HelmcodePluginTests.cookieDomains)
        let usage = try await runtime.fetchUsage(
            settings: ["TENANT": tenant],
            now: HelmcodePluginTests.now,
            cookieSource: source,
            cookieInvalidator: { domain in
                context.perform { broker.rejectCookie(domain: domain) }
            },
            cookieSessionResolver: { domain, cachedOnly in
                try context.perform { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            },
            cookieSessionInvalidator: { domain, id in
                context.perform { broker.rejectCookie(domain: domain, id: id) }
            },
            cookieResolver: { provider, domain in
                #expect(provider == .helmcode)
                return try context.perform { try broker.cookieHeader(domain: domain) }
            })
        return await (usage, transport.requests())
    }

    private static func isolated(_ operation: () async throws -> Void) async rethrows {
        let context = CacheContext(
            service: "helmcode-compatibility-\(UUID().uuidString)",
            legacyURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: context.legacyURL) }
        try await Self.$cacheContext.withValue(context) {
            try await KeychainCacheStore.withImplicitTestStoreForTesting {
                try await KeychainCacheStore.withServiceOverrideForTesting(context.service) {
                    try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(
                        context.legacyURL, operation: operation)
                }
            }
        }
    }

    private struct CacheContext: Sendable {
        let service: String
        let legacyURL: URL

        func perform<T>(_ operation: () throws -> T) rethrows -> T {
            try KeychainCacheStore.withImplicitTestStoreForTesting {
                try KeychainCacheStore.withServiceOverrideForTesting(self.service) {
                    try CookieHeaderCache.withLegacyBaseURLOverrideForTesting(self.legacyURL, operation: operation)
                }
            }
        }
    }
}
