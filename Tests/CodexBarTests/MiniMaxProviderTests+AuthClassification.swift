import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct MiniMaxProviderTests {
    @Test(arguments: [401, 403])
    func `manual cookie and bearer keep coding plan quota when only billing rejects bearer`(statusCode: Int)
        async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                    return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                }
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer manual-bearer")
                return Self.response(url: url, body: "{}", statusCode: statusCode)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=abc\nAuthorization: Bearer manual-bearer",
                    apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            let result = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
            #expect(result.usage.primary != nil)
            #expect(result.usage.providerCost == nil)
        }
    }

    @Test(arguments: [401, 403])
    func `cached session recovers from stale bearer on billing-only rejection`(statusCode: Int) async throws {
        try await self.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=stale-session-bearer",
                sourceLabel: "Safari")
            defer { CookieHeaderCache.clear(provider: .minimax) }

            let requestsLock = NSLock()
            let recordedRequests = LockIsolated<[URLRequest]>([])
            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    requestsLock.withLock {
                        var current = recordedRequests.value
                        current.append(request)
                        recordedRequests.setValue(current)
                    }
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                    }
                    if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-session-bearer" {
                        return Self.response(url: url, body: "{}", statusCode: statusCode)
                    }
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                    return Self.response(
                        url: url,
                        body: """
                        {
                          "base_resp": { "status_code": 0 },
                          "total_cnt": 1,
                          "charge_records": [
                            {
                              "consume_token": 1000,
                              "consume_cash": 1.5,
                              "ymd": "2026-05-17",
                              "method": "chat",
                              "model": "MiniMax-M1"
                            }
                          ]
                        }
                        """,
                        statusCode: 200)
                }

                let settings = ProviderSettingsSnapshot.make(
                    minimax: .init(cookieSource: .auto, manualCookieHeader: "", apiRegion: .global))
                let context = ProviderFetchTestFixture.make(
                    runtime: .app,
                    sourceMode: .web,
                    env: [:],
                    settings: settings,
                    fetcher: UsageFetcher(environment: [:]))

                let result = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                #expect(result.usage.primary != nil)
                let recorded = requestsLock.withLock { recordedRequests.value }
                let billingAuthHeaders = recorded
                    .filter { $0.url?.path.contains("amount") == true }
                    .map { $0.value(forHTTPHeaderField: "Authorization") }
                #expect(billingAuthHeaders == ["Bearer stale-session-bearer", nil])
            }
        }
    }

    @Test(arguments: [401, 403])
    func `cached session publishes coding plan quota when recovery also fails after billing rejection`(
        statusCode: Int) async throws
    {
        try await self.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=bearer-needed-for-quota",
                sourceLabel: "Safari")
            defer { CookieHeaderCache.clear(provider: .minimax) }

            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-needed-for-quota" {
                            return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                        }
                        return Self.response(url: url, body: "{}", statusCode: 401)
                    }
                    return Self.response(url: url, body: "{}", statusCode: statusCode)
                }

                let settings = ProviderSettingsSnapshot.make(
                    minimax: .init(cookieSource: .auto, manualCookieHeader: "", apiRegion: .global))
                let context = ProviderFetchTestFixture.make(
                    runtime: .cli,
                    sourceMode: .web,
                    env: [:],
                    settings: settings,
                    fetcher: UsageFetcher(environment: [:]))

                let result = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                #expect(result.usage.primary != nil)
                #expect(result.usage.providerCost == nil)
            }
        }
    }

    @Test(arguments: [true, false])
    func `cached session keeps accepted coding plan quota when cookie-only recovery hits outage`(
        useServerError: Bool) async throws
    {
        try await self.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=bearer-needed-for-quota",
                sourceLabel: "Safari")
            defer { CookieHeaderCache.clear(provider: .minimax) }

            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-needed-for-quota" {
                            return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                        }
                        if useServerError {
                            return Self.response(url: url, body: "{}", statusCode: 500)
                        }
                        throw URLError(.timedOut)
                    }
                    return Self.response(url: url, body: "{}", statusCode: 401)
                }

                let settings = ProviderSettingsSnapshot.make(
                    minimax: .init(cookieSource: .auto, manualCookieHeader: "", apiRegion: .global))
                let context = ProviderFetchTestFixture.make(
                    runtime: .cli,
                    sourceMode: .web,
                    env: [:],
                    settings: settings,
                    fetcher: UsageFetcher(environment: [:]))

                let strategy = MiniMaxCodingPlanFetchStrategy()
                let firstResult = try await strategy.fetch(context)
                #expect(firstResult.usage.primary != nil)
                #expect(firstResult.usage.providerCost == nil)
                #expect(
                    CookieHeaderCache.load(provider: .minimax)?.cookieHeader
                        == "HERTZ-SESSION=bearer-needed-for-quota")

                let secondResult = try await strategy.fetch(context)
                #expect(secondResult.usage.primary != nil)
                #expect(secondResult.usage.providerCost == nil)
            }
        }
    }

    #if os(macOS)
    @Test(arguments: [401, 403])
    func `browser candidate billing rejection caches validated session and stops browser traversal`(
        statusCode: Int) async throws
    {
        try await self.withIsolatedCookieCache {
            CookieHeaderCache.clear(provider: .minimax)
            defer { CookieHeaderCache.clear(provider: .minimax) }

            let evaluatedLock = NSLock()
            let evaluatedBrowsers = LockIsolated<[String]>([])
            let chromeCookie = try #require(HTTPCookie(properties: [
                .domain: "platform.minimax.io",
                .path: "/",
                .name: "HERTZ-SESSION",
                .value: "chrome-bearer",
            ]))
            let braveCookie = try #require(HTTPCookie(properties: [
                .domain: "platform.minimax.io",
                .path: "/",
                .name: "HERTZ-SESSION",
                .value: "brave-bearer",
            ]))
            let chromeSession = MiniMaxCookieImporter.SessionInfo(cookies: [chromeCookie], sourceLabel: "Chrome")
            let braveSession = MiniMaxCookieImporter.SessionInfo(cookies: [braveCookie], sourceLabel: "Brave")

            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer chrome-bearer" {
                            return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                        }
                        return Self.response(url: url, body: "{}", statusCode: 401)
                    }
                    return Self.response(url: url, body: "{}", statusCode: statusCode)
                }

                let strategy = MiniMaxCodingPlanFetchStrategy { _ in
                    AnySequence {
                        var index = 0
                        return AnyIterator {
                            defer { index += 1 }
                            switch index {
                            case 0:
                                evaluatedLock.withLock {
                                    var list = evaluatedBrowsers.value
                                    list.append("Chrome")
                                    evaluatedBrowsers.setValue(list)
                                }
                                return chromeSession
                            case 1:
                                evaluatedLock.withLock {
                                    var list = evaluatedBrowsers.value
                                    list.append("Brave")
                                    evaluatedBrowsers.setValue(list)
                                }
                                return braveSession
                            default:
                                return nil
                            }
                        }
                    }
                }

                let settings = ProviderSettingsSnapshot.make(
                    minimax: .init(cookieSource: .auto, manualCookieHeader: "", apiRegion: .global))
                let context = ProviderFetchTestFixture.make(
                    runtime: .app,
                    sourceMode: .web,
                    env: [:],
                    settings: settings,
                    fetcher: UsageFetcher(environment: [:]))

                let result = try await strategy.fetch(context)
                #expect(result.usage.primary != nil)
                #expect(result.usage.providerCost == nil)
                let cached = try #require(CookieHeaderCache.load(provider: .minimax))
                #expect(cached.sourceLabel == "Chrome")
                #expect(cached.cookieHeader.contains("HERTZ-SESSION=chrome-bearer"))
                #expect(evaluatedLock.withLock { evaluatedBrowsers.value } == ["Chrome"])
            }
        }
    }
    #endif

    @Test
    func `cached session still propagates cancellation during recovery after billing rejection`() async throws {
        try await self.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=bearer-needed-for-quota",
                sourceLabel: "Safari")
            defer { CookieHeaderCache.clear(provider: .minimax) }

            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-needed-for-quota" {
                            return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                        }
                        throw URLError(.cancelled)
                    }
                    return Self.response(url: url, body: "{}", statusCode: 401)
                }

                let settings = ProviderSettingsSnapshot.make(
                    minimax: .init(cookieSource: .auto, manualCookieHeader: "", apiRegion: .global))
                let context = ProviderFetchTestFixture.make(
                    runtime: .cli,
                    sourceMode: .web,
                    env: [:],
                    settings: settings,
                    fetcher: UsageFetcher(environment: [:]))

                do {
                    _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                    Issue.record("Expected cancellation to propagate")
                } catch let error as URLError where error.code == .cancelled {
                    // Expected cancellation propagation.
                } catch is CancellationError {
                    // Expected cancellation propagation.
                } catch {
                    Issue.record("Expected cancellation error, got \(error)")
                }
            }
        }
    }

    @Test
    func `HTTP 200 permission message mentioning cookie with null data avoids credential alert and preserves fallback`()
        async throws
    {
        let body = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":null}
        """
        #expect(
            MiniMaxUsageParser.classifyBaseResponseError(data: Data(body.utf8))
                == .apiError("Cookie-authenticated accounts cannot access this Coding Plan"))

        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(url: url, body: body, statusCode: 200)
            }

            let webSettings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-no-plan",
                    apiRegion: .global))
            let webContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: webSettings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(webContext)
                Issue.record("Expected HTTP 200 permission message with null data to throw")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure != true)
            }

            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.path.contains("token_plan") {
                    return Self.response(url: url, body: body, statusCode: 200)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let apiSettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let fallbackResult = try await MiniMaxAPIFetchStrategy().fetch(apiContext)
            #expect(fallbackResult.usage.primary != nil)
        }
    }

    @Test
    func `HTTP 403 permission message mentioning cookie stays permission denied outside credential alerts`()
        async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(
                    url: url,
                    body: """
                    {"base_resp":{"status_code":403,\
                    "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"}}
                    """,
                    statusCode: 403)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-no-plan",
                    apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected HTTP 403 permission message mentioning cookie to throw")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("Coding Plan"))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
        }
    }

    @Test
    func `global HTTP 401 followed by China DNS outage avoids credential alert and preserves web fallback`()
        async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimax.io" {
                    return Self.response(url: url, body: "{}", statusCode: 401)
                }
                if url.host == "api.minimaxi.com" {
                    throw URLError(.cannotFindHost)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let apiOnlySettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiOnlySettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let strategy = MiniMaxAPIFetchStrategy()
            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected Global 401 followed by China DNS outage to throw")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure != true)
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            }

            let autoSettings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-web",
                    apiRegion: .global))
            let autoContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .auto,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: autoSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let outcome = await MiniMaxProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
                context: autoContext,
                provider: .minimax)
            let result = try outcome.result.get()
            #expect(result.sourceLabel == "web")
            #expect(result.usage.primary != nil)
        }
    }

    @Test
    func `HTTP 200 plan permission with null data falls through to remains fallback`()
        async throws
    {
        let body = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Unauthorized to access this Coding Plan"},"data":null}
        """
        #expect(
            MiniMaxUsageParser.classifyBaseResponseError(data: Data(body.utf8))
                == .apiError("Unauthorized to access this Coding Plan"))

        do {
            _ = try MiniMaxUsageParser.parseCodingPlanRemains(data: Data(body.utf8))
            Issue.record(
                "Expected decoding failure for HTTP 200 Unauthorized to access this Coding Plan with null data")
        } catch is DecodingError {
            // Expected fallthrough past base_resp pre-check into payload decoding (wrapped as .parseFailed by fetcher).
        } catch {
            Issue.record("Expected DecodingError, got \(error)")
        }

        let requestsLock = NSLock()
        let recordedPaths = LockIsolated<[String]>([])
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedPaths.value
                    current.append(url.path)
                    recordedPaths.setValue(current)
                }
                if url.path == "/console/usage" || url.path == "/v1/token_plan/remains" {
                    return Self.response(url: url, body: body, statusCode: 200)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let webSettings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-no-plan",
                    apiRegion: .global))
            let webContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: webSettings,
                fetcher: UsageFetcher(environment: [:]))

            let webResult = try await MiniMaxCodingPlanFetchStrategy().fetch(webContext)
            #expect(webResult.usage.primary != nil)
            let webPaths = requestsLock.withLock { recordedPaths.value }
            #expect(webPaths.contains { $0.contains("remains") })

            requestsLock.withLock { recordedPaths.setValue([]) }
            let apiSettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let apiResult = try await MiniMaxAPIFetchStrategy().fetch(apiContext)
            #expect(apiResult.usage.primary != nil)
            let apiPaths = requestsLock.withLock { recordedPaths.value }
            #expect(apiPaths.contains("/v1/token_plan/remains"))
            #expect(apiPaths.contains("/v1/api/openplatform/coding_plan/remains"))
        }
    }

    @Test
    func `HTTP 403 Unauthorized to access Coding Plan stays permission denied outside credential alerts`()
        async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(
                    url: url,
                    body: """
                    {"base_resp":{"status_code":403,\
                    "status_msg":"Unauthorized to access this Coding Plan"}}
                    """,
                    statusCode: 403)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-no-plan",
                    apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected HTTP 403 Unauthorized to access this Coding Plan to throw")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("Coding Plan"))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
        }
    }

    @Test
    func `global bare HTTP 403 keeps confirmed China HTTP 401 credential rejection`() async throws {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimaxi.com" {
                    return Self.response(url: url, body: "{}", statusCode: 401)
                }
                return Self.response(url: url, body: "{}", statusCode: 403)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: settings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            do {
                _ = try await MiniMaxAPIFetchStrategy().fetch(context)
                Issue.record("Expected China HTTP 401 rejection to throw")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure == true)
            }
        }
    }

    @Test
    func `HTTP 403 with base_resp 1004 and null data classifies as invalid credentials`() async throws {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(
                    url: url,
                    body: #"{"base_resp":{"status_code":1004},"data":null}"#,
                    statusCode: 403)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=expired",
                    apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected HTTP 403 with base_resp 1004 and null data to throw")
            } catch MiniMaxUsageError.invalidCredentials {
                // Expected confirmed credential rejection.
            } catch {
                Issue.record("Expected MiniMaxUsageError.invalidCredentials, got \(error)")
            }
        }
    }

    @Test
    func `terminal web quota bare HTTP 403 classifies as permission denied outside credential alerts`() async throws {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(url: url, body: "{}", statusCode: 403)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-no-plan",
                    apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected terminal web quota bare 403 to throw")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("Coding Plan"))
                #expect(!error.message.lowercased().contains("credentials are invalid or expired"))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
        }
    }

    @Test
    func `terminal API quota bare HTTP 403 classifies as permission denied while preserving fallback`() async throws {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(url: url, body: "{}", statusCode: 403)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: settings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let strategy = MiniMaxAPIFetchStrategy()
            do {
                _ = try await strategy.fetch(context)
                Issue.record("Expected terminal API quota bare 403 to throw")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("Coding Plan"))
                #expect(!error.message.lowercased().contains("credentials are invalid or expired"))
                #expect(strategy.shouldFallback(on: error, context: context))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
        }
    }

    @Test
    func `terminal web session rejection classifies as auth failure`() async throws {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(url: url, body: "{}", statusCode: 401)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=expired",
                    apiRegion: .global))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected terminal web session 401 to throw")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure == true)
            }
        }
    }

    func withIsolatedCookieCache<T>(_ operation: (URL) async throws -> T) async rethrows -> T {
        try await KeychainCacheStore.withServiceOverrideForTesting(
            "minimax-auth-classification-tests-\(UUID().uuidString)",
            operation: {
                let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: base) }
                return try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(base) {
                    try await KeychainCacheStore.withImplicitTestStoreForTesting {
                        try await operation(base)
                    }
                }
            })
    }

    func withIsolatedCookieCache<T>(_ operation: () async throws -> T) async rethrows -> T {
        try await self.withIsolatedCookieCache { _ in
            try await operation()
        }
    }

    func withStubProtocol(_ body: () async throws -> Void) async throws {
        let registered = URLProtocol.registerClass(MiniMaxStrategyStubURLProtocol.self)
        defer {
            if registered {
                URLProtocol.unregisterClass(MiniMaxStrategyStubURLProtocol.self)
            }
            MiniMaxStrategyStubURLProtocol.handler = nil
        }
        try await body()
    }

    static func response(url: URL, body: String, statusCode: Int) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!
        return (response, Data(body.utf8))
    }

    private static let codingPlanJSON = """
    {
      "base_resp": { "status_code": 0 },
      "current_subscribe_title": "Pro",
      "model_remains": [
        {
          "current_interval_total_count": 100,
          "current_interval_usage_count": 98,
          "start_time": 1700000000000,
          "end_time": 1700018000000,
          "remains_time": 240000
        }
      ]
    }
    """
}

extension MiniMaxProviderTests {
    #if os(macOS)
    @Test
    func `v0.88.3 cached session survives billing outage across consecutive refreshes`()
        async throws
    {
        try await self.withIsolatedCookieCache { legacyBase in
            try FileManager.default.createDirectory(at: legacyBase, withIntermediateDirectories: true)
            let legacyJSON = """
            {"cookieHeader":"HERTZ-SESSION=v0883-bearer","storedAt":"2026-12-01T00:00:00Z","sourceLabel":"Safari"}
            """
            let legacyFile = legacyBase.appendingPathComponent("minimax-cookie.json")
            try Data(legacyJSON.utf8).write(to: legacyFile)

            let browserImportLock = NSLock()
            let browserImportCount = LockIsolated<Int>(0)
            let requestsLock = NSLock()
            let recordedRequests = LockIsolated<[URLRequest]>([])
            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    requestsLock.withLock {
                        var current = recordedRequests.value
                        current.append(request)
                        recordedRequests.setValue(current)
                    }
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer v0883-bearer" {
                            return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
                        }
                        return Self.response(url: url, body: "{}", statusCode: 500)
                    }
                    return Self.response(url: url, body: "{}", statusCode: 403)
                }

                let strategy = MiniMaxCodingPlanFetchStrategy { _ in
                    browserImportLock.withLock {
                        browserImportCount.setValue(browserImportCount.value + 1)
                    }
                    return AnySequence([])
                }

                let settings = ProviderSettingsSnapshot.make(
                    minimax: .init(cookieSource: .auto, manualCookieHeader: "", apiRegion: .global))
                let context = ProviderFetchTestFixture.make(
                    runtime: .app,
                    sourceMode: .auto,
                    env: [:],
                    settings: settings,
                    fetcher: UsageFetcher(environment: [:]))

                let firstResult = try await strategy.fetch(context)
                #expect(firstResult.usage.primary != nil)
                #expect(firstResult.usage.providerCost == nil)
                let migrated = try #require(CookieHeaderCache.load(provider: .minimax))
                #expect(migrated.cookieHeader == "HERTZ-SESSION=v0883-bearer")
                #expect(migrated.sourceLabel == "Safari")

                let firstRequests = requestsLock.withLock {
                    let snapshot = recordedRequests.value
                    recordedRequests.setValue([])
                    return snapshot
                }
                Self.expectBillingOutageSequence(firstRequests)

                let secondResult = try await strategy.fetch(context)
                #expect(secondResult.usage.primary != nil)
                #expect(secondResult.usage.providerCost == nil)
                #expect(browserImportLock.withLock { browserImportCount.value } == 0)

                let secondRequests = requestsLock.withLock { recordedRequests.value }
                Self.expectBillingOutageSequence(secondRequests)
            }
        }
    }

    private static func expectBillingOutageSequence(_ requests: [URLRequest]) {
        let billingAuthHeaders = requests
            .filter { $0.url?.path.contains("amount") == true }
            .map { $0.value(forHTTPHeaderField: "Authorization") }
        let quotaAuthHeaders = requests
            .filter {
                let path = $0.url?.path ?? ""
                return path.contains("coding-plan") || path.contains("coding_plan")
            }
            .map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(billingAuthHeaders == ["Bearer v0883-bearer"])
        #expect(quotaAuthHeaders.contains("Bearer v0883-bearer"))
        #expect(quotaAuthHeaders.contains(nil))
    }
    #endif

    @Test
    func `HTTP 200 decodable plan permission envelope falls back to legacy endpoint without alert`()
        async throws
    {
        let body = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
        """
        #expect(
            MiniMaxUsageParser.classifyBaseResponseError(data: Data(body.utf8))
                == .apiError("Cookie-authenticated accounts cannot access this Coding Plan"))

        // Confirm this envelope is decodable (throws .apiError from base_resp check, not DecodingError).
        do {
            _ = try MiniMaxUsageParser.parseCodingPlanRemains(data: Data(body.utf8))
            Issue.record("Expected decodable HTTP 200 plan permission envelope to throw .apiError")
        } catch let error as MiniMaxUsageError {
            #expect(error == .apiError("Cookie-authenticated accounts cannot access this Coding Plan"))
        } catch {
            Issue.record("Expected MiniMaxUsageError.apiError, got \(error)")
        }

        let requestsLock = NSLock()
        let recordedPaths = LockIsolated<[String]>([])
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedPaths.value
                    current.append(url.path)
                    recordedPaths.setValue(current)
                }
                if url.path == "/v1/token_plan/remains" {
                    return Self.response(url: url, body: body, statusCode: 200)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let apiSettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let fallbackResult = try await MiniMaxAPIFetchStrategy().fetch(apiContext)
            #expect(fallbackResult.usage.primary != nil)
            let paths = requestsLock.withLock { recordedPaths.value }
            #expect(paths == [
                "/v1/token_plan/remains",
                "/v1/api/openplatform/coding_plan/remains",
            ])
        }
    }

    @Test
    func `global HTTP 401 then China token-plan 401 and legacy DNS outage avoids alert and preserves web fallback`()
        async throws
    {
        let requestsLock = NSLock()
        let recordedEndpoints = LockIsolated<[String]>([])
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.host == "api.minimax.io" {
                    return Self.response(url: url, body: "{}", statusCode: 401)
                }
                if url.host == "api.minimaxi.com" {
                    if url.path == "/v1/token_plan/remains" {
                        return Self.response(url: url, body: "{}", statusCode: 401)
                    }
                    if url.path == "/v1/api/openplatform/coding_plan/remains" {
                        throw URLError(.cannotFindHost)
                    }
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let apiOnlySettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiOnlySettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let strategy = MiniMaxAPIFetchStrategy()
            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected China legacy DNS outage to throw network failure")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .networkFailure)
                #expect(!error.isAuthenticationFailure)
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.networkFailure, got \(error)")
            }

            let apiEndpoints = requestsLock.withLock { recordedEndpoints.value }
            #expect(apiEndpoints == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
                "api.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            ])

            requestsLock.withLock { recordedEndpoints.setValue([]) }
            let autoSettings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-web",
                    apiRegion: .global))
            let autoContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .auto,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: autoSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let outcome = await MiniMaxProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
                context: autoContext,
                provider: .minimax)
            let result = try outcome.result.get()
            #expect(result.sourceLabel == "web")
            #expect(result.usage.primary != nil)
        }
    }

    @Test
    func `china web quota falls back after null-data 1004 rejection on current endpoint and page`()
        async throws
    {
        let nullData1004 = #"{"base_resp":{"status_code":1004},"data":null}"#
        let requestsLock = NSLock()
        let recordedEndpoints = LockIsolated<[String]>([])

        try await self.withStubProtocol {
            // 1. Primary China remains endpoint returns null-data 1004; legacy endpoint succeeds.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.path == "/console/usage" {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "text/html"])!
                    return (response, Data("<html></html>".utf8))
                }
                if url.path == "/backend/account/token_plan/remains_percent" {
                    return Self.response(url: url, body: nullData1004, statusCode: 200)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-legacy",
                    apiRegion: .chinaMainland))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            let legacyFallback = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
            #expect(legacyFallback.usage.primary != nil)
            let legacyEndpoints = requestsLock.withLock { recordedEndpoints.value }
                .filter { !$0.contains("/account/amount") }
            #expect(legacyEndpoints == [
                "platform.minimax.cn/console/usage",
                "www.minimax.cn/backend/account/token_plan/remains_percent",
                "platform.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            ])

            // 2. Page-to-remains transition when /console/usage returns null-data 1004 JSON.
            requestsLock.withLock { recordedEndpoints.setValue([]) }
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.path == "/console/usage" {
                    return Self.response(url: url, body: nullData1004, statusCode: 200)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let pageTransition = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
            #expect(pageTransition.usage.primary != nil)
            let pageEndpoints = requestsLock.withLock { recordedEndpoints.value }
                .filter { !$0.contains("/account/amount") }
            #expect(pageEndpoints == [
                "platform.minimax.cn/console/usage",
                "www.minimax.cn/backend/account/token_plan/remains_percent",
            ])

            // 3. All configured web endpoints returning null-data 1004 still classify as invalidCredentials.
            requestsLock.withLock { recordedEndpoints.setValue([]) }
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                return Self.response(url: url, body: nullData1004, statusCode: 200)
            }

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected invalidCredentials when all web endpoints return null-data 1004")
            } catch MiniMaxUsageError.invalidCredentials {
                // Expected terminal credential rejection after exhausting all web endpoints.
            } catch {
                Issue.record("Expected MiniMaxUsageError.invalidCredentials, got \(error)")
            }
            let exhaustedEndpoints = requestsLock.withLock { recordedEndpoints.value }
            #expect(exhaustedEndpoints.count == 4)

            // 4. Null-data 1004 followed by legacy HTTP 503 outage does not classify as invalidCredentials.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.path == "/console/usage" || url.path == "/backend/account/token_plan/remains_percent" {
                    return Self.response(url: url, body: nullData1004, statusCode: 200)
                }
                return Self.response(url: url, body: "{}", statusCode: 503)
            }

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected HTTP 503 outage error")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure != true)
                #expect(error.localizedDescription.contains("HTTP 503"))
            }
        }
    }

    @Test(arguments: [503, 429])
    func `global HTTP 401 then China token-plan 401 and legacy HTTP outage avoids alert`(statusCode: Int)
        async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimax.io" {
                    return Self.response(url: url, body: "{}", statusCode: 401)
                }
                if url.host == "api.minimaxi.com",
                   url.path == "/v1/api/openplatform/coding_plan/remains"
                {
                    return Self.response(url: url, body: "{}", statusCode: statusCode)
                }
                return Self.response(url: url, body: "{}", statusCode: 401)
            }

            let apiOnlySettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiOnlySettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let strategy = MiniMaxAPIFetchStrategy()
            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected China legacy HTTP \(statusCode) outage to throw apiFailure")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .apiFailure)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("HTTP \(statusCode)"))
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.apiFailure, got \(error)")
            }
        }
    }

    @Test
    func `global HTTP 401 then China token-plan 401 preserves legacy 401 and cancellation`() async throws {
        try await self.withStubProtocol {
            let apiOnlySettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiOnlySettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            // Confirmed China legacy HTTP 401 still classifies as invalidCredentials.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                return Self.response(url: url, body: "{}", statusCode: 401)
            }
            do {
                _ = try await MiniMaxAPIFetchStrategy().fetch(apiContext)
                Issue.record("Expected confirmed China legacy 401 to throw invalidCredentials")
            } catch MiniMaxUsageError.invalidCredentials {
                // Expected confirmed credential rejection.
            } catch {
                Issue.record("Expected MiniMaxUsageError.invalidCredentials, got \(error)")
            }

            // China legacy URLError.cancelled still propagates through URLSession.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimaxi.com",
                   url.path == "/v1/api/openplatform/coding_plan/remains"
                {
                    throw URLError(.cancelled)
                }
                return Self.response(url: url, body: "{}", statusCode: 401)
            }
            do {
                _ = try await MiniMaxAPIFetchStrategy().fetch(apiContext)
                Issue.record("Expected China legacy cancellation to propagate")
            } catch let error as URLError where error.code == .cancelled {
                // Expected URLSession cancellation propagation.
            } catch {
                Issue.record("Expected URLError.cancelled, got \(error)")
            }
        }

        // Direct CancellationError from transport also propagates when classifyPermissionDenial is true.
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            if url.host == "api.minimaxi.com",
               url.path == "/v1/api/openplatform/coding_plan/remains"
            {
                throw CancellationError()
            }
            let (response, data) = Self.response(url: url, body: "{}", statusCode: 401)
            return (data, response)
        }
        await #expect(throws: CancellationError.self) {
            try await MiniMaxUsageFetcher.fetchUsage(
                apiToken: "sk-cp-fixture",
                region: .global,
                classifyPermissionDenial: true,
                session: transport)
        }
    }

    @Test
    func `coding plan HTML quota is kept when remains enrichment returns null-data 1004 and 404`() async throws {
        let htmlWithQuota = """
        <script id="__NEXT_DATA__">{"modelRemains":[{"current_interval_total_count":100,\
        "current_interval_usage_count":25}],"currentSubscribeTitle":"Max"}</script>
        """
        let nullData1004 = #"{"base_resp":{"status_code":1004},"data":null}"#

        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.path.contains("/coding-plan") || url.path == "/console/usage" {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "text/html"])!
                    return (response, Data(htmlWithQuota.utf8))
                }
                if url.path == "/backend/account/token_plan/remains_percent" {
                    return Self.response(url: url, body: nullData1004, statusCode: 200)
                }
                if url.path.contains("remains") {
                    return Self.response(url: url, body: "{}", statusCode: 404)
                }
                return Self.response(
                    url: url,
                    body: #"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#,
                    statusCode: 200)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-html",
                    apiRegion: .chinaMainland))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            let result = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
            #expect(result.usage.primary?.usedPercent == 75)
        }
    }

    @Test(arguments: [true, false])
    func `china auto mode falls back to web after API token-plan 401 and legacy outage`(
        useServerError: Bool) async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimaxi.com" {
                    if url.path == "/v1/token_plan/remains" {
                        return Self.response(url: url, body: "{}", statusCode: 401)
                    }
                    if useServerError {
                        return Self.response(url: url, body: "{}", statusCode: 503)
                    }
                    throw URLError(.cannotFindHost)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let apiOnlySettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .chinaMainland))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiOnlySettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let strategy = MiniMaxAPIFetchStrategy()
            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected China legacy outage to throw")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure != true)
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            }

            let autoSettings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-web",
                    apiRegion: .chinaMainland))
            let autoContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .auto,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: autoSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let outcome = await MiniMaxProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
                context: autoContext,
                provider: .minimax)
            let result = try outcome.result.get()
            #expect(result.sourceLabel == "web")
            #expect(result.usage.primary != nil)
        }
    }

    @Test(arguments: [true, false])
    func `global legacy outage survives China 401 retry while still allowing China recovery`(
        useServerError: Bool) async throws
    {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimax.io",
                   url.path == "/v1/api/openplatform/coding_plan/remains"
                {
                    if useServerError {
                        return Self.response(url: url, body: "{}", statusCode: 503)
                    }
                    throw URLError(.cannotFindHost)
                }
                return Self.response(url: url, body: "{}", statusCode: 401)
            }

            let apiOnlySettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiOnlySettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            let strategy = MiniMaxAPIFetchStrategy()
            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected unresolved Global legacy outage to throw")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure != true)
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            }

            // If China succeeds after a Global legacy outage, China quota is still returned.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.host == "api.minimax.io" {
                    if url.path == "/v1/token_plan/remains" {
                        return Self.response(url: url, body: "{}", statusCode: 401)
                    }
                    if useServerError {
                        return Self.response(url: url, body: "{}", statusCode: 503)
                    }
                    throw URLError(.cannotFindHost)
                }
                return Self.response(url: url, body: Self.codingPlanJSON, statusCode: 200)
            }

            let recovered = try await strategy.fetch(apiContext)
            #expect(recovered.usage.primary != nil)
        }
    }

    @Test
    func `china web remains keeps earlier timeout outage when legacy endpoint returns 401`() async throws {
        try await self.withStubProtocol {
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                if url.path == "/console/usage" {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: ["Content-Type": "text/html"])!
                    return (response, Data("<html></html>".utf8))
                }
                if url.path == "/backend/account/token_plan/remains_percent" {
                    throw URLError(.timedOut)
                }
                return Self.response(url: url, body: "{}", statusCode: 401)
            }

            let settings = ProviderSettingsSnapshot.make(
                minimax: .init(
                    cookieSource: .manual,
                    manualCookieHeader: "Cookie: HERTZ-SESSION=valid-session",
                    apiRegion: .chinaMainland))
            let context = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .web,
                env: [:],
                settings: settings,
                fetcher: UsageFetcher(environment: [:]))

            do {
                _ = try await MiniMaxCodingPlanFetchStrategy().fetch(context)
                Issue.record("Expected timeout outage to throw instead of invalidCredentials")
            } catch {
                #expect((error as? any ProviderAuthenticationFailure)?.isAuthenticationFailure != true)
                let nsError = error as NSError
                #expect(nsError.domain == NSURLErrorDomain)
                #expect(nsError.code == NSURLErrorTimedOut)
            }
        }
    }
}

final class MiniMaxStrategyStubURLProtocol: URLProtocol {
    private static let _handlerBox = LockIsolated<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)
    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { Self._handlerBox.value }
        set { Self._handlerBox.setValue(newValue) }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return [
            "platform.minimax.io",
            "www.minimax.io",
            "api.minimax.io",
            "api.minimaxi.com",
            "platform.minimaxi.com",
            "www.minimaxi.com",
            "www.minimax.cn",
            "platform.minimax.cn",
        ].contains(host)
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(self.request)
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        } catch {
            self.client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
