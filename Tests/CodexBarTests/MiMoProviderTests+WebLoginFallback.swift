import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension MiMoProviderTests {
    @Test(arguments: [
        ("text/html; charset=utf-8", "<html>login</html>"),
        ("text/html", "Please sign in"),
        ("application/json", "  \n<!DOCTYPE html><html>login</html>"),
    ])
    func `fetch usage treats http 200 html response as login required`(
        contentType: String,
        body: String) async throws
    {
        let transport = ProviderHTTPTransportStub { request in
            let url = try #require(request.url)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": contentType])!
            return (Data(body.utf8), response)
        }

        do {
            _ = try await MiMoUsageFetcher.fetchUsage(
                cookieHeader: "userId=123; mimo-mi-st_serviceToken=expired-token",
                environment: ["MIMO_API_URL": "https://mimo.test/api/v1"],
                session: transport)
            Issue.record("Expected HTTP 200 HTML response to require login")
        } catch MiMoUsageError.loginRequired {
            // Expected.
        }
    }

    @Test
    func `parse usage snapshot classifies html as login required and wraps decode errors`() {
        do {
            _ = try MiMoUsageFetcher.parseUsageSnapshot(from: Data("  <html>login</html>".utf8))
            Issue.record("Expected HTML payload to require login")
        } catch MiMoUsageError.loginRequired {
            // Expected.
        } catch {
            Issue.record("Expected MiMoUsageError.loginRequired, got \(error)")
        }

        do {
            _ = try MiMoUsageFetcher.parseUsageSnapshot(from: Data("{not-json".utf8))
            Issue.record("Expected malformed JSON to throw parseFailed")
        } catch let MiMoUsageError.parseFailed(message) {
            #expect(!message.isEmpty)
        } catch {
            Issue.record("Expected MiMoUsageError.parseFailed, got \(error)")
        }
    }

    @Test
    func `mimo web strategy retries imported sessions after html login response`() async throws {
        KeychainCacheStore.setTestStoreForTesting(true)
        defer { KeychainCacheStore.setTestStoreForTesting(false) }
        let registered = URLProtocol.registerClass(MiMoStubURLProtocol.self)
        defer {
            if registered {
                URLProtocol.unregisterClass(MiMoStubURLProtocol.self)
            }
            MiMoStubURLProtocol.handler = nil
            CookieHeaderCache.clear(provider: .mimo)
        }

        CookieHeaderCache.clear(provider: .mimo)

        try await MiMoCookieImporter.withImportSessionsOverrideForTesting { _, _ in
            [
                .init(
                    cookieHeader: "mimo-mi-st_serviceToken=expired-token; userId=111",
                    sourceLabel: "Expired Chrome"),
                .init(
                    cookieHeader: "mimo-mi-st_serviceToken=valid-token; userId=222",
                    sourceLabel: "Active Chrome"),
            ]
        } operation: {
            let lock = NSLock()
            var requestedCookies: [String] = []
            MiMoStubURLProtocol.handler = { request in
                guard let url = request.url else { throw URLError(.badURL) }
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                lock.withLock {
                    requestedCookies.append(cookie)
                }

                if cookie.contains("expired-token") {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "text/html"])!
                    return (response, Data("<html>login</html>".utf8))
                }

                let body = """
                {
                  "code": 0,
                  "message": "",
                  "data": {
                    "balance": "25.51",
                    "currency": "USD"
                  }
                }
                """
                return Self.makeResponse(url: url, body: body)
            }

            let strategy = MiMoWebFetchStrategy()
            let result = try await strategy
                .fetch(self.makeContext(environment: ["MIMO_API_URL": "https://mimo.test/api/v1"]))

            #expect(requestedCookies.contains(where: { $0.contains("expired-token") }))
            #expect(requestedCookies.contains(where: { $0.contains("valid-token") }))
            #expect(result.usage.detailRow(label: "Balance")?.value == "$25.51")
            #expect(CookieHeaderCache.load(provider: .mimo)?.sourceLabel == "Active Chrome")
        }
    }

    @Test
    func `mimo auto mode falls back to local when all web sessions return html login`() async throws {
        KeychainCacheStore.setTestStoreForTesting(true)
        defer { KeychainCacheStore.setTestStoreForTesting(false) }
        let registered = URLProtocol.registerClass(MiMoStubURLProtocol.self)
        defer {
            if registered {
                URLProtocol.unregisterClass(MiMoStubURLProtocol.self)
            }
            MiMoStubURLProtocol.handler = nil
            CookieHeaderCache.clear(provider: .mimo)
        }
        CookieHeaderCache.clear(provider: .mimo)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-html-local-fallback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("usage.json")
        let payload: [String: Any] = [
            "sessions_scanned": 2,
            "windows": [
                "today": ["input": 100, "output": 50, "cache_read": 0, "cache_create": 0],
                "week": ["input": 100, "output": 50, "cache_read": 0, "cache_create": 0],
                "all_time": ["input": 100, "output": 50, "cache_read": 0, "cache_create": 0],
            ],
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: file)

        try await MiMoCookieImporter.withImportSessionsOverrideForTesting { _, _ in
            [
                .init(
                    cookieHeader: "mimo-mi-st_serviceToken=expired-one; userId=111",
                    sourceLabel: "Expired Chrome"),
                .init(
                    cookieHeader: "mimo-mi-st_serviceToken=expired-two; userId=222",
                    sourceLabel: "Expired Safari"),
            ]
        } operation: {
            let lock = NSLock()
            var requestedCookies: [String] = []
            MiMoStubURLProtocol.handler = { request in
                guard let url = request.url else { throw URLError(.badURL) }
                let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
                lock.withLock {
                    requestedCookies.append(cookie)
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/html"])!
                return (response, Data("<html>login</html>".utf8))
            }

            let context = self.makeContext(environment: [
                "MIMO_API_URL": "https://mimo.test/api/v1",
                "MIMO_LOCAL_USAGE_PATH": file.path,
            ])
            let outcome = await MiMoProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
                context: context,
                provider: .mimo)

            #expect(requestedCookies.contains(where: { $0.contains("expired-one") }))
            #expect(requestedCookies.contains(where: { $0.contains("expired-two") }))
            switch outcome.result {
            case let .success(result):
                #expect(result.strategyID == "mimo.local")
                #expect(result.sourceLabel == "local")
                #expect(result.usage.loginMethod(for: .mimo) == "Local · 150 today · 150 week · 150 total · 2 sessions")
            case let .failure(error):
                Issue.record("Expected local MiMo fallback after HTML login responses, got \(error)")
            }
        }
    }

    @Test
    func `mimo auto mode does not fall back to local on malformed json parse failure`() async throws {
        KeychainCacheStore.setTestStoreForTesting(true)
        defer { KeychainCacheStore.setTestStoreForTesting(false) }
        let registered = URLProtocol.registerClass(MiMoStubURLProtocol.self)
        defer {
            if registered {
                URLProtocol.unregisterClass(MiMoStubURLProtocol.self)
            }
            MiMoStubURLProtocol.handler = nil
            CookieHeaderCache.clear(provider: .mimo)
        }
        CookieHeaderCache.clear(provider: .mimo)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-parse-no-fallback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("usage.json")
        let payload: [String: Any] = [
            "sessions_scanned": 2,
            "windows": [
                "today": ["input": 100, "output": 50, "cache_read": 0, "cache_create": 0],
                "week": ["input": 100, "output": 50, "cache_read": 0, "cache_create": 0],
                "all_time": ["input": 100, "output": 50, "cache_read": 0, "cache_create": 0],
            ],
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: file)

        try await MiMoCookieImporter.withImportSessionsOverrideForTesting { _, _ in
            [
                .init(
                    cookieHeader: "mimo-mi-st_serviceToken=broken-json; userId=111",
                    sourceLabel: "Chrome"),
            ]
        } operation: {
            MiMoStubURLProtocol.handler = { request in
                guard let url = request.url else { throw URLError(.badURL) }
                return Self.makeResponse(url: url, body: "{invalid-json")
            }

            let context = self.makeContext(environment: [
                "MIMO_API_URL": "https://mimo.test/api/v1",
                "MIMO_LOCAL_USAGE_PATH": file.path,
            ])
            let outcome = await MiMoProviderDescriptor.descriptor.fetchPlan.fetchOutcome(
                context: context,
                provider: .mimo)

            switch outcome.result {
            case let .success(result):
                Issue.record("Expected parse failure without local fallback, got \(result.strategyID)")
            case let .failure(error):
                guard case .parseFailed = error as? MiMoUsageError else {
                    Issue.record("Expected MiMoUsageError.parseFailed, got \(error)")
                    return
                }
            }
        }
    }
}
