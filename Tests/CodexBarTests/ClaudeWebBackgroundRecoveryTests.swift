import Foundation
import Testing
@testable import CodexBarCore

/// Covers the same background-refresh recovery shape as `OllamaUsageFetcherRetryMappingTests`, applied to
/// `ClaudeWebAPIFetcher.fetchUsageSerialized`: a background refresh must still attempt browser-cookie recovery
/// after a stale cached cookie is invalidated (the gate itself decides whether that read needs an interactive
/// prompt), but must surface the original, more informative cached-auth error — not a generic "no session key
/// found" — when that recovery attempt comes back empty.
@Suite(.serialized)
struct ClaudeWebBackgroundRecoveryTests {
    private static let challengeMessage =
        "claude.ai is behind a Cloudflare challenge, often caused by VPN or datacenter networks. " +
        "Re-authenticating will not help. Switch Claude Usage source to OAuth in Settings " +
        "(Usage credits balance will be unavailable), or try a different network."

    @Test
    func `Cloudflare challenge preserves cached cookie without browser recovery`() async {
        await ClaudeWebTestFixture.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude,
                cookieHeader: "sessionKey=sk-ant-current-token",
                sourceLabel: "Chrome")
            defer { CookieHeaderCache.clear(provider: .claude) }
            let replacement = ClaudeWebAPIFetcher.SessionKeyInfo(
                key: "sk-ant-should-not-import",
                sourceLabel: "Safari",
                cookieCount: 1)

            do {
                _ = try await ClaudeWebSessionKeyImport.$overrideForTesting.withValue(replacement) {
                    try await ClaudeWebTestFixture.withClaudeWebStub { request in
                        let url = try #require(request.url)
                        if url.path == "/api/organizations" {
                            let response = try #require(HTTPURLResponse(
                                url: url,
                                statusCode: 403,
                                httpVersion: "HTTP/1.1",
                                headerFields: ["cf-mitigated": "challenge"]))
                            return (response, Data("challenge".utf8))
                        }
                        return try ClaudeWebTestFixture.response(for: request, setCookie: nil)
                    } operation: {
                        try await ClaudeWebAPIFetcher.fetchUsage(
                            browserDetection: BrowserDetection(cacheTTL: 0))
                    }
                }
                Issue.record("Expected Cloudflare challenge")
            } catch {
                #expect(error.localizedDescription == Self.challengeMessage)
            }

            let cached = CookieHeaderCache.load(provider: .claude)
            #expect(cached != nil)
            #expect(cached?.cookieHeader == "sessionKey=sk-ant-current-token")
            #expect(cached?.sourceLabel == "Chrome")
        }
    }

    @Test(arguments: [ProviderInteraction.background, .userInitiated])
    func `refresh surfaces original auth error when browser recovery finds nothing`(
        interaction: ProviderInteraction) async
    {
        await ClaudeWebTestFixture.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude,
                cookieHeader: "sessionKey=sk-ant-stale-token",
                sourceLabel: "Chrome")
            defer { CookieHeaderCache.clear(provider: .claude) }

            await #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
                try await ProviderInteractionContext.$current.withValue(interaction) {
                    try await ClaudeWebTestFixture.withClaudeWebStub { request in
                        let isStale = request.value(forHTTPHeaderField: "Cookie") ==
                            "sessionKey=sk-ant-stale-token"
                        if request.url?.path == "/api/organizations", isStale {
                            let url = try #require(request.url)
                            return ClaudeWebTestFixture.jsonResponse(
                                url: url,
                                body: "{}",
                                statusCode: 401,
                                setCookie: nil)
                        }
                        return try ClaudeWebTestFixture.response(for: request, setCookie: nil)
                    } operation: {
                        // No `ClaudeWebSessionKeyImport.overrideForTesting` is installed, so browser recovery
                        // finds no candidates — mirroring a real background attempt where no browser yields a
                        // session key.
                        _ = try await ClaudeWebAPIFetcher.fetchUsage(browserDetection: BrowserDetection(cacheTTL: 0))
                    }
                }
            }

            // The stale cache was cleared by the invalidation attempt (matches the Ollama behavior); only the
            // *error surfaced to the caller* is what this test guards.
            if interaction == .background {
                #expect(CookieHeaderCache.load(provider: .claude) == nil)
            }
        }
    }

    @Test
    func `background refresh still recovers when browser cookie read succeeds without a prompt`() async throws {
        try await ClaudeWebTestFixture.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude,
                cookieHeader: "sessionKey=sk-ant-stale-token",
                sourceLabel: "Chrome")
            defer { CookieHeaderCache.clear(provider: .claude) }
            let imported = ClaudeWebAPIFetcher.SessionKeyInfo(
                key: "sk-ant-imported-token",
                sourceLabel: "Safari",
                cookieCount: 1)

            try await ProviderInteractionContext.$current.withValue(.background) {
                try await ClaudeWebSessionKeyImport.$overrideForTesting.withValue(imported) {
                    try await ClaudeWebTestFixture.withClaudeWebStub { request in
                        let isStale = request.value(forHTTPHeaderField: "Cookie") ==
                            "sessionKey=sk-ant-stale-token"
                        if request.url?.path == "/api/organizations", isStale {
                            let url = try #require(request.url)
                            return ClaudeWebTestFixture.jsonResponse(
                                url: url,
                                body: "{}",
                                statusCode: 401,
                                setCookie: nil)
                        }
                        return try ClaudeWebTestFixture.response(for: request, setCookie: nil)
                    } operation: {
                        let usage = try await ClaudeWebAPIFetcher.fetchUsage(
                            browserDetection: BrowserDetection(cacheTTL: 0))
                        #expect(usage.sessionPercentUsed == 11)
                    }
                }
            }

            let cached = try #require(CookieHeaderCache.load(provider: .claude))
            #expect(cached.cookieHeader == "sessionKey=sk-ant-imported-token")
            #expect(cached.sourceLabel == "Safari")
        }
    }

    enum RecoveredRequestFailure: CaseIterable, Sendable {
        case timeout, unavailable, challenge, cancelled
    }

    @Test(arguments: RecoveredRequestFailure.allCases)
    func `recovered session failures are not replaced by stale cookie auth errors`(
        _ failure: RecoveredRequestFailure) async
    {
        await ClaudeWebTestFixture.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude,
                cookieHeader: "sessionKey=sk-ant-stale-token",
                sourceLabel: "Chrome")
            defer { CookieHeaderCache.clear(provider: .claude) }
            let imported = ClaudeWebAPIFetcher.SessionKeyInfo(
                key: "sk-ant-imported-token",
                sourceLabel: "Safari",
                cookieCount: 1)
            let requests = LockIsolated<[String]>([])

            do {
                _ = try await ProviderInteractionContext.$current.withValue(.background) {
                    try await ClaudeWebSessionKeyImport.$overrideForTesting.withValue(imported) {
                        try await ClaudeWebTestFixture.withClaudeWebStub { request in
                            let url = try #require(request.url)
                            #expect(url.path == "/api/organizations")
                            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                            requests.setValue(requests.value + [cookie])
                            if cookie == "sessionKey=sk-ant-stale-token" {
                                return ClaudeWebTestFixture.jsonResponse(
                                    url: url,
                                    body: "{}",
                                    statusCode: 401,
                                    setCookie: nil)
                            }
                            #expect(cookie == "sessionKey=sk-ant-imported-token")
                            switch failure {
                            case .timeout: throw URLError(.timedOut)
                            case .cancelled: throw URLError(.cancelled)
                            case .unavailable:
                                return ClaudeWebTestFixture.jsonResponse(
                                    url: url,
                                    body: "{}",
                                    statusCode: 503,
                                    setCookie: nil)
                            case .challenge:
                                let response = try #require(HTTPURLResponse(
                                    url: url,
                                    statusCode: 403,
                                    httpVersion: nil,
                                    headerFields: ["cf-mitigated": "challenge"]))
                                return (response, Data("challenge".utf8))
                            }
                        } operation: {
                            try await ClaudeWebAPIFetcher.fetchUsage(browserDetection: BrowserDetection(cacheTTL: 0))
                        }
                    }
                }
                Issue.record("Expected recovered request to fail")
            } catch {
                switch failure {
                case .timeout: #expect((error as? URLError)?.code == .timedOut)
                case .cancelled: #expect((error as? URLError)?.code == .cancelled)
                case .challenge: #expect(error.localizedDescription == Self.challengeMessage)
                case .unavailable:
                    if case let .serverError(code) = error as? ClaudeWebAPIFetcher.FetchError {
                        #expect(code == 503)
                    } else {
                        Issue.record("Expected the recovered request's server error")
                    }
                }
            }
            #expect(requests.value == [
                "sessionKey=sk-ant-stale-token",
                "sessionKey=sk-ant-imported-token",
            ])
        }
    }

    @Test(arguments: [ProviderRuntime.app, .cli])
    func `desktop cookie refresh follows account switches without borrowing or replacing browser cache`(
        runtime: ProviderRuntime) async throws
    {
        try await ClaudeWebTestFixture.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude, cookieHeader: "sessionKey=sk-ant-browser", sourceLabel: "Chrome")
            defer { CookieHeaderCache.clear(provider: .claude) }
            let detection = BrowserDetection(cacheTTL: 0)
            let context = ProviderFetchContext(
                runtime: runtime,
                sourceMode: .web,
                includeCredits: false,
                webTimeout: 10,
                webDebugDumpHTML: false,
                verbose: false,
                env: [:],
                settings: .make(claude: .init(
                    usageDataSource: .web,
                    webExtrasEnabled: false,
                    cookieSource: .auto,
                    manualCookieHeader: nil,
                    desktopCookiesEnabled: true)),
                fetcher: UsageFetcher(environment: [:]),
                claudeFetcher: ClaudeUsageFetcher(browserDetection: detection),
                browserDetection: detection)
            for token in ["sk-ant-desktop-first", "sk-ant-desktop-second"] {
                let session = ClaudeWebAPIFetcher.SessionKeyInfo(
                    key: token, sourceLabel: "Claude desktop app Claude", cookieCount: 1)
                try await ClaudeWebSessionKeyImport.$overrideForTesting.withValue(session) {
                    try await ClaudeWebTestFixture.withClaudeWebStub { request in
                        #expect(request.value(forHTTPHeaderField: "Cookie") == "sessionKey=\(token)")
                        return try ClaudeWebTestFixture.response(for: request, setCookie: nil)
                    } operation: {
                        let result = try await ClaudeWebFetchStrategy(browserDetection: detection).fetch(context)
                        #expect(result.usage.primary?.usedPercent == 11)
                    }
                }
            }
            #expect(CookieHeaderCache.load(provider: .claude)?.cookieHeader == "sessionKey=sk-ant-browser")
        }
    }

    @Test
    func `missing desktop session cannot use a valid cached browser account`() async throws {
        try await ClaudeWebTestFixture.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude, cookieHeader: "sessionKey=sk-ant-browser", sourceLabel: "Chrome")
            defer { CookieHeaderCache.clear(provider: .claude) }
            try await ClaudeWebSessionKeyImport.$desktopApp.withValue(true) {
                #expect(!ClaudeWebAPIFetcher.hasSessionKey(browserDetection: BrowserDetection(cacheTTL: 0)))
                try await ClaudeWebTestFixture.withClaudeWebStub { _ in
                    Issue.record("Missing desktop cookies must not send a request with the browser credential")
                    throw URLError(.badServerResponse)
                } operation: {
                    await #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
                        _ = try await ClaudeWebAPIFetcher.fetchUsage(browserDetection: BrowserDetection(cacheTTL: 0))
                    }
                }
            }
        }
    }
}
