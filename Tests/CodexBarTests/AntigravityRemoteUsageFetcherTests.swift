import Foundation
import Testing
@testable import CodexBarCore

private actor AntigravityCredentialUpdateCapture {
    private var captured: [AntigravityOAuthCredentials] = []

    func append(_ credentials: AntigravityOAuthCredentials) {
        self.captured.append(credentials)
    }

    func values() -> [AntigravityOAuthCredentials] {
        self.captured
    }
}

@Suite(.serialized)
// swiftlint:disable:next type_body_length
struct AntigravityRemoteUsageFetcherTests {
    @Test(arguments: ["matching", "different", "missing-id", "unauthorized"])
    func `saved quota ownership comes from the effective bearer profile`(scenario: String) async throws {
        let credentials = AntigravityOAuthCredentials(
            accessToken: "fixture-access",
            refreshToken: nil,
            expiryDate: nil,
            email: "saved@example.com",
            projectID: "fixture-project")
        let environment = try [
            AntigravityOAuthCredentialsStore.environmentCredentialsKey:
                AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials),
        ]
        let loader = GeminiAPITestHelpers.dataLoader { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access")
            let body: [String: Any]
            switch url.path {
            case "/oauth2/v2/userinfo":
                var profile = ["email": scenario == "different" ? "other@example.com" : "saved@example.com"]
                if scenario != "missing-id" { profile["id"] = "fixture-google-owner" }
                body = profile
            case "/v1internal:loadCodeAssist":
                body = ["paidTier": ["id": "standard-tier"]]
            case "/v1internal:retrieveUserQuotaSummary":
                body = ["groups": [["displayName": "Claude and GPT", "buckets": [
                    ["bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.5],
                    ["bucketId": "3p-5h", "window": "5h", "disabled": true],
                ]]]]
            default:
                throw URLError(.unsupportedURL)
            }
            let status = scenario == "unauthorized" && url == AntigravityOAuthConfig.userInfoURL ? 401 : 200
            return GeminiAPITestHelpers.response(
                url: url.absoluteString, status: status, body: GeminiAPITestHelpers.jsonData(body))
        }
        let fetcher = AntigravityRemoteUsageFetcher(environment: environment, dataLoader: loader)
        if scenario == "unauthorized" {
            await #expect(throws: AntigravityRemoteFetchError.notLoggedIn) {
                _ = try await fetcher.fetch(verifyAccount: true)
            }
        } else if scenario == "different" {
            await #expect(throws: AntigravityStatusProbeError.self) {
                _ = try await fetcher.fetch(verifyAccount: true)
            }
        } else {
            let (snapshot, account) = try await fetcher.fetch(verifyAccount: true)
            let usage = try AntigravityOAuthFetchStrategy.usageSnapshot(from: snapshot, verifiedAccount: account)
            #expect(usage.identity?.widgetAccountOwnerID == (scenario == "matching" ? "fixture-google-owner" : nil))
            #expect(usage.identity?.accountID == nil)
            #expect(usage.primary == nil)
            #expect(usage.extraRateWindows?.contains { $0.usageKnown && $0.window.usedPercent == 50 } == true)
            #expect(usage.extraRateWindows?.contains { !$0.usageKnown && $0.window.windowMinutes == 300 } == true)
        }
    }

    @Test(arguments: ["paid-tier", "paid-tier-id", "five-hour", "weekly", "disabled", "unmeasured"])
    func `remote plan respects paid metadata and measured five hour quotas`(scenario: String) async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            email: "user@example.com",
            projectID: "test-project")
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            let url = try #require(request.url)
            var body: [String: Any]
            switch url.path {
            case "/v1internal:loadCodeAssist":
                body = ["currentTier": ["id": "free-tier", "name": "Free"]]
                if scenario == "paid-tier" {
                    body["paidTier"] = ["id": "g1-pro-tier", "name": "Google AI Pro"]
                    body["planInfo"] = ["planType": "Free"]
                } else if scenario == "paid-tier-id" {
                    body["paidTier"] = ["id": "standard-tier"]
                    body["planInfo"] = ["planType": "Free"]
                }
            case "/v1internal:retrieveUserQuotaSummary":
                var buckets: [[String: Any]] = [[
                    "bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.75,
                ]]
                if scenario != "weekly" {
                    var session: [String: Any] = ["bucketId": "gemini-5h", "window": "5h"]
                    if scenario != "unmeasured" { session["remainingFraction"] = 0.5 }
                    session["disabled"] = scenario == "disabled"
                    buckets.append(session)
                }
                body = ["groups": [["displayName": "Gemini Models", "buckets": buckets]]]
            default:
                throw URLError(.unsupportedURL)
            }
            return GeminiAPITestHelpers.response(
                url: url.absoluteString, status: 200, body: GeminiAPITestHelpers.jsonData(body))
        }
        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1, homeDirectory: env.homeURL.path, dataLoader: dataLoader).fetch()
        let expectedPlan: String? = switch scenario {
        case "paid-tier": "Google AI Pro"
        case "paid-tier-id": "Paid"
        case "five-hour": nil
        default: "Free"
        }
        #expect(snapshot.accountPlan == expectedPlan)
        let usage = try snapshot.toUsageSnapshot()
        #expect(usage.identity?.loginMethod == expectedPlan)
        #expect(snapshot.accountEmail == "user@example.com")
        #expect(usage.extraRateWindows?.first { $0.window.windowMinutes == 10080 }?.window.usedPercent == 25)
    }

    @Test
    func `antigravity supports token accounts for quick account switching`() {
        let support = TokenAccountSupportCatalog.support(for: .antigravity)

        #expect(support?.title == "Google accounts")
        #expect(support?.requiresManualCookieSource == false)
        #expect(TokenAccountSupportCatalog.envOverride(
            for: .antigravity,
            token: "serialized-credentials")?[AntigravityOAuthCredentialsStore.environmentCredentialsKey] ==
            "serialized-credentials")
    }

    @Test
    func `oauth credentials round trip through token account value`() throws {
        let credentials = AntigravityOAuthCredentials(
            accessToken: "access-token",
            refreshToken: "refresh-token",
            expiryDate: Date(timeIntervalSince1970: 1_700_000_000),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com",
            projectID: "project-123",
            clientID: "client-id",
            clientSecret: "client-secret")

        let token = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials)
        let decoded = try #require(AntigravityOAuthCredentialsStore.credentials(fromTokenAccountValue: token))

        #expect(decoded == credentials)
    }

    @Test
    func `remote fetch uses selected token account credentials before shared credentials`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "shared-token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "shared@example.com"),
            email: "shared@example.com")
        let selectedCredentials = AntigravityOAuthCredentials(
            accessToken: "selected-token",
            refreshToken: nil,
            expiryDate: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "selected@example.com"),
            email: "selected@example.com",
            projectID: nil,
            clientID: nil,
            clientSecret: nil)
        let token = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: selectedCredentials)

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer selected-token")

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "free-tier", "name": "free"],
                            "cloudaicompanionProject": "managed-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            environment: [AntigravityOAuthCredentialsStore.environmentCredentialsKey: token],
            dataLoader: dataLoader)
        let snapshot = try await fetcher.fetch()

        #expect(snapshot.accountEmail == "selected@example.com")
    }

    @Test(arguments: ["", "+&=%2B /東京"])
    func `remote fetch refreshes selected token account without mutating shared credentials`(
        suffix: String) async throws
    {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "shared-token",
            refreshToken: "shared-refresh",
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "shared@example.com"),
            email: "shared@example.com",
            clientID: "shared-client-id",
            clientSecret: "shared-client-secret")
        let refreshToken = "selected-refresh\(suffix)"
        let clientID = "selected-client-id\(suffix)"
        let clientSecret = "selected-client-secret\(suffix)"
        let selectedCredentials = AntigravityOAuthCredentials(
            accessToken: "selected-old-token",
            refreshToken: refreshToken,
            expiryDate: Date().addingTimeInterval(-3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "selected-old@example.com"),
            email: "selected-old@example.com",
            projectID: nil,
            clientID: clientID,
            clientSecret: clientSecret)
        let token = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: selectedCredentials)
        let updateCapture = AntigravityCredentialUpdateCapture()

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "oauth2.googleapis.com":
                let body = try #require(request.httpBody)
                #expect(try FormBodyTestSupport.decode(body) == [
                    "client_id": clientID,
                    "client_secret": clientSecret,
                    "refresh_token": refreshToken,
                    "grant_type": "refresh_token",
                ])
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData([
                        "access_token": "selected-new-token",
                        "expires_in": 3600,
                        "id_token": GeminiAPITestHelpers.makeIDToken(email: "selected-new@example.com"),
                    ]))
            case "cloudcode-pa.googleapis.com":
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer selected-new-token")
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "free-tier", "name": "free"],
                            "cloudaicompanionProject": "selected-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            environment: [AntigravityOAuthCredentialsStore.environmentCredentialsKey: token],
            dataLoader: dataLoader,
            credentialsUpdateHandler: { credentials in
                await updateCapture.append(credentials)
            })
        let snapshot = try await fetcher.fetch()
        let shared = try env.readAntigravityCredentials()
        let updatedCredentials = await updateCapture.values()

        #expect(snapshot.accountEmail == "selected-new@example.com")
        #expect(shared["access_token"] as? String == "shared-token")
        #expect(shared["email"] as? String == "shared@example.com")
        #expect(updatedCredentials.last?.accessToken == "selected-new-token")
        #expect(updatedCredentials.last?.projectID == "selected-project-123")
    }

    @Test
    func `remote fetch ignores selected token account project id persistence failure`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        let selectedCredentials = AntigravityOAuthCredentials(
            accessToken: "selected-token",
            refreshToken: nil,
            expiryDate: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "selected@example.com"),
            email: "selected@example.com",
            projectID: nil,
            clientID: nil,
            clientSecret: nil)
        let token = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: selectedCredentials)

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "free-tier", "name": "free"],
                            "cloudaicompanionProject": "selected-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            environment: [AntigravityOAuthCredentialsStore.environmentCredentialsKey: token],
            dataLoader: dataLoader,
            credentialsUpdateHandler: { _ in
                throw CocoaError(.fileWriteUnknown)
            })
        let snapshot = try await fetcher.fetch()

        #expect(snapshot.accountEmail == "selected@example.com")
    }

    @Test
    func `remote fetch rejects invalid selected token account`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "shared-token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "shared@example.com"),
            email: "shared@example.com")

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            environment: [AntigravityOAuthCredentialsStore.environmentCredentialsKey: "not-json"],
            dataLoader: GeminiAPITestHelpers.dataLoader { _ in
                throw URLError(.badServerResponse)
            })

        do {
            _ = try await fetcher.fetch()
            #expect(Bool(false), "Expected selected account decode failure")
        } catch let error as AntigravityRemoteFetchError {
            guard case let .parseFailed(message) = error else {
                #expect(Bool(false), "Unexpected Antigravity error: \(error)")
                return
            }
            #expect(message.contains("selected account"))
        } catch {
            #expect(Bool(false), "Unexpected error: \(error)")
        }
    }

    @Test
    func `remote fetch maps cloud code models into antigravity usage`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@company.com", hostedDomain: "company.com"),
            email: "user@company.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                            "cloudaicompanionProject": "managed-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    let body = try #require(request.httpBody)
                    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    #expect(json["project"] as? String == "managed-project-123")
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
        let snapshot = try await fetcher.fetch()

        #expect(snapshot.accountEmail == "user@company.com")
        #expect(snapshot.accountPlan == "Paid")

        let usage = try snapshot.toUsageSnapshot()
        #expect(usage.primary?.remainingPercent.rounded() == 20)
        #expect(usage.secondary?.remainingPercent.rounded() == 50)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `remote fetch verifies full model quotas with quota endpoint`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                self.lock.lock()
                self.value += 1
                self.lock.unlock()
            }

            func get() -> Int {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.value
            }
        }

        let quotaCalls = Counter()
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistResponse(
                            tierId: "standard-tier",
                            projectId: "managed-project-123"))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "models": [
                                "claude-sonnet-4": [
                                    "displayName": "Claude Sonnet 4",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                                "gemini-2.5-pro": [
                                    "displayName": "Gemini 2.5 Pro",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                                "gemini-2.5-flash": [
                                    "displayName": "Gemini 2.5 Flash",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                            ],
                        ]))
                }
                if url.path == "/v1internal:retrieveUserQuota" {
                    quotaCalls.increment()
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "buckets": [
                                [
                                    "modelId": "claude-sonnet-4",
                                    "resetTime": "2025-01-01T00:00:00Z",
                                ],
                                [
                                    "modelId": "gemini-2.5-pro",
                                    "remainingFraction": 0.6,
                                    "resetTime": "2025-01-01T00:00:00Z",
                                ],
                                [
                                    "modelId": "gemini-2.5-flash",
                                    "remainingFraction": 0.9,
                                    "resetTime": "2025-01-01T00:00:00Z",
                                ],
                            ],
                        ]))
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
            .fetch()
        let usage = try snapshot.toUsageSnapshot()

        #expect(quotaCalls.get() == 1)
        #expect(usage.primary?.remainingPercent == 60.0)
        #expect(usage.secondary?.remainingPercent == 100.0)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `remote fetch ignores full model availability when verification has no quota data`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistResponse(
                            tierId: "standard-tier",
                            projectId: "managed-project-123"))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "models": [
                                "claude-sonnet-4": [
                                    "displayName": "Claude Sonnet 4",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                                "gemini-2.5-pro": [
                                    "displayName": "Gemini 2.5 Pro",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                            ],
                        ]))
                }
                if url.path == "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData(["buckets": []]))
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
            .fetch()

        #expect(snapshot.modelQuotas.isEmpty)
        #expect(snapshot.accountEmail == "user@example.com")
    }

    @Test
    func `remote fetch propagates quota verification server errors`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistResponse(
                            tierId: "standard-tier",
                            projectId: "managed-project-123"))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "models": [
                                "claude-sonnet-4": [
                                    "displayName": "Claude Sonnet 4",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                                "gemini-2.5-pro": [
                                    "displayName": "Gemini 2.5 Pro",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                            ],
                        ]))
                }
                if url.path == "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 503,
                        body: Data("temporary outage".utf8))
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        do {
            _ = try await AntigravityRemoteUsageFetcher(
                timeout: 1,
                homeDirectory: env.homeURL.path,
                dataLoader: dataLoader)
                .fetch()
            Issue.record("Expected quota verification server error")
        } catch let error as AntigravityRemoteFetchError {
            guard case let .apiError(message) = error else {
                Issue.record("Unexpected Antigravity error: \(error)")
                return
            }
            #expect(message.contains("HTTP 503"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func `remote fetch keeps full quotas when verified quota endpoint has fractions`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.loadCodeAssistResponse(
                            tierId: "standard-tier",
                            projectId: "managed-project-123"))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "models": [
                                "claude-sonnet-4": [
                                    "displayName": "Claude Sonnet 4",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                                "gemini-2.5-pro": [
                                    "displayName": "Gemini 2.5 Pro",
                                    "quotaInfo": ["remainingFraction": 1],
                                ],
                            ],
                        ]))
                }
                if url.path == "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "buckets": [
                                [
                                    "modelId": "claude-sonnet-4",
                                    "remainingFraction": 1,
                                    "resetTime": "2025-01-01T00:00:00Z",
                                ],
                                [
                                    "modelId": "gemini-2.5-pro",
                                    "remainingFraction": 1,
                                    "resetTime": "2025-01-01T00:00:00Z",
                                ],
                            ],
                        ]))
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
            .fetch()
        let usage = try snapshot.toUsageSnapshot()

        #expect(usage.primary?.remainingPercent == 100.0)
        #expect(usage.secondary?.remainingPercent == 100.0)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `remote fetch drops full quota rows absent from partial verification`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url else {
                throw URLError(.badURL)
            }
            if url.path == "/v1internal:loadCodeAssist" {
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.loadCodeAssistResponse(
                        tierId: "standard-tier",
                        projectId: "managed-project-123"))
            }
            if url.path == "/v1internal:fetchAvailableModels" {
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData([
                        "models": [
                            "claude-sonnet-4": [
                                "displayName": "Claude Sonnet 4",
                                "quotaInfo": ["remainingFraction": 1],
                            ],
                            "gemini-2.5-pro": [
                                "displayName": "Gemini 2.5 Pro",
                                "quotaInfo": ["remainingFraction": 1],
                            ],
                        ],
                    ]))
            }
            if url.path == "/v1internal:retrieveUserQuota" {
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData([
                        "buckets": [
                            [
                                "modelId": "gemini-2.5-pro",
                                "remainingFraction": 0.5,
                            ],
                        ],
                    ]))
            }
            return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
        }

        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
            .fetch()

        #expect(snapshot.modelQuotas.map(\.modelId) == ["gemini-2.5-pro"])
        #expect(snapshot.modelQuotas.map(\.remainingFraction) == [0.5])
    }

    @Test
    func `remote fetch refreshes expired shared google token`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "old-token",
            refreshToken: "refresh-token",
            expiry: Date().addingTimeInterval(-3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "stale@example.com"),
            email: "stale@example.com",
            clientID: "test-client-id",
            clientSecret: "test-client-secret")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "oauth2.googleapis.com":
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData([
                        "access_token": "new-token",
                        "expires_in": 3600,
                        "id_token": GeminiAPITestHelpers.makeIDToken(email: "refreshed@example.com"),
                    ]))
            case "cloudcode-pa.googleapis.com":
                let auth = request.value(forHTTPHeaderField: "Authorization")
                #expect(auth == "Bearer new-token")
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                            "cloudaicompanionProject": "managed-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 2,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
        let snapshot = try await fetcher.fetch()

        let updated = try env.readAntigravityCredentials()
        #expect(updated["access_token"] as? String == "new-token")
        #expect(snapshot.accountEmail == "refreshed@example.com")
    }

    @Test
    func `remote fetch refreshes nearly expired shared google token`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "old-token",
            refreshToken: "refresh-token",
            expiry: Date().addingTimeInterval(5),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "stale@example.com"),
            email: "stale@example.com",
            clientID: "test-client-id",
            clientSecret: "test-client-secret")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "oauth2.googleapis.com":
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData([
                        "access_token": "new-token",
                        "expires_in": 3600,
                        "id_token": GeminiAPITestHelpers.makeIDToken(email: "refreshed@example.com"),
                    ]))
            case "cloudcode-pa.googleapis.com":
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer new-token")
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                            "cloudaicompanionProject": "managed-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 2,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
        let snapshot = try await fetcher.fetch()

        let updated = try env.readAntigravityCredentials()
        #expect(updated["access_token"] as? String == "new-token")
        #expect(snapshot.accountEmail == "refreshed@example.com")
    }

    @Test
    func `remote refresh requires configured oauth client`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "old-token",
            refreshToken: "refresh-token",
            expiry: Date().addingTimeInterval(-3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: GeminiAPITestHelpers.dataLoader { _ in
                throw URLError(.badServerResponse)
            },
            oauthClientResolver: { nil })

        do {
            _ = try await fetcher.fetch()
            #expect(Bool(false), "Expected missing OAuth client configuration error")
        } catch let error as AntigravityRemoteFetchError {
            guard case let .apiError(message) = error else {
                #expect(Bool(false), "Unexpected Antigravity error: \(error)")
                return
            }
            #expect(message.contains("ANTIGRAVITY_OAUTH_CLIENT_ID"))
        } catch {
            #expect(Bool(false), "Unexpected error: \(error)")
        }
    }

    @Test
    func `remote fetch onboards project before fetching models`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var projects: [String] = []

            func append(_ value: String) {
                self.lock.lock()
                self.projects.append(value)
                self.lock.unlock()
            }

            func last() -> String? {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.projects.last
            }
        }

        let recorder = Recorder()
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                            "allowedTiers": [["id": "standard-tier", "isDefault": true]],
                        ]))
                }
                if url.path == "/v1internal:onboardUser" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "response": [
                                "cloudaicompanionProject": [
                                    "id": "onboarded-project-456",
                                ],
                            ],
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    let body = try #require(request.httpBody)
                    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    if let project = json["project"] as? String {
                        recorder.append(project)
                    }
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
        _ = try await fetcher.fetch()

        #expect(recorder.last() == "onboarded-project-456")
    }

    @Test
    func `remote fetch falls back to retrieve user quota when model endpoint is forbidden`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                self.lock.lock()
                self.value += 1
                self.lock.unlock()
            }

            func get() -> Int {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.value
            }
        }

        let quotaCalls = Counter()
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                            "cloudaicompanionProject": "managed-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 403,
                        body: GeminiAPITestHelpers.jsonData([
                            "error": [
                                "code": 403,
                                "message": "The caller does not have permission",
                                "status": "PERMISSION_DENIED",
                            ],
                        ]))
                }
                if url.path == "/v1internal:retrieveUserQuota" {
                    quotaCalls.increment()
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.sampleQuotaResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
        let snapshot = try await fetcher.fetch()
        let usage = try snapshot.toUsageSnapshot()

        #expect(quotaCalls.get() == 1)
        #expect(usage.primary?.remainingPercent == 60.0)
        #expect(usage.secondary == nil)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `antigravity descriptor advertises oauth mode`() {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .antigravity)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .cli, .oauth, .statusline])
    }

    @Test
    func `remote fetch returns identity when both remote quota endpoints are forbidden`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                            "cloudaicompanionProject": "managed-project-123",
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" || url.path == "/v1internal:retrieveUserQuota" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 403,
                        body: GeminiAPITestHelpers.jsonData([
                            "error": [
                                "code": 403,
                                "message": "The caller does not have permission",
                                "status": "PERMISSION_DENIED",
                            ],
                        ]))
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
            .fetch()
        let usage = try AntigravityOAuthFetchStrategy.usageSnapshot(from: snapshot)

        #expect(snapshot.modelQuotas.isEmpty)
        #expect(snapshot.accountEmail == "user@example.com")
        #expect(snapshot.accountPlan == "Paid")
        #expect(usage.rateLimitsUnavailable(for: .antigravity))
    }

    @Test
    func `remote fetch ignores gemini credentials when antigravity auth is missing`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeCredentials(
            accessToken: "gemini-token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "gemini@example.com"))

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: GeminiAPITestHelpers.dataLoader { _ in
                throw URLError(.badServerResponse)
            })

        await #expect(throws: AntigravityRemoteFetchError.notLoggedIn) {
            try await fetcher.fetch()
        }
    }

    @Test
    func `remote fetch asks for sign in again when the oauth client cannot read consumer quota`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com")

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var paths: [String] = []

            func append(_ value: String) {
                self.lock.lock()
                self.paths.append(value)
                self.lock.unlock()
            }

            func values() -> [String] {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.paths
            }
        }

        let recorder = Recorder()
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url else { throw URLError(.badURL) }
            recorder.append(url.path)
            if url.path == "/v1internal:loadCodeAssist" {
                // Shape Cloud Code returns for a consumer account whose token came from the non-consumer client.
                return GeminiAPITestHelpers.response(
                    url: url.absoluteString,
                    status: 200,
                    body: GeminiAPITestHelpers.jsonData([
                        "allowedTiers": [[
                            "id": "standard-tier",
                            "isDefault": true,
                            "userDefinedCloudaicompanionProject": true,
                        ]],
                        "ineligibleTiers": [[
                            "reasonCode": "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                            "reasonMessage": "Client does not support Google TOS.",
                            "tierId": "free-tier",
                        ]],
                    ]))
            }
            return GeminiAPITestHelpers.response(
                url: url.absoluteString,
                status: 200,
                body: GeminiAPITestHelpers.jsonData([
                    "groups": [[
                        "displayName": "All Models",
                        "buckets": [["bucketId": "gemini-3.1-pro-high", "remainingFraction": 1]],
                    ]],
                ]))
        }

        let fetcher = AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
        await #expect(throws: AntigravityRemoteFetchError.reauthenticationRequired) {
            try await fetcher.fetch()
        }
        #expect(recorder.values() == ["/v1internal:loadCodeAssist"])
        let diagnostic = AntigravityOfflineFetchStrategy().diagnostic(
            forPriorFailure: AntigravityRemoteFetchError.reauthenticationRequired)
        #expect(diagnostic?.contains("Sign in to it again.") == true)
    }

    @Test(arguments: ["stored-project", "returned-project", "current-tier", "other-reason"])
    func `consumer client recovery preserves onboarded and unrelated eligibility responses`(
        caseName: String) async throws
    {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            email: "user@example.com",
            projectID: caseName == "stored-project" ? "saved-project" : nil)
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            let url = try #require(request.url)
            var body: [String: Any]
            switch url.path {
            case "/v1internal:loadCodeAssist":
                body = ["ineligibleTiers": [[
                    "reasonCode": caseName == "other-reason" ? "OTHER_REASON" : "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT",
                ]]]
                if caseName == "returned-project" { body["cloudaicompanionProject"] = "returned-project" }
                if caseName == "current-tier" { body["currentTier"] = ["id": "standard-tier"] }
            case "/v1internal:onboardUser":
                body = ["response": ["cloudaicompanionProject": "onboarded-project"]]
            default:
                body = ["groups": [[
                    "displayName": "All Models",
                    "buckets": [["bucketId": "gemini-3.1-pro-high", "remainingFraction": 0.5]],
                ]]]
            }
            return GeminiAPITestHelpers.response(
                url: url.absoluteString, status: 200, body: GeminiAPITestHelpers.jsonData(body))
        }
        let snapshot = try await AntigravityRemoteUsageFetcher(
            timeout: 1, homeDirectory: env.homeURL.path, dataLoader: dataLoader).fetch()
        #expect(snapshot.hasKnownQuotaSummary)
        #expect(snapshot.accountEmail == "user@example.com")
    }

    @Test
    func `remote fetch prefers stored project id from antigravity credentials`() async throws {
        let env = try GeminiTestEnvironment()
        defer { env.cleanup() }
        try env.writeAntigravityCredentials(
            accessToken: "token",
            refreshToken: nil,
            expiry: Date().addingTimeInterval(3600),
            idToken: GeminiAPITestHelpers.makeIDToken(email: "user@example.com"),
            email: "user@example.com",
            projectID: "stored-project-789")

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var projects: [String] = []

            func append(_ value: String) {
                self.lock.lock()
                self.projects.append(value)
                self.lock.unlock()
            }

            func last() -> String? {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.projects.last
            }
        }

        let recorder = Recorder()
        let dataLoader = GeminiAPITestHelpers.dataLoader { request in
            guard let url = request.url, let host = url.host else {
                throw URLError(.badURL)
            }

            switch host {
            case "cloudcode-pa.googleapis.com":
                if url.path == "/v1internal:loadCodeAssist" {
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: GeminiAPITestHelpers.jsonData([
                            "currentTier": ["id": "standard-tier", "name": "standard"],
                        ]))
                }
                if url.path == "/v1internal:fetchAvailableModels" {
                    let body = try #require(request.httpBody)
                    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    if let project = json["project"] as? String {
                        recorder.append(project)
                    }
                    return GeminiAPITestHelpers.response(
                        url: url.absoluteString,
                        status: 200,
                        body: Self.availableModelsResponse())
                }
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            default:
                return GeminiAPITestHelpers.response(url: url.absoluteString, status: 404, body: Data())
            }
        }

        _ = try await AntigravityRemoteUsageFetcher(
            timeout: 1,
            homeDirectory: env.homeURL.path,
            dataLoader: dataLoader)
            .fetch()

        #expect(recorder.last() == "stored-project-789")
    }

    private static func availableModelsResponse() -> Data {
        GeminiAPITestHelpers.jsonData([
            "models": [
                "claude-sonnet-4": [
                    "displayName": "Claude Sonnet 4",
                    "quotaInfo": [
                        "remainingFraction": 0.5,
                        "resetTime": "2025-01-01T00:00:00Z",
                    ],
                ],
                "gemini-3-pro-low": [
                    "displayName": "Gemini 3 Pro Low",
                    "quotaInfo": [
                        "remainingFraction": 0.8,
                        "resetTime": "2025-01-01T00:00:00Z",
                    ],
                ],
                "gemini-3-flash": [
                    "displayName": "Gemini 3 Flash",
                    "quotaInfo": [
                        "remainingFraction": 0.2,
                        "resetTime": "2025-01-01T00:00:00Z",
                    ],
                ],
                "gemini-3-flash-lite": [
                    "displayName": "Gemini 3 Flash Lite",
                    "quotaInfo": [
                        "remainingFraction": 0.7,
                        "resetTime": "2025-01-01T00:00:00Z",
                    ],
                ],
            ],
        ])
    }
}
