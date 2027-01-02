import Foundation
import Testing
@testable import CodexBarCore

extension MiniMaxProviderTests {
    private static let planPermissionQuotaJSON = """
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

    @Test
    func `global decodable plan denial retries China after Global legacy 404 and preserves permission error`()
        async throws
    {
        let planDenialBody = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
        """
        let requestsLock = NSLock()
        let recordedEndpoints = LockIsolated<[String]>([])
        try await self.withStubProtocol {
            let apiSettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            // 1. Recovery: Global 200 code 403 plan denial -> Global legacy 404 -> China 200 quota.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.host == "api.minimax.io" {
                    if url.path == "/v1/token_plan/remains" {
                        return Self.response(url: url, body: planDenialBody, statusCode: 200)
                    }
                    return Self.response(url: url, body: "{}", statusCode: 404)
                }
                return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
            }

            let strategy = MiniMaxAPIFetchStrategy()
            let recovered = try await strategy.fetch(apiContext)
            #expect(recovered.usage.primary != nil)
            #expect(requestsLock.withLock { recordedEndpoints.value } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
            ])

            // 2. Exhaustion: Global plan denial + legacy 404 + China plan denial + China legacy 404.
            requestsLock.withLock { recordedEndpoints.setValue([]) }
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.path == "/v1/token_plan/remains" {
                    return Self.response(url: url, body: planDenialBody, statusCode: 200)
                }
                return Self.response(url: url, body: "{}", statusCode: 404)
            }

            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected non-auth permission denial after exhausting Global and China")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
            #expect(requestsLock.withLock { recordedEndpoints.value } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
                "api.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            ])
        }
    }

    @Test
    func `cached session recovers via cookie-only retry after HTTP 200 decodable plan permission envelope`()
        async throws
    {
        let planDenialBody = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
        """
        try await self.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=stale-bearer",
                sourceLabel: "Safari")
            defer { CookieHeaderCache.clear(provider: .minimax) }

            let requestsLock = NSLock()
            let authHeaders = LockIsolated<[String?]>([])
            try await self.withStubProtocol {
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    let auth = request.value(forHTTPHeaderField: "Authorization")
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        requestsLock.withLock {
                            var current = authHeaders.value
                            current.append(auth)
                            authHeaders.setValue(current)
                        }
                        if auth == "Bearer stale-bearer" {
                            return Self.response(url: url, body: planDenialBody, statusCode: 200)
                        }
                        return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
                    }
                    return Self.response(
                        url: url,
                        body: #"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#,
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
                #expect(requestsLock.withLock { authHeaders.value } == ["Bearer stale-bearer", nil, nil])
            }
        }
    }

    #if os(macOS)
    @Test
    func `cached session advances to next browser candidate and exhausts non-auth on plan permission envelope`()
        async throws
    {
        let planDenialBody = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
        """
        let braveCookie = try #require(HTTPCookie(properties: [
            .domain: "platform.minimax.io",
            .path: "/",
            .name: "HERTZ-SESSION",
            .value: "brave-working",
        ]))
        let braveSession = MiniMaxCookieImporter.SessionInfo(cookies: [braveCookie], sourceLabel: "Brave")

        try await self.withIsolatedCookieCache {
            defer { CookieHeaderCache.clear(provider: .minimax) }

            let evaluatedLock = NSLock()
            let evaluatedBrowsers = LockIsolated<[String]>([])
            let makeStrategy: () -> MiniMaxCodingPlanFetchStrategy = {
                MiniMaxCodingPlanFetchStrategy { _ in
                    AnySequence<MiniMaxCookieImporter.SessionInfo> {
                        var index = 0
                        return AnyIterator<MiniMaxCookieImporter.SessionInfo> {
                            defer { index += 1 }
                            guard index == 0 else { return nil }
                            evaluatedLock.withLock {
                                var current = evaluatedBrowsers.value
                                current.append("Brave")
                                evaluatedBrowsers.setValue(current)
                            }
                            return braveSession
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

            try await self.withStubProtocol {
                // 1. Cached session fails both bearer and cookie-only with plan denial; Brave candidate succeeds.
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=cached-denied",
                    sourceLabel: "Safari")
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                        if cookie.contains("brave-working") {
                            return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
                        }
                        return Self.response(url: url, body: planDenialBody, statusCode: 200)
                    }
                    return Self.response(
                        url: url,
                        body: #"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#,
                        statusCode: 200)
                }

                let recovered = try await makeStrategy().fetch(context)
                #expect(recovered.usage.primary != nil)
                #expect(evaluatedLock.withLock { evaluatedBrowsers.value } == ["Brave"])
                let cached = try #require(CookieHeaderCache.load(provider: .minimax))
                #expect(cached.sourceLabel == "Brave")

                // 2. All cached and browser candidates return plan denial -> non-auth permissionDenied.
                evaluatedLock.withLock { evaluatedBrowsers.setValue([]) }
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=cached-denied",
                    sourceLabel: "Safari")
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    return Self.response(url: url, body: planDenialBody, statusCode: 200)
                }

                do {
                    _ = try await makeStrategy().fetch(context)
                    Issue.record("Expected non-auth permissionDenied after exhausting all browser candidates")
                } catch let error as ProviderFetchClassifiedError {
                    #expect(error.kind == .permissionDenied)
                    #expect(!error.isAuthenticationFailure)
                } catch {
                    Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
                }
                #expect(evaluatedLock.withLock { evaluatedBrowsers.value } == ["Brave"])
            }
        }
    }
    #endif

    @Test
    func `coding plan HTML quota is kept when optional remains enrichment returns plan permission envelope`()
        async throws
    {
        let htmlWithQuota = """
        <script id="__NEXT_DATA__">{"modelRemains":[{"current_interval_total_count":100,\
        "current_interval_usage_count":25}],"currentSubscribeTitle":"Max"}</script>
        """
        let planDenialBody = """
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
        """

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
                if url.path.contains("remains") {
                    return Self.response(url: url, body: planDenialBody, statusCode: 200)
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

    @Test
    func `global non-403 cookie plan envelope retries China after Global legacy 404 without auth alert`()
        async throws
    {
        let cookieEnvelopeBody = """
        {"base_resp":{"status_code":2049,"status_msg":"cookie is required"},"data":{}}
        """
        let requestsLock = NSLock()
        let recordedEndpoints = LockIsolated<[String]>([])
        try await self.withStubProtocol {
            let apiSettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            // 1. Recovery: Global 2049 cookie envelope -> Global legacy 404 -> China 200 quota.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.host == "api.minimax.io" {
                    if url.path == "/v1/token_plan/remains" {
                        return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                    }
                    return Self.response(url: url, body: "{}", statusCode: 404)
                }
                return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
            }

            let strategy = MiniMaxAPIFetchStrategy()
            let recovered = try await strategy.fetch(apiContext)
            #expect(recovered.usage.primary != nil)
            #expect(requestsLock.withLock { recordedEndpoints.value } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
            ])

            // 2. Exhaustion: Global 2049 + legacy 404 + China 2049 + China legacy 404 -> non-auth permissionDenied.
            requestsLock.withLock { recordedEndpoints.setValue([]) }
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.path == "/v1/token_plan/remains" {
                    return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                }
                return Self.response(url: url, body: "{}", statusCode: 404)
            }

            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected non-auth permissionDenied after exhausting Global and China")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("cookie is required"))
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
            #expect(requestsLock.withLock { recordedEndpoints.value } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
                "api.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            ])
        }
    }

    @Test
    func `global legacy non-403 cookie plan envelope after token-plan 404 retries China and preserves non-auth`()
        async throws
    {
        let cookieEnvelopeBody = """
        {"base_resp":{"status_code":2049,"status_msg":"cookie is required"},"data":{}}
        """
        let requestsLock = NSLock()
        let recordedEndpoints = LockIsolated<[String]>([])
        try await self.withStubProtocol {
            let apiSettings = ProviderSettingsSnapshot.make(
                minimax: .init(cookieSource: .off, manualCookieHeader: "", apiRegion: .global))
            let apiContext = ProviderFetchTestFixture.make(
                runtime: .app,
                sourceMode: .api,
                env: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"],
                settings: apiSettings,
                fetcher: UsageFetcher(environment: ["MINIMAX_CODING_API_KEY": "sk-cp-fixture"]))

            // 1. Recovery: Global token-plan 404 -> Global legacy 2049 cookie envelope -> China 200 quota.
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.host == "api.minimax.io" {
                    if url.path == "/v1/token_plan/remains" {
                        return Self.response(url: url, body: "{}", statusCode: 404)
                    }
                    return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                }
                return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
            }

            let strategy = MiniMaxAPIFetchStrategy()
            let recovered = try await strategy.fetch(apiContext)
            #expect(recovered.usage.primary != nil)
            #expect(requestsLock.withLock { recordedEndpoints.value } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
            ])

            // 2. Exhaustion: Global 404 + legacy 2049 + China 404 + China legacy 404 -> non-auth permissionDenied.
            requestsLock.withLock { recordedEndpoints.setValue([]) }
            MiniMaxStrategyStubURLProtocol.handler = { request in
                let url = try #require(request.url)
                requestsLock.withLock {
                    var current = recordedEndpoints.value
                    current.append("\(url.host ?? "")\(url.path)")
                    recordedEndpoints.setValue(current)
                }
                if url.host == "api.minimax.io", url.path == "/v1/api/openplatform/coding_plan/remains" {
                    return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                }
                return Self.response(url: url, body: "{}", statusCode: 404)
            }

            do {
                _ = try await strategy.fetch(apiContext)
                Issue.record("Expected non-auth permissionDenied after exhausting Global and China")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .permissionDenied)
                #expect(!error.isAuthenticationFailure)
                #expect(error.message.contains("cookie is required"))
                #expect(strategy.shouldFallback(on: error, context: apiContext))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
            }
            #expect(requestsLock.withLock { recordedEndpoints.value } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
                "api.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            ])

            // 3. Direct public API caller still receives underlying MiniMaxUsageError.apiError unchanged.
            do {
                _ = try await MiniMaxUsageFetcher.fetchUsage(apiToken: "sk-cp-fixture", region: .global)
                Issue.record("Expected direct public caller to throw MiniMaxUsageError.apiError")
            } catch let error as MiniMaxUsageError {
                #expect(error == .apiError("cookie is required"))
            } catch {
                Issue.record("Expected MiniMaxUsageError.apiError, got \(error)")
            }
        }
    }

    #if os(macOS)
    @Test
    func `cached session recovers via cookie-only retry and browser fallback on non-403 cookie plan envelope`()
        async throws
    {
        let cookieEnvelopeBody = """
        {"base_resp":{"status_code":2049,"status_msg":"cookie is required"},"data":{}}
        """
        let braveCookie = try #require(HTTPCookie(properties: [
            .domain: "platform.minimax.io",
            .path: "/",
            .name: "HERTZ-SESSION",
            .value: "brave-working",
        ]))
        let braveSession = MiniMaxCookieImporter.SessionInfo(cookies: [braveCookie], sourceLabel: "Brave")

        try await self.withIsolatedCookieCache {
            defer { CookieHeaderCache.clear(provider: .minimax) }

            let evaluatedLock = NSLock()
            let evaluatedBrowsers = LockIsolated<[String]>([])
            let makeStrategy: () -> MiniMaxCodingPlanFetchStrategy = {
                MiniMaxCodingPlanFetchStrategy { _ in
                    AnySequence<MiniMaxCookieImporter.SessionInfo> {
                        var index = 0
                        return AnyIterator<MiniMaxCookieImporter.SessionInfo> {
                            defer { index += 1 }
                            guard index == 0 else { return nil }
                            evaluatedLock.withLock {
                                var current = evaluatedBrowsers.value
                                current.append("Brave")
                                evaluatedBrowsers.setValue(current)
                            }
                            return braveSession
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

            try await self.withStubProtocol {
                // 1. Cached bearer gets 2049 cookie envelope; cookie-only retry succeeds.
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=stale-bearer",
                    sourceLabel: "Safari")
                let authLock = NSLock()
                let authHeaders = LockIsolated<[String?]>([])
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    let auth = request.value(forHTTPHeaderField: "Authorization")
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        authLock.withLock {
                            var current = authHeaders.value
                            current.append(auth)
                            authHeaders.setValue(current)
                        }
                        if auth == "Bearer stale-bearer" {
                            return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                        }
                        return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
                    }
                    return Self.response(
                        url: url,
                        body: #"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#,
                        statusCode: 200)
                }

                let cookieRetry = try await makeStrategy().fetch(context)
                #expect(cookieRetry.usage.primary != nil)
                #expect(authLock.withLock { authHeaders.value } == ["Bearer stale-bearer", nil, nil])
                #expect(evaluatedLock.withLock { evaluatedBrowsers.value }.isEmpty)

                // 2. Cached session fails bearer & cookie-only with 2049; Brave browser candidate succeeds.
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=cached-cookie-required",
                    sourceLabel: "Safari")
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    if url.path.contains("coding-plan") || url.path.contains("coding_plan") {
                        let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                        if cookie.contains("brave-working") {
                            return Self.response(url: url, body: Self.planPermissionQuotaJSON, statusCode: 200)
                        }
                        return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                    }
                    return Self.response(
                        url: url,
                        body: #"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#,
                        statusCode: 200)
                }

                let browserRecovered = try await makeStrategy().fetch(context)
                #expect(browserRecovered.usage.primary != nil)
                #expect(evaluatedLock.withLock { evaluatedBrowsers.value } == ["Brave"])

                // 3. All candidates return 2049 cookie envelope -> non-auth permissionDenied.
                evaluatedLock.withLock { evaluatedBrowsers.setValue([]) }
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=cached-cookie-required",
                    sourceLabel: "Safari")
                MiniMaxStrategyStubURLProtocol.handler = { request in
                    let url = try #require(request.url)
                    return Self.response(url: url, body: cookieEnvelopeBody, statusCode: 200)
                }

                do {
                    _ = try await makeStrategy().fetch(context)
                    Issue.record("Expected non-auth permissionDenied after exhausting all browser candidates")
                } catch let error as ProviderFetchClassifiedError {
                    #expect(error.kind == .permissionDenied)
                    #expect(!error.isAuthenticationFailure)
                    #expect(error.message.contains("cookie is required"))
                } catch {
                    Issue.record("Expected ProviderFetchClassifiedError.permissionDenied, got \(error)")
                }
                #expect(evaluatedLock.withLock { evaluatedBrowsers.value } == ["Brave"])

                // 4. Direct public web caller still receives underlying MiniMaxUsageError.apiError unchanged.
                do {
                    _ = try await MiniMaxUsageFetcher.fetchUsage(
                        cookieHeader: "HERTZ-SESSION=direct",
                        region: .global,
                        includeBillingHistory: false)
                    Issue.record("Expected direct public web caller to throw MiniMaxUsageError.apiError")
                } catch let error as MiniMaxUsageError {
                    #expect(error == .apiError("cookie is required"))
                } catch {
                    Issue.record("Expected MiniMaxUsageError.apiError, got \(error)")
                }
            }
        }
    }
    #endif

    @Test(arguments: [401, 403])
    func `coding plan HTML quota is kept when optional remains enrichment returns HTTP auth status`(
        statusCode: Int) async throws
    {
        let htmlWithQuota = """
        <script id="__NEXT_DATA__">{"modelRemains":[{"current_interval_total_count":100,\
        "current_interval_usage_count":25}],"currentSubscribeTitle":"Max"}</script>
        """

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
                if url.path.contains("remains") {
                    return Self.response(url: url, body: "{}", statusCode: statusCode)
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
}
