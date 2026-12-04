import Darwin
import Foundation
import Network

enum OAuthLoopbackError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .failed(message):
            message
        }
    }
}

/// The only accept/reject decision for a loopback callback. The browser page and every login
/// runner read this and do not judge the query again.
enum OAuthLoopbackVerdict: Equatable, Sendable {
    case accepted(code: String)
    case rejected(OAuthLoopbackRejection)
}

enum OAuthLoopbackRejection: Equatable, Sendable {
    case missingState
    case mismatchedState
    case providerError(String)
    case missingCode
}

struct OAuthLoopbackCallback: Equatable, Sendable {
    let code: String?
    let returnedState: String?
    let error: String?
    let verdict: OAuthLoopbackVerdict
}

/// Requests for other paths get a 404 instead of ending the wait: browsers also ask for `/favicon.ico`.
final class OAuthLoopbackServer: @unchecked Sendable {
    private let expectedState: String
    private let callbackPath: String
    private let queue = DispatchQueue(label: "codexbar.oauth.loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var readyContinuation: CheckedContinuation<URL, Error>?
    private var callbackContinuation: CheckedContinuation<OAuthLoopbackCallback, Error>?
    private var pendingCallbackResult: Result<OAuthLoopbackCallback, Error>?
    private var completed = false

    init(expectedState: String, callbackPath: String) {
        self.expectedState = expectedState
        self.callbackPath = callbackPath
    }

    static func redirectURL(port: UInt16, callbackPath: String) -> URL? {
        let suffix = callbackPath == "/" ? "" : callbackPath
        return URL(string: "http://127.0.0.1:\(port)\(suffix)")
    }

    static func listenerParameters(port: NWEndpoint.Port) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        return parameters
    }

    static func parseCallback(
        request data: Data,
        expectedPath: String,
        expectedState: String) -> OAuthLoopbackCallback?
    {
        guard let request = String(data: data, encoding: .utf8),
              let line = request.components(separatedBy: "\r\n").first
        else {
            return nil
        }

        let parts = line.split(separator: " ")
        guard parts.count >= 2,
              let url = URL(string: "http://127.0.0.1\(parts[1])"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path == expectedPath
        else {
            return nil
        }

        let code = components.queryItems?.first(where: { $0.name == "code" })?.value
        let returnedState = components.queryItems?.first(where: { $0.name == "state" })?.value
        let error = components.queryItems?.first(where: { $0.name == "error" })?.value
        let verdict = Self.verdict(
            code: code,
            returnedState: returnedState,
            error: error,
            expectedState: expectedState)
        return OAuthLoopbackCallback(
            code: code,
            returnedState: returnedState,
            error: error,
            verdict: verdict)
    }

    /// Accepts only a present code whose state is present and equal to `expectedState`.
    /// A missing state is a rejection, not a match. An error param or a missing code is too.
    static func verdict(
        code: String?,
        returnedState: String?,
        error: String?,
        expectedState: String) -> OAuthLoopbackVerdict
    {
        // State is checked first: a callback that is not ours is never exchanged,
        // even when it also carries a provider error or a code.
        guard let returnedState else {
            return .rejected(.missingState)
        }
        guard Self.constantTimeEquals(Array(returnedState.utf8), Array(expectedState.utf8)) else {
            return .rejected(.mismatchedState)
        }
        if let error = error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            return .rejected(.providerError(error))
        }
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return .rejected(.missingCode)
        }
        return .accepted(code: code)
    }

    /// Same byte compare as `CLIServeDashboardAuth.constantTimeEquals`.
    private static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices {
            difference |= lhs[index] ^ rhs[index]
        }
        return difference == 0
    }

    func start() async throws -> URL {
        let port = try Self.findAvailablePort()
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw OAuthLoopbackError.failed("Could not reserve a local callback port.")
        }
        guard let redirectURL = Self.redirectURL(port: port, callbackPath: self.callbackPath) else {
            throw OAuthLoopbackError.failed("Could not reserve a local callback port.")
        }
        let listener = try NWListener(using: Self.listenerParameters(port: endpointPort))
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }

        return try await withCheckedThrowingContinuation { continuation in
            self.readyContinuation = continuation
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.finishReady(with: .success(redirectURL))
                case let .failed(error):
                    self.finishReady(with: .failure(error))
                    self.finishCallback(with: .failure(error))
                default:
                    break
                }
            }
            listener.start(queue: self.queue)
        }
    }

    func waitForCallback() async throws -> OAuthLoopbackCallback {
        try await withCheckedThrowingContinuation { continuation in
            self.lock.lock()
            defer { self.lock.unlock() }
            if let pending = self.pendingCallbackResult {
                self.pendingCallbackResult = nil
                switch pending {
                case let .success(callback):
                    continuation.resume(returning: callback)
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
                return
            }
            self.callbackContinuation = continuation
        }
    }

    func stop() {
        self.listener?.cancel()
        self.listener = nil
    }

    func cancelCallbackWait(with error: Error) {
        self.stop()
        self.finishCallback(with: .failure(error))
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: self.queue)
        self.receive(on: connection, accumulated: Data())
    }

    private func receive(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            // A broken socket (e.g. a cancelled preconnect) must not end the wait.
            if error != nil {
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let data {
                buffer.append(data)
            }

            let headerMarker = Data("\r\n\r\n".utf8)
            if buffer.range(of: headerMarker) == nil, !isComplete, buffer.count < Self.maxRequestBytes {
                self.receive(on: connection, accumulated: buffer)
                return
            }

            if buffer.isEmpty {
                connection.cancel()
                return
            }

            guard let callback = Self.parseCallback(
                request: buffer,
                expectedPath: self.callbackPath,
                expectedState: self.expectedState)
            else {
                Self.respond(on: connection, with: Self.notFoundResponse)
                return
            }
            Self.respond(on: connection, with: Self.httpResponse(for: callback))
            self.finishCallback(with: .success(callback))
        }
    }

    private static let maxRequestBytes = 65536

    private static func respond(on connection: NWConnection, with response: Data) {
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static let notFoundResponse = Data(
        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)

    /// Headers are joined explicitly: browsers show a blank page if the header block lacks its final CRLF.
    static func httpResponse(for callback: OAuthLoopbackCallback) -> Data {
        let success = switch callback.verdict {
        case .accepted:
            true
        case .rejected:
            false
        }
        let status = success ? "200 OK" : "400 Bad Request"
        let title = success ? L("Login Successful") : L("Login Failed")
        let detail = success
            ? L("You can close this window and return to CodexBar.")
            : L("Login failed, return to CodexBar and try again.")
        let html = """
        <!doctype html>
        <html>
          <head>
            <meta charset="utf-8">
            <meta name="color-scheme" content="light dark">
            <title>CodexBar</title>
          </head>
          <body style="font-family: -apple-system, BlinkMacSystemFont, sans-serif; padding: 32px; text-align: center;">
            <h1>\(title)</h1>
            <p>\(detail)</p>
          </body>
        </html>
        """
        let body = Data(html.utf8)
        let headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close",
        ]
        var response = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        response.append(body)
        return response
    }

    private func finishReady(with result: Result<URL, Error>) {
        self.lock.lock()
        let continuation = self.readyContinuation
        self.readyContinuation = nil
        self.lock.unlock()
        switch result {
        case let .success(url):
            continuation?.resume(returning: url)
        case let .failure(error):
            continuation?.resume(throwing: error)
        }
    }

    private func finishCallback(with result: Result<OAuthLoopbackCallback, Error>) {
        self.lock.lock()
        guard !self.completed else {
            self.lock.unlock()
            return
        }
        self.completed = true
        let continuation = self.callbackContinuation
        self.callbackContinuation = nil
        if continuation == nil {
            self.pendingCallbackResult = result
        }
        self.lock.unlock()
        guard let continuation else { return }
        switch result {
        case let .success(callback):
            continuation.resume(returning: callback)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }

    private static func findAvailablePort() throws -> UInt16 {
        let socketFD = socket(AF_INET, Int32(SOCK_STREAM), 0)
        guard socketFD >= 0 else {
            throw OAuthLoopbackError.failed("Could not create a local callback socket.")
        }
        defer { close(socketFD) }

        var value: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &value, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(0).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(socketFD, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.stride))
            }
        }
        guard bindResult == 0 else {
            throw OAuthLoopbackError.failed("Could not bind a local callback port.")
        }

        var boundAddress = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.stride)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(socketFD, sockaddrPointer, &length)
            }
        }
        guard nameResult == 0 else {
            throw OAuthLoopbackError.failed("Could not inspect the callback port.")
        }
        return UInt16(bigEndian: boundAddress.sin_port)
    }
}
