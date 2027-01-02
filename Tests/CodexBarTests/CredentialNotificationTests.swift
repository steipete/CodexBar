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
        fileprivate struct RefreshOutcome {
            let alerts: Int
            let usage: UsageSnapshot?
            let error: String?
            let requests: [URLRequest]
        }

        @Test
        func `MiniMax refresh alerts only on terminal auth failures and excludes 403 denials and recovery`()
            async throws
        {
            try await self.withIsolatedCookieCache {
                defer { CookieHeaderCache.clear(provider: .minimax) }

                // 1. Terminal MiniMax API-key rejection (401) -> 1 alert
                let api401 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(api401.alerts == 1)
                #expect(api401.usage == nil)
                #expect(api401.error != nil)

                // 2. Terminal MiniMax API-key bare HTTP 403 -> 0 alerts + permission-specific error
                let api403 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                    })
                #expect(api403.alerts == 0)
                #expect(api403.usage == nil)
                #expect(api403.error?.contains("Coding Plan") == true)
                #expect(api403.error?.lowercased().contains("credentials are invalid or expired") != true)

                // 2b. MiniMax API-key Global bare HTTP 403 -> China HTTP 401 -> 1 alert
                let global403China401 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        if request.url?.host == "api.minimaxi.com" {
                            return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                    })
                #expect(global403China401.alerts == 1)
                #expect(global403China401.usage == nil)
                #expect(global403China401.error != nil)

                // 3. Terminal MiniMax web-session rejection (401) -> 1 alert
                let web401 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=expired"
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(web401.alerts == 1)
                #expect(web401.usage == nil)
                #expect(web401.error != nil)

                // 3b. MiniMax HTTP 403 with base_resp 1004 and null data -> 1 alert
                let web403BaseResp1004 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=expired"
                    },
                    handler: { request in
                        Self.httpResponse(
                            for: request,
                            statusCode: 403,
                            body: Data(#"{"base_resp":{"status_code":1004},"data":null}"#.utf8))
                    })
                #expect(web403BaseResp1004.alerts == 1)
                #expect(web403BaseResp1004.usage == nil)
                #expect(web403BaseResp1004.error != nil)

                // 4. Terminal MiniMax web quota bare HTTP 403 -> 0 alerts + permission-specific error
                let webQuota403 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-no-plan"
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                    })
                #expect(webQuota403.alerts == 0)
                #expect(webQuota403.usage == nil)
                #expect(webQuota403.error?.contains("Coding Plan") == true)
                #expect(webQuota403.error?.lowercased().contains("credentials are invalid or expired") != true)

                // 5. Manual cookie + bearer billing-only HTTP 401 and HTTP 403 -> 0 alerts + valid quota published
                for billingStatus in [401, 403] {
                    let billingRejected = try await self.runRefresh(
                        provider: .minimax,
                        configureSettings: {
                            $0.minimaxCookieSource = .manual
                            $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=ok\nAuthorization: Bearer manual-bearer"
                        },
                        handler: { request in
                            let path = request.url?.path ?? ""
                            if path.contains("coding-plan") || path.contains("coding_plan") {
                                return Self.httpResponse(
                                    for: request,
                                    statusCode: 200,
                                    body: Data(Self.miniMaxQuotaJSON.utf8))
                            }
                            return Self.httpResponse(for: request, statusCode: billingStatus, body: Data("{}".utf8))
                        })
                    #expect(billingRejected.alerts == 0)
                    #expect(billingRejected.usage?.primary != nil)
                    #expect(billingRejected.error == nil)
                }

                // 6. MiniMax successful stale-bearer recovery -> 0 alerts + fresh snapshot + retry sequence
                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=stale-bearer",
                    sourceLabel: "Safari")
                let recovery = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: { $0.minimaxCookieSource = .auto },
                    handler: { request in
                        let path = request.url?.path ?? ""
                        if path.contains("coding-plan") || path.contains("coding_plan") {
                            return Self.httpResponse(
                                for: request,
                                statusCode: 200,
                                body: Data(Self.miniMaxQuotaJSON.utf8))
                        }
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-bearer" {
                            return Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#.utf8))
                    })
                #expect(recovery.alerts == 0)
                #expect(recovery.error == nil)
                #expect(recovery.usage?.primary != nil)
                let billingAuthHeaders = recovery.requests
                    .filter { $0.url?.path.contains("amount") == true }
                    .map { $0.value(forHTTPHeaderField: "Authorization") }
                #expect(billingAuthHeaders == ["Bearer stale-bearer", nil])
            }
        }

        @Test
        func `MiniMax refresh avoids alerts on China retry outages and plan permission envelopes`() async throws {
            try await self.withIsolatedCookieCache {
                defer { CookieHeaderCache.clear(provider: .minimax) }

                // 1. MiniMax API-key Global HTTP 401 -> China DNS failure -> 0 alerts
                let global401ChinaDNS = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        if request.url?.host == "api.minimaxi.com" {
                            throw URLError(.cannotFindHost)
                        }
                        return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(global401ChinaDNS.alerts == 0)
                #expect(global401ChinaDNS.usage == nil)
                #expect(global401ChinaDNS.error != nil)

                // 1b. MiniMax API-key Global HTTP 401 -> China token-plan 401 -> China legacy DNS failure -> 0 alerts
                let global401China401LegacyDNS = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        if request.url?.host == "api.minimaxi.com",
                           request.url?.path == "/v1/api/openplatform/coding_plan/remains"
                        {
                            throw URLError(.cannotFindHost)
                        }
                        return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(global401China401LegacyDNS.alerts == 0)
                #expect(global401China401LegacyDNS.usage == nil)
                #expect(global401China401LegacyDNS.error != nil)
                #expect(global401China401LegacyDNS.error?.lowercased().contains("credentials are invalid") != true)

                // 1c. API token-plan decodable HTTP 200 plan permission envelope -> legacy fallback succeeds, 0 alerts
                let decodablePlanPermissionBody = """
                {"base_resp":{"status_code":403,\
                "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
                """
                let apiPlanPermissionLegacyFallback = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        if request.url?.path == "/v1/token_plan/remains" {
                            return Self.httpResponse(
                                for: request,
                                statusCode: 200,
                                body: Data(decodablePlanPermissionBody.utf8))
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(Self.miniMaxQuotaJSON.utf8))
                    })
                #expect(apiPlanPermissionLegacyFallback.alerts == 0)
                #expect(apiPlanPermissionLegacyFallback.usage?.primary != nil)
                #expect(apiPlanPermissionLegacyFallback.error == nil)
                #expect(apiPlanPermissionLegacyFallback.requests.map { $0.url?.path ?? "" } == [
                    "/v1/token_plan/remains",
                    "/v1/api/openplatform/coding_plan/remains",
                ])

                // 2. HTTP 200 Coding Plan permission denial with null data -> 0 alerts + remains fallback attempted
                let planPermissionBody = """
                {"base_resp":{"status_code":403,\
                "status_msg":"Unauthorized to access this Coding Plan"},"data":null}
                """
                let webQuota200Permission = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-no-plan"
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 200, body: Data(planPermissionBody.utf8))
                    })
                #expect(webQuota200Permission.alerts == 0)
                #expect(webQuota200Permission.usage == nil)
                #expect(webQuota200Permission.error != nil)
                #expect(webQuota200Permission.requests.contains { $0.url?.path.contains("remains") == true })

                // 3. HTTP 403 Coding Plan permission denial -> 0 alerts + permission-specific error
                let webQuota403Permission = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-no-plan"
                    },
                    handler: { request in
                        let body = """
                        {"base_resp":{"status_code":403,\
                        "status_msg":"Unauthorized to access this Coding Plan"}}
                        """
                        return Self.httpResponse(
                            for: request,
                            statusCode: 403,
                            body: Data(body.utf8))
                    })
                #expect(webQuota403Permission.alerts == 0)
                #expect(webQuota403Permission.usage == nil)
                #expect(webQuota403Permission.error?.contains("Coding Plan") == true)
            }
        }

        @Test
        func `MiniMax refresh preserves China web null-data fallback and legacy HTTP outages`() async throws {
            try await self.withIsolatedCookieCache {
                defer { CookieHeaderCache.clear(provider: .minimax) }

                // 1. Global 401 -> China token-plan 401 -> China legacy HTTP 503 -> 0 alerts
                let global401ChinaLegacy503 = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .off
                    },
                    handler: { request in
                        if request.url?.host == "api.minimaxi.com",
                           request.url?.path == "/v1/api/openplatform/coding_plan/remains"
                        {
                            return Self.httpResponse(for: request, statusCode: 503, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(global401ChinaLegacy503.alerts == 0)
                #expect(global401ChinaLegacy503.usage == nil)
                #expect(global401ChinaLegacy503.error?.contains("HTTP 503") == true)

                // 2. China web quota primary null-data 1004 -> legacy web quota succeeds -> 0 alerts
                let nullData1004 = Data(#"{"base_resp":{"status_code":1004},"data":null}"#.utf8)
                let chinaWebNullDataFallback = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIRegion = .chinaMainland
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-legacy"
                    },
                    handler: { request in
                        let path = request.url?.path ?? ""
                        if path == "/console/usage" {
                            return Self.httpResponse(
                                for: request,
                                statusCode: 200,
                                body: Data("<html></html>".utf8),
                                headers: ["Content-Type": "text/html"])
                        }
                        if path == "/backend/account/token_plan/remains_percent" {
                            return Self.httpResponse(for: request, statusCode: 200, body: nullData1004)
                        }
                        if path.contains("coding_plan/remains") {
                            return Self.httpResponse(
                                for: request,
                                statusCode: 200,
                                body: Data(Self.miniMaxQuotaJSON.utf8))
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(#"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#.utf8))
                    })
                #expect(chinaWebNullDataFallback.alerts == 0)
                #expect(chinaWebNullDataFallback.usage?.primary != nil)
                #expect(chinaWebNullDataFallback.error == nil)

                // 3. All China web quota endpoints returning null-data 1004 -> 1 alert
                let chinaWebNullDataExhausted = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIRegion = .chinaMainland
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=expired"
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 200, body: nullData1004)
                    })
                #expect(chinaWebNullDataExhausted.alerts == 1)
                #expect(chinaWebNullDataExhausted.usage == nil)
                #expect(chinaWebNullDataExhausted.error != nil)
            }
        }

        @Test
        func `refresh integration tests isolate provider cookie caches from default legacy paths`() async throws {
            let defaultMiniMaxLegacyURL = CookieHeaderCache.legacyURL(for: .minimax)
            let defaultStepFunLegacyURL = CookieHeaderCache.legacyURL(for: .stepfun)

            try await self.withIsolatedCookieCache { legacyBase in
                let isolatedMiniMaxURL = CookieHeaderCache.legacyURL(for: .minimax)
                let isolatedStepFunURL = CookieHeaderCache.legacyURL(for: .stepfun)
                #expect(isolatedMiniMaxURL == legacyBase.appendingPathComponent("minimax-cookie.json"))
                #expect(isolatedStepFunURL == legacyBase.appendingPathComponent("stepfun-cookie.json"))
                #expect(isolatedMiniMaxURL != defaultMiniMaxLegacyURL)
                #expect(isolatedStepFunURL != defaultStepFunLegacyURL)

                CookieHeaderCache.store(
                    provider: .minimax,
                    cookieHeader: "HERTZ-SESSION=isolated-fixture",
                    sourceLabel: "Safari")
                CookieHeaderCache.store(
                    provider: .stepfun,
                    cookieHeader: "isolated-access...isolated-refresh",
                    sourceLabel: "test")
                #expect(CookieHeaderCache.load(provider: .minimax)?.cookieHeader == "HERTZ-SESSION=isolated-fixture")
                #expect(CookieHeaderCache.load(provider: .stepfun)?
                    .cookieHeader == "isolated-access...isolated-refresh")
                CookieHeaderCache.clear(provider: .minimax)
                CookieHeaderCache.clear(provider: .stepfun)
                #expect(CookieHeaderCache.load(provider: .minimax) == nil)
                #expect(CookieHeaderCache.load(provider: .stepfun) == nil)
            }
        }

        @Test
        func `StepFun refresh alerts on terminal credential rejections`() async throws {
            try await self.withIsolatedCookieCache {
                defer { CookieHeaderCache.clear(provider: .stepfun) }

                // 1. Manual-token recovery exhaustion on 401 -> 1 alert
                let manual401 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .manual
                        $0.stepfunToken = "old-access...old-refresh"
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(manual401.alerts == 1)
                #expect(manual401.usage == nil)
                #expect(manual401.error != nil)

                // 2. Password-flow SignInByPassword 401 -> 1 alert
                let password401 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .auto
                        $0.stepfunUsername = "user@example.invalid"
                        $0.stepfunPassword = "wrong-password"
                    },
                    handler: StepFunTokenRefreshTests.passwordFlowHandler(
                        signIn: { request in
                            Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                        }))
                #expect(password401.alerts == 1)
                #expect(password401.usage == nil)
                #expect(password401.error != nil)

                // 3. Password-flow quota 401 after expired cached session + fresh login -> 1 alert
                var postLogin401Scope: CookieHeaderCache.Scope?
                let postLogin401 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .auto
                        $0.stepfunUsername = "user@example.invalid"
                        $0.stepfunPassword = "fixture-password"
                        let scope = $0.stepfunSettingsSnapshot(tokenOverride: nil).cacheScope
                        postLogin401Scope = scope
                        CookieHeaderCache.store(
                            provider: .stepfun,
                            scope: scope,
                            cookieHeader: "cached-access...cached-refresh",
                            sourceLabel: "test")
                    },
                    handler: StepFunTokenRefreshTests.passwordFlowHandler(
                        refresh: { request in
                            Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                        },
                        quota: { request in
                            Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                        }))
                if let postLogin401Scope { CookieHeaderCache.clear(provider: .stepfun, scope: postLogin401Scope) }
                #expect(postLogin401.alerts == 1)
                #expect(postLogin401.usage == nil)
                #expect(postLogin401.error != nil)
                #expect(postLogin401.requests.map { $0.url?.lastPathComponent ?? "" } == [
                    "QueryStepPlanRateLimit",
                    "RefreshToken",
                    "/",
                    "RegisterDevice",
                    "SignInByPassword",
                    "QueryStepPlanRateLimit",
                    "/",
                    "RegisterDevice",
                    "SignInByPassword",
                    "QueryStepPlanRateLimit",
                ])
            }
        }

        @Test
        func `StepFun refresh excludes 403 permission denials and recovery`() async throws {
            try await self.withIsolatedCookieCache {
                defer { CookieHeaderCache.clear(provider: .stepfun) }

                // 1. Quota 403 permission denial (manual token) -> 0 alerts + terminal error
                let manual403 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .manual
                        $0.stepfunToken = "old-access...old-refresh"
                    },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                    })
                #expect(manual403.alerts == 0)
                #expect(manual403.usage == nil)
                #expect(manual403.error?.contains("HTTP 403") == true)

                // 5. Quota HTTP 200 envelope with code 403 and "project 4012" -> 0 alerts + terminal error
                let project4012 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .manual
                        $0.stepfunToken = "old-access...old-refresh"
                    },
                    handler: { request in
                        let path = request.url?.path ?? ""
                        if path.contains("QueryStepPlanRateLimit") {
                            return Self.httpResponse(
                                for: request,
                                statusCode: 200,
                                body: Data(#"{"status":0,"code":403,"message":"Plan access denied for project 4012"}"#
                                    .utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                    })
                #expect(project4012.alerts == 0)
                #expect(project4012.usage == nil)
                #expect(project4012.error?.contains("Plan access denied for project 4012") == true)

                // 6. Quota 403 permission denial after expired cached session + fresh login -> 0 alerts + terminal
                // error
                var postLogin403Scope: CookieHeaderCache.Scope?
                let postLogin403 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .auto
                        $0.stepfunUsername = "user@example.invalid"
                        $0.stepfunPassword = "fixture-password"
                        let scope = $0.stepfunSettingsSnapshot(tokenOverride: nil).cacheScope
                        postLogin403Scope = scope
                        CookieHeaderCache.store(
                            provider: .stepfun,
                            scope: scope,
                            cookieHeader: "cached-access...cached-refresh",
                            sourceLabel: "test")
                    },
                    handler: StepFunTokenRefreshTests.passwordFlowHandler(
                        refresh: { request in
                            Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                        },
                        quota: { request in
                            Self.httpResponse(for: request, statusCode: 403, body: Data("{}".utf8))
                        }))
                if let postLogin403Scope { CookieHeaderCache.clear(provider: .stepfun, scope: postLogin403Scope) }
                #expect(postLogin403.alerts == 0)
                #expect(postLogin403.usage == nil)
                #expect(postLogin403.error?.contains("HTTP 403") == true)

                // 6b. StepFun quota HTTP 500 carrying {"code": 401} -> 0 alerts + no recovery
                let quota500Code401 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .manual
                        $0.stepfunToken = "old-access...old-refresh"
                    },
                    handler: { request in
                        Self.httpResponse(
                            for: request,
                            statusCode: 500,
                            body: Data(#"{"code":401,"message":"server error"}"#.utf8))
                    })
                #expect(quota500Code401.alerts == 0)
                #expect(quota500Code401.usage == nil)
                #expect(quota500Code401.error?.contains("HTTP 500") == true)
                #expect(quota500Code401.requests.map { $0.url?.lastPathComponent ?? "" } == [
                    "QueryStepPlanRateLimit",
                ])

                // 6c. StepFun SignInByPassword HTTP 500 carrying {"code": 401} -> 0 alerts
                let signIn500Code401 = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .auto
                        $0.stepfunUsername = "user@example.invalid"
                        $0.stepfunPassword = "fixture-password"
                    },
                    handler: StepFunTokenRefreshTests.passwordFlowHandler(
                        signIn: { request in
                            Self.httpResponse(
                                for: request,
                                statusCode: 500,
                                body: Data(#"{"code":401,"message":"upstream error"}"#.utf8))
                        }))
                #expect(signIn500Code401.alerts == 0)
                #expect(signIn500Code401.usage == nil)
                #expect(signIn500Code401.error?.contains("HTTP 500") == true)

                // 7. Successful StepFun token refresh recovery -> 0 alerts + fresh snapshot + exact sequence & cookie
                let recovery = try await self.runRefresh(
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
                            let cookies = (request.value(forHTTPHeaderField: "Cookie") ?? "")
                                .split(separator: ";")
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                            if cookies.contains("Oasis-Token=new...new-r") {
                                return Self.httpResponse(
                                    for: request,
                                    statusCode: 200,
                                    body: Data(Self.stepFunQuotaJSON.utf8))
                            }
                            return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 200, body: Data("{}".utf8))
                    })
                #expect(recovery.alerts == 0)
                #expect(recovery.error == nil)
                #expect(recovery.usage?.primary != nil)
                #expect(recovery.requests.map { $0.url?.lastPathComponent ?? "" } == [
                    "QueryStepPlanRateLimit",
                    "RefreshToken",
                    "QueryStepPlanRateLimit",
                    "GetStepPlanStatus",
                ])
                let quotaRetryRequests = recovery.requests
                    .filter { $0.url?.lastPathComponent == "QueryStepPlanRateLimit" }
                try #require(quotaRetryRequests.count == 2)
                let retryRequest = try #require(quotaRetryRequests.dropFirst().first)
                #expect(
                    retryRequest.value(forHTTPHeaderField: "Cookie") ==
                        "Oasis-Token=new...new-r; Oasis-Webid=c8a1002d2c457e758785a9979832217c7c0b884c")
            }
        }

        @Test
        func `StepFun refresh excludes refresh outage after quota 401`() async throws {
            try await self.withIsolatedCookieCache {
                let refreshOutage = try await self.runRefresh(
                    provider: .stepfun,
                    configureSettings: {
                        $0.stepfunCookieSource = .manual
                        $0.stepfunToken = "old-access...old-refresh"
                    },
                    handler: { request in
                        let path = request.url?.path ?? ""
                        if path.contains("RefreshToken") {
                            return Self.httpResponse(for: request, statusCode: 500, body: Data("{}".utf8))
                        }
                        return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                    })
                #expect(refreshOutage.alerts == 0)
                #expect(refreshOutage.usage == nil)
                #expect(refreshOutage.error?.contains("HTTP 500") == true)
            }
        }

        @Test
        func `zai refresh alerts on HTTP 401 and decodes UTF-16 JSON while excluding 403 and 500`() async throws {
            try await self.withIsolatedCookieCache {
                // 1. z.ai quota HTTP 401 with empty body -> 1 alert
                let empty401 = try await self.runRefresh(
                    provider: .zai,
                    configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 401, body: Data())
                    })
                #expect(empty401.alerts == 1)
                #expect(empty401.usage == nil)
                #expect(empty401.error?.contains("HTTP 401") == true)

                // 2. z.ai quota HTTP 401 with raw non-UTF-8 body -> 1 alert
                let nonUTF8401 = try await self.runRefresh(
                    provider: .zai,
                    configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 401, body: Data([0xFF, 0xFE, 0x80]))
                    })
                #expect(nonUTF8401.alerts == 1)
                #expect(nonUTF8401.usage == nil)
                #expect(nonUTF8401.error?.contains("HTTP 401") == true)

                // 3. z.ai quota HTTP 200 with UTF-16 JSON -> 0 alerts + decoded snapshot
                let utf16Data = try #require(Self.zaiQuotaJSON.data(using: .utf16))
                let utf16Success = try await self.runRefresh(
                    provider: .zai,
                    configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                    handler: { request in
                        if request.url?.path.contains("quota/limit") == true {
                            return Self.httpResponse(for: request, statusCode: 200, body: utf16Data)
                        }
                        return Self.httpResponse(for: request, statusCode: 200, body: Data("{}".utf8))
                    })
                #expect(utf16Success.alerts == 0)
                #expect(utf16Success.error == nil)
                #expect(utf16Success.usage?.primary?.usedPercent == 42)

                // 4. z.ai quota HTTP 403 -> 0 alerts + terminal error
                let forbidden = try await self.runRefresh(
                    provider: .zai,
                    configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 403, body: Data())
                    })
                #expect(forbidden.alerts == 0)
                #expect(forbidden.usage == nil)
                #expect(forbidden.error?.contains("HTTP 403") == true)

                // 5. z.ai quota HTTP 500 -> 0 alerts + terminal error
                let serverError = try await self.runRefresh(
                    provider: .zai,
                    configureSettings: { $0.zaiAPIToken = "fixture-zai-key" },
                    handler: { request in
                        Self.httpResponse(for: request, statusCode: 500, body: Data())
                    })
                #expect(serverError.alerts == 0)
                #expect(serverError.usage == nil)
                #expect(serverError.error?.contains("HTTP 500") == true)
            }
        }

        fileprivate func withIsolatedCookieCache<T>(_ operation: (URL) async throws -> T) async rethrows -> T {
            try await KeychainCacheStore.withServiceOverrideForTesting(
                "credential-refresh-integration-tests-\(UUID().uuidString)",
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

        fileprivate func withIsolatedCookieCache<T>(_ operation: () async throws -> T) async rethrows -> T {
            try await self.withIsolatedCookieCache { _ in
                try await operation()
            }
        }

        fileprivate func runRefresh(
            provider: UsageProvider,
            env: [String: String] = [:],
            configureSettings: (SettingsStore) -> Void = { _ in },
            handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) async throws -> RefreshOutcome
        {
            var previousEnv: [String: String?] = [:]
            for (key, value) in env {
                previousEnv[key] = getenv(key).map { String(cString: $0) }
                setenv(key, value, 1)
            }
            defer {
                for (key, previous) in previousEnv {
                    if let previous {
                        setenv(key, previous, 1)
                    } else {
                        unsetenv(key)
                    }
                }
            }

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
                CredentialRefreshStubURLProtocol.resetRequests()
            }
            CredentialRefreshStubURLProtocol.resetRequests()
            CredentialRefreshStubURLProtocol.handler = handler
            await store.refreshProvider(provider, allowDisabled: true)
            return RefreshOutcome(
                alerts: posted,
                usage: store.snapshot(for: provider.instanceID),
                error: store.error(for: provider),
                requests: CredentialRefreshStubURLProtocol.recordedRequests())
        }

        fileprivate nonisolated static func httpResponse(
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

        fileprivate nonisolated static let miniMaxQuotaJSON = """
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

        private nonisolated static let zaiQuotaJSON = """
        {
          "code": 200,
          "success": true,
          "data": {
            "limits": [
              { "type": "TOKENS_LIMIT", "unit": 5, "number": 300, "percentage": 42,
                "usage": 1000, "remaining": 580, "nextResetTime": 1756000000 }
            ]
          }
        }
        """
    }
}

@MainActor
extension CredentialNotificationTests.RefreshIntegrationTests {
    @Test
    func `MiniMax refresh keeps page quota on enrichment failure and preserves outage fallbacks`() async throws {
        try await self.withIsolatedCookieCache {
            defer { CookieHeaderCache.clear(provider: .minimax) }

            let nullData1004 = Data(#"{"base_resp":{"status_code":1004},"data":null}"#.utf8)

            // 1. Coding Plan HTML yields usable 75% quota + remains primary 1004 null-data + remaining 404 ->
            // keeps 75% page snapshot with 0 alerts
            let html75 = """
            <script id="__NEXT_DATA__">{"modelRemains":[{"current_interval_total_count":100,\
            "current_interval_usage_count":25}],"currentSubscribeTitle":"Max"}</script>
            """
            let htmlKeptOnEnrichment = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .chinaMainland
                    $0.minimaxCookieSource = .manual
                    $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-html"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path == "/console/usage" {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(html75.utf8),
                            headers: ["Content-Type": "text/html"])
                    }
                    if path == "/backend/account/token_plan/remains_percent" {
                        return Self.httpResponse(for: request, statusCode: 200, body: nullData1004)
                    }
                    if path.contains("remains") {
                        return Self.httpResponse(for: request, statusCode: 404, body: Data("{}".utf8))
                    }
                    return Self.httpResponse(
                        for: request,
                        statusCode: 200,
                        body: Data(#"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#.utf8))
                })
            #expect(htmlKeptOnEnrichment.alerts == 0)
            #expect(htmlKeptOnEnrichment.usage?.primary?.usedPercent == 75)
            #expect(htmlKeptOnEnrichment.error == nil)

            // 2. Auto mode China API token-plan 401 + legacy 503/DNS + working web session -> web quota, 0 alerts
            for useServerError in [true, false] {
                let chinaAutoFallback = try await self.runRefresh(
                    provider: .minimax,
                    configureSettings: {
                        $0.minimaxAPIRegion = .chinaMainland
                        $0.minimaxAPIToken = "sk-cp-fixture"
                        $0.minimaxCookieSource = .manual
                        $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-web"
                    },
                    handler: { request in
                        if request.url?.host == "api.minimaxi.com" {
                            if request.url?.path == "/v1/token_plan/remains" {
                                return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                            }
                            if useServerError {
                                return Self.httpResponse(for: request, statusCode: 503, body: Data("{}".utf8))
                            }
                            throw URLError(.cannotFindHost)
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(Self.miniMaxQuotaJSON.utf8))
                    })
                #expect(chinaAutoFallback.alerts == 0)
                #expect(chinaAutoFallback.usage?.primary != nil)
                #expect(chinaAutoFallback.error == nil)
            }

            // 3. Global token-plan 401 + Global legacy 503 + China 401/401 (browser fallback OFF) -> 0 alerts
            let globalLegacyOutageChina401 = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxAPIToken = "sk-cp-fixture"
                    $0.minimaxCookieSource = .off
                },
                handler: { request in
                    if request.url?.host == "api.minimax.io",
                       request.url?.path == "/v1/api/openplatform/coding_plan/remains"
                    {
                        return Self.httpResponse(for: request, statusCode: 503, body: Data("{}".utf8))
                    }
                    return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(globalLegacyOutageChina401.alerts == 0)
            #expect(globalLegacyOutageChina401.usage == nil)
            #expect(globalLegacyOutageChina401.error?.contains("HTTP 503") == true)

            // 4. China web quota primary timeout + legacy 401 -> 0 alerts
            let chinaWebTimeoutThen401 = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .chinaMainland
                    $0.minimaxCookieSource = .manual
                    $0.minimaxCookieHeader = "Cookie: HERTZ-SESSION=valid-session"
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path == "/console/usage" {
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data("<html></html>".utf8),
                            headers: ["Content-Type": "text/html"])
                    }
                    if path == "/backend/account/token_plan/remains_percent" {
                        throw URLError(.timedOut)
                    }
                    return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            #expect(chinaWebTimeoutThen401.alerts == 0)
            #expect(chinaWebTimeoutThen401.usage == nil)
            #expect(chinaWebTimeoutThen401.error != nil)
        }
    }

    @Test
    func `MiniMax refresh keeps China retry and browser recovery on HTTP 200 decodable plan denials`() async throws {
        let planDenialBody = Data("""
        {"base_resp":{"status_code":403,\
        "status_msg":"Cookie-authenticated accounts cannot access this Coding Plan"},"data":{}}
        """.utf8)
        try await self.withIsolatedCookieCache {
            defer { CookieHeaderCache.clear(provider: .minimax) }

            // 1. Default Global API plan denial -> Global legacy 404 -> China 200 quota -> quota, 0 alerts.
            let chinaRecovered = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxAPIToken = "sk-cp-fixture"
                    $0.minimaxCookieSource = .off
                },
                handler: { request in
                    if request.url?.host == "api.minimax.io" {
                        if request.url?.path == "/v1/token_plan/remains" {
                            return Self.httpResponse(for: request, statusCode: 200, body: planDenialBody)
                        }
                        return Self.httpResponse(for: request, statusCode: 404, body: Data("{}".utf8))
                    }
                    return Self.httpResponse(
                        for: request,
                        statusCode: 200,
                        body: Data(Self.miniMaxQuotaJSON.utf8))
                })
            #expect(chinaRecovered.alerts == 0)
            #expect(chinaRecovered.usage?.primary != nil)
            #expect(chinaRecovered.error == nil)
            #expect(chinaRecovered.requests.map { "\($0.url?.host ?? "")\($0.url?.path ?? "")" } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
            ])

            // 2. Global plan denial + legacy 404 + China plan denial + China legacy 404 -> non-auth, 0 alerts.
            let chinaExhausted = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxAPIToken = "sk-cp-fixture"
                    $0.minimaxCookieSource = .off
                },
                handler: { request in
                    if request.url?.path == "/v1/token_plan/remains" {
                        return Self.httpResponse(for: request, statusCode: 200, body: planDenialBody)
                    }
                    return Self.httpResponse(for: request, statusCode: 404, body: Data("{}".utf8))
                })
            #expect(chinaExhausted.alerts == 0)
            #expect(chinaExhausted.usage == nil)
            #expect(chinaExhausted.error?.contains("Coding Plan") == true)
            #expect(chinaExhausted.requests.map { "\($0.url?.host ?? "")\($0.url?.path ?? "")" } == [
                "api.minimax.io/v1/token_plan/remains",
                "api.minimax.io/v1/api/openplatform/coding_plan/remains",
                "api.minimaxi.com/v1/token_plan/remains",
                "api.minimaxi.com/v1/api/openplatform/coding_plan/remains",
            ])

            // 3. Cached web session HTTP 200 decodable plan denial with bearer -> cookie-only retry succeeds, 0 alerts.
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=stale-bearer",
                sourceLabel: "Safari")
            let cookieRetryRecovered = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxCookieSource = .auto
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.contains("coding-plan") || path.contains("coding_plan") {
                        if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-bearer" {
                            return Self.httpResponse(for: request, statusCode: 200, body: planDenialBody)
                        }
                        return Self.httpResponse(
                            for: request,
                            statusCode: 200,
                            body: Data(Self.miniMaxQuotaJSON.utf8))
                    }
                    return Self.httpResponse(
                        for: request,
                        statusCode: 200,
                        body: Data(#"{"base_resp":{"status_code":0},"total_cnt":0,"charge_records":[]}"#.utf8))
                })
            #expect(cookieRetryRecovered.alerts == 0)
            #expect(cookieRetryRecovered.usage?.primary != nil)
            #expect(cookieRetryRecovered.error == nil)
            let quotaAuthHeaders = cookieRetryRecovered.requests
                .filter {
                    let path = $0.url?.path ?? ""
                    return path.contains("coding-plan") || path.contains("coding_plan")
                }
                .map { $0.value(forHTTPHeaderField: "Authorization") }
            #expect(quotaAuthHeaders == ["Bearer stale-bearer", nil, nil])

            // 4. Cached web session HTTP 200 decodable plan denial on all attempts -> non-auth, 0 alerts.
            CookieHeaderCache.store(
                provider: .minimax,
                cookieHeader: "HERTZ-SESSION=denied-everywhere",
                sourceLabel: "Safari")
            let cookieRetryExhausted = try await self.runRefresh(
                provider: .minimax,
                configureSettings: {
                    $0.minimaxAPIRegion = .global
                    $0.minimaxCookieSource = .auto
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 200, body: planDenialBody)
                })
            #expect(cookieRetryExhausted.alerts == 0)
            #expect(cookieRetryExhausted.usage == nil)
            #expect(cookieRetryExhausted.error?.contains("Coding Plan") == true)
            let exhaustedQuotaAuthHeaders = cookieRetryExhausted.requests
                .filter {
                    let path = $0.url?.path ?? ""
                    return path.contains("coding-plan") || path.contains("coding_plan")
                }
                .map { $0.value(forHTTPHeaderField: "Authorization") }
            #expect(exhaustedQuotaAuthHeaders.contains("Bearer denied-everywhere"))
            #expect(exhaustedQuotaAuthHeaders.contains(nil))
        }
    }

    @Test
    func `StepFun refresh preserves refresh outage after env backup token 401`() async throws {
        try await self.withIsolatedCookieCache {
            // 1. Cached quota 401 -> RefreshToken timeout -> backup quota 401 -> 0 alerts
            var backupTimeoutScope: CookieHeaderCache.Scope?
            let backupTimeout = try await self.runRefresh(
                provider: .stepfun,
                env: ["STEPFUN_TOKEN": "backup-access...backup-refresh"],
                configureSettings: {
                    $0.stepfunCookieSource = .auto
                    let scope = $0.stepfunSettingsSnapshot(tokenOverride: nil).cacheScope
                    backupTimeoutScope = scope
                    CookieHeaderCache.store(
                        provider: .stepfun,
                        scope: scope,
                        cookieHeader: "cached-access...cached-refresh",
                        sourceLabel: "test")
                },
                handler: { request in
                    let path = request.url?.path ?? ""
                    if path.contains("RefreshToken") {
                        throw URLError(.timedOut)
                    }
                    return Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            if let backupTimeoutScope { CookieHeaderCache.clear(provider: .stepfun, scope: backupTimeoutScope) }
            #expect(backupTimeout.alerts == 0)
            #expect(backupTimeout.usage == nil)
            #expect(backupTimeout.error != nil)
            #expect(backupTimeout.requests.map { $0.url?.lastPathComponent ?? "" } == [
                "QueryStepPlanRateLimit",
                "RefreshToken",
                "QueryStepPlanRateLimit",
            ])

            // 2. Cached quota 401 -> RefreshToken confirmed 401 -> backup quota 401 -> 1 alert
            var backupConfirmedScope: CookieHeaderCache.Scope?
            let backupConfirmed401 = try await self.runRefresh(
                provider: .stepfun,
                env: ["STEPFUN_TOKEN": "backup-access...backup-refresh"],
                configureSettings: {
                    $0.stepfunCookieSource = .auto
                    let scope = $0.stepfunSettingsSnapshot(tokenOverride: nil).cacheScope
                    backupConfirmedScope = scope
                    CookieHeaderCache.store(
                        provider: .stepfun,
                        scope: scope,
                        cookieHeader: "cached-access...cached-refresh",
                        sourceLabel: "test")
                },
                handler: { request in
                    Self.httpResponse(for: request, statusCode: 401, body: Data("{}".utf8))
                })
            if let backupConfirmedScope { CookieHeaderCache.clear(provider: .stepfun, scope: backupConfirmedScope) }
            #expect(backupConfirmed401.alerts == 1)
            #expect(backupConfirmed401.usage == nil)
            #expect(backupConfirmed401.error != nil)
            #expect(backupConfirmed401.requests.map { $0.url?.lastPathComponent ?? "" } == [
                "QueryStepPlanRateLimit",
                "RefreshToken",
                "QueryStepPlanRateLimit",
            ])
        }
    }
}

private final class CredentialRefreshStubURLProtocol: URLProtocol {
    private static let _handlerBox = LockIsolated<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)
    private static let _requestsLock = NSLock()
    private nonisolated(unsafe) static var _requests: [URLRequest] = []
    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { Self._handlerBox.value }
        set { Self._handlerBox.setValue(newValue) }
    }

    static func resetRequests() {
        self._requestsLock.withLock { Self._requests = [] }
    }

    static func recordedRequests() -> [URLRequest] {
        self._requestsLock.withLock { Self._requests }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return [
            "api.minimax.io",
            "api.minimaxi.com",
            "platform.minimax.io",
            "www.minimax.io",
            "platform.minimax.cn",
            "www.minimax.cn",
            "platform.minimaxi.com",
            "www.minimaxi.com",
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
        Self._requestsLock.withLock { Self._requests.append(self.request) }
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
