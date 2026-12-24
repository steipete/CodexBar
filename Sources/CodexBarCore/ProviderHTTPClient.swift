import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol ProviderHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

#if !os(Linux)
extension URLSession: ProviderHTTPTransport {}
#endif

extension URLSession {
    public func response(for request: URLRequest) async throws -> ProviderHTTPResponse {
        try await ProviderHTTPClient(session: self).response(for: request)
    }
}

extension HTTPURLResponse {
    /// A blocked sign-in redirect can indicate an expired web session. Other redirects keep their HTTP status.
    func isLoginRedirect(to hosts: Set<String>) -> Bool {
        guard [301, 302, 303, 307, 308].contains(self.statusCode),
              let location = self.value(forHTTPHeaderField: "Location"),
              let target = URL(string: location, relativeTo: self.url)?.absoluteURL,
              target.scheme?.lowercased() == "https", target.user == nil, target.password == nil,
              (target.port ?? 443) == 443, let host = target.host?.lowercased(),
              host != self.url?.host?.lowercased() else { return false }
        return hosts.contains(host)
    }
}

public struct ProviderHTTPResponse: Sendable {
    public let data: Data
    public let response: HTTPURLResponse

    public init(data: Data, response: HTTPURLResponse) {
        self.data = data
        self.response = response
    }

    public var statusCode: Int {
        self.response.statusCode
    }
}

public struct ProviderHTTPRetryPolicy: Sendable {
    public let maxRetries: Int
    public let retryableStatusCodes: Set<Int>
    public let retryableURLErrorCodes: Set<URLError.Code>
    public let retryableMethods: Set<String>
    public let baseDelaySeconds: TimeInterval
    public let maxDelaySeconds: TimeInterval

    public init(
        maxRetries: Int,
        retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504],
        retryableURLErrorCodes: Set<URLError.Code> = [
            .timedOut,
            .networkConnectionLost,
            .cannotConnectToHost,
            .cannotFindHost,
            .dnsLookupFailed,
        ],
        retryableMethods: Set<String> = ["GET", "HEAD", "OPTIONS"],
        baseDelaySeconds: TimeInterval = 1,
        maxDelaySeconds: TimeInterval = 10)
    {
        self.maxRetries = max(0, maxRetries)
        self.retryableStatusCodes = retryableStatusCodes
        self.retryableURLErrorCodes = retryableURLErrorCodes
        self.retryableMethods = retryableMethods
        self.baseDelaySeconds = max(0, baseDelaySeconds)
        self.maxDelaySeconds = max(0, maxDelaySeconds)
    }

    public static let disabled = ProviderHTTPRetryPolicy(
        maxRetries: 0,
        retryableStatusCodes: [],
        retryableURLErrorCodes: [],
        baseDelaySeconds: 0,
        maxDelaySeconds: 0)

    public static let transientIdempotent = ProviderHTTPRetryPolicy(maxRetries: 1)

    func shouldRetry(request: URLRequest, attempt: Int, statusCode: Int) -> Bool {
        self.canRetry(request: request, attempt: attempt)
            && self.retryableStatusCodes.contains(statusCode)
    }

    func shouldRetry(request: URLRequest, attempt: Int, error: Error) -> Bool {
        guard self.canRetry(request: request, attempt: attempt) else { return false }
        guard let urlError = error as? URLError else { return false }
        return self.retryableURLErrorCodes.contains(urlError.code)
    }

    func delaySeconds(attempt: Int, response: HTTPURLResponse?) -> TimeInterval {
        if let retryAfter = response?.value(forHTTPHeaderField: "Retry-After"),
           let seconds = TimeInterval(retryAfter.trimmingCharacters(in: .whitespacesAndNewlines)),
           seconds >= 0
        {
            return min(seconds, self.maxDelaySeconds)
        }

        guard self.baseDelaySeconds > 0 else { return 0 }
        let multiplier = pow(2, Double(max(0, attempt)))
        return min(self.baseDelaySeconds * multiplier, self.maxDelaySeconds)
    }

    private func canRetry(request: URLRequest, attempt: Int) -> Bool {
        guard attempt < self.maxRetries else { return false }
        let method = request.httpMethod?.uppercased() ?? "GET"
        return self.retryableMethods.contains(method)
    }
}

public struct ProviderHTTPTransportHandler: ProviderHTTPTransport {
    private let handler: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(_ handler: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await self.handler(request)
    }
}

enum ProviderHTTPRetryTiming {
    static let sleep: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
    }
}

extension ProviderHTTPTransport {
    public func response(for request: URLRequest) async throws -> ProviderHTTPResponse {
        try await self.response(for: request, retryPolicy: .disabled)
    }

    public func response(
        for request: URLRequest,
        retryPolicy: ProviderHTTPRetryPolicy) async throws -> ProviderHTTPResponse
    {
        try await self.response(for: request, retryPolicy: retryPolicy, sleepBeforeRetry: ProviderHTTPRetryTiming.sleep)
    }

    func response(
        for request: URLRequest,
        retryPolicy: ProviderHTTPRetryPolicy,
        sleepBeforeRetry: @Sendable (TimeInterval) async throws -> Void) async throws -> ProviderHTTPResponse
    {
        var attempt = 0
        func waitBeforeRetry(response: HTTPURLResponse?) async throws {
            let delay = retryPolicy.delaySeconds(attempt: attempt, response: response)
            if delay > 0 { try await sleepBeforeRetry(delay) }
        }

        while true {
            do {
                let (data, response) = try await self.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                let providerResponse = ProviderHTTPResponse(data: data, response: httpResponse)
                guard retryPolicy.shouldRetry(
                    request: request,
                    attempt: attempt,
                    statusCode: providerResponse.statusCode)
                else {
                    return providerResponse
                }
                try await waitBeforeRetry(response: httpResponse)
                attempt += 1
            } catch {
                guard retryPolicy.shouldRetry(request: request, attempt: attempt, error: error) else {
                    throw error
                }
                try await waitBeforeRetry(response: nil)
                attempt += 1
            }
        }
    }
}

public final class ProviderHTTPClient: ProviderHTTPTransport, @unchecked Sendable {
    public static let shared = ProviderHTTPClient(session: ProviderHTTPClient.sharedSession())

    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.redirectGuardedSession()
    }

    static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        // Every request brings its own session. Stored cookies would add the previous account to one that has none.
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        #if !os(Linux)
        configuration.waitsForConnectivity = false
        #endif
        return configuration
    }

    static func sharedSession(
        isRunningTests: Bool = TestProcessSafety.isRunning,
        configuration: URLSessionConfiguration = ProviderHTTPClient.defaultConfiguration()) -> URLSession
    {
        if isRunningTests {
            // XCTest URLProtocol.registerClass stubs only intercept URLSession.shared on macOS.
            return .shared
        }
        return self.redirectGuardedSession(configuration: configuration)
    }

    static func redirectGuardedSession(
        configuration: URLSessionConfiguration = ProviderHTTPClient.defaultConfiguration()) -> URLSession
    {
        URLSession(
            configuration: configuration,
            delegate: ProviderHTTPRedirectGuardDelegate(),
            delegateQueue: nil)
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await self.session.proxyData(for: request)
    }
}

/// By default URLSession writes requests, responses and cookies to disk. Nothing here needs them back.
public enum HTTPDiskStorage {
    /// Call before the first request, so sessions with a default configuration also skip the cache file.
    public static func disable() {
        #if canImport(FoundationNetworking)
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0, diskPath: nil)
        #else
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        #endif
        let files = FileManager.default
        guard let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        self.removeFiles(
            caches: caches,
            library: files.urls(for: .libraryDirectory, in: .userDomainMask).first,
            bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// Earlier versions wrote these per process name. The cache folders also hold the cost history, which stays.
    /// On Linux, other programs can share the cookie file, so it stays too.
    static func removeFiles(caches: URL, library: URL?, bundleIdentifier: String?) {
        for name in Set(["com.steipete.codexbar", "codexbar", "CodexBarCLI"] + [bundleIdentifier].compactMap(\.self)) {
            let files = ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"]
                .map { caches.appendingPathComponent("\(name)/\($0)") }
                + [caches.appendingPathComponent("org.swift.foundation.URLCache/\(name)")]
                + [library?.appendingPathComponent("HTTPStorages/\(name).binarycookies")].compactMap(\.self)
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

final class ProviderHTTPRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void)
    {
        completionHandler(Self.guardedRedirectRequest(originalURL: task.originalRequest?.url, redirectRequest: request))
    }

    static func guardedRedirectRequest(originalURL: URL?, redirectRequest request: URLRequest) -> URLRequest? {
        guard let originalURL, let redirectedURL = request.url,
              originalURL.scheme?.lowercased() == "https",
              redirectedURL.scheme?.lowercased() == "https",
              originalURL.host?.lowercased() == redirectedURL.host?.lowercased(),
              (originalURL.port ?? 443) == (redirectedURL.port ?? 443)
        else { return nil }
        return request
    }
}

/// Owns one ephemeral session per request while the provider retains its redirect policy.
struct ProviderHTTPSessionFactory: Sendable {
    var makeSession: @Sendable (URLSessionTaskDelegate?) -> URLSession = { delegate in
        URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    }

    var finishSession: @Sendable (URLSession) -> Void = { $0.finishTasksAndInvalidate() }

    func response(for request: URLRequest, delegate: URLSessionTaskDelegate?) async throws -> ProviderHTTPResponse {
        let session = self.makeSession(delegate)
        defer { self.finishSession(session) }
        return try await ProviderHTTPClient(session: session).response(for: request)
    }
}
