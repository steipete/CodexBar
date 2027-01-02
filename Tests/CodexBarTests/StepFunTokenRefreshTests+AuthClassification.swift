import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension StepFunTokenRefreshTests {
    @Test
    func `public StepFunUsageError preserves exhaustive 8-case switch`() {
        let cases: [StepFunUsageError] = [
            .missingCredentials,
            .missingToken,
            .networkError("offline"),
            .apiError("HTTP 500"),
            .parseFailed("bad json"),
            .loginFailed("HTTP 401"),
            .tokenRefreshFailed("HTTP 500"),
            .deviceRegistrationFailed("HTTP 500"),
        ]
        let labels = cases.map { error -> String in
            switch error {
            case .missingCredentials: "missingCredentials"
            case .missingToken: "missingToken"
            case .networkError: "networkError"
            case .apiError: "apiError"
            case .parseFailed: "parseFailed"
            case .loginFailed: "loginFailed"
            case .tokenRefreshFailed: "tokenRefreshFailed"
            case .deviceRegistrationFailed: "deviceRegistrationFailed"
            }
        }
        #expect(labels.count == 8)
    }

    @Test
    func `password sign in classifies HTTP 401 as auth failure while server and ingress errors stay non auth`()
        async throws
    {
        let cases = [
            (statusCode: 401, includeIngress: true, expectAuthFailure: true),
            (statusCode: 500, includeIngress: true, expectAuthFailure: false),
            (statusCode: 200, includeIngress: false, expectAuthFailure: false),
        ]
        for (statusCode, includeIngress, expectAuthFailure) in cases {
            try await self.withStubProtocol { _ in
                StepFunStubURLProtocol.handler = Self.passwordFlowHandler(
                    includeIngress: includeIngress,
                    signIn: { request in
                        Self.jsonResponse(for: request, statusCode: statusCode, body: #"{"error":"failed"}"#)
                    })

                // Direct StepFunUsageFetcher.login preserves its public loginFailed error.
                do {
                    _ = try await StepFunUsageFetcher.login(
                        username: "user@example.invalid",
                        password: "fixture-password",
                        region: .chinaMainland)
                    Issue.record("Expected StepFun login failure")
                } catch StepFunUsageError.loginFailed {} catch {
                    Issue.record("Expected StepFunUsageError.loginFailed, got \(error)")
                }

                // Provider refresh path classifies confirmed password rejection as authenticationExpired.
                let context = self.makeContext(
                    settings: .make(stepfun: .init(
                        cookieSource: .auto,
                        username: "user@example.invalid",
                        password: "fixture-password")))
                do {
                    _ = try await StepFunWebFetchStrategy().fetch(context)
                    Issue.record("Expected StepFun strategy login failure")
                } catch {
                    #expect(ProviderCredentialFailure.isAuthenticationFailure(error) == expectAuthFailure)
                    if expectAuthFailure {
                        guard let classified = error as? ProviderFetchClassifiedError else {
                            Issue.record("Expected ProviderFetchClassifiedError, got \(error)")
                            return
                        }
                        #expect(classified.kind == .authenticationExpired)
                    } else {
                        guard case StepFunUsageError.loginFailed = error else {
                            Issue.record("Expected StepFunUsageError.loginFailed, got \(error)")
                            return
                        }
                    }
                }
            }
        }
    }

    @Test
    func `quota HTTP 200 envelope with code 403 and 4012 in free text stays non auth`() async throws {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(
                        for: request,
                        statusCode: 200,
                        body: #"{"status":0,"code":403,"message":"Plan access denied for project 4012"}"#)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 403, body: #"{"error":"forbidden"}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(settings: settings)

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected StepFun HTTP 200 code 403 envelope to throw")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message.contains("Plan access denied for project 4012"))
                #expect(!ProviderCredentialFailure.isAuthenticationFailure(StepFunUsageError.apiError(message)))
            } catch {
                Issue.record("Expected non-auth StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `manual token quota HTTP 403 permission denial does not classify as auth failure`() async throws {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(for: request, statusCode: 403, body: #"{"error":"forbidden"}"#)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 403, body: #"{"error":"forbidden"}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(settings: settings)

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected StepFun quota 403 permission denial to throw")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message.contains("HTTP 403"))
                #expect(!ProviderCredentialFailure.isAuthenticationFailure(StepFunUsageError.apiError(message)))
            } catch {
                Issue.record("Expected non-auth StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `post fresh login quota HTTP 403 permission denial does not classify as auth failure`() async throws {
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = Self.passwordFlowHandler(
                refresh: { request in
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 403, body: #"{"error":"forbidden"}"#)
                },
                quota: { request in
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(for: request, statusCode: 403, body: #"{"error":"forbidden"}"#)
                })

            let context = self.makeContext(
                settings: .make(stepfun: .init(
                    cookieSource: .auto,
                    username: "user@example.invalid",
                    password: "fixture-password")),
                env: ["STEPFUN_TOKEN": "env-access...env-refresh"])

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected post-login StepFun quota 403 to throw")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message.contains("HTTP 403"))
                #expect(!ProviderCredentialFailure.isAuthenticationFailure(StepFunUsageError.apiError(message)))
            } catch {
                Issue.record("Expected non-auth StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `saved password rejection directs user to StepFun settings`() async throws {
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { _ in
            StepFunStubURLProtocol.handler = Self.passwordFlowHandler(
                signIn: { request in
                    Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"invalid"}"#)
                })

            let context = self.makeContext(
                settings: .make(stepfun: .init(
                    cookieSource: .auto,
                    username: "user@example.invalid",
                    password: "wrong-password")))

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected StepFun saved password rejection to throw")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .authenticationExpired)
                #expect(ProviderCredentialFailure.isAuthenticationFailure(error))
                #expect(error.message.contains("rejected"))
                #expect(error.message.contains("Settings → Providers → StepFun"))
            } catch {
                Issue.record("Expected ProviderFetchClassifiedError, got \(error)")
            }
        }
    }

    @Test
    func `HTTP 500 carrying provider code 401 stays non auth on sign in and quota without recovery`() async throws {
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        // 1. SignInByPassword HTTP 500 with {"code": 401} -> non-auth loginFailed
        try await self.withStubProtocol { _ in
            StepFunStubURLProtocol.handler = Self.passwordFlowHandler(
                signIn: { request in
                    Self.jsonResponse(for: request, statusCode: 500, body: #"{"code":401,"message":"upstream error"}"#)
                })

            let context = self.makeContext(
                settings: .make(stepfun: .init(
                    cookieSource: .auto,
                    username: "user@example.invalid",
                    password: "fixture-password")))

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected StepFun SignInByPassword HTTP 500 to throw")
            } catch let error as StepFunUsageError {
                guard case .loginFailed = error else {
                    Issue.record("Expected StepFunUsageError.loginFailed, got \(error)")
                    return
                }
                #expect(!ProviderCredentialFailure.isAuthenticationFailure(error))
            } catch {
                Issue.record("Expected non-auth StepFunUsageError.loginFailed, got \(error)")
            }
        }

        // 2. QueryStepPlanRateLimit HTTP 500 with {"code": 401} -> non-auth apiError, zero recovery attempts
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(
                        for: request,
                        statusCode: 500,
                        body: #"{"code":401,"message":"server error"}"#)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 500, body: #"{"error":"unexpected"}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(settings: settings)

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected StepFun quota HTTP 500 with code 401 to throw")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message.contains("HTTP 500"))
                #expect(!ProviderCredentialFailure.isAuthenticationFailure(StepFunUsageError.apiError(message)))
            } catch {
                Issue.record("Expected non-auth StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 0)
        }
    }

    @Test(arguments: [true, false])
    func `manual token quota 401 surfaces refresh outage instead of auth expiration`(
        useServerError: Bool) async throws
    {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    if useServerError {
                        return Self.jsonResponse(for: request, statusCode: 500, body: #"{"error":"upstream"}"#)
                    }
                    throw URLError(.timedOut)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(settings: settings)

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected refresh outage error to throw")
            } catch {
                #expect(!ProviderCredentialFailure.isAuthenticationFailure(error))
                if useServerError {
                    guard case let StepFunUsageError.tokenRefreshFailed(message) = error else {
                        Issue.record("Expected StepFunUsageError.tokenRefreshFailed, got \(error)")
                        return
                    }
                    #expect(message.contains("HTTP 500"))
                } else {
                    guard let urlError = error as? URLError, urlError.code == .timedOut else {
                        Issue.record("Expected URLError(.timedOut), got \(error)")
                        return
                    }
                }
            }

            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `cached token refresh timeout survives backup env token 401 while confirmed refresh 401 stays auth`()
        async throws
    {
        try await KeychainCacheStore.withServiceOverrideForTesting(
            "stepfun-refresh-backup-tests-\(UUID().uuidString)",
            operation: {
                let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: base) }
                try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(base) {
                    try await KeychainCacheStore.withImplicitTestStoreForTesting {
                        let settings = ProviderSettingsSnapshot.make(
                            stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))
                        let scope = settings.stepfun?.cacheScope
                        defer { CookieHeaderCache.clear(provider: .stepfun, scope: scope) }

                        // 1. Cached quota 401 -> RefreshToken timeout -> env backup quota 401 -> surfaces timeout.
                        CookieHeaderCache.store(
                            provider: .stepfun,
                            scope: scope,
                            cookieHeader: "cached-access...cached-refresh",
                            sourceLabel: "test")
                        try await self.withStubProtocol { recorder in
                            StepFunStubURLProtocol.handler = { request in
                                let path = request.url?.path ?? ""
                                if path.contains("QueryStepPlanRateLimit") {
                                    _ = recorder.recordUsageCall()
                                    return Self.jsonResponse(
                                        for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                                }
                                if path.contains("RefreshToken") {
                                    recorder.recordRefreshCall()
                                    throw URLError(.timedOut)
                                }
                                return Self.jsonResponse(
                                    for: request,
                                    statusCode: 404,
                                    body: #"{"error":"unexpected"}"#)
                            }

                            let context = self.makeContext(
                                settings: settings,
                                env: ["STEPFUN_TOKEN": "backup-access...backup-refresh"])
                            do {
                                _ = try await StepFunWebFetchStrategy().fetch(context)
                                Issue.record("Expected RefreshToken timeout to propagate")
                            } catch {
                                #expect(!ProviderCredentialFailure.isAuthenticationFailure(error))
                                let urlError = try #require(error as? URLError)
                                #expect(urlError.code == .timedOut)
                            }
                            #expect(recorder.usageCallCount == 2)
                            #expect(recorder.refreshCallCount == 1)
                        }

                        // 2. Cached quota 401 -> RefreshToken confirmed 401 -> env backup quota 401 -> auth expired.
                        CookieHeaderCache.store(
                            provider: .stepfun,
                            scope: scope,
                            cookieHeader: "cached-access...cached-refresh",
                            sourceLabel: "test")
                        try await self.withStubProtocol { recorder in
                            StepFunStubURLProtocol.handler = { request in
                                let path = request.url?.path ?? ""
                                if path.contains("QueryStepPlanRateLimit") {
                                    _ = recorder.recordUsageCall()
                                    return Self.jsonResponse(
                                        for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                                }
                                if path.contains("RefreshToken") {
                                    recorder.recordRefreshCall()
                                    return Self.jsonResponse(
                                        for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                                }
                                return Self.jsonResponse(
                                    for: request,
                                    statusCode: 404,
                                    body: #"{"error":"unexpected"}"#)
                            }

                            let context = self.makeContext(
                                settings: settings,
                                env: ["STEPFUN_TOKEN": "backup-access...backup-refresh"])
                            do {
                                _ = try await StepFunWebFetchStrategy().fetch(context)
                                Issue.record("Expected authenticationExpired after confirmed refresh and backup 401")
                            } catch let error as ProviderFetchClassifiedError {
                                #expect(error.kind == .authenticationExpired)
                                #expect(ProviderCredentialFailure.isAuthenticationFailure(error))
                            } catch {
                                Issue
                                    .record("Expected ProviderFetchClassifiedError.authenticationExpired, got \(error)")
                            }
                            #expect(recorder.usageCallCount == 2)
                            #expect(recorder.refreshCallCount == 1)
                        }
                    }
                }
            })
    }

    nonisolated static func passwordFlowHandler(
        includeIngress: Bool = true,
        signIn: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? = nil,
        refresh: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? = nil,
        quota: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? = nil)
        -> @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    {
        { request in
            let path = request.url?.path ?? ""
            if path.isEmpty || path == "/" {
                let headers = includeIngress ? ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"] : [:]
                return Self.jsonResponse(for: request, body: "{}", headers: headers)
            }
            if path.contains("RegisterDevice") {
                return Self.jsonResponse(
                    for: request,
                    body: #"{"accessToken":{"raw":"anon-access"},"refreshToken":{"raw":"anon-refresh"}}"#)
            }
            if path.contains("SignInByPassword") {
                if let signIn {
                    return try signIn(request)
                }
                return Self.jsonResponse(
                    for: request,
                    body: #"{"accessToken":{"raw":"login-access"},"refreshToken":{"raw":"login-refresh"}}"#)
            }
            if path.contains("RefreshToken"), let refresh {
                return try refresh(request)
            }
            if path.contains("QueryStepPlanRateLimit"), let quota {
                return try quota(request)
            }
            return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
        }
    }
}
