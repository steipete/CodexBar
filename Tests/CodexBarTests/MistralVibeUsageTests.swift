import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(macOS)
import SweetCookieKit
#endif

private final class MistralRequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: URLRequest?

    var request: URLRequest? {
        self.lock.withLock { self.storedRequest }
    }

    func record(_ request: URLRequest) {
        self.lock.withLock { self.storedRequest = request }
    }
}

private final class MistralRequestPathLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPaths: [String] = []

    var paths: [String] {
        self.lock.withLock { self.storedPaths }
    }

    func record(_ request: URLRequest) {
        let host = request.url?.host ?? ""
        let path = request.url?.path ?? ""
        self.lock.withLock {
            self.storedPaths.append("\(host)\(path)")
        }
    }
}

private final class MistralCookieHeaderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storedHeaders: [String] = []

    var headers: [String] {
        self.lock.withLock { self.storedHeaders }
    }

    func record(_ request: URLRequest) {
        self.lock.withLock {
            self.storedHeaders.append(request.value(forHTTPHeaderField: "Cookie") ?? "")
        }
    }
}

struct MistralVibeUsageTests {
    #if os(macOS)
    @Test
    func `cookie importer uses only accepted Mistral domains`() {
        #expect(Set(MistralCookieImporter.cookieDomains) == [
            "mistral.ai",
            "admin.mistral.ai",
            "auth.mistral.ai",
            "console.mistral.ai",
        ])

        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        let query = MistralCookieImporter.cookieQuery(referenceDate: referenceDate)
        #expect(query.domains == MistralCookieImporter.cookieDomains)
        #expect(query.includeExpired == false)
        #expect(query.referenceDate == referenceDate)
        guard case .exact = query.domainMatch else {
            Issue.record("Expected exact Mistral cookie-domain matching")
            return
        }
    }

    @Test
    func `cookie importer surfaces Chrome profile denial as permissionDenied`() throws {
        let detection = BrowserDetection(
            homeDirectory: "/tmp/codexbar-mistral-profile-denied",
            cacheTTL: 60,
            now: Date.init,
            fileExists: { path in path == "/Applications/Google Chrome.app" },
            directoryContents: { _ in nil },
            applicationURLs: { _ in [] },
            profileAccessIssue: { _ in .accessDenied })

        do {
            _ = try KeychainAccessGate.withTaskOverrideForTesting(false) {
                try MistralCookieImporter.sessionCandidates(
                    browserDetection: detection,
                    preferredBrowsers: [.chrome],
                    loadRecords: { _, _, _ in [] })
            }
            Issue.record("Expected permissionDenied error when Chrome profile access is denied")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .permissionDenied)
            #expect(error.message.contains("Cannot read Chrome's profile"))
            #expect(error.message.contains("Files & Folders"))
        }
    }

    @Test
    func `cookie importer surfaces Keychain access denial as permissionDenied`() throws {
        let detection = BrowserDetection(
            homeDirectory: "/tmp/codexbar-mistral-keychain-denied",
            fileExists: { path in
                path == "/Applications/Google Chrome.app"
                    || path == "/tmp/codexbar-mistral-keychain-denied/Library/Application Support/Google/Chrome"
                    || path == "/tmp/codexbar-mistral-keychain-denied/Library/Application Support/Google/Chrome/Default/Cookies"
            },
            directoryContents: { _ in ["Default"] })

        do {
            _ = try KeychainAccessGate.withTaskOverrideForTesting(false) {
                try BrowserCookieAccessGate.withShouldAttemptOverrideForTesting(true) {
                    try MistralCookieImporter.sessionCandidates(
                        browserDetection: detection,
                        preferredBrowsers: [.chrome],
                        loadRecords: { _, _, _ in
                            throw BrowserCookieError.accessDenied(
                                browser: .chrome,
                                details: "Keychain denied")
                        })
                }
            }
            Issue.record("Expected permissionDenied error when Chrome Keychain access is denied")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .permissionDenied)
            #expect(error.message.contains("Chrome cookie access needs Keychain permission"))
        }
    }

    @Test
    func `cookie importer still succeeds when another browser has a valid session after Chrome profile denial`() throws {
        let detection = BrowserDetection(
            homeDirectory: "/tmp/codexbar-mistral-fallback-safari",
            cacheTTL: 60,
            now: Date.init,
            fileExists: { path in path == "/Applications/Google Chrome.app" },
            directoryContents: { _ in nil },
            applicationURLs: { _ in [] },
            profileAccessIssue: { _ in .accessDenied })

        let record = BrowserCookieRecord(
            domain: ".mistral.ai",
            name: "ory_session_test",
            path: "/",
            value: "valid-token",
            expires: Date(timeIntervalSinceNow: 3600),
            isSecure: true,
            isHTTPOnly: true)
        let safariStore = BrowserCookieStore(
            browser: .safari,
            profile: BrowserProfile(id: "safari", name: "Safari"),
            kind: .safari,
            label: "Safari",
            databaseURL: URL(fileURLWithPath: "/tmp/codexbar-mistral-fallback-safari/Cookies.binarycookies"))

        let sessions = try KeychainAccessGate.withTaskOverrideForTesting(false) {
            try MistralCookieImporter.sessionCandidates(
                browserDetection: detection,
                preferredBrowsers: [.chrome, .safari],
                loadRecords: { browser, _, _ in
                    guard browser == .safari else { return [] }
                    return [BrowserCookieStoreRecords(store: safariStore, records: [record])]
                })
        }
        let first = try #require(sessions.first(where: { _ in true }))
        #expect(first.sourceLabel == "Safari")
        #expect(first.cookieHeader.contains("ory_session_test=valid-token"))
    }

    @Test
    func `lazy recovery surfaces later browser profile denial after earlier session is rejected`() async throws {
        let detection = BrowserDetection(
            homeDirectory: "/tmp/codexbar-mistral-lazy-denied",
            cacheTTL: 60,
            now: Date.init,
            fileExists: { path in path == "/Applications/Google Chrome.app" },
            directoryContents: { _ in nil },
            applicationURLs: { _ in [] },
            profileAccessIssue: { _ in .accessDenied })

        let staleRecord = BrowserCookieRecord(
            domain: ".mistral.ai",
            name: "ory_session_safari",
            path: "/",
            value: "expired-token",
            expires: Date(timeIntervalSinceNow: 3600),
            isSecure: true,
            isHTTPOnly: true)
        let safariStore = BrowserCookieStore(
            browser: .safari,
            profile: BrowserProfile(id: "safari", name: "Safari"),
            kind: .safari,
            label: "Safari",
            databaseURL: URL(fileURLWithPath: "/tmp/codexbar-mistral-lazy-denied/Cookies.binarycookies"))

        let transport = ProviderHTTPTransportHandler { request in
            guard let url = request.url else { throw URLError(.badURL) }
            return try (Data(), Self.response(url: url, statusCode: 401))
        }

        let accessFailures = BrowserCookieAccessGate.AccessFailureCollector()
        let sessions = try KeychainAccessGate.withTaskOverrideForTesting(false) {
            try MistralCookieImporter.sessionCandidates(
                browserDetection: detection,
                preferredBrowsers: [.safari, .chrome],
                accessFailures: accessFailures,
                loadRecords: { browser, _, _ in
                    guard browser == .safari else { return [] }
                    return [BrowserCookieStoreRecords(store: safariStore, records: [staleRecord])]
                })
        }

        // Before advancing past Safari, Chrome must not have been probed yet (lazy contract).
        #expect(accessFailures.classifiedError == nil)

        do {
            _ = try await KeychainAccessGate.withTaskOverrideForTesting(false) {
                try await MistralWebFetchStrategy.fetchUsageFromSessions(
                    sessions,
                    timeout: 10,
                    transport: transport,
                    accessFailures: accessFailures)
            }
            Issue.record("Expected permissionDenied error after Safari 401 and Chrome profile denial")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == .permissionDenied)
            #expect(error.message.contains("Cannot read Chrome's profile"))
            #expect(error.message.contains("Files & Folders"))
        }
    }

    @Test
    func `lazy recovery stops after accepted earlier session without probing later denied browser`() async throws {
        let detection = BrowserDetection(
            homeDirectory: "/tmp/codexbar-mistral-lazy-stop",
            cacheTTL: 60,
            now: Date.init,
            fileExists: { path in path == "/Applications/Google Chrome.app" },
            directoryContents: { _ in nil },
            applicationURLs: { _ in [] },
            profileAccessIssue: { _ in .accessDenied })

        let validRecord = BrowserCookieRecord(
            domain: ".mistral.ai",
            name: "ory_session_safari",
            path: "/",
            value: "valid-token",
            expires: Date(timeIntervalSinceNow: 3600),
            isSecure: true,
            isHTTPOnly: true)
        let safariStore = BrowserCookieStore(
            browser: .safari,
            profile: BrowserProfile(id: "safari", name: "Safari"),
            kind: .safari,
            label: "Safari",
            databaseURL: URL(fileURLWithPath: "/tmp/codexbar-mistral-lazy-stop/Cookies.binarycookies"))

        let usageData = Data(Self.billingUsageResponseJSON.utf8)
        let transport = ProviderHTTPTransportHandler { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "admin.mistral.ai", url.path == "/api/billing/v2/usage" {
                return try (usageData, Self.response(url: url, statusCode: 200))
            }
            return try (Data(), Self.response(url: url, statusCode: 404))
        }

        let accessFailures = BrowserCookieAccessGate.AccessFailureCollector()
        let sessions = try KeychainAccessGate.withTaskOverrideForTesting(false) {
            try MistralCookieImporter.sessionCandidates(
                browserDetection: detection,
                preferredBrowsers: [.safari, .chrome],
                accessFailures: accessFailures,
                loadRecords: { browser, _, _ in
                    guard browser == .safari else { return [] }
                    return [BrowserCookieStoreRecords(store: safariStore, records: [validRecord])]
                })
        }

        let (_, session) = try await KeychainAccessGate.withTaskOverrideForTesting(false) {
            try await MistralWebFetchStrategy.fetchUsageFromSessions(
                sessions,
                timeout: 10,
                transport: transport,
                accessFailures: accessFailures)
        }
        #expect(session.sourceLabel == "Safari")
        #expect(accessFailures.classifiedError == nil)
    }

    @Test
    func `tries later browser sessions after invalid credentials`() async throws {
        let headerLog = MistralCookieHeaderLog()
        let usageData = Data(Self.billingUsageResponseJSON.utf8)
        let sessions = try [
            Self.session(cookieName: "ory_session_chrome", value: "stale", sourceLabel: "Chrome"),
            Self.session(cookieName: "ory_session_firefox", value: "stale", sourceLabel: "Firefox"),
            Self.session(cookieName: "ory_session_safari", value: "valid", sourceLabel: "Safari"),
        ]
        let transport = ProviderHTTPTransportHandler { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "admin.mistral.ai", url.path == "/api/billing/v2/usage" {
                headerLog.record(request)
                let cookieHeader = request.value(forHTTPHeaderField: "Cookie") ?? ""
                let statusCode = cookieHeader.contains("ory_session_safari=valid") ? 200 : 401
                return try (usageData, Self.response(url: url, statusCode: statusCode))
            }
            return try (Data(), Self.response(url: url, statusCode: 404))
        }

        let (_, session) = try await MistralWebFetchStrategy.fetchUsageFromSessions(
            sessions,
            timeout: 2,
            transport: transport)

        #expect(session.sourceLabel == "Safari")
        #expect(headerLog.headers == [
            "ory_session_chrome=stale",
            "ory_session_firefox=stale",
            "ory_session_safari=valid",
        ])
    }

    @Test
    func `tries later browser sessions after a login redirect`() async throws {
        let headerLog = MistralCookieHeaderLog()
        let usageData = Data(Self.billingUsageResponseJSON.utf8)
        let sessions = try [
            Self.session(cookieName: "ory_session_cached", value: "expired", sourceLabel: "Chrome"),
            Self.session(cookieName: "ory_session_firefox", value: "valid", sourceLabel: "Firefox"),
        ]
        let transport = ProviderHTTPTransportHandler { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "admin.mistral.ai", url.path == "/api/billing/v2/usage" {
                headerLog.record(request)
                let cookieHeader = request.value(forHTTPHeaderField: "Cookie") ?? ""
                if cookieHeader.contains("ory_session_firefox=valid") {
                    return try (usageData, Self.response(url: url, statusCode: 200))
                }
                return try (Data(), Self.response(url: url, statusCode: 302, location: Self.loginLocation))
            }
            return try (Data(), Self.response(url: url, statusCode: 404))
        }

        let (_, session) = try await MistralWebFetchStrategy.fetchUsageFromSessions(
            sessions,
            timeout: 2,
            transport: transport)

        #expect(session.sourceLabel == "Firefox")
        #expect(headerLog.headers == [
            "ory_session_cached=expired",
            "ory_session_firefox=valid",
        ])
    }
    #endif

    @Test
    func `parses subscription percentage and reset`() throws {
        let data = Data(Self.responseJSON(usagePercentage: 2.8141356666666666).utf8)

        let result = try MistralUsageFetcher.parseVibeUsage(data: data)

        #expect(result.usagePercentage == 2.8141356666666666)
        #expect(result.resetAt == ISO8601DateFormatter().date(from: "2026-07-01T00:00:00Z"))
    }

    @Test
    func `rejects subscription percentages outside rate window range`() {
        let data = Data(Self.responseJSON(usagePercentage: 101).utf8)

        #expect(throws: MistralUsageError.self) {
            try MistralUsageFetcher.parseVibeUsage(data: data)
        }
    }

    @Test
    func `subscription request sends only csrf cookie`() async throws {
        let capture = MistralRequestCapture()
        let data = Data(Self.responseJSON(usagePercentage: 12.5).utf8)
        let transport = ProviderHTTPTransportHandler { request in
            capture.record(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: 200,
                      httpVersion: nil,
                      headerFields: nil)
            else {
                throw URLError(.badURL)
            }
            return (data, response)
        }

        let result = try await MistralUsageFetcher.fetchVibeUsage(
            csrfToken: " csrf-value ",
            timeout: 2,
            transport: transport)
        let request = try #require(capture.request)

        #expect(result.usagePercentage == 12.5)
        #expect(request.url?.host == "console.mistral.ai")
        #expect(request.timeoutInterval == 2)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "csrftoken=csrf-value")
        #expect(request.value(forHTTPHeaderField: "X-CSRFToken") == "csrf-value")
        #expect(request.allHTTPHeaderFields?.values.contains { $0.contains("ory_session") } != true)
    }

    @Test(arguments: ["csrf; ory_session_secret=leak", "csrf\r\nX-Leak: value"])
    func `rejects csrf values that could add cookies or headers`(token: String) async {
        let transport = ProviderHTTPTransportHandler { _ in
            Issue.record("Invalid CSRF token reached the console")
            throw URLError(.badURL)
        }
        await #expect(throws: MistralUsageError.self) {
            try await MistralUsageFetcher.fetchVibeUsage(csrfToken: token, transport: transport)
        }
    }

    private static func fetchWithOptionalFailure(
        failure: @escaping @Sendable (URL) async throws -> (Data, URLResponse)) async throws -> UsageSnapshot
    {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            if url.path == "/api/billing/v2/usage" {
                return try (Data(Self.billingUsageResponseJSON.utf8), Self.response(url: url, statusCode: 200))
            }
            return try await failure(url)
        }
        return try await MistralWebFetchStrategy.fetchUsageWithVibe(
            cookieHeader: "ory_session_fixture=test", csrfToken: "csrf-value", timeout: 30, transport: transport)
    }

    @Test
    func `optional subscription request propagates in flight cancellation`() async {
        let started = AsyncStream<Void>.makeStream(of: Void.self)
        let task = Task {
            defer { started.continuation.finish() }
            return try await Self.fetchWithOptionalFailure { url in
                guard url.host == "console.mistral.ai" else { throw URLError(.cannotConnectToHost) }
                started.continuation.yield(())
                try await Task.sleep(for: .seconds(30))
                throw URLError(.timedOut)
            }
        }

        var iterator = started.stream.makeAsyncIterator()
        let reachedConsole: Void? = await iterator.next()
        #expect(reachedConsole != nil)
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test
    func `optional subscription request ignores ordinary endpoint failures`() async throws {
        let result = try await Self.fetchWithOptionalFailure { _ in throw URLError(.cannotConnectToHost) }
        #expect(result.mistralUsage != nil)
        #expect(result.extraRateWindows == nil)
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func `login redirect from billing usage is invalid credentials`(statusCode: Int) async {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data(), Self.response(url: url, statusCode: statusCode, location: Self.loginLocation))
        }

        await #expect {
            _ = try await MistralUsageFetcher.fetchUsage(
                cookieHeader: "ory_session_x=expired",
                csrfToken: nil,
                timeout: 2,
                transport: transport)
        } throws: { error in
            guard case MistralUsageError.invalidCredentials = error else { return false }
            return true
        }
    }

    @Test(arguments: [
        nil,
        "",
        "not a url \u{0}",
        "/organization/usage",
        "https://admin.mistral.ai/self-service/login/browser",
        "https://auth.mistral.ai/self-service/registration/browser",
        "https://auth.mistral.ai/self-service/loginx",
        "http://auth.mistral.ai/self-service/login/browser",
        "https://auth.mistral.ai.example.com/self-service/login/browser",
    ])
    func `other redirects stay API errors`(location: String?) async {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data(), Self.response(url: url, statusCode: 302, location: location))
        }

        await #expect {
            _ = try await MistralUsageFetcher.fetchUsage(
                cookieHeader: "ory_session_x=expired",
                csrfToken: nil,
                timeout: 2,
                transport: transport)
        } throws: { error in
            if case MistralUsageError.httpStatus(302) = error { return true }
            return false
        }
    }

    @Test
    func `login redirect on the console Vibe request is invalid credentials`() async {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            return try (Data(), Self.response(url: url, statusCode: 302, location: Self.loginLocation))
        }

        await #expect {
            _ = try await MistralUsageFetcher.fetchVibeUsage(
                csrfToken: "csrf-value",
                timeout: 2,
                transport: transport)
        } throws: { error in
            guard case MistralUsageError.invalidCredentials = error else { return false }
            return true
        }
    }

    @Test
    func `optional requests stay best effort after a login redirect`() async throws {
        let result = try await Self.fetchWithOptionalFailure { url in
            try (Data(), Self.response(url: url, statusCode: 302, location: Self.loginLocation))
        }
        #expect(result.mistralUsage != nil)
        #expect(result.mistralUsage?.credits == nil)
        #expect(result.primary == nil)
        #expect(result.extraRateWindows == nil)
    }

    @Test
    func `combined fetch preserves monthly plan when optional credits time out`() async throws {
        let requestLog = MistralRequestPathLog()
        let usageData = Data(Self.billingUsageResponseJSON.utf8)
        let vibeData = Data(Self.responseJSON(usagePercentage: 37).utf8)
        let transport = ProviderHTTPTransportHandler { request in
            requestLog.record(request)
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "admin.mistral.ai", url.path == "/api/billing/v2/usage" {
                let response = try Self.response(url: url, statusCode: 200)
                return (usageData, response)
            }
            if url.host == "console.mistral.ai" {
                let response = try Self.response(url: url, statusCode: 200)
                return (vibeData, response)
            }
            if url.host == "admin.mistral.ai", url.path == "/api/billing/credits" {
                try await Task.sleep(for: .milliseconds(25))
                throw URLError(.timedOut)
            }
            throw URLError(.badURL)
        }

        let snapshot = try await MistralWebFetchStrategy.fetchUsageWithVibe(
            cookieHeader: "ory_session_test=abc; csrftoken=csrf",
            csrfToken: "csrf",
            timeout: 1,
            transport: transport)

        let monthlyPlan = snapshot.extraRateWindows?.first { $0.id == "mistral-monthly-plan" }
        #expect(monthlyPlan?.window.usedPercent == 37)
        #expect(snapshot.mistralUsage?.credits == nil)
        #expect(requestLog.paths == [
            "admin.mistral.ai/api/billing/v2/usage",
            "admin.mistral.ai/subscription",
            "console.mistral.ai/api-ui/trpc/billing.vibeUsage",
            "admin.mistral.ai/api/billing/credits",
        ])
    }

    @Test(arguments: [true, false])
    func `combined fetch preserves billing and credits with partial allowances`(validAPI: Bool) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["budget": [
            "api_budget": ["usage_percentage": 20, "initial_budget": 50, "currency": "EUR"],
            "vibe_budget": ["usage_percentage": "invalid", "initial_budget": 100, "currency": "EUR"],
        ]])
        let json = try #require(String(bytes: data, encoding: .utf8))
        let record = "7:\(json)\n"
        let push = try JSONSerialization.data(withJSONObject: [1, record])
        let encoded = try #require(String(bytes: push, encoding: .utf8))
        let page = validAPI ? "<script>self.__next_f.push(\(encoded))</script>" : "unavailable"
        let log = MistralRequestPathLog()
        let transport = ProviderHTTPTransportHandler { request in
            log.record(request)
            let url = try #require(request.url)
            let body: String
            switch url.path {
            case "/api/billing/v2/usage": body = Self.billingUsageResponseJSON
            case "/subscription": body = page
            case "/api-ui/trpc/billing.vibeUsage": body = Self.responseJSON(usagePercentage: 37)
            case "/api/billing/credits":
                body = #"{"wallet_amount":40,"credit_notes_amount":0,"ongoing_usage_balance":5,"currency":"EUR"}"#
            default: throw URLError(.unsupportedURL)
            }
            return try (Data(body.utf8), Self.response(url: url, statusCode: 200))
        }
        let snapshot = try await MistralWebFetchStrategy.fetchUsageWithVibe(
            cookieHeader: "ory_session_test=abc; csrftoken=csrf", csrfToken: "csrf", timeout: 1, transport: transport)
        #expect(snapshot.primary?.usedPercent == (validAPI ? 20 : nil))
        #expect(snapshot.extraRateWindows?.first { $0.id == "mistral-monthly-plan" }?.window.usedPercent == 37)
        #expect(snapshot.mistralUsage?.credits?.availableAmount == 35)
        #expect(snapshot.mistralUsage?.totalCost != nil)
        #expect(log.paths.count == 4)
    }

    @Test
    func `monthly plan window preserves existing extras`() {
        let existing = NamedRateWindow(
            id: "existing",
            title: "Existing",
            window: RateWindow(usedPercent: 5, windowMinutes: nil, resetsAt: nil, resetDescription: nil))
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            extraRateWindows: [existing],
            updatedAt: Date())

        let updated = MistralWebFetchStrategy.attachVibeWindow(
            to: usage,
            vibeResult: .init(usagePercentage: 25, resetAt: nil))

        #expect(updated.extraRateWindows?.map(\.id) == ["existing", "mistral-monthly-plan"])
        #expect(updated.extraRateWindows?.last?.window.usedPercent == 25)
    }

    // MARK: - consoleCookieHeader allowlist

    @Test
    func `console cookie header contains only csrf when no admin header`() {
        let cookie = MistralUsageFetcher.consoleCookieHeader(csrfToken: "tok", adminCookieHeader: nil)
        #expect(cookie == "csrftoken=tok")
    }

    @Test
    func `console cookie header forwards ory session alongside csrf`() {
        let admin = "csrftoken=tok; ory_session_coolcurranf83m3srkfl=sess123; other_admin=secret"
        let cookie = MistralUsageFetcher.consoleCookieHeader(csrfToken: "tok", adminCookieHeader: admin)
        #expect(cookie == "csrftoken=tok; ory_session_coolcurranf83m3srkfl=sess123")
    }

    @Test
    func `console cookie header excludes non-session admin cookies`() {
        let admin = "csrftoken=tok; session_token=other; admin_secret=x"
        let cookie = MistralUsageFetcher.consoleCookieHeader(csrfToken: "tok", adminCookieHeader: admin)
        #expect(cookie == "csrftoken=tok")
        #expect(!cookie.contains("admin_secret"))
        #expect(!cookie.contains("session_token"))
    }

    @Test
    func `console cookie header forwards multiple ory session cookies`() {
        let admin = "ory_session_a=val1; ory_session_b=val2; unrelated=drop"
        let cookie = MistralUsageFetcher.consoleCookieHeader(csrfToken: "tok", adminCookieHeader: admin)
        #expect(cookie.contains("csrftoken=tok"))
        #expect(cookie.contains("ory_session_a=val1"))
        #expect(cookie.contains("ory_session_b=val2"))
        #expect(!cookie.contains("unrelated"))
    }

    private static func responseJSON(usagePercentage: Double) -> String {
        """
        [{"result":{"data":{"json":{
          "usage_percentage":\(usagePercentage),
          "quota_changed_this_month":false,
          "payg_enabled":false,
          "reset_at":"2026-07-01T00:00:00Z"
        }}}}]
        """
    }

    #if os(macOS)
    private static func session(cookieName: String, value: String, sourceLabel: String) throws
        -> MistralCookieImporter.SessionInfo
    {
        let cookie = try #require(HTTPCookie(properties: [
            .domain: "admin.mistral.ai",
            .path: "/",
            .name: cookieName,
            .value: value,
        ]))
        return MistralCookieImporter.SessionInfo(cookies: [cookie], sourceLabel: sourceLabel)
    }
    #endif

    private static var billingUsageResponseJSON: String {
        """
        {
          "completion": {"models": {}},
          "ocr": {"models": {}},
          "connectors": {"models": {}},
          "libraries_api": {"pages": {"models": {}}, "tokens": {"models": {}}},
          "fine_tuning": {"training": {}, "storage": {}},
          "audio": {"models": {}},
          "vibe_usage": 0.0,
          "date": "2026-02-01T00:00:00Z",
          "previous_month": "2026-01",
          "next_month": "2026-03",
          "start_date": "2026-02-01T00:00:00Z",
          "end_date": "2026-02-28T23:59:59.999Z",
          "currency": "USD",
          "currency_symbol": "$",
          "prices": []
        }
        """
    }

    private static let loginLocation =
        "https://auth.mistral.ai/self-service/login/browser?return_to=https%3A%2F%2Fadmin.mistral.ai%2Fapi"

    private static func response(url: URL, statusCode: Int, location: String? = nil) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: location.map { ["Location": $0] }))
    }
}
