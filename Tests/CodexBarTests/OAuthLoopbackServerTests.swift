import Foundation
import Network
import Testing
@testable import CodexBar

struct OAuthLoopbackServerTests {
    @Test
    func `root redirect has no trailing slash and the callback path keeps its suffix`() {
        let root = OAuthLoopbackServer.redirectURL(port: 53682, callbackPath: "/")
        #expect(root?.absoluteString == "http://127.0.0.1:53682")
        let callback = OAuthLoopbackServer.redirectURL(port: 53682, callbackPath: "/callback")
        #expect(callback?.absoluteString == "http://127.0.0.1:53682/callback")
    }

    @Test
    func `success response ends its headers with a blank line and sends the whole page`() throws {
        let response = OAuthLoopbackServer.httpResponse(
            for: OAuthLoopbackCallback(code: "abc", returnedState: "xyz", error: nil))
        let text = try #require(String(data: response, encoding: .utf8))
        let separator = try #require(text.range(of: "\r\n\r\n"))
        let head = String(text[..<separator.lowerBound])
        let body = String(text[separator.upperBound...])
        #expect(head.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(head.contains("Content-Length: \(Data(body.utf8).count)"))
        #expect(body.hasPrefix("<!doctype html>"))
        #expect(body.hasSuffix("</html>"))
    }

    @Test
    func `failed callback gets a 400 page with a well formed header`() throws {
        let response = OAuthLoopbackServer.httpResponse(
            for: OAuthLoopbackCallback(code: nil, returnedState: "xyz", error: "access_denied"))
        let text = try #require(String(data: response, encoding: .utf8))
        #expect(text.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(text.contains("\r\n\r\n<!doctype html>"))
    }

    @Test
    func `state mismatch gets a 400 page even with a code`() throws {
        let response = OAuthLoopbackServer.httpResponse(
            for: OAuthLoopbackCallback(code: "abc", returnedState: "other", error: nil, stateMismatch: true))
        let text = try #require(String(data: response, encoding: .utf8))
        #expect(text.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
    }

    @Test
    func `root callback accepts code and state`() {
        let callback = OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /?code=abc&state=xyz HTTP/1.1"),
            expectedPath: "/",
            expectedState: "xyz")
        #expect(callback == OAuthLoopbackCallback(code: "abc", returnedState: "xyz", error: nil))
    }

    @Test
    func `callback path accepts code and state`() {
        let callback = OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /callback?code=abc&state=xyz HTTP/1.1"),
            expectedPath: "/callback",
            expectedState: "xyz")
        #expect(callback == OAuthLoopbackCallback(code: "abc", returnedState: "xyz", error: nil))
    }

    @Test
    func `error parameter is returned unchanged`() {
        let callback = OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /?error=access_denied&state=xyz HTTP/1.1"),
            expectedPath: "/",
            expectedState: "xyz")
        #expect(callback == OAuthLoopbackCallback(code: nil, returnedState: "xyz", error: "access_denied"))
    }

    @Test
    func `missing code leaves the callback empty`() {
        let callback = OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /?state=xyz HTTP/1.1"),
            expectedPath: "/",
            expectedState: "xyz")
        #expect(callback == OAuthLoopbackCallback(code: nil, returnedState: "xyz", error: nil))
    }

    @Test
    func `state mismatch is reported for both callback paths`() {
        for path in ["/", "/callback"] {
            let target = path == "/" ? "/?code=abc&state=other" : "/callback?code=abc&state=other"
            let callback = OAuthLoopbackServer.parseCallback(
                request: Self.request("GET \(target) HTTP/1.1"),
                expectedPath: path,
                expectedState: "xyz")
            #expect(callback == OAuthLoopbackCallback(
                code: "abc",
                returnedState: "other",
                error: nil,
                stateMismatch: true))
        }
    }

    @Test
    func `wrong path and unparseable requests are ignored`() {
        #expect(OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /callback?code=abc&state=xyz HTTP/1.1"),
            expectedPath: "/",
            expectedState: "xyz") == nil)
        #expect(OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /?code=abc&state=xyz HTTP/1.1"),
            expectedPath: "/callback",
            expectedState: "xyz") == nil)
        #expect(OAuthLoopbackServer.parseCallback(
            request: Self.request("GET /favicon.ico HTTP/1.1"),
            expectedPath: "/",
            expectedState: "xyz") == nil)
        #expect(OAuthLoopbackServer.parseCallback(
            request: Data("garbage".utf8),
            expectedPath: "/",
            expectedState: "xyz") == nil)
        #expect(OAuthLoopbackServer.parseCallback(
            request: Data([0xFF, 0xFE]),
            expectedPath: "/",
            expectedState: "xyz") == nil)
    }

    @Test
    func `listener is pinned to the IPv4 loopback address`() throws {
        let port = try #require(NWEndpoint.Port(rawValue: 53682))
        let parameters = OAuthLoopbackServer.listenerParameters(port: port)
        guard case let .hostPort(host, boundPort) = parameters.requiredLocalEndpoint else {
            Issue.record("Expected a host/port endpoint, got \(String(describing: parameters.requiredLocalEndpoint))")
            return
        }
        #expect(host == .ipv4(.loopback))
        #expect(boundPort == port)
    }

    @Test
    func `probes and other paths are ignored until the real callback arrives`() async throws {
        let server = OAuthLoopbackServer(expectedState: "xyz", callbackPath: "/callback")
        defer { server.stop() }
        let redirectURL = try await server.start()
        #expect(redirectURL.host == "127.0.0.1")
        let port = try #require(redirectURL.port)

        // Preconnect socket that never sends a request, then a favicon probe, then the redirect.
        let browser = Task {
            let empty = try await LoopbackClient.exchange(port: port, request: Data())
            let favicon = try await LoopbackClient.exchange(
                port: port,
                request: Self.request("GET /favicon.ico HTTP/1.1"))
            let real = try await LoopbackClient.exchange(
                port: port,
                request: Self.request("GET /callback?code=abc&state=xyz HTTP/1.1"))
            return (empty, favicon, real)
        }
        let callback = try await OAuthLoopbackLogin.awaitCallback(
            server: server,
            authURL: redirectURL,
            timeout: 10,
            openURL: { _ in true })
        let (empty, favicon, real) = try await browser.value

        #expect(callback == OAuthLoopbackCallback(code: "abc", returnedState: "xyz", error: nil))
        #expect(empty.isEmpty)
        #expect(favicon.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(real.hasPrefix("HTTP/1.1 200 OK\r\n"))
    }

    @Test
    func `an empty connection does not complete the wait`() async throws {
        let server = OAuthLoopbackServer(expectedState: "xyz", callbackPath: "/")
        defer { server.stop() }
        let redirectURL = try await server.start()
        let port = try #require(redirectURL.port)

        await #expect(throws: OAuthLoopbackLoginError.timedOut) {
            try await OAuthLoopbackLogin.awaitCallback(
                server: server,
                authURL: redirectURL,
                timeout: 1,
                openURL: { _ in
                    _ = try? await LoopbackClient.exchange(port: port, request: Data())
                    return true
                })
        }
    }

    @Test
    func `browser launch failure reports the authorization URL`() async throws {
        let server = OAuthLoopbackServer(expectedState: "xyz", callbackPath: "/")
        defer { server.stop() }
        let authURL = try #require(URL(string: "https://example.com/authorize?state=xyz"))

        await #expect(throws: OAuthLoopbackLoginError.launchFailed(authURL.absoluteString)) {
            try await OAuthLoopbackLogin.awaitCallback(
                server: server,
                authURL: authURL,
                timeout: 10,
                openURL: { _ in false })
        }
    }

    @Test
    func `cancelling the login task ends the wait`() async throws {
        let server = OAuthLoopbackServer(expectedState: "xyz", callbackPath: "/")
        defer { server.stop() }
        let redirectURL = try await server.start()

        let task = Task {
            try await OAuthLoopbackLogin.awaitCallback(
                server: server,
                authURL: redirectURL,
                timeout: 30,
                openURL: { _ in true })
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    private static func request(_ line: String) -> Data {
        Data("\(line)\r\nHost: 127.0.0.1\r\n\r\n".utf8)
    }
}

private enum LoopbackClient {
    static func exchange(port: Int, request: Data) async throws -> String {
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else { throw URLError(.badURL) }
        let connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: .tcp)
        let queue = DispatchQueue(label: "codexbar.tests.oauth-loopback-client")
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = LockedFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.set() { continuation.resume() }
                case let .failed(error), let .waiting(error):
                    if resumed.set() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(
                content: request.isEmpty ? nil : request,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
        }

        return try await Self.readAll(connection, accumulated: Data())
    }

    private static func readAll(_ connection: NWConnection, accumulated: Data) async throws -> String {
        let (chunk, isComplete): (Data?, Bool) = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (data, isComplete))
                }
            }
        }
        var buffer = accumulated
        if let chunk { buffer.append(chunk) }
        if isComplete || chunk == nil {
            return String(bytes: buffer, encoding: .utf8) ?? ""
        }
        return try await Self.readAll(connection, accumulated: buffer)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.value else { return false }
        self.value = true
        return true
    }
}
