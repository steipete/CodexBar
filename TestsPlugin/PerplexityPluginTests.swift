import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct PerplexityPluginTests {
    private static let domains: Set<String> = ["www.perplexity.ai", "console.perplexity.ai", "perplexity.ai"]
    private static let allowancePath = "/rest/billing/quota/transparent-allowances"
    private static let consumerCredits = """
    {"balance_cents":95,"renewal_date_ts":1900000000,"current_period_purchased_cents":0,
     "total_usage_cents":10,"credit_grants":[{"type":"recurring","amount_cents":100}],"org_pool_draws_cents":5}
    """
    private static let groups = #"""
    {"orgs":[{"api_org_id":"sandbox","display_name":"Sandbox"},
    {"api_org_id":"primary","display_name":"Production","is_default_org":true}]}
    """#

    @Test(arguments: [false, true], BundledPluginTestSupport.engines)
    func `API balances stay separate and console rejection preserves the consumer session`(
        staleAtDetail: Bool,
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleTransport(staleAtDetail: staleAtDetail)
        let broker = Self.broker(staleConsole: true)
        let service = UUID().uuidString
        let usage = try await Self.fetch(engine: engine, transport: transport, broker: broker, service: service)
        #expect(usage.details.first?.title == "API balance")
        #expect(usage.details.first?.rows.map(\.label) == ["Production", "Sandbox"])
        #expect(usage.details.first?.rows.map(\.value) == ["$12.35", "$0.00"])
        #expect(usage.primary == nil && usage.secondary == nil && usage.tertiary == nil)
        #expect(usage.providerCost == nil && usage.extraRateWindows == nil)
        #expect(usage.identity?.accountOrganization == nil)
        #expect(usage.identity?.loginMethod == "API Console")
        let requests = await transport.requests
        #expect(requests.first?.url?.host == "www.perplexity.ai")
        for request in requests.dropFirst() {
            #expect(request.url?.host == "console.perplexity.ai")
            #expect(request.value(forHTTPHeaderField: "Cookie") != "authjs.session-token=fixture-consumer-session")
            #expect(request.value(forHTTPHeaderField: "Origin") == "https://console.perplexity.ai")
        }
        #expect(requests.filter { $0.url?.path == "/rest/pplx-api/v2/groups" }.count == 2)
        Self.isolated(service) {
            #expect(CookieHeaderCache.load(provider: .perplexity, scope: .providerVariant("www.perplexity.ai"))?
                .cookieHeader == "authjs.session-token=fixture-consumer-session")
            #expect(CookieHeaderCache.load(provider: .perplexity, scope: .providerVariant("console.perplexity.ai"))?
                .cookieHeader == "authjs.session-token=fixture-console-session")
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `manual consumer header remains pinned and explains console recovery`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ConsoleTransport()
        let broker = ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: Self.domains,
            settings: .init(cookieSource: .manual, manualCookieHeader: "authjs.session-token=fixture-consumer-session"),
            batches: { _, _ in Issue.record("Manual mode imported cookies"); return nil })
        await #expect {
            _ = try await Self.fetch(engine: engine, transport: transport, broker: broker)
        } throws: { error in
            let classified = error as? ProviderFetchClassifiedError
            return classified?.kind == .missingCredential
                && error.localizedDescription.contains("Manual cookie headers only apply to www.perplexity.ai")
                && error.localizedDescription.contains("console.perplexity.ai")
                && !error.localizedDescription.contains("Sign in at console.perplexity.ai")
        }
        #expect(await transport.requests.map { $0.url?.host } == ["www.perplexity.ai"])
    }

    @Test(arguments: [false, true], BundledPluginTestSupport.engines)
    func `bounded organization requests fit the production deadline and deduplicate IDs`(
        simulateSlowCalls: Bool,
        engine: ProviderPluginEngineKind) async throws
    {
        let entries = (1...24).map {
            #"{"api_org_id":"org-\#($0)","display_name":"Org \#($0)","is_default_org":\#($0 == 24)}"#
        }
        let groups = "{\"orgs\":[\((entries + [entries[0]]).joined(separator: ","))]}"
        let transport = ConsoleTransport(groups: groups, delay: simulateSlowCalls ? nil : .seconds(1))
        let web = try #require(PerplexityProviderDescriptor.spec.webSource)
        #expect(web.legacyCookieCacheDomain == "www.perplexity.ai")
        guard case let .fixed(timeout) = web.timeout else {
            Issue.record("Expected a fixed production timeout")
            return
        }
        #expect(timeout == 60)
        let bundle = try #require(CodexBarCoreResources.bundle)
        let source = try String(
            contentsOf: #require(bundle.url(forResource: "perplexity", withExtension: "js")), encoding: .utf8)
        // Advance slow calls, then allow a batch with one second left before the shared budget expires.
        let clock = """
        Date.now = (() => { let reads = 0; return () => {
          const read = reads++;
          return read < 6 ? read * 9000 : read < 10 ? 54000 : 63000;
        }; })();
        """
        let runtime = try ProviderPluginRuntime(
            source: (simulateSlowCalls ? clock : "") + "\n" + source,
            resourceBundle: bundle,
            transport: transport,
            timeout: timeout,
            contextOptions: .production,
            engine: engine)
        #expect(runtime.manifest.cookieDomains == Self.domains)
        if simulateSlowCalls {
            await #expect {
                _ = try await Self.fetch(runtime: runtime, broker: Self.broker())
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .apiFailure
                    && error.localizedDescription.contains("refresh budget")
            }
            let requests = await transport.requests
            #expect(requests.count == 10)
            #expect(requests.suffix(4).allSatisfy { $0.timeoutInterval == 1 })
            return
        }
        let usage = try await Self.fetch(runtime: runtime, broker: Self.broker())
        let rows = try #require(usage.details.first?.rows)
        #expect(rows.count == 24)
        #expect(rows.first?.label == "Org 24")
        #expect(rows.last?.label == "Org 23")
        #expect(await transport.requests.count == 26)
        #expect(await transport.maxInFlight <= 4)
        if engine == .javaScriptCore { #expect(await transport.maxInFlight > 1) }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `organization cap fails explicitly instead of silently dropping balances`(
        engine: ProviderPluginEngineKind) async throws
    {
        let entries = (1...25).map { #"{"api_org_id":"org-\#($0)"}"# }
        let transport = ConsoleTransport(groups: "{\"orgs\":[\(entries.joined(separator: ","))]}")
        await #expect {
            _ = try await Self.fetch(engine: engine, transport: transport)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .apiFailure
                && error.localizedDescription.contains("too many organizations")
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `fallback rejects malformed balances and unsafe organization IDs`(
        engine: ProviderPluginEngineKind) async throws
    {
        for transport in [
            ConsoleTransport(groups: #"{"orgs":[{"api_org_id":"../admin"}]}"#),
            ConsoleTransport(detail: #"{"customerInfo":{"balance":null}}"#),
        ] {
            await #expect {
                _ = try await Self.fetch(engine: engine, transport: transport)
            } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .parseFailure }
        }
        let unrelated = ConsoleTransport(consumerBody: #"{"detail":{"error_code":"other_error"}}"#)
        await #expect {
            _ = try await Self.fetch(engine: engine, transport: unrelated)
        } throws: { ($0 as? ProviderFetchClassifiedError)?.kind == .apiFailure }
        #expect(await unrelated.requests.count == 1)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `engineering free usage is independent of personal and organization credits`(
        engine: ProviderPluginEngineKind) async throws
    {
        let credits = Self.consumerCredits
        let valid = """
        {"allowances":[{"scope":"other","used_cents":1,"limit_cents":2},
        {"scope":"perplexity_for_eng","used_cents":25.25,"limit_cents":200,"reset_date":null}]}
        """
        for body in [
            valid,
            "invalid",
            #"{"allowances":[]}"#,
            #"{"allowances":[{"scope":"perplexity_for_eng","used_cents":1,"limit_cents":0}]}"#,
        ] {
            let transport = ConsoleTransport(consumerBody: credits, allowance: body)
            let usage = try await Self.fetch(engine: engine, transport: transport)
            #expect(usage.primary?.usedPercent == 10)
            let windows = try #require(usage.extraRateWindows)
            #expect(windows.first?.title == "Organization")
            #expect(windows.count == (body == valid ? 2 : 1))
            if body == valid {
                #expect(windows.last?.title == "Perplexity for Engineering")
                #expect(windows.last?.window.usedPercent == 12.625)
                #expect(windows.last?.window.resetDescription == "25/200 credits")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `allowance timeout keeps the paid credit windows`(engine: ProviderPluginEngineKind) async throws {
        let transport = ConsoleTransport(consumerBody: Self.consumerCredits, allowanceError: URLError(.timedOut))
        let usage = try await Self.fetch(engine: engine, transport: transport)
        #expect(usage.primary?.usedPercent == 10)
        #expect(usage.extraRateWindows?.map(\.title) == ["Organization"])
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.last?.url?.path == Self.allowancePath)
    }

    private static func broker(staleConsole: Bool = false) -> ProviderPluginCookieBroker {
        ProviderPluginCookieBroker(
            provider: .perplexity,
            domains: self.domains,
            settings: .init(cookieSource: .auto, manualCookieHeader: nil),
            batches: { domain, batch in
                guard batch == 0 else { return nil }
                if domain == "www.perplexity.ai" { return [(
                    "authjs.session-token=fixture-consumer-session",
                    "Synthetic")] }
                if domain == "console.perplexity.ai" {
                    let fresh = [(header: "authjs.session-token=fixture-console-session", source: "Synthetic")]
                    return staleConsole ? [("authjs.session-token=fixture-stale-console-session", "Synthetic")] +
                        fresh :
                        fresh
                }
                return nil
            }, legacyUnscopedCacheDomain: "www.perplexity.ai")
    }

    private static func fetch(
        engine: ProviderPluginEngineKind,
        transport: ConsoleTransport,
        broker: ProviderPluginCookieBroker = Self.broker(),
        service: String = UUID().uuidString) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime("perplexity", engine: engine, transport: transport)
        return try await Self.fetch(runtime: runtime, broker: broker, service: service)
    }

    private static func fetch(
        runtime: ProviderPluginRuntime,
        broker: ProviderPluginCookieBroker,
        service: String = UUID().uuidString) async throws -> UsageSnapshot
    {
        try await runtime.fetchUsage(
            cookieSource: broker.cookieSource,
            cookieSessionResolver: { domain, cachedOnly in
                try Self.isolated(service) { try broker.nextSession(domain: domain, cachedOnly: cachedOnly) }
            }, cookieSessionInvalidator: { domain, id in
                Self.isolated(service) { broker.rejectCookie(domain: domain, id: id) }
            })
    }

    private static func isolated<T>(_ service: String, operation: () throws -> T) rethrows -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try KeychainCacheStore.withImplicitTestStoreForTesting {
            try KeychainCacheStore.withServiceOverrideForTesting(service) {
                try CookieHeaderCache.withLegacyBaseURLOverrideForTesting(directory, operation: operation)
            }
        }
    }

    private actor ConsoleTransport: ProviderHTTPTransport {
        let groups: String
        let detail: String?
        let consumerBody: String
        let allowance: String?
        let allowanceError: URLError?
        let delay: Duration?
        let staleAtDetail: Bool
        var requests: [URLRequest] = []
        private var inFlight = 0
        var maxInFlight = 0

        init(
            groups: String = PerplexityPluginTests.groups,
            detail: String? = nil,
            consumerBody: String = #"{"detail":{"error_code":"no_ubb_customer"}}"#,
            allowance: String? = nil,
            allowanceError: URLError? = nil,
            delay: Duration? = nil,
            staleAtDetail: Bool = false)
        {
            self.groups = groups
            self.detail = detail
            self.consumerBody = consumerBody
            self.allowance = allowance
            self.allowanceError = allowanceError
            self.delay = delay
            self.staleAtDetail = staleAtDetail
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            self.requests.append(request)
            let status: Int
            let body: String
            if url.path == "/rest/billing/quota/transparent-allowances" {
                #expect(url.host == "www.perplexity.ai")
                if let allowanceError = self.allowanceError { throw allowanceError }
                status = 200
                body = try #require(self.allowance)
            } else if url.host == "www.perplexity.ai" {
                status = self.allowance == nil && self.allowanceError == nil ? 404 : 200
                body = self.consumerBody
            } else if request
                .value(forHTTPHeaderField: "Cookie") == "authjs.session-token=fixture-stale-console-session",
                !self.staleAtDetail || url.path.hasPrefix("/rest/pplx-api/v2/groups/")
            {
                status = 401
                body = "{}"
            } else if url.path == "/rest/pplx-api/v2/groups" {
                status = 200
                body = self.groups
            } else {
                #expect(url.path.hasPrefix("/rest/pplx-api/v2/groups/"))
                self.inFlight += 1
                self.maxInFlight = max(self.maxInFlight, self.inFlight)
                defer { self.inFlight -= 1 }
                if let delay { try await Task.sleep(for: delay) }
                status = 200
                let balance = url.lastPathComponent == "sandbox" ? "0" : "12.3456"
                body = self.detail ?? #"""
                {"customerInfo":{"balance":\#(balance),"pending_balance":99,"spend":{"total_spend":7.25}}}
                """#
            }
            return try (Data(body.utf8), #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
        }
    }
}
