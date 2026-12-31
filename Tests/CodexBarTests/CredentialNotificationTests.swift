import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct CredentialNotificationTests {
    @Test
    func `episodes survive network quota and cached data and recover only for the same account`() {
        let settings = testSettingsStore(suiteName: "credential-episodes")
        let store = Self.store(settings)
        let key = CredentialNotificationKey(provider: .kimi, account: "first")
        let expired = Result<ProviderFetchResult, Error>.failure(KimiAPIError.expiredCodeCredential)
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: expired)
        #expect(store.credentialNotificationEpisodes.isEmpty)
        settings.credentialExpiryNotificationsEnabled = true
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: expired)
        let episode = store.credentialNotificationEpisodes[key]
        #expect(episode != nil)
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: expired)
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: .failure(URLError(.timedOut)))
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: .failure(
            ProviderFetchClassifiedError(kind: .rateLimited, message: "Token quota exhausted")))
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: .success(Self.result(source: "cache")))
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: .success(
            Self.result(source: "oauth", diagnostic: "offline fallback")))
        store.handleCredentialOutcome(provider: .kimi, account: "second", result: .success(Self.result()))
        #expect(store.credentialNotificationEpisodes[key] == episode)
        store.handleCredentialOutcome(provider: .kimi, account: "second", result: expired)
        store.handleCredentialOutcome(provider: .claude, account: "first", result: expired)
        #expect(store.credentialNotificationEpisodes.count == 3)
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: .success(Self.result()))
        #expect(store.credentialNotificationEpisodes[key] == nil)
        store.handleCredentialOutcome(provider: .kimi, account: "first", result: expired)
        #expect(store.credentialNotificationEpisodes[key] != episode)
        #expect(store.credentialNotificationEpisodes.count == 3)
    }

    @Test
    func `turning notifications off does not forget an unresolved episode`() {
        let settings = testSettingsStore(suiteName: "credential-disable")
        settings.credentialExpiryNotificationsEnabled = true
        let store = Self.store(settings)
        let expired = Result<ProviderFetchResult, Error>.failure(AugmentStatusProbeError.sessionExpired)
        store.handleCredentialOutcome(provider: .augment, result: expired)
        let episodes = store.credentialNotificationEpisodes
        settings.credentialExpiryNotificationsEnabled = false
        store.handleCredentialOutcome(provider: .augment, result: expired)
        settings.credentialExpiryNotificationsEnabled = true
        store.handleCredentialOutcome(provider: .augment, result: expired)
        #expect(store.credentialNotificationEpisodes == episodes)
        store.credentialNotificationsStopped = true
        store.credentialNotificationEpisodes.removeAll()
        store.handleCredentialOutcome(provider: .augment, result: expired)
        #expect(store.credentialNotificationEpisodes.isEmpty)
    }

    @Test(arguments: ProviderFetchClassifiedError.Kind.allCases)
    func `classified provider failures are authoritative`(kind: ProviderFetchClassifiedError.Kind) {
        let error = ProviderFetchClassifiedError(kind: kind, message: "token expired, login required")
        #expect(ProviderCredentialFailure.isAuthenticationFailure(error) ==
            (kind == .authenticationExpired || kind == .missingCredential))
    }

    @Test
    func `terminal native sign-in failures start only one episode per account`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.credentialExpiryNotificationsEnabled = true
        let store = Self.store(settings)
        var posted = 0
        store._test_credentialNotificationPost = { _, completion in
            posted += 1
            completion(true)
        }
        let failures: [(UsageProvider, Error)] = [
            (.mimo, MiMoUsageError.loginRequired), (.mimo, MiMoUsageError.invalidCredentials),
            (.doubao, DoubaoUsageError.apiError(401, "fixture")),
            (.alibaba, AlibabaCodingPlanUsageError.loginRequired),
            (.alibaba, AlibabaCodingPlanUsageError.invalidCredentials),
            (.alibabatokenplan, AlibabaTokenPlanCLIUsageError.authenticationRequired(
                .internationalPersonal, oauth: true)),
            (.qwencloud, QwenCloudUsageError.loginRequired), (.qwencloud, QwenCloudUsageError.invalidCredentials),
            (.minimax, MiniMaxUsageError.invalidCredentials),
            (.stepfun, ProviderFetchClassifiedError(
                kind: .authenticationExpired, message: "StepFun authentication failed: HTTP 401")),
            (.zai, ProviderFetchClassifiedError(
                kind: .authenticationExpired, message: "z.ai quota API error: HTTP 401")),
        ]
        for (index, item) in failures.enumerated() {
            let (provider, error) = item
            let key = CredentialNotificationKey(provider: provider, account: String(index))
            store.handleCredentialOutcome(provider: provider, account: key.account, result: .failure(error))
            let episode = store.credentialNotificationEpisodes[key]
            #expect(episode != nil)
            store.handleCredentialOutcome(provider: provider, account: key.account, result: .failure(error))
            #expect(store.credentialNotificationEpisodes[key] == episode)
            #expect(posted == index + 1)
        }
    }

    @Test
    func `native credential errors exclude quota network permission and parse failures`() {
        let auth: [Error] = [
            KimiAPIError.expiredCodeCredential, KimiAPIError.invalidCodeCredential,
            DoubaoUsageError.arkcliAuthenticationRequired, AlibabaTokenPlanUsageError.loginRequired,
            ClaudeOAuthFetchError.unauthorized, CodexOAuthFetchError.unauthorized,
            ClaudeUsageError.oauthFailed(ClaudeOAuthFetchError.unauthorized.localizedDescription),
            ClaudeUsageError
                .oauthFailed(ClaudeOAuthCredentialsError.refreshFailed("invalid_grant").localizedDescription),
            ClaudeUsageError.oauthFailed("Claude OAuth token expired and delegated refresh is cooling down."),
            AugmentStatusProbeError.sessionExpired,
            MiniMaxUsageError.invalidCredentials,
            ProviderFetchClassifiedError(kind: .authenticationExpired, message: "StepFun authentication failed"),
        ]
        #expect(auth.allSatisfy(ProviderCredentialFailure.isAuthenticationFailure))
        let other: [Error] = [
            KimiAPIError.apiError("You've reached your token usage limit for this billing cycle"),
            KimiAPIError.networkError("token expired"), URLError(.notConnectedToInternet),
            ClaudeUsageError.oauthFailed(ClaudeOAuthFetchError.usageRateLimitDescription),
            ClaudeOAuthCredentialsError.keychainAccessRevoked,
            ClaudeOAuthCredentialsError.refreshFailed("network offline"),
            ClaudeUsageError
                .oauthFailed(ClaudeOAuthCredentialsError.refreshFailed("network offline").localizedDescription),
            CancellationError(), URLError(.cancelled), DoubaoUsageError.apiError(403, "denied"),
            DoubaoUsageError.noPlanUsage(nil), AlibabaTokenPlanCLIUsageError.commandFailed,
            AlibabaCodingPlanUsageError.apiKeyUnavailableInRegion, MiMoUsageError.parseFailed("login required"),
            QwenCloudUsageError.networkError("expired"),
            DoubaoUsageError.arkcliTimedOut, DoubaoUsageError.arkcliNotFound,
            AlibabaTokenPlanUsageError.apiError("insufficient balance"),
            AugmentStatusProbeError.networkError("login required"),
            MiniMaxUsageError.apiError("HTTP 500"),
            MiniMaxUsageError.networkError("token expired"),
            MiniMaxUsageError.parseFailed("invalid credentials"),
            MiniMaxAPISettingsError.missingToken,
            StepFunUsageError.apiError("HTTP 500"),
            StepFunUsageError.networkError("token expired"),
            StepFunUsageError.parseFailed("invalid"),
            StepFunUsageError.missingCredentials,
            StepFunUsageError.missingToken,
            StepFunUsageError.loginFailed("Could not obtain INGRESSCOOKIE"),
            StepFunUsageError.loginFailed("HTTP 401"),
            StepFunUsageError.loginFailed("HTTP 500"),
            StepFunUsageError.tokenRefreshFailed("HTTP 500"),
            StepFunUsageError.deviceRegistrationFailed("HTTP 500"),
        ]
        #expect(other.allSatisfy { !ProviderCredentialFailure.isAuthenticationFailure($0) })
    }

    @Test(arguments: [false, true])
    func `ordinary and selected account outcomes share account-specific episodes`(selected: Bool) async {
        let settings = testSettingsStore(
            suiteName: "credential-refresh-\(selected)", tokenAccountStore: InMemoryTokenAccountStore())
        settings.credentialExpiryNotificationsEnabled = true
        settings.statusChecksEnabled = false
        settings.addTokenAccount(provider: .deepseek, label: "First", token: "fixture-first")
        settings.addTokenAccount(provider: .deepseek, label: "Second", token: "fixture-second")
        let store = Self.store(settings)
        let accounts = settings.tokenAccounts(for: .deepseek)
        #expect(accounts.count == 2)
        for index in [0, 1, 0] {
            settings.setActiveTokenAccountIndex(index, for: .deepseek)
            let outcome = ProviderFetchOutcome(
                result: .failure(
                    ProviderFetchClassifiedError(
                        kind: .authenticationExpired,
                        message: "synthetic expired credential")),
                attempts: [])
            if selected {
                await store.applySelectedOutcome(
                    outcome,
                    provider: .deepseek,
                    account: accounts[index],
                    fallbackSnapshot: nil)
            } else {
                store._test_providerFetchOutcomeOverride = { _ in outcome }
                await store.refreshProvider(.deepseek, allowDisabled: true)
            }
        }
        #expect(store.credentialNotificationEpisodes.count == 2)
        #expect(Set(store.credentialNotificationEpisodes.keys.map(\.account)) ==
            Set(accounts.compactMap(UsageStore.warningTokenAccountDiscriminator)))
    }

    @Test(arguments: ["before", "authorization", "submission", "denied", "never"])
    func `shared delivery retires notifications when consent or lifecycle changes`(retireAt: String) async throws {
        var current = retireAt != "before"
        var authorized = 0
        var submitted = 0
        var removed = 0
        try await AppNotifications.deliverIfCurrent(
            authorize: {
                authorized += 1
                if retireAt == "authorization" { current = false }
                return retireAt != "denied"
            },
            submit: {
                submitted += 1
                if retireAt == "submission" { current = false }
            },
            remove: { removed += 1 },
            isCurrent: { current })
        #expect(authorized == (retireAt == "before" ? 0 : 1))
        #expect(submitted == (["submission", "never"].contains(retireAt) ? 1 : 0))
        #expect(removed == (retireAt == "submission" ? 1 : 0))
    }

    @Test
    func `failed delivery retries while delivered episodes retire on recovery or shutdown`() {
        let settings = testSettingsStore(suiteName: "credential-delivery")
        settings.credentialExpiryNotificationsEnabled = true
        let store = Self.store(settings)
        var submitted: [String] = []
        var removed: [String] = []
        var completions: [@MainActor (Bool) -> Void] = []
        store._test_credentialNotificationPost = { id, completion in
            submitted.append(id)
            completions.append(completion)
        }
        store._test_credentialNotificationRemove = { removed.append($0) }
        let expired = Result<ProviderFetchResult, Error>.failure(AugmentStatusProbeError.sessionExpired)
        store.handleCredentialOutcome(provider: .augment, result: expired)
        completions[0](false)
        #expect(store.credentialNotificationEpisodes.isEmpty)
        store.handleCredentialOutcome(provider: .augment, result: expired)
        #expect(submitted.count == 2)
        completions[0](false) // A late callback must not clear the replacement episode.
        completions[1](true)
        store.handleCredentialOutcome(provider: .augment, result: expired)
        #expect(submitted.count == 2)
        store.handleCredentialOutcome(provider: .augment, result: .success(Self.result()))
        #expect(removed == [submitted[1]])
        store.handleCredentialOutcome(provider: .augment, result: expired)
        completions[2](true)
        store.retireCredentialNotifications(provider: .augment)
        #expect(removed == [submitted[1], submitted[2]])
        #expect(store.credentialNotificationEpisodes.isEmpty)
        store.handleCredentialOutcome(provider: .augment, result: expired)
        completions[3](true)
        store.retireCredentialNotifications()
        #expect(removed.last == submitted[3])
    }

    @Test
    func `Claude identity gaps and later identity resolution preserve independent episodes`() {
        let settings = testSettingsStore(suiteName: "credential-claude-identity")
        settings.credentialExpiryNotificationsEnabled = true
        let store = Self.store(settings)
        let first = store.claudeCredentialNotificationScope(identity: nil, fingerprint: "first-file")
        let second = store.claudeCredentialNotificationScope(identity: nil, fingerprint: "second-file")
        #expect(first != second)
        let expired = Result<ProviderFetchResult, Error>.failure(ClaudeOAuthFetchError.unauthorized)
        store.handleCredentialOutcome(provider: .claude, account: first, result: expired)
        store.handleCredentialOutcome(provider: .claude, account: second, result: expired)
        #expect(store.credentialNotificationEpisodes.count == 2)
        #expect(store.claudeCredentialNotificationScope(identity: "first-account", fingerprint: "first-file") == first)
        #expect(store.claudeCredentialNotificationScope(identity: "first-account", fingerprint: nil) == first)
        #expect(store
            .claudeCredentialNotificationScope(identity: "first-account", fingerprint: "rotated-file") == first)
        #expect(store.claudeCredentialNotificationScope(identity: nil, fingerprint: "rotated-file") == first)
        let switched = store.claudeCredentialNotificationScope(identity: "second-account", fingerprint: "rotated-file")
        #expect(switched != first)
        store.handleCredentialOutcome(provider: .claude, account: switched, result: .success(Self.result()))
        #expect(store.credentialNotificationEpisodes.count == 2)
        store.handleCredentialOutcome(provider: .claude, account: first, result: .success(Self.result()))
        #expect(store.credentialNotificationEpisodes.count == 1)
    }

    @Test
    func `disabling a provider retires only its delivered credential alerts`() {
        let settings = testSettingsStore(suiteName: "credential-provider-disable", userDefaults: InMemoryUserDefaults())
        settings.credentialExpiryNotificationsEnabled = true
        enableTestProviders([.deepseek, .kimi], settings: settings)
        let store = Self.store(settings)
        var submitted: [String] = []
        var removed: [String] = []
        store._test_credentialNotificationPost = { id, completion in
            submitted.append(id)
            completion(true)
        }
        store._test_credentialNotificationRemove = { removed.append($0) }
        let expired = Result<ProviderFetchResult, Error>.failure(
            ProviderFetchClassifiedError(kind: .authenticationExpired, message: "Synthetic expiry"))
        store.handleCredentialOutcome(provider: .deepseek, result: expired)
        store.handleCredentialOutcome(provider: .kimi, result: expired)
        enableTestProviders([.kimi], settings: settings)
        store.retireDisabledCredentialNotifications()
        store.retireDisabledCredentialNotifications()
        #expect(removed == [submitted[0]])
        #expect(Set(store.credentialNotificationEpisodes.keys.map(\.provider)) == [.kimi])
        enableTestProviders([], settings: settings)
        store.clearDisabledProviderState(enabledProviders: [])
        #expect(removed == submitted)
        #expect(store.credentialNotificationEpisodes.isEmpty)
    }

    private static func store(_ settings: SettingsStore) -> UsageStore {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
    }

    private static func result(source: String = "oauth", diagnostic: String? = nil) -> ProviderFetchResult {
        ProviderFetchResult(
            usage: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            credits: nil,
            dashboard: nil,
            sourceLabel: source,
            strategyID: "fixture",
            strategyKind: .oauth,
            diagnostic: diagnostic)
    }
}

@MainActor
extension CredentialNotificationTests {
    @Suite(.serialized)
    @MainActor
    struct RefreshIntegrationTests {
        @Test
        func `MiniMax refresh alerts only on terminal auth failures and excludes billing-only 403 and recovery`()
            async throws
        {
            defer { CookieHeaderCache.clear(provider: .minimax) }

            // 1. Terminal MiniMax API-key rejection -> 1 alert
            let apiAlerts = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIToken = "sk-cp-fixture"
                    $0.minimaxCookieSource = .off
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(apiAlerts == 1)

            // 2. Terminal MiniMax web-session rejection -> 1 alert
            let webAuthAlerts = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxCookieSource = .manual
                    $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=expired"
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(webAuthAlerts == 1)

            // 3. Terminal MiniMax billing-only HTTP 403 with bearer -> 0 alerts
            let billing403Alerts = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxCookieSource = .manual
                    $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=ok\nAuthorization: Bearer manual-bearer"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.contains("coding-plan") || path.contains("coding_plan") {
                        return Self.httpResponse(for: request, statusCode: 200, body: Data(Self.miniMaxQuotaJSON.utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                })
            #expect(billing403Alerts == 0)

            // 4. MiniMax successful stale-bearer recovery -> 0 alerts
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=stale-bearer",
                sourceLabel: "Safari")
            let recoveryAlerts = try await self.runRefresh(
                provider: .minimax,
                configureSettings: { $0.minimaxCookieSource = .auto },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.contains("coding-plan") || path.contains("coding_plan") {
                        return Self.httpResponse(for: request, statusCode: 200, body: Data(Self.miniMaxQuotaJSON.utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                })
            #expect(recoveryAlerts == 0)
        }

        @Test
        func `StepFun refresh alerts on credential rejection and excludes quota 403 and recovery`() async throws {
            defer { CookieHeaderCache.clear(provider: .stepfun) }

            // 1. Manual-token recovery exhaustion on 401 -> 1 alert
            let manual401Alerts = try await self.runRefresh(
                provider: .stepfun,
                configureSettings: {
                    $0.stepfunCookieSource = .manual
                    $0.stepfunToken = "old-access...old-refresh"
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(manual401Alerts == 1)

            // 2. Password-flow SignInByPassword 401 -> 1 alert
            let password401Alerts = try await self.runRefresh(
                provider: .stepfun,
                configureSettings: {
                    $0.stepfunCookieSource = .auto
                    $0.stepfunUsername = "user@example.invalid"
                    $0.stepfunPassword = "wrong-password"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.isEmpty || path == "/" {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data("{}".utf8),
                            headers: ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"])
                    }
                    if path.contains("RegisterDevice") {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"accessToken":{"raw":"anon"},"refreshToken":{"raw":"anon-r"}}"#.utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(password401Alerts == 1)

            // 3. Password-flow quota 401 after fresh login -> 1 alert
            CookieHeaderCache.store(
                provider: .stepfun,
                cookieHeader: "cached-access...cached-refresh",
                sourceLabel: "test")
            let postLogin401Alerts = try await self.runRefresh(
                provider: .stepfun,
                configureSettings: {
                    $0.stepfunCookieSource = .auto
                    $0.stepfunUsername = "user@example.invalid"
                    $0.stepfunPassword = "fixture-password"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.isEmpty || path == "/" {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data("{}".utf8),
                            headers: ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"])
                    }
                    if path.contains("RegisterDevice") {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"accessToken":{"raw":"anon"},"refreshToken":{"raw":"anon-r"}}"#.utf8))
                    }
                    if path.contains("SignInByPassword") {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"accessToken":{"raw":"fresh"},"refreshToken":{"raw":"fresh-r"}}"#.utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(postLogin401Alerts == 1)

            // 4. Quota 403 permission denial (manual token) -> 0 alerts
            let manual403Alerts = try await self.runRefresh(
                provider: .stepfun,
                configureSettings: {
                    $0.stepfunCookieSource = .manual
                    $0.stepfunToken = "old-access...old-refresh"
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                })
            #expect(manual403Alerts == 0)

            // 5. Quota 403 permission denial (after fresh login) -> 0 alerts
            CookieHeaderCache.store(
                provider: .stepfun,
                cookieHeader: "cached-access...cached-refresh",
                sourceLabel: "test")
            let postLogin403Alerts = try await self.runRefresh(
                provider: .stepfun,
                configureSettings: {
                    $0.stepfunCookieSource = .auto
                    $0.stepfunUsername = "user@example.invalid"
                    $0.stepfunPassword = "fixture-password"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.isEmpty || path == "/" {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data("{}".utf8),
                            headers: ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"])
                    }
                    if path.contains("RegisterDevice") {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"accessToken":{"raw":"anon"},"refreshToken":{"raw":"anon-r"}}"#.utf8))
                    }
                    if path.contains("SignInByPassword") {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"accessToken":{"raw":"fresh"},"refreshToken":{"raw":"fresh-r"}}"#.utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                })
            #expect(postLogin403Alerts == 0)

            // 6. Successful StepFun token refresh recovery -> 0 alerts
            let usageCallsLock = NSLock()
            let usageCalls = LockIsolated(0)
            let recoveryAlerts = try await self.runRefresh(
                provider: .stepfun,
                configureSettings: {
                    $0.stepfunCookieSource = .manual
                    $0.stepfunToken = "old-access...old-refresh"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.contains("RefreshToken") {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"accessToken":{"raw":"new"},"refreshToken":{"raw":"new-r"}}"#.utf8))
                    }
                    if path.contains("QueryStepPlanRateLimit") {
                        let count = usageCallsLock.withLock {
                            let next = usageCalls.value + 1
                            usageCalls.setValue(next)
                            return next
                        }
                        if count == 1 {
                            return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 200, body: Data(Self.stepFunQuotaJSON.utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 200, body: Data("{}".utf8))
                })
            #expect(recoveryAlerts == 0)
        }

        @Test
        func `zai refresh alerts on HTTP 401 with empty or non UTF-8 body and excludes 403 and 500`() async throws {
            // 1. z.ai quota HTTP 401 with empty body -> 1 alert
            let empty401Alerts = try await self.runRefresh(
                provider: .zai,
                configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data())
                })
            #expect(empty401Alerts == 1)

            // 2. z.ai quota HTTP 401 with raw non-UTF-8 body -> 1 alert
            let nonUTF8401Alerts = try await self.runRefresh(
                provider: .zai,
                configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data([0xFF, 0xFE, 0x80]))
                })
            #expect(nonUTF8401Alerts == 1)

            // 3. z.ai quota HTTP 403 -> 0 alerts
            let forbiddenAlerts = try await self.runRefresh(
                provider: .zai,
                configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 403, body: Data())
                })
            #expect(forbiddenAlerts == 0)

            // 4. z.ai quota HTTP 500 -> 0 alerts
            let serverErrorAlerts = try await self.runRefresh(
                provider: .zai,
                configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 500, body: Data())
                })
            #expect(serverErrorAlerts == 0)
        }

        private func runRefresh(
            provider: UsageProvider,
            env: [String: String] = [:],
            configureSettings: (SettingsStore) -> Void = { _ in },
            handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) async throws -> Int
        {
            let settings = testSettingsStore(
                suiteName: "credential-e2e-\(provider.rawValue)-\(UUID().uuidString)",
                userDefaults: InMemoryUserDefaults())
            settings.credentialExpiryNotificationsEnabled = true
            settings.statusChecksEnabled = false
            configureSettings(settings)

            let store = UsageStore(
                fetcher: UsageFetcher(environment: env),
                browserDetection: BrowserDetection(cacheTTL: 0),
                settings: settings,
                startupBehavior: .testing)
            var posted = 0
            store._test_credentialNotificationPost = { _, completion in
                posted += 1
                completion(true)
            }

            let registered = URLProtocol.registerClass(CredentialRefreshStubURLProtocol.self)
            defer {
                if registered {
                    URLProtocol.unregisterClass(CredentialRefreshStubURLProtocol.self)
                }
                CredentialRefreshStubURLProtocol.handler = nil
            }
            CredentialRefreshStubURLProtocol.handler = handler
            await store.refreshProvider(provider, allowDisabled: true)
            return posted
        }

        private nonisolated static func httpResponse(
            for request: URLRequest,
            statusCode: Int,
            body: Data,
            headers: [String: String] = ["Content-Type": "application/json"]) -> (HTTPURLResponse, Data)
        {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: headers)!
            return (response, body)
        }

        private nonisolated static let miniMaxQuotaJSON = """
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

        private nonisolated static let stepFunQuotaJSON = """
        {
          "status": 1,
          "five_hour_usage_left_rate": 0.8,
          "weekly_usage_left_rate": 0.6,
          "five_hour_usage_reset_time": "1777528800",
          "weekly_usage_reset_time": "1777899600"
        }
        """
    }
}

private final class CredentialRefreshStubURLProtocol: URLProtocol {
    private static let _handlerBox = LockIsolated<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)
    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { Self._handlerBox.value }
        set { Self._handlerBox.setValue(newValue) }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return [
            "api.minimax.io",
            "api.minimaxi.com",
            "platform.minimax.io",
            "platform.stepfun.com",
            "platform.stepfun.ai",
            "api.z.ai",
            "open.bigmodel.cn",
            "www.bigmodel.cn",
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
